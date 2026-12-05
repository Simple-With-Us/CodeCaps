import XCTest
@testable import QuotaCore

/// Pins the reset alarm's rules (owner ruling 2026-09-30):
///
/// 1. A provider's LARGEST window fires every time it resets, even if usage
///    never came near the cap — a new week or month began.
/// 2. A SMALLER window fires on reset only if, in the period that just ended,
///    it hit the cap or came within 20% of it.
///
/// Plus the machinery that makes those rules safe to ship: the first reading
/// of a window never fires, a reset fires once and only once — across
/// restarts, repeated readings and two scopes reporting the same account —
/// and missing or late readings neither crash nor ring.
final class ResetAlarmTrackerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private let hour: TimeInterval = 3_600
    private let day: TimeInterval = 86_400

    // MARK: Fixtures

    private func reading(
        _ windowId: String,
        period: TimeInterval?,
        resetAt: Date?,
        remaining: Double?,
        observedAt: Date? = nil,
        provider: String = "anthropic",
        scope: String = "local",
        label: String? = nil
    ) -> ResetAlarmObservation {
        ResetAlarmObservation(
            scope: scope,
            providerId: provider,
            providerTitle: provider == "anthropic" ? "Claude" : provider,
            windowId: windowId,
            windowLabel: label ?? windowId,
            periodSeconds: period,
            resetAt: resetAt,
            remainingPercent: remaining,
            observedAt: observedAt)
    }

    /// A Claude-shaped provider: a 5h window and a 7d window.
    private func claude(
        at now: Date,
        fiveResetAt: Date,
        five: Double?,
        weekResetAt: Date,
        week: Double?,
        scope: String = "local"
    ) -> [ResetAlarmObservation] {
        [
            reading("5h", period: 5 * hour, resetAt: fiveResetAt, remaining: five, observedAt: now, scope: scope),
            reading("7d", period: 7 * day, resetAt: weekResetAt, remaining: week, observedAt: now, scope: scope),
        ]
    }

    // MARK: First reading

    func testTheVeryFirstReadingOfAWindowNeverFires() {
        var tracker = ResetAlarmTracker()
        // A first reading that would look like a reset in every other way.
        let events = tracker.process(claude(at: t0, fiveResetAt: t0 + 5 * hour, five: 100,
                                            weekResetAt: t0 + 7 * day, week: 100), now: t0)
        XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(tracker.state.windows.count, 2)
    }

    // MARK: Rule 1 — the largest window

    func testLargestWindowFiresOnEveryResetEvenWhenUsageNeverApproachedTheCap() {
        var tracker = ResetAlarmTracker()
        let weekEnd = t0 + 2 * hour
        _ = tracker.process(claude(at: t0, fiveResetAt: t0 + hour, five: 95,
                                   weekResetAt: weekEnd, week: 90), now: t0)

        let later = weekEnd + 10 * 60
        let events = tracker.process(claude(at: later, fiveResetAt: later + 5 * hour, five: 100,
                                            weekResetAt: weekEnd + 7 * day, week: 100), now: later)

        XCTAssertEqual(events.map(\.windowId), ["7d"], "only the week fires; the 5h never came near its cap")
        XCTAssertEqual(events.first?.reason, .newPeriod)
        XCTAssertEqual(events.first?.endedPeriodResetAt, weekEnd)
        XCTAssertEqual(events.first?.remainingPercent, 100)
    }

    func testAMonthlyPlanOnItsOwnIsTheLargestWindow() {
        var tracker = ResetAlarmTracker()
        let end = t0 + day
        _ = tracker.process([reading("plan", period: 30 * day, resetAt: end, remaining: 60,
                                     observedAt: t0, provider: "cursor", label: "1m")], now: t0)
        let later = end + hour
        let events = tracker.process([reading("plan", period: 30 * day, resetAt: end + 30 * day, remaining: 100,
                                              observedAt: later, provider: "cursor", label: "1m")], now: later)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.reason, .newPeriod)
        XCTAssertEqual(events.first?.windowLabel, "1m")
    }

    func testALoneWindowWithAnUnknownPeriodIsTheLargest() {
        var tracker = ResetAlarmTracker()
        let end = t0 + hour
        _ = tracker.process([reading("quota", period: nil, resetAt: end, remaining: 70,
                                     observedAt: t0, provider: "kimi")], now: t0)
        let later = end + hour
        let events = tracker.process([reading("quota", period: nil, resetAt: end + day, remaining: 100,
                                              observedAt: later, provider: "kimi")], now: later)
        XCTAssertEqual(events.map(\.reason), [.newPeriod])
    }

    // MARK: Rule 2 — smaller windows

    private func fiveHourResetEvents(minimumRemaining: Double) -> [ResetAlarmEvent] {
        var tracker = ResetAlarmTracker()
        let fiveEnd = t0 + 2 * hour
        let weekEnd = t0 + 5 * day
        _ = tracker.process(claude(at: t0, fiveResetAt: fiveEnd, five: 60, weekResetAt: weekEnd, week: 70), now: t0)
        let mid = t0 + hour
        _ = tracker.process(claude(at: mid, fiveResetAt: fiveEnd, five: minimumRemaining,
                                   weekResetAt: weekEnd, week: 65), now: mid)
        let later = fiveEnd + 5 * 60
        return tracker.process(claude(at: later, fiveResetAt: later + 5 * hour, five: 100,
                                      weekResetAt: weekEnd, week: 65), now: later)
    }

    func testSmallerWindowFiresWhenItCameWithinTwentyPercentOfItsCap() {
        let events = fiveHourResetEvents(minimumRemaining: 15)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.windowId, "5h")
        XCTAssertEqual(events.first?.reason, .nearCap(minimumRemaining: 15))
    }

    func testSmallerWindowFiresWhenItHitItsCap() {
        let events = fiveHourResetEvents(minimumRemaining: 0)
        XCTAssertEqual(events.first?.reason, .nearCap(minimumRemaining: 0))
    }

    func testExactlyTwentyPercentRemainingCounts() {
        XCTAssertEqual(fiveHourResetEvents(minimumRemaining: 20).count, 1)
    }

    func testSmallerWindowStaysQuietWhenItNeverCameWithinTwentyPercent() {
        XCTAssertTrue(fiveHourResetEvents(minimumRemaining: 21).isEmpty)
        XCTAssertTrue(fiveHourResetEvents(minimumRemaining: 60).isEmpty)
    }

    func testMinimumIsTheLowestReadingOfThePeriodNotTheLast() {
        var tracker = ResetAlarmTracker()
        let fiveEnd = t0 + 3 * hour
        let weekEnd = t0 + 5 * day
        _ = tracker.process(claude(at: t0, fiveResetAt: fiveEnd, five: 50, weekResetAt: weekEnd, week: 70), now: t0)
        _ = tracker.process(claude(at: t0 + hour, fiveResetAt: fiveEnd, five: 12,
                                   weekResetAt: weekEnd, week: 70), now: t0 + hour)
        // An unknown reading in between neither lowers nor clears the minimum.
        _ = tracker.process(claude(at: t0 + 2 * hour, fiveResetAt: fiveEnd, five: nil,
                                   weekResetAt: weekEnd, week: 70), now: t0 + 2 * hour)
        let later = fiveEnd + 60
        let events = tracker.process(claude(at: later, fiveResetAt: later + 5 * hour, five: 100,
                                            weekResetAt: weekEnd, week: 70), now: later)
        XCTAssertEqual(events.first?.reason, .nearCap(minimumRemaining: 12))
    }

    func testSmallerWindowStillFiresWhileALargerWindowIsAtItsCap() {
        // Owner rule 2 as written: nothing but the window's own minimum decides.
        // A spent week does not silence the 5h window's reset.
        var tracker = ResetAlarmTracker()
        let fiveEnd = t0 + hour
        let weekEnd = t0 + 3 * day
        _ = tracker.process(claude(at: t0, fiveResetAt: fiveEnd, five: 0, weekResetAt: weekEnd, week: 0), now: t0)
        let later = fiveEnd + 60
        let events = tracker.process(claude(at: later, fiveResetAt: later + 5 * hour, five: 100,
                                            weekResetAt: weekEnd, week: 0), now: later)
        XCTAssertEqual(events.map(\.windowId), ["5h"])
        XCTAssertEqual(events.first?.reason, .nearCap(minimumRemaining: 0))
    }

    func testAModelOnlyWeeklyAtItsCapDoesNotSilenceTheFiveHourWindow() {
        // Claude reports a 7d window per model family beside the overall one.
        // The Sonnet cap can be spent while Claude is perfectly usable.
        var tracker = ResetAlarmTracker()
        let fiveEnd = t0 + hour
        let weekEnd = t0 + 4 * day
        func batch(at now: Date, five: Double, fiveReset: Date) -> [ResetAlarmObservation] {
            [
                reading("5h", period: 5 * hour, resetAt: fiveReset, remaining: five, observedAt: now),
                reading("7d", period: 7 * day, resetAt: weekEnd, remaining: 60, observedAt: now),
                reading("7d_sonnet", period: 7 * day, resetAt: weekEnd, remaining: 0, observedAt: now),
            ]
        }
        _ = tracker.process(batch(at: t0, five: 10, fiveReset: fiveEnd), now: t0)
        let later = fiveEnd + 60
        let events = tracker.process(batch(at: later, five: 100, fiveReset: later + 5 * hour), now: later)
        XCTAssertEqual(events.map(\.windowId), ["5h"])
    }

    func testAnotherModelsWeeklyAtItsCapDoesNotSilenceAModelsIntervalWindow() {
        // MiniMax reports an interval and a weekly window per model.
        var tracker = ResetAlarmTracker()
        let intervalEnd = t0 + hour
        let weekEnd = t0 + 4 * day
        func batch(at now: Date, intervalB: Double, intervalReset: Date) -> [ResetAlarmObservation] {
            [
                reading("A:weekly", period: 7 * day, resetAt: weekEnd, remaining: 0, observedAt: now, provider: "minimax"),
                reading("A:interval", period: 5 * hour, resetAt: intervalReset, remaining: 70, observedAt: now, provider: "minimax"),
                reading("B:weekly", period: 7 * day, resetAt: weekEnd, remaining: 50, observedAt: now, provider: "minimax"),
                reading("B:interval", period: 5 * hour, resetAt: intervalReset, remaining: intervalB, observedAt: now, provider: "minimax"),
            ]
        }
        _ = tracker.process(batch(at: t0, intervalB: 5, intervalReset: intervalEnd), now: t0)
        let later = intervalEnd + 60
        let events = tracker.process(batch(at: later, intervalB: 100, intervalReset: later + 5 * hour), now: later)
        XCTAssertTrue(events.contains { $0.windowId == "B:interval" }, "model B's interval came within 20% and reset")
    }

    func testBothWindowsResettingTogetherFireLargestFirst() {
        var tracker = ResetAlarmTracker()
        let end = t0 + hour
        _ = tracker.process(claude(at: t0, fiveResetAt: end, five: 4, weekResetAt: end, week: 30), now: t0)
        let later = end + 60
        let events = tracker.process(claude(at: later, fiveResetAt: later + 5 * hour, five: 100,
                                            weekResetAt: end + 7 * day, week: 100), now: later)
        XCTAssertEqual(events.map(\.windowId), ["7d", "5h"])
    }

    func testARefreshThatMissesTheWeeklyWindowDoesNotPromoteTheFiveHourWindow() {
        var tracker = ResetAlarmTracker()
        let fiveEnd = t0 + hour
        _ = tracker.process(claude(at: t0, fiveResetAt: fiveEnd, five: 80,
                                   weekResetAt: t0 + 4 * day, week: 70), now: t0)
        let later = fiveEnd + 60
        // Only the 5h window comes back this time.
        let events = tracker.process([reading("5h", period: 5 * hour, resetAt: later + 5 * hour,
                                              remaining: 100, observedAt: later)], now: later)
        XCTAssertTrue(events.isEmpty, "the 5h window is still the smaller window and never came near its cap")
    }

    // MARK: Once and only once

    func testTheSameResetNeverFiresTwice() {
        var tracker = ResetAlarmTracker()
        let weekEnd = t0 + hour
        _ = tracker.process(claude(at: t0, fiveResetAt: t0 + hour, five: 90,
                                   weekResetAt: weekEnd, week: 50), now: t0)
        let later = weekEnd + 60
        let next = claude(at: later, fiveResetAt: later + 5 * hour, five: 100,
                          weekResetAt: weekEnd + 7 * day, week: 100)
        XCTAssertEqual(tracker.process(next, now: later).count, 1)

        // The same readings again, and again with a few seconds of jitter.
        XCTAssertTrue(tracker.process(next, now: later + 300).isEmpty)
        let jittered = claude(at: later + 600, fiveResetAt: later + 5 * hour + 20, five: 99,
                              weekResetAt: weekEnd + 7 * day + 20, week: 99)
        XCTAssertTrue(tracker.process(jittered, now: later + 600).isEmpty)
    }

    func testRestartKeepsAPendingResetAndDoesNotRefireIt() {
        // Before the restart: the 5h window reaches 8% in its period.
        var before = ResetAlarmTracker()
        let fiveEnd = t0 + hour
        let weekEnd = t0 + 4 * day
        _ = before.process(claude(at: t0, fiveResetAt: fiveEnd, five: 8, weekResetAt: weekEnd, week: 60), now: t0)
        let saved = before.state.encoded()
        XCTAssertNotNil(saved)

        // The app is down while the window resets.  After the relaunch the
        // first reading reveals the reset, and it still fires, once.
        var afterRelaunch = ResetAlarmTracker(state: ResetAlarmTrackerState.decoded(from: saved))
        let later = fiveEnd + 2 * hour
        let readings = claude(at: later, fiveResetAt: later + 5 * hour, five: 100, weekResetAt: weekEnd, week: 60)
        let fired = afterRelaunch.process(readings, now: later)
        XCTAssertEqual(fired.map(\.windowId), ["5h"])
        XCTAssertEqual(fired.first?.reason, .nearCap(minimumRemaining: 8))

        // A second relaunch (a Sparkle update, say) sees the same readings.
        var secondRelaunch = ResetAlarmTracker(state: ResetAlarmTrackerState.decoded(from: afterRelaunch.state.encoded()))
        XCTAssertTrue(secondRelaunch.process(readings, now: later + 60).isEmpty)
    }

    func testCorruptSavedStateStartsEmptyAndDoesNotFire() {
        var tracker = ResetAlarmTracker(state: ResetAlarmTrackerState.decoded(from: Data("not json".utf8)))
        XCTAssertTrue(tracker.state.windows.isEmpty)
        XCTAssertTrue(tracker.process(claude(at: t0, fiveResetAt: t0 + hour, five: 0,
                                             weekResetAt: t0 + day, week: 0), now: t0).isEmpty)
    }

    func testTheSameResetReportedByThisMacAndTheFleetRingsOnce() {
        var tracker = ResetAlarmTracker()
        let weekEnd = t0 + hour
        _ = tracker.process(claude(at: t0, fiveResetAt: t0 + hour, five: 90, weekResetAt: weekEnd, week: 40)
            + claude(at: t0, fiveResetAt: t0 + hour, five: 90, weekResetAt: weekEnd + 30, week: 40, scope: "fleet:mini"),
            now: t0)
        let later = weekEnd + 60
        let events = tracker.process(
            claude(at: later, fiveResetAt: later + 5 * hour, five: 100, weekResetAt: weekEnd + 7 * day, week: 100)
            + claude(at: later, fiveResetAt: later + 5 * hour, five: 100, weekResetAt: weekEnd + 7 * day, week: 100,
                     scope: "fleet:mini"),
            now: later)
        XCTAssertEqual(events.count, 1, "one account, one reset, one alarm")
    }

    func testTwoAccountsOnTwoMachinesFireSeparately() {
        var tracker = ResetAlarmTracker()
        let localWeekEnd = t0 + hour
        let fleetWeekEnd = t0 + 2 * hour
        _ = tracker.process(claude(at: t0, fiveResetAt: t0 + hour, five: 90, weekResetAt: localWeekEnd, week: 40)
            + claude(at: t0, fiveResetAt: t0 + hour, five: 90, weekResetAt: fleetWeekEnd, week: 40, scope: "fleet:mini"),
            now: t0)
        let later = fleetWeekEnd + 60
        let events = tracker.process(
            claude(at: later, fiveResetAt: later + 5 * hour, five: 100, weekResetAt: localWeekEnd + 7 * day, week: 100)
            + claude(at: later, fiveResetAt: later + 5 * hour, five: 100, weekResetAt: fleetWeekEnd + 7 * day, week: 100,
                     scope: "fleet:mini"),
            now: later)
        XCTAssertEqual(Set(events.map(\.scope)), ["local", "fleet:mini"])
    }

    // MARK: Detecting a reset

    func testResetIsDetectedWhenTheOldResetPassedAndRemainingRoseWithoutANewResetTime() {
        var tracker = ResetAlarmTracker()
        let fiveEnd = t0 + hour
        let weekEnd = t0 + 4 * day
        _ = tracker.process(claude(at: t0, fiveResetAt: fiveEnd, five: 5, weekResetAt: weekEnd, week: 60), now: t0)

        // The reader has not published the next reset yet, but the percentage
        // is back up and the old reset time is behind us.
        let later = fiveEnd + 10 * 60
        let events = tracker.process([
            reading("5h", period: 5 * hour, resetAt: nil, remaining: 100, observedAt: later),
            reading("7d", period: 7 * day, resetAt: weekEnd, remaining: 60, observedAt: later),
        ], now: later)
        XCTAssertEqual(events.map(\.windowId), ["5h"])

        // When the next reset time does arrive, it is adopted, not re-announced.
        let next = later + 5 * 60
        XCTAssertTrue(tracker.process(claude(at: next, fiveResetAt: next + 5 * hour, five: 100,
                                             weekResetAt: weekEnd, week: 60), now: next).isEmpty)
    }

    func testMidWindowResetFiresWhenQuotaSurgesOrJumpsToFullBeforePeriodEnd() {
        var tracker = ResetAlarmTracker()
        let fiveEnd = t0 + 4 * hour
        let weekEnd = t0 + 4 * day
        _ = tracker.process(claude(at: t0, fiveResetAt: fiveEnd, five: 75, weekResetAt: weekEnd, week: 60), now: t0)

        // 30 minutes in (reset still 3.5h away): surged from under 80% to >= 95%
        let mid1 = t0 + 30 * 60
        let events1 = tracker.process(claude(at: mid1, fiveResetAt: fiveEnd, five: 96, weekResetAt: weekEnd, week: 60), now: mid1)
        XCTAssertEqual(events1.map(\.windowId), ["5h"])

        // Drops to 15%, then jumps to 100% mid-window
        let mid2 = t0 + 60 * 60
        _ = tracker.process(claude(at: mid2, fiveResetAt: fiveEnd, five: 15, weekResetAt: weekEnd, week: 60), now: mid2)

        let mid3 = t0 + 70 * 60
        let events2 = tracker.process(claude(at: mid3, fiveResetAt: fiveEnd, five: 100, weekResetAt: weekEnd, week: 60), now: mid3)
        XCTAssertEqual(events2.map(\.windowId), ["5h"])
    }

    func testAStaleResetTimeRepeatedAfterADetectedResetIsNotASecondReset() {
        var tracker = ResetAlarmTracker()
        let fiveEnd = t0 + hour
        let weekEnd = t0 + 4 * day
        _ = tracker.process(claude(at: t0, fiveResetAt: fiveEnd, five: 5, weekResetAt: weekEnd, week: 60), now: t0)
        let later = fiveEnd + 10 * 60
        // The reader keeps echoing the stale reset time with a fresh percentage.
        let stale = claude(at: later, fiveResetAt: fiveEnd, five: 100, weekResetAt: weekEnd, week: 60)
        XCTAssertEqual(tracker.process(stale, now: later).count, 1)
        XCTAssertTrue(tracker.process(claude(at: later + 60, fiveResetAt: fiveEnd, five: 97,
                                             weekResetAt: weekEnd, week: 60), now: later + 60).isEmpty)
        let next = later + 120
        XCTAssertTrue(tracker.process(claude(at: next, fiveResetAt: next + 5 * hour, five: 96,
                                             weekResetAt: weekEnd, week: 60), now: next).isEmpty)
    }

    func testResetTimeJitterNeverAddsUpToAReset() {
        var tracker = ResetAlarmTracker()
        var fiveEnd = t0 + 4 * hour
        let weekEnd = t0 + 3 * day
        var now = t0
        for _ in 0..<40 {
            fiveEnd += 30  // "now plus the seconds left", computed a little late each time
            let events = tracker.process(claude(at: now, fiveResetAt: fiveEnd, five: 3,
                                                weekResetAt: weekEnd, week: 50), now: now)
            XCTAssertTrue(events.isEmpty)
            now += 60
        }
    }

    func testARollingResetThatCreepsForwardWhileTheMacSleepsIsNotAReset() {
        var tracker = ResetAlarmTracker()
        let weekEnd = t0 + 3 * day
        _ = tracker.process(claude(at: t0, fiveResetAt: t0 + 4 * hour, five: 10,
                                   weekResetAt: weekEnd, week: 50), now: t0)
        // An hour asleep; a rolling window's reset moved an hour later.
        let woke = t0 + hour
        XCTAssertTrue(tracker.process(claude(at: woke, fiveResetAt: t0 + 5 * hour, five: 10,
                                             weekResetAt: weekEnd + hour, week: 50), now: woke).isEmpty)
    }

    // MARK: - Vendor restores that do not land at 100%

    /// On 2026-10-04 both Cursor and Grok Bot had their quota restored
    /// mid-cycle and neither rang.  Reproduced here from the numbers in the
    /// live tracker state: Cursor's included plan went 15.08% to 89.02% and
    /// Grok Bot's weekly went 52.45% to 91.96%, in both cases with the period
    /// end left exactly where it was.
    ///
    /// The old rule only fired when a restore landed at 95% or above, so a
    /// vendor that gives back a partial allowance looked like ordinary drift.
    /// A fixed-period window cannot regain quota inside its own period, so a
    /// large rise is the signal and the level it lands at is not.
    ///
    /// Owner ruling 2026-10-20 supersedes the last sentence.  A rise is still
    /// detected and still alarms, but the level it lands at now decides the
    /// name: at or above `vendorRestoreLevel` it is a vendor reset, below it a
    /// change of plan is the likelier reason.  The same numbers as before are
    /// used, because they are the ones that were argued about: a restore that
    /// comes back to 89% now reads as a plan change, and 95% would not.
    func testARestoreThatLandsBelow95PercentIsReportedAsAPlanChange() {
        var tracker = ResetAlarmTracker()
        // Cursor: a 30-day billing cycle, thirteen days left when it was restored.
        let cursorEnd = t0 + 13 * day
        _ = tracker.process(
            [reading("plan", period: 30 * day, resetAt: cursorEnd, remaining: 15.08, observedAt: t0, provider: "cursor")],
            now: t0)

        let cursorLater = t0 + 4 * hour
        let cursorEvents = tracker.process(
            [reading("plan", period: 30 * day, resetAt: cursorEnd, remaining: 89.02, observedAt: cursorLater, provider: "cursor")],
            now: cursorLater)
        XCTAssertEqual(cursorEvents.map(\.windowId), ["plan"], "A mid-cycle rise is still detected.")
        XCTAssertEqual(cursorEvents.first?.isVendorReset, false, "89% is below the level a vendor reset has to reach.")
        XCTAssertEqual(cursorEvents.first?.isPlanChange, true, "A rise that lands below the level is a likely plan change.")
    }

    func testAPartialRestoreOfEverySizeIsDetected() {
        // 56.45% to 91.96% is a 35-point rise that never reaches 95%.
        var tracker = ResetAlarmTracker()
        let weekEnd = t0 + 5 * day
        _ = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: weekEnd, remaining: 56.45, observedAt: t0, provider: "grok-bot")],
            now: t0)

        let later = t0 + 3 * hour
        let events = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: weekEnd, remaining: 91.96, observedAt: later, provider: "grok-bot")],
            now: later)
        XCTAssertEqual(events.map(\.windowId), ["weekly"])
        XCTAssertEqual(events.first?.isPlanChange, true, "It landed at 91.96%, below the vendor-reset level.")
        XCTAssertEqual(events.first?.isVendorReset, false)
    }

    func testReusedWindowIdWithChangedCadenceStartsANewBaseline() {
        var tracker = ResetAlarmTracker()
        let intervalEnd = t0 + 3 * hour
        _ = tracker.process(
            [reading("general", period: 5 * hour, resetAt: intervalEnd, remaining: 80,
                     observedAt: t0, provider: "minimax", label: "5h")],
            now: t0)

        let switchedAt = t0 + hour
        let weeklyEnd = t0 + 6 * day
        let switched = tracker.process(
            [reading("general", period: 7 * day, resetAt: weeklyEnd, remaining: 75,
                     observedAt: switchedAt, provider: "minimax", label: "7d")],
            now: switchedAt)

        XCTAssertTrue(switched.isEmpty, "A reused ID with a new cadence is a new baseline, not a reset.")
        let key = ResetAlarmTracker.windowKey(scope: "local", providerId: "minimax", windowId: "general")
        XCTAssertEqual(tracker.state.windows[key]?.periodSeconds, 7 * day)
        XCTAssertEqual(tracker.state.windows[key]?.periodResetAt, weeklyEnd)
        XCTAssertEqual(tracker.state.windows[key]?.minimumRemaining, 75)
        XCTAssertEqual(tracker.state.windows[key]?.lastRemaining, 75)

        let scheduledAt = weeklyEnd + hour
        let scheduled = tracker.process(
            [reading("general", period: 7 * day, resetAt: weeklyEnd + 7 * day, remaining: 100,
                     observedAt: scheduledAt, provider: "minimax", label: "7d")],
            now: scheduledAt)
        XCTAssertEqual(scheduled.map(\.reason), [.newPeriod], "A later weekly rollover with quota restored remains a scheduled reset.")
    }

    func testPreEndResetTimeCorrectionWithoutQuotaRiseIsNotAnAlarm() {
        for remaining in [75.0, 65.0] {
            var tracker = ResetAlarmTracker()
            let initialEnd = t0 + 7 * day
            _ = tracker.process(
                [reading("weekly", period: 7 * day, resetAt: initialEnd, remaining: 75,
                         observedAt: t0, provider: "minimax", label: "7d")],
                now: t0)

            let correctedAt = t0 + day
            // Within the period-share bound:  half the weekly period is the
            // decisive-move bar (CC-215),  so a one-day correction stays a
            // quiet correction while a move past it is a vendor reset.
            let correctedEnd = initialEnd + day
            let events = tracker.process(
                [reading("weekly", period: 7 * day, resetAt: correctedEnd, remaining: remaining,
                         observedAt: correctedAt, provider: "minimax", label: "7d")],
                now: correctedAt)

            XCTAssertTrue(events.isEmpty, "A forward time correction without quota restoration must not announce a reset.")
            let key = ResetAlarmTracker.windowKey(scope: "local", providerId: "minimax", windowId: "weekly")
            XCTAssertEqual(tracker.state.windows[key]?.periodResetAt, correctedEnd)
            XCTAssertEqual(tracker.state.windows[key]?.minimumRemaining, min(75, remaining))
            XCTAssertEqual(tracker.state.windows[key]?.lastRemaining, remaining)
        }
    }

    /// A rise is only new evidence when the period end holds still.  When the
    /// end moves in step with the poll gap and the quota climbs back, that is
    /// the rolling-window signature, and CC-215 (owner ruling 2026-11-07,
    /// #378) deliberately reads it as a window rolling, not an early reset —
    /// the end holding still is what marks the real restore.
    func testARiseWhosePeriodEndSlidesWithTheClockIsSilentLikeARollingWindow() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * day
        _ = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end, remaining: 56.45, observedAt: t0, provider: "grok-bot")],
            now: t0)

        let later = t0 + 3 * hour
        let events = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end + 3 * hour, remaining: 91.96, observedAt: later, provider: "grok-bot")],
            now: later)
        XCTAssertTrue(events.isEmpty,
                      "an end that slides with the clock plus a climb is a rolling window, not a restore")
    }

    /// A large rise inside the drift tolerance is still the end holding still:
    /// a provider recomputing "now plus the seconds left" jitters by seconds.
    func testAHandedBackQuotaIsDetectedDespiteResetTimeJitter() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * day
        _ = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end, remaining: 15.0, observedAt: t0, provider: "grok-bot")],
            now: t0)
        let later = t0 + hour
        let events = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end + 60, remaining: 89.0, observedAt: later, provider: "grok-bot")],
            now: later)
        XCTAssertEqual(events.map(\.windowId), ["weekly"])
        XCTAssertEqual(events.first?.isPlanChange, true, "It landed at 89%, so the name is a plan change.")
    }

    /// Small drift is still drift, not a restore.
    func testASmallMidWindowRiseIsNotAReset() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * day
        _ = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end, remaining: 88.0, observedAt: t0, provider: "grok-bot")],
            now: t0)
        let later = t0 + 20 * 60
        XCTAssertTrue(tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end, remaining: 91.0, observedAt: later, provider: "grok-bot")],
            now: later).isEmpty)
    }

    /// Found in review on PR #153: a rolling window at the app's real 300s
    /// refresh cadence slid its period end five minutes per poll, which sat
    /// inside the old fixed 15-minute tolerance.  So a rolling window whose
    /// usage aged out by 30 points or more satisfied both halves of the rule
    /// and was announced as a vendor reset.
    ///
    /// The harm went further than a wrong notification: a detected reset
    /// overwrites the low-water mark, which is the only record of how close the
    /// window got, so the genuine near-cap alarm at the next period end would
    /// have been silenced.
    func testARollingWindowThatSlidesItsEndEveryRefreshIsNotAVendorRestore() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * day
        // Two quiet polls, five minutes apart, each sliding the end five minutes
        // forward — a reader reporting "resets in N seconds" recomputed from the
        // current time.  Then one poll sees a 35-point rise as a burst of usage
        // ages out.  35 clears the 30-point bar, so only the "end held still"
        // half of the rule stands between this and a bogus vendor reset.
        _ = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end, remaining: 15.0, observedAt: t0, provider: "grok-bot")],
            now: t0)
        let poll1 = t0 + 5 * 60
        _ = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end + 5 * 60, remaining: 15.0, observedAt: poll1, provider: "grok-bot")],
            now: poll1)
        let poll2 = t0 + 10 * 60
        let events = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end + 10 * 60, remaining: 50.0, observedAt: poll2, provider: "grok-bot")],
            now: poll2)
        XCTAssertTrue(events.isEmpty, "A period end that slides with the clock is rolling, not a restore.")

        // And the low-water mark survives, so the near-cap alarm can still fire.
        let key = ResetAlarmTracker.windowKey(scope: "local", providerId: "grok-bot", windowId: "weekly")
        XCTAssertEqual(tracker.state.windows[key]?.minimumRemaining, 15.0)
    }

    /// A real vendor restore is still detected at every refresh cadence.
    /// Found in review on PR #153: bounding the tolerance by the poll gap meant
    /// a held end was judged more strictly the more often the owner refreshed,
    /// so the same restore could fire at a slow cadence and be dropped at a
    /// fast one.  "Held still" is now a flat bound, which makes an end that did
    /// not move classify identically whether the gap was 30 seconds or an hour.
    ///
    /// The slide test that backs it up is deliberately a ratio — that is the
    /// only way to recognise a sliding end at all, and it necessarily compares
    /// against elapsed time.  What is guaranteed here is the guarantee that
    /// matters: a genuine restore is never dropped because of refresh timing.
    func testARealRestoreIsDetectedAtEveryRefreshCadence() {
        for gap in [30.0, 300.0, 3_600.0] {
            var tracker = ResetAlarmTracker()
            let end = t0 + 5 * day
            _ = tracker.process(
                [reading("weekly", period: 7 * day, resetAt: end, remaining: 15.0, observedAt: t0, provider: "grok-bot")],
                now: t0)
            let later = t0 + gap
            let events = tracker.process(
                [reading("weekly", period: 7 * day, resetAt: end, remaining: 100.0, observedAt: later, provider: "grok-bot")],
                now: later)
            XCTAssertEqual(events.map(\.windowId), ["weekly"], "Gap of \(Int(gap))s must still detect a restore.")
            XCTAssertEqual(events.first?.isVendorReset, true, "Gap of \(Int(gap))s.")
        }
    }

    /// A rolling window at the 30-second clock-timer cadence, where the slide
    /// and the absolute floor are the same size.  Also found in review: a floor
    /// pinned the bound above the slide at short gaps, and the manual Refresh
    /// buttons plus the 30s `clockTimer` make those gaps ordinary.
    func testARollingWindowAtTheThirtySecondCadenceIsNotAVendorRestore() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * day
        _ = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end, remaining: 15.0, observedAt: t0, provider: "grok-bot")],
            now: t0)
        let later = t0 + 30
        let events = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end + 30, remaining: 50.0, observedAt: later, provider: "grok-bot")],
            now: later)
        XCTAssertTrue(events.isEmpty, "A 30-second slide is still a slide.")

        let key = ResetAlarmTracker.windowKey(scope: "local", providerId: "grok-bot", windowId: "weekly")
        XCTAssertEqual(tracker.state.windows[key]?.minimumRemaining, 15.0)
    }

    /// `observedAt` is optional at the only production construction site, so an
    /// unstamped provider arrives with no elapsed time to judge by.  With no
    /// time gap there is no way to show the end slid, so a held end plus a
    /// large rise is still a restore rather than a permanent silent miss.
    func testAnUnstampedProviderStillDetectsARealRestore() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * day
        _ = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end, remaining: 15.0, observedAt: nil, provider: "grok-bot")],
            now: t0)
        let later = t0 + 300
        let events = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end, remaining: 100.0, observedAt: nil, provider: "grok-bot")],
            now: later)
        XCTAssertEqual(events.map(\.windowId), ["weekly"])
        XCTAssertEqual(events.first?.isVendorReset, true)
    }

    /// Third review on PR #153.  `window.lastObservedAt` is only written when a
    /// reading carries a stamp, and the iOS companion sends `observedAt: nil`
    /// on every observation — so `elapsed` is permanently zero there and the
    /// slide test never engaged.  An unstamped rolling reader could slide up to
    /// the whole drift tolerance per poll and still read as held still.
    func testAnUnstampedProviderThatSlidesItsEndIsNotAVendorRestore() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * day
        _ = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end, remaining: 15.0, observedAt: nil, provider: "grok-bot")],
            now: t0)
        let later = t0 + 300
        // A 300s slide — inside the 15-minute drift tolerance, so without the
        // unstamped branch this reads as a held end.
        let events = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end + 300, remaining: 50.0, observedAt: nil, provider: "grok-bot")],
            now: later)
        XCTAssertTrue(events.isEmpty, "With no stamp there is no gap, so any movement disqualifies a restore.")

        let key = ResetAlarmTracker.windowKey(scope: "local", providerId: "grok-bot", windowId: "weekly")
        XCTAssertEqual(tracker.state.windows[key]?.minimumRemaining, 15.0)
    }

    /// A reading that stops reporting its period end says nothing about where
    /// the end is.  Defaulting the missing value to zero read as "held still",
    /// which let a 30-point rise fire a vendor reset and overwrite the
    /// low-water mark the near-cap alarm depends on.
    /// A reading that stops reporting its period end says nothing about where
    /// the end is.  Defaulting the missing value to zero read as "held still",
    /// which let a 30-point rise fire a vendor reset and overwrite the
    /// low-water mark the near-cap alarm depends on.
    func testAReadingThatOmitsItsResetTimeIsNotAVendorRestore() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * day
        _ = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end, remaining: 15.0, observedAt: t0, provider: "grok-bot")],
            now: t0)
        let later = t0 + 5 * 60
        let events = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: nil, remaining: 89.0, observedAt: later, provider: "grok-bot")],
            now: later)
        XCTAssertTrue(events.isEmpty, "Unknown period end is not a held period end.")

        let key = ResetAlarmTracker.windowKey(scope: "local", providerId: "grok-bot", windowId: "weekly")
        XCTAssertEqual(tracker.state.windows[key]?.minimumRemaining, 15.0)
    }

    /// Fourth review on PR #153.  `lastObservedAt` was only written on a
    /// stamped reading and never cleared, so a provider that started sending
    /// `observedAt: nil` left a stale anchor behind.  The gap below then spanned
    /// every poll since the last stamp — 900s here — while the end had only
    /// moved 300s across those polls, so 600 >= 900 failed and a sliding end
    /// was read as held still.  A 35-point rise then announced a vendor reset
    /// and destroyed the low-water mark.
    func testAProviderThatStopsStampingMidStreamIsNotAVendorRestore() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * day
        // One stamped reading, then the stamps stop arriving.
        _ = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end, remaining: 15.0, observedAt: t0, provider: "grok-bot")],
            now: t0)
        // The end creeps by only 100s a poll while 300s of real time passes.
        for (offset, moved) in [(300.0, 100.0), (600.0, 200.0)] {
            _ = tracker.process(
                [reading("weekly", period: 7 * day, resetAt: end.addingTimeInterval(moved),
                         remaining: 15.0, observedAt: nil, provider: "grok-bot")],
                now: t0 + offset)
        }
        let later = t0 + 900
        let events = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end + 300, remaining: 50.0,
                     observedAt: nil, provider: "grok-bot")],
            now: later)
        XCTAssertTrue(events.isEmpty, "A stale stamp anchor must not excuse a sliding period end.")

        let key = ResetAlarmTracker.windowKey(scope: "local", providerId: "grok-bot", windowId: "weekly")
        XCTAssertEqual(tracker.state.windows[key]?.minimumRemaining, 15.0)
    }

    /// Fifth review on PR #153.  The gate tested the raw `observation.observedAt`
    /// while the gap came from `readAt`, whose stamp is nulled when it sits
    /// more than 300s in the future.  So a skew-rejected stamp passed the gate,
    /// `readAt` fell back to `now`, and a gap of zero concluded "definitely did
    /// not slide" when the truth is "cannot tell" — the same failure mode as a
    /// missing stamp, reached through a different door.
    func testAStampRejectedAsClockSkewIsNotAVendorRestore() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * day
        _ = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end, remaining: 15.0, observedAt: t0, provider: "grok-bot")],
            now: t0)
        // 400s ahead is past the 300s skew guard, so the tracker discards it.
        // Both readings are processed at the same `now`, which is the clock
        // having stepped backwards between polls.
        let skewed = t0 + 400
        let events = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end + 100, remaining: 50.0, observedAt: skewed, provider: "grok-bot")],
            now: t0)
        XCTAssertTrue(events.isEmpty, "A rejected stamp leaves no gap, so a move cannot be cleared.")

        let key = ResetAlarmTracker.windowKey(scope: "local", providerId: "grok-bot", windowId: "weekly")
        XCTAssertEqual(tracker.state.windows[key]?.minimumRemaining, 15.0)
    }

    /// One restore rings once, not once per refresh.
    func testAVendorRestoreRingsOnlyOnce() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * day
        _ = tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end, remaining: 15.0, observedAt: t0, provider: "grok-bot")],
            now: t0)
        let first = t0 + hour
        XCTAssertEqual(tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end, remaining: 89.0, observedAt: first, provider: "grok-bot")],
            now: first).count, 1)
        let second = t0 + 2 * hour
        XCTAssertTrue(tracker.process(
            [reading("weekly", period: 7 * day, resetAt: end, remaining: 87.0, observedAt: second, provider: "grok-bot")],
            now: second).isEmpty)
    }

    func testAnEarlyResetByTheProviderStillCounts() {
        // A provider that resets a limit early moves the reset a whole period.
        var tracker = ResetAlarmTracker()
        let weekEnd = t0 + 3 * day
        _ = tracker.process(claude(at: t0, fiveResetAt: t0 + 4 * hour, five: 90,
                                   weekResetAt: weekEnd, week: 30), now: t0)
        let later = t0 + hour
        let events = tracker.process(claude(at: later, fiveResetAt: t0 + 4 * hour, five: 90,
                                            weekResetAt: later + 7 * day, week: 100), now: later)
        XCTAssertEqual(events.map(\.windowId), ["7d"])
    }

    func testAShortJumpWithAClimbIsSilentLikeARollingWindow() {
        // The week is at 30% with 5 days left; the Mac wakes a little over
        // two days later and the reported end has slid forward by exactly the
        // elapsed time, well under half a 7-day period.  That in-step slide
        // plus a climb back to 100 is a rolling window aging usage out
        // across the sleep, not a reset.  The tracker adopts the reported
        // end, so this covers only the silent observation;
        // testAnEarlyResetByTheProviderStillCounts covers the jumps that do
        // still count, and testACourtesyResetReissuingTheWeekOverAShortGapStillAlerts
        // covers the same numbers across a short gap, where the end move is
        // a real reissue.
        var tracker = ResetAlarmTracker()
        _ = tracker.process(claude(at: t0, fiveResetAt: t0 + 4 * hour, five: 90,
                                   weekResetAt: t0 + 5 * day, week: 30), now: t0)
        let later = t0 + 2 * day + hour
        let events = tracker.process(claude(at: later, fiveResetAt: t0 + 4 * hour, five: 90,
                                            weekResetAt: t0 + 7 * day + hour, week: 100), now: later)
        XCTAssertTrue(events.isEmpty,
                      "an end sliding in step with the elapsed time plus a climb is the rolling-window shape")
        XCTAssertEqual(tracker.state.windows["local|anthropic|7d"]?.minimumRemaining, 30,
                       "a rolling-window update keeps the current period's low-water mark")
    }

    /// The same numbers across a SHORT gap are not a rolling slide: the end
    /// moved 49 hours while one hour of clock time passed, which no rolling
    /// window can do.  That is the courtesy-reset shape - the week came back
    /// to full with a fresh period reissued from now - and it must alert.
    func testACourtesyResetReissuingTheWeekOverAShortGapStillAlerts() {
        var tracker = ResetAlarmTracker()
        _ = tracker.process(claude(at: t0, fiveResetAt: t0 + 4 * hour, five: 90,
                                   weekResetAt: t0 + 5 * day, week: 30), now: t0)
        let later = t0 + hour
        let events = tracker.process(claude(at: later, fiveResetAt: t0 + 4 * hour, five: 90,
                                            weekResetAt: later + 7 * day, week: 100), now: later)
        XCTAssertEqual(events.count, 1,
                       "a quota restore with a decisively moved end across a short gap produced no alert")
        XCTAssertTrue(events.first?.isVendorReset ?? false,
                      "a refill back to full is a vendor reset, not a plan change")
    }

    /// A genuine reset late in a long sleep is not a slide: the end moved
    /// three hours while four hours passed - decisively less than the gap -
    /// and the quota came back to full.  Missing it would leave the owner
    /// working against a cap that no longer exists.
    func testAnEarlyResetLateInALongSleepStillAlerts() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * self.hour
        _ = tracker.process([reading("5h", period: 5 * hour, resetAt: end, remaining: 15, observedAt: t0)], now: t0)

        let wake = t0 + 4 * self.hour
        let reissued = t0 + 8 * self.hour
        let events = tracker.process([reading("5h", period: 5 * hour, resetAt: reissued, remaining: 100, observedAt: wake)], now: wake)

        XCTAssertEqual(events.count, 1,
                       "a decisive end move smaller than the sleep gap was silenced as a rolling slide")
    }

    func testAShortJumpWithoutAClimbIsStillJustADrift() {
        var tracker = ResetAlarmTracker()
        _ = tracker.process(claude(at: t0, fiveResetAt: t0 + 4 * hour, five: 90,
                                   weekResetAt: t0 + 5 * day, week: 30), now: t0)
        let later = t0 + hour
        // The reset time moved two days, but the percentage did not recover.
        let events = tracker.process(claude(at: later, fiveResetAt: t0 + 4 * hour, five: 90,
                                            weekResetAt: t0 + 7 * day, week: 32), now: later)
        XCTAssertTrue(events.isEmpty)
    }

    // MARK: Whose window it is

    func testAWindowThatChangesHandsStartsOverWithoutFiring() {
        // Grok Bot reuses one window id for whichever account is active.  The
        // other account's reset is six days out; it is not this one's reset.
        var tracker = ResetAlarmTracker()
        func gbu(account: String, remaining: Double, resetAt: Date, at now: Date) -> [ResetAlarmObservation] {
            [ResetAlarmObservation(scope: "local", providerId: "grok-bot", providerTitle: "Grok Bot",
                                   windowId: "gbu-weekly", windowLabel: "7d", periodSeconds: 7 * day,
                                   resetAt: resetAt, remainingPercent: remaining, observedAt: now,
                                   identity: account)]
        }
        _ = tracker.process(gbu(account: "a", remaining: 0, resetAt: t0 + 2 * day, at: t0), now: t0)
        let later = t0 + hour
        XCTAssertTrue(tracker.process(gbu(account: "b", remaining: 80, resetAt: t0 + 6 * day, at: later),
                                      now: later).isEmpty)
        XCTAssertEqual(tracker.state.windows["local|grok-bot|gbu-weekly"]?.identity, "b")
        XCTAssertEqual(tracker.state.windows["local|grok-bot|gbu-weekly"]?.minimumRemaining, 80,
                       "account a's 0% must not leak into account b's period")
        // Account b then resets for real, and the largest window announces it.
        let reset = t0 + 6 * day + 60
        XCTAssertEqual(tracker.process(gbu(account: "b", remaining: 100, resetAt: t0 + 13 * day, at: reset),
                                       now: reset).map(\.windowId), ["gbu-weekly"])
    }

    func testAWindowWithoutAnIdentityAdoptsTheFirstOneWithoutRestarting() {
        var tracker = ResetAlarmTracker()
        var first = reading("7d", period: 7 * day, resetAt: t0 + 2 * day, remaining: 40, observedAt: t0)
        _ = tracker.process([first], now: t0)
        first.identity = "a"
        first.observedAt = t0 + hour
        _ = tracker.process([first], now: t0 + hour)
        XCTAssertEqual(tracker.state.windows["local|anthropic|7d"]?.identity, "a")
        XCTAssertEqual(tracker.state.windows["local|anthropic|7d"]?.minimumRemaining, 40)
    }

    func testStateSavedBeforeIdentitiesExistedStillDecodes() throws {
        let old = """
        {"version":1,"recentFires":[],"windows":{"local|anthropic|7d":{"periodResetAt":1790100000,"minimumRemaining":40,"lastRemaining":40,"lastSeenAt":1790000000,"periodSeconds":604800}}}
        """
        let decoded = ResetAlarmTrackerState.decoded(from: Data(old.utf8))
        XCTAssertEqual(decoded.windows["local|anthropic|7d"]?.minimumRemaining, 40)
        XCTAssertNil(decoded.windows["local|anthropic|7d"]?.identity)
    }

    // MARK: Missing and late readings

    func testReadingsWithNoPercentageOrNoResetAreTolerated() {
        var tracker = ResetAlarmTracker()
        let unknown = [
            reading("5h", period: 5 * hour, resetAt: nil, remaining: nil, observedAt: t0),
            reading("7d", period: 7 * day, resetAt: nil, remaining: nil, observedAt: t0),
        ]
        XCTAssertTrue(tracker.process(unknown, now: t0).isEmpty)
        XCTAssertTrue(tracker.process(unknown, now: t0 + hour).isEmpty)

        // A reset time finally appears: adopted, not a reset.
        let weekEnd = t0 + 2 * day
        XCTAssertTrue(tracker.process(claude(at: t0 + 2 * hour, fiveResetAt: t0 + 4 * hour, five: nil,
                                             weekResetAt: weekEnd, week: nil), now: t0 + 2 * hour).isEmpty)

        // The week resets with no percentage ever seen: the largest window
        // still announces it; the 5h window, never seen near its cap, does not.
        let later = weekEnd + hour
        let events = tracker.process(claude(at: later, fiveResetAt: later + 5 * hour, five: nil,
                                            weekResetAt: weekEnd + 7 * day, week: nil), now: later)
        XCTAssertEqual(events.map(\.windowId), ["7d"])
    }

    func testAReadingOlderThanOneAlreadyProcessedIsIgnored() {
        var tracker = ResetAlarmTracker()
        let weekEnd = t0 + hour
        _ = tracker.process(claude(at: t0, fiveResetAt: t0 + hour, five: 50, weekResetAt: weekEnd, week: 50), now: t0)
        let later = weekEnd + 60
        XCTAssertEqual(tracker.process(claude(at: later, fiveResetAt: later + 5 * hour, five: 100,
                                              weekResetAt: weekEnd + 7 * day, week: 100), now: later).count, 1)
        // A late fleet report from before the reset must not rewind the window,
        // or the next fresh reading would announce the same reset again.
        XCTAssertTrue(tracker.process(claude(at: t0 + 30 * 60, fiveResetAt: t0 + hour, five: 10,
                                             weekResetAt: weekEnd, week: 10), now: later + 60).isEmpty)
        XCTAssertTrue(tracker.process(claude(at: later + 120, fiveResetAt: later + 5 * hour, five: 99,
                                             weekResetAt: weekEnd + 7 * day, week: 99), now: later + 120).isEmpty)
    }

    func testOneFutureStampedReadingDoesNotFreezeTheWindow() {
        // A fleet producer with a wrong clock stamps a reading a day ahead.
        // Every honest reading after it must still count.
        var tracker = ResetAlarmTracker()
        let fiveEnd = t0 + 2 * hour
        let weekEnd = t0 + 3 * day
        _ = tracker.process(claude(at: t0, fiveResetAt: fiveEnd, five: 60, weekResetAt: weekEnd, week: 50,
                                   scope: "fleet:mini"), now: t0)
        let skewed = t0 + 10 * 60
        _ = tracker.process(claude(at: t0 + day, fiveResetAt: fiveEnd, five: 55, weekResetAt: weekEnd, week: 50,
                                   scope: "fleet:mini"), now: skewed)
        // The honest readings take the 5h window to 5%, then it resets.
        let low = t0 + hour
        _ = tracker.process(claude(at: low, fiveResetAt: fiveEnd, five: 5, weekResetAt: weekEnd, week: 50,
                                   scope: "fleet:mini"), now: low)
        XCTAssertEqual(tracker.state.windows["fleet:mini|anthropic|5h"]?.minimumRemaining, 5)
        let later = fiveEnd + 60
        let events = tracker.process(claude(at: later, fiveResetAt: later + 5 * hour, five: 100,
                                            weekResetAt: weekEnd, week: 50, scope: "fleet:mini"), now: later)
        XCTAssertEqual(events.map(\.windowId), ["5h"])
        XCTAssertEqual(events.first?.reason, .nearCap(minimumRemaining: 5))
    }

    func testForgottenWindowsArePrunedAfterTheRetentionPeriod() {
        var tracker = ResetAlarmTracker()
        _ = tracker.process(claude(at: t0, fiveResetAt: t0 + hour, five: 50, weekResetAt: t0 + day, week: 50), now: t0)
        XCTAssertEqual(tracker.state.windows.count, 2)
        _ = tracker.process([], now: t0 + ResetAlarmPolicy.retention + day)
        XCTAssertTrue(tracker.state.windows.isEmpty)
    }

    func testStateRoundTripsThroughItsEncoding() {
        var tracker = ResetAlarmTracker()
        _ = tracker.process(claude(at: t0, fiveResetAt: t0 + hour, five: 12, weekResetAt: t0 + day, week: 40), now: t0)
        let decoded = ResetAlarmTrackerState.decoded(from: tracker.state.encoded())
        XCTAssertEqual(decoded, tracker.state)
    }

    func testWindowWithoutInitialResetAtFiresWhenJumpingToFull() {
        var tracker = ResetAlarmTracker()
        let obs1 = reading("primary", period: 7 * day, resetAt: nil, remaining: 20, observedAt: t0, provider: "openai")
        _ = tracker.process([obs1], now: t0)
        let t1 = t0 + 2 * hour
        let obs2 = reading("primary", period: 7 * day, resetAt: nil, remaining: 100, observedAt: t1, provider: "openai")
        let events = tracker.process([obs2], now: t1)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.providerId, "openai")
        XCTAssertEqual(events.first?.remainingPercent, 100)
    }
}

