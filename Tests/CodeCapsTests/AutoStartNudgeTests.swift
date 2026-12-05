import XCTest
import QuotaCore
@testable import CodeCaps

@MainActor
final class AutoStartNudgeTests: XCTestCase {
    func testOptInCooldownAndSignInBackoff() async {
        let suite = "AutoStartNudgeTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var executed: [String] = []
        var nextOutcome: AutoStartNudgeController.NudgeOutcome = .succeeded
        let controller = AutoStartNudgeController(defaults: defaults) { command, _ in
            executed.append(command.platformKey)
            return nextOutcome
        }

        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let ag = AutoStartWindowObservation(
            platformKey: "google-antigravity:gemini",
            platformTitle: "Antigravity · Gemini",
            windowId: "7d",
            cadence: .sevenDay,
            remainingPercent: 100,
            resetAt: nil,
            observedAt: now)
        let claude = AutoStartWindowObservation(
            platformKey: "anthropic",
            platformTitle: "Claude Code",
            windowId: "5h",
            cadence: .fiveHour,
            remainingPercent: 100,
            resetAt: nil,
            observedAt: now)

        controller.evaluate(observations: [ag, claude], now: now)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(executed, ["google-antigravity:gemini"])

        // Cooldown prevents repeating within 30 minutes.
        controller.evaluate(observations: [ag], now: now.addingTimeInterval(600))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(executed.count, 1)

        // Sign-in prompt triggers 6h backoff.
        nextOutcome = .signInRequired
        controller.setEnabled(true, platformKey: "anthropic", cadence: .fiveHour)
        controller.evaluate(observations: [claude], now: now.addingTimeInterval(700))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(executed, ["google-antigravity:gemini", "anthropic"])
        XCTAssertEqual(controller.lastNudgeStatus["anthropic"], "Sign-in required — skipped")

        controller.evaluate(observations: [claude], now: now.addingTimeInterval(3_600))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(executed.count, 2)
    }
}
