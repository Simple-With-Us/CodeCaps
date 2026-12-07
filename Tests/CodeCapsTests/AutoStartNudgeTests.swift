import XCTest
import QuotaCore
@testable import CodeCaps

@MainActor
final class AutoStartNudgeTests: XCTestCase {
    func testOptInCooldownAndSignInBackoff() async {
        let suite = "AutoStartNudgeTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = RunnerState()
        let controller = AutoStartNudgeController(defaults: defaults) { command, _ in
            state.record(command.platformKey)
            return state.nextOutcome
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
        XCTAssertEqual(state.executed, ["google-antigravity:gemini"])

        // Cooldown prevents repeating within 30 minutes.
        controller.evaluate(observations: [ag], now: now.addingTimeInterval(600))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(state.executed.count, 1)

        // Sign-in prompt triggers 6h backoff.
        state.nextOutcome = .signInRequired
        controller.setEnabled(true, platformKey: "anthropic", cadence: .fiveHour)
        controller.evaluate(observations: [claude], now: now.addingTimeInterval(700))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(state.executed, ["google-antigravity:gemini", "anthropic"])
        XCTAssertEqual(controller.lastNudgeStatus["anthropic"], "Sign-in required — skipped")

        controller.evaluate(observations: [claude], now: now.addingTimeInterval(3_600))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(state.executed.count, 2)
    }
}

/// Thread-safe runner state for the @Sendable nudge runner: the closure
/// must not capture and mutate local variables, so all mutation goes
/// through this lock-backed reference type.
private final class RunnerState: @unchecked Sendable {
    private let lock = NSLock()
    private var _executed: [String] = []
    private var _nextOutcome: AutoStartNudgeController.NudgeOutcome = .succeeded

    var executed: [String] {
        lock.lock()
        defer { lock.unlock() }
        return _executed
    }

    var nextOutcome: AutoStartNudgeController.NudgeOutcome {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _nextOutcome
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            _nextOutcome = newValue
        }
    }

    func record(_ platformKey: String) {
        lock.lock()
        defer { lock.unlock() }
        _executed.append(platformKey)
    }
}