// MARK: - Vendor resets that land after the window's published end
//
// Owner report 2026-10-06: "codex and claude just reset usage caps tonight
// randomly and I didn't get an alert."
//
// The mid-window detection in `advance` was guarded by `!hasPassed`, so a
// vendor restore was only recognised while the window's *own* end time was
// still in the future.  A restore that arrived after it — an app that was
// asleep, a slow poll, a laptop that had just woken — fell through to the
// ordinary period-end path, was classified `isVendorReset: false`, and then
// had to clear the near-cap rule before it would fire.  Usage that was never
// near the cap produced no alert at all, which is exactly what the owner saw.
//
// The distinguishing evidence is not the clock, it is the shape of the reading:
// a big rise in remaining quota whose period end did not move forward with
// the passage of time.  That holds whether or not the published end has
// already passed.

extension ResetAlarmTrackerTests {
    /// A 5h window whose quota was at 0%, with the vendor handing it back to
    /// 100% after the window's published end had already gone by.  Without the
    /// fix this reads as an ordinary period end, needs near-cap to fire, and
    /// the owner gets nothing.
    func testVendorRestoreAfterThePublishedEndStillAlerts() {
        var tracker = ResetAlarmTracker()
        let fiveEnd = t0 + 5 * self.hour
        _ = tracker.process(
            claude(at: t0, fiveResetAt: fiveEnd, five: 0,
                   weekResetAt: t0 + 7 * self.day, week: 100),
            now: t0)

        // 20 minutes past the published end, still reporting the *same* end
        // time — the vendor did not roll the window, it just gave the quota
        // back.
        let later = fiveEnd.addingTimeInterval(20 * 60)
        let events = tracker.process(
            claude(at: later, fiveResetAt: fiveEnd, five: 100,
                   weekResetAt: t0 + 7 * self.day, week: 100),
            now: later)

        XCTAssertEqual(events.count, 1,
                       "a restore after the published end still alerts")
        XCTAssertFalse(events.first?.isVendorReset ?? true,
                       "once the scheduled reset time has passed, it is a scheduled/near-cap reset, not a mid-cycle vendor reset")
    }

