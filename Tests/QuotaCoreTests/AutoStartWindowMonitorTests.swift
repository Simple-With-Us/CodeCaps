import XCTest
@testable import QuotaCore

final class AutoStartWindowMonitorTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

    func testDefaultPreferencesEnableSevenDayForWaitToStartPlatformsOnly() {
        let prefs = AutoStartPreferences()
        XCTAssertTrue(prefs.isEnabled(platformKey: "google-antigravity:gemini", cadence: .sevenDay))
        XCTAssertTrue(prefs.isEnabled(platformKey: "google-antigravity:third-party", cadence: .sevenDay))
        XCTAssertTrue(prefs.isEnabled(platformKey: "openai", cadence: .sevenDay))
        XCTAssertTrue(prefs.isEnabled(platformKey: "minimax", cadence: .sevenDay))
        XCTAssertFalse(prefs.isEnabled(platformKey: "anthropic", cadence: .sevenDay))
        XCTAssertFalse(prefs.isEnabled(platformKey: "google-antigravity:gemini", cadence: .fiveHour))
    }

    func testPreferencesPersistOverridesIndependently() {
        let suite = "AutoStartPrefs." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var prefs = AutoStartPreferences()
        prefs.setEnabled(true, platformKey: "anthropic", cadence: .fiveHour)
        prefs.setEnabled(false, platformKey: "openai", cadence: .sevenDay)
        prefs.save(to: defaults)

        let restored = AutoStartPreferences.load(from: defaults)
        XCTAssertTrue(restored.isEnabled(platformKey: "anthropic", cadence: .fiveHour))
        XCTAssertFalse(restored.isEnabled(platformKey: "openai", cadence: .sevenDay))
        XCTAssertTrue(restored.isEnabled(platformKey: "minimax", cadence: .sevenDay))
    }

    func testDetectsMissingExpiredAndSlidingUnusedWindows() {
        var monitor = AutoStartWindowMonitor()
        let missing = AutoStartWindowObservation(
            platformKey: "google-antigravity:gemini",
            platformTitle: "Antigravity · Gemini",
            windowId: "7d",
            cadence: .sevenDay,
            remainingPercent: 100,
            resetAt: nil,
            observedAt: t0)
        let expired = AutoStartWindowObservation(
            platformKey: "openai",
            platformTitle: "Codex",
            windowId: "5h",
            cadence: .fiveHour,
            remainingPercent: 100,
            resetAt: t0.addingTimeInterval(-60),
            observedAt: t0)
        let slidingStart = AutoStartWindowObservation(
            platformKey: "minimax",
            platformTitle: "MiniMax",
            windowId: "7d",
            cadence: .sevenDay,
            remainingPercent: 100,
            resetAt: t0.addingTimeInterval(7 * 86_400),
            observedAt: t0)

        let first = monitor.evaluate([missing, expired, slidingStart], now: t0)
        XCTAssertEqual(first.map(\.reason), [.missingResetAt, .expiredResetAt])

        let later = t0.addingTimeInterval(600)
        let slidingNext = AutoStartWindowObservation(
            platformKey: "minimax",
            platformTitle: "MiniMax",
            windowId: "7d",
            cadence: .sevenDay,
            remainingPercent: 100,
            resetAt: later.addingTimeInterval(7 * 86_400),
            observedAt: later)
        let second = monitor.evaluate([slidingNext], now: later)
        XCTAssertEqual(second.map(\.reason), [.slidingUnusedResetAt])

        // Re-evaluating the same observation without advancing timestamps preserves the candidate.
        let repeated = monitor.evaluate([slidingNext], now: later)
        XCTAssertEqual(repeated.map(\.reason), [.slidingUnusedResetAt])
    }

    func testActiveWindowWithUsageDoesNotTriggerWaitToStart() {
        var monitor = AutoStartWindowMonitor()
        let active = AutoStartWindowObservation(
            platformKey: "openai",
            platformTitle: "Codex",
            windowId: "7d",
            cadence: .sevenDay,
            remainingPercent: 92,
            resetAt: t0.addingTimeInterval(6 * 86_400),
            observedAt: t0)
        XCTAssertTrue(monitor.evaluate([active], now: t0).isEmpty)
    }
}
