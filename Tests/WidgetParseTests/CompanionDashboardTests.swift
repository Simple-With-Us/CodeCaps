import XCTest

/// Exercises the actual iPhone model mirrored by WidgetParseMirrorGen.
final class CompanionDashboardTests: XCTestCase {

    func testGrokBotHeadlineUsesOneWeeklyMeterEvenWhenTwoCollectorsReportIt() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = CompanionWindowItem(id: "grok-bot:weekly", label: "7-day window", cadence: "7d",
            remainingPercent: 52, resetAt: now.addingTimeInterval(3_600), reportedAt: now.addingTimeInterval(-60))
        let newer = CompanionWindowItem(id: "grok-bot:gbu-weekly", label: "7-day window", cadence: "7d",
            remainingPercent: 51, resetAt: now.addingTimeInterval(3_600), reportedAt: now)
        let other = CompanionWindowItem(id: "grok-bot:short", label: "5-hour window", cadence: "5h",
            remainingPercent: 72, resetAt: now.addingTimeInterval(3_600), reportedAt: now)
        let item = platform("grok-bot", [first, newer, other])
        XCTAssertEqual(item.cardShortWindow(scope: .allSources, now: now)?.window.id, newer.id)
        XCTAssertNil(item.cardLongWindow(scope: .allSources, now: now))
        XCTAssertEqual(Set(item.cardWindows(scope: .allSources, now: now).map(\.id)), Set([first.id, newer.id, other.id]))
    }

    func testXAIOmitsOnlyTheOutOfDateSecondaryMeterFromTheHeadline() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let week = CompanionWindowItem(id: "xai:subscription", label: "7-day window", cadence: "7d",
            remainingPercent: 52, resetAt: now.addingTimeInterval(3_600), reportedAt: now)
        let old = CompanionWindowItem(id: "xai:other", label: "Other limit", cadence: "Other limit",
            remainingPercent: 81, resetAt: nil, reportedAt: now.addingTimeInterval(-86_400))
        let current = CompanionWindowItem(id: old.id, label: old.label, cadence: old.cadence,
            remainingPercent: 81, resetAt: nil, reportedAt: now.addingTimeInterval(60))
        let future = CompanionWindowItem(id: old.id, label: old.label, cadence: old.cadence,
            remainingPercent: 81, resetAt: nil,
            reportedAt: now.addingTimeInterval(QuotaFreshnessRule.maximumFutureSkew + 1))
        let oldItem = platform("xai", [week, old])
        XCTAssertEqual(oldItem.cardShortWindow(scope: .allSources, now: now)?.window.id, week.id)
        XCTAssertNil(oldItem.cardLongWindow(scope: .allSources, now: now))
        XCTAssertTrue(oldItem.cardWindows(scope: .allSources, now: now).contains(old))
        XCTAssertEqual(platform("xai", [week, current]).cardLongWindow(scope: .allSources, now: now)?.window.id, current.id)
        XCTAssertNil(platform("xai", [week, future]).cardLongWindow(scope: .allSources, now: now))
    }

    func testMuseAssistExtraIsRecognizedAfterItsLabelWasNormalized() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let week = CompanionWindowItem(id: "muse-assist:weekly", label: "7-day window", cadence: "7d",
            remainingPercent: 56, resetAt: now.addingTimeInterval(3_600), reportedAt: now, rawWindowToken: "7d")
        let extra = CompanionWindowItem(id: "local-mac:muse-assist:extra", label: "Other limit", cadence: "Other limit",
            remainingPercent: 81, resetAt: nil, reportedAt: now, rawWindowToken: "other")
        let eightHour = CompanionWindowItem(id: "muse-assist:custom", label: "Other limit", cadence: "Other limit",
            remainingPercent: 12, resetAt: nil, reportedAt: now, rawWindowToken: "8h")
        let item = platform("muse-assist", [week, eightHour, extra])
        XCTAssertTrue(item.isExtraAllowance(extra))
        XCTAssertFalse(item.isExtraAllowance(eightHour))
        XCTAssertFalse(platform("xai", [extra]).isExtraAllowance(extra))
        XCTAssertEqual(item.cardLongWindow(scope: .allSources, now: now)?.window.id, extra.id)
    }

    private func platform(_ key: String, _ windows: [CompanionWindowItem]) -> CompanionQuotaItem {
        CompanionQuotaItem(id: key, providerKey: key, title: key, subtitle: nil, remainingPercent: nil,
                           resetAt: nil, isExhausted: false, isAlarmEnabled: false, windows: windows)
    }

    @MainActor
    func testPhonePoolFillsOnlyMissingSharedReadings() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func window(_ id: String, reading: Double, date: Date, label: String = "Subscription") -> CompanionWindowItem {
            CompanionWindowItem(id: id, label: label, cadence: "7d", remainingPercent: reading,
                                resetAt: now.addingTimeInterval(3_600), reportedAt: date, rawWindowToken: "7d")
        }
        func platform(_ key: String, _ windows: [CompanionWindowItem]) -> CompanionQuotaItem {
            CompanionQuotaItem(id: key, providerKey: key, title: key, subtitle: nil,
                               remainingPercent: nil, resetAt: nil, isExhausted: false,
                               isAlarmEnabled: false, windows: windows)
        }
        let oldDate = now.addingTimeInterval(-43_200)
        let direct = window("grok:subscription", reading: 81, date: now)
        let directXAI = window("xai:subscription", reading: 82, date: now.addingTimeInterval(-60))
        let old = window("cursor:plan", reading: 22, date: oldDate)
        let unrelated = window("cursor:account", reading: 60, date: now, label: "Account allowance")
        let original = [platform("cursor", [old, unrelated]), platform("grok", [direct]), platform("xai", [directXAI])]
        let result = CompanionQuotaModel.displayPlatforms(original, now: now)
        let cursor = result.first { $0.id == "cursor" }
        XCTAssertEqual(cursor?.windows.first?.remainingPercent, 81)
        XCTAssertEqual(cursor?.windows.first?.source, "grok")
        XCTAssertTrue(cursor?.windows.contains(unrelated) == true)
        XCTAssertEqual(result.first { $0.id == "xai" }?.windows, [directXAI])
        XCTAssertEqual(result.first { $0.id == "grok-bot" }?.windows.first?.remainingPercent, 81)
        XCTAssertEqual(original.first?.windows.first?.remainingPercent, 22)
        let noPool = [platform("cursor", [unrelated])]
        XCTAssertEqual(CompanionQuotaModel.displayPlatforms(noPool, now: now), noPool)
    }

    @MainActor
    func testPhoneHistorySeparatesEarlyResetFromOrdinaryResetAndCorrection() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func point(_ offset: TimeInterval, _ remaining: Double, _ reset: TimeInterval) -> CompanionQuotaModel.HistoryPoint {
            .init(date: start.addingTimeInterval(offset), remaining: remaining,
                  resetAt: start.addingTimeInterval(reset), window: "7d",
                  allowance: "plan|included|weekly", feed: "mac-reader")
        }
        let initial = point(0, 10, 3600)
        let correction = point(60, 20, 3600)
        let early = point(120, 95, 7200)
        let ordinary = point(7300, 100, 14400)
        XCTAssertEqual(CompanionQuotaModel.unexpectedResets(in: [ordinary, initial, correction, early]).map(\.id), [early.id])
    }


    @MainActor
    func testPhoneHistoryDoesNotInferResetAcrossFeedsOrSameCaptionBuckets() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let before = CompanionQuotaModel.HistoryPoint(date: start, remaining: 20,
            resetAt: start.addingTimeInterval(3600), window: "7d", allowance: "main", feed: "mac")
        func after(allowance: String?, feed: String?) -> CompanionQuotaModel.HistoryPoint {
            .init(date: start.addingTimeInterval(120), remaining: 80,
                  resetAt: start.addingTimeInterval(7200), window: "7d", allowance: allowance, feed: feed)
        }
        let outcomes = [after(allowance: "main", feed: "mirror"), after(allowance: "other", feed: "mac"),
                        after(allowance: nil, feed: nil), after(allowance: "main", feed: "mac")]
        for (index, point) in outcomes.enumerated() {
            XCTAssertEqual(CompanionQuotaModel.unexpectedResets(in: [before, point]).count, index == 3 ? 1 : 0)
            XCTAssertEqual(before.chartSeries == point.chartSeries, index == 3)
        }
    }

    @MainActor
    func testPhoneHistoryIncludesModelLimitsAndSiblingBucketsAtSameTimestamp() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func window(_ key: String, model: String? = nil) -> CompanionWindowItem {
            .init(id: key, label: "7d", cadence: "7d", remainingPercent: 60,
                  resetAt: now.addingTimeInterval(3600), isSubModelLimit: model != nil,
                  reportedAt: now, normalizedWindowKey: key,
                  producerInstanceId: "00000000-0000-4000-8000-000000000000", subModelName: model)
        }
        let item = CompanionQuotaItem(id: "anthropic", providerKey: "anthropic", title: "Claude",
            subtitle: nil, remainingPercent: nil, resetAt: nil, isExhausted: false, isAlarmEnabled: false,
            windows: [window("main"), window("other"), window("fable", model: "Fable")])
        let results = CompanionQuotaModel.appendingHistory(for: item, to: [], now: now)
        XCTAssertEqual(Set(results.map(\.id)).count, 3)
        XCTAssertEqual(Set(results.compactMap(\.allowance)), Set(["main", "other", "fable"]))
        XCTAssertTrue(results.contains { $0.window == "Fable" })
    }
    @MainActor
    func testChartConnectsNamedProducerWithoutJoiningOtherSourcesOrInventingResets() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func window(at offset: TimeInterval, percent: Double, producer: String?) -> CompanionWindowItem {
            .init(id: "weekly", label: "7-day window", cadence: "7d", remainingPercent: percent,
                  resetAt: now.addingTimeInterval(3600), reportedAt: now.addingTimeInterval(offset),
                  normalizedWindowKey: "weekly", producerInstanceId: producer)
        }
        func item(_ window: CompanionWindowItem) -> CompanionQuotaItem {
            .init(id: "muse-assist", providerKey: "muse-assist", title: "Muse Assist",
                  subtitle: nil, remainingPercent: nil, resetAt: nil, isExhausted: false,
                  isAlarmEnabled: false, windows: [window])
        }
        var history: [CompanionQuotaModel.HistoryPoint] = []
        for reading in [window(at: -172_800, percent: 75, producer: "server-a"),
                        window(at: -90_000, percent: 60, producer: "server-b"),
                        window(at: -86_400, percent: 50, producer: nil),
                        window(at: 0, percent: 25, producer: "server-a")] {
            history = CompanionQuotaModel.appendingHistory(for: item(reading), to: history, now: now)
        }
        let series = CompanionQuotaModel.historyLineSeries(in: history, providerKey: "muse-assist")
        XCTAssertEqual(history.count, 4)
        XCTAssertEqual(series.count, 2)
        XCTAssertEqual(series[history[0].id], series[history[3].id])
        XCTAssertNil(series[history[1].id])
        XCTAssertNil(series[history[2].id])
        XCTAssertTrue(history.allSatisfy { $0.verifiedSeries == nil })
        XCTAssertTrue(CompanionQuotaModel.unexpectedResets(in: history).isEmpty)
    }

    @MainActor
    func testChartLeavesShortWindowGapsAndResetBoundariesDisconnected() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func point(_ time: TimeInterval, reset: TimeInterval, remaining: Double) -> CompanionQuotaModel.HistoryPoint {
            .init(date: start.addingTimeInterval(time), remaining: remaining,
                  resetAt: start.addingTimeInterval(reset), window: "Model",
                  allowance: "model", feed: "mac", cadenceToken: "5h")
        }
        let history = [point(0, reset: 18_000, remaining: 92), point(3600, reset: 18_000, remaining: 85),
                       point(14_400, reset: 18_000, remaining: 80), point(18_000, reset: 36_000, remaining: 75),
                       point(19_800, reset: 36_000, remaining: 70)]
        let series = CompanionQuotaModel.historyLineSeries(in: history, providerKey: "test")
        XCTAssertEqual(series.count, 4)
        XCTAssertEqual(series[history[0].id], series[history[1].id])
        XCTAssertNil(series[history[2].id])
        XCTAssertNotEqual(series[history[1].id], series[history[3].id])
        XCTAssertEqual(series[history[3].id], series[history[4].id])
    }

    // MARK: - Producer liveness freshness (Dec 20, 2026 screenshot)

    /// The Muse Code shape from the Dec 20, 2026 screenshot:  the last
    /// numeric reading is two days old, and the producer has polled every
    /// fifteen minutes since, reporting the current period has no usage.
    /// The Mac reads that as current with no activity; the phone must too.
    func testNoUsageSightingKeepsThePhoneRowCurrent() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = CompanionWindowItem(
            id: "muse-code:weekly", label: "7-day window", cadence: "7d",
            remainingPercent: 11, resetAt: now.addingTimeInterval(3 * 86_400),
            reportedAt: now.addingTimeInterval(-2 * 86_400),
            producerLastSeenAt: now.addingTimeInterval(-60),
            producerStatus: "no_usage", rawWindowToken: "7d")
        XCTAssertTrue(window.producerReportsNoUsage(now: now))
        XCTAssertTrue(window.isFresh(now: now))
        XCTAssertNil(window.staleReadingCue(now: now))
    }

    /// The Muse Assist shape from the same screenshot:  the reading is a
    /// day old, and the producer keeps sighting it unchanged, so the
    /// sighting — not the reading's own age — is the freshness basis.
    func testNoChangeSightingKeepsThePhoneRowCurrent() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = CompanionWindowItem(
            id: "muse-assist:weekly", label: "7-day window", cadence: "7d",
            remainingPercent: 71, resetAt: now.addingTimeInterval(4 * 86_400),
            reportedAt: now.addingTimeInterval(-86_400),
            producerLastSeenAt: now.addingTimeInterval(-120),
            producerStatus: "no_change", rawWindowToken: "7d")
        XCTAssertTrue(window.isFresh(now: now))
        XCTAssertNil(window.staleReadingCue(now: now))
    }

    /// A sighting that found the producer unavailable vouches for nothing:
    /// the row ages by the reading alone, exactly as before.
    func testUnavailableSightingDoesNotKeepThePhoneRowCurrent() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = CompanionWindowItem(
            id: "muse-assist:weekly", label: "7-day window", cadence: "7d",
            remainingPercent: 71, resetAt: now.addingTimeInterval(4 * 86_400),
            reportedAt: now.addingTimeInterval(-86_400),
            producerLastSeenAt: now.addingTimeInterval(-120),
            producerStatus: "unavailable", rawWindowToken: "7d")
        XCTAssertFalse(window.isFresh(now: now))
        XCTAssertNotNil(window.staleReadingCue(now: now))
    }

    /// A no-usage report is only current while the sighting itself is
    /// recent; once it ages out, the ordinary rules return.
    func testAgedOutNoUsageSightingReturnsToStale() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = CompanionWindowItem(
            id: "muse-code:weekly", label: "7-day window", cadence: "7d",
            remainingPercent: 11, resetAt: now.addingTimeInterval(3 * 86_400),
            reportedAt: now.addingTimeInterval(-2 * 86_400),
            producerLastSeenAt: now.addingTimeInterval(-7_200),
            producerStatus: "no_usage", rawWindowToken: "7d")
        XCTAssertFalse(window.producerReportsNoUsage(now: now))
        XCTAssertFalse(window.isFresh(now: now))
        XCTAssertNotNil(window.staleReadingCue(now: now))
    }

    /// A sighting from before the reading cannot vouch for it.
    func testLivenessFromBeforeTheReadingIsIgnored() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reported = now.addingTimeInterval(-86_400)
        let window = CompanionWindowItem(
            id: "muse-assist:weekly", label: "7-day window", cadence: "7d",
            remainingPercent: 71, resetAt: now.addingTimeInterval(4 * 86_400),
            reportedAt: reported,
            producerLastSeenAt: reported.addingTimeInterval(-3_600),
            producerStatus: "ok", rawWindowToken: "7d")
        XCTAssertFalse(window.isFresh(now: now))
        XCTAssertNotNil(window.staleReadingCue(now: now))
    }
}