    /// The same shape on a partial restore, which is what "reset usage caps"
    /// usually looks like in practice: not a clean jump to 100%.
    func testPartialVendorRestoreAfterThePublishedEndStillAlerts() {
        var tracker = ResetAlarmTracker()
        let fiveEnd = t0 + 5 * self.hour
        _ = tracker.process(
            claude(at: t0, fiveResetAt: fiveEnd, five: 2,
                   weekResetAt: t0 + 7 * self.day, week: 100),
            now: t0)

        let later = fiveEnd.addingTimeInterval(30 * 60)
        let events = tracker.process(
            claude(at: later, fiveResetAt: fiveEnd, five: 97,
                   weekResetAt: t0 + 7 * self.day, week: 100),
            now: later)

        XCTAssertEqual(events.count, 1,
                       "a partial restore after the published end still alerts")
        XCTAssertFalse(events.first?.isVendorReset ?? true)
    }

    /// The rule must not become a false-positive machine: a window that merely
    /// drifted past its end and reported a *new, later* end is an ordinary
    /// rolling reset, and a reading that has not risen at all is nothing.
    func testAnOrdinaryLatePeriodEndIsStillNotAVendorReset() {
        var tracker = ResetAlarmTracker()
        let fiveEnd = t0 + 5 * self.hour
        _ = tracker.process(
            claude(at: t0, fiveResetAt: fiveEnd, five: 40,
                   weekResetAt: t0 + 7 * self.day, week: 100),
            now: t0)

        // Past the end, but the provider has published the *next* window's end
        // and usage continued downward: a normal rollover, not a restore.
        let later = fiveEnd.addingTimeInterval(60)
        let events = tracker.process(
            claude(at: later, fiveResetAt: later.addingTimeInterval(5 * self.hour), five: 35,
                   weekResetAt: t0 + 7 * self.day, week: 100),
            now: later)

        XCTAssertTrue(events.allSatisfy { !$0.isVendorReset },
                      "an ordinary rollover was misreported as a vendor reset")
    }

