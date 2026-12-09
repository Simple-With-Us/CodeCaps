import Foundation
import XCTest
@testable import QuotaCore

final class AntigravitySummaryReaderTests: XCTestCase {
    func testMapsOnlyExplicitGroupedWindows() async {
        let reader = AntigravitySummaryReader(fetchSummary: {
            Data(#"{"response":{"groups":[{"displayName":"Gemini Models","buckets":[{"bucketId":"gemini-weekly","displayName":"Weekly Limit","window":"weekly","remainingFraction":0.8,"resetTime":"2026-09-20T00:00:00Z"},{"bucketId":"gemini-5h","window":"5h","remainingFraction":0.4,"resetTime":"2026-09-13T12:00:00Z"}]},{"displayName":"Claude and GPT models","buckets":[{"bucketId":"3p-weekly","window":"weekly","remainingFraction":0.7},{"bucketId":"3p-5h","window":"5h","remainingFraction":0.2}]}]}}"#.utf8)
        })
        let result = await reader.read()
        XCTAssertEqual(result.windows.count, 4)
        XCTAssertEqual(result.windows.first(where: { $0.window == "weekly" && $0.label.hasPrefix("Gemini") })?.remainingPercent, 80)
        XCTAssertEqual(result.windows.first(where: { $0.window == "5h" && $0.label.hasPrefix("Third") })?.remainingPercent, 20)
        XCTAssertTrue(result.windows.allSatisfy { $0.providerKey == "google-antigravity" && $0.sourceApp == "local-mac" })
    }

    func testUnknownOrOversizedSummaryIsUnavailable() async {
        let reader = AntigravitySummaryReader(fetchSummary: { Data(#"{"response":{"groups":[{"displayName":"Other","buckets":[]}]}}"#.utf8) })
        let result = await reader.read()
        XCTAssertEqual(result.issues["google-antigravity"], "Antigravity grouped quota is unavailable.")
    }

    /// A bucket that reports no fraction means none remains, not that the
    /// reading is unknown.  Owner 2026-09-04: an omitted remaining value (N/A
    /// in the provider's table) means the allowance is spent, so "treat as
    /// exhausted 0%, not 'unknown' and not 100%".  The Usage Monitor collector
    /// and BotFleet's `isAntigravityModelCapped` both say the same thing.
    ///
    /// Reading it as unknown is what let the Mac show quota that was not
    /// there: the weekly dropped out of its pool's count and the five-hour
    /// window drove the pool's headline instead.
    func testABucketWithNoFractionIsExhaustedRatherThanUnknown() async {
        let reader = AntigravitySummaryReader(fetchSummary: {
            Data(#"{"response":{"groups":[{"displayName":"Gemini Models","buckets":[{"bucketId":"gemini-weekly","displayName":"Weekly Limit","window":"weekly","resetTime":"2026-09-20T00:00:00Z"},{"bucketId":"gemini-5h","window":"5h","remainingFraction":0.4,"resetTime":"2026-09-13T12:00:00Z"}]}]}}"#.utf8)
        })
        let result = await reader.read()
        let weekly = result.windows.first { $0.window == "weekly" }
        XCTAssertEqual(weekly?.remainingPercent, 0)
        XCTAssertEqual(weekly?.remainingUnknown, false)
        XCTAssertEqual(weekly?.isExhausted, true)
        XCTAssertEqual(weekly?.boundedRemainingPercent, 0)
        // The five-hour window still reports what it knows.
        XCTAssertEqual(result.windows.first { $0.window == "5h" }?.remainingPercent, 40)
    }

    func testCLICommandPayloadKeepsBothPoolsAndCadences() async {
        let reader = AntigravitySummaryReader(fetchSummary: { Data(Self.cliSummary.utf8) })
        let result = await reader.read()
        XCTAssertTrue(result.issues.isEmpty)
        XCTAssertEqual(result.windows.count, 4)
        let pools = AntigravityQuotaGroups.normalize(result.windows)
        XCTAssertEqual(pools.count, 4)
        XCTAssertEqual(pools.first { $0.id == "antigravity:gemini:weekly" }?.remainingPercent ?? -1, 27.342507243156433, accuracy: 0.001)
        XCTAssertEqual(pools.first { $0.id == "antigravity:gemini:5h" }?.remainingPercent ?? -1, 48.74129891395569, accuracy: 0.001)
        XCTAssertEqual(result.windows.first { $0.id.hasSuffix("gemini-weekly") }?.resetAt, "2026-11-15T05:48:08Z")
        XCTAssertEqual(pools.first { $0.id == "antigravity:third-party:weekly" }?.remainingPercent, 100)
        XCTAssertEqual(pools.first { $0.id == "antigravity:third-party:weekly" }?.isExhausted, false)
    }

    /// The Antigravity IDE CLI is the only route that reads the weekly pool:
    /// the npm `antigravity-usage` reader reports one figure per model and
    /// names no period at all, so the "7d" window the owner reads exists only
    /// here and in the running IDE's language server.  It is therefore spawned
    /// again -- but it can never open a browser:  the owner saw a window every
    /// three minutes because the CLI dropped into an interactive sign-in, the
    /// parent killed it at the deadline, and the sign-in never persisted
    /// (owner, 2026-11-30).
    func testTheIDECLICannotOpenABrowser() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let record = home.appendingPathComponent("environment.txt")
        let cli = home.appendingPathComponent(".local/bin/agy")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Record the command and environment, so the test can see
        // whether it could have reached the system's `open`.
        let script = """
        #!/bin/sh
        printf 'PATH=%s\\nBROWSER=%s\\nOPEN=%s\\nARGS=%s\\n' "$PATH" "$BROWSER" "$(command -v open)" "$*" > '\(record.path)'
        printf '%s' '\(Self.cliSummary)'
        """
        try Data(script.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)

        _ = await AntigravitySummaryReader(homeDirectory: home).read()
        let recorded = try String(contentsOf: record, encoding: .utf8)
        func value(_ key: String) -> String? {
            recorded.split(separator: "\n")
                .first { $0.hasPrefix("\(key)=") }
                .map { String($0.dropFirst(key.count + 1)) }
        }
        let open = try XCTUnwrap(value("OPEN"), "the CLI must have run")
        XCTAssertNotEqual(open, "/usr/bin/open",
                          "the CLI must not be able to open a sign-in page in a browser")
        XCTAssertTrue(open.hasSuffix("/open"), "the stub replaces `open` instead of removing it")
        XCTAssertEqual(value("BROWSER"), "/usr/bin/true")
        XCTAssertEqual(value("ARGS"), "usage --json")
    }

    /// The weekly pool comes back with the CLI in place.
    func testTheIDECLIRestoresTheWeeklyPool() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let cli = home.appendingPathComponent(".local/bin/agy")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        printf '%s' '\(Self.cliSummary)'
        """
        try Data(script.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)

        let result = await AntigravitySummaryReader(homeDirectory: home).read()
        XCTAssertTrue(result.issues.isEmpty, "the CLI answered, so there is nothing to report")
        let pools = AntigravityQuotaGroups.normalize(result.windows)
        XCTAssertNotNil(pools.first { $0.id == "antigravity:gemini:weekly" },
                        "the weekly pool is the reading the owner is missing")
        XCTAssertNotNil(pools.first { $0.id == "antigravity:gemini:5h" })
    }

    /// A sign-in the CLI asks for is the owner's to finish.  It is reported
    /// rather than started, and the CLI is not asked again, so a missing
    /// sign-in is one message instead of a request every three minutes.
    ///
    /// The CLI ends by failing, not by answering:  that is how a helper that
    /// wants a sign-in behaves, and the words it left behind are the whole
    /// answer.  A run that threw its output away would respawn the CLI on
    /// every refresh (both review bots found that).
    func testASignInRequestIsReportedAndTheCLIIsNotAskedAgain() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let runs = home.appendingPathComponent("runs.txt")
        let cli = home.appendingPathComponent(".local/bin/agy")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        echo run >> '\(runs.path)'
        echo 'Please sign in to Google to continue.' >&2
        exit 1
        """
        try Data(script.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)

        let backoff = AntigravitySignInBackoff(interval: 3_600)
        let reader = AntigravitySummaryReader(homeDirectory: home, signInBackoff: backoff)
        let result = await reader.read()
        XCTAssertTrue(result.windows.isEmpty)
        let issue = try XCTUnwrap(result.issues["google-antigravity"])
        XCTAssertTrue(issue.contains("sign-in"), "the issue must name the sign-in: \(issue)")
        XCTAssertTrue(issue.contains("agy usage --json"), "the issue must identify the quota-only command: \(issue)")

        let again = await reader.read()
        XCTAssertNotNil(again.issues["google-antigravity"])
        let count = try String(contentsOf: runs, encoding: .utf8)
            .split(separator: "\n").count
        XCTAssertEqual(count, 1, "a sign-in is asked for once, not on every refresh")
    }

    /// A helper that fails without asking for a sign-in is a transient
    /// failure, not a sign-in request:  the owner is not told to run a
    /// sign-in that was never asked for.  It is still left alone for a few
    /// minutes, so a slow or broken helper is not respawned every tick.
    func testAFailedHelperWithoutASignInRequestIsNotReportedAsOne() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let runs = home.appendingPathComponent("runs.txt")
        let cli = home.appendingPathComponent(".local/bin/agy")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        echo run >> '\(runs.path)'
        exit 3
        """
        try Data(script.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)

        let backoff = AntigravitySignInBackoff(interval: 3_600, unansweredInterval: 300)
        let reader = AntigravitySummaryReader(homeDirectory: home, signInBackoff: backoff)
        let result = await reader.read()
        XCTAssertTrue(result.windows.isEmpty)
        let issue = try XCTUnwrap(result.issues["google-antigravity"])
        XCTAssertFalse(issue.contains("sign-in"), "a failure is not a sign-in request: \(issue)")

        _ = await reader.read()
        let count = try String(contentsOf: runs, encoding: .utf8)
            .split(separator: "\n").count
        XCTAssertEqual(count, 1, "a helper that just failed is left alone for a few minutes")
    }

    func testFailedCLIEnvelopeCannotSupplyQuota() async {
        let reader = AntigravitySummaryReader(fetchSummary: {
            Data(Self.cliSummary.replacingOccurrences(of: "SUCCESS", with: "ERROR").utf8)
        })
        let result = await reader.read()
        XCTAssertTrue(result.windows.isEmpty)
        XCTAssertNotNil(result.issues["google-antigravity"])
    }

    func testPaddedBucketIdentifiersKeepTheirPoolAndInferredPeriod() async {
        let reader = AntigravitySummaryReader(fetchSummary: {
            Data(#"{"groups":[{"name":"Gemini Models","buckets":[{"id":" \ngemini-weekly \t","remaining_fraction":0.4,"reset_time":" 2026-11-15T05:48:08Z "}]},{"name":"Claude and GPT models","buckets":[{"id":" 3p-5h ","remaining_fraction":0.6}]}]}"#.utf8)
        })
        let result = await reader.read()
        let pools = AntigravityQuotaGroups.normalize(result.windows)
        XCTAssertTrue(result.issues.isEmpty)
        XCTAssertEqual(pools.count, 2)
        XCTAssertEqual(pools.first { $0.id == "antigravity:gemini:weekly" }?.remainingPercent, 40)
        XCTAssertEqual(pools.first { $0.id == "antigravity:third-party:5h" }?.remainingPercent, 60)
        XCTAssertEqual(result.windows.first { $0.window == "weekly" }?.resetAt, "2026-11-15T05:48:08Z")
    }

    func testCLIArgonQuotaDoesNotReplaceTheSharedGeminiPool() async {
        let reader = AntigravitySummaryReader(fetchSummary: {
            Data(#"{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.27}]},{"name":"Gemini 4 Argon","buckets":[{"id":"gemini-argon-wtu-weekly","window":"weekly","remaining_fraction":0.15}]}]}}}"#.utf8)
        })
        let result = await reader.read()
        let pooled = AntigravityQuotaGroups.normalize(result.windows)
        XCTAssertEqual(pooled.count, 2)
        XCTAssertEqual(pooled.first { $0.id == "antigravity:gemini:weekly" }?.remainingPercent, 27)
        let argon = pooled.first { $0.modelId == "argon" }
        XCTAssertEqual(argon?.remainingPercent, 15)
        XCTAssertEqual(argon?.isSubModelLimit, true)
    }

    func testNullAndUnclassifiableAliasesDoNotHideUsableCLIFields() async {
        let reader = AntigravitySummaryReader(fetchSummary: {
            Data(#"{"status":"SUCCESS","command":{"data":{"groups":[{"displayName":null,"name":"Partner Models","id":"third-party","buckets":[{"bucketId":null,"id":"3p-weekly","remainingFraction":null,"remaining_fraction":0.68,"resetTime":null,"reset_time":"2026-11-15T05:48:08Z"}]}]}}}"#.utf8)
        })
        let result = await reader.read()
        XCTAssertEqual(result.windows.count, 1)
        XCTAssertTrue(result.windows.first?.label.hasPrefix("Third-Party") == true)
        XCTAssertEqual(result.windows.first?.remainingPercent, 68)
        XCTAssertEqual(result.windows.first?.window, "weekly")
        XCTAssertEqual(result.windows.first?.resetAt, "2026-11-15T05:48:08Z")
    }

    func testRPCStatusDoesNotUseTheCLISuccessGuard() async {
        let reader = AntigravitySummaryReader(fetchSummary: {
            Data(#"{"status":"AVAILABLE","command":null,"response":{"groups":[{"displayName":"Gemini Models","buckets":[{"bucketId":"gemini-weekly","remainingFraction":0.68}]}]}}"#.utf8)
        })
        let result = await reader.read()
        XCTAssertEqual(result.windows.first?.remainingPercent, 68)
        XCTAssertTrue(result.issues.isEmpty)
    }

    func testCLIAcceptsCaseInsensitiveSuccessAndOK() async {
        for status in ["success", "OK"] {
            let reader = AntigravitySummaryReader(fetchSummary: {
                Data(Self.cliSummary.replacingOccurrences(of: "SUCCESS", with: status).utf8)
            })
            let result = await reader.read()
            XCTAssertEqual(result.windows.count, 4)
        }
    }

    func testMissingCLIFractionIsExhausted() async {
        let reader = AntigravitySummaryReader(fetchSummary: {
            Data(#"{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","window":"weekly"}]}]}}}"#.utf8)
        })
        let result = await reader.read()
        XCTAssertEqual(result.windows.first?.remainingPercent, 0)
        XCTAssertEqual(result.windows.first?.isExhausted, true)
    }

    // Quota fields captured from agy 1.5.7; account and rendered prose omitted.
    private static let cliSummary = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.27342507243156433,"reset_time":"2026-11-15T05:48:08Z"},{"id":"gemini-5h","window":"5h","remaining_fraction":0.48741298913955688,"reset_time":"2026-11-13T06:25:21Z"}]},{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","window":"weekly","remaining_fraction":1,"reset_time":"2026-11-20T02:43:45Z"},{"id":"3p-5h","window":"5h","remaining_fraction":1,"reset_time":"2026-11-13T07:43:45Z"}]}]}}}"#

    /// Audit fix #5: a 4xx on the first attempt is the server answering.  The
    /// fan-out stops at once and returns nil so the outer loop can move on to
    /// the next candidate instead of hammering ports past the deadline.
    func testAttemptCandidateShortCircuitsOnFirst4xx() async {
        let attempts = AttemptCounter()
        let fetch: @Sendable (URLRequest) async throws -> Data = { _ in
            attempts.increment()
            throw AntigravitySummaryReader.FetchFailure.clientError(404)
        }
        let data = await AntigravitySummaryReader.attemptCandidate(
            csrf: "",
            ports: [12345, 23456],
            deadline: ProcessInfo.processInfo.systemUptime + 10,
            fetch: fetch)
        XCTAssertNil(data)
        XCTAssertEqual(attempts.count, 1, "4xx must stop the per-candidate fan-out after one attempt")
    }

    /// Audit fix #5: at most two attempts per candidate.  Transport errors
    /// use up the budget, then the loop yields and the outer caller tries a
    /// fresh candidate.
    func testAttemptCandidateStopsAtTwoAttemptsEvenWithRepeatedTransportErrors() async {
        let attempts = AttemptCounter()
        let fetch: @Sendable (URLRequest) async throws -> Data = { _ in
            attempts.increment()
            throw AntigravitySummaryReader.FetchFailure.transport
        }
        _ = await AntigravitySummaryReader.attemptCandidate(
            csrf: "",
            ports: [12345, 23456],
            deadline: ProcessInfo.processInfo.systemUptime + 10,
            fetch: fetch)
        XCTAssertEqual(attempts.count, 2, "transport failures must still respect the two-attempt cap")
    }

    /// Audit fix #5: a 2xx with no groups is the server saying "I have nothing
    /// for you" - same effect as a 4xx for fan-out purposes.
    func testAttemptCandidateStopsOnTwoHundredWithNoGroups() async {
        let attempts = AttemptCounter()
        let fetch: @Sendable (URLRequest) async throws -> Data = { _ in
            attempts.increment()
            return Data(#"{"response":{"groups":[]}}"#.utf8)
        }
        let data = await AntigravitySummaryReader.attemptCandidate(
            csrf: "",
            ports: [12345],
            deadline: ProcessInfo.processInfo.systemUptime + 10,
            fetch: fetch)
        XCTAssertNil(data)
        XCTAssertEqual(attempts.count, 1, "an empty 200 is the same answer as a 4xx: stop")
    }

    /// Count fetch calls without a mutable actor closure; the production
    /// fan-out is `@Sendable` and runs across actors.
    private final class AttemptCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }
}
