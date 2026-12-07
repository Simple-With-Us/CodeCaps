import Darwin
import Foundation
import QuotaCore

/// Coordinates wait-to-start detection and bounded headless CLI nudges.
@MainActor
final class AutoStartNudgeController: ObservableObject {
    enum NudgeOutcome: Equatable, Sendable {
        case succeeded
        case signInRequired
        case unavailable(String)
        case timedOut
    }

    @Published var preferences: AutoStartPreferences {
        didSet { preferences.save(to: defaults) }
    }
    @Published private(set) var waitingCandidates: [String: AutoStartCandidate] = [:]
    @Published private(set) var lastNudgeStatus: [String: String] = [:]

    private let defaults: UserDefaults
    private let homeDirectory: URL
    private let runner: @Sendable (AutoStartPlatformCommand, URL) async -> NudgeOutcome
    private var monitor = AutoStartWindowMonitor()
    private var lastAttemptAt: [String: Date] = [:]
    private var signInBackoffUntil: [String: Date] = [:]
    private var inFlightKeys = Set<String>()

    static let nudgeCooldown: TimeInterval = 30 * 60
    static let signInBackoff: TimeInterval = 6 * 3_600

    init(
        defaults: UserDefaults = .standard,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        runner: (@Sendable (AutoStartPlatformCommand, URL) async -> NudgeOutcome)? = nil
    ) {
        self.defaults = defaults
        self.homeDirectory = homeDirectory
        self.preferences = AutoStartPreferences.load(from: defaults)
        self.runner = runner ?? Self.defaultRunner
    }

    func isEnabled(platformKey: String, cadence: AutoStartCadence) -> Bool {
        preferences.isEnabled(platformKey: platformKey, cadence: cadence)
    }

    func setEnabled(_ enabled: Bool, platformKey: String, cadence: AutoStartCadence) {
        preferences.setEnabled(enabled, platformKey: platformKey, cadence: cadence)
    }

    func waitingStatus(for platformKey: String) -> String? {
        let matches = waitingCandidates.values
            .filter { $0.platformKey == platformKey }
            .sorted { $0.cadence.rawValue < $1.cadence.rawValue }
        if let first = matches.first {
            let cadences = matches.map(\.cadence.title).joined(separator: ", ")
            return "\(cadences): \(first.reason.summary)"
        }
        return lastNudgeStatus[platformKey]
    }

    func evaluate(observations: [AutoStartWindowObservation], now: Date = Date()) {
        let detected = monitor.evaluate(observations, now: now)
        var nextWaiting: [String: AutoStartCandidate] = [:]
        for candidate in detected {
            let key = AutoStartPreferences.preferenceKey(platformKey: candidate.platformKey, cadence: candidate.cadence)
            nextWaiting[key] = candidate
        }
        waitingCandidates = nextWaiting

        for (key, candidate) in nextWaiting {
            guard isEnabled(platformKey: candidate.platformKey, cadence: candidate.cadence) else { continue }
            guard let command = AutoStartPlatformCommand.command(for: candidate.platformKey) else { continue }
            if let until = signInBackoffUntil[candidate.platformKey], now < until { continue }
            if let last = lastAttemptAt[key], now.timeIntervalSince(last) < Self.nudgeCooldown { continue }
            guard !inFlightKeys.contains(key) else { continue }

            lastAttemptAt[key] = now
            inFlightKeys.insert(key)
            let home = homeDirectory
            let runner = self.runner
            Task { @MainActor [weak self] in
                let outcome = await runner(command, home)
                guard let self else { return }
                self.inFlightKeys.remove(key)
                switch outcome {
                case .succeeded:
                    let stamp = now.formatted(date: .omitted, time: .shortened)
                    self.lastNudgeStatus[candidate.platformKey] = "Nudged \(candidate.cadence.title) at \(stamp)"
                case .signInRequired:
                    self.signInBackoffUntil[candidate.platformKey] = now.addingTimeInterval(Self.signInBackoff)
                    self.lastNudgeStatus[candidate.platformKey] = "Sign-in required — skipped"
                case .timedOut:
                    self.lastNudgeStatus[candidate.platformKey] = "Nudge timed out"
                case .unavailable(let reason):
                    self.lastNudgeStatus[candidate.platformKey] = reason
                }
            }
        }
    }