    /// It fires once.  A restore does not re-announce on every subsequent poll.
    func testTheVendorRestoreAlertDoesNotRepeat() {
        var tracker = ResetAlarmTracker()
        let fiveEnd = t0 + 5 * self.hour
        _ = tracker.process(
            claude(at: t0, fiveResetAt: fiveEnd, five: 0,
                   weekResetAt: t0 + 7 * self.day, week: 100),
            now: t0)

        let first = fiveEnd.addingTimeInterval(20 * 60)
        XCTAssertEqual(
            tracker.process(claude(at: first, fiveResetAt: fiveEnd, five: 100,
                                   weekResetAt: t0 + 7 * self.day, week: 100), now: first).count,
            1)

        // Same published end, quota still at 100%: nothing new to report.
        let second = fiveEnd.addingTimeInterval(80 * 60)
        XCTAssertTrue(
            tracker.process(claude(at: second, fiveResetAt: fiveEnd, five: 100,
                                   weekResetAt: t0 + 7 * self.day, week: 100), now: second).isEmpty,
            "the vendor restore alerted more than once for the same window")
    }
}

// MARK: - Missed periods while the Mac was asleep
//
// Owner, 2026-11-06: a roll-immediately provider restarts each period when
// the last one ends, so a Mac asleep through several periods wakes to an end
// that moved by a whole multiple of the cadence.  Matching exactly one period
// missed every one of those rollovers.  A wait-for-usage provider's end does
// not move on a schedule, so nothing here treats elapsed cadence alone as
// proof of a reset: the vendor's reported times must have moved.

