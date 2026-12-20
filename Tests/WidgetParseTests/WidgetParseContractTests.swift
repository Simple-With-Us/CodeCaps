import XCTest

/// Wire-parse contract for the iOS widget's snapshot path.  The parse-path
/// sources are mirrored into this target at build time (from
/// ios/CodeCapsCompanion/Widgets and Sources/QuotaCore, see
/// Plugins/WidgetParseMirrorGen) because the iOS
/// companion is built by xcodebuild, not SPM:  without this target the whole
/// parse path - the code that feeds every widget pixel - had no CI coverage,
/// which is how PR #357 broke the iOS build invisibly for days.
final class WidgetParseContractTests: XCTestCase {

    /// The package root, resolved from this file's build-time path, so the
    /// committed wire fixtures load no matter where the test process starts.
    private var packageRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // WidgetParseTests dir
            .deletingLastPathComponent()  // Tests dir
            .deletingLastPathComponent()  // package root
    }

    private func wire(_ id: String, _ provider: String, _ token: String?, _ percent: Double?,
                      _ label: String = "Quota", model: String? = nil, source: String? = nil,
                      stamp: String, reset: String) -> [String: Any] {
        var value: [String: Any] = ["id": id, "provider": provider, "providerKey": provider,
                                    "label": label, "occurredAt": stamp, "reportedAt": stamp, "resetAt": reset]
        value["window"] = token
        value["remainingPercent"] = percent
        value["modelId"] = model
        value["source"] = source
        return value
    }

    func testConfirmedMuseReadingOutranksAStaleNewerReadingWithoutMovingObservation() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let oldDate = now.addingTimeInterval(-7200)
        let reset = now.addingTimeInterval(7200)
        let confirmed = WidgetWindowItem(id: "old", label: "Weekly cap", cadence: "7d",
                                         remainingPercent: 81, resetAt: reset, observedAt: oldDate,
                                         confirmedAt: now.addingTimeInterval(-60))
        let stale = WidgetWindowItem(id: "new", label: "Weekly cap", cadence: "7d",
                                    remainingPercent: 22, resetAt: reset, observedAt: now.addingTimeInterval(-3600))
        XCTAssertTrue(confirmed.isFresher(than: stale, now: now))
        XCTAssertFalse(stale.isFresher(than: confirmed, now: now))
        XCTAssertEqual(confirmed.observedAt, oldDate)
    }

    func testMuseOverviewPairCanShowCountOnlyExtraButHonorsExplicitSelection() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let weekly = WidgetWindowItem(id: "weekly", label: "Weekly cap", cadence: "7d",
                                     remainingPercent: 0, resetAt: now.addingTimeInterval(36_780),
                                     observedAt: now, isExtraAllowance: false)
        let extra = WidgetWindowItem(id: "extra", label: "Extra allowance", cadence: "",
                                    remainingPercent: nil, resetAt: nil, observedAt: now,
                                    isExtraAllowance: true, absoluteRemaining: 42)
        let platform = WidgetPlatformItem(id: "muse-assist", providerKey: "muse-assist", title: "Muse Assist",
                                          subtitle: "", remainingPercent: 0, resetAt: weekly.resetAt,
                                          windows: [weekly, extra])
        let pair = try XCTUnwrap(platform.overviewPair(now: now))
        XCTAssertEqual(pair.window1.id, weekly.id)
        XCTAssertEqual(pair.window2.displayPercent, "42 left")
        XCTAssertTrue(WidgetPresentation.capCountdownText(window: weekly, now: now).hasPrefix("7-day cap resets in "))
        let selected = try XCTUnwrap(WidgetPresentation.filterSelectedQuotas([platform],
                         ids: [platform.quotaChoiceID(for: weekly)]).first)
        XCTAssertNil(selected.overviewPair(now: now))
    }

    func testPhoneOverviewPairsFreshWindowsAndNeverPaintsAnEndedWindowAsFresh() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let weekly = WidgetWindowItem(id: "weekly", label: "Weekly cap", cadence: "7d",
                                      remainingPercent: 67, resetAt: now.addingTimeInterval(86_400),
                                      observedAt: now)
        let short = WidgetWindowItem(id: "short", label: "5-hour window", cadence: "5h",
                                     remainingPercent: 42, resetAt: now.addingTimeInterval(3_600),
                                     observedAt: now)
        let ended = WidgetWindowItem(id: "ended", label: "5-hour window", cadence: "5h",
                                     remainingPercent: 0, resetAt: now.addingTimeInterval(-3_600),
                                     observedAt: now.addingTimeInterval(-7_200))
        func overview(_ windows: [WidgetWindowItem], explicit: Bool = false) -> WidgetPlatformItem {
            WidgetPlatformItem(id: "claude", providerKey: "anthropic", title: "Claude", subtitle: "",
                               remainingPercent: 67, resetAt: weekly.resetAt,
                               windows: windows, usesExplicitQuotaSelection: explicit)
        }

        let fresh = overview([short, weekly])
        XCTAssertEqual(fresh.phoneOverviewWindows(.twoIfAvailable, pick: .mostUrgent, now: now), [short, weekly])
        XCTAssertEqual(fresh.phoneOverviewWindows(.oneQuota, pick: .mostUrgent, now: now), [short])
        let rolledOver = overview([ended, weekly])
        let pair = rolledOver.phoneOverviewWindows(.twoIfAvailable, pick: .mostUrgent, now: now)
        XCTAssertEqual(pair, [ended, weekly])
        XCTAssertFalse(try XCTUnwrap(pair.first).isFresh(now: now))
        XCTAssertNil(rolledOver.atCapWindow(now: now), "an expired zero must not put the row at cap")
        XCTAssertEqual(overview([weekly], explicit: true)
            .phoneOverviewWindows(.twoIfAvailable, pick: .mostUrgent, now: now), [weekly])
        XCTAssertEqual(overview([weekly])
            .phoneOverviewWindows(.twoIfAvailable, pick: .mostUrgent, now: now), [weekly])
    }

    func testWidgetPreservesRealWeeklyBarBesideFiveHourCap() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cap = WidgetWindowItem(id: "5h", label: "5-hour window", cadence: "5h",
                                   remainingPercent: 0, resetAt: now.addingTimeInterval(3600),
                                   observedAt: now)
        let weekly = WidgetWindowItem(id: "7d", label: "Weekly cap", cadence: "7d",
                                      remainingPercent: 67, resetAt: now.addingTimeInterval(86_400),
                                      observedAt: now)
        let model = WidgetWindowItem(id: "model", label: "Model limit", cadence: "7d",
                                     remainingPercent: 90, resetAt: weekly.resetAt, observedAt: now,
                                     isModelDetail: true)
        let platform = WidgetPlatformItem(id: "claude", providerKey: "anthropic", title: "Claude",
                                          subtitle: "", remainingPercent: 0, resetAt: cap.resetAt,
                                          windows: [cap, model, weekly])
        XCTAssertEqual(platform.atCapWindow(now: now), cap)
        let projected = try XCTUnwrap(platform.weeklyBesideCap(cap, now: now))
        XCTAssertEqual(projected.id, weekly.id)
        XCTAssertEqual(projected.remainingPercent, weekly.remainingPercent)
        XCTAssertEqual(projected.resetAt, weekly.resetAt)
        XCTAssertEqual(projected.barQualifier, "weekly")
        XCTAssertNil(platform.weeklyBesideCap(weekly, now: now))
        XCTAssertNil(platform.weeklyBesideCap(cap, now: now.addingTimeInterval(86_401)))
    }

    func testWidgetQuotaSelectionIsPerWindowAndDoesNotFallBack() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let quick = WidgetWindowItem(id: "quota", label: "5-hour window", cadence: "5h",
                                     remainingPercent: 78, resetAt: now.addingTimeInterval(3600))
        let weekly = WidgetWindowItem(id: "quota", label: "Weekly cap", cadence: "7d",
                                      remainingPercent: 0, resetAt: now.addingTimeInterval(86400),
                                      isExhausted: true)
        let detail = WidgetWindowItem(id: "model", label: "Fable limit", cadence: "7d",
                                      remainingPercent: 65, resetAt: now.addingTimeInterval(86400),
                                      isModelDetail: true)
        let plan = WidgetPlatformItem(id: "claude", providerKey: "anthropic", title: "Claude",
                                      subtitle: "", remainingPercent: 0, resetAt: weekly.resetAt,
                                      isExhausted: true, windows: [quick, weekly, detail])
        let other = WidgetPlatformItem(id: "other", providerKey: "other", title: "Other",
                                       subtitle: "", remainingPercent: 78, resetAt: quick.resetAt,
                                       windows: [quick])
        let all = [plan, other]
        let quickID = plan.quotaChoiceID(for: quick)
        let detailID = plan.quotaChoiceID(for: detail)
        XCTAssertNotEqual(quickID, plan.quotaChoiceID(for: weekly))
        XCTAssertNotEqual(quickID, other.quotaChoiceID(for: quick))
        XCTAssertEqual(WidgetPresentation.filterSelectedQuotas(all, ids: []), all)
        XCTAssertTrue(WidgetPresentation.filterSelectedQuotas(all, ids: ["missing"]).isEmpty)
        let picked = try XCTUnwrap(WidgetPresentation.filterSelectedQuotas(all, ids: [quickID, "missing"]).first)
        XCTAssertEqual(picked.windows.map(\.cadence), ["5h"])
        XCTAssertEqual(picked.remainingPercent, 78)
        XCTAssertFalse(picked.isExhausted)
        XCTAssertNil(picked.atCapWindow(now: now))

        let pair = try XCTUnwrap(WidgetPresentation.filterSelectedQuotas(all, ids: [quickID, detailID]).first)
        XCTAssertEqual(pair.primaryWindows.map(\.label), ["5-hour window", "Fable limit"])
        XCTAssertEqual(pair.dualWindows(now: now)?.window2.id, detail.id)
        XCTAssertEqual(pair.planDetailWindows.count, 2)
        let modelOnly = try XCTUnwrap(WidgetPresentation.filterSelectedQuotas(all, ids: [detailID]).first)
        XCTAssertEqual(modelOnly.controllingWindow()?.id, detail.id)
    }

    func testWidgetSelectionRecomputesGeneratedButPreservesExplicitQualifiers() throws {
        let weekly = WidgetWindowItem(id: "weekly", label: "Free weekly limit", cadence: "7d",
                                      remainingPercent: 70, resetAt: nil)
        let bonus = WidgetWindowItem(id: "bonus", label: "Additional tokens", cadence: "7d",
                                     remainingPercent: 80, resetAt: nil, barQualifier: "custom")
        let plan = WidgetPlatformItem(id: "example", providerKey: "example", title: "Example",
                                      subtitle: "", remainingPercent: 70, resetAt: nil,
                                      windows: [weekly, bonus])
        XCTAssertFalse(plan.windows[0].barQualifier.isEmpty)
        XCTAssertEqual(plan.windows[1].barQualifier, "custom")
        let first = WidgetPresentation.filterSelectedQuotas([plan], ids: [plan.quotaChoiceID(for: weekly)])
        XCTAssertEqual(try XCTUnwrap(first.first?.windows.first).barQualifier, "")
        let second = WidgetPresentation.filterSelectedQuotas([plan], ids: [plan.quotaChoiceID(for: bonus)])
        XCTAssertEqual(try XCTUnwrap(second.first?.windows.first).barQualifier, "custom")
    }

    func testWidgetQuotaChoiceSurvivesProducerChangeAndReset() {
        let first = WidgetWindowItem(id: #"["producer","mac","general"]"#, label: "Weekly cap", cadence: "7d",
                                     remainingPercent: 20, resetAt: Date(timeIntervalSince1970: 1_800_000_000))
        let later = WidgetWindowItem(id: #"["producer","server","general"]"#, label: "Weekly cap", cadence: "7d",
                                     remainingPercent: 100, resetAt: Date(timeIntervalSince1970: 1_800_604_800))
        let plan = WidgetPlatformItem(id: "minimax", providerKey: "minimax", title: "MiniMax",
                                      subtitle: "", remainingPercent: 20, resetAt: first.resetAt,
                                      windows: [first])
        XCTAssertEqual(plan.quotaChoiceID(for: first), plan.quotaChoiceID(for: later))
    }

    func testReportedReadingDateSurvivesGenericWidgetMapping() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let iso = ISO8601DateFormatter()
        let stamp = iso.string(from: now.addingTimeInterval(-60))
        let reset = iso.string(from: now.addingTimeInterval(3600))
        for dateMode in ["reported-only", "reported-preferred", "occurred-fallback", "undated"] {
            var value = wire("local-mac:cursor:weekly", "cursor", "weekly", 50,
                             stamp: stamp, reset: reset)
            switch dateMode {
            case "reported-only": value.removeValue(forKey: "occurredAt")
            case "reported-preferred": value["occurredAt"] = iso.string(from: now.addingTimeInterval(-7200))
            case "occurred-fallback": value["reportedAt"] = "not-a-date"
            default:
                value.removeValue(forKey: "reportedAt")
                value.removeValue(forKey: "occurredAt")
            }
            let parsed = WidgetPresentation.parseSnapshot(
                data: try JSONSerialization.data(withJSONObject: ["windows": [value]]), now: now)
            let window = try XCTUnwrap(parsed.first { $0.id == "cursor" }?.windows.first)
            if dateMode == "undated" {
                XCTAssertNil(window.observedAt)
            } else {
                XCTAssertEqual(window.observedAt, now.addingTimeInterval(-60), dateMode)
            }
            let caption = WidgetPresentation.smallWidgetCaption(window: window, now: now)
            XCTAssertEqual(caption.contains("age unknown"), dateMode == "undated", dateMode)
        }
    }

    func testMuseConfirmationRevalidatesWithoutRestampingMeasurement() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let iso = ISO8601DateFormatter()
        let measured = now.addingTimeInterval(-86_400)
        let confirmation = now.addingTimeInterval(-60)
        let reset = now.addingTimeInterval(3_600)
        for (stamp, expected) in [(iso.string(from: confirmation) as Any, true),
                                  (iso.string(from: now.addingTimeInterval(60)) as Any, false),
                                  (iso.string(from: measured.addingTimeInterval(-1)) as Any, false),
                                  ("not a date" as Any, false), (42 as Any, false)] {
            var weekly = wire("fixture:muse-assist:weekly", "muse-assist", "7d", 29,
                              "Weekly", stamp: iso.string(from: measured), reset: iso.string(from: reset))
            var extra = wire("fixture:muse-assist:extra", "muse-assist", "other", 81,
                             "Extra allowance", stamp: iso.string(from: measured), reset: iso.string(from: reset))
            extra.removeValue(forKey: "resetAt")
            weekly["confirmedAt"] = stamp
            extra["confirmedAt"] = stamp
            let parsed = WidgetPresentation.parseSnapshot(
                data: try JSONSerialization.data(withJSONObject: ["windows": [weekly, extra]]), now: now)
            let windows = try XCTUnwrap(parsed.first { $0.id == "muse-assist" }?.windows)
            XCTAssertEqual(windows.count, 2)
            XCTAssertEqual(Set(windows.compactMap(\.remainingPercent)), [29, 81])
            for window in windows {
                XCTAssertEqual(window.observedAt, measured)
                XCTAssertEqual(window.isFresh(now: now), expected)
            }
        }

        let weekly = CompanionWindowItem(id: "weekly", label: "Weekly", cadence: "7d",
            remainingPercent: 29, resetAt: reset, reportedAt: measured, confirmedAt: confirmation)
        let roundTrip = try JSONDecoder().decode(CompanionWindowItem.self, from: JSONEncoder().encode(weekly))
        XCTAssertEqual(roundTrip.reportedAt, measured)
        XCTAssertEqual(roundTrip.confirmedAt, confirmation)
        XCTAssertEqual(roundTrip.remainingPercent, 29)
        XCTAssertTrue(roundTrip.isFresh(now: now))
        XCTAssertNil(roundTrip.staleReadingCue(now: now))
        XCTAssertFalse(roundTrip.isFreshForSourceDiscrepancy(now: now))
        XCTAssertFalse(roundTrip.isFresh(now: reset))
        XCTAssertNil(QuotaFreshnessRule.validConfirmation(reset, measuredAt: measured,
                                                           resetAt: reset, now: reset))
    }

    func testReportedOnlyAntigravityDetailKeepsItsReadingDate() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let iso = ISO8601DateFormatter()
        let stamp = iso.string(from: now.addingTimeInterval(-60))
        let reset = iso.string(from: now.addingTimeInterval(3600))
        let pool = wire("antigravity:gemini:5h", "google-antigravity", "5h", 63,
                        "Gemini Models 5-hour", stamp: stamp, reset: reset)
        var detail = wire("gemini:argon", "google-antigravity", "5h", 50,
                          "Gemini Argon", model: "Argon", stamp: stamp, reset: reset)
        detail.removeValue(forKey: "occurredAt")
        let parsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: ["windows": [pool, detail]]), now: now)
        let window = try XCTUnwrap(parsed.first { $0.id == "antigravity-gemini" }?.detailWindows.first)
        XCTAssertEqual(window.observedAt, now.addingTimeInterval(-60))
        XCTAssertFalse(WidgetPresentation.smallWidgetCaption(window: window, now: now).contains("age unknown"))
    }

    /// The antigravity pool through the real parse path:  one Argon detail
    /// (never a duplicate), the exported pool rows winning the meters, and a
    /// spent detail never dragging the pool headline to zero.
    func testAntigravityPoolKeepsSingleArgonDetailAndHonestHeadline() throws {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let reset = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        let payload = [
            wire("claude:plan-metadata", "anthropic", nil, nil, "Plan Details", stamp: stamp, reset: reset),
            wire("raw:gemini:5h", "google-antigravity", "5h", 7, "Gemini 5-hour", stamp: stamp, reset: reset),
            wire("antigravity:gemini:5h", "google-antigravity", "5h", 63, "Gemini Models 5-hour", stamp: stamp, reset: reset),
            wire("antigravity:gemini:weekly", "google-antigravity", "7d", 1, "Gemini Models Weekly", stamp: stamp, reset: reset),
            wire("gemini:argon", "google-antigravity", "5h", 0, "Gemini Argon", model: "Argon", stamp: stamp, reset: reset),
        ]
        let parsed = WidgetPresentation.parseSnapshot(data: try JSONSerialization.data(withJSONObject: ["windows": payload]))
        let gemini = try XCTUnwrap(parsed.first { $0.id == "antigravity-gemini" })
        // The canonical exported row wins the five-hour meter.
        XCTAssertEqual(gemini.primaryWindows.map(\.remainingPercent), [63, 1])
        // Exactly one Argon detail row.
        XCTAssertEqual(gemini.detailWindows.map(\.label), ["Argon limit"])
        XCTAssertEqual(gemini.windows.filter { $0.id == "gemini:argon" }.count, 1)
        // The spent detail sits beside the pool:  the headline reads the
        // pool's own weekly (1), not the 0% detail, and nothing caps.
        XCTAssertEqual(gemini.remainingPercent, 1)
        XCTAssertNil(gemini.atCapWindow())
    }

    /// The antigravity-cli's Third-Party pool rows carry no window token at
    /// all:  the period lives only in the label ("Third-Party · 7-day
    /// window") and the model marker ("3p-weekly").  Exact matching never
    /// classified them, so both rows dropped out of the card and the phone
    /// rendered an empty 3rd-Party row beside Gemini while the Mac showed
    /// the pool.
    func testAntigravityThirdPartyPoolWithoutWindowTokenStillRenders() throws {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let reset5h = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        let reset7d = ISO8601DateFormatter().string(from: Date().addingTimeInterval(5 * 86_400))
        var fiveHour = wire("[\"producer\",\"Mac.Jays.Services\",\"3p-5h\"]", "google-antigravity", nil, 100,
                            "Third-Party · 5-hour window", model: "3p-5h", source: "antigravity-usage",
                            stamp: stamp, reset: reset5h)
        fiveHour["modelType"] = "3p-5h"
        fiveHour["via"] = "antigravity"
        var weekly = wire("[\"producer\",\"Mac.Jays.Services\",\"3p-weekly\"]", "google-antigravity", nil, 100,
                          "Third-Party · 7-day window", model: "3p-weekly", source: "antigravity-usage",
                          stamp: stamp, reset: reset7d)
        weekly["modelType"] = "3p-weekly"
        weekly["via"] = "antigravity"
        let parsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: ["windows": [fiveHour, weekly]]))
        let thirdParty = try XCTUnwrap(parsed.first { $0.id == "antigravity-third-party" })
        XCTAssertEqual(thirdParty.primaryWindows.map(\.cadenceToken), ["5h", "7d"],
                       "both token-less pool rows classify: \(thirdParty.windows.map { $0.label })")
        XCTAssertEqual(thirdParty.primaryWindows.map(\.remainingPercent), [100, 100])
        XCTAssertEqual(thirdParty.remainingPercent, 100)
    }

    /// Short model markers classify too:  a pool row whose label carries no
    /// window phrase still lands on its card through "3p-7d"/"3p-1w"/"3p-5hr"
    /// markers, while a longer token that merely contains a window-looking
    /// substring ("3p-15hrs") must not misclassify (kody: exact tokens,
    /// never substring matching).
    func testAntigravityThirdPartyShortMarkersAndSubstringGuard() throws {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let reset = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        func shortRow(_ marker: String, _ pct: Double) -> [String: Any] {
            var w = wire("[\"producer\",\"Mac.Jays.Services\",\"" + marker + "\"]", "google-antigravity", nil, pct,
                         "Third-Party", model: marker, source: "antigravity-usage",
                         stamp: stamp, reset: reset)
            w["modelType"] = marker
            w["via"] = "antigravity"
            return w
        }
        var spacedWeekly = shortRow("3p-x", 5)
        spacedWeekly["label"] = "Third-Party \u{00B7} 7 day window"
        var spacedFiveHour = shortRow("3p-y", 3)
        spacedFiveHour["label"] = "Third-Party \u{00B7} 5 hour window"
        var boundaryWeekly = shortRow("3p-day", 1)
        boundaryWeekly["label"] = "Third-Party \u{00B7} version 7"
        let parsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: ["windows": [shortRow("3p-7d", 80), shortRow("3p-1w", 70), shortRow("3p-5hr", 60), shortRow("3p-15hrs", 1), spacedWeekly, spacedFiveHour, boundaryWeekly]]))
        let thirdParty = try XCTUnwrap(parsed.first { $0.id == "antigravity-third-party" })
        XCTAssertEqual(thirdParty.primaryWindows.map(\.cadenceToken), ["5h", "7d"],
                       "short markers classify and the 15hrs impostor stays out: \(thirdParty.windows.map { $0.label })")
        // Most-urgent picks the lowest remaining:  the spaced rows at 5/3 win
        // ONLY if the space-separated labels classify, and the 15hrs impostor
        // at 1 wins the 7d slot if it wrongly classifies.  The boundary row
        // ("version 7" label + "3p-day" marker, also at 1) steals the 7d slot
        // only if a recombination spans the field boundary (kody).
        XCTAssertEqual(thirdParty.primaryWindows.map(\.remainingPercent), [3, 5],
                       "space-separated 7 day / 5 hour labels classify;  15hrs impostor stays out")
    }

    /// The Cursor row through the real widget parse path.
    ///
    /// Cursor has only the seven-day pool quota now (owner ruling 2026-11-09),
    /// so the widget reads it exactly as the Mac and the phone do:  one weekly
    /// meter, and no money meter standing in for a quota.

    /// Space-separated window phrases ("7 day", "5 hour") must classify the
    /// same way as the hyphenated forms.  Token-splitting would otherwise
    /// drop those rows from the Third-Party card (kody, PR #539).
    func testAntigravityThirdPartySpaceSeparatedWindowPhrases() throws {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let reset5h = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        let reset7d = ISO8601DateFormatter().string(from: Date().addingTimeInterval(5 * 86_400))
        func poolRow(_ label: String, _ marker: String, _ pct: Double, reset: String) -> [String: Any] {
            var w = wire("[\"producer\",\"Mac.Jays.Services\",\"" + marker + "\"]", "google-antigravity", nil, pct,
                         label, model: marker, source: "antigravity-usage",
                         stamp: stamp, reset: reset)
            w["modelType"] = marker
            w["via"] = "antigravity"
            return w
        }
        let parsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: ["windows": [
                poolRow("Third-Party · 5 hour window", "3p-pool", 60, reset: reset5h),
                poolRow("Third-Party · 7 day window", "3p-pool", 80, reset: reset7d),
            ]]))
        let thirdParty = try XCTUnwrap(parsed.first { $0.id == "antigravity-third-party" })
        XCTAssertEqual(thirdParty.primaryWindows.map(\.cadenceToken), ["5h", "7d"],
                       "space-separated phrases classify: \(thirdParty.windows.map { $0.label })")
    }

    func testTheCursorRowIsOneWeeklyMeterAndNoMoneyMeter() throws {
        let iso = ISO8601DateFormatter()
        let stamp = iso.string(from: Date())
        let reset = iso.string(from: Date().addingTimeInterval(2 * 86_400))
        let payload = [
            wire("local-mac:cursor:plan", "cursor", "weekly", 50, "Included plan",
                 stamp: stamp, reset: reset),
            wire("local-mac:cursor:billing", "cursor", "billing-cycle", nil, "Included plan",
                 stamp: stamp, reset: reset),
        ]
        let parsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: ["windows": payload]))
        let cursor = try XCTUnwrap(parsed.first { $0.id == "cursor" })
        XCTAssertEqual(cursor.primaryWindows.count, 1,
                       "the billing-cycle spend window is money, not a quota meter")
        XCTAssertEqual(cursor.primaryWindows.first?.cadenceToken, "7d",
                       "the pool's weekly allowance reads as a week")
        XCTAssertEqual(cursor.primaryWindows.first?.remainingPercent, 50)
    }

    /// A plan whose only reading is a dollar balance still shows it.
    ///
    /// The money window never takes a slot beside a real quota meter, so the
    /// Cursor row keeps exactly one weekly meter.  But when the dollar
    /// balance is all the plan has, the phone and the widget must show it
    /// rather than render an empty card:  the Mac drew it (Sentry review on
    /// this PR).
    func testAMoneyOnlyPlanStillShowsItsReading() throws {
        let iso = ISO8601DateFormatter()
        let stamp = iso.string(from: Date())
        let reset = iso.string(from: Date().addingTimeInterval(2 * 86_400))
        let payload = [
            wire("local-mac:cursor:billing", "cursor", "billing-cycle", nil, "Included plan",
                 stamp: stamp, reset: reset),
        ]
        let parsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: ["windows": payload]))
        let cursor = try XCTUnwrap(parsed.first { $0.id == "cursor" })
        XCTAssertEqual(cursor.primaryWindows.count, 1,
                       "a dollar balance is all this plan has, so the widget still shows it")
        XCTAssertEqual(cursor.primaryWindows.first?.rawWindowToken, "billing-cycle")

        // The phone card reads the same rule.
        let money = CompanionWindowItem(id: "billing", label: "Included plan", cadence: "billing-cycle",
                                        remainingPercent: nil,
                                        resetAt: Date().addingTimeInterval(3600),
                                        absoluteRemaining: 42, reportedAt: Date(),
                                        rawWindowToken: "billing-cycle")
        let phone = CompanionQuotaItem(id: "cursor", providerKey: "cursor", title: "Cursor", subtitle: nil,
                                       remainingPercent: nil, resetAt: nil, isExhausted: false,
                                       isAlarmEnabled: false, windows: [money])
        XCTAssertEqual(phone.cardShortWindow(scope: .allSources)?.window.id, "billing",
                       "the phone card must not render blank where the Mac draws a meter")
    }

    /// A spent sub-model detail never stands in for the pool on the
    /// single-bar row pick:  the small widget's controlling window is the
    /// pool's own most-urgent meter (the 1% weekly), not the 0% Argon
    /// detail (pixel: the small widget headlined "Gemini 5h 0%").
    func testSpentSubModelDetailNeverWinsControllingWindow() throws {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let reset = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        let payload = [
            wire("raw:gemini:5h", "google-antigravity", "5h", 7, "Gemini 5-hour", stamp: stamp, reset: reset),
            wire("antigravity:gemini:5h", "google-antigravity", "5h", 63, "Gemini Models 5-hour", stamp: stamp, reset: reset),
            wire("antigravity:gemini:weekly", "google-antigravity", "7d", 1, "Gemini Models Weekly", stamp: stamp, reset: reset),
            wire("gemini:argon", "google-antigravity", "5h", 0, "Gemini Argon", model: "Argon", stamp: stamp, reset: reset),
        ]
        let parsed = WidgetPresentation.parseSnapshot(data: try JSONSerialization.data(withJSONObject: ["windows": payload]))
        let gemini = try XCTUnwrap(parsed.first { $0.id == "antigravity-gemini" })
        XCTAssertEqual(gemini.controllingWindow()?.id, "antigravity:gemini:weekly")
        XCTAssertEqual(gemini.controllingWindow()?.remainingPercent, 1)
    }

    /// The generic path applies the same rule:  with a healthy plan and a
    /// spent Fable detail, the Anthropic headline and the single-bar pick
    /// both read the plan's own windows, not the detail (Kody, PR #389).
    func testGenericPathSpentDetailCapsNeitherHeadlineNorPick() throws {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let reset = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        let payload = [
            wire("claude:5h", "anthropic", "5h", 80, "Claude 5-hour", stamp: stamp, reset: reset),
            wire("claude:7d", "anthropic", "7d", 60, "Claude Weekly", stamp: stamp, reset: reset),
            wire("claude:fable", "anthropic", "7d", 0, "Claude Fable", model: "Fable", stamp: stamp, reset: reset),
        ]
        let parsed = WidgetPresentation.parseSnapshot(data: try JSONSerialization.data(withJSONObject: ["windows": payload]))
        let claude = try XCTUnwrap(parsed.first { $0.providerKey == "anthropic" })
        XCTAssertEqual(claude.remainingPercent, 60)
        XCTAssertFalse(claude.isExhausted)
        XCTAssertEqual(claude.controllingWindow()?.id, "claude:7d")
        XCTAssertEqual(claude.controllingWindow()?.remainingPercent, 60)
    }

    /// The qa3 wire capture (committed verbatim):  the MiniMax plan keeps its
    /// 5h and weekly rows, both video cadences stay as separate flagged rows,
    /// the reading-less unknown row earns no row, and Copilot keeps buckets.
    func testQA3WireFixtureMiniMaxRowsAndVideoFlags() throws {
        let fxNow = ISO8601DateFormatter().date(from: "2026-11-06T07:50:00Z")!
        let fxData = try Data(contentsOf: packageRoot.appendingPathComponent("Tests/Fixtures/qa3-wire-regression-fixture.json"))
        let fx = WidgetPresentation.parseSnapshot(data: fxData, now: fxNow)
        let minimax = try XCTUnwrap(fx.first { $0.providerKey.contains("minimax") || $0.id.contains("minimax") })
        let ids = minimax.windows.map { $0.id }
        let phone5h = "[\"producer\",\"4f938669-72f9-4386-8808-6408a031ab4d\",\"general\"]"
        let macWeekly = "[\"producer\",\"Mac.Jays.Services\",\"general\"]"
        let phoneVideo = "[\"producer\",\"4f938669-72f9-4386-8808-6408a031ab4d\",\"video\"]"
        let macVideo = "[\"producer\",\"Mac.Jays.Services\",\"video\"]"
        XCTAssertEqual(minimax.windows.count, 4, "5h plan, 7d plan, 1d video, 7d video: \(ids)")
        XCTAssertTrue(ids.contains(phone5h), "the fresher codecaps copy wins the merged 5h plan row: \(ids)")
        XCTAssertEqual(minimax.windows.first { $0.id == macWeekly }?.remainingPercent, 5)
        XCTAssertTrue(ids.contains(phoneVideo) && ids.contains(macVideo), "both video cadences keep rows: \(ids)")
        XCTAssertEqual(minimax.windows.filter { $0.isSupplementaryVideoQuota }.count, 2, "both video rows flagged")
        XCTAssertEqual(minimax.windows.filter { !$0.isSupplementaryVideoQuota }.count, 2, "exactly the two plan rows unflagged")
        XCTAssertEqual(minimax.dualWindows()?.window1.id, phone5h, "the pair opens on the plan 5h")
        XCTAssertEqual(minimax.dualWindows()?.window2.id, macWeekly, "the pair holds the plan weekly, never a video row")
        XCTAssertNil(minimax.atCapWindow(now: fxNow), "video rows never cap the plan")
        let copilot = try XCTUnwrap(fx.first { $0.providerKey.contains("copilot") || $0.id.contains("copilot") })
        XCTAssertEqual(copilot.windows.count, 3, "copilot buckets keep rows")
        XCTAssertTrue(copilot.windows.contains { $0.remainingPercent == 0 }, "the exhausted Premium row stays visible")
    }

    /// The qa6 wire captures:  a spent video pool never caps or outranks a
    /// live plan, a spent plan caps itself, and a video-only platform keeps
    /// its cap through the all-window fallback.
    func testQA6VideoCapStateExclusion() throws {
        let q6Now = ISO8601DateFormatter().date(from: "2026-11-06T10:30:00Z")!
        func load(_ name: String) throws -> [WidgetPlatformItem] {
            try WidgetPresentation.parseSnapshot(data: Data(contentsOf: packageRoot.appendingPathComponent("qa6-harness/" + name)), now: q6Now)
        }
        let phone5h = "[\"producer\",\"4f938669-72f9-4386-8808-6408a031ab4d\",\"general\"]"
        let macWeekly = "[\"producer\",\"Mac.Jays.Services\",\"general\"]"
        let phoneVideo = "[\"producer\",\"4f938669-72f9-4386-8808-6408a031ab4d\",\"video\"]"
        let q6a = try XCTUnwrap(load("qa6-a-spent-video-live-plan.json").first { $0.providerKey == "minimax" })
        XCTAssertEqual(q6a.windows.count, 4)
        XCTAssertEqual(q6a.windows.filter { $0.isSupplementaryVideoQuota }.count, 2)
        XCTAssertNil(q6a.atCapWindow(now: q6Now), "spent video must not cap a live plan")
        XCTAssertEqual(q6a.remainingPercent, 5, "headline derives from plan windows, not the spent video")
        XCTAssertFalse(q6a.isExhausted)
        XCTAssertEqual(q6a.dualWindows()?.window1.id, phone5h)
        XCTAssertEqual(q6a.controllingWindow(.mostUrgent)?.id, macWeekly)
        XCTAssertEqual(q6a.controllingWindow(.mostHeadroom)?.id, phone5h)
        let q6b = try XCTUnwrap(load("qa6-b-spent-plan-live-video.json").first { $0.providerKey == "minimax" })
        XCTAssertEqual(q6b.atCapWindow(now: q6Now)?.id, phone5h, "the spent plan 5h caps the platform")
        XCTAssertTrue(q6b.isExhausted)
        XCTAssertEqual(q6b.controllingWindow(.mostUrgent)?.id, phone5h)
        let q6c = try XCTUnwrap(load("qa6-c-video-only-spent.json").first { $0.providerKey == "minimax" })
        XCTAssertEqual(q6c.windows.count, 1)
        XCTAssertEqual(q6c.atCapWindow(now: q6Now)?.id, phoneVideo, "video-only fallback binds the video window")
        XCTAssertTrue(q6c.isExhausted)
    }

    /// A legacy/synced MiniMax `general` interval can carry a false `1d`
    /// cadence even though the provider's coding interval is five hours.
    /// Normalize that one identity in the actual widget parse path, retain
    /// the weekly plan window, and leave both video and unrelated daily quotas
    /// at one day.
    func testMiniMaxGeneralDailyAliasNormalizesOnlyCodingInterval() throws {
        let now = ISO8601DateFormatter().date(from: "2026-11-14T21:44:00Z")!
        let snapshot = try Data(contentsOf: packageRoot.appendingPathComponent(
            "Tests/Fixtures/minimax-legacy-interval-daily.json"))
        let parsed = WidgetPresentation.parseSnapshot(
            data: snapshot, now: now)
        let minimax = try XCTUnwrap(parsed.first { $0.providerKey == "minimax" })
        XCTAssertEqual(minimax.primaryWindows.count, 3)
        XCTAssertEqual(minimax.primaryWindows.map(\.cadenceToken), ["5h", "1d", "7d"])
        let pair = try XCTUnwrap(minimax.dualWindows())
        XCTAssertEqual(pair.window1.cadenceToken, "5h")
        XCTAssertEqual(pair.window2.cadenceToken, "7d")
        let video = try XCTUnwrap(minimax.windows.first(where: \.isSupplementaryVideoQuota))
        XCTAssertEqual(video.cadenceToken, "1d")
        XCTAssertEqual(minimax.primaryWindows.first(where: { $0.id == "mm:MiniMax-M2:daily" })?.cadenceToken, "1d")
        XCTAssertEqual(try XCTUnwrap(parsed.first { $0.providerKey == "anthropic" }?.primaryWindows.first).cadenceToken, "1d")
    }

    func testMiniMaxCodingModelTypeSurvivesAnEmptyModelIdAlias() throws {
        let now = Date()
        let iso = ISO8601DateFormatter()
        var row = wire("mm:opaque:interval", "minimax", "1d", 82, "Coding allowance",
                       model: " ", stamp: iso.string(from: now),
                       reset: iso.string(from: now.addingTimeInterval(4 * 3600)))
        row["modelType"] = "general"
        let parsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: ["windows": [row]]), now: now)
        XCTAssertEqual(parsed.first { $0.providerKey == "minimax" }?.primaryWindows.first?.cadenceToken, "5h")
    }

    /// The 2026-11-14 report, in the shapes producers emit now:  the Mac
    /// reader's own copies ride the app-group snapshot under their bare
    /// local ids (weekly token `1w`, no windowKey, no modelType), beside
    /// the collector's JSON-shaped copies.  MiniMax has no real 1d plan
    /// window, so the pair is the 5h and the 7d, the single bar is the
    /// weekly, and the video daily never stands in for either (owner
    /// 2026-11-14:  "the 7d bar only on small version of widget when there
    /// isn't a real 1d quota at all").
    func testMiniMaxMixedSnapshotShapesKeepFiveHourWeeklyPair() throws {
        let now = ISO8601DateFormatter().date(from: "2026-11-14T21:44:00Z")!
        let stamp = "2026-11-14T21:29:14.000Z"
        let reset5h = "2026-11-15T00:00:00.000Z"
        let reset7d = "2026-11-16T00:00:00.000Z"
        let payload = [
            wire("local-mac:minimax:general:interval", "minimax", "5h", 97, "5-hour window", model: "general", stamp: stamp, reset: reset5h),
            wire("local-mac:minimax:general:weekly", "minimax", "1w", 18, "7-day window", model: "general", stamp: stamp, reset: reset7d),
            wire("local-mac:minimax:video:interval", "minimax", "1d", 100, "Video", model: "video", stamp: stamp, reset: reset5h),
            wire("[\"producer\",\"4f938669-72f9-4386-8808-6408a031ab4d\",\"general\"]", "minimax", "5h", 96, "5-hour window", model: "general", stamp: stamp, reset: reset5h),
        ]
        let parsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: ["windows": payload]), now: now)
        let minimax = try XCTUnwrap(parsed.first { $0.providerKey == "minimax" })
        XCTAssertEqual(minimax.windows.filter { $0.isSupplementaryVideoQuota }.count, 1,
                       "only the video daily is flagged: \(minimax.windows.map { $0.id })")
        XCTAssertEqual(minimax.windows.count, 3,
                       "the two 5h copies merge into one row: \(minimax.windows.map { $0.id })")
        let pair = try XCTUnwrap(minimax.dualWindows(now: now))
        XCTAssertEqual(pair.window1.cadenceToken, "5h")
        XCTAssertEqual(pair.window2.cadenceToken, "7d")
        XCTAssertEqual(pair.window2.id, "local-mac:minimax:general:weekly")
        XCTAssertEqual(pair.window2.remainingPercent, 18)
        XCTAssertEqual(minimax.controllingWindow(.mostUrgent)?.id, "local-mac:minimax:general:weekly",
                       "the single-bar pick agrees with the pair's long slot")
    }

    /// The local reader's video daily (local-mac:minimax:video:interval)
    /// and the collector's bare "video" copy are one allowance:  they
    /// merge into a single supplementary row instead of rendering twice
    /// (kody, PR #524).
    func testMiniMaxLocalVideoMergesWithCollectorTwin() throws {
        let now = ISO8601DateFormatter().date(from: "2026-11-14T21:44:00Z")!
        let stamp = "2026-11-14T21:29:14.000Z"
        let reset5h = "2026-11-15T00:00:00.000Z"
        let resetDaily = "2026-11-15T21:29:14.000Z"
        let payload = [
            wire("local-mac:minimax:general:interval", "minimax", "5h", 97, "5-hour window", model: "general", stamp: stamp, reset: reset5h),
            wire("local-mac:minimax:video:interval", "minimax", "1d", 100, "Video", model: "video", stamp: stamp, reset: resetDaily),
            wire("[\"producer\",\"4f938669-72f9-4386-8808-6408a031ab4d\",\"video\"]", "minimax", "1d", 96, "Video", model: "video", stamp: stamp, reset: resetDaily),
        ]
        let parsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: ["windows": payload]), now: now)
        let minimax = try XCTUnwrap(parsed.first { $0.providerKey == "minimax" })
        XCTAssertEqual(minimax.windows.count, 2,
                       "the two video copies merge into one row: \(minimax.windows.map { $0.id })")
        XCTAssertEqual(minimax.windows.filter { $0.isSupplementaryVideoQuota }.count, 1,
                       "only the merged video row is flagged: \(minimax.windows.map { $0.id })")
    }

    /// A producer that ships the canonical alias itself (series
    /// "minimax:plan") keys on the same allowance as the general-family
    /// copies:  the prefix strip must not reduce it to a bare "plan" key
    /// no alias can produce, or the 5h allowance renders twice (kody,
    /// PR #524).
    func testMiniMaxCanonicalPlanSeriesMergesWithGeneralCopy() throws {
        let now = ISO8601DateFormatter().date(from: "2026-11-14T21:44:00Z")!
        let stamp = "2026-11-14T21:29:14.000Z"
        let reset5h = "2026-11-15T00:00:00.000Z"
        let reset7d = "2026-11-16T00:00:00.000Z"
        let payload = [
            wire("[\"producer\",\"4f938669-72f9-4386-8808-6408a031ab4d\",\"minimax:plan\"]", "minimax", "5h", 97, "5-hour window", model: "general", stamp: stamp, reset: reset5h),
            wire("[\"producer\",\"9e107d9d-372b-4c81-9a2a-111111111111\",\"general\"]", "minimax", "5h", 96, "5-hour window", model: "general", stamp: stamp, reset: reset5h),
            wire("[\"producer\",\"4f938669-72f9-4386-8808-6408a031ab4d\",\"minimax:general:weekly\"]", "minimax", "weekly", 18, "7-day window", model: "general", stamp: stamp, reset: reset7d),
        ]
        let parsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: ["windows": payload]), now: now)
        let minimax = try XCTUnwrap(parsed.first { $0.providerKey == "minimax" })
        XCTAssertEqual(minimax.windows.count, 2,
                       "the canonical-series 5h copy merges with the general copy: \(minimax.windows.map { $0.id })")
        let pair = try XCTUnwrap(minimax.dualWindows(now: now))
        XCTAssertEqual(pair.window1.cadenceToken, "5h")
        XCTAssertEqual(pair.window2.cadenceToken, "7d")
    }

    /// A producer that capitalizes its series ("Video",
    /// "Grok:Subscription") keys on the same allowance as its lowercase
    /// twin on both surfaces:  the base-series step returns the lowercased
    /// base, and the xAI comparison lowercases before matching, on the
    /// phone exactly as in the widget (kody, PR #524).
    @MainActor
    func testSeriesNormalizationLowercasesCapitalizedSeries() {
        XCTAssertEqual(
            WidgetPresentation.normalizedAllowanceSeries(providerKey: "minimax", series: "Video"),
            "video")
        XCTAssertEqual(
            CompanionQuotaModel.normalizedAllowanceSeries(providerKey: "minimax", series: "Video"),
            "video")
        XCTAssertEqual(
            WidgetPresentation.normalizedAllowanceSeries(providerKey: "xai", series: "Grok:Subscription"),
            "xai:subscription")
        XCTAssertEqual(
            CompanionQuotaModel.normalizedAllowanceSeries(providerKey: "xai", series: "Grok:Subscription"),
            "xai:subscription")
    }

    /// The pushed-series shape the current publisher emits (bucketIds
    /// `minimax:general`, `minimax:general:weekly`, `minimax:video`):  the
    /// Mac's interval copy and the collector's `general` copy are one
    /// allowance and merge, the weekly keeps its own row, and the pair is
    /// again the plan's 5h and 7d.
    func testMiniMaxPushedSeriesShapeMergesAndKeepsWeeklyPair() throws {
        let now = ISO8601DateFormatter().date(from: "2026-11-14T21:44:00Z")!
        let stamp = "2026-11-14T21:29:14.000Z"
        let reset5h = "2026-11-15T00:00:00.000Z"
        let reset7d = "2026-11-16T00:00:00.000Z"
        let macInterval = "[\"producer\",\"4f938669-72f9-4386-8808-6408a031ab4d\",\"minimax:general\"]"
        let macWeekly = "[\"producer\",\"4f938669-72f9-4386-8808-6408a031ab4d\",\"minimax:general:weekly\"]"
        let payload = [
            wire(macInterval, "minimax", "5h", 97, "5-hour window", model: "general", stamp: stamp, reset: reset5h),
            wire(macWeekly, "minimax", "weekly", 18, "7-day window", model: "general", stamp: stamp, reset: reset7d),
            wire("[\"producer\",\"4f938669-72f9-4386-8808-6408a031ab4d\",\"minimax:video\"]", "minimax", "1d", 100, "Video", model: "video", stamp: stamp, reset: reset5h),
            wire("[\"producer\",\"9e107d9d-372b-4c81-9a2a-111111111111\",\"general\"]", "minimax", "5h", 96, "5-hour window", model: "general", stamp: stamp, reset: reset5h),
        ]
        let parsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: ["windows": payload]), now: now)
        let minimax = try XCTUnwrap(parsed.first { $0.providerKey == "minimax" })
        XCTAssertEqual(minimax.windows.count, 3,
                       "the two interval copies merge into one row: \(minimax.windows.map { $0.id })")
        let pair = try XCTUnwrap(minimax.dualWindows(now: now))
        XCTAssertEqual(pair.window1.cadenceToken, "5h")
        XCTAssertEqual(pair.window2.cadenceToken, "7d")
        XCTAssertEqual(pair.window2.id, macWeekly)
        XCTAssertEqual(minimax.controllingWindow(.mostUrgent)?.id, macWeekly)
    }

    /// A video window whose identity fields were stripped before the
    /// widget saw it (the label rewrite the parse comments describe:  a
    /// "Hailuo" daily arriving as "1d window" with no model fields) is an
    /// unflagged 1d row, but it still never takes the long slot from the
    /// plan's real weekly while the weekly is the window nearest its cap.
    func testMiniMaxStrippedVideoIdentityNeverTakesWeeklySlot() throws {
        let now = ISO8601DateFormatter().date(from: "2026-11-14T21:44:00Z")!
        let stamp = "2026-11-14T21:29:14.000Z"
        let reset5h = "2026-11-15T00:00:00.000Z"
        let reset7d = "2026-11-16T00:00:00.000Z"
        let payload = [
            wire("[\"producer\",\"9e107d9d-372b-4c81-9a2a-111111111111\",\"general\"]", "minimax", "5h", 97, "5-hour window", model: "general", stamp: stamp, reset: reset5h),
            wire("[\"producer\",\"Mac.Jays.Services\",\"general\"]", "minimax", "weekly", 18, "general (weekly window)", model: "general", stamp: stamp, reset: reset7d),
            wire("[\"producer\",\"9e107d9d-372b-4c81-9a2a-111111111111\",\"video\"]", "minimax", "1d", 100, "1d window", stamp: stamp, reset: reset5h),
        ]
        let parsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: ["windows": payload]), now: now)
        let minimax = try XCTUnwrap(parsed.first { $0.providerKey == "minimax" })
        let pair = try XCTUnwrap(minimax.dualWindows(now: now))
        XCTAssertEqual(pair.window1.cadenceToken, "5h")
        XCTAssertEqual(pair.window2.cadenceToken, "7d",
                       "the stripped video daily must not displace the weekly")
        XCTAssertEqual(pair.window2.remainingPercent, 18)
    }

    /// CC-223:  Claude's two plan meters survive the widget parse path and
    /// pair as 5h with 7d, never as only the long window.
    func testCC223ClaudeFiveHourAndWeeklyPair() throws {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let resetShort = ISO8601DateFormatter().string(from: Date().addingTimeInterval(2 * 3600))
        let resetLong = ISO8601DateFormatter().string(from: Date().addingTimeInterval(4 * 86_400))
        let payload = [
            wire("claude:5h", "anthropic", "5h", 24, "Claude 5-hour", stamp: stamp, reset: resetShort),
            wire("claude:7d", "anthropic", "7d", 61, "Claude Weekly", stamp: stamp, reset: resetLong),
        ]
        let parsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: ["windows": payload]))
        let claude = try XCTUnwrap(parsed.first { $0.providerKey == "anthropic" })
        let pair = try XCTUnwrap(claude.dualWindows())
        XCTAssertEqual(pair.window1.cadenceToken, "5h")
        XCTAssertEqual(pair.window2.cadenceToken, "7d")
        XCTAssertEqual(pair.window1.remainingPercent, 24)
        XCTAssertEqual(pair.window2.remainingPercent, 61)
    }

    /// The qa4 capture:  one xAI subscription pool seen by two producers
    /// merges to one 7d row, the fresher phone copy winning.
    func testQA4XaiPoolMergesAcrossProducers() throws {
        let xaiNow = ISO8601DateFormatter().date(from: "2026-11-06T09:25:00Z")!
        let data = try Data(contentsOf: packageRoot.appendingPathComponent("Tests/Fixtures/qa4-xai-wire-counterexample.json"))
        let parsed = WidgetPresentation.parseSnapshot(data: data, now: xaiNow)
        let xai = try XCTUnwrap(parsed.first { $0.providerKey == "xai" })
        XCTAssertEqual(xai.windows.count, 1, "the two producer copies of one pool must merge")
        XCTAssertEqual(xai.windows.first?.id, "[\"producer\",\"4f938669-72f9-4386-8808-6408a031ab4d\",\"grok:subscription\"]")
        XCTAssertEqual(xai.windows.first?.remainingPercent, 79)
    }

    /// The phone's companion card model:  sub-model limits are expandable
    /// details beside the card, never headline meters;  a count-only extra
    /// shows its "N left" caption but fills no meter-pair slot (#360).
    func testCompanionCardDetailsAndCaptions() {
        let week = CompanionWindowItem(id: "weekly", label: "7-day", cadence: "7d", remainingPercent: 57,
                                       resetAt: Date().addingTimeInterval(3600), reportedAt: Date())
        let plan = CompanionWindowItem(id: "plan", label: "Plan", cadence: "Plan", remainingPercent: nil, resetAt: nil)
        let fable = CompanionWindowItem(id: "fable", label: "Fable limit", cadence: "7d", remainingPercent: 0,
                                        resetAt: Date().addingTimeInterval(3600), isSubModelLimit: true, reportedAt: Date())
        let phone = CompanionQuotaItem(id: "anthropic", providerKey: "anthropic", title: "Claude Code", subtitle: nil,
                                       remainingPercent: 0, resetAt: nil, isExhausted: false, isAlarmEnabled: false,
                                       windows: [plan, week, fable])
        XCTAssertEqual(phone.cardShortWindow(scope: .allSources)?.window.id, "weekly")
        XCTAssertNil(phone.cardLongWindow(scope: .allSources))
        XCTAssertEqual(phone.cardRemainingPercent(scope: .allSources), 57)
        XCTAssertTrue(phone.isExpandable)
        XCTAssertEqual(phone.cardDetailWindows(scope: .allSources).map(\.label), ["Fable limit"])

        let zero = WidgetWindowItem(id: "zero", label: "7-day", cadence: "7d", remainingPercent: 0, resetAt: nil)
        let countedExtra = WidgetWindowItem(id: "count-extra", label: "Other limit", cadence: "Other limit",
                                            remainingPercent: nil, resetAt: nil, isExtraAllowance: true,
                                            absoluteRemaining: 42)
        XCTAssertEqual(countedExtra.displayPercent, "42 left")
        let counted = WidgetPlatformItem(id: "counted", providerKey: "muse-assist", title: "Muse Assist",
                                         subtitle: "", remainingPercent: 0, resetAt: nil,
                                         windows: [zero, countedExtra])
        XCTAssertNil(counted.dualWindows(), "a count-only extra fills no meter-pair slot (QuotaWindowPairing, #360)")
    }

    /// A spent scoped pool (Codex's Code Review bucket) is not the plan's
    /// quota:  it earns no row, cannot cap the plan and cannot drag the
    /// headline - the phone's intake and the shared gate agree (PR #376,
    /// Kody review on this PR).  And a producer-scoped plan-metadata id is
    /// serialized JSON, so the metadata marker must match inside the id, not
    /// only at its tail.
    func testScopedPoolsAndJsonMetadataIdsStayOutOfIntake() throws {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let reset = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        // The id shape the fleet actually ships (qa3 wire fixture).
        let metadataJsonId = "[\"producer\",\"4f938669-72f9-4386-8808-6408a031ab4d\",\"minimax:plan-metadata\"]"
        let payload = [
            wire("openai:subscription", "openai", "5h", 62, "5-hour window", stamp: stamp, reset: reset),
            wire("openai:code-review", "openai", "7d", 0, "Code Review", stamp: stamp, reset: reset),
            wire(metadataJsonId, "minimax", nil, nil, "MiniMax quota", stamp: stamp, reset: reset),
        ]
        let parsed = WidgetPresentation.parseSnapshot(data: try JSONSerialization.data(withJSONObject: ["windows": payload]))
        let codex = try XCTUnwrap(parsed.first { $0.providerKey == "openai" })
        XCTAssertEqual(codex.windows.map(\.id), ["openai:subscription"])
        XCTAssertEqual(codex.remainingPercent, 62)
        XCTAssertNil(codex.atCapWindow())
        let minimax = parsed.first { $0.providerKey == "minimax" }
        XCTAssertTrue(minimax?.windows.isEmpty ?? true, "a JSON-shaped metadata id is a caption, not a window")
    }

    /// The phone's intake is the widget's contract twin:  a JSON-shaped
    /// plan-metadata id that carries a reset date must never become a phone
    /// window either (the reading-less drop only catches figure-less,
    /// reset-less rows).  Drives the phone's real intake predicate.
    @MainActor
    func testPhoneIntakeDropsJsonMetadataIds() throws {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let reset = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        let codingPlan = "[\"producer\",\"Mac.Jays.Services\",\"minimax:coding-plan\"]"
        let metadataJsonId = "[\"producer\",\"4f938669-72f9-4386-8808-6408a031ab4d\",\"minimax:plan-metadata\"]"
        let payload = [
            wire(codingPlan, "minimax", "5h", 78, "Coding plan (all models)", stamp: stamp, reset: reset),
            wire(metadataJsonId, "minimax", nil, nil, "MiniMax quota", stamp: stamp, reset: reset),
        ]
        let decoder = JSONDecoder()
        var newestDeadCopy: Date? = nil
        let admitted = try payload.map {
            try decoder.decode(CompanionQuotaModel.WireRawWindow.self, from: JSONSerialization.data(withJSONObject: $0))
        }.filter {
            CompanionQuotaModel.admitsToIntake($0, providerKey: "minimax", ownInstanceId: nil,
                                               now: Date(), newestDeadCopyObservedAt: &newestDeadCopy)
        }
        XCTAssertEqual(admitted.map(\.id), [codingPlan])
    }

    /// Two manifest groups can alias to one canonical key (the server's
    /// `muse` group and an added `muse-assist` group both canonicalize to
    /// muse-assist, the same aliasing the phone hit with zcode/glm and
    /// kimi/moonshot in CC-214).  The phone's parse keeps the first
    /// occurrence of each key;  the widget's parse built one platform per
    /// manifest entry, so the overview widgets rendered Muse Assist twice
    /// and the header counted both rows (owner, 2026-12-06).
    func testWidgetManifestAliasGroupsBuildOnePlatform() throws {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let reset = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3 * 86_400))
        let payload: [String: Any] = [
            "windows": [
                wire("muse:weekly", "muse-assist", "weekly", 60, "Free weekly limit",
                     stamp: stamp, reset: reset),
                wire("muse:extra", "muse-assist", nil, 81, "Additional tokens",
                     stamp: stamp, reset: reset),
                wire("[\"producer\",\"Mac.Jays.Services\",\"minimax:general\"]", "minimax", "5h", 99,
                     "5-hour window", model: "general", stamp: stamp, reset: reset),
                wire("[\"producer\",\"Mac.Jays.Services\",\"minimax:general:weekly\"]", "minimax", "weekly", 99,
                     "7-day window", model: "general", stamp: stamp, reset: reset),
            ],
            "providerGroups": [
                ["provider": "muse", "providerLabel": "Muse Assist"],
                ["provider": "muse-assist", "providerLabel": "Muse Assist"],
                ["provider": "minimax", "providerLabel": "MiniMax"],
            ],
        ]
        let parsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: payload))
        XCTAssertEqual(parsed.filter { $0.id == "muse-assist" }.count, 1,
                       "aliased manifest groups build one platform, not one per entry: \(parsed.map(\.id))")
        XCTAssertEqual(parsed.count, 2, "one Muse Assist and one MiniMax: \(parsed.map(\.id))")
        XCTAssertEqual(parsed.first { $0.id == "muse-assist" }?.windows.count, 2)
    }

    /// The widget edit sheet's Quotas picker is fed by this enumeration:
    /// every window of every parsed platform, in snapshot order, deduped
    /// by allowance identity.  A platform whose plan carries a 5-hour and
    /// a 7-day window (MiniMax's pushed series shape) must offer both in
    /// the picker, and Muse Assist must offer its weekly window and its
    /// extra allowance exactly once even when its platform was built from
    /// aliased manifest groups.
    func testWidgetQuotaPickerOffersEveryParsedWindow() throws {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let reset = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3 * 86_400))
        let payload: [String: Any] = [
            "windows": [
                wire("muse:weekly", "muse-assist", "weekly", 60, "Free weekly limit",
                     stamp: stamp, reset: reset),
                wire("muse:extra", "muse-assist", nil, 81, "Additional tokens",
                     stamp: stamp, reset: reset),
                wire("[\"producer\",\"Mac.Jays.Services\",\"minimax:general\"]", "minimax", "5h", 99,
                     "5-hour window", model: "general", stamp: stamp, reset: reset),
                wire("[\"producer\",\"Mac.Jays.Services\",\"minimax:general:weekly\"]", "minimax", "weekly", 99,
                     "7-day window", model: "general", stamp: stamp, reset: reset),
            ],
            "providerGroups": [
                ["provider": "muse", "providerLabel": "Muse Assist"],
                ["provider": "muse-assist", "providerLabel": "Muse Assist"],
                ["provider": "minimax", "providerLabel": "MiniMax"],
            ],
        ]
        let parsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: payload))
        let entities = WidgetQuotaQuery.quotaEntities(from: parsed)
        XCTAssertEqual(entities.filter { $0.title == "MiniMax" }.map(\.subtitle),
                       ["5-hour window", "7-day window"],
                       "both MiniMax plan windows are pickable")
        XCTAssertEqual(entities.filter { $0.title == "Muse Assist" }.map(\.subtitle),
                       ["Extra", "7-day window"],
                       "the extra allowance and the weekly window, once each")
        XCTAssertEqual(entities.count, 4, "no window lost, none duplicated: \(entities.map(\.id))")
    }

    // MARK: - Producer liveness (the Dec 20, 2026 screenshot shapes)

    /// The Muse Assist shape from the Dec 20, 2026 screenshot:  the weekly
    /// reading is days old, but the server sighted its producer minutes ago
    /// reporting the reading unchanged (`no_change`).  The companion counts
    /// that sighting toward freshness since #623; the widget dropped the
    /// two fields at decode, so the same row read stale here.  The sighting
    /// vouches for the reading without restamping it, and the same window
    /// with no sighting at all keeps the stale reading its timestamps earn.
    func testNoChangeSightingKeepsAnOldMuseReadingCurrent() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let iso = ISO8601DateFormatter()
        let measured = now.addingTimeInterval(-2 * 86_400)
        let reset = now.addingTimeInterval(3 * 86_400)
        let sighting = now.addingTimeInterval(-5 * 60)
        var weekly = wire("fixture:muse:weekly", "muse", "weekly", 71,
                          "Weekly limit", stamp: iso.string(from: measured), reset: iso.string(from: reset))
        weekly["producerInstanceId"] = "htch-runtime"
        weekly["producerLastSeenAt"] = iso.string(from: sighting)
        weekly["producerStatus"] = "no_change"
        let parsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: ["windows": [weekly]]), now: now)
        let window = try XCTUnwrap(parsed.flatMap(\.windows).first)
        XCTAssertEqual(window.producerLastSeenAt, sighting)
        XCTAssertEqual(window.producerStatus, "no_change")
        XCTAssertEqual(window.observedAt, measured)
        XCTAssertTrue(window.isFresh(now: now))
        XCTAssertFalse(window.isStale(now: now))

        var unsighted = weekly
        unsighted.removeValue(forKey: "producerLastSeenAt")
        unsighted.removeValue(forKey: "producerStatus")
        let reparsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: ["windows": [unsighted]]), now: now)
        let staleWindow = try XCTUnwrap(reparsed.flatMap(\.windows).first)
        XCTAssertNil(staleWindow.producerLastSeenAt)
        XCTAssertNil(staleWindow.producerStatus)
        XCTAssertFalse(staleWindow.isFresh(now: now))
        XCTAssertTrue(staleWindow.isStale(now: now))
    }

    /// The Muse Code shape from the same screenshot:  the last numeric
    /// reading is two days old, and the Mac producer has polled since,
    /// reporting it measured no usage in the current period (`no_usage`).
    /// A recent sighting like that is itself current information — the
    /// producer is alive and the allowance is untouched — so the row reads
    /// current; once the sighting itself ages out, the ordinary rules take
    /// the row back.
    func testNoUsageSightingKeepsAnOldMuseCodeReadingCurrent() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let iso = ISO8601DateFormatter()
        let measured = now.addingTimeInterval(-2 * 86_400)
        let reset = now.addingTimeInterval(12 * 3_600)
        var weekly = wire("fixture:muse-code:weekly", "muse-code", "weekly", 11,
                          "weekly", stamp: iso.string(from: measured), reset: iso.string(from: reset))
        weekly["producerInstanceId"] = "Mac.Jays.Services"
        weekly["producerStatus"] = "no_usage"

        weekly["producerLastSeenAt"] = iso.string(from: now.addingTimeInterval(-13 * 60))
        let parsed = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: ["windows": [weekly]]), now: now)
        let window = try XCTUnwrap(parsed.flatMap(\.windows).first)
        XCTAssertEqual(window.producerStatus, "no_usage")
        XCTAssertTrue(window.producerReportsNoUsage(now: now))
        XCTAssertEqual(window.observedAt, measured)
        XCTAssertTrue(window.isFresh(now: now))
        XCTAssertFalse(window.isStale(now: now))

        weekly["producerLastSeenAt"] = iso.string(from: now.addingTimeInterval(-2 * 86_400))
        let aged = WidgetPresentation.parseSnapshot(
            data: try JSONSerialization.data(withJSONObject: ["windows": [weekly]]), now: now)
        let agedWindow = try XCTUnwrap(aged.flatMap(\.windows).first)
        XCTAssertFalse(agedWindow.producerReportsNoUsage(now: now))
        XCTAssertFalse(agedWindow.isFresh(now: now))
        XCTAssertTrue(agedWindow.isStale(now: now))
    }

    /// A sighting vouches only under the companion's validation:  an
    /// `ok`/`no_change` sighting older than the reading itself, or one in
    /// the future, proves nothing, and any other status never vouches at
    /// all.  Each of these rows keeps the stale reading its timestamps earn.
    func testSightingsThatCannotVouchLeaveTheReadingStale() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let iso = ISO8601DateFormatter()
        let measured = now.addingTimeInterval(-2 * 86_400)
        let reset = now.addingTimeInterval(3 * 86_400)
        for (status, sighting) in [("ok", measured.addingTimeInterval(-3_600)),
                                   ("no_change", now.addingTimeInterval(3_600)),
                                   ("unavailable", now.addingTimeInterval(-5 * 60))] {
            var weekly = wire("fixture:muse:weekly", "muse", "weekly", 71,
                              "Weekly limit", stamp: iso.string(from: measured), reset: iso.string(from: reset))
            weekly["producerInstanceId"] = "htch-runtime"
            weekly["producerLastSeenAt"] = iso.string(from: sighting)
            weekly["producerStatus"] = status
            let parsed = WidgetPresentation.parseSnapshot(
                data: try JSONSerialization.data(withJSONObject: ["windows": [weekly]]), now: now)
            let window = try XCTUnwrap(parsed.flatMap(\.windows).first)
            XCTAssertFalse(window.isFresh(now: now), status)
            XCTAssertTrue(window.isStale(now: now), status)
        }
    }
}
