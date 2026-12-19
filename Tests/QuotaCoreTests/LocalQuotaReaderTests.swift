import Foundation
import XCTest
@testable import QuotaCore

final class LocalQuotaReaderTests: XCTestCase {
    private let observedAt = Date(timeIntervalSince1970: 1_789_000_000)

    func testClaudeAndCodexReadKnownShapesWithoutLeakingCredentials() async throws {
        let root = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeJSON(["claudeAiOauth": ["accessToken": "claude-secret", "subscriptionType": "max", "expiresAt": observedAt.addingTimeInterval(3600).timeIntervalSince1970]], to: root.appendingPathComponent(".claude/.credentials.json"))
        try writeJSON(["tokens": ["access_token": "codex-secret", "account_id": "account-secret"]], to: root.appendingPathComponent(".codex/auth.json"))

        let reader = LocalQuotaReader(
            homeDirectory: root,
            now: { self.observedAt },
            fetchJSON: { request in
                switch request.url?.host {
                case "api.anthropic.com":
                    return Self.httpResponse("""
                    {"five_hour":{"utilization":25,"resets_at":"2026-09-13T12:00:00Z"},"seven_day":{"utilization":60,"resets_at":"2026-09-19T12:00:00Z"}}
                    """)
                case "chatgpt.com":
                    return Self.httpResponse("""
                    {"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":30,"limit_window_seconds":18000,"reset_after_seconds":1200},"secondary_window":{"used_percent":5,"limit_window_seconds":604800,"resets_at":"2026-09-19T12:00:00Z"}}}
                    """)
                default:
                    XCTFail("unexpected provider request")
                    return Self.httpResponse("{}", status: 500)
                }
            },
            runAntigravity: { Data("{}".utf8) }
        )

        let result = await reader.read()
        let claude = result.windows.filter { $0.providerKey == "anthropic" }
        let codex = result.windows.filter { $0.providerKey == "openai" }
        XCTAssertEqual(claude.count, 2)
        XCTAssertEqual(codex.count, 2)
        XCTAssertEqual(claude.first(where: { $0.window == "5h" })?.remainingPercent, 75)
        XCTAssertEqual(codex.first(where: { $0.window == "5h" })?.remainingPercent, 70)
        XCTAssertEqual(codex.first(where: { $0.window == "5h" })?.resetDate, observedAt.addingTimeInterval(1200))
        XCTAssertEqual(claude.first?.sourceApp, "local-mac")
        XCTAssertFalse(result.issues.keys.contains("claude-secret"))
        XCTAssertFalse(result.issues.values.joined(separator: " ").contains("account-secret"))
    }

    /// The modern `limits` entry is the plan's weekly figure; the legacy
    /// top-level bucket it aliases can disagree with it, and reading the
    /// legacy one made a Claude row report "7-day cap" while the account was
    /// at 87% (owner, 2026-11-30).  Every other implementation of this
    /// endpoint prefers the modern entry.
    func testTheModernClaudeWeeklyEntryWinsOverTheLegacyBucket() async throws {
        let root = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeJSON(["claudeAiOauth": ["accessToken": "claude-secret", "expiresAt": observedAt.addingTimeInterval(3600).timeIntervalSince1970]],
                      to: root.appendingPathComponent(".claude/.credentials.json"))

        let reader = LocalQuotaReader(
            homeDirectory: root,
            now: { self.observedAt },
            fetchJSON: { request in
                switch request.url?.host {
                case "api.anthropic.com":
                    return Self.httpResponse("""
                    {"seven_day":{"utilization":100,"resets_at":"2026-09-19T12:00:00Z"},"limits":[{"kind":"weekly_all","group":"weekly","percent":87,"resets_at":"2026-09-19T12:00:00Z"}]}
                    """)
                default:
                    XCTFail("unexpected provider request")
                    return Self.httpResponse("{}", status: 500)
                }
            },
            runAntigravity: { Data("{}".utf8) }
        )

        let result = await reader.read()
        let weekly = result.windows.first { $0.providerKey == "anthropic" && $0.window == "7d" }
        XCTAssertEqual(weekly?.remainingPercent, 13,
                       "the plan's weekly must be read from the modern limits entry")
    }

    /// A leftover session entry with no reset belongs to an account whose
    /// five-hour window was removed.  It has no countdown to belong to, and
    /// it would otherwise show as a five-hour meter of 100% that never
    /// existed.
    func testAVestigialClaudeSessionEntryWithoutAResetIsSkipped() async throws {
        let root = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeJSON(["claudeAiOauth": ["accessToken": "claude-secret", "expiresAt": observedAt.addingTimeInterval(3600).timeIntervalSince1970]],
                      to: root.appendingPathComponent(".claude/.credentials.json"))

        let reader = LocalQuotaReader(
            homeDirectory: root,
            now: { self.observedAt },
            fetchJSON: { request in
                switch request.url?.host {
                case "api.anthropic.com":
                    return Self.httpResponse("""
                    {"five_hour":null,"seven_day":{"utilization":60,"resets_at":"2026-09-19T12:00:00Z"},"limits":[{"kind":"session","group":"session","percent":0}]}
                    """)
                default:
                    XCTFail("unexpected provider request")
                    return Self.httpResponse("{}", status: 500)
                }
            },
            runAntigravity: { Data("{}".utf8) }
        )

        let result = await reader.read()
        XCTAssertTrue(result.windows.filter { $0.providerKey == "anthropic" && $0.window == "5h" }.isEmpty,
                      "a session entry with no reset must not become a five-hour meter")
    }