extension ResetAlarmTrackerTests {
    /// Two whole 5-hour periods passed while the Mac was asleep; the vendor's
    /// reported end moved by exactly two cadences.  This must alert.
    func testAWakeAfterTwoMissedPeriodsWithItsWeeklyWindowAlerts() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * self.hour
        _ = tracker.process(courtesyWindow(resetAt: end, at: t0, remaining: 40), now: t0)

        let wake = t0.addingTimeInterval(11 * self.hour)
        let rolled = end.addingTimeInterval(2 * 5 * self.hour)
        let events = tracker.process(courtesyWindow(resetAt: rolled, at: wake, remaining: 100), now: wake)

        XCTAssertEqual(events.count, 1, "a rollover of two whole periods while asleep produced no alert")
    }


    /// The wait-for-usage provider shape, owner 2026-11-06: "some wait until
    /// there is some usage".  The Mac sleeps through what would have been two
    /// periods, but the vendor's end has not moved and the quota has not
    /// risen - no usage, no new period.  Nothing may alert: elapsed cadence
    /// alone is not a reset.
    func testAWaitForUsageProviderSilentThroughTheGapWithItsFiveHourWindowDoesNotAlert() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 7 * self.day
        _ = tracker.process(courtesyWindow(resetAt: end, at: t0, remaining: 40), now: t0)

        let wake = t0.addingTimeInterval(16 * self.day)
        let events = tracker.process(courtesyWindow(resetAt: end, at: wake, remaining: 40), now: wake)

        XCTAssertTrue(events.isEmpty,
                      "an unmoved end with no quota rise after a long sleep was reported as a reset")
    }

    /// The same provider after usage resumes: the quota is back at full while
    /// the end stays where it was, which the restore-shape rules already
    /// alert.  The missed-periods rule must not double-report it.
    func testAWaitForUsageProviderRestoreWithItsFiveHourWindowAlertsOnceNotTwice() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 7 * self.day
        _ = tracker.process(courtesyWindow(resetAt: end, at: t0, remaining: 12), now: t0)

        let wake = t0.addingTimeInterval(16 * self.day)
        let events = tracker.process(courtesyWindow(resetAt: end, at: wake, remaining: 100), now: wake)

        XCTAssertEqual(events.count, 1, "a post-usage restore after a long sleep alerted zero or multiple times")
    }

    /// The false-positive side: an end that moved by one and a half periods is
    /// not a whole-period rollover shape, so this rule must not claim it.
    func testAFractionalAdvanceIsNotClaimedAsMissedPeriods() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * self.hour
        _ = tracker.process(courtesyWindow(resetAt: end, at: t0, remaining: 40), now: t0)

        let wake = t0.addingTimeInterval(11 * self.hour)
        let drifted = end.addingTimeInterval(5 * self.hour + 90 * 60)
        XCTAssertTrue(
            tracker.process(courtesyWindow(resetAt: drifted, at: wake, remaining: 40), now: wake).isEmpty,
            "a 1.5-period end drift with no quota rise was reported as a reset")
    }
}

