import Darwin
import Foundation

/// Runs a quota-only helper without a shell, interactive input, or unbounded pipes.
final class BoundedQuotaProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func run(path: String, arguments: [String], home: URL, timeout: TimeInterval = 30,
             maxBytes: Int = 262_144, environment: [String: String] = [:]) async throws -> Data {
        try await runCapturingStandardError(path: path, arguments: arguments, home: home,
                                            timeout: timeout, maxBytes: maxBytes,
                                            environment: environment).stdout
    }

    /// Runs the helper and keeps its standard error as well as its standard
    /// output.  A helper that answers on stdout and explains itself on
    /// standard error needs both:  the caller that must recognise a sign-in
    /// prompt (so it never starts one) has to read what the helper said.
    func runCapturingStandardError(path: String, arguments: [String], home: URL, timeout: TimeInterval = 30,
                                   maxBytes: Int = 262_144,
                                   environment: [String: String] = [:]) async throws -> (stdout: Data, stderr: Data) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        try self.runBlocking(path: path, arguments: arguments, home: home, timeout: timeout,
                                             maxBytes: maxBytes, environment: environment)
                    })
                }
            }
        } onCancel: {
            self.lock.lock(); self.cancelled = true; self.lock.unlock()
        }
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock(); return cancelled }
    }

    private func runBlocking(path: String, arguments: [String], home: URL,
                             timeout: TimeInterval, maxBytes: Int,
                             environment: [String: String]) throws -> (stdout: Data, stderr: Data) {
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
        do {
            while true {
                if isCancelled { throw CancellationError() }
                if ProcessInfo.processInfo.systemUptime >= deadline { throw Failure.timedOut }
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
            guard process.terminationStatus == 0 else { throw Failure.unavailable }
            return (stdout: data, stderr: errorData)
        } catch {
            if process.isRunning {
                process.terminate()
                let stopDeadline = ProcessInfo.processInfo.systemUptime + 0.5
                while process.isRunning && ProcessInfo.processInfo.systemUptime < stopDeadline {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
            }
            throw error
        }
    }

    private enum Failure: Error { case timedOut, tooLarge, unavailable }
}
