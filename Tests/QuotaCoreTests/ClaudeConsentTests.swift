import Foundation
import LocalAuthentication
import Security
import XCTest
@testable import QuotaCore

/// The one-time Allow Access To Claude Code step.
///
/// macOS guards Claude Code's Keychain item per code identity, so a freshly
/// installed CodeCaps reads nothing until the owner allows it once.  "Nothing
/// is there" and "something is there that I may not read" used to arrive as
/// the same empty result, and a signed-in owner was told to sign in.
///
/// Every test here is offline and never touches a Keychain: the state mapping
/// is pure, the reader takes an injected credential closure, the silent read
/// takes an injected Keychain probe, and the child-process handling runs
/// throwaway `/bin/sh` and `/usr/bin/yes` children instead of the real
/// `security` tool.  No credential value is ever asserted on.
final class ClaudeConsentTests: XCTestCase {

    override func setUp() {
        super.setUp()
        ClaudeCredentialSource.resetRememberedCredential()
    }

    // MARK: - The pure mapping

    func testNoItemAndNoFileReadsAsSignedOut() {
        let state = ClaudeLoginState.resolve(hasUsableCredential: false, access: .missing)
        XCTAssertEqual(state, .signedOut)
        XCTAssertFalse(state.needsConsent)
        XCTAssertEqual(state.issue, "Claude Code quota login is unavailable." + sentenceGap
                       + "Sign in to Claude Code to connect subscription quotas.")
    }

    func testItemPresentButUnreadableAsksForPermission() {
        let state = ClaudeLoginState.resolve(hasUsableCredential: false, access: .unauthorized)
        XCTAssertEqual(state, .needsPermission)
        XCTAssertTrue(state.needsConsent)
        XCTAssertEqual(state.issue, "CodeCaps needs your permission to read Claude Code's saved login.")
    }

    func testReadableItemIsConnected() {
        let access = ClaudeCredentialAccess.authorized(Data("{}".utf8))
        let state = ClaudeLoginState.resolve(hasUsableCredential: true, access: access)
        XCTAssertEqual(state, .connected)
        XCTAssertFalse(state.needsConsent)
        XCTAssertNil(state.issue)
    }

    /// A fresh credentials file wins outright: the Keychain is never consulted,
    /// so whatever it would have said cannot produce a consent prompt.
    func testFreshFileIsConnectedWhateverTheKeychainWouldSay() {
        XCTAssertEqual(ClaudeLoginState.resolve(hasUsableCredential: true, access: .missing), .connected)
        XCTAssertEqual(ClaudeLoginState.resolve(hasUsableCredential: true, access: .unauthorized), .connected)
    }

    func testRenewableExpiredLoginReadsAsIdleNotSignedOut() {
        let state = ClaudeLoginState.resolve(hasUsableCredential: false, access: .missing, renewable: true)
        XCTAssertEqual(state, .idle)
        XCTAssertFalse(state.needsConsent)
        XCTAssertEqual(state.issue, "Claude Code's saved login expired while Claude Code was idle." + sentenceGap
                       + "It renews the next time Claude Code runs.")
        // An unreadable item still asks for permission first.
        XCTAssertEqual(ClaudeLoginState.resolve(hasUsableCredential: false, access: .unauthorized, renewable: true),
                       .needsPermission)
        XCTAssertEqual(ClaudeLoginState.resolve(hasUsableCredential: false, access: .missing, renewable: false),
                       .signedOut)
    }

    // MARK: - The reader, with an injected credential closure