// MARK: - Courtesy resets
//
// Owner request, 2026-10-08: "can't the app tell if usage suddenly jumps to
// almost 100% available between 2 checks that there was a reset, whether done
// by the system or by a reset the user was allowed to optionally use?  Please
// alert for that since if you don't know it was reset and they do a courtesy
// reset then you can start using again."
//
// The consequence drives the design: a reset that is not noticed leaves the
// owner believing a cap still applies that does not.  So the rule is keyed on
// the shape of the jump between two consecutive readings and deliberately
// ignores the period end, which behaves differently under every kind of reset.

extension ResetAlarmTrackerTests {
    private func courtesyWindow(resetAt: Date, at now: Date, remaining: Double) -> [ResetAlarmObservation] {
        [
            reading("5h", period: 5 * hour, resetAt: resetAt, remaining: remaining, observedAt: now),
            reading("7d", period: 7 * day, resetAt: now.addingTimeInterval(7 * day),
                    remaining: 100, observedAt: now),
        ]
    }

    /// The owner's case exactly: a reset the owner themselves performed, mid
    /// period, with the window end left exactly where it was.  Usage had been
    /// at 12% and came back to 100%.
    func testACourtesyResetMidPeriodAlerts() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * self.hour
        _ = tracker.process(courtesyWindow(resetAt: end, at: t0, remaining: 12), now: t0)

