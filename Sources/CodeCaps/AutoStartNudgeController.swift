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
    private var nudgedEpisodes: [String: String] = [:]
    private var inFlightKeys = Set<String>()

    static let nudgeCooldown: TimeInterval = 30 * 60
    static let signInBackoff: TimeInterval = 6 * 3_600
    private static let lastAttemptKey = "autoStartNudgeLastAttemptV1"
    private static let signInBackoffKey = "autoStartNudgeSignInBackoffV1"

    private func persistLimits() {
        defaults.set(Self.encodeDates(lastAttemptAt), forKey: Self.lastAttemptKey)
        defaults.set(Self.encodeDates(signInBackoffUntil), forKey: Self.signInBackoffKey)
    }

    private static func encodeDates(_ dates: [String: Date]) -> [String: Double] {
        dates.mapValues { $0.timeIntervalSince1970 }
    }

    private static func loadDates(from defaults: UserDefaults, key: String) -> [String: Date] {
        guard let stored = defaults.dictionary(forKey: key) as? [String: Double] else { return [:] }
        return stored.mapValues { Date(timeIntervalSince1970: $0) }
    }

    init(
        defaults: UserDefaults = .standard,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        runner: (@Sendable (AutoStartPlatformCommand, URL) async -> NudgeOutcome)? = nil
    ) {
        self.defaults = defaults
        self.homeDirectory = homeDirectory
        self.preferences = AutoStartPreferences.load(from: defaults)
        self.runner = runner ?? Self.defaultRunner
        // The cooldown and the sign-in backoff survive a relaunch: without
        // this, a restarted app re-nudged a still-waiting window at once
        // and re-asked a CLI that had already demanded sign-in.
        self.lastAttemptAt = Self.loadDates(from: defaults, key: Self.lastAttemptKey)
        self.signInBackoffUntil = Self.loadDates(from: defaults, key: Self.signInBackoffKey)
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
        if !matches.isEmpty {
            // Each cadence reports its own reason: a 5h window whose timer
            // ended and a 7d window that never started are different states.
            return matches.map { "\($0.cadence.title): \($0.reason.summary)" }
                .joined(separator: "; ")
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
        // Episodes that ended (or changed reason) lose their receipt, so a
        // later, genuinely new waiting episode is nudged again.
        nudgedEpisodes = nudgedEpisodes.filter { key, reason in
            nextWaiting[key]?.reason.rawValue == reason
        }

        for (key, candidate) in nextWaiting {
            guard isEnabled(platformKey: candidate.platformKey, cadence: candidate.cadence) else { continue }
            guard let command = AutoStartPlatformCommand.command(for: candidate.platformKey) else { continue }
            // The sign-in backoff is checked below under the executable
            // key, so one pool's sign-in request also suppresses the other
            // pool that shares the same CLI and the same saved login.
            if let last = lastAttemptAt[key], now.timeIntervalSince(last) < Self.nudgeCooldown { continue }
            // Serialize by executable, not by platform|cadence: the two
            // Antigravity pools share the one `agy` binary, and two
            // concurrent `agy -p` runs can both reach its interactive
            // sign-in path.  Cooldowns above stay per platform|cadence.
            let flightKey = command.executableNames.first ?? candidate.platformKey
            if let until = signInBackoffUntil[flightKey], now < until { continue }
            guard !inFlightKeys.contains(flightKey) else { continue }
            // One successful nudge per waiting episode: while the monitor
            // keeps reporting the same candidate with the same reason, do
            // not spend another CLI run every cooldown.  The receipt is
            // cleared below when the candidate disappears (a fresh reading
            // shows an active timer) or its reason changes.
            if nudgedEpisodes[key] == candidate.reason.rawValue { continue }

            lastAttemptAt[key] = now
            persistLimits()
            inFlightKeys.insert(flightKey)
            let home = homeDirectory
            let runner = self.runner
            Task { @MainActor [weak self] in
                let outcome = await runner(command, home)
                guard let self else { return }
                self.inFlightKeys.remove(flightKey)
                switch outcome {
                case .succeeded:
                    self.nudgedEpisodes[key] = candidate.reason.rawValue
                    let stamp = now.formatted(date: .omitted, time: .shortened)
                    self.lastNudgeStatus[candidate.platformKey] = "\(candidate.cadence.title) nudge CLI finished at \(stamp)"
                case .signInRequired:
                    self.signInBackoffUntil[flightKey] = now.addingTimeInterval(Self.signInBackoff)
                    self.persistLimits()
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
        let candidates = executableCandidates(names: command.executableNames, home: home)
        guard var executable = candidates.first else { return .unavailable("CLI not installed") }
        if command.needsIsolatedWorkingDirectory, candidates.count > 1 {
            // GUI PATH can find an older install before a newer one. Probe local
            // versions only; never fail over by sending a second live nudge.
            let versions = await withTaskGroup(of: (Int, [Int]?).self, returning: [[Int]?].self) { group in
                for (index, path) in candidates.prefix(6).enumerated() {
                    group.addTask { (index, await codexVersion(at: path, home: home)) }
                }
                var versions = [[Int]?](repeating: nil, count: min(candidates.count, 6))
                for await (index, version) in group { versions[index] = version }
                return versions
            }
            executable = candidates[preferredCodexIndex(versions)]
        }
        return await runCommand(command, home: home, executable: URL(fileURLWithPath: executable))
    }

    /// Run a resolved CLI. Tests pass a fake executable and never call a provider.
    nonisolated static func runCommand(
        _ command: AutoStartPlatformCommand, home: URL, executable: URL
    ) async -> NudgeOutcome {
        let workDirectory: URL?
        if command.needsIsolatedWorkingDirectory {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("codecaps-nudge-codex-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                return .unavailable("Could not create the Codex nudge working directory")
            }
            workDirectory = directory
        } else {
            workDirectory = nil
        }
        defer {
            if let workDirectory { try? FileManager.default.removeItem(at: workDirectory) }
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
        process.executableURL = executable
        if let workDirectory { process.currentDirectoryURL = workDirectory }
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

        // Drain both pipes asynchronously while the child runs: output
        // larger than a pipe buffer would otherwise block the child until
        // the deadline killed a healthy run as a spurious timeout.  The
        // handler runs on the file handle's own queue (no blocked pool
        // thread) and keeps at most `drainCap` bytes, so a verbose CLI
        // cannot grow this app's memory without bound.
        let outDrain = PipeDrain(handle: out.fileHandleForReading)
        let errDrain = PipeDrain(handle: err.fileHandleForReading)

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
            // A descendant can keep a pipe open past the child's death, so
            // the drains get a bounded grace, never an unbounded wait.  The
            // captured output still gets its sign-in check: a CLI that
            // printed a sign-in prompt and then hung is a sign-in skip with
            // its six-hour backoff, not a plain timeout retried next cycle.
            await outDrain.waitForEOF(timeout: 1)
            await errDrain.waitForEOF(timeout: 1)
            let timedOutText = outDrain.text + "\n" + errDrain.text
            if AutoStartPlatformCommand.mentionsSignIn(timedOutText) {
                return .signInRequired
            }
            return .timedOut
        }
        await outDrain.waitForEOF(timeout: 2)
        await errDrain.waitForEOF(timeout: 2)
        let combined = outDrain.text + "\n" + errDrain.text
        // A successful run is a success even when its output happens to
        // contain a generic word like "login": the sign-in classification
        // (and its six-hour backoff) is only for runs that actually failed.
        if process.terminationStatus != 0, AutoStartPlatformCommand.mentionsSignIn(combined) {
            return .signInRequired
        }
        return process.terminationStatus == 0 ? .succeeded : .unavailable("CLI exited with status \(process.terminationStatus)")
    }

    private nonisolated static func executableCandidates(names: [String], home: URL) -> [String] {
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
        var found: [String] = []
        var seen = Set<String>()
        for name in names {
            for dir in directories where dir.hasPrefix("/") {
                let path = (dir as NSString).appendingPathComponent(name)
                let identity = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                if fm.isExecutableFile(atPath: path), seen.insert(identity).inserted {
                    found.append(path)
                }
            }
        }
        return found
    }

    /// Highest parsed version wins; ties and unrecognized versions keep PATH order.
    nonisolated static func preferredCodexIndex(_ versions: [[Int]?]) -> Int {
        var best: [Int] = []
        var selected = 0
        for (index, version) in versions.enumerated() {
            if let version, best.lexicographicallyPrecedes(version) {
                best = version
                selected = index
            }
        }
        return selected
    }

    private nonisolated static func codexVersion(at path: String, home: URL) async -> [Int]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--version"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let inherited = ProcessInfo.processInfo.environment["PATH"] ?? ""
        process.environment = [
            "HOME": home.path, "NO_COLOR": "1",
            "PATH": inherited + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
        ]
        let output = Pipe()
        process.standardOutput = output
        let drain = PipeDrain(handle: output.fileHandleForReading)
        do { try process.run() } catch { return nil }
        try? output.fileHandleForWriting.close()
        let deadline = Date().addingTimeInterval(1)
        while process.isRunning && Date() < deadline {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        await drain.waitForEOF(timeout: 0.25)
        let parts = drain.text.split(whereSeparator: \.isWhitespace)
        guard parts.count == 2, parts[0] == "codex-cli" else { return nil }
        let numbers = parts[1].split(separator: ".").compactMap { Int($0) }
        return numbers.count == 3 ? numbers : nil
    }

    /// Asynchronous, capped pipe drain: `readabilityHandler` fires on the
    /// handle's own dispatch queue, so nothing blocks a cooperative-pool
    /// thread, and retained output is capped so a verbose child cannot
    /// grow memory without bound (excess output is read and discarded).
    private final class PipeDrain: @unchecked Sendable {
        static let cap = 256 * 1024
        private let lock = NSLock()
        private var data = Data()
        private var sawEOF = false

        init(handle: FileHandle) {
            handle.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                guard let self else { return }
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    self.lock.lock()
                    self.sawEOF = true
                    self.lock.unlock()
                    return
                }
                self.lock.lock()
                if self.data.count < Self.cap {
                    self.data.append(chunk.prefix(Self.cap - self.data.count))
                }
                self.lock.unlock()
            }
        }

        var isEOF: Bool {
            lock.lock()
            defer { lock.unlock() }
            return sawEOF
        }

        var text: String {
            lock.lock()
            defer { lock.unlock() }
            return String(data: data, encoding: .utf8) ?? ""
        }

        /// Bounded EOF wait: a descendant holding the pipe open must not
        /// block the nudge past `timeout`.
        func waitForEOF(timeout: TimeInterval) async {
            let deadline = Date().addingTimeInterval(timeout)
            while !isEOF && Date() < deadline {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
    }

    private nonisolated static func stubbedNoBrowserPath(base: String) throws -> (path: String, cleanup: () -> Void) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("codecaps-nudge-nobrowser-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for tool in ["open", "xdg-open"] {
                let script = dir.appendingPathComponent(tool)
                try Data("#!/bin/sh\nexit 0\n".utf8).write(to: script)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            }
        } catch {
            // A half-written stub directory must not leak into the temp
            // directory when a write or permission change fails midway.
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        return (path: "\(dir.path):\(base)", cleanup: { try? FileManager.default.removeItem(at: dir) })
    }
}
