import Foundation
import XCTest
@testable import QuotaCore

final class BoundedQuotaProcessTests: XCTestCase {
    func testCapturesOutputWithoutAShell() async throws {
        let data = try await BoundedQuotaProcess().run(path: "/usr/bin/printf", arguments: ["quota-data"], home: temporaryHome)
        XCTAssertEqual(String(data: data, encoding: .utf8), "quota-data")
    }

    func testRejectsOutputBeyondTheLimit() async {
        do {
            _ = try await BoundedQuotaProcess().run(path: "/usr/bin/yes", arguments: [], home: temporaryHome, maxBytes: 4096)
            XCTFail("Unbounded output was accepted")
        } catch {}
    }

    func testTimeoutTerminatesTheOwnedHelper() async {
        do {
            _ = try await BoundedQuotaProcess().run(path: "/bin/sleep", arguments: ["30"], home: temporaryHome, timeout: 0.1)
            XCTFail("A slow helper escaped its timeout")
        } catch {}
    }

    func testCancellationStopsTheOwnedHelper() async {
        let task = Task {
            try await BoundedQuotaProcess().run(path: "/bin/sleep", arguments: ["30"], home: temporaryHome)
        }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled helper succeeded") }
        catch is CancellationError {}
        catch { XCTFail("Expected cancellation") }
    }

    /// A helper's standard error is kept as well as its standard output:  a
    /// caller that must recognise a sign-in request has to read what the
    /// helper said.
    func testKeepsStandardErrorBesideStandardOutput() async throws {
        let result = try await BoundedQuotaProcess().runCapturingStandardError(
            path: "/bin/sh", arguments: ["-c", "printf out; printf err >&2"], home: temporaryHome)
        XCTAssertEqual(String(data: result.stdout, encoding: .utf8), "out")
        XCTAssertEqual(String(data: result.stderr, encoding: .utf8), "err")
    }

    /// The caller's own environment wins, so a caller can replace the PATH
    /// (to stop a helper opening a browser) and add its own variables.
    func testTheCallersEnvironmentReplacesTheDefault() async throws {
        let result = try await BoundedQuotaProcess().runCapturingStandardError(
            path: "/bin/sh", arguments: ["-c", "printf '%s' \"$PATH\"; printf '%s' \"$BROWSER\""],
            home: temporaryHome, environment: ["PATH": "/stubbed", "BROWSER": "/usr/bin/true"])
        XCTAssertEqual(String(data: result.stdout, encoding: .utf8), "/stubbed/usr/bin/true")
    }

    /// A helper that ends by failing still says what it said:  the words a
    /// helper leaves behind are often the whole answer (a helper that wants a
    /// sign-in says so and then fails).
    func testAFailedHelperStillReportsWhatItSaid() async throws {
        let outcome = try await BoundedQuotaProcess().runReportingOutcome(
            path: "/bin/sh", arguments: ["-c", "printf 'sign in please' >&2; exit 3"], home: temporaryHome)
        XCTAssertEqual(outcome.exitStatus, 3)
        XCTAssertFalse(outcome.timedOut)
        XCTAssertEqual(String(data: outcome.stderr, encoding: .utf8), "sign in please")
    }

    /// A helper that hangs is stopped at the deadline, and what it managed to
    /// say is kept.
    func testAHelperThatHangsIsStoppedAndItsWordsAreKept() async throws {
        let outcome = try await BoundedQuotaProcess().runReportingOutcome(
            path: "/bin/sh", arguments: ["-c", "printf 'sign in please' >&2; exec sleep 30"],
            home: temporaryHome, timeout: 0.3)
        XCTAssertTrue(outcome.timedOut)
        XCTAssertEqual(String(data: outcome.stderr, encoding: .utf8), "sign in please")
    }

    private var temporaryHome: URL { FileManager.default.temporaryDirectory }
}