        let later = t0.addingTimeInterval(90 * 60)
        let events = tracker.process(courtesyWindow(resetAt: end, at: later, remaining: 100), now: later)

        XCTAssertEqual(events.count, 1, "a courtesy reset produced no alert, so the cap silently came back")
        XCTAssertTrue(events.first?.isVendorReset ?? false, "it should be flagged as a restore rather than a new period")
    }

    /// A courtesy reset that also rolls the window forward.  A forward end
    /// move in proportion to the poll gap plus a climb back up is exactly the
    /// rolling-window signature, and CC-215 (owner ruling 2026-11-07, #378)
    /// deliberately reads that as a window rolling, not a vendor reset: a
    /// courtesy reset that also slides the end forward by less than the
    /// early-reset share of the period stays silent, the same as the Mac
    /// asleep across a five-hour meter.  The end holding still is what
    /// distinguishes the real courtesy reset (see
    /// testACourtesyResetMidPeriodAlerts).
    func testACourtesyResetThatRollsTheWindowForwardIsSilentLikeARollingWindow() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * self.hour
        _ = tracker.process(courtesyWindow(resetAt: end, at: t0, remaining: 30), now: t0)

        let later = t0.addingTimeInterval(60 * 60)
        let rolled = later.addingTimeInterval(5 * self.hour)
        let events = tracker.process(courtesyWindow(resetAt: rolled, at: later, remaining: 100), now: later)

        XCTAssertTrue(events.isEmpty,
                      "a forward end slide in step with the poll gap is a rolling window, not a restore")
    }

    /// Usage was never low, so near-cap could not have fired either: 60% to
    /// 100% is not "nearly spent" by the old rule.
    func testAResetFromAModerateLevelStillAlerts() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * self.hour
        _ = tracker.process(courtesyWindow(resetAt: end, at: t0, remaining: 60), now: t0)

        let later = t0.addingTimeInterval(30 * 60)
        let events = tracker.process(courtesyWindow(resetAt: end, at: later, remaining: 100), now: later)

        XCTAssertEqual(events.count, 1, "a reset from 60% to 100% did not alert")
    }

    /// The false-positive side, which is what makes this safe.  Ordinary use
    /// only ever falls within a period, so neither a small rise nor a rise
    /// from an already-full quota may alert.
    func testOrdinaryUseNeverLooksLikeACourtesyReset() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * self.hour
        _ = tracker.process(courtesyWindow(resetAt: end, at: t0, remaining: 99.5), now: t0)
        let later = t0.addingTimeInterval(30 * 60)
        XCTAssertTrue(
            tracker.process(courtesyWindow(resetAt: end, at: later, remaining: 100), now: later).isEmpty,
            "quota going 99.5% -> 100% is measurement noise, not a reset")

        // And a normal decline is never a reset either.
        var t2 = ResetAlarmTracker()
        _ = t2.process(courtesyWindow(resetAt: end, at: t0, remaining: 90), now: t0)
        XCTAssertTrue(
            t2.process(courtesyWindow(resetAt: end, at: later, remaining: 70), now: later).isEmpty,
            "ordinary consumption was reported as a reset")
    }

    /// Once per reset, not once per poll.
    func testACourtesyResetAlertsOnlyOnce() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * self.hour
        _ = tracker.process(courtesyWindow(resetAt: end, at: t0, remaining: 12), now: t0)
        let first = t0.addingTimeInterval(90 * 60)
        XCTAssertEqual(tracker.process(courtesyWindow(resetAt: end, at: first, remaining: 100), now: first).count, 1)

        let second = t0.addingTimeInterval(3 * self.hour)
        XCTAssertTrue(
            tracker.process(courtesyWindow(resetAt: end, at: second, remaining: 100), now: second).isEmpty,
            "the same reset alerted again on a later poll")
    }

    func testWeeklyCapRollingForwardWithNormalTimeRemainingIsSilent() {
        var tracker = ResetAlarmTracker()
        let initialResetAt = t0 + 7 * day
        // Initial reading: weekly cap scheduled for 7 days ahead, at 33% remaining.
        _ = tracker.process([
            reading("7d", period: 7 * day, resetAt: initialResetAt, remaining: 33,
                    observedAt: t0, provider: "openai", label: "7d")
        ], now: t0)

        // 24 hours later the end rolls forward by exactly the poll gap and
        // the quota is back to 100.  Before the CC-215 safeguard this read as
        // an early vendor reset, but an end that moves in step with the clock
        // plus a climb is the rolling-window signature, and the owner ruling
        // of 2026-11-07 (#378) keeps it silent; a real early reset moves the
        // end decisively (see testAnEarlyResetByTheProviderStillCounts).
        let resetTime = t0 + 24 * hour
        let newResetAt = resetTime + 7 * day
        let events = tracker.process([
            reading("7d", period: 7 * day, resetAt: newResetAt, remaining: 100,
                    observedAt: resetTime, provider: "openai", label: "7d")
        ], now: resetTime)

        XCTAssertTrue(events.isEmpty,
                      "an end rolled forward in step with the poll gap is a rolling window, not a restore")
    }
}

// MARK: - Missed periods while the Mac was asleep
//
// Owner, 2026-11-06: "some providers have their 7d period restart right at
// end of last one and some wait until there is some usage".  A roll-
// immediately provider's reported end advances by whole periods while the
// Mac sleeps; a wait-for-usage provider's end does not move on a schedule.
// These tests pin both semantics: elapsed cadence alone is never a reset.

