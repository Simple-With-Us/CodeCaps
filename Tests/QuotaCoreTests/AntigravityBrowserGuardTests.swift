import Foundation
import XCTest
@testable import QuotaCore

/// The Antigravity IDE CLI can drop into an interactive Google sign-in, and
/// that sign-in opens a browser.  A background refresh has nowhere to put
/// that flow, so the CLI runs under a guard that makes the window impossible
/// and the request reportable (owner, 2026-11-30:  a browser window every
/// three minutes).
final class AntigravityBrowserGuardTests: XCTestCase {
    func testTheStubbedPathReplacesOpenWithANoOp() throws {
        let result = try AntigravityBrowserGuard.stubbedPath(base: "/usr/bin:/bin")
        defer { result.cleanup() }
        let stub = result.path.split(separator: ":").first.map(String.init)
        XCTAssertNotNil(stub, "the stub directory must come first in the PATH")
        let directory = try XCTUnwrap(stub)
        let open = directory + "/open"
        XCTAssertTrue(FileManager.default.fileExists(atPath: open))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: open))
        // The stub does nothing at all:  it opens nothing and says nothing.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: open)
        process.arguments = ["https://example.com"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "the stub must succeed without opening anything")
    }

    func testTheCleanupRemovesTheStub() throws {
        let result = try AntigravityBrowserGuard.stubbedPath(base: "/usr/bin")
        let directory = try XCTUnwrap(result.path.split(separator: ":").first.map(String.init))
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory))
        result.cleanup()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory),
                       "the stub must not be left behind on the owner's disk")
    }

    func testTheEnvironmentNamesANoOpBrowser() throws {
        let result = try AntigravityBrowserGuard.stubbedPath(base: "/usr/bin")
        defer { result.cleanup() }
        let environment = AntigravityBrowserGuard.environment(path: result.path)
        XCTAssertEqual(environment["BROWSER"], "/usr/bin/true")
        XCTAssertEqual(environment["XDG_OPEN"], "/usr/bin/true")
        XCTAssertEqual(environment["PATH"], result.path)
    }

    func testASignInRequestIsRecognised() {
        XCTAssertTrue(AntigravityBrowserGuard.mentionsSignIn("Please sign in to Google to continue."))
        XCTAssertTrue(AntigravityBrowserGuard.mentionsSignIn("Sign-in required"))
        XCTAssertTrue(AntigravityBrowserGuard.mentionsSignIn("please log in again"))
        XCTAssertTrue(AntigravityBrowserGuard.mentionsSignIn("Run `agy login` to authenticate"))
        XCTAssertTrue(AntigravityBrowserGuard.mentionsSignIn("Not authenticated"))
    }

    func testAQuotaAnswerIsNotASignInRequest() {
        XCTAssertFalse(AntigravityBrowserGuard.mentionsSignIn(Self.quotaSummary))
        XCTAssertFalse(AntigravityBrowserGuard.mentionsSignIn("Remaining 27% of the weekly limit"))
    }

    /// The sign-in request is remembered, so a refresh asks once instead of
    /// asking on every tick.
    func testTheSignInRequestIsRememberedForTheInterval() {
        let backoff = AntigravitySignInBackoff(interval: 3_600)
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(backoff.mayProbe(now: now), "the first ask is allowed")
        XCTAssertFalse(backoff.wantsSignIn(now: now))
        backoff.noteSignInAsked(now: now)
        XCTAssertFalse(backoff.mayProbe(now: now.addingTimeInterval(60)),
                       "a sign-in that was just asked for is not asked again")
        XCTAssertTrue(backoff.wantsSignIn(now: now.addingTimeInterval(60)))
        XCTAssertTrue(backoff.mayProbe(now: now.addingTimeInterval(3_601)),
                      "the helper is asked again once the interval has passed")
        XCTAssertFalse(backoff.wantsSignIn(now: now.addingTimeInterval(3_601)))
    }

    /// A helper that merely could not answer is left alone briefly, but it
    /// is not a sign-in request:  the owner would run a sign-in that was
    /// never asked for.
    func testAnUnansweredHelperIsLeftAloneBrieflyWithoutAskingForASignIn() {
        let backoff = AntigravitySignInBackoff(interval: 3_600, unansweredInterval: 300)
        let now = Date(timeIntervalSince1970: 1_000)
        backoff.noteUnanswered(now: now)
        XCTAssertFalse(backoff.mayProbe(now: now.addingTimeInterval(60)),
                       "a helper that just failed is not asked again straight away")
        XCTAssertFalse(backoff.wantsSignIn(now: now.addingTimeInterval(60)),
                       "a failure is not a sign-in request")
        XCTAssertTrue(backoff.mayProbe(now: now.addingTimeInterval(301)),
                      "the helper is asked again after a few minutes")
    }

    private static let quotaSummary = #"{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.27}]}]}}}"#
}
