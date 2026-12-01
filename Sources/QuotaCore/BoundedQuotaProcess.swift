import Darwin
import Foundation

/// Runs a quota-only helper without a shell, interactive input, or unbounded pipes.
final class BoundedQuotaProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    /// What a helper said and how it ended.
    ///
    /// The output is kept whatever the ending was.  A helper that has to
    /// sign in says so and then exits non-zero, or waits for a browser that
    /// never opens, and the caller has to be able to read what it said:
    /// CodeCaps reads it to recognise a sign-in request (owner, 2026-11-30:
    /// a browser window every three minutes).
    struct Outcome {
        let stdout: Data
        let stderr: Data
        let exitStatus: Int32
        let timedOut: Bool
    }

    func run(path: String, arguments: [String], home: URL, timeout: TimeInterval = 30,
             maxBytes: Int = 262_144, environment: [String: String] = [:]) async throws -> Data {
        let outcome = try await runReportingOutcome(path: path, arguments: arguments, home: home,
                                                    timeout: timeout, maxBytes: maxBytes,
                                                    environment: environment)
        if outcome.timedOut { throw Failure.timedOut }
        guard outcome.exitStatus == 0 else { throw Failure.unavailable }
        return outcome.stdout
    }

    /// Runs the helper and keeps its standard error as well as its standard
    /// output.  A helper that answers on stdout and explains itself on
    /// standard error needs both:  the caller that must recognise a sign-in
    /// prompt (so it never starts one) has to read what the helper said.
    func runCapturingStandardError(path: String, arguments: [String], home: URL, timeout: TimeInterval = 30,
                                   maxBytes: Int = 262_144,
                                   environment: [String: String] = [:]) async throws -> (stdout: Data, stderr: Data) {
        let outcome = try await runReportingOutcome(path: path, arguments: arguments, home: home,
                                                    timeout: timeout, maxBytes: maxBytes,
                                                    environment: environment)
        if outcome.timedOut { throw Failure.timedOut }
        guard outcome.exitStatus == 0 else { throw Failure.unavailable }
        return (stdout: outcome.stdout, stderr: outcome.stderr)
    }

    /// Runs the helper and reports what it said and how it ended, whatever
    /// that was.  A non-zero exit and a timeout are reported rather than
    /// thrown, because the words a helper left behind are often the whole
    /// answer:  a helper that wants a sign-in says so before it gives up.
    func runReportingOutcome(path: String, arguments: [String], home: URL, timeout: TimeInterval = 30,
                             maxBytes: Int = 262_144,
                             environment: [String: String] = [:]) async throws -> Outcome {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        try self.runCollecting(path: path, arguments: arguments, home: home, timeout: timeout,
                                               maxBytes: maxBytes, environment: environment)
                    })
                }
            }
        } onCancel: {
            self.lock.lock(); self.cancelled = true; self.lock.unlock()
        }
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }; return cancelled
    }

    private func runCollecting(path: String, arguments: [String], home: URL,
                                timeout: TimeInterval, maxBytes: Int,
                                environment: [String: String]) throws -> Outcome {
        guard !isCancelled else { throw CancellationError() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        var childEnvironment = ["HOME": home.path,
                                "PATH": "\(home.path)/.gbu/bin:\(home.path)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
                                "NO_COLOR": "1"]
        // The caller's own variables win:  a caller that stubs the PATH (so a
        // helper cannot open a browser) must be able to replace it.
        childEnvironment.merge(environment) { _, new in new }
        process.environment = childEnvironment
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        let errorOutput = Pipe()
        process.standardOutput = output
        process.standardError = errorOutput
        let reader = output.fileHandleForReading
        let errorReader = errorOutput.fileHandleForReading
        defer { try? reader.close(); try? errorReader.close() }
        try process.run()
        try? output.fileHandleForWriting.close()
        try? errorOutput.fileHandleForWriting.close()
        let descriptor = reader.fileDescriptor
        let errorDescriptor = errorReader.fileDescriptor
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        _ = fcntl(errorDescriptor, F_SETFL, fcntl(errorDescriptor, F_GETFL) | O_NONBLOCK)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var data = Data()
        var errorData = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        var timedOut = false
        do {
            while true {
                if isCancelled { throw CancellationError() }
                if ProcessInfo.processInfo.systemUptime >= deadline { timedOut = true; break }
                let count = Darwin.read(descriptor, &buffer, buffer.count)
                if count > 0 {
                    guard data.count + count <= maxBytes else { throw Failure.tooLarge }
                    data.append(contentsOf: buffer.prefix(count))
                    continue
                }
                let errorCount = Darwin.read(errorDescriptor, &buffer, buffer.count)
                if errorCount > 0 {
                    // Standard error is read so a caller can recognise a
                    // sign-in request in it.  Too much of it is dropped
                    // rather than failing the run:  a helper's chatter is not
                    // a reason to refuse its answer.
                    if errorData.count + errorCount <= maxBytes {
                        errorData.append(contentsOf: buffer.prefix(errorCount))
                    }
                    continue
                }
                if count < 0 && errno != EAGAIN && errno != EINTR { throw Failure.unavailable }
                if !process.isRunning { break }
                Thread.sleep(forTimeInterval: 0.03)
            }
            // A helper that is still running has no termination status yet,
            // so the status is read only when it ended on its own.
            var status: Int32 = -1
            if timedOut { stop(process) } else { status = process.terminationStatus }
            return Outcome(stdout: data, stderr: errorData, exitStatus: status, timedOut: timedOut)
        } catch {
            stop(process)
            throw error
        }
    }

    /// Stops a helper that is still running, so a timeout leaves nothing
    /// behind.
    private func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let stopDeadline = ProcessInfo.processInfo.systemUptime + 0.5
        while process.isRunning && ProcessInfo.processInfo.systemUptime < stopDeadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
    }

    private enum Failure: Error { case timedOut, tooLarge, unavailable }
}