extension ResetAlarmTrackerTests {
    /// Two whole 5-hour periods passed while the Mac was asleep; the vendor's
    /// reported end moved by exactly two cadences.  This must alert.
    func testAWakeAfterTwoMissedPeriodsAlerts() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 5 * self.hour
        _ = tracker.process([reading("5h", period: 5 * hour, resetAt: end, remaining: 40, observedAt: t0)], now: t0)

        let wake = t0.addingTimeInterval(11 * self.hour)
        let rolled = end.addingTimeInterval(2 * 5 * self.hour)
        let events = tracker.process([reading("5h", period: 5 * hour, resetAt: rolled, remaining: 100, observedAt: wake)], now: wake)

        XCTAssertEqual(events.count, 1, "a rollover of two whole periods while asleep produced no alert")
    }

    /// A weekly window that rolled three times while the Mac was away:  the
    /// reported end advanced by exactly three whole periods.
    func testAWakeAfterThreeMissedWeeksAlerts() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 7 * self.day
        _ = tracker.process([reading("7d", period: 7 * day, resetAt: end, remaining: 30, observedAt: t0)], now: t0)

        let wake = t0.addingTimeInterval(23 * self.day)
        let rolled = end.addingTimeInterval(3 * 7 * self.day)
        let events = tracker.process([reading("7d", period: 7 * day, resetAt: rolled, remaining: 100, observedAt: wake)], now: wake)

        XCTAssertEqual(events.count, 1, "a rollover of three whole weeks while away produced no alert")
    }

    /// The wait-for-usage provider shape.  The Mac sleeps through what would
    /// have been two periods, but the vendor's end has not moved and the
    /// quota has not risen - no usage, no new period.  Nothing may alert:
    /// elapsed cadence alone is not a reset.
    func testAWaitForUsageProviderSilentThroughTheGapDoesNotAlert() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 7 * self.day
        _ = tracker.process([reading("7d", period: 7 * day, resetAt: end, remaining: 40, observedAt: t0)], now: t0)

        let wake = t0.addingTimeInterval(16 * self.day)
        let events = tracker.process([reading("7d", period: 7 * day, resetAt: end, remaining: 40, observedAt: wake)], now: wake)

        XCTAssertTrue(events.isEmpty,
                      "an unmoved end with no quota rise after a long sleep was reported as a reset")
    }

    /// The same provider after usage resumes: the quota is back at full while
    /// the end stays where it was, which the restore-shape rules already
    /// alert.  It must alert exactly once.
    func testAWaitForUsageProviderRestoreAlertsOnceNotTwice() {
        var tracker = ResetAlarmTracker()
        let end = t0 + 7 * self.day
        _ = tracker.process([reading("7d", period: 7 * day, resetAt: end, remaining: 12, observedAt: t0)], now: t0)

        let wake = t0.addingTimeInterval(16 * self.day)
        let events = tracker.process([reading("7d", period: 7 * day, resetAt: end, remaining: 100, observedAt: wake)], now: wake)

        XCTAssertEqual(events.count, 1, "a post-usage restore after a long sleep alerted zero or multiple times")

        let repeatEvents = tracker.process([reading("7d", period: 7 * day, resetAt: end, remaining: 100, observedAt: wake)], now: wake)

        XCTAssertTrue(repeatEvents.isEmpty,
                      "the same restore reading alerted again on a repeat poll")
    }

    // MARK: Rolling windows (CC-215)

    /// MiniMax's five-hour window rolls: old usage ages out, the percentage
    /// climbs gradually, and the period end slides ahead with the clock.  A
    /// poll that crosses the spent-to-nearly-full boundary fired a "vendor
    /// reset" with no vendor action at all (owner, 2026-11-07).  A rolling
    /// climb fires nothing.
    func testARollingWindowsGradualClimbDoesNotFireAVendorReset() {
        var tracker = ResetAlarmTracker()
        var now = t0
        // Seed the rolling window: near-spent, end one period ahead.
        let startReset = now.addingTimeInterval(4 * hour)
        tracker.process([reading("5h", period: 5 * hour, resetAt: startReset,
                                 remaining: 12, observedAt: now, provider: "minimax")],
                        now: now)
        // A burst: a large forward slide and a climb across the 80-to-95
        // boundary as the burst's usage ages out.  Nothing happened a vendor
        // did, so nothing may fire.
        for step in 1...3 {
            now = now.addingTimeInterval(2 * hour)
            let end = now.addingTimeInterval(4 * hour)
            let remaining = [46.0, 78.0, 96.0][step - 1]
            let events = tracker.process(
                [reading("5h", period: 5 * hour, resetAt: end,
                         remaining: remaining, observedAt: now, provider: "minimax")],
                now: now)
            XCTAssertTrue(events.isEmpty,
                          "poll \(step): a rolling climb is aging, not a vendor reset \(events)")
        }
    }

    /// The same climb against a period end that held still is exactly the
    /// courtesy restore the owner asked to hear about, and it must keep
    /// firing.
    func testAHeldEndRiseStillFiresTheCourtesyRestore() {
        var tracker = ResetAlarmTracker()
        var now = t0
        let end = now.addingTimeInterval(8 * hour)
        tracker.process([reading("5h", period: 5 * hour, resetAt: end,
                                 remaining: 12, observedAt: now, provider: "minimax")],
                        now: now)
        now = now.addingTimeInterval(2 * hour)
        tracker.process([reading("5h", period: 5 * hour, resetAt: end,
                                 remaining: 78, observedAt: now, provider: "minimax")],
                        now: now)
        now = now.addingTimeInterval(2 * hour)
        let events = tracker.process(
            [reading("5h", period: 5 * hour, resetAt: end,
                     remaining: 96, observedAt: now, provider: "minimax")],
            now: now)
        XCTAssertTrue(events.contains { $0.isVendorReset },
                      "the held-end courtesy restore is what the alert is for")
    }

    func testNearBoundaryClockRolloverWithFullCadenceIsNotAVendorReset() {
        var tracker = ResetAlarmTracker()
        let weekEnd = t0 + 7 * day
        _ = tracker.process(
            [reading("7d", period: 7 * day, resetAt: weekEnd, remaining: 25, observedAt: t0)],
            now: t0)
        let slightlyEarly = weekEnd.addingTimeInterval(-120)
        let events = tracker.process(
            [reading("7d", period: 7 * day, resetAt: weekEnd.addingTimeInterval(7 * day),
                     remaining: 100, observedAt: slightlyEarly)],
            now: slightlyEarly)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.reason, .newPeriod)
        XCTAssertFalse(events.first?.isVendorReset ?? true)
    }

    func testWindowWithoutInitialResetAtJumpingToFullIsNotAVendorReset() {
        var tracker = ResetAlarmTracker()
        _ = tracker.process(
            [reading("primary", period: 7 * day, resetAt: nil, remaining: 20, observedAt: t0, provider: "openai")],
            now: t0)
        let later = t0 + 2 * hour
        let events = tracker.process(
            [reading("primary", period: 7 * day, resetAt: nil, remaining: 100, observedAt: later, provider: "openai")],
            now: later)
        XCTAssertEqual(events.count, 1)
        XCTAssertFalse(events.first?.isVendorReset ?? true)
    }

    func testHistoryResetClassifierSeparatesClockRolloverFromEarlyVendorReset() {
        let oldReset = t0 + 5 * hour
        let nextReset = oldReset + 5 * hour

        let scheduled = HistoryResetClassifier.classify(
            observedAt: oldReset.addingTimeInterval(60),
            remainingPercent: 100,
            resetAt: nextReset,
            periodStart: nil,
            previousObservedAt: oldReset.addingTimeInterval(-120),
            previousRemainingPercent: 15,
            previousResetAt: oldReset,
            previousPeriodStart: nil
        )
        XCTAssertEqual(scheduled, .init(isScheduledReset: true, isVendorReset: false, isPlanChange: false))

        let skewedScheduled = HistoryResetClassifier.classify(
            observedAt: oldReset.addingTimeInterval(-120),
            remainingPercent: 100,
            resetAt: nextReset,
            periodStart: nil,
            previousObservedAt: oldReset.addingTimeInterval(-420),
            previousRemainingPercent: 15,
            previousResetAt: oldReset,
            previousPeriodStart: nil
        )
        XCTAssertEqual(skewedScheduled, .init(isScheduledReset: true, isVendorReset: false, isPlanChange: false))

        let rolling = HistoryResetClassifier.classify(
            observedAt: t0 + hour,
            remainingPercent: 96,
            resetAt: oldReset + hour,
            periodStart: nil,
            previousObservedAt: t0,
            previousRemainingPercent: 30,
            previousResetAt: oldReset,
            previousPeriodStart: nil
        )
        XCTAssertEqual(rolling, .init(isScheduledReset: false, isVendorReset: false, isPlanChange: false))

        let vendor = HistoryResetClassifier.classify(
            observedAt: t0 + hour,
            remainingPercent: 100,
            resetAt: oldReset,
            periodStart: nil,
            previousObservedAt: t0,
            previousRemainingPercent: 10,
            previousResetAt: oldReset,
            previousPeriodStart: nil
        )
        XCTAssertEqual(vendor, .init(isScheduledReset: false, isVendorReset: true, isPlanChange: false))

        let planChange = HistoryResetClassifier.classify(
            observedAt: t0 + hour,
            remainingPercent: 75,
            resetAt: oldReset,
            periodStart: nil,
            previousObservedAt: t0,
            previousRemainingPercent: 10,
            previousResetAt: oldReset,
            previousPeriodStart: nil
        )
        XCTAssertEqual(planChange, .init(isScheduledReset: false, isVendorReset: false, isPlanChange: true))
    }
}