    func testRealClaudeCredentialSourceReadsValidData() async throws {        // Opt-in only.  This reads the owner's live Claude Code login through
        // `security`, which a routine `swift test` on their Mac must not do.
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CODECAPS_LIVE_KEYCHAIN_TESTS"] == "1",
                          "Set CODECAPS_LIVE_KEYCHAIN_TESTS=1 to read the live Claude Code Keychain item.")
        guard case .authorized(let data) = await ClaudeCredentialSource.access() else { return }
        // Assert the shape, not a byte count.  This reads the live keychain
        // item, whose size depends on how many MCP OAuth servers are registered
        // against it — and that number is supposed to be able to shrink.
        // Pruning duplicate `mcpOAuth` entries took this item from ~128 KB to
        // ~39 KB, which a `> 64 KB` floor flagged as corrupt when it was
        // healthier than before.
        XCTAssertGreaterThan(data.count, 1_024, "a real credential payload should not be trivially small")
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertNotNil(root?["claudeAiOauth"])
    }

    func testOtherKnownShapesAndAntigravityUseConservativeParsing() async throws {
        let root = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeJSON(["token": "grok-secret"], to: root.appendingPathComponent(".grok/auth.json"))
        try writeJSON(["api_key": "minimax-secret"], to: root.appendingPathComponent(".mmx/config.json"))
        let reader = LocalQuotaReader(
            homeDirectory: root,
            now: { self.observedAt },
            fetchJSON: { request in
                switch request.url?.host {
                case "cli-chat-proxy.grok.com": return Self.httpResponse(#"{"credits":{"used":25,"limit":100},"period":"weekly","reset_at":"2026-09-19T12:00:00Z"}"#)
                case "api.minimax.io": return Self.httpResponse(#"{"base_resp":{"status_code":0},"model_remains":[{"model_name":"MiniMax-M2","current_interval_usage_count":25,"current_interval_total_count":100,"end_time":"2026-09-20T00:00:00Z"}]}"#)
                default: return Self.httpResponse("{}", status: 500)
                }
            },
            runAntigravity: { Data(#"{"models":[{"model":"gemini-pro","remainingPercentage":0.25,"resetTime":"2026-09-14T00:00:00Z"}]}"#.utf8) }
        )

        let result = await reader.read()
        XCTAssertEqual(result.windows.first(where: { $0.providerKey == "grok" })?.remainingPercent, 75)
        XCTAssertEqual(result.windows.first(where: { $0.providerKey == "minimax" })?.remainingPercent, 25)
        XCTAssertEqual(result.windows.first(where: { $0.providerKey == "google-antigravity" })?.remainingPercent, 25)
        XCTAssertEqual(result.windows.first(where: { $0.providerKey == "google-antigravity" })?.via, "antigravity")
        XCTAssertNil(result.issues["grok"])
        XCTAssertNil(result.issues["minimax"])
        XCTAssertNil(result.issues["google-antigravity"])
    }

    func testUnauthorizedAndMissingSourcesAreSanitized() async throws {
        let root = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeJSON(["claudeAiOauth": ["accessToken": "super-secret"]], to: root.appendingPathComponent(".claude/.credentials.json"))
        let reader = LocalQuotaReader(
            homeDirectory: root,
            now: { self.observedAt },
            fetchJSON: { _ in Self.httpResponse("{\"account_id\":\"account-secret\"}", status: 401) },
            runAntigravity: { throw NSError(domain: "private", code: 1) }
        )

        let result = await reader.read()
        XCTAssertEqual(result.issues["anthropic"], ClaudeLoginState.signedOut.issue)
        XCTAssertFalse(result.consentNeeded.contains("anthropic"))
        XCTAssertEqual(result.issues["openai"], "Codex is not signed in locally.")
        XCTAssertEqual(result.issues["grok"], "Grok is not signed in locally.")
        XCTAssertNil(result.issues["xai"])
        XCTAssertTrue(LocalQuotaReader.providerKeys.contains("grok"))
        XCTAssertFalse(LocalQuotaReader.providerKeys.contains("xai"))
        XCTAssertFalse(result.issues.values.joined(separator: " ").contains("super-secret"))
        XCTAssertFalse(result.issues.values.joined(separator: " ").contains("account-secret"))
        XCTAssertFalse(result.issues.values.joined(separator: " ").contains("private"))
    }

    /// Every window the reader builds goes through `normalizedForExport()` in
    /// its factory, and nothing pinned that.  A Claude window at nothing left
    /// has to reach the consumer already saying so.
    func testAClaudeWindowAtZeroIsPublishedAsExhausted() async throws {
        let root = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeJSON(["claudeAiOauth": ["accessToken": "claude-secret", "subscriptionType": "max", "expiresAt": observedAt.addingTimeInterval(3600).timeIntervalSince1970]], to: root.appendingPathComponent(".claude/.credentials.json"))
        let reader = LocalQuotaReader(
            homeDirectory: root,
            now: { self.observedAt },
            fetchJSON: { request in
                guard request.url?.host == "api.anthropic.com" else { return Self.httpResponse("{}", status: 500) }
                return Self.httpResponse(#"{"five_hour":{"utilization":100,"resets_at":"2026-09-13T12:00:00Z"}}"#)
            },
            runAntigravity: { Data("{}".utf8) }
        )

        let result = await reader.read()
        let window = try XCTUnwrap(result.windows.first { $0.providerKey == "anthropic" && $0.window == "5h" })
        XCTAssertEqual(window.remainingPercent, 0)
        XCTAssertEqual(window.status, .exhausted)
        XCTAssertTrue(window.isExhausted)
        XCTAssertTrue(window.skip)
        XCTAssertEqual(window.skipReason, "quota exhausted")
        XCTAssertFalse(window.remainingUnknown)
    }

    private func makeFixtureHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("quota-reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent(".grok"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent(".mmx"), withIntermediateDirectories: true)
        return url
    }

    func testClaudeKeychainFallbackAndGrokProfileEnvelope() async throws {
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeJSON(["mcpOAuth": [:]], to: home.appendingPathComponent(".claude/.credentials.json"))
        try writeJSON(["https://api.x.ai": ["key": "fixture-grok"]], to: home.appendingPathComponent(".grok/auth.json"))
        let reader = LocalQuotaReader(homeDirectory: home, fetchJSON: { request in
            if request.url?.host == "api.anthropic.com" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-claude")
                return Self.httpResponse(#"{"five_hour":{"utilization":30}}"#)
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-grok")
            return Self.httpResponse(#"{"remaining_percent":40}"#)
        }, runAntigravity: { Data("{}".utf8) }, readClaudeCredential: {
            .authorized(Data(#"{"claudeAiOauth":{"accessToken":"fixture-claude","expiresAt":4102444800000}}"#.utf8))
        })
        let result = await reader.read()
        XCTAssertEqual(result.windows.first { $0.providerKey == "anthropic" }?.remainingPercent, 70)
        XCTAssertEqual(result.windows.first { $0.providerKey == "grok" }?.remainingPercent, 40)
    }

    func testClaudeUsageRejectionPreservesTheKnownGrantWithoutAskingForConsent() async throws {
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeJSON(["mcpOAuth": [:]], to: home.appendingPathComponent(".claude/.credentials.json"))
        let stale = Data(#"{"claudeAiOauth":{"accessToken":"fixture-claude","expiresAt":4102444800000}}"#.utf8)
        ClaudeCredentialSource.remember(stale)
        defer { ClaudeCredentialSource.resetRememberedCredential() }
        let reader = LocalQuotaReader(homeDirectory: home, fetchJSON: { request in
            XCTAssertEqual(request.url?.host, "api.anthropic.com")
            return Self.httpResponse(#"{"error":"unauthorized"}"#, status: 401)
        }, runAntigravity: { Data("{}".utf8) }, readClaudeCredential: {
            .authorized(stale)
        })
        let result = await reader.read()
        XCTAssertEqual(result.issues["anthropic"], ClaudeLoginState.signedOut.issue)
        XCTAssertEqual(result.consentNeeded, [])
        XCTAssertEqual(ClaudeCredentialSource.rememberedCredential(), stale)
    }

    func testClaudeFileTokenUsageRejectionTriggersRenewalWhenRefreshTokenPresent() async throws {
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        // Three hours of life left keeps this token outside the proactive
        // renewal margin, so the test isolates the rejection path.
        try writeJSON(
            ["claudeAiOauth": ["accessToken": "revoked", "refreshToken": "r", "subscriptionType": "max",
                               "expiresAt": observedAt.addingTimeInterval(3 * 3600).timeIntervalSince1970]],
            to: home.appendingPathComponent(".claude/.credentials.json"))
        let renewed = Data(#"{"claudeAiOauth":{"accessToken":"fresh","refreshToken":"r","expiresAt":4102444800000}}"#.utf8)
        var renewalRan = 0
        var usageCalls = 0
        let reader = LocalQuotaReader(
            homeDirectory: home,
            now: { self.observedAt },
            fetchJSON: { request in
                if request.url?.path.hasSuffix("/profile") == true { return Self.httpResponse(#"{"account":{"email":"renewed@example.test"}}"#) }
                usageCalls += 1
                if usageCalls == 1 {
                    return Self.httpResponse(#"{"error":"unauthorized"}"#, status: 401)
                }
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fresh")
                return Self.httpResponse(#"{"five_hour":{"utilization":10}}"#)
            },
            runAntigravity: { Data("{}".utf8) },
            renewClaudeLogin: {
                renewalRan += 1
                try? self.writeJSON(
                    ["claudeAiOauth": ["accessToken": "fresh", "refreshToken": "r", "subscriptionType": "max", "rateLimitTier": "default_claude_max_20x",
                                       "expiresAt": 4_102_444_800_000]],
                    to: home.appendingPathComponent(".claude/.credentials.json"))
            },
            renewalThrottle: ClaudeRenewalThrottle(minimumInterval: 0))
        let result = await reader.read()
        XCTAssertEqual(renewalRan, 1)
        XCTAssertEqual(result.windows.first { $0.providerKey == "anthropic" }?.usageDetails?.accountEmail, "renewed@example.test")
        XCTAssertEqual(result.windows.first { $0.providerKey == "anthropic" }?.planName, "Max 20x")
        XCTAssertNil(result.issues["anthropic"])
        XCTAssertEqual(result.windows.first { $0.providerKey == "anthropic" }?.remainingPercent, 90)
    }

    func testRejectedFileGrantUsesMatchingRefreshedKeychainLogin() async throws {
        try await checkMatchingKeychainAfterFileRejection(throttled: false)
    }

    func testRejectedFileGrantUsesMatchingKeychainWhileRenewalIsThrottled() async throws {
        try await checkMatchingKeychainAfterFileRejection(throttled: true)
    }

    private func checkMatchingKeychainAfterFileRejection(throttled: Bool) async throws {
        let throttle = ClaudeRenewalThrottle(minimumInterval: 900)
        if throttled {
            let started = await throttle.perform(now: observedAt, action: {})
            XCTAssertTrue(started)
        }
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeJSON(["claudeAiOauth": ["accessToken": "fixture-revoked-file", "accountUuid": "fixture-same-account", "expiresAt": 4_102_444_800_000]],
                      to: home.appendingPathComponent(".claude/.credentials.json"))
        let keychain = Data(#"{"claudeAiOauth":{"accessToken":"fixture-current-keychain","accountUuid":"fixture-same-account","expiresAt":4102444800000}}"#.utf8)
        let reader = LocalQuotaReader(
            homeDirectory: home, now: { self.observedAt },
            fetchJSON: { request in
                if request.url?.path.hasSuffix("/profile") == true { return Self.httpResponse("{}") }
                switch request.value(forHTTPHeaderField: "Authorization").map({ String($0.dropFirst(7)) }) {
                case "fixture-revoked-file": return Self.httpResponse("{}", status: 401)
                case "fixture-current-keychain": return Self.httpResponse(#"{"five_hour":{"utilization":20}}"#)
                default: XCTFail("Unexpected quota credential selection"); return Self.httpResponse("{}", status: 401)
                }
            },
            runAntigravity: { Data("{}".utf8) },
            readClaudeCredential: { .authorized(keychain) },
            renewClaudeLogin: { if throttled { XCTFail("Renewal should stay throttled") } }, renewalThrottle: throttle
        )
        let result = await reader.read()
        XCTAssertEqual(result.windows.first { $0.providerKey == "anthropic" }?.remainingPercent, 80)
        XCTAssertNil(result.issues["anthropic"])
    }

    func testClaudeFileTokenUsageRejectionDoesNotSaySignInAgain() async throws {
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeJSON(
            ["claudeAiOauth": ["accessToken": "file-token", "subscriptionType": "max",
                               "expiresAt": observedAt.addingTimeInterval(3600).timeIntervalSince1970]],
            to: home.appendingPathComponent(".claude/.credentials.json"))
        let reader = LocalQuotaReader(
            homeDirectory: home,
            now: { self.observedAt },
            fetchJSON: { request in
                XCTAssertEqual(request.url?.host, "api.anthropic.com")
                return Self.httpResponse(#"{"error":"unauthorized"}"#, status: 401)
            },
            runAntigravity: { Data("{}".utf8) })
        let result = await reader.read()
        XCTAssertEqual(result.issues["anthropic"], ClaudeLoginState.signedOut.issue)
        XCTAssertNotEqual(result.issues["anthropic"], "This account needs you to sign in again.")
        XCTAssertFalse(result.consentNeeded.contains("anthropic"))
    }

    func testARenewalThatLandsIsActuallyUsedOnTheSameRefresh() async throws {
        // The self-healing path, end to end: the stored token is expired but
        // renewable, so the reader asks Claude Code to renew its own login and
        // then reads the result back.  This failed silently for as long as the
        // remembered-grant cache returned the pre-renewal bytes on that read-back
        // (board dd5f6702), which made the row sit on "login idle" even while
        // Claude Code was renewing happily in the background.
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeJSON(["mcpOAuth": [:]], to: home.appendingPathComponent(".claude/.credentials.json"))

        let expired = Data(#"{"claudeAiOauth":{"accessToken":"old","refreshToken":"r","expiresAt":1}}"#.utf8)
        let renewed = Data(#"{"claudeAiOauth":{"accessToken":"renewed","expiresAt":4102444800000}}"#.utf8)

        // First read yields the expired record; after the renewal run, every
        // later read yields the one Claude Code just wrote.
        let renewedByClaudeCode = ClaudeRenewalGate()
        defer { ClaudeCredentialSource.resetRememberedCredential() }

        var renewalRan = 0
        let reader = LocalQuotaReader(
            homeDirectory: home,
            fetchJSON: { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer renewed")
                return Self.httpResponse(#"{"five_hour":{"utilization":42}}"#)
            },
            runAntigravity: { Data("{}".utf8) },
            readClaudeCredential: { renewedByClaudeCode.hasRenewed ? .authorized(renewed) : .authorized(expired) },
            renewClaudeLogin: {
                renewalRan += 1
                renewedByClaudeCode.hasRenewed = true
            },
            renewalThrottle: ClaudeRenewalThrottle(minimumInterval: 0))

        let result = await reader.read()

        XCTAssertEqual(renewalRan, 1, "an expired but renewable login must trigger one renewal run")
        XCTAssertEqual(result.windows.first { $0.providerKey == "anthropic" }?.remainingPercent, 58)
        XCTAssertNil(result.issues["anthropic"], "a renewal that landed must not report an issue")
        XCTAssertTrue(result.consentNeeded.isEmpty)
    }

    func testClaudeLoginInsideItsLastHourIsRenewedBeforeTheUsageCall() async throws {
        // Proactive renewal:  the stored token is still valid, with thirty
        // minutes of life left, so the read renews it first and presents
        // the refreshed token — the store never reaches an expired state
        // for another reader to find.
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeJSON(
            ["claudeAiOauth": ["accessToken": "aging", "refreshToken": "r", "subscriptionType": "max",
                               "expiresAt": observedAt.addingTimeInterval(1800).timeIntervalSince1970]],
            to: home.appendingPathComponent(".claude/.credentials.json"))
        var renewalRan = 0
        let reader = LocalQuotaReader(
            homeDirectory: home,
            now: { self.observedAt },
            fetchJSON: { request in
                if request.url?.path.hasSuffix("/profile") == true { return Self.httpResponse("{}") }
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fresh")
                return Self.httpResponse(#"{"five_hour":{"utilization":10}}"#)
            },
            runAntigravity: { Data("{}".utf8) },
            renewClaudeLogin: {
                renewalRan += 1
                try? self.writeJSON(
                    ["claudeAiOauth": ["accessToken": "fresh", "refreshToken": "r2", "subscriptionType": "max",
                                       "expiresAt": 4_102_444_800_000]],
                    to: home.appendingPathComponent(".claude/.credentials.json"))
            },
            renewalThrottle: ClaudeRenewalThrottle(minimumInterval: 0))
        let result = await reader.read()
        XCTAssertEqual(renewalRan, 1)
        XCTAssertEqual(result.windows.first { $0.providerKey == "anthropic" }?.remainingPercent, 90)
        XCTAssertNil(result.issues["anthropic"])
    }

    func testClaudeLoginWithHoursLeftIsNotRenewed() async throws {
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeJSON(
            ["claudeAiOauth": ["accessToken": "healthy", "refreshToken": "r", "subscriptionType": "max",
                               "expiresAt": observedAt.addingTimeInterval(3 * 3600).timeIntervalSince1970]],
            to: home.appendingPathComponent(".claude/.credentials.json"))
        let reader = LocalQuotaReader(
            homeDirectory: home,
            now: { self.observedAt },
            fetchJSON: { request in
                if request.url?.path.hasSuffix("/profile") == true { return Self.httpResponse("{}") }
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer healthy")
                return Self.httpResponse(#"{"five_hour":{"utilization":10}}"#)
            },
            runAntigravity: { Data("{}".utf8) },
            renewClaudeLogin: { XCTFail("a login with hours left must not be renewed") },
            renewalThrottle: ClaudeRenewalThrottle(minimumInterval: 0))
        let result = await reader.read()
        XCTAssertEqual(result.windows.first { $0.providerKey == "anthropic" }?.remainingPercent, 90)
        XCTAssertNil(result.issues["anthropic"])
    }

    func testClaudeKeychainReaderTimeoutDoesNotHoldRefresh() async throws {
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeJSON(["mcpOAuth": [:]], to: home.appendingPathComponent(".claude/.credentials.json"))
        let started = ContinuousClock.now
        let reader = LocalQuotaReader(
            homeDirectory: home,
            runAntigravity: { Data("{}".utf8) },
            readClaudeCredential: {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                return .authorized(Data(#"{"claudeAiOauth":{"accessToken":"never-used"}}"#.utf8))
            },
            claudeKeychainTimeout: 0.5
        )
        let result = await reader.read()
        let elapsed = started.duration(to: .now)
        XCTAssertLessThan(elapsed, .seconds(5))
        // A read that did not finish is not a signed-out Mac.
        XCTAssertEqual(result.issues["anthropic"], ClaudeLoginState.temporarilyUnavailable.issue)
        XCTAssertTrue(result.consentNeeded.isEmpty)
    }

    func testClaudeKeychainAcceptsPayloadsLargerThan64KB() async throws {
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeJSON(["mcpOAuth": [:]], to: home.appendingPathComponent(".claude/.credentials.json"))
        // Create a payload > 64KB (e.g. 120KB) containing claudeAiOauth
        var padding = [String: String]()
        for i in 0..<1500 {
            padding["key_\(i)"] = "padding_value_for_large_keychain_payload_\(i)"
        }
        let payloadDict: [String: Any] = [
            "claudeAiOauth": [
                "accessToken": "fixture-claude",
                "expiresAt": 4102444800000
            ],
            "metadata": padding
        ]
        let payloadData = try JSONSerialization.data(withJSONObject: payloadDict)
        XCTAssertGreaterThan(payloadData.count, 65_536)
        XCTAssertLessThan(payloadData.count, 1_048_576)

        let reader = LocalQuotaReader(homeDirectory: home, fetchJSON: { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-claude")
            return Self.httpResponse(#"{"five_hour":{"utilization":20}}"#)
        }, runAntigravity: { Data("{}".utf8) }, readClaudeCredential: {
            .authorized(payloadData)
        })
        let result = await reader.read()
        XCTAssertEqual(result.windows.first { $0.providerKey == "anthropic" }?.remainingPercent, 80)
        XCTAssertNil(result.issues["anthropic"])
    }

    func testGrokSubscriptionConfigExcludesOnDemandAndPrepaidCaps() async throws {
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeJSON(["token": "fixture"], to: home.appendingPathComponent(".grok/auth.json"))
        let reader = LocalQuotaReader(homeDirectory: home, fetchJSON: { _ in
            Self.httpResponse(#"{"config":{"creditUsagePercent":51,"currentPeriod":{"start":"2026-09-10T00:00:00Z","end":"2026-09-17T00:00:00Z"},"onDemandCap":{"val":500},"prepaidBalance":{"val":300},"productUsage":[{"usagePercent":50},{"usagePercent":1}]}}"#)
        }, runAntigravity: { Data("{}".utf8) })
        let result = await reader.read()
        let grok = try XCTUnwrap(result.windows.first { $0.providerKey == "grok" })
        XCTAssertEqual(grok.id, "local-mac:grok:subscription")
        XCTAssertEqual(grok.canonicalProviderKey, "grok")
        XCTAssertEqual(grok.remainingPercent, 49)

        let sections = QuotaResponse(generatedAt: "", windows: result.windows)
            .platformSections(now: observedAt)
        let grokSection = try XCTUnwrap(sections.first { $0.providerKey == "grok" })
        let xaiSection = try XCTUnwrap(sections.first { $0.providerKey == "xai" })
        XCTAssertEqual(grokSection.providerLabel, "Grok")
        XCTAssertEqual(grokSection.windows.map { $0.window.id }, [grok.id])
        XCTAssertFalse(grokSection.isMissing)
        XCTAssertEqual(xaiSection.providerLabel, "xAI")
        XCTAssertTrue(xaiSection.isMissing)
        XCTAssertEqual(grok.window, "1w")
        XCTAssertEqual(grok.resetAt, "2026-09-17T00:00:00Z")
        XCTAssertNil(grok.absoluteLimit)
        XCTAssertNil(grok.absoluteRemaining)
    }

    // MARK: - The grok.com credits fallback

    private static let fallbackToken = "fixture-grok-credential-123456"

    /// A CLI-proxy answer with no percentage, so `readGrok` runs the grok.com
    /// fallback; `grokCom` answers that gRPC-web request.
    private func readGrokThroughFallback(
        _ grokCom: @escaping @Sendable () -> (Data, HTTPURLResponse)
    ) async throws -> LocalQuotaResult {
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeJSON(["token": Self.fallbackToken], to: home.appendingPathComponent(".grok/auth.json"))
        let reader = LocalQuotaReader(homeDirectory: home, now: { self.observedAt }, fetchJSON: { request in
            let host = request.url?.host ?? ""
            let path = request.url?.path ?? ""
            if host == "grok.com" { return grokCom() }
            if host == "cli-chat-proxy.grok.com", path == "/v1/billing" {
                return Self.httpResponse(#"{"period":"weekly"}"#)
            }
            return Self.httpResponse("{}", status: 500)
        }, runAntigravity: { Data("{}".utf8) })
        return await reader.read()
    }

    /// `{1: {4: fixed32 used%}}`: a reply whose config carries only the usage percent.
    private static func creditsReply(usedPercent: Float) -> [UInt8] {
        var bits = usedPercent.bitPattern.littleEndian
        let percent: [UInt8] = [0x25] + withUnsafeBytes(of: &bits) { Array($0) }  // field 4, fixed32
        return [0x0A, UInt8(percent.count)] + percent  // field 1, length-delimited
    }

    /// An optional gRPC-web data frame, then a trailer frame.
    private static func grpcWebReply(payload: [UInt8], trailer: String) -> Data {
        let trailerBytes = Array(trailer.utf8)
        var bytes: [UInt8] = []
        if !payload.isEmpty { bytes += [0x00, 0, 0, 0, UInt8(payload.count)] + payload }
        bytes += [0x80, 0, 0, 0, UInt8(trailerBytes.count)] + trailerBytes
        return Data(bytes)
    }

    private static func grpcResponse(_ data: Data, status: Int = 200) -> (Data, HTTPURLResponse) {
        let url = URL(string: "https://grok.com/grok_api_v2.GrokBuildBilling/GetGrokCreditsConfig")!
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/grpc-web+proto"])!
        return (data, response)
    }

    func testTheCreditsFallbackFillsThePercentageTheProxyLeftOut() async throws {
        let reply = Self.grpcWebReply(payload: Self.creditsReply(usedPercent: 37.5), trailer: "grpc-status: 0\r\n")
        let result = try await readGrokThroughFallback { Self.grpcResponse(reply) }
        let grok = try XCTUnwrap(result.windows.first { $0.providerKey == "grok" })
        XCTAssertEqual(grok.remainingPercent, 62.5)
        XCTAssertFalse(grok.remainingUnknown)
        XCTAssertNil(result.issues["grok"])
    }

    /// gRPC status 16 is grok.com's documented answer to a bearer-only probe
    /// with no Web Key Exchange keypair.  The proxy just accepted the same
    /// token, so this is the ordinary miss and never a "sign in again".
    func testGrpcStatus16FromGrokComIsAFallbackMissNotARejectedToken() async throws {
        let reply = Self.grpcWebReply(payload: [], trailer: "grpc-status: 16\r\ngrpc-message: no-credentials\r\n")
        let result = try await readGrokThroughFallback { Self.grpcResponse(reply) }
        XCTAssertEqual(result.issues["grok"], "Grok returned no readable quota percentage.")
    }

    func testHTTP403FromGrokComIsAFallbackMissNotARejectedToken() async throws {
        let result = try await readGrokThroughFallback { Self.grpcResponse(Data(), status: 403) }
        XCTAssertEqual(result.issues["grok"], "Grok returned no readable quota percentage.")
    }

    /// Only an HTTP 401 is reported as a refusal: masked to first 8 and last
    /// 4, never the raw token, and without sending the owner to sign in.
    func testHTTP401FromGrokComIsReportedWithAMaskedPreview() async throws {
        let result = try await readGrokThroughFallback { Self.grpcResponse(Data(), status: 401) }
        let issue = try XCTUnwrap(result.issues["grok"])
        XCTAssertTrue(issue.contains("grok.com refused the credits fallback for GROK_TOKEN (fixture-…3456)"), issue)
        XCTAssertFalse(issue.contains(Self.fallbackToken))
        XCTAssertFalse(issue.lowercased().contains("sign in"))
    }

    func testClaudeSkipsNonCadenceRateLimitKeys() async throws {
        let root = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeJSON(["claudeAiOauth": ["accessToken": "claude-secret", "expiresAt": observedAt.addingTimeInterval(3600).timeIntervalSince1970]], to: root.appendingPathComponent(".claude/.credentials.json"))
        let reader = LocalQuotaReader(homeDirectory: root, now: { self.observedAt }, fetchJSON: { _ in
            Self.httpResponse(#"{"five_hour":{"utilization":10},"extra_usage":{"utilization":100},"opus":{"utilization":50}}"#)
        }, runAntigravity: { Data("{}".utf8) })

        let claude = await reader.read().windows.filter { $0.providerKey == "anthropic" }
        XCTAssertEqual(claude.count, 1)
        XCTAssertEqual(claude.first?.window, "5h")
        XCTAssertFalse(claude.contains { $0.id.contains("extra_usage") })
    }

    func testCodexPrimarySecondaryWithoutWindowSecondsKeepDistinctCadence() async throws {
        let root = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeJSON(["tokens": ["access_token": "codex-secret"]], to: root.appendingPathComponent(".codex/auth.json"))
        let reader = LocalQuotaReader(homeDirectory: root, now: { self.observedAt }, fetchJSON: { _ in
            Self.httpResponse(#"{"rate_limit":{"primary":{"used_percent":30},"secondary":{"used_percent":5}}}"#)
        }, runAntigravity: { Data("{}".utf8) })

        let codex = await reader.read().windows.filter { $0.providerKey == "openai" }
        XCTAssertEqual(codex.count, 2)
        XCTAssertEqual(codex.first { $0.id.contains("primary") }?.window, "5h")
        XCTAssertEqual(codex.first { $0.id.contains("secondary") }?.window, "168h")
        XCTAssertEqual(codex.first { $0.id.contains("primary") }?.label, "5-hour window")
        XCTAssertEqual(codex.first { $0.id.contains("secondary") }?.label, "7-day window")
    }

    func testCodexTokenlessUnknownSlotLabelsThroughTheVocabulary() async throws {
        let root = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeJSON(["tokens": ["access_token": "codex-secret"]], to: root.appendingPathComponent(".codex/auth.json"))
        let reader = LocalQuotaReader(homeDirectory: root, now: { self.observedAt }, fetchJSON: { _ in
            Self.httpResponse(#"{"rate_limit":{},"additional_rate_limits":[{"name":"gpt-4","used_percent":30}]}"#)
        }, runAntigravity: { Data("{}".utf8) })

        let codex = await reader.read().windows.filter { $0.providerKey == "openai" }
        XCTAssertEqual(codex.count, 1)
        // A tokenless slot with no cadence of its own must not reach the UI as
        // the raw model name "Gpt-4 window".
        XCTAssertEqual(codex.first?.label, "gpt-4 · Other limit window")
    }

    func testClaudeRateLimitKeySuffixIsPublishedAsTheModelFamily() async throws {
        let root = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeJSON(["claudeAiOauth": ["accessToken": "claude-secret", "subscriptionType": "max", "expiresAt": observedAt.addingTimeInterval(3600).timeIntervalSince1970]], to: root.appendingPathComponent(".claude/.credentials.json"))
        let reader = LocalQuotaReader(homeDirectory: root, now: { self.observedAt }, fetchJSON: { _ in
            Self.httpResponse(#"{"five_hour_opus":{"utilization":90},"seven_day":{"utilization":60}}"#)
        }, runAntigravity: { Data("{}".utf8) })

        let claude = await reader.read().windows.filter { $0.providerKey == "anthropic" }
        let opus = try XCTUnwrap(claude.first { $0.modelId == "opus" })
        // The suffix names a family, not one model id, so it is what a consumer
        // can route on when the window carries no exact model.
        XCTAssertEqual(opus.modelType, "opus")
        XCTAssertEqual(opus.window, "5h")
        // A key with no suffix covers the whole subscription; the family stays empty.
        XCTAssertNil(claude.first { $0.window == "7d" }?.modelType)
    }

    func testClaudeRateLimitKeyWithFableIsParsedAsSubModel() async throws {
        let root = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeJSON(["claudeAiOauth": ["accessToken": "claude-secret", "subscriptionType": "max", "expiresAt": observedAt.addingTimeInterval(3600).timeIntervalSince1970]], to: root.appendingPathComponent(".claude/.credentials.json"))
        let reader = LocalQuotaReader(homeDirectory: root, now: { self.observedAt }, fetchJSON: { _ in
            Self.httpResponse(#"{"five_hour":{"utilization":25},"seven_day":{"utilization":40},"seven_day_fable":{"utilization":100}}"#)
        }, runAntigravity: { Data("{}".utf8) })

        let claude = await reader.read().windows.filter { $0.providerKey == "anthropic" }
        XCTAssertEqual(claude.count, 3)
        let primary5h = try XCTUnwrap(claude.first { $0.id.hasSuffix(":five_hour") })
        XCTAssertEqual(primary5h.remainingPercent, 75)
        XCTAssertFalse(primary5h.isSubModelLimit)

        let primary7d = try XCTUnwrap(claude.first { $0.id.hasSuffix(":seven_day") })
        XCTAssertEqual(primary7d.remainingPercent, 60)
        XCTAssertFalse(primary7d.isSubModelLimit)

        let fable = try XCTUnwrap(claude.first { $0.modelId == "fable" })
        XCTAssertEqual(fable.id, "local-mac:anthropic:seven_day_fable")
        XCTAssertEqual(fable.modelType, "fable")
        XCTAssertEqual(fable.remainingPercent, 0)
        XCTAssertTrue(fable.isSubModelLimit)
    }

    func testClaudeLimitsArrayWithFableIsParsedAsSubModel() async throws {
        let root = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeJSON(["claudeAiOauth": ["accessToken": "claude-secret", "subscriptionType": "max", "expiresAt": observedAt.addingTimeInterval(3600).timeIntervalSince1970]], to: root.appendingPathComponent(".claude/.credentials.json"))
        let payload = """
        {
            "five_hour": {"utilization": 14.0, "resets_at": "2026-10-18T04:29:59Z"},
            "seven_day": {"utilization": 36.0, "resets_at": "2026-10-20T21:59:59Z"},
            "limits": [
                {"kind": "session", "group": "session", "percent": 14, "resets_at": "2026-10-18T04:29:59Z", "scope": null},
                {"kind": "weekly_all", "group": "weekly", "percent": 36, "resets_at": "2026-10-20T21:59:59Z", "scope": null},
                {"kind": "weekly_scoped", "group": "weekly", "percent": 0, "resets_at": "2026-10-20T22:00:00Z", "scope": {"model": {"id": null, "display_name": "Fable"}}}
            ]
        }
        """
        let reader = LocalQuotaReader(homeDirectory: root, now: { self.observedAt }, fetchJSON: { _ in
            Self.httpResponse(payload)
        }, runAntigravity: { Data("{}".utf8) })

        let claude = await reader.read().windows.filter { $0.providerKey == "anthropic" }
        XCTAssertEqual(claude.count, 3)
        let primary5h = try XCTUnwrap(claude.first { $0.id.hasSuffix(":five_hour") })
        XCTAssertEqual(primary5h.remainingPercent, 86)
        XCTAssertFalse(primary5h.isSubModelLimit)

        let primary7d = try XCTUnwrap(claude.first { $0.id.hasSuffix(":seven_day") })
        XCTAssertEqual(primary7d.remainingPercent, 64)
        XCTAssertFalse(primary7d.isSubModelLimit)

        let fable = try XCTUnwrap(claude.first { $0.modelId == "fable" })
        XCTAssertEqual(fable.id, "local-mac:anthropic:seven_day_fable")
        XCTAssertEqual(fable.modelType, "fable")
        XCTAssertEqual(fable.remainingPercent, 100)
        XCTAssertTrue(fable.isSubModelLimit)
    }

    func testClaudeAutomaticPlanNames() async throws {
        for (subscription, tier, expected) in [("max", "default_claude_max_20x", "Max 20x"), ("max", "default_claude_max_5x", "Max 5x"), ("max", "", "Max"), ("pro", "default_claude_pro", "Pro"), ("research_team", "default_special_internal", "Research Team")] {
            let home = try makeFixtureHome()
            defer { try? FileManager.default.removeItem(at: home) }
            try writeJSON(["claudeAiOauth": ["accessToken": "fixture", "subscriptionType": subscription, "rateLimitTier": tier, "expiresAt": 4_102_444_800_000]], to: home.appendingPathComponent(".claude/.credentials.json"))
            let reader = LocalQuotaReader(homeDirectory: home, fetchJSON: { request in
                if request.url?.path.hasSuffix("/profile") == true { return Self.httpResponse("{}", status: 500) }
                return Self.httpResponse(#"{"five_hour":{"utilization":20}}"#)
            }, runAntigravity: { Data("{}".utf8) }, readClaudeCredential: { .missing })
            let result = await reader.read()
            XCTAssertEqual(result.windows.first { $0.providerKey == "anthropic" }?.planName, expected)
            XCTAssertNil(result.issues["anthropic"])
        }
    }

    func testCodexAPIPlanPrecedenceAndNestedPools() async throws {
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeJSON(["plan_type": "stale", "tokens": ["access_token": "fixture"]], to: home.appendingPathComponent(".codex/auth.json"))
        for field in ["plan_type", "planType", "plan"] {
            let payload: [String: Any] = [field: "pro", "rate_limit": ["primary_window": ["used_percent": 10]],
                "additional_rate_limits": [["limit_name": "Spark", "metered_feature": "spark", "rate_limit": [
                    "primary_window": ["used_percent": 20, "limit_window_seconds": 3600],
                    "secondary_window": ["used_percent": 30, "limit_window_seconds": 604800]]]],
                "code_review_rate_limit": ["primary_window": ["used_percent": 40, "limit_window_seconds": 604800]]]
            let data = try JSONSerialization.data(withJSONObject: payload)
            let reader = LocalQuotaReader(homeDirectory: home, fetchJSON: { _ in
                (data, Self.httpResponse("{}").1)
            }, runAntigravity: { Data("{}".utf8) }, readClaudeCredential: { .missing })
            let windows = await reader.read().windows.filter { $0.providerKey == "openai" }
            XCTAssertEqual(windows.count, 4)
            XCTAssertEqual(Set(windows.map(\.id)).count, 4)
            XCTAssertTrue(windows.allSatisfy { $0.planName == "pro" })
            XCTAssertEqual(windows.first { $0.id == "local-mac:openai:primary" }?.remainingPercent, 90)
            XCTAssertEqual(windows.first { $0.modelId == "spark" && $0.window == "1h" }?.remainingPercent, 80)
            XCTAssertEqual(windows.first { $0.modelId == "code-review" }?.window, "1w")
        }
    }

    func testCodexPoolShapesKeepNamesCadencesAndStableIDs() async throws {
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeJSON(["tokens": ["access_token": "fixture"]], to: home.appendingPathComponent(".codex/auth.json"))
        let slots: [String: Any] = [
            "primary_window": ["used_percent": 20, "limit_window_seconds": 3600],
            "secondary_window": ["used_percent": 30, "limit_window_seconds": 604800]
        ]
        for shape in ["nested", "direct", "flat"] {
            var pool: [String: Any] = ["limit_name": "Spark", "metered_feature": "spark"]
            var review: [String: Any]
            if shape == "nested" {
                pool["rate_limit"] = slots
                review = ["rate_limit": slots]
            } else if shape == "direct" {
                pool.merge(slots) { _, value in value }
                review = slots
            } else {
                pool["used_percent"] = 20
                pool["limit_window_seconds"] = 3600
                review = ["used_percent": 100, "limit_window_seconds": 3600]
            }
            let payload: [String: Any] = [
                "rate_limit": ["primary_window": ["used_percent": 10]],
                "additional_rate_limits": [pool], "code_review_rate_limit": review
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            let reader = LocalQuotaReader(homeDirectory: home, fetchJSON: { _ in
                (data, Self.httpResponse("{}").1)
            }, runAntigravity: { Data("{}".utf8) }, readClaudeCredential: { .missing })
            let windows = await reader.read().windows.filter { $0.providerKey == "openai" }
            let suffix = shape == "flat" ? "" : ":primary"
            let spark = windows.first { $0.id == "local-mac:openai:additional:Spark:spark" + suffix }
            let codeReview = windows.first { $0.id == "local-mac:openai:code-review" + suffix }
            XCTAssertEqual(windows.count, shape == "flat" ? 3 : 5, shape)
            XCTAssertEqual(Set(windows.map(\.id)).count, windows.count, shape)
            XCTAssertEqual(spark?.remainingPercent, 80, shape)
            XCTAssertEqual(spark?.label, "Spark · Other limit window", shape)
            XCTAssertEqual(spark?.window, "1h", shape)
            XCTAssertEqual(codeReview?.label, "Code Review · Other limit window", shape)
            XCTAssertEqual(codeReview?.remainingPercent, shape == "flat" ? 0 : 80, shape)
            XCTAssertEqual(codeReview?.isSubModelLimit, true, shape)
            let section = QuotaPlatformSection(providerKey: "openai", providerLabel: "Codex", expected: true,
                                               windows: windows.map { QuotaWindowSnapshot(window: $0, now: Date()) })
            XCTAssertFalse(section.isAtCap, shape)
            XCTAssertEqual(windows.first { $0.id == "local-mac:openai:primary" }?.remainingPercent, 90, shape)
            if shape != "flat" {
                XCTAssertEqual(windows.first { $0.id == "local-mac:openai:additional:Spark:spark:secondary" }?.label,
                               "Spark · 7-day window", shape)
                XCTAssertEqual(windows.first { $0.id == "local-mac:openai:code-review:secondary" }?.window, "1w", shape)
            }
        }
    }

    func testCodexPoolWithEmptyWindowSlotFallsBackToFlatReading() async throws {
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeJSON(["tokens": ["access_token": "fixture"]], to: home.appendingPathComponent(".codex/auth.json"))
        let nestedFlat: [String: Any] = [
            "primary_window": NSNull(),
            "used_percent": 40,
            "limit_window_seconds": 3600
        ]
        let pools: [[String: Any]] = [
            ["limit_name": "Spark", "metered_feature": "spark",
             "primary_window": NSNull(), "used_percent": 40, "limit_window_seconds": 3600],
            ["limit_name": "Spark", "metered_feature": "spark", "rate_limit": nestedFlat]
        ]
        for pool in pools {
            let payload: [String: Any] = ["additional_rate_limits": [pool]]
            let data = try JSONSerialization.data(withJSONObject: payload)
            let reader = LocalQuotaReader(homeDirectory: home, fetchJSON: { _ in
                (data, Self.httpResponse("{}").1)
            }, runAntigravity: { Data("{}".utf8) }, readClaudeCredential: { .missing })

            let windows = await reader.read().windows.filter { $0.providerKey == "openai" }
            let spark = try XCTUnwrap(windows.first { $0.modelId == "spark" })
            XCTAssertEqual(windows.count, 1)
            XCTAssertEqual(spark.remainingPercent, 60)
            XCTAssertEqual(spark.window, "1h")
            XCTAssertTrue(spark.isSubModelLimit)
        }
    }

    func testCodexMissingAPIPlanIgnoresStaleAuthPlan() async throws {
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeJSON(["plan_type": "stale", "tokens": ["access_token": "fixture"]],
                      to: home.appendingPathComponent(".codex/auth.json"))
        let reader = LocalQuotaReader(homeDirectory: home, fetchJSON: { _ in
            Self.httpResponse(#"{"rate_limit":{"primary_window":{"used_percent":20}}}"#)
        }, runAntigravity: { Data("{}".utf8) }, readClaudeCredential: { .missing })
        let result = await reader.read()
        let window = try XCTUnwrap(result.windows.first { $0.providerKey == "openai" })
        XCTAssertNil(window.planName)
        XCTAssertEqual(window.remainingPercent, 80)
    }

    func testClaudeProfileDeadlineDoesNotWaitForUncooperativeTransport() async throws {
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeJSON(["claudeAiOauth": ["accessToken": "fixture", "subscriptionType": "max", "expiresAt": 4_102_444_800_000]],
                      to: home.appendingPathComponent(".claude/.credentials.json"))
        let suspension = ClaudeProfileSuspension()
        let profileStarted = expectation(description: "profile started")
        let profileFinished = expectation(description: "late profile finished")
        let readFinished = expectation(description: "quota read finished before profile release")
        let reader = LocalQuotaReader(homeDirectory: home, fetchJSON: { request in
            if request.url?.path.hasSuffix("/profile") == true {
                XCTAssertEqual(request.timeoutInterval, 1)
                profileStarted.fulfill()
                await suspension.wait()
                profileFinished.fulfill()
                return Self.httpResponse(#"{"account":{"email":"late@example.test"}}"#)
            }
            return Self.httpResponse(#"{"five_hour":{"utilization":20},"extra_usage":{"is_enabled":true}}"#)
        }, runAntigravity: { Data("{}".utf8) }, readClaudeCredential: { .missing }, claudeProfileTimeout: 0.02)
        let task = Task {
            let result = await reader.read()
            readFinished.fulfill()
            return result
        }
        await fulfillment(of: [profileStarted, readFinished], timeout: 1)
        await suspension.release()
        let result = await task.value
        await fulfillment(of: [profileFinished], timeout: 1)
        let window = try XCTUnwrap(result.windows.first { $0.providerKey == "anthropic" })
        XCTAssertEqual(window.remainingPercent, 80)
        XCTAssertEqual(window.usageDetails?.extraUsageEnabled, true)
        XCTAssertNil(window.usageDetails?.accountEmail)
        XCTAssertNil(result.issues["anthropic"])
    }

    func testClaudeProfileRejectionNeverRenewsOrDiscardsQuota() async throws {
        let home = try makeFixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeJSON(["claudeAiOauth": ["accessToken": "fixture", "refreshToken": "fixture-refresh", "expiresAt": 4_102_444_800_000]],
                      to: home.appendingPathComponent(".claude/.credentials.json"))
        for status in [401, 403] {
            let reader = LocalQuotaReader(homeDirectory: home, fetchJSON: { request in
                if request.url?.path.hasSuffix("/profile") == true { return Self.httpResponse("{}", status: status) }
                return Self.httpResponse(#"{"five_hour":{"utilization":20},"extra_usage":{"is_enabled":false}}"#)
            }, runAntigravity: { Data("{}".utf8) }, readClaudeCredential: { .missing }, renewClaudeLogin: {
                XCTFail("optional profile rejection must never renew the login")
            })
            let result = await reader.read()
            let window = try XCTUnwrap(result.windows.first { $0.providerKey == "anthropic" })
            XCTAssertEqual(window.remainingPercent, 80)
            XCTAssertEqual(window.usageDetails?.extraUsageEnabled, false)
            XCTAssertNil(result.issues["anthropic"])
            XCTAssertFalse(result.consentNeeded.contains("anthropic"))
        }
    }

    private func writeJSON(_ object: Any, to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try data.write(to: url, options: .atomic)
    }

    private static func httpResponse(_ text: String, status: Int = 200) -> (Data, HTTPURLResponse) {
        let url = URL(string: "https://fixture.invalid/quota")!
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        return (Data(text.utf8), response)
    }
}

/// Intentionally ignores cancellation until the test releases the transport.
private actor ClaudeProfileSuspension {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    func wait() async {
        guard !released else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

/// A one-way flag standing in for "Claude Code has rewritten its own login".
/// The reader's renewal closure and its credential closure both touch it, and
/// they run on different tasks, so it needs a lock rather than a bare `var`.
private final class ClaudeRenewalGate: @unchecked Sendable {
    private let lock = NSLock()
    private var renewed = false

    var hasRenewed: Bool {
        get { lock.lock(); defer { lock.unlock() }; return renewed }
        set { lock.lock(); renewed = newValue; lock.unlock() }
    }
}