    func testUnauthorizedItemSurfacesTheConsentIssueAndFlagsTheProvider() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        // Expired, exactly like the stale file this Mac actually carries.
        try writeFixtureLogin(expiresAt: 1_000_000_000_000, to: home)
        let attempts = Counter()
        let reader = LocalQuotaReader(homeDirectory: home,
                                      runAntigravity: { Data("{}".utf8) },
                                      readClaudeCredential: { .unauthorized },
                                      renewClaudeLogin: { attempts.bump() },
                                      renewalThrottle: ClaudeRenewalThrottle())
        let result = await reader.read()
        XCTAssertEqual(attempts.value, 1)
        XCTAssertEqual(result.issues["anthropic"], ClaudeLoginState.needsPermission.issue)
        XCTAssertTrue(result.consentNeeded.contains("anthropic"))
        XCTAssertTrue(result.windows.filter { $0.providerKey == "anthropic" }.isEmpty)
    }

    func testMissingItemKeepsTheSignedOutWordingAndAsksForNoConsent() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeFixtureLogin(expiresAt: 1_000_000_000_000, to: home)
        let attempts = Counter()
        let reader = LocalQuotaReader(homeDirectory: home,
                                      runAntigravity: { Data("{}".utf8) },
                                      readClaudeCredential: { .missing },
                                      renewClaudeLogin: { attempts.bump() },
                                      renewalThrottle: ClaudeRenewalThrottle())
        let result = await reader.read()
        XCTAssertEqual(attempts.value, 1)
        XCTAssertEqual(result.issues["anthropic"], ClaudeLoginState.signedOut.issue)
        XCTAssertFalse(result.consentNeeded.contains("anthropic"))
    }

    func testKeychainItemWithoutALoginAsksToSignInDespiteARenewableFile() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = home.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.expiredRenewable.write(to: directory.appendingPathComponent(".credentials.json"))
        // An item with no OAuth record, and one cut short mid-value.
        for item in [#"{"mcpOAuth":{}}"#, #"{"claudeAiOauth":{"accessTo"#] {
            let reader = LocalQuotaReader(homeDirectory: home,
                                          runAntigravity: { Data("{}".utf8) },
                                          readClaudeCredential: { .authorized(Data(item.utf8)) },
                                          renewClaudeLogin: {},
                                          renewalThrottle: ClaudeRenewalThrottle())
            let result = await reader.read()
            XCTAssertEqual(result.issues["anthropic"], ClaudeLoginState.signedOut.issue)
            XCTAssertFalse(result.consentNeeded.contains("anthropic"))
        }
    }

    func testRejectedFileTokenWithNoKeychainLoginAsksToSignIn() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = home.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Unexpired and renewable, so the read reaches Anthropic and gets a 401.
        let login = #"{"claudeAiOauth":{"accessToken":"fixture-only","refreshToken":"fixture-refresh","expiresAt":4102444800000}}"#
        try Data(login.utf8).write(to: directory.appendingPathComponent(".credentials.json"))
        let reader = LocalQuotaReader(homeDirectory: home,
                                      fetchJSON: { _ in Self.httpResponse(#"{"error":"unauthorized"}"#, status: 401) },
                                      runAntigravity: { Data("{}".utf8) },
                                      readClaudeCredential: { .authorized(Data(#"{"mcpOAuth":{}}"#.utf8)) },
                                      renewClaudeLogin: {},
                                      renewalThrottle: ClaudeRenewalThrottle())
        let result = await reader.read()
        XCTAssertEqual(result.issues["anthropic"], ClaudeLoginState.signedOut.issue)
        XCTAssertFalse(result.consentNeeded.contains("anthropic"))
    }

    func testAuthorizedItemReadsQuotaAndAsksForNoConsent() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeFixtureLogin(expiresAt: 1_000_000_000_000, to: home)
        let reader = LocalQuotaReader(
            homeDirectory: home,
            fetchJSON: { request in
                XCTAssertEqual(request.url?.host, "api.anthropic.com")
                return Self.httpResponse(#"{"five_hour":{"utilization":40}}"#)
            },
            runAntigravity: { Data("{}".utf8) },
            readClaudeCredential: {
                .authorized(Data(#"{"claudeAiOauth":{"accessToken":"fixture","expiresAt":4102444800000}}"#.utf8))
            })
        let result = await reader.read()
        XCTAssertEqual(result.windows.first { $0.providerKey == "anthropic" }?.remainingPercent, 60)
        XCTAssertNil(result.issues["anthropic"])
        XCTAssertTrue(result.consentNeeded.isEmpty)
    }

    /// A usable file means no Keychain traffic at all, so a background refresh
    /// on a healthy Mac can never reach the code path that once raised a panel.
    func testFreshFileNeverConsultsTheKeychain() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeFixtureLogin(expiresAt: 4_102_444_800_000, to: home)
        let probed = ProbeFlag()
        let reader = LocalQuotaReader(
            homeDirectory: home,
            fetchJSON: { _ in Self.httpResponse(#"{"five_hour":{"utilization":10}}"#) },
            runAntigravity: { Data("{}".utf8) },
            readClaudeCredential: {
                probed.set()
                return .unauthorized
            },
            renewClaudeLogin: { XCTFail("a usable login must not start the fallback") })
        let result = await reader.read()
        XCTAssertFalse(probed.value, "a fresh credentials file must not cost a Keychain read")
        XCTAssertEqual(result.windows.first { $0.providerKey == "anthropic" }?.remainingPercent, 90)
        XCTAssertTrue(result.consentNeeded.isEmpty)
    }

    // MARK: - Idle renewal

    private static let expiredRenewable = Data(
        #"{"claudeAiOauth":{"accessToken":"old","refreshToken":"r","expiresAt":1000000000000}}"#.utf8)
    private static let freshLogin = Data(
        #"{"claudeAiOauth":{"accessToken":"new","refreshToken":"r","expiresAt":4102444800000}}"#.utf8)

    /// A counter safe to touch from `@Sendable` closures.
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func bump() { lock.lock(); count += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    }

    func testUnavailableCredentialLetsClaudeCodeRecoverItsOwnLogin() async throws {
        let unavailable: [ClaudeCredentialAccess] = [
            .missing, .unauthorized, .temporarilyUnavailable,
            .authorized(Data(#"{"claudeAiOauth":{"accessToken":"old","expiresAt":1000000000000}}"#.utf8)),
        ]
        for initial in unavailable {
            let home = try makeHome()
            defer { try? FileManager.default.removeItem(at: home) }
            let attempts = Counter()
            let reader = LocalQuotaReader(
                homeDirectory: home,
                fetchJSON: { request in
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer new")
                    return Self.httpResponse(#"{"five_hour":{"utilization":25}}"#)
                },
                runAntigravity: { Data("{}".utf8) },
                readClaudeCredential: {
                    attempts.value == 0 ? initial : .authorized(Self.freshLogin)
                },
                renewClaudeLogin: { attempts.bump() },
                renewalThrottle: ClaudeRenewalThrottle())
            let result = await reader.read()
            XCTAssertEqual(attempts.value, 1)
            XCTAssertEqual(result.windows.first { $0.providerKey == "anthropic" }?.remainingPercent, 75)
            XCTAssertNil(result.issues["anthropic"])
            XCTAssertFalse(result.consentNeeded.contains("anthropic"))
        }
    }

    func testMissingCredentialFallbackIsThrottled() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let attempts = Counter()
        let reader = LocalQuotaReader(
            homeDirectory: home,
            runAntigravity: { Data("{}".utf8) },
            readClaudeCredential: { .missing },
            renewClaudeLogin: { attempts.bump() },
            renewalThrottle: ClaudeRenewalThrottle())
        _ = await reader.read()
        let result = await reader.read()
        XCTAssertEqual(attempts.value, 1)
        XCTAssertEqual(result.issues["anthropic"], ClaudeLoginState.signedOut.issue)
    }

    func testThrottledUsageRejectionReadsStateWithoutRunningClaude() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeFixtureLogin(expiresAt: 4_102_444_800_000, to: home)
        let now = Date()
        let throttle = ClaudeRenewalThrottle()
        _ = await throttle.perform(now: now) {}
        let credentialReads = Counter()
        let attempts = Counter()
        let reader = LocalQuotaReader(
            homeDirectory: home,
            now: { now },
            fetchJSON: { _ in Self.httpResponse(#"{"error":"unauthorized"}"#, status: 401) },
            runAntigravity: { Data("{}".utf8) },
            readClaudeCredential: { credentialReads.bump(); return .missing },
            renewClaudeLogin: { attempts.bump() },
            renewalThrottle: throttle)
        let result = await reader.read()
        XCTAssertEqual(credentialReads.value, 1)
        XCTAssertEqual(attempts.value, 0)
        XCTAssertEqual(result.issues["anthropic"], ClaudeLoginState.signedOut.issue)
        XCTAssertFalse(result.consentNeeded.contains("anthropic"))
    }

    func testThrottledRejectedFileDetectsRenewableKeychainWithoutRenewalOrConsent() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeFixtureLogin(expiresAt: 4_102_444_800_000, to: home)
        let now = Date()
        let throttle = ClaudeRenewalThrottle()
        _ = await throttle.perform(now: now) {}
        let reads = Counter()
        let attempts = Counter()
        let reader = LocalQuotaReader(homeDirectory: home, now: { now },
            fetchJSON: { _ in Self.httpResponse(#"{"error":"unauthorized"}"#, status: 401) },
            runAntigravity: { Data("{}".utf8) },
            readClaudeCredential: { reads.bump(); return .authorized(Self.expiredRenewable) },
            renewClaudeLogin: { attempts.bump() }, renewalThrottle: throttle)
        let result = await reader.read()
        XCTAssertEqual(reads.value, 1)
        XCTAssertEqual(attempts.value, 0)
        XCTAssertEqual(result.issues["anthropic"], ClaudeLoginState.idle.issue)
        XCTAssertFalse(result.consentNeeded.contains("anthropic"))
        XCTAssertTrue(result.windows.filter { $0.providerKey == "anthropic" }.isEmpty)
    }

    func testThrottledRejectedFileDetectsUnexpiredRenewableKeychain() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeFixtureLogin(expiresAt: 4_102_444_800_000, to: home)
        let now = Date()
        let throttle = ClaudeRenewalThrottle()
        _ = await throttle.perform(now: now) {}
        let reads = Counter()
        let attempts = Counter()
        let reader = LocalQuotaReader(homeDirectory: home, now: { now },
            fetchJSON: { _ in Self.httpResponse(#"{"error":"unauthorized"}"#, status: 401) },
            runAntigravity: { Data("{}".utf8) },
            readClaudeCredential: { reads.bump(); return .authorized(Data(#"{"claudeAiOauth":{"accessToken":"fixture-only","refreshToken":"fixture-refresh","expiresAt":4102444800000}}"#.utf8)) },
            renewClaudeLogin: { attempts.bump() }, renewalThrottle: throttle)
        let result = await reader.read()
        XCTAssertEqual(reads.value, 1)
        XCTAssertEqual(attempts.value, 0)
        XCTAssertEqual(result.issues["anthropic"], ClaudeLoginState.idle.issue)
        XCTAssertFalse(result.consentNeeded.contains("anthropic"))
        XCTAssertTrue(result.windows.filter { $0.providerKey == "anthropic" }.isEmpty)
    }

    /// Serves the expired login until `bump()` has been called, then a fresh one.
    private func makeIdleReader(home: URL, renewals: Counter, renewalHelps: Bool,
                                throttle: ClaudeRenewalThrottle,
                                now: @escaping @Sendable () -> Date = { Date() }) -> LocalQuotaReader {
        LocalQuotaReader(
            homeDirectory: home,
            now: now,
            fetchJSON: { _ in Self.httpResponse(#"{"five_hour":{"utilization":25}}"#) },
            runAntigravity: { Data("{}".utf8) },
            readClaudeCredential: {
                .authorized(renewals.value > 0 && renewalHelps ? Self.freshLogin : Self.expiredRenewable)
            },
            renewClaudeLogin: { renewals.bump() },
            renewalThrottle: throttle)
    }

    func testIdleLoginIsRenewedThenReadAndReturnsWindows() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let renewals = Counter()
        let reader = makeIdleReader(home: home, renewals: renewals, renewalHelps: true,
                                    throttle: ClaudeRenewalThrottle())
        let result = await reader.read()
        XCTAssertEqual(renewals.value, 1)
        XCTAssertEqual(result.windows.first { $0.providerKey == "anthropic" }?.remainingPercent, 75)
        XCTAssertNil(result.issues["anthropic"])
        XCTAssertTrue(result.consentNeeded.isEmpty)
    }

    func testRenewalThatDoesNotHelpReportsIdleNotSignedOut() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let renewals = Counter()
        let reader = makeIdleReader(home: home, renewals: renewals, renewalHelps: false,
                                    throttle: ClaudeRenewalThrottle())
        let result = await reader.read()
        XCTAssertEqual(renewals.value, 1)
        XCTAssertEqual(result.issues["anthropic"], ClaudeLoginState.idle.issue)
        XCTAssertNotEqual(result.issues["anthropic"], ClaudeLoginState.signedOut.issue)
        XCTAssertFalse(result.consentNeeded.contains("anthropic"))
        XCTAssertTrue(result.windows.filter { $0.providerKey == "anthropic" }.isEmpty)
    }

    func testRenewalIsThrottledToOncePerFifteenMinutes() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let renewals = Counter()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let reader = makeIdleReader(home: home, renewals: renewals, renewalHelps: false,
                                    throttle: ClaudeRenewalThrottle(), now: { start })
        _ = await reader.read()
        _ = await reader.read()
        XCTAssertEqual(renewals.value, 1, "two reads inside 15 minutes must renew once")

        let later = makeIdleReader(home: home, renewals: renewals, renewalHelps: false,
                                   throttle: ClaudeRenewalThrottle(), now: { start })
        _ = await later.read()   // fresh throttle: one more, proving the counter is per throttle
        XCTAssertEqual(renewals.value, 2)
    }

    func testThrottleAllowsAnotherRenewalAfterTheInterval() async {
        let throttle = ClaudeRenewalThrottle()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let renewals = Counter()
        let first = await throttle.perform(now: start) { renewals.bump() }
        let second = await throttle.perform(now: start.addingTimeInterval(14 * 60)) { renewals.bump() }
        let third = await throttle.perform(now: start.addingTimeInterval(16 * 60)) { renewals.bump() }
        XCTAssertEqual([first, second, third], [true, false, true])
        XCTAssertEqual(renewals.value, 2)
    }

    func testOverlappingRenewalsShareOneRun() async {
        let throttle = ClaudeRenewalThrottle()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let renewals = Counter()
        async let a = throttle.perform(now: now) {
            renewals.bump()
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        async let b = throttle.perform(now: now) { renewals.bump() }
        _ = await (a, b)
        XCTAssertEqual(renewals.value, 1)
    }

    func testUnrenewableExpiredLoginStillAsksClaudeCodeToTry() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let renewals = Counter()
        let reader = LocalQuotaReader(
            homeDirectory: home,
            runAntigravity: { Data("{}".utf8) },
            readClaudeCredential: {
                .authorized(Data(#"{"claudeAiOauth":{"accessToken":"old","expiresAt":1000000000000}}"#.utf8))
            },
            renewClaudeLogin: { renewals.bump() },
            renewalThrottle: ClaudeRenewalThrottle())
        let result = await reader.read()
        XCTAssertEqual(renewals.value, 1)
        XCTAssertEqual(result.issues["anthropic"], ClaudeLoginState.signedOut.issue)
    }

    // MARK: - The silent read never starts security and never reads the secret

    /// Records every Keychain operation an injected probe was asked for.  A
    /// background log of only "lookup" is proof the `security` child did not
    /// start and no in-process data read was attempted.
    private final class ProbeLog: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String] = []
        func record(_ entry: String) { lock.lock(); entries.append(entry); lock.unlock() }
        var calls: [String] { lock.lock(); defer { lock.unlock() }; return entries }
    }

    private func makeProbe(log: ProbeLog,
                           cli outcomes: [SecurityCLIOutcome],
                           presence: ClaudeItemPresence) -> ClaudeKeychainProbe {
        let queue = OutcomeQueue(outcomes)
        return ClaudeKeychainProbe(
            readViaSecurityCLI: { _, _ in
                log.record("cli")
                return queue.next()
            },
            lookUpItem: {
                log.record("lookup")
                return presence
            })
    }

    /// Hands out scripted CLI outcomes in order, repeating the last one.
    private final class OutcomeQueue: @unchecked Sendable {
        private let lock = NSLock()
        private var remaining: [SecurityCLIOutcome]
        init(_ outcomes: [SecurityCLIOutcome]) { remaining = outcomes }
        func next() -> SecurityCLIOutcome {
            lock.lock(); defer { lock.unlock() }
            return remaining.count > 1 ? remaining.removeFirst() : (remaining.first ?? .failed)
        }
    }

    func testBackgroundReadWithAnItemAndNoGrantTriesTheTrustedReadThenAsksForConsent() {
        // The refresh loop no longer stops at "the item exists but nothing is
        // remembered".  It runs the one read that can succeed silently, so a
        // launch after an Always Allow is quiet instead of re-arming the row.
        // A refused read is still the first-install case, and still asks.
        let log = ProbeLog()
        let access = ClaudeCredentialSource.resolveSilently(
            probe: makeProbe(log: log, cli: [.denied], presence: .present))
        XCTAssertEqual(access, .unauthorized)
        XCTAssertEqual(log.calls, ["lookup", "cli"])
        XCTAssertEqual(ClaudeLoginState.resolve(hasUsableCredential: false, access: access), .needsPermission)
    }

    func testBackgroundReadAdoptsTheGrantSoTheOwnerIsNotAskedAgainThisLaunch() {
        // This is the whole point: without this, every relaunch lost the
        // process-memory grant and the owner had to click Allow Access again.
        let payload = Data(#"{"claudeAiOauth":{"accessToken":"fixture","expiresAt":4102444800000}}"#.utf8)
        ClaudeCredentialSource.resetRememberedCredential()
        let log = ProbeLog()
        let access = ClaudeCredentialSource.resolveSilently(
            probe: makeProbe(log: log, cli: [.found(payload)], presence: .present))
        XCTAssertEqual(access, .authorized(payload))
        XCTAssertEqual(log.calls, ["lookup", "cli"])
        // Adopting it means the next refresh is served from memory.
        XCTAssertEqual(ClaudeCredentialSource.rememberedCredential(), payload)

        let second = ProbeLog()
        XCTAssertEqual(ClaudeCredentialSource.resolveSilently(
            probe: makeProbe(log: second, cli: [.denied], presence: .present)),
            .authorized(payload))
        XCTAssertEqual(second.calls, ["lookup"], "a remembered grant never starts security again")
        ClaudeCredentialSource.resetRememberedCredential()
    }

    func testBackgroundReadDoesNotStartTheCLIItselfOrAfterItHasGivenUp() {
        // A read the caller has already abandoned must not start a child.
        let log = ProbeLog()
        XCTAssertEqual(ClaudeCredentialSource.resolveSilently(
            probe: makeProbe(log: log, cli: [.found(Data())], presence: .present),
            isAbandoned: { true }), .temporarilyUnavailable)
        XCTAssertEqual(log.calls, [])
    }

    func testBackgroundReadWhenTheLookupCannotTellStaysTransientAndNeverStartsSecurity() {
        let log = ProbeLog()
        let access = ClaudeCredentialSource.resolveSilently(
            probe: makeProbe(log: log, cli: [.timedOut], presence: .unknown))
        XCTAssertEqual(access, .temporarilyUnavailable)
        XCTAssertEqual(log.calls, ["lookup"])
    }

    func testBackgroundReadWithNoItemIsMissingAndDropsARememberedGrant() {
        let payload = Data(#"{"claudeAiOauth":{"accessToken":"fixture"}}"#.utf8)
        ClaudeCredentialSource.remember(payload)
        let log = ProbeLog()
        let access = ClaudeCredentialSource.resolveSilently(
            probe: makeProbe(log: log, cli: [.found(payload)], presence: .absent))
        XCTAssertEqual(access, .missing)
        XCTAssertEqual(log.calls, ["lookup"])
        XCTAssertNil(ClaudeCredentialSource.rememberedCredential())
    }

    func testExpiredRememberedGrantIsReReadButStillNeverAsksForConsent() {
        // An expired remembered payload is no longer served as the answer: it
        // is stale, and Claude Code rewrites the item when it renews its own
        // login.  So the loop reads the bytes again.  That read must NOT turn a
        // read failure into `.unauthorized` — a grant already remembered proves
        // macOS allows this item, and re-arming consent is the loop #156 closed.
        let expired = Data(#"{"claudeAiOauth":{"accessToken":"fixture","expiresAt":1}}"#.utf8)
        ClaudeCredentialSource.remember(expired)
        let log = ProbeLog()
        let access = ClaudeCredentialSource.resolveSilently(
            probe: makeProbe(log: log, cli: [.denied], presence: .present),
            isAbandoned: { false })
        XCTAssertEqual(access, .authorized(expired))
        XCTAssertEqual(log.calls, ["lookup", "cli"], "an expired payload must be re-read")
        XCTAssertEqual(ClaudeLoginState.resolve(hasUsableCredential: false, access: access),
                       .signedOut, "and it must not become a consent prompt")
        XCTAssertFalse(ClaudeCredentialSource.rememberedGrantStillUsable(expired, now: Date(timeIntervalSince1970: 10)))
    }

    func testExpiredRememberedGrantPicksUpTheTokenClaudeCodeRenewedUnderIt() {
        // The regression, end to end through the silent read.  Launch reads an
        // expired payload and remembers it; Claude Code then renews and rewrites
        // the same Keychain item; the next refresh must return the NEW bytes.
        // Serving the frozen copy forever is what pinned the row to "login idle"
        // while Claude Code sat right there signed in (board dd5f6702).
        let stale = Data(#"{"claudeAiOauth":{"accessToken":"old","expiresAt":1}}"#.utf8)
        let renewed = Data(#"{"claudeAiOauth":{"accessToken":"new","expiresAt":4102444800000}}"#.utf8)
        ClaudeCredentialSource.remember(stale)
        let log = ProbeLog()
        let access = ClaudeCredentialSource.resolveSilently(
            probe: makeProbe(log: log, cli: [.found(renewed)], presence: .present))
        XCTAssertEqual(access, .authorized(renewed))
        XCTAssertEqual(log.calls, ["lookup", "cli"])
        XCTAssertEqual(ClaudeCredentialSource.rememberedCredential(), renewed)
        // And the renewed token is now what the reader sends, so the row is
        // connected rather than idle.
        XCTAssertEqual(ClaudeLoginState.resolve(hasUsableCredential: true, access: access), .connected)
        // Being fresh, it is served from memory again on the next cycle.
        let next = ProbeLog()
        XCTAssertEqual(ClaudeCredentialSource.resolveSilently(
            probe: makeProbe(log: next, cli: [.denied], presence: .present)),
            .authorized(renewed))
        XCTAssertEqual(next.calls, ["lookup"], "a fresh grant is still served without a child")
        ClaudeCredentialSource.resetRememberedCredential()
    }

    func testRememberedGrantIsFreshOnlyWhileItsAccessTokenIsUnexpired() {
        let fresh = Data(#"{"claudeAiOauth":{"accessToken":"fixture","expiresAt":4102444800000}}"#.utf8)
        let expired = Data(#"{"claudeAiOauth":{"accessToken":"fixture","expiresAt":1}}"#.utf8)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(ClaudeCredentialSource.rememberedGrantIsFresh(fresh, now: now))
        XCTAssertFalse(ClaudeCredentialSource.rememberedGrantIsFresh(expired, now: now))
        // Stricter than the grant test on purpose: renewable-but-expired is
        // still an expired token, and an expired token answers 401.
        let renewableExpired = Data(#"{"claudeAiOauth":{"accessToken":"old","refreshToken":"r","expiresAt":1}}"#.utf8)
        XCTAssertTrue(ClaudeCredentialSource.rememberedGrantStillUsable(renewableExpired, now: now))
        XCTAssertFalse(ClaudeCredentialSource.rememberedGrantIsFresh(renewableExpired, now: now))
    }

    func testInvalidatedFreshGrantKeepsPermissionOnFailedReadAndRetries() {
        let updated = Data(#"{"claudeAiOauth":{"accessToken":"updated","expiresAt":4102444800000}}"#.utf8)
        for failure: SecurityCLIOutcome in [.denied, .timedOut, .failed] {
            ClaudeCredentialSource.remember(Self.freshLogin)
            ClaudeCredentialSource.invalidateRememberedCredentialFreshness()
            let log = ProbeLog()
            let probe = makeProbe(log: log, cli: [failure, .found(updated)], presence: .present)
            XCTAssertEqual(ClaudeCredentialSource.resolveSilently(probe: probe), .authorized(Self.freshLogin))
            XCTAssertEqual(ClaudeCredentialSource.resolveSilently(probe: probe), .authorized(updated))
            XCTAssertEqual(log.calls, ["lookup", "cli", "lookup", "cli"])
            let next = ProbeLog()
            XCTAssertEqual(ClaudeCredentialSource.resolveSilently(
                probe: makeProbe(log: next, cli: [.denied], presence: .present)), .authorized(updated))
            XCTAssertEqual(next.calls, ["lookup"])
        }
    }

    func testAReadStartedBeforeRecoveryCannotRevalidateItsOldToken() {
        let rejected = Data(#"{"claudeAiOauth":{"accessToken":"rejected","expiresAt":4102444800000}}"#.utf8)
        ClaudeCredentialSource.remember(rejected)
        ClaudeCredentialSource.invalidateRememberedCredentialFreshness()
        let oldRead = ClaudeKeychainProbe(
            readViaSecurityCLI: { _, _ in
                ClaudeCredentialSource.invalidateRememberedCredentialFreshness()
                return .found(rejected)
            },
            lookUpItem: { .present })
        XCTAssertEqual(ClaudeCredentialSource.resolveSilently(probe: oldRead), .temporarilyUnavailable)
        let log = ProbeLog()
        XCTAssertEqual(ClaudeCredentialSource.resolveSilently(
            probe: makeProbe(log: log, cli: [.found(Self.freshLogin)], presence: .present)),
            .authorized(Self.freshLogin))
        XCTAssertEqual(log.calls, ["lookup", "cli"])
    }

    func testCompetingSuccessfulReadReturnsTheNewerRememberedToken() {
        let rejected = Data(#"{"claudeAiOauth":{"accessToken":"rejected","expiresAt":4102444800000}}"#.utf8)
        ClaudeCredentialSource.remember(rejected)
        ClaudeCredentialSource.invalidateRememberedCredentialFreshness()
        let newerRead = ClaudeKeychainProbe(
            readViaSecurityCLI: { _, _ in .found(Self.freshLogin) },
            lookUpItem: { .present })
        let olderRead = ClaudeKeychainProbe(
            readViaSecurityCLI: { _, _ in
                _ = ClaudeCredentialSource.resolveSilently(probe: newerRead)
                return .found(rejected)
            },
            lookUpItem: { .present })
        XCTAssertEqual(ClaudeCredentialSource.resolveSilently(probe: olderRead), .authorized(Self.freshLogin))
        XCTAssertEqual(ClaudeCredentialSource.rememberedCredential(), Self.freshLogin)
        let log = ProbeLog()
        XCTAssertEqual(ClaudeCredentialSource.resolveSilently(
            probe: makeProbe(log: log, cli: [.denied], presence: .present)), .authorized(Self.freshLogin))
        XCTAssertEqual(log.calls, ["lookup"])
    }

    func testUsageRecoveryRereadsTheRealRememberedKeychainPath() async throws {
        for recacheDuringRecovery in [false, true] {
            ClaudeCredentialSource.resetRememberedCredential()
            let home = try makeHome()
            defer { try? FileManager.default.removeItem(at: home) }
            let rejected = Data(#"{"claudeAiOauth":{"accessToken":"rejected","expiresAt":4102444800000}}"#.utf8)
            let attempts = Counter()
            let reads = Counter()
            let probe = ClaudeKeychainProbe(
                readViaSecurityCLI: { _, _ in
                    reads.bump()
                    return .found(attempts.value == 0 ? rejected : Self.freshLogin)
                },
                lookUpItem: { .present })
            let reader = LocalQuotaReader(
                homeDirectory: home,
                fetchJSON: { request in
                    if request.value(forHTTPHeaderField: "Authorization") != "Bearer new" {
                        return Self.httpResponse(#"{"error":"unauthorized"}"#, status: 401)
                    }
                    return Self.httpResponse(#"{"five_hour":{"utilization":25}}"#)
                },
                runAntigravity: { Data("{}".utf8) },
                readClaudeCredential: { ClaudeCredentialSource.resolveSilently(probe: probe) },
                renewClaudeLogin: {
                    if recacheDuringRecovery {
                        _ = ClaudeCredentialSource.resolveSilently(probe: probe)
                    }
                    attempts.bump()
                },
                renewalThrottle: ClaudeRenewalThrottle())
            let result = await reader.read()
            XCTAssertEqual(attempts.value, 1)
            XCTAssertEqual(reads.value, recacheDuringRecovery ? 3 : 2)
            XCTAssertEqual(ClaudeCredentialSource.rememberedCredential(), Self.freshLogin)
            XCTAssertEqual(result.windows.first { $0.providerKey == "anthropic" }?.remainingPercent, 75)
            XCTAssertNil(result.issues["anthropic"])
            XCTAssertFalse(result.consentNeeded.contains("anthropic"))
        }
    }

    func testUsageRecoveryFailedKeychainReadKeepsTheGrantAndRetriesNextRead() async throws {
        let rejected = Data(#"{"claudeAiOauth":{"accessToken":"rejected","expiresAt":4102444800000}}"#.utf8)
        for failure: SecurityCLIOutcome in [.denied, .timedOut, .failed] {
            ClaudeCredentialSource.resetRememberedCredential()
            let home = try makeHome()
            defer { try? FileManager.default.removeItem(at: home) }
            let attempts = Counter()
            let log = ProbeLog()
            let probe = makeProbe(log: log,
                                  cli: [.found(rejected), failure, .found(Self.freshLogin)],
                                  presence: .present)
            let reader = LocalQuotaReader(
                homeDirectory: home,
                fetchJSON: { request in
                    if request.value(forHTTPHeaderField: "Authorization") != "Bearer new" {
                        return Self.httpResponse(#"{"error":"unauthorized"}"#, status: 401)
                    }
                    return Self.httpResponse(#"{"five_hour":{"utilization":25}}"#)
                },
                runAntigravity: { Data("{}".utf8) },
                readClaudeCredential: { ClaudeCredentialSource.resolveSilently(probe: probe) },
                renewClaudeLogin: { attempts.bump() },
                renewalThrottle: ClaudeRenewalThrottle())
            let failed = await reader.read()
            XCTAssertFalse(failed.consentNeeded.contains("anthropic"))
            XCTAssertNotEqual(failed.issues["anthropic"], ClaudeLoginState.needsPermission.issue)
            XCTAssertEqual(ClaudeCredentialSource.rememberedCredential(), rejected)
            XCTAssertEqual(log.calls.filter { $0 == "cli" }.count, 2)
            let recovered = await reader.read()
            XCTAssertEqual(recovered.windows.first { $0.providerKey == "anthropic" }?.remainingPercent, 75)
            XCTAssertNil(recovered.issues["anthropic"])
            XCTAssertEqual(attempts.value, 1)
            XCTAssertEqual(log.calls.filter { $0 == "cli" }.count, 3)
        }
    }

    func testUnexpiredRememberedGrantStaysUsable() {
        let payload = Data(#"{"claudeAiOauth":{"accessToken":"fixture","expiresAt":4102444800000}}"#.utf8)
        XCTAssertTrue(ClaudeCredentialSource.rememberedGrantStillUsable(payload, now: Date(timeIntervalSince1970: 1_700_000_000)))
    }

    func testExpiredRenewableRememberedGrantStaysUsable() {
        let payload = Data(#"{"claudeAiOauth":{"accessToken":"old","refreshToken":"r","expiresAt":1000000000000}}"#.utf8)
        XCTAssertTrue(ClaudeCredentialSource.rememberedGrantStillUsable(payload, now: Date(timeIntervalSince1970: 1_700_000_000)))
    }

    func testRememberedGrantIsServedWithoutStartingSecurity() {
        let log = ProbeLog()
        let payload = Data(#"{"claudeAiOauth":{"accessToken":"fixture"}}"#.utf8)
        ClaudeCredentialSource.remember(payload)
        let access = ClaudeCredentialSource.resolveSilently(
            probe: makeProbe(log: log, cli: [.denied], presence: .present))
        XCTAssertEqual(access, .authorized(payload))
        XCTAssertEqual(log.calls, ["lookup"])
    }

    func testAbandonedBackgroundReadStartsNothing() {
        let log = ProbeLog()
        let access = ClaudeCredentialSource.resolveSilently(
            probe: makeProbe(log: log, cli: [.found(Data())], presence: .present),
            isAbandoned: { true })
        XCTAssertEqual(access, .temporarilyUnavailable)
        XCTAssertEqual(log.calls, [])
    }

    func testSecurityExitStatusesMapToOutcomes() {
        XCTAssertEqual(errSecItemNotFound & 0xFF, 44)
        XCTAssertEqual(errSecAuthFailed & 0xFF, 51)
        XCTAssertEqual(SecurityCLIOutcome.classify(exitStatus: 44), .notFound)
        XCTAssertEqual(SecurityCLIOutcome.classify(exitStatus: 51), .denied)
        XCTAssertEqual(SecurityCLIOutcome.classify(exitStatus: errSecInteractionNotAllowed & 0xFF), .denied)
        XCTAssertEqual(SecurityCLIOutcome.classify(exitStatus: errSecUserCanceled & 0xFF), .denied)
        XCTAssertEqual(SecurityCLIOutcome.classify(exitStatus: 1), .failed)
    }

    // MARK: - The real child-process handling, with a stand-in child

    private func shell(_ script: String) -> SecurityCommand {
        SecurityCommand(executable: "/bin/sh", arguments: ["-c", script])
    }

    private func runCLI(_ command: SecurityCommand, deadline: TimeInterval = 10,
                        shouldStop: @escaping @Sendable () -> Bool = { false }) -> SecurityCLIOutcome {
        ClaudeCredentialSource.runSecurityCLI(deadline: deadline, command: command, shouldStop: shouldStop)
    }

    func testProductionCommandIsTheSecurityToolReadingOnlyClaudesItem() {
        let command = SecurityCommand.findClaudeLogin(account: "someone")
        XCTAssertEqual(command.executable, "/usr/bin/security")
        XCTAssertEqual(command.arguments,
                       ["find-generic-password", "-s", "Claude Code-credentials", "-a", "someone", "-w"])
        XCTAssertEqual(SecurityCommand.findClaudeLogin(account: nil).arguments,
                       ["find-generic-password", "-s", "Claude Code-credentials", "-w"])
    }

    func testChildExitStatusesBecomeOutcomes() {
        XCTAssertEqual(runCLI(shell("exit 44")), .notFound)
        XCTAssertEqual(runCLI(shell("exit 51")), .denied)
        XCTAssertEqual(runCLI(shell("exit 36")), .denied)
        XCTAssertEqual(runCLI(shell("exit 128")), .denied)
        XCTAssertEqual(runCLI(shell("exit 1")), .failed)
    }

    func testChildOutputIsReturnedTrimmedAndHexIsDecoded() {
        XCTAssertEqual(runCLI(shell("printf '{\"a\":1}\\n'")), .found(Data(#"{"a":1}"#.utf8)))
        // `security` prints hex when the stored value holds non-ASCII bytes.
        XCTAssertEqual(runCLI(shell("printf 7b2261223a317d")), .found(Data(#"{"a":1}"#.utf8)))
    }

    func testEmptyOutputSignalsAndLaunchErrorsAreFailures() {
        XCTAssertEqual(runCLI(shell("exit 0")), .failed, "a success with nothing in it is not a login")
        XCTAssertEqual(runCLI(shell("kill -9 $$")), .failed, "a child ended by a signal is not an answer")
        XCTAssertEqual(runCLI(SecurityCommand(executable: "/nonexistent/security", arguments: [])), .failed)
    }

    func testChildIsTimedOutAtItsDeadline() {
        let started = Date()
        XCTAssertEqual(runCLI(shell("exec /bin/sleep 30"), deadline: 0.3), .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testChildIsKilledAtOnceWhenTheCallerStops() {
        let started = Date()
        XCTAssertEqual(runCLI(shell("exec /bin/sleep 30"), deadline: 10, shouldStop: { true }), .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    /// A child that ignores SIGTERM has to be ended with SIGKILL, and be gone
    /// (reaped, not merely signalled) by the time the call returns.
    func testChildThatIgnoresSIGTERMIsKilledAndGone() throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("claude-cli-pid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let script = "trap '' TERM; echo $$ > '\(pidFile.path)'; exec /bin/sleep 30"
        let outcome = runCLI(shell(script), deadline: 2)
        XCTAssertEqual(outcome, .timedOut)
        let pid = try XCTUnwrap(Int32(String(contentsOfFile: pidFile.path, encoding: .utf8)
                                        .trimmingCharacters(in: .whitespacesAndNewlines)),
                                "the child never wrote its pid, so the test proved nothing")
        try XCTAssertProcessGone(pid)
    }

    /// A child that never stops writing is cut off at the size cap, killed,
    /// and reported as a failure rather than buffered without bound.
    func testRunawayOutputIsCappedAndTheChildKilled() throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("claude-cli-pid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let started = Date()
        let outcome = runCLI(shell("echo $$ > '\(pidFile.path)'; exec /usr/bin/yes"), deadline: 20)
        XCTAssertEqual(outcome, .failed)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        let pid = try XCTUnwrap(Int32(String(contentsOfFile: pidFile.path, encoding: .utf8)
                                        .trimmingCharacters(in: .whitespacesAndNewlines)))
        try XCTAssertProcessGone(pid)
    }

    private func XCTAssertProcessGone(_ pid: Int32, file: StaticString = #filePath, line: UInt = #line) throws {
        let end = Date().addingTimeInterval(1.5)
        while kill(pid, 0) == 0 && Date() < end { usleep(20_000) }
        XCTAssertEqual(kill(pid, 0), -1, "child \(pid) is still alive", file: file, line: line)
        XCTAssertEqual(errno, ESRCH, file: file, line: line)
    }

    func testBusyReadIsTransientAndTouchesNoKeychain() async {
        let log = ProbeLog()
        let busy = DispatchSemaphore(value: 0)
        let access = await ClaudeCredentialSource.access(
            probe: makeProbe(log: log, cli: [.found(Data("{}".utf8))], presence: .present),
            gate: busy, queue: DispatchQueue(label: "claude-consent-test.busy"), timeout: 5)
        XCTAssertEqual(access, .temporarilyUnavailable)
        XCTAssertTrue(log.calls.isEmpty)
        XCTAssertFalse(ClaudeLoginState.resolve(hasUsableCredential: false, access: access).needsConsent)
    }

    /// The background read is bounded even when it has to try the CLI.  The
    /// point is the bound, not that the CLI is never entered: after Always
    /// Allow this read is the only thing that keeps the owner from being
    /// asked again on every launch, and it must never outlast its wait.
    func testBackgroundAccessStaysBoundedWhenItTriesTheSecurityCLI() async {
        let log = ProbeLog()
        let gate = DispatchSemaphore(value: 1)
        let probe = ClaudeKeychainProbe(
            readViaSecurityCLI: { deadline, shouldStop in
                log.record("cli")
                // Stand in for a hung child: ignore SIGTERM, ignore the
                // deadline, and only notice the caller's give-up.
                while !shouldStop() { usleep(50_000) }
                return .timedOut
            },
            lookUpItem: {
                log.record("lookup")
                return .present
            })
        let started = Date()
        let access = await ClaudeCredentialSource.access(
            probe: probe, gate: gate, queue: DispatchQueue(label: "claude-consent-test.background"),
            timeout: 2, attemptDeadline: 30)
        XCTAssertEqual(access, .temporarilyUnavailable, "a read that could not finish is never .unauthorized")
        XCTAssertLessThan(Date().timeIntervalSince(started), 4, "the bounded wait has to win over a hung CLI")
        XCTAssertEqual(log.calls, ["lookup", "cli"])
    }

    // MARK: - The existence check asks for attributes only

    func testExistenceQueryNeverRequestsTheSecret() {
        let query = ClaudeCredentialSource.attributesQuery(context: LAContext(), account: "someone")
        for forbidden in [kSecReturnData, kSecReturnRef, kSecReturnPersistentRef] {
            XCTAssertNil(query[forbidden as String], "\(forbidden) would make the refresh loop request the secret")
        }
        XCTAssertEqual(query[kSecReturnAttributes as String] as? Bool, true)
        XCTAssertEqual(query[kSecClass as String] as? String, kSecClassGenericPassword as String)
        XCTAssertEqual(query[kSecAttrService as String] as? String, "Claude Code-credentials")
        XCTAssertEqual(query[kSecUseAuthenticationUI as String] as? String,
                       kSecUseAuthenticationUIFail as String)
        XCTAssertNotNil(query[kSecUseAuthenticationContext as String])
        XCTAssertEqual(query[kSecAttrAccount as String] as? String, "someone")
        let anyAccount = ClaudeCredentialSource.attributesQuery(context: LAContext(), account: nil)
        XCTAssertNil(anyAccount[kSecAttrAccount as String])
    }

    // MARK: - Allow Access is the only security read

    func testAllowAccessReadsThroughTheSecurityCLIOnly() async {
        let log = ProbeLog()
        let deadlines = DeadlineLog()
        let payload = Data(#"{"claudeAiOauth":{"accessToken":"fixture","expiresAt":4102444800000}}"#.utf8)
        let probe = ClaudeKeychainProbe(
            readViaSecurityCLI: { deadline, _ in
                log.record("cli")
                deadlines.record(deadline)
                return .found(payload)
            },
            lookUpItem: {
                log.record("lookup")
                return .present
            })
        let granted = await ClaudeCredentialSource.readAllowingInteraction(
            probe: probe, deadline: ClaudeCredentialSource.interactiveDeadline)
        XCTAssertTrue(granted)
        XCTAssertEqual(log.calls, ["cli"], "the button is the only security run, and it makes no in-process data read")
        XCTAssertEqual(deadlines.values, [ClaudeCredentialSource.interactiveDeadline])
        XCTAssertGreaterThan(ClaudeCredentialSource.interactiveDeadline, ClaudeCredentialSource.cliAttemptDeadline,
                             "the button must leave time to answer the panel")
        let silent = ClaudeCredentialSource.resolveSilently(probe: probe)
        XCTAssertEqual(silent, .authorized(payload))
        XCTAssertEqual(log.calls, ["cli", "lookup"], "the next refresh serves the remembered bytes and does not start security again")
    }

    func testAllowAccessIsNotGrantedUnlessTheSecurityCLIReadIt() async {
        for outcome in [SecurityCLIOutcome.denied, .notFound, .timedOut, .failed] {
            let probe = ClaudeKeychainProbe(readViaSecurityCLI: { _, _ in outcome }, lookUpItem: { .present })
            let granted = await ClaudeCredentialSource.readAllowingInteraction(probe: probe, deadline: 5)
            XCTAssertFalse(granted, "\(outcome) must not report a grant")
        }
    }

    /// The button's wait gives up after the child's deadline plus its kill
    /// grace, and tells a still-waiting child to stop.
    func testAllowAccessStopsTheChildWhenItsWaitEnds() async {
        let sawStop = ProbeFlag()
        let probe = ClaudeKeychainProbe(
            readViaSecurityCLI: { _, shouldStop in
                let end = Date().addingTimeInterval(5)
                while !shouldStop() && Date() < end { usleep(5_000) }
                if shouldStop() { sawStop.set() }
                return .timedOut
            },
            lookUpItem: { .present })
        let started = Date()
        let granted = await ClaudeCredentialSource.readAllowingInteraction(probe: probe, deadline: 30, wait: 0.2)
        XCTAssertFalse(granted)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        let end = Date().addingTimeInterval(2)
        while !sawStop.value && Date() < end { usleep(10_000) }
        XCTAssertTrue(sawStop.value)
    }

    private final class DeadlineLog: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [TimeInterval] = []
        func record(_ value: TimeInterval) { lock.lock(); entries.append(value); lock.unlock() }
        var values: [TimeInterval] { lock.lock(); defer { lock.unlock() }; return entries }
    }

    func testOuterWaitsOutlastTheCLIBudget() {
        XCTAssertGreaterThanOrEqual(ClaudeCredentialSource.cliAttemptDeadline, 12)
        XCTAssertEqual(ClaudeCredentialSource.cliAttempts, 2)
        XCTAssertGreaterThan(ClaudeCredentialSource.accessTimeout, ClaudeCredentialSource.cliBudget)
        XCTAssertGreaterThan(ClaudeCredentialSource.boundedAccessTimeout, ClaudeCredentialSource.accessTimeout)
    }

    func testBoundedAccessTimeoutIsTransientNotMissing() async {
        let access = await ClaudeCredentialSource.boundedAccess(timeout: 0.1) {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            return .missing
        }
        XCTAssertEqual(access, .temporarilyUnavailable)
    }

    func testTransientStateHasANeutralIssue() {
        let state = ClaudeLoginState.resolve(hasUsableCredential: false, access: .temporarilyUnavailable,
                                             renewable: true)
        XCTAssertEqual(state, .temporarilyUnavailable)
        XCTAssertFalse(state.needsConsent)
        XCTAssertEqual(state.issue, "Claude quota is temporarily unavailable.")
        // Glance words its status line by looking for these phrases.
        XCTAssertFalse(state.issue!.localizedCaseInsensitiveContains("sign in"))
        XCTAssertFalse(state.issue!.localizedCaseInsensitiveContains("permission"))
        XCTAssertEqual(ClaudeLoginState.resolve(hasUsableCredential: true, access: .temporarilyUnavailable),
                       .connected)
    }

    /// A failed CLI attempt preserves the neutral temporary issue.
    func testTransientReadTriesClaudeBeforeReportingTheNeutralIssue() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        // Expired but renewable, which would otherwise ask Claude Code to renew.
        let object: [String: Any] = ["claudeAiOauth": ["accessToken": "old", "refreshToken": "r",
                                                       "expiresAt": 1_000_000_000_000]]
        try JSONSerialization.data(withJSONObject: object)
            .write(to: home.appendingPathComponent(".claude").appendingPathComponent(".credentials" + ".json"))
        let reads = Counter()
        let renewals = Counter()
        let reader = LocalQuotaReader(
            homeDirectory: home,
            runAntigravity: { Data("{}".utf8) },
            readClaudeCredential: {
                reads.bump()
                return .temporarilyUnavailable
            },
            renewClaudeLogin: { renewals.bump() },
            renewalThrottle: ClaudeRenewalThrottle())
        let result = await reader.read()
        XCTAssertEqual(result.issues["anthropic"], ClaudeLoginState.temporarilyUnavailable.issue)
        XCTAssertNotEqual(result.issues["anthropic"], ClaudeLoginState.signedOut.issue)
        XCTAssertFalse(result.consentNeeded.contains("anthropic"))
        XCTAssertTrue(result.windows.filter { $0.providerKey == "anthropic" }.isEmpty)
        XCTAssertEqual(reads.value, 2)
        XCTAssertEqual(renewals.value, 1)
    }

    func testReauthErrorFromAnthropicServerNeverAsksForKeychainConsent() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let reader = LocalQuotaReader(
            homeDirectory: home,
            now: { now },
            fetchJSON: { _ in Self.httpResponse(#"{"error":"unauthorized"}"#, status: 401) },
            runAntigravity: { Data("{}".utf8) },
            readClaudeCredential: {
                .authorized(Data(#"{"claudeAiOauth":{"accessToken":"expired-server-side","expiresAt":4102444800000}}"#.utf8))
            })
        let result = await reader.read()
        XCTAssertFalse(result.consentNeeded.contains("anthropic"), "Server 401 reauth must never trigger Keychain consent prompt")
        XCTAssertEqual(result.issues["anthropic"], ClaudeLoginState.signedOut.issue)
        XCTAssertNil(ClaudeCredentialSource.rememberedCredential())
    }

    func testUsageRejectionKeepsTheLatestCredentialFailureAfterTryingClaude() async throws {
        let failures: [(ClaudeCredentialAccess, ClaudeLoginState)] = [
            (.unauthorized, .needsPermission),
            (.temporarilyUnavailable, .temporarilyUnavailable),
            (.missing, .signedOut),
        ]
        for (access, expectedState) in failures {
            let home = try makeHome()
            defer { try? FileManager.default.removeItem(at: home) }
            let reads = Counter()
            let attempts = Counter()
            let reader = LocalQuotaReader(
                homeDirectory: home,
                fetchJSON: { _ in Self.httpResponse(#"{"error":"unauthorized"}"#, status: 401) },
                runAntigravity: { Data("{}".utf8) },
                readClaudeCredential: {
                    reads.bump()
                    return reads.value == 1 ? .authorized(Self.freshLogin) : access
                },
                renewClaudeLogin: { attempts.bump() },
                renewalThrottle: ClaudeRenewalThrottle())
            let result = await reader.read()
            XCTAssertEqual(attempts.value, 1)
            XCTAssertEqual(result.issues["anthropic"], expectedState.issue)
            XCTAssertEqual(result.consentNeeded.contains("anthropic"), expectedState.needsConsent)
            XCTAssertTrue(result.windows.filter { $0.providerKey == "anthropic" }.isEmpty)
        }
    }

    func testUsageRejectionRecoversWithoutAVisibleRefreshToken() async throws {
        for status in [401, 403] {
            let home = try makeHome()
            defer { try? FileManager.default.removeItem(at: home) }
            let attempts = Counter()
            let reader = LocalQuotaReader(
                homeDirectory: home,
                fetchJSON: { request in
                    if request.value(forHTTPHeaderField: "Authorization") != "Bearer new" {
                        return Self.httpResponse(#"{"error":"unauthorized"}"#, status: status)
                    }
                    return Self.httpResponse(#"{"five_hour":{"utilization":25}}"#)
                },
                runAntigravity: { Data("{}".utf8) },
                readClaudeCredential: {
                    .authorized(attempts.value == 0
                        ? Data(#"{"claudeAiOauth":{"accessToken":"revoked","expiresAt":4102444800000}}"#.utf8)
                        : Self.freshLogin)
                },
                renewClaudeLogin: { attempts.bump() },
                renewalThrottle: ClaudeRenewalThrottle())
            let result = await reader.read()
            XCTAssertEqual(attempts.value, 1)
            XCTAssertEqual(result.windows.first { $0.providerKey == "anthropic" }?.remainingPercent, 75)
            XCTAssertNil(result.issues["anthropic"])
            XCTAssertFalse(result.consentNeeded.contains("anthropic"))
        }
    }

    // MARK: - Helpers

    /// Records whether the injected credential closure ran, without requiring
    /// the closure itself to be mutating or actor-isolated.
    private final class ProbeFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        func set() { lock.lock(); flag = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    }

    private func makeHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("claude-consent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        return url
    }

    /// Writes a fixture login into a throwaway home directory.  The token is a
    /// literal placeholder; nothing real is read, written, or asserted on.
    private func writeFixtureLogin(expiresAt: Double, to home: URL) throws {
        let object: [String: Any] = ["claudeAiOauth": ["accessToken": "fixture-token", "expiresAt": expiresAt]]
        let data = try JSONSerialization.data(withJSONObject: object)
        let name = ".credentials" + ".json"
        try data.write(to: home.appendingPathComponent(".claude").appendingPathComponent(name), options: .atomic)
    }

    private static func httpResponse(_ text: String, status: Int = 200) -> (Data, HTTPURLResponse) {
        let url = URL(string: "https://fixture.invalid/quota")!
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        return (Data(text.utf8), response)
    }
}
