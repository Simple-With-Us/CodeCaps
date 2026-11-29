import XCTest

/// Exercises the actual iPhone model mirrored by WidgetParseMirrorGen.
final class CompanionDashboardTests: XCTestCase {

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
}