    private nonisolated static func defaultRunner(command: AutoStartPlatformCommand, home: URL) async -> NudgeOutcome {
        guard let executable = resolveExecutable(names: command.executableNames, home: home) else {
            return .unavailable("CLI not installed")
        }
        // The child's PATH is the user's own PATH first, then the well-known
        // install directories, so CLIs installed anywhere the user can run
        // them are found and keep the PATH their own subprocesses need.
        let parentEnv = ProcessInfo.processInfo.environment
        var pathDirs: [String] = []
        func addPath(_ value: String) {
            for dir in value.split(separator: ":") {
                let dir = String(dir)
                if !dir.isEmpty && !pathDirs.contains(dir) { pathDirs.append(dir) }
            }
        }
        addPath(parentEnv["PATH"] ?? "")
        addPath("\(home.path)/.local/bin:\(home.path)/.antigravity/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin")
        let basePath = pathDirs.joined(separator: ":")
        var env: [String: String] = ["PATH": basePath]
        var cleanup: (() -> Void)?
        if command.usesBrowserGuard {
            // Fail closed: without the no-browser stub the CLI could open a
            // browser from the refresh loop, so a stub failure is a skip,
            // never a run without the guard.
            guard let stub = try? stubbedNoBrowserPath(base: basePath) else {
                return .unavailable("Could not create the no-browser guard")
            }
            env = [
                "PATH": stub.path,
                "BROWSER": "/usr/bin/true",
                "XDG_OPEN": "/usr/bin/true",
            ]
            cleanup = stub.cleanup
        }
        defer { cleanup?() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = command.arguments
        // Minimal child environment: only what a CLI needs to run.  The
        // parent app's full environment is never inherited, so unrelated
        // app variables and credentials do not leak into spawned CLIs.
        var childEnv: [String: String] = [:]
        for key in ["LANG", "LC_ALL", "LC_CTYPE", "TERM", "USER", "LOGNAME", "TMPDIR", "SHELL"] {
            if let value = parentEnv[key] { childEnv[key] = value }
        }
        childEnv["HOME"] = home.path
        childEnv["NO_COLOR"] = "1"
        childEnv.merge(env) { _, new in new }
        process.environment = childEnv
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err

        do {
            try process.run()
        } catch {
            try? out.fileHandleForWriting.close()
            try? err.fileHandleForWriting.close()
            return .unavailable("Could not launch CLI")
        }
        try? out.fileHandleForWriting.close()
        try? err.fileHandleForWriting.close()

        // Drain both pipes while the child runs: output larger than a pipe
        // buffer would otherwise block the child until the deadline killed
        // a healthy run as a spurious timeout.
        let outTask = Task.detached { out.fileHandleForReading.readDataToEndOfFile() }
        let errTask = Task.detached { err.fileHandleForReading.readDataToEndOfFile() }

        let deadline = Date().addingTimeInterval(20)
        while process.isRunning && Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if process.isRunning {
            // Escalate past SIGTERM and wait for exit before returning, so a
            // timed-out child cannot outlive the nudge and overlap the next
            // session for the same key.
            process.terminate()
            let graceDeadline = Date().addingTimeInterval(2)
            while process.isRunning && Date() < graceDeadline {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                let killDeadline = Date().addingTimeInterval(2)
                while process.isRunning && Date() < killDeadline {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
            }
            _ = await outTask.value
            _ = await errTask.value
            return .timedOut
        }
        let stdoutData = await outTask.value
        let stderrData = await errTask.value
        let stdoutText = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderrText = String(data: stderrData, encoding: .utf8) ?? ""
        let combined = stdoutText + "\n" + stderrText
        if AutoStartPlatformCommand.mentionsSignIn(combined) {
            return .signInRequired
        }
        return process.terminationStatus == 0 ? .succeeded : .unavailable("CLI exited with status \(process.terminationStatus)")
    }

    private nonisolated static func resolveExecutable(names: [String], home: URL) -> String? {
        var directories = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init)
        for dir in [
            home.appendingPathComponent(".local/bin").path,
            home.appendingPathComponent(".antigravity/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
        ] where !directories.contains(dir) {
            directories.append(dir)
        }
        let fm = FileManager.default
        for name in names {
            for dir in directories {
                let candidate = (dir as NSString).appendingPathComponent(name)
                if fm.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    private nonisolated static func stubbedNoBrowserPath(base: String) throws -> (path: String, cleanup: () -> Void) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("codecaps-nudge-nobrowser-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for tool in ["open", "xdg-open"] {
            let script = dir.appendingPathComponent(tool)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        }
        return (path: "\(dir.path):\(base)", cleanup: { try? FileManager.default.removeItem(at: dir) })
    }
}
