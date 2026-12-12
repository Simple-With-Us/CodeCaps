import XCTest
import QuotaCore
@testable import CodeCaps

@MainActor
final class AutoStartNudgeTests: XCTestCase {
    func testCodexPrefersNewestRecognizedInstallWithoutBreakingTies() {
        XCTAssertEqual(AutoStartNudgeController.preferredCodexIndex([[0, 163, 0], [0, 171, 0]]), 1)
        XCTAssertEqual(AutoStartNudgeController.preferredCodexIndex([[0, 171, 0], [0, 171, 0]]), 0)
        XCTAssertEqual(AutoStartNudgeController.preferredCodexIndex([nil, nil]), 0)
    }

    func testCodexLaunchesInAnEmptyDirectoryWithBrowserAndWriteGuards() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: home) }
        let fake = home.appendingPathComponent("fake-codex")
        let script = #"""
        #!/bin/sh
        set -eu
        test "$#" = 6
        test "$1" = exec
        test "$2" = --skip-git-repo-check
        test "$3" = --sandbox
        test "$4" = read-only
        test "$5" = --ephemeral
        test "$6" = 'please reply with "codecaps" only' || exit 2
        test -z "$(/bin/ls -A)"
        test "$(/usr/bin/stat -f '%Lp' .)" = 700
        test "$BROWSER" = /usr/bin/true
        test "$XDG_OPEN" = /usr/bin/true
        case "$(command -v open)" in *codecaps-nudge-nobrowser-*/open) ;; *) exit 3 ;; esac
        /bin/pwd -P > "$HOME/cwd"
        command -v open > "$HOME/browser-stub"
        """# + "\n"
        try Data(script.utf8).write(to: fake)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let command = try XCTUnwrap(AutoStartPlatformCommand.command(for: "openai"))
        let outcome = await AutoStartNudgeController.runCommand(command, home: home, executable: fake)
        XCTAssertEqual(outcome, .succeeded)
        for receipt in ["cwd", "browser-stub"] {
            let path = try String(contentsOf: home.appendingPathComponent(receipt), encoding: .utf8)
                .trimmingCharacters(in: .newlines)
            XCTAssertFalse(fm.fileExists(atPath: path), "Temporary launch path leaked")
        }
        XCTAssertFalse(try XCTUnwrap(AutoStartPlatformCommand.command(for: "anthropic")).needsIsolatedWorkingDirectory)
    }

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
