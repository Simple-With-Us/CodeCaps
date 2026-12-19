import Foundation
import os

/// The result of the local, read-only quota probes.
///
/// `issues` is deliberately a provider-keyed, user-safe map.  Credential
/// contents, account identifiers, response bodies, and underlying errors never
/// leave this type.
public struct LocalQuotaResult: Equatable, Sendable {
    public let windows: [QuotaWindow]
    public let issues: [String: String]
    /// Provider keys whose credential exists on this Mac but is unreadable
    /// until the owner allows this build once.  Kept apart from `issues`
    /// because it is the difference between "sign in" — which the owner
    /// cannot act on when they already have — and a button they can press.
    public let consentNeeded: Set<String>

    public init(windows: [QuotaWindow] = [],
                issues: [String: String] = [:],
                consentNeeded: Set<String> = []) {
        self.windows = windows
        self.issues = issues
        self.consentNeeded = consentNeeded
    }
}

/// Reads the quota sources that the vendor CLIs already use on this Mac.
///
/// The default instance has no configurable credential search path: it reads
/// only the four documented CLI files below and the single Antigravity helper
/// path.  Network requests use an ephemeral session and refuse redirects.
public struct LocalQuotaReader: Sendable {
    public static let providerKeys = ["anthropic", "openai", "grok", "minimax", "google-antigravity"]

    private let homeDirectory: URL
    private let now: @Sendable () -> Date
    private let fetchJSON: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let runAntigravity: @Sendable () async throws -> Data
    private let readClaudeCredential: @Sendable () async -> ClaudeCredentialAccess
    private let renewClaudeLogin: @Sendable (ClaudeCredentialRenewer.RotationObserver?) async -> Void

    // This receipt belongs only to the task that performed the direct renewal.
    private actor VerifiedKeychainRotation {
        private(set) var accessToken: String?
        func record(_ token: String) { accessToken = token }
    }
    private let renewalThrottle: ClaudeRenewalThrottle
    private let antigravityCoordinator: AntigravityRunCoordinator
    private let claudeKeychainTimeout: TimeInterval
    private let claudeProfileTimeout: TimeInterval

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.jays.agent-bar.mac",
                                    category: "claude-quota-read")
    private static let maxCredentialBytes = 1_048_576
    private static let maxResponseBytes = 1_048_576
    private static let maxProcessOutputBytes = 262_144
    private static let requestTimeout: TimeInterval = 15
    private static let processTimeout: TimeInterval = 30
    private static let claudeRenewTimeout: TimeInterval = 45
    /// A stored login inside its last hour is renewed before the read that
    /// found it, not after it expires — see the proactive block in
    /// `readClaude()`.
    private static let claudeProactiveRenewalMargin: TimeInterval = 60 * 60

    /// `homeDirectory`, `now`, and the transport/process closures are
    /// injectable solely for offline tests.  Production uses the current home
    /// directory, a real clock, and the bounded transports below.
    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: @escaping @Sendable () -> Date = { Date() },
        fetchJSON: (@Sendable (URLRequest) async throws -> (Data, HTTPURLResponse))? = nil,
        runAntigravity: (@Sendable () async throws -> Data)? = nil,
        readClaudeCredential: (@Sendable () async -> ClaudeCredentialAccess)? = nil,
        renewClaudeLogin: (@Sendable () async -> Void)? = nil,
        renewalThrottle: ClaudeRenewalThrottle = .shared,
        antigravityCoordinator: AntigravityRunCoordinator? = nil,
        claudeKeychainTimeout: TimeInterval = ClaudeCredentialSource.boundedAccessTimeout,
        claudeProfileTimeout: TimeInterval = 1
    ) {
        self.homeDirectory = homeDirectory.standardizedFileURL
        self.now = now
        self.fetchJSON = fetchJSON ?? Self.makeFetcher()
        self.runAntigravity = runAntigravity ?? Self.makeAntigravityRunner(homeDirectory: self.homeDirectory)
        if let readClaudeCredential { self.readClaudeCredential = readClaudeCredential }
        else if self.homeDirectory == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL {
            self.readClaudeCredential = { await ClaudeCredentialSource.access() }
        } else { self.readClaudeCredential = { .missing } }
        if let renewClaudeLogin { self.renewClaudeLogin = { _ in await renewClaudeLogin() } }
        else if self.homeDirectory == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL {
            self.renewClaudeLogin = Self.makeClaudeRenewer(homeDirectory: self.homeDirectory)
        } else { self.renewClaudeLogin = { _ in } }
        self.renewalThrottle = renewalThrottle
        // An injected runner belongs to an offline test, which must never see
        // process-wide state; production shares one coordinator so concurrent
        // refreshes cannot overlap two CLI invocations.
        self.antigravityCoordinator = antigravityCoordinator
            ?? (runAntigravity == nil ? .shared : AntigravityRunCoordinator(minimumInterval: 0))
        self.claudeKeychainTimeout = claudeKeychainTimeout
        self.claudeProfileTimeout = claudeProfileTimeout.isFinite ? min(1, max(0.001, claudeProfileTimeout)) : 1
    }

    /// Reads all configured local sources concurrently.  This method never
    /// posts telemetry, and it renews exactly one credential: Claude Code's.
    /// When the saved login is expired but renewable, the renewal runs the
    /// OAuth refresh grant itself and writes the refreshed record back to
    /// the store it came from (see `ClaudeCredentialRenewer`); when that
    /// cannot run, it asks Claude Code to recover its own login instead.
    /// A login inside its last hour is renewed the same way before the
    /// read, so the store almost never holds an expired token.
    /// The Antigravity handoff runs
    /// only the npm `antigravity-usage` reader backed by its own saved login - a
    /// silent HTTPS token refresh - and never a sign-in-capable CLI; without that
    /// login the provider reports a consent need instead of spawning anything.
    public func read() async -> LocalQuotaResult {
        await withTaskGroup(of: ProviderRead.self, returning: LocalQuotaResult.self) { group in
            for provider in Provider.allCases {
                group.addTask { await self.read(provider: provider) }
            }

            var windows: [QuotaWindow] = []
            var issues: [String: String] = [:]
            var consentNeeded: Set<String> = []
            for await result in group {
                windows.append(contentsOf: result.windows)
                if let issue = result.issue { issues[result.provider.key] = issue }
                if result.needsConsent { consentNeeded.insert(result.provider.key) }
            }
            windows.sort { ($0.providerKey ?? $0.provider, $0.id) < ($1.providerKey ?? $1.provider, $1.id) }
            return LocalQuotaResult(windows: windows, issues: issues, consentNeeded: consentNeeded)
        }
    }

    private func read(provider: Provider) async -> ProviderRead {
        do {
            switch provider {
            case .claude: return try await readClaude()
            case .codex: return try await readCodex()
            case .grok: return try await readGrok()
            case .minimax: return try await readMiniMax()
            case .antigravity: return try await readAntigravity()
            }
        } catch let error as LocalReaderError {
            return ProviderRead(provider: provider, windows: [], issue: error.message)
        } catch is CancellationError {
            return ProviderRead(provider: provider, windows: [], issue: "Quota refresh was cancelled.")
        } catch {
            return ProviderRead(provider: provider, windows: [], issue: "Quota source is unavailable.")
        }
    }

    private func readClaude() async throws -> ProviderRead {
        let provider = Provider.claude
        var file = (try? readJSONObject(relativePath: ".claude/.credentials.json")) ?? [:]
        var candidate = ClaudeOAuthParser.validOAuth(in: file, now: now())
        // CC-262: log which record shape each store carried, value-free,
        // so a shape mismatch is never mistaken for a signed-out user.
        Self.log.notice("claude credential record shape (file): \(ClaudeOAuthParser.recordShape(in: file).rawValue, privacy: .public)")
        // The Keychain is consulted only when Claude Code's own file has no
        // usable credential, so a fresh file never costs a Keychain call.
        var access = ClaudeCredentialAccess.missing
        var renewable = false
        if candidate == nil {
            access = await ClaudeCredentialSource.boundedAccess(timeout: claudeKeychainTimeout) { await readClaudeCredential() }
            var keychainRoot = credentialRoot(access)
            candidate = ClaudeOAuthParser.validOAuth(in: keychainRoot, now: now())
            Self.log.notice("claude credential record shape (keychain): \(ClaudeOAuthParser.recordShape(in: keychainRoot).rawValue, privacy: .public)")
            renewable = ClaudeOAuthParser.isRenewable(in: file, now: now())
                || ClaudeOAuthParser.isRenewable(in: keychainRoot, now: now())
            // A failed credential read does not prove Claude Code is signed out.
            // Renew the saved login — the direct grant first, Claude Code's
            // own quota-only command when the grant cannot run — even when
            // CodeCaps cannot see a refresh token, then reread the result.
            // The existing throttle bounds repeated attempts and shares a run.
            try Task.checkCancellation()
            if candidate == nil {
                let renewed = await renewalThrottle.perform(now: now(), action: { await renewClaudeLogin(nil) })
                if renewed {
                    ClaudeCredentialSource.invalidateRememberedCredentialFreshness()
                    file = (try? readJSONObject(relativePath: ".claude/.credentials.json")) ?? [:]
                    access = await ClaudeCredentialSource.boundedAccess(timeout: claudeKeychainTimeout) { await readClaudeCredential() }
                    keychainRoot = credentialRoot(access)
                    candidate = ClaudeOAuthParser.validOAuth(in: file, now: now())
                        ?? ClaudeOAuthParser.validOAuth(in: keychainRoot, now: now())
                    renewable = ClaudeOAuthParser.isRenewable(in: file, now: now())
                        || ClaudeOAuthParser.isRenewable(in: keychainRoot, now: now())
                    // Nothing usable after the renewal:  let the next tick try
                    // again soon instead of waiting out the full interval.
                    if candidate == nil { renewalThrottle.noteFailure(now: now()) }
                }
            }
        }
        guard var oauth = candidate, var token = firstString(oauth, ["accessToken", "access_token"]) else {
            let state = ClaudeLoginState.resolve(hasUsableCredential: false, access: access, renewable: renewable)
            return ProviderRead(provider: provider, windows: [], issue: state.issue,
                                needsConsent: state.needsConsent)
        }

        // Proactive renewal:  a login that is still valid but inside its
        // last hour is renewed now, while the old access token still works,
        // instead of after it expires.  The grant itself is unchanged —
        // the renewer stays the only fleet code that performs one, and it
        // re-reads the store fresh and writes back to the store the login
        // came from; only the timing moves.  After a grant the stored
        // expiry jumps hours ahead, so this gate cannot fire again within
        // the same token's life, and the shared throttle bounds retries
        // when a grant fails.  The point is that the store almost never
        // holds an expired token:  every other reader of this login (the
        // usage collector, a fresh Claude Code start, the remote-control
        // daemon on its capped restart) loads a live token instead of
        // finding an expired one it might be tempted to grant from.
        if ClaudeOAuthParser.renewalDue(in: oauth, now: now(), within: Self.claudeProactiveRenewalMargin) {
            let renewed = await renewalThrottle.perform(now: now(), action: { await renewClaudeLogin(nil) })
            if renewed {
                ClaudeCredentialSource.invalidateRememberedCredentialFreshness()
                let renewedFile = (try? readJSONObject(relativePath: ".claude/.credentials.json")) ?? [:]
                let renewedAccess = await ClaudeCredentialSource.boundedAccess(timeout: claudeKeychainTimeout) { await readClaudeCredential() }
                let renewedRoot = credentialRoot(renewedAccess)
                if let fresh = ClaudeOAuthParser.validOAuth(in: renewedFile, now: now())
                    ?? ClaudeOAuthParser.validOAuth(in: renewedRoot, now: now()),
                   let freshToken = firstString(fresh, ["accessToken", "access_token"]),
                   freshToken != token {
                    oauth = fresh
                    token = freshToken
                    file = renewedFile
                    access = renewedAccess
                }
            }
        }

        // Capture the selected store before the rejected file token can expire.
        let selectedFromFile = firstString(ClaudeOAuthParser.validOAuth(in: file, now: now()) ?? [:],
                                           ["accessToken", "access_token"]) == token
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        let payload: [String: Any]
        do {
            payload = try await requestJSON(request)
        } catch LocalReaderError.reauth {
            // A usage 401 or 403 is never the generic "sign in again" sentence.
            // Invalidate remembered bytes and renew the login — the direct
            // grant first, Claude Code's own run as fallback — without
            // requiring CodeCaps to see a refresh token first.
            // A rejected readable token is not a Keychain consent failure.
            ClaudeCredentialSource.invalidateRememberedCredentialFreshness()
            var recoveryFile = file
            var recoveryAccess = access
            try Task.checkCancellation()
            let fileGrant = selectedFromFile ? firstString(oauth, ["refreshToken", "refresh_token"]) : nil
            let rotation = VerifiedKeychainRotation()
            let renewed = await renewalThrottle.perform(now: now(), action: {
                await renewClaudeLogin { store, previousGrant, data in
                    guard case .keychain = store, let fileGrant, previousGrant == fileGrant,
                          let root = ClaudeOAuthParser.parse(data),
                          let verified = ClaudeOAuthParser.validOAuth(in: root, now: now()),
                          let accessToken = verified["accessToken"] as? String ?? verified["access_token"] as? String
                    else { return }
                    await rotation.record(accessToken)
                }
            })
            if renewed { ClaudeCredentialSource.invalidateRememberedCredentialFreshness() }
            // The throttle limits renewal, not use of an already available
            // credential for the same account. Reread the stores only once.
            recoveryFile = (try? readJSONObject(relativePath: ".claude/.credentials.json")) ?? [:]
            recoveryAccess = await ClaudeCredentialSource.boundedAccess(timeout: claudeKeychainTimeout) {
                await readClaudeCredential()
            }
            let updatedFile = ClaudeOAuthParser.validOAuth(in: recoveryFile, now: now()).flatMap {
                firstString($0, ["accessToken", "access_token"]) == token ? nil : $0
            }
            let verifiedKeychainToken = await rotation.accessToken
            let updatedKeychain = ClaudeOAuthParser.validOAuth(in: credentialRoot(recoveryAccess), now: now()).flatMap {
                candidate -> [String: Any]? in
                guard firstString(candidate, ["accessToken", "access_token"]) != token else { return nil }
                guard selectedFromFile else { return candidate }
                // When the rejected login came from a file, do not silently
                // switch to a different user's Keychain quota. An explicit
                // account identity (or the same stored refresh grant) must match.
                let accountKeys = ["accountUuid", "accountUUID", "account_uuid", "accountId", "account_id"]
                if let account = firstString(oauth, accountKeys),
                   let alternateAccount = firstString(candidate, accountKeys) {
                    return account == alternateAccount ? candidate : nil
                }
                let grantKeys = ["refreshToken", "refresh_token"]
                if let verifiedKeychainToken,
                   verifiedKeychainToken == firstString(candidate, ["accessToken", "access_token"]) {
                    return candidate
                }
                guard let grant = firstString(oauth, grantKeys),
                      grant == firstString(candidate, grantKeys) else { return nil }
                return candidate
            }
            if let refreshedOAuth = updatedFile ?? updatedKeychain,
               let refreshedToken = firstString(refreshedOAuth, ["accessToken", "access_token"]) {
                var retryRequest = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
                retryRequest.httpMethod = "GET"
                retryRequest.setValue("Bearer \(refreshedToken)", forHTTPHeaderField: "Authorization")
                retryRequest.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
                if let retryPayload = try? await requestJSON(retryRequest) {
                    let retryDetails = await claudeUsageDetails(payload: retryPayload, usageRequest: retryRequest)
                    let retryWindows = parseClaude(retryPayload, planType: claudePlanName(refreshedOAuth), observedAt: now()).map { value in
                        var value = value
                        value.usageDetails = retryDetails
                        return value
                    }
                    if !retryWindows.isEmpty {
                        return ProviderRead(provider: provider, windows: retryWindows, issue: nil)
                    }
                }
            }
            let recoveryRoot = credentialRoot(recoveryAccess)
            let readableLogin = ClaudeOAuthParser.validOAuth(in: recoveryFile, now: now()) != nil
                || ClaudeOAuthParser.validOAuth(in: recoveryRoot, now: now()) != nil
            // The rejected token was not replaced by anything the renewal
            // verified, so let the next tick try again soon instead of
            // waiting out the full interval.
            if renewed, await rotation.accessToken == nil { renewalThrottle.noteFailure(now: now()) }
            let state = ClaudeLoginState.resolve(
                hasUsableCredential: false,
                access: readableLogin ? .missing : recoveryAccess,
                renewable: ClaudeOAuthParser.canRenewAfterUsageRejection(in: recoveryFile, now: now())
                    || ClaudeOAuthParser.canRenewAfterUsageRejection(in: recoveryRoot, now: now()))
            return ProviderRead(provider: provider, windows: [], issue: state.issue,
                                needsConsent: state.needsConsent)
        }
        let details = await claudeUsageDetails(payload: payload, usageRequest: request)
        let windows = parseClaude(payload, planType: claudePlanName(oauth), observedAt: now()).map { value in
            var value = value
            value.usageDetails = details
            return value
        }
        guard !windows.isEmpty else {
            return ProviderRead(provider: provider, windows: [unknownWindow(provider: provider, label: "Claude quota", observedAt: now())], issue: "Claude returned no readable quota windows.")
        }
        return ProviderRead(provider: provider, windows: windows, issue: nil)
    }

    private func claudeUsageDetails(payload: [String: Any], usageRequest: URLRequest) async -> ProviderUsageDetails {
        var profileRequest = usageRequest
        profileRequest.url = URL(string: "https://api.anthropic.com/api/oauth/profile")!
        profileRequest.timeoutInterval = 1
        let request = profileRequest
        let fallback = ProviderUsageDetails.claude(payload: payload, profile: [:])
        // A transport may ignore cancellation, so a task-group race would
        // still wait for it.  Resume independently and ignore late results.
        return await withCheckedContinuation { continuation in
            let gate = ClaudeProfileCompletion(continuation)
            let task = Task.detached {
                let profile = (try? await self.requestJSON(request)) ?? [:]
                guard !profile.isEmpty else {
                    gate.finish(fallback)
                    return
                }
                var details = fallback
                details.accountEmail = ProviderUsageDetails.claude(payload: [:], profile: profile).accountEmail
                    ?? fallback.accountEmail
                gate.finish(details)
            }
            gate.install(task)
            DispatchQueue.global().asyncAfter(deadline: .now() + claudeProfileTimeout) {
                gate.finish(fallback)
            }
        }
    }

    /// The decoded Keychain record, or an empty dictionary when it is absent,
    /// unreadable, or oversized.
    private func credentialRoot(_ access: ClaudeCredentialAccess) -> [String: Any] {
        guard let data = access.data, data.count <= Self.maxCredentialBytes else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func readCodex() async throws -> ProviderRead {
        let provider = Provider.codex
        guard let root = try readJSONObject(relativePath: ".codex/auth.json") else {
            return ProviderRead(provider: provider, windows: [], issue: "Codex is not signed in locally.")
        }
        let tokens = record(root["tokens"])
        guard let token = firstString(tokens, ["access_token", "accessToken"]) else {
            return ProviderRead(provider: provider, windows: [], issue: "Codex is not signed in locally.")
        }

        var request = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/wham/usage")!)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("codex-cli", forHTTPHeaderField: "User-Agent")
        if let accountID = firstString(tokens, ["account_id", "accountId"]) { request.setValue(accountID, forHTTPHeaderField: "chatgpt-account-id") }
        let payload = try await requestJSON(request)
        let accountID = firstString(tokens, ["account_id", "accountId"]).flatMap { $0.utf8.count <= 256 ? $0 : nil }
        let windows = parseCodex(payload, planType: firstString(payload, ["plan_type", "planType", "plan"]),
                                 accountKey: accountID, observedAt: now()).map { value in
            var value = value
            value.usageDetails = .codex(payload: payload, tokens: tokens)
            return value
        }
        guard !windows.isEmpty else {
            return ProviderRead(provider: provider, windows: [unknownWindow(provider: provider, label: "Codex quota", observedAt: now())], issue: "Codex returned no readable quota windows.")
        }
        return ProviderRead(provider: provider, windows: windows, issue: nil)
    }

    private func readGrok() async throws -> ProviderRead {
        let provider = Provider.grok
        guard let root = try readJSONObject(relativePath: ".grok/auth.json") else {
            return ProviderRead(provider: provider, windows: [], issue: "Grok is not signed in locally.")
        }
        // Try every plausible flat and nested key path against the root
        // first.  `firstString` walks dotted paths, so this list covers the
        // shapes where Grok stores under a `tokens` or `auth` sub-dict.
        let tokenKeys = [
            "key", "access_token", "accessToken", "token", "api_key", "apiKey",
            "tokens.key", "tokens.access_token", "tokens.accessToken",
            "tokens.token", "tokens.api_key", "tokens.apiKey",
            "auth.key", "auth.access_token", "auth.accessToken",
            "auth.token", "auth.api_key", "auth.apiKey",
        ]
        var token = firstString(root, tokenKeys)
        // Fall back to the single-key unwrap.  Grok also stores credentials
        // keyed by an endpoint URL (`{"https://api.x.ai": {"key": "..."}}`),
        // which is not reachable through the dotted-key list above because
        // the host name is data, not a known constant.  The unwrap only fires
        // when there is exactly one top-level key whose value is a dict, so
        // it cannot accidentally pick a wrong sub-dict when the file has
        // multiple sections.
        if token == nil {
            let profiles = root.values.compactMap { $0 as? [String: Any] }
            if root.count == 1, profiles.count == 1 {
                token = firstString(profiles[0], tokenKeys)
            }
        }
        guard let token else {
            return ProviderRead(provider: provider, windows: [], issue: "Grok is not signed in locally.")
        }
        let expiryKeys = ["expires_at", "expiresAt",
                          "tokens.expires_at", "tokens.expiresAt",
                          "auth.expires_at", "auth.expiresAt"]
        var expiry = firstTimestamp(root, expiryKeys)
        if expiry == nil {
            let profiles = root.values.compactMap { $0 as? [String: Any] }
            if root.count == 1, profiles.count == 1 {
                expiry = firstTimestamp(profiles[0], expiryKeys)
            }
        }
        if let expiry, let date = parseDate(expiry), date <= now() {
            return ProviderRead(provider: provider, windows: [], issue: "Grok needs you to sign in again.")
        }
        var request = URLRequest(url: URL(string: "https://cli-chat-proxy.grok.com/v1/billing?format=credits")!)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("xai-grok-cli", forHTTPHeaderField: "x-xai-token-auth")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let payload = try await requestJSON(request)
        var windows = parseGrok(payload, observedAt: now())
        // Two best-effort enrichments, neither on the critical path, so they
        // are issued together instead of one after the other: run serially
        // they added up to eight seconds to every Grok refresh, and each was
        // paid for even when it had nothing to contribute.
        //
        //  - `/v1/settings` names the tier (`SuperGrok Heavy` vs `SuperGrok`),
        //    so it is only worth a request when a window has no plan name.
        //  - the grok.com gRPC fallback fills a percentage the proxy answer
        //    did not publish, so with no window at all there is nothing to
        //    fill and the request is skipped entirely.
        let needsTier = windows.contains { $0.planName == nil }
        let needsCredits = !windows.isEmpty && windows.first?.remainingPercent == nil
        async let tierRequest = grokSettingsTier(token: token, onlyIf: needsTier)
        async let creditsRequest = grokGrpcReading(token: token, onlyIf: needsCredits)
        let (tier, credits) = await (tierRequest, creditsRequest)
        if let tier {
            windows = windows.map { window in
                var window = window
                if window.planName == nil { window.planName = tier }
                return window
            }
        }
        var fallbackRefused = false
        switch credits {
        case .refused:
            // grok.com answered HTTP 401 to the credits fallback.  That is
            // reported; it is never folded into the "no readable percentage"
            // miss below.
            fallbackRefused = true
        case .unavailable:
            break
        case .reading(let grpc):
            // The proxy's period bounds stay authoritative; the fallback only
            // supplies the percentage the proxy did not publish, so a window
            // that already carries one is never a target.  The credits pool
            // is matched on its exact id, never on a suffix, so an unrelated
            // `…:legacy:subscription` window cannot stand in for it.
            let poolID = "local-mac:\(provider.key):subscription"
            let target = windows.firstIndex(where: { $0.id == poolID && $0.remainingPercent == nil })
                ?? windows.firstIndex(where: { $0.remainingPercent == nil })
            if let index = target {
                var window = windows[index]
                window.remainingPercent = 100 - grpc.usedPercent
                window.remainingUnknown = false
                if window.resetAt == nil, let end = grpc.periodEnd {
                    window.resetAt = Self.isoString(end)
                }
                if window.periodStart == nil, let start = grpc.periodStart {
                    window.periodStart = Self.isoString(start)
                }
                // This window was normalized when it was still percentage-less,
                // so `status`, `isExhausted`, `skip` and `skipReason` still
                // describe the empty value.  Re-derive them from the number
                // just filled in, or a pool the fallback alone could read
                // publishes as "unknown" and is never drawn as spent.
                windows[index] = window.normalizedForExport()
            }
        }
        // The CLI proxy accepted this same token moments ago (a refusal there
        // throws `.reauth` before the fallback runs), so a grok.com refusal is
        // about that endpoint, not proof the sign-in is bad: the message
        // names the refusal and does not send the owner to sign in again.
        let issue = fallbackRefused
            ? "Grok returned no readable quota percentage; grok.com refused the credits fallback for GROK_TOKEN (\(Self.maskedTokenPreview(token)))."
            : (windows.contains(where: \.hasReading) ? nil : "Grok returned no readable quota percentage.")
        return ProviderRead(provider: provider, windows: windows, issue: issue)
    }

    /// First 8 / last 4 of a credential, for a rejection message: enough to
    /// tell two sign-ins apart on one Mac, never enough to replay.  A value
    /// too short to mask safely is reported as a fixed label, never echoed.
    private static func maskedTokenPreview(_ token: String) -> String {
        guard token.count > 16 else { return "(hidden)" }
        return "\(token.prefix(8))…\(token.suffix(4))"
    }

    /// `subscription_tier_display` from the CLI-proxy settings endpoint.  Skipped
    /// outright when every window already carries a plan name: there is
    /// nothing for the tier to name, and the request costs up to two seconds.
    private func grokSettingsTier(token: String, onlyIf: Bool = true) async -> String? {
        guard onlyIf else { return nil }
        var request = URLRequest(url: URL(string: "https://cli-chat-proxy.grok.com/v1/settings")!)
        request.httpMethod = "GET"
        request.timeoutInterval = 2
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("xai-grok-cli", forHTTPHeaderField: "x-xai-token-auth")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let payload = try? await requestJSON(request) else { return nil }
        let tier = firstString(payload, ["subscription_tier_display", "subscriptionTierDisplay"])
        return tier?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? tier : nil
    }

    /// What the grok.com gRPC-web credits fallback produced.  `refused` is the
    /// one outcome that is not a fallback miss: grok.com answered HTTP 401,
    /// which is a different fact from absent credits data, so it has its own
    /// case and is reported instead of being silently skipped.  It names that
    /// endpoint's answer, not a verdict on the sign-in (see `readGrok`).
    private enum GrokGrpcOutcome {
        case reading(GrokGrpcCredits.Reading)
        case refused
        case unavailable
    }

    /// The grok.com gRPC-web credits fallback (see `GrokGrpcCredits`).
    private func grokGrpcReading(token: String, onlyIf: Bool = true) async -> GrokGrpcOutcome {
        // No window at all, or one that already carries a percentage, leaves
        // this fallback with nothing to fill — so no request is made and the
        // six-second budget is not spent on an answer nobody would use.
        guard onlyIf else { return .unavailable }
        var request = URLRequest(url: URL(string: "https://grok.com/grok_api_v2.GrokBuildBilling/GetGrokCreditsConfig")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 6
        request.httpBody = GrokGrpcCredits.requestFrame
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/grpc-web+proto", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Grpc-Web")
        guard let (data, response) = try? await fetchJSON(request) else { return .unavailable }
        // Only an HTTP 401 is a refused credential.  A 403, and gRPC status
        // 16 (`UNAUTHENTICATED`), are what grok.com answers a bearer-only
        // probe that carries no browser-held Web Key Exchange keypair, which
        // this probe never sends (see `GrokGrpcCredits`): that is a capability
        // miss on a token that still works, so it stays a plain miss and the
        // fallback stays best-effort.
        if response.statusCode == 401 { return .refused }
        guard (200..<300).contains(response.statusCode) else { return .unavailable }
        if GrokGrpcCredits.isUnauthenticated(data) { return .unavailable }
        guard let reading = GrokGrpcCredits.parse(data, now: now()) else { return .unavailable }
        return .reading(reading)
    }

    private static func isoString(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    private func readMiniMax() async throws -> ProviderRead {
        let provider = Provider.minimax
        guard let root = try readJSONObject(relativePath: ".mmx/config.json") else {
            return ProviderRead(provider: provider, windows: [], issue: "MiniMax is not signed in locally.")
        }
        guard let token = firstString(root, ["api_key", "apiKey", "key", "token", "auth.api_key", "auth.apiKey"]) else {
            return ProviderRead(provider: provider, windows: [], issue: "MiniMax is not signed in locally.")
        }
        var lastError: LocalReaderError = .unavailable
        for endpoint in ["https://api.minimax.io/v1/api/openplatform/coding_plan/remains", "https://api.minimaxi.com/v1/api/openplatform/coding_plan/remains"] {
            var request = URLRequest(url: URL(string: endpoint)!)
            request.httpMethod = "GET"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            do {
                let payload = try await requestJSON(request)
                let windows = parseMiniMax(payload, observedAt: now())
                guard !windows.isEmpty else {
                    return ProviderRead(provider: provider, windows: [unknownWindow(provider: provider, label: "MiniMax quota", observedAt: now())], issue: "MiniMax returned no readable quota windows.")
                }
                return ProviderRead(provider: provider, windows: windows, issue: nil)
            } catch let error as LocalReaderError {
                lastError = error
            }
        }
        throw lastError
    }

    private func readAntigravity() async throws -> ProviderRead {
        let provider = Provider.antigravity
        let outcome = await antigravityCoordinator.perform(
            now: now(),
            operation: { try await self.runAntigravity() },
            isCacheable: { data in
                // Never let malformed or window-free output become the cached
                // good fetch: it would mask recovery for the whole interval.
                guard data.count <= Self.maxProcessOutputBytes,
                      let object = try? JSONSerialization.jsonObject(with: data) else { return false }
                return !parseAntigravity(object, observedAt: Date()).isEmpty
            })
        let data: Data
        let observedAt: Date
        switch outcome {
        case .fetched(let fetched, let at), .cached(let fetched, let at):
            data = fetched
            observedAt = at
        case .failed(let error):
            if error is CancellationError { throw CancellationError() }
            if let failure = error as? LocalReaderError, failure == .interactiveSignInRequired {
                return ProviderRead(provider: provider, windows: [unknownWindow(provider: provider, label: "Antigravity quota", observedAt: now())], issue: failure.message, needsConsent: true)
            }
            return ProviderRead(provider: provider, windows: [unknownWindow(provider: provider, label: "Antigravity quota", observedAt: now())], issue: "Antigravity quota output was unavailable.")
        }
        guard data.count <= Self.maxProcessOutputBytes,
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return ProviderRead(provider: provider, windows: [unknownWindow(provider: provider, label: "Antigravity quota", observedAt: observedAt)], issue: "Antigravity quota output was unavailable.")
        }
        let windows = parseAntigravity(object, observedAt: observedAt)
        guard !windows.isEmpty else {
            return ProviderRead(provider: provider, windows: [unknownWindow(provider: provider, label: "Antigravity quota", observedAt: observedAt)], issue: "Antigravity returned no readable quota windows.")
        }
        return ProviderRead(provider: provider, windows: windows, issue: nil)
    }

    private func readJSONObject(relativePath: String) throws -> [String: Any]? {
        let url = homeDirectory.appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            data = try handle.read(upToCount: Self.maxCredentialBytes + 1) ?? Data()
        }
        catch { throw LocalReaderError.unavailable }
        guard data.count <= Self.maxCredentialBytes else { throw LocalReaderError.unavailable }
        guard let object = try? JSONSerialization.jsonObject(with: data), let root = object as? [String: Any] else { throw LocalReaderError.malformed }
        return root
    }

    private func requestJSON(_ request: URLRequest) async throws -> [String: Any] {
        do {
            let (data, response) = try await fetchJSON(request)
            guard (200..<300).contains(response.statusCode) else {
                if response.statusCode == 401 || response.statusCode == 403 { throw LocalReaderError.reauth }
                throw LocalReaderError.unavailable
            }
            guard data.count <= Self.maxResponseBytes,
                  let object = try? JSONSerialization.jsonObject(with: data),
                  let root = object as? [String: Any] else { throw LocalReaderError.malformed }
            return root
        } catch let error as LocalReaderError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw LocalReaderError.unavailable }
    }
}

private enum Provider: String, CaseIterable, Sendable {
    case claude, codex, grok, minimax, antigravity
    var key: String {
        switch self { case .claude: return "anthropic"; case .codex: return "openai"; case .grok: return "grok"; case .minimax: return "minimax"; case .antigravity: return "google-antigravity" }
    }
    var label: String {
        switch self { case .claude: return "Claude Code"; case .codex: return "Codex"; case .grok: return "Grok"; case .minimax: return "MiniMax"; case .antigravity: return "Antigravity" }
    }
    var via: String? { self == .antigravity ? "antigravity" : nil }
}

private struct ProviderRead: Sendable {
    let provider: Provider
    let windows: [QuotaWindow]
    let issue: String?
    /// True when the provider's data needs a user sign-in step CodeCaps will
    /// not perform in the background: a Claude Code login this build has not
    /// been allowed to read, or an Antigravity install whose one-time
    /// `antigravity-usage login` (or Antigravity sign-in) is still pending.
    var needsConsent: Bool = false
}

private enum LocalReaderError: Error {
    case unavailable, malformed, reauth, interactiveSignInRequired
    var message: String {
        switch self { case .unavailable: return "Quota source is unavailable."; case .malformed: return "Quota response was unavailable."; case .reauth: return "This account needs you to sign in again."; case .interactiveSignInRequired: return "Antigravity needs a one-time sign-in that CodeCaps will not start for you. Run `antigravity-usage login --no-browser` in a terminal (it prints a link instead of opening a browser; add `--manual` if you prefer to paste the redirect back), and its quota returns on the next refresh. Signing in to the Antigravity app itself uses a different credential and does not satisfy this reader." }
    }
}

private func record(_ value: Any?) -> [String: Any] { value as? [String: Any] ?? [:] }

private func firstString(_ root: [String: Any], _ keys: [String]) -> String? {
    for key in keys {
        var value: Any? = root
        for part in key.split(separator: ".") { value = record(value)[String(part)] }
        if let string = value as? String,
           !string.contains("\r"), !string.contains("\n"),
           !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return string.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
    return nil
}

private func firstNumber(_ root: [String: Any], _ keys: [String]) -> Double? {
    for key in keys {
        let value = root[key]
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite { return number.doubleValue }
        if let string = value as? String, let number = Double(string), number.isFinite { return number }
    }
    return nil
}

private func validTimestamp(_ value: Any?) -> String? {
    if let string = value as? String, parseDate(string) != nil { return string }
    if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite {
        let seconds = number.doubleValue > 10_000_000_000 ? number.doubleValue / 1000 : number.doubleValue
        return isoFormatter.string(from: Date(timeIntervalSince1970: seconds))
    }
    return nil
}

private func parseDate(_ value: String) -> Date? {
    ISO8601DateFormatter().date(from: value) ?? {
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return formatter.date(from: value)
    }()
}

private let isoFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return formatter
}()

private func percentage(_ value: Double?) -> Double? {
    guard let value, value.isFinite else { return nil }
    return min(100, max(0, value))
}

private func windowToken(seconds: Double?) -> String? {
    guard let seconds, seconds.isFinite, seconds >= 1, seconds <= 31_536_000 else { return nil }
    let rounded = Int(seconds.rounded())
    if rounded % 604800 == 0 { return "\(rounded / 604800)w" }
    if rounded % 86400 == 0 { return "\(rounded / 86400)d" }
    if rounded % 3600 == 0 { return "\(rounded / 3600)h" }
    return nil
}

/// A single winner resumes the reader without waiting for a cancelled transport.
private final class ClaudeProfileCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ProviderUsageDetails, Never>?
    private var task: Task<Void, Never>?

    init(_ continuation: CheckedContinuation<ProviderUsageDetails, Never>) {
        self.continuation = continuation
    }

    func install(_ task: Task<Void, Never>) {
        lock.lock()
        if continuation == nil {
            lock.unlock()
            task.cancel()
        } else {
            self.task = task
            lock.unlock()
        }
    }

    func finish(_ details: ProviderUsageDetails) {
        lock.lock()
        guard let continuation else { lock.unlock(); return }
        self.continuation = nil
        let task = self.task
        self.task = nil
        lock.unlock()
        task?.cancel()
        continuation.resume(returning: details)
    }
}

private func window(
    provider: Provider,
    id: String,
    label: String,
    remaining: Double?,
    resetAt: String?,
    windowToken: String?,
    modelId: String? = nil,
    modelType: String? = nil,
    absoluteRemaining: Double? = nil,
    absoluteLimit: Double? = nil,
    quotaUnit: String? = nil,
    planName: String? = nil,
    periodStart: String? = nil,
    accountKey: String? = nil,
    observedAt: Date
) -> QuotaWindow {
    let bounded = percentage(remaining)
    return QuotaWindow(
        id: "local-mac:\(provider.key):\(id)", provider: provider.label,
        providerKey: provider.key, providerLabel: provider.label, via: provider.via,
        sourceApp: "local-mac", modelId: modelId, modelType: modelType, label: label,
        remainingPercent: bounded, absoluteRemaining: absoluteRemaining, absoluteLimit: absoluteLimit,
        quotaUnit: quotaUnit, planName: planName,
        resetAt: resetAt, window: windowToken,
        occurredAt: isoFormatter.string(from: observedAt), source: provider.label,
        periodStart: periodStart, accountKey: accountKey
    ).normalizedForExport()
}

private func unknownWindow(provider: Provider, label: String, observedAt: Date) -> QuotaWindow {
    window(provider: provider, id: "unknown", label: label, remaining: nil, resetAt: nil, windowToken: nil, observedAt: observedAt)
}

/// Only a numeric multiplier is meaningful plan metadata; arbitrary tier suffixes are not.
private func claudePlanName(_ oauth: [String: Any]) -> String? {
    guard let subscription = firstString(oauth, ["subscriptionType", "subscription_type"]) else { return nil }
    let label = subscription.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").capitalized
    guard let tier = firstString(oauth, ["rateLimitTier", "rate_limit_tier"]),
          let suffix = tier.split(separator: "_").last,
          suffix.range(of: #"^[1-9][0-9]*x$"#, options: .regularExpression) != nil else { return label }
    return "\(label) \(suffix)"
}

private func parseClaude(_ root: [String: Any], planType: String?, observedAt: Date) -> [QuotaWindow] {
    let suffixes = ["opus", "sonnet", "haiku", "fable"]
    var result: [QuotaWindow] = []
    /// Whether the payload carried a five-hour window of its own.  A `limits`
    /// session entry with no reset, in a payload that had no five-hour window,
    /// is a leftover from an account whose five-hour window was removed (the
    /// Ultra shape):  it has no countdown to belong to, and it would
    /// otherwise show as a five-hour meter of 100% that never existed.
    var parsedTopLevelSession = false
    for (key, raw) in root {
        let value = record(raw)
        let utilization = firstNumber(value, ["utilization", "utilization_percent", "utilizationPercent", "used_percent", "usedPercent"])
        let direct = firstNumber(value, ["remaining_percent", "remainingPercent"])
        guard utilization != nil || direct != nil else { continue }
        var base = key
        var model: String?
        for suffix in suffixes {
            if key.hasSuffix("_\(suffix)") {
                model = suffix
                base = String(key.dropLast(suffix.count + 1))
                break
            } else if key.hasPrefix("\(suffix)_") {
                model = suffix
                base = String(key.dropFirst(suffix.count + 1))
                break
            }
        }
        let resetAt = firstTimestamp(value, ["resets_at", "resetsAt", "reset_at", "resetAt"])
        let resetDate = resetAt.flatMap(parseDate)
        let remaining = direct.map(percentage) ?? utilization.map { 100 - min(100, max(0, $0)) }
        guard let token = claudeToken(base) ?? claudeToken(key) else { continue }
        if model == nil, token == "5h" { parsedTopLevelSession = true }
        let cadence = QuotaWindowVocabulary.standardCadence(
            windowToken: token,
            label: key,
            resetAt: resetDate,
            periodStart: nil
        )
        let label = QuotaWindowVocabulary.windowLabel(
            windowToken: token,
            existingLabel: cadence,
            resetAt: resetDate,
            periodStart: nil
        )
        result.append(window(
            provider: .claude,
            id: key,
            label: label,
            remaining: remaining,
            resetAt: resetAt,
            windowToken: token,
            modelId: model,
            modelType: model,
            planName: planType,
            observedAt: observedAt
        ))
    }

    if let limitsArray = root["limits"] as? [[String: Any]] {
        for item in limitsArray {
            let utilization = firstNumber(item, ["percent", "utilization", "used_percent"])
            guard let utilization else { continue }
            let remaining = 100 - min(100, max(0, utilization))
            let resetAt = firstTimestamp(item, ["resets_at", "resetsAt", "reset_at", "resetAt"])
            let resetDate = resetAt.flatMap(parseDate)

            var modelSlug: String?
            if let scope = item["scope"] as? [String: Any],
               let model = scope["model"] as? [String: Any] {
                let name = (model["display_name"] as? String ?? model["id"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let name, !name.isEmpty {
                    modelSlug = name.lowercased()
                }
            }

            let kind = ((item["kind"] as? String) ?? "").lowercased()
            let group = ((item["group"] as? String) ?? kind).lowercased()
            let shortGroups: Set<String> = ["session", "five_hour", "5h"]
            let isShort = shortGroups.contains(group)
            // A session entry with no reset, in a payload that carried no
            // five-hour window of its own, is a leftover from an account
            // whose five-hour window was removed (the Ultra shape).  It has
            // no countdown to belong to, and it would otherwise show as a
            // five-hour meter of 100% that never existed.
            if isShort, resetAt == nil, !parsedTopLevelSession { continue }
            let token = isShort ? "5h" : "7d"
            let prefix = isShort ? "five_hour" : "seven_day"
            let key = modelSlug.map { "\(prefix)_\($0)" } ?? prefix

            // The modern `limits` entry wins over the legacy top-level bucket
            // it aliases:  every other implementation of this endpoint
            // prefers it, and the legacy bucket is what this reader used to
            // take, which is how a plan's real weekly figure could be read
            // from a vestigial alias instead.
            if let existing = result.firstIndex(where: { $0.id.hasSuffix(":\(key)") || $0.id == key }) {
                guard modelSlug == nil else { continue }
                result.remove(at: existing)
            }

            let cadence = QuotaWindowVocabulary.standardCadence(
                windowToken: token,
                label: key,
                resetAt: resetDate,
                periodStart: nil
            )
            let label = QuotaWindowVocabulary.windowLabel(
                windowToken: token,
                existingLabel: cadence,
                resetAt: resetDate,
                periodStart: nil
            )
            result.append(window(
                provider: .claude,
                id: key,
                label: label,
                remaining: remaining,
                resetAt: resetAt,
                windowToken: token,
                modelId: modelSlug,
                modelType: modelSlug,
                planName: planType,
                observedAt: observedAt
            ))
        }
    }

    return result.sorted { $0.id < $1.id }
}

private func fallbackCodexSlotToken(_ slot: String) -> String? {
    switch slot.lowercased() {
    case "primary": return "5h"
    case "secondary": return "168h"
    default: return nil
    }
}

private func claudeToken(_ value: String) -> String? {
    let parts = value.split(separator: "_"); guard parts.count >= 2 else { return nil }
    let units = ["hour": "h", "day": "d", "week": "w", "month": "mo"]
    let unit = String(parts[parts.count - 1]).replacingOccurrences(of: "s", with: "")
    guard let suffix = units[unit] else { return nil }
    let count = Int(parts[parts.count - 2]) ?? ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "seven": 7, "ten": 10, "twelve": 12, "fourteen": 14, "thirty": 30][String(parts[parts.count - 2])]
    return count.map { "\($0)\(suffix)" }
}

private func parseCodex(_ root: [String: Any], planType: String?, accountKey: String?, observedAt: Date) -> [QuotaWindow] {
    let limits = record(root["rate_limit"] ?? root["rateLimit"] ?? root["rate_limits"] ?? root["rateLimits"] ?? root["limits"])
    var result: [QuotaWindow] = []
    func append(_ slot: String, _ value: [String: Any], modelId: String? = nil, cadenceSlot: String? = nil, poolLabel: String? = nil) {
        let used = firstNumber(value, ["used_percent", "usedPercent", "utilization", "percent_used"])
        let direct = firstNumber(value, ["remaining_percent", "remainingPercent"])
        guard used != nil || direct != nil else { return }
        let token = windowToken(seconds: firstNumber(value, ["limit_window_seconds", "limitWindowSeconds", "window_seconds"])) ?? firstNumber(value, ["window_minutes", "windowMinutes"]).flatMap { windowToken(seconds: $0 * 60) }
        let reset = firstTimestamp(value, ["resets_at", "resetsAt", "reset_at", "resetAt"]) ?? firstNumber(value, ["reset_after_seconds", "resetAfterSeconds", "resets_in_seconds"]).flatMap { seconds in seconds >= 0 && seconds.isFinite && seconds <= 31_536_000 ? isoFormatter.string(from: observedAt.addingTimeInterval(seconds)) : nil }
        let remaining = direct.map(percentage) ?? used.map { 100 - min(100, max(0, $0)) }
        let resetDate = reset.flatMap(parseDate)
        let resolvedToken = token ?? fallbackCodexSlotToken(cadenceSlot ?? slot)
        let isAdditional = slot.lowercased().contains("additional")
            || (modelId?.lowercased().contains("additional") == true)
        let label = if let poolLabel {
            poolLabel + " · " + QuotaWindowVocabulary.windowLabel(windowToken: resolvedToken, existingLabel: cadenceSlot ?? slot, resetAt: resetDate, periodStart: nil)
        } else if isAdditional {
            QuotaWindowVocabulary.windowLabel(windowToken: resolvedToken, existingLabel: QuotaWindowVocabulary.otherLimit, resetAt: resetDate, periodStart: nil)
        } else if let resolvedToken {
            QuotaWindowVocabulary.windowLabel(windowToken: resolvedToken, existingLabel: slot, resetAt: resetDate, periodStart: nil)
        } else {
            QuotaWindowVocabulary.windowLabel(windowToken: nil, existingLabel: slot, resetAt: resetDate, periodStart: nil)
        }
        result.append(window(
            provider: .codex,
            id: slot,
            label: label,
            remaining: remaining,
            resetAt: reset,
            windowToken: resolvedToken,
            modelId: modelId,
            planName: planType,
            accountKey: accountKey,
            observedAt: observedAt
        ))
    }
    for (slot, names) in [("primary", ["primary_window", "primaryWindow", "primary"]), ("secondary", ["secondary_window", "secondaryWindow", "secondary"])] {
        var raw: Any?
        for name in names where limits[name] != nil { raw = limits[name]; break }
        let value = record(raw)
        guard !value.isEmpty else { continue }
        append(slot, value)
    }
    let additional = limits["additional_rate_limits"] ?? limits["additionalRateLimits"] ?? root["additional_rate_limits"] ?? root["additionalRateLimits"]
    func appendPool(_ entry: [String: Any], identity: String, label: String, modelId: String?) {
        let nested = record(entry["rate_limit"] ?? entry["rateLimit"])
        let pool = nested.isEmpty ? entry : nested
        let initialWindowCount = result.count
        for (slot, keys) in [("primary", ["primary_window", "primaryWindow", "primary"]), ("secondary", ["secondary_window", "secondaryWindow", "secondary"])] {
            for key in keys where pool[key] != nil {
                append("\(identity):\(slot)", record(pool[key]), modelId: modelId, cadenceSlot: slot, poolLabel: label)
                break
            }
        }
        if result.count == initialWindowCount {
            append(identity, pool, modelId: modelId, poolLabel: label)
        }
        if result.count == initialWindowCount, !nested.isEmpty {
            append(identity, entry, modelId: modelId, poolLabel: label)
        }
    }
    if let records = additional as? [[String: Any]] {
        var occurrences: [String: Int] = [:]
        for (index, entry) in records.enumerated() {
            let name = firstString(entry, ["limit_name", "limitName", "name", "id", "model", "model_id", "modelId"]) ?? "additional-\(index + 1)"
            let model = firstString(entry, ["metered_feature", "meteredFeature", "model", "model_id", "modelId"])
            let base = "additional:\(name):\(model ?? "")"
            let occurrence = occurrences[base, default: 0] + 1
            occurrences[base] = occurrence
            let identity = occurrence == 1 ? base : "\(base):\(occurrence)"
            appendPool(entry, identity: identity, label: name, modelId: model)
        }
    } else if let records = additional as? [String: Any] {
        for (name, raw) in records.sorted(by: { $0.key < $1.key }) {
            appendPool(record(raw), identity: "additional:\(name)", label: name, modelId: name)
        }
    }
    let review = record(root["code_review_rate_limit"] ?? root["codeReviewRateLimit"] ?? limits["code_review_rate_limit"])
    if !review.isEmpty {
        appendPool(review, identity: "code-review", label: "Code Review", modelId: "code-review")
    }
    return result
}

private func parseGrok(_ root: [String: Any], observedAt: Date) -> [QuotaWindow] {
    let config = record(root["config"])
    if let used = firstNumber(config, ["creditUsagePercent"]) {
        let period = record(config["currentPeriod"])
        let reset = firstTimestamp(period, ["end"]) ?? firstTimestamp(config, ["billingPeriodEnd"])
        let start = firstTimestamp(period, ["start"]) ?? firstTimestamp(config, ["billingPeriodStart"])
        let cadence: String? = if let start, let reset, let startDate = parseDate(start), let endDate = parseDate(reset) {
            windowToken(seconds: endDate.timeIntervalSince(startDate))
        } else { nil }
        // On-demand caps and prepaid balances are separate from this subscription.
        return [window(provider: .grok, id: "subscription", label: cadence.map { "\($0) window" } ?? "Subscription window",
                       remaining: 100 - used, resetAt: reset, windowToken: cadence, periodStart: start, observedAt: observedAt)]
    }
    let nested = record(root["credits"] ?? root["usage"] ?? root["billing"] ?? root["data"])
    var merged = nested; for (key, value) in root { merged[key] = value }
    let remainingDirect = firstNumber(merged, ["remainingPercent", "remaining_percent", "percentageRemaining", "percentage_remaining"])
    let usedDirect = firstNumber(merged, ["usedPercent", "used_percent", "percentage", "percentageUsed", "percentage_used", "utilization"])
    let usedCount = firstNumber(nested, ["used", "used_credits", "usedCredits"]) ?? firstNumber(root, ["used", "used_credits", "usedCredits"])
    let limit = firstNumber(nested, ["limit", "total", "quota", "limit_credits"]) ?? firstNumber(root, ["limit", "total", "quota", "limit_credits"])
    let remainingCount = firstNumber(merged, ["remaining", "remaining_credits"])
    let used = usedDirect ?? (usedCount.flatMap { u in limit.map { l in l > 0 ? u / l * 100 : nil } } ?? nil)
    let remaining = remainingDirect ?? used.map { 100 - $0 } ?? (remainingCount.flatMap { r in limit.map { l in l > 0 ? r / l * 100 : nil } } ?? nil)
    let seconds = firstNumber(merged, ["limit_window_seconds", "limitWindowSeconds", "window_seconds"])
    let token = windowToken(seconds: seconds) ?? firstString(merged, ["window", "period", "interval", "cadence"])
    let absoluteRemaining = remainingCount ?? (limit.flatMap { l in usedCount.map { l - $0 } })
    return [window(provider: .grok, id: token ?? "quota", label: token.map { "\($0) window" } ?? "Quota window", remaining: remaining, resetAt: firstTimestamp(merged, ["resetAt", "reset_at", "nextResetAt", "next_reset_at", "resets_at", "resetsAt", "renewal_date", "period_end"]), windowToken: token, absoluteRemaining: absoluteRemaining, absoluteLimit: limit, quotaUnit: limit == nil ? nil : "credits", planName: firstString(merged, ["tier", "plan", "plan_type", "planType", "subscription"]), observedAt: observedAt)]
}

/// Test seam for the MiniMax payload parser, which is otherwise file-private.
/// The window-length contract is asserted from `MiniMaxWindowTests`.
public enum MiniMaxWindowProbe {
    public static func parse(_ root: [String: Any], observedAt: Date) -> [QuotaWindow] {
        parseMiniMax(root, observedAt: observedAt)
    }
}

private func parseMiniMax(_ root: [String: Any], observedAt: Date) -> [QuotaWindow] {
    let status = firstNumber(record(root["base_resp"] ?? root["baseResp"]), ["status_code", "statusCode"])
    if status != nil && status != 0 { return [] }
    let payload = record(root["data"])
    let rows = (root["model_remains"] ?? root["modelRemains"] ?? payload["model_remains"] ?? payload["modelRemains"]) as? [[String: Any]] ?? []
    let planName = firstString(root, ["plan", "plan_type", "planType", "subscription", "subscription_type"])
        ?? firstString(payload, ["plan", "plan_type", "planType", "subscription", "subscription_type", "plan_name", "planName"])
    let millisReset: (Double?) -> String? = { millis in
        guard let millis, millis.isFinite, millis >= 0, millis <= 31_536_000_000 else { return nil }
        let date = observedAt.addingTimeInterval(millis / 1000)
        return date.timeIntervalSince1970.isFinite ? isoFormatter.string(from: date) : nil
    }
    let countRemaining: ([String: Any], [String], [String]) -> (remaining: Double, limit: Double)? = { row, remainingKeys, limitKeys in
        guard let remaining = firstNumber(row, remainingKeys), remaining >= 0,
              let limit = firstNumber(row, limitKeys), limit > 0 else { return nil }
        return (remaining, limit)
    }
    let percentageRemaining: ([String: Any], [String]) -> Double? = { row, keys in
        guard let value = firstNumber(row, keys) else { return nil }
        return percentage(value)
    }
    var result: [QuotaWindow] = []
    for row in rows {
        let model = firstString(row, ["model_name", "modelName", "model"]) ?? "model"
        let intervalPercent = percentageRemaining(row, ["current_interval_remaining_percent", "currentIntervalRemainingPercent"])
        let weeklyPercent = percentageRemaining(row, ["current_weekly_remaining_percent", "currentWeeklyRemainingPercent"])
        let intervalCounts = countRemaining(
            row,
            ["current_interval_remaining_count", "currentIntervalRemainingCount", "current_interval_remains_count", "currentIntervalRemainsCount", "current_interval_usage_count", "currentIntervalUsageCount", "usage_count"],
            ["current_interval_total_count", "currentIntervalTotalCount", "total_count"]
        )
        let weeklyCounts = countRemaining(
            row,
            ["current_weekly_remaining_count", "currentWeeklyRemainingCount", "current_weekly_remains_count", "currentWeeklyRemainsCount", "current_weekly_usage_count", "currentWeeklyUsageCount"],
            ["current_weekly_total_count", "currentWeeklyTotalCount"]
        )

        let intervalReset = firstTimestamp(row, ["current_interval_end_time", "currentIntervalEndTime", "interval_end_time", "intervalEndTime", "end_time", "endTime", "reset_time", "resetAt"])
            ?? millisReset(firstNumber(row, ["remains_time", "remainsTime"]))
        let weeklyReset = firstTimestamp(row, ["current_weekly_end_time", "currentWeeklyEndTime", "weekly_end_time", "weeklyEndTime", "weekly_reset_time", "weeklyResetTime", "weekly_reset_at", "weeklyResetAt"])
            ?? millisReset(firstNumber(row, ["weekly_remains_time", "weeklyRemainsTime"]))
        let intervalStart = firstTimestamp(row, ["current_interval_start_time", "currentIntervalStartTime", "start_time", "startTime"])
        let weeklyStart = firstTimestamp(row, ["current_weekly_start_time", "currentWeeklyStartTime", "weekly_start_time", "weeklyStartTime"])
        // The vendor's interval window is 5 hours.  It is NOT derived from the
        // start/end timestamps: MiniMax reports a rolling interval whose
        // boundaries drift, and measuring it produced a "4h" token that then
        // reached the UI as "4h window" in the Glance row, the menu bar and
        // reset notifications.  Nothing in the payload declares 4 hours.
        let isVideoRow = model.lowercased().contains("video") || model.lowercased().contains("hailuo")
        let videoIntervalSeconds: TimeInterval? = {
            guard let start = intervalStart.flatMap(parseDate), let end = intervalReset.flatMap(parseDate) else { return nil }
            return end.timeIntervalSince(start)
        }()
        let intervalToken: String? = isVideoRow
            ? (windowToken(seconds: videoIntervalSeconds) ?? "1d")
            : "5h"
        let weeklyToken: String? = if let weeklyStart, let weeklyReset, let start = parseDate(weeklyStart), let end = parseDate(weeklyReset) {
            windowToken(seconds: end.timeIntervalSince(start))
        } else {
            "weekly"
        }

        let intervalRemaining = intervalPercent ?? intervalCounts.map { $0.remaining / $0.limit * 100 }
        let weeklyRemaining = weeklyPercent ?? weeklyCounts.map { $0.remaining / $0.limit * 100 }

        let isGeneral = model.lowercased() == "general" || model.lowercased() == "coding_plan"
        let isVideo = model.lowercased().contains("video") || model.lowercased().contains("hailuo")
        let intervalLabel: String
        let weeklyLabel: String
        if isGeneral {
            intervalLabel = "5-hour window"
            weeklyLabel = (weeklyToken == "1w" || weeklyToken == "weekly") ? "weekly window" : (weeklyToken.map { "\($0) window" } ?? "weekly window")
        } else if isVideo {
            intervalLabel = "Video"
            weeklyLabel = "Video (weekly window)"
        } else {
            intervalLabel = intervalToken.map { "\(model) (\($0) window)" } ?? "\(model) (interval window)"
            weeklyLabel = weeklyToken.map { "\(model) (\($0) window)" } ?? "\(model) (weekly window)"
        }

        if isVideo {
            // MiniMax coding plan has the 5h and 1w quotas.  Video is supplementary and discrete
            // (e.g. 5/5 left per day).  The extraneous weekly video window (35/35) is omitted.
            if intervalPercent != nil || intervalCounts != nil || intervalReset != nil {
                let remaining = intervalCounts?.remaining ?? 5
                let limit = intervalCounts?.limit ?? 5
                result.append(window(provider: .minimax, id: "\(model):interval", label: intervalLabel, remaining: intervalRemaining ?? 100, resetAt: intervalReset, windowToken: intervalToken ?? "1d", modelId: model, absoluteRemaining: remaining, absoluteLimit: limit, quotaUnit: "videos", planName: planName, periodStart: intervalStart, observedAt: observedAt))
            }
            continue
        }

        if intervalPercent != nil || intervalCounts != nil || intervalReset != nil {
            result.append(window(provider: .minimax, id: "\(model):interval", label: intervalLabel, remaining: intervalRemaining, resetAt: intervalReset, windowToken: intervalToken, modelId: model, absoluteRemaining: intervalCounts?.remaining, absoluteLimit: intervalCounts?.limit, quotaUnit: intervalCounts == nil ? nil : "requests", planName: planName, periodStart: intervalStart, observedAt: observedAt))
        }
        if weeklyPercent != nil || weeklyCounts != nil || weeklyReset != nil {
            result.append(window(provider: .minimax, id: "\(model):weekly", label: weeklyLabel, remaining: weeklyRemaining, resetAt: weeklyReset, windowToken: weeklyToken, modelId: model, absoluteRemaining: weeklyCounts?.remaining, absoluteLimit: weeklyCounts?.limit, quotaUnit: weeklyCounts == nil ? nil : "requests", planName: planName, periodStart: weeklyStart, observedAt: observedAt))
        }
        if intervalPercent == nil, intervalCounts == nil, intervalReset == nil, weeklyPercent == nil, weeklyCounts == nil, weeklyReset == nil {
            result.append(window(provider: .minimax, id: "\(model):unknown", label: model, remaining: nil, resetAt: nil, windowToken: nil, modelId: model, planName: planName, observedAt: observedAt))
        }
    }
    return result
}

private func parseAntigravity(_ object: Any, observedAt: Date) -> [QuotaWindow] {
    let root = object as? [String: Any]
    let entries = (root?["models"] ?? root?["quotas"] ?? root?["records"] ?? object) as? [[String: Any]] ?? []
    var result: [QuotaWindow] = []
    for entry in entries {
        guard let model = firstString(entry, ["modelId", "model", "id", "name"]) else { continue }
        let fraction = firstNumber(entry, ["remainingPercentage", "remaining_percentage"])
        let remaining = entry["isExhausted"] as? Bool == true ? 0 : fraction.map { min(1, max(0, $0)) * 100 } ?? 0
        let reset = firstTimestamp(entry, ["resetTime", "reset_time", "resetsAt"])
        let token = firstString(entry, ["window", "period"])
        result.append(window(provider: .antigravity, id: model, label: firstString(entry, ["label", "name"]) ?? model, remaining: remaining, resetAt: reset, windowToken: token, modelId: model, observedAt: observedAt))
    }
    return result
}

private func firstTimestamp(_ root: [String: Any], _ keys: [String]) -> String? {
    for key in keys where root[key] != nil { if let timestamp = validTimestamp(root[key]) { return timestamp } }
    return nil
}

private extension LocalQuotaReader {
    static func makeFetcher() -> @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse) {
        return { request in
            do {
                return try await BoundedHTTPFetch.data(for: request, timeout: requestTimeout, maxBytes: maxResponseBytes)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw LocalReaderError.unavailable
            }
        }
    }

    /// Renews Claude Code's expired login.  The direct OAuth refresh grant
    /// runs first (`ClaudeCredentialRenewer`): it is the renewal Claude Code
    /// itself performs, and unlike a Claude Code run it needs no session to
    /// start.  The Claude Code run below remains as the fallback for the
    /// cases the grant cannot cover — no refresh token readable, a refused
    /// grant, no network — where asking Claude Code to recover its own
    /// login is still better than reporting idle.
    static func makeClaudeRenewer(homeDirectory: URL) -> @Sendable (ClaudeCredentialRenewer.RotationObserver?) async -> Void {
        let direct = ClaudeCredentialRenewer.live(homeDirectory: homeDirectory)
        let claudeCodeRun = makeClaudeCodeRenewalRun(homeDirectory: homeDirectory)
        return { observer in
            if await direct.refresh(observeRotation: observer) { return }
            await claudeCodeRun()
        }
    }

    /// Asks Claude Code to renew its own expired login.  `/usage` costs no
    /// model tokens and no quota, but starting a session makes Claude Code
    /// refresh and rewrite its own saved login.  Output is discarded unread,
    /// and a missing binary or any failure quietly does nothing.
    static func makeClaudeCodeRenewalRun(homeDirectory: URL) -> @Sendable () async -> Void {
        let candidates = [
            homeDirectory.appendingPathComponent(".local/bin/claude").path,
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
        ]
        return {
            guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return }
            _ = try? await BoundedQuotaProcess().run(
                path: path,
                arguments: ["-p", "--settings", "{\"disableAllHooks\":true}", "--strict-mcp-config",
                            "--no-session-persistence", "--output-format", "json", "/usage"],
                home: homeDirectory, timeout: claudeRenewTimeout, maxBytes: maxProcessOutputBytes)
        }
    }

}

extension LocalQuotaReader {
    /// Reads only the head of a candidate `antigravity-usage` executable to
    /// decide what spawning it can do.  The retired CC-234 bridge forwards to
    /// the `agy` CLI, which drops into an interactive sign-in - opening the
    /// default browser - when two invocations overlap or its saved login is
    /// rejected, and a background quota poll has nowhere to put that flow.
    /// The npm `antigravity-usage` reader's quota subcommand only prints and
    /// exits non-zero in those states (verified against v0.2.9), so it is the
    /// only kind a background refresh may run.
    ///
    /// Marker text alone is not trusted: a hand-written wrapper can copy a
    /// node shebang and the package name.  A reader candidate must also
    /// resolve (following symlinks) into a directory named `antigravity-usage`
    /// - the npm global package layout - so a stray script or wrapper named
    /// `antigravity-usage` in a bin directory is treated as sign-in-capable
    /// and skipped, as is anything else unrecognized.
    static func antigravityCLIKind(at path: String) -> AntigravityCLIKind {
        guard let handle = FileHandle(forReadingAtPath: path) else { return .unknown }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 16_384),
              let text = String(data: head, encoding: .utf8) else { return .unknown }
        if text.contains("CC-234 quota bridge") { return .agyBridge }
        // The literal package name in the head is only a hint: a bundled
        // target (for example dist/index.js) may never repeat it, and genuine
        // npm installs must still classify.  What proves the reader is a node
        // script whose symlink-resolved path lives inside a directory named
        // `antigravity-usage` - the npm global package layout.
        guard text.hasPrefix("#!/usr/bin/env node") else { return .unknown }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return resolved.dropLast().contains("antigravity-usage") ? .npmReader : .unknown
    }

    static func makeAntigravityRunner(
        homeDirectory: URL,
        spawn: (@Sendable (String, [String], URL) async throws -> Data)? = nil
    ) -> @Sendable () async throws -> Data {
        let candidates = [
            homeDirectory.appendingPathComponent(".local/bin/antigravity-usage").path,
            "/opt/homebrew/bin/antigravity-usage",
            "/usr/local/bin/antigravity-usage",
        ]
        // The npm reader's own login store, resolved the way the installed
        // package (v0.2.9) resolves it: the active account's token file,
        // then the legacy file.  A modern sign-in writes the PER-ACCOUNT file
        // and never the legacy one, so asking only about the legacy path made
        // CodeCaps call a signed-in reader signed out on every tick — the
        // owner was told to sign in again minutes after signing in, and the
        // Antigravity rows read "unavailable" (owner, 2026-11-30).
        return {
            var foundCLI = false
            for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
                foundCLI = true
                guard Self.antigravityCLIKind(at: path) == .npmReader else { continue }
                // The npm reader refreshes its own saved tokens silently over
                // HTTPS.  Without that saved login the only remaining paths
                // reach an interactive sign-in, so stop before spawning.
                guard AntigravityCredentialStore.state(homeDirectory: homeDirectory).permitsReading else {
                    throw LocalReaderError.interactiveSignInRequired
                }
                if let spawn { return try await spawn(path, ["quota", "--json", "--refresh"], homeDirectory) }
                return try await BoundedQuotaProcess().run(
                    path: path, arguments: ["quota", "--json", "--refresh"], home: homeDirectory,
                    timeout: processTimeout, maxBytes: maxProcessOutputBytes)
            }
            throw foundCLI ? LocalReaderError.interactiveSignInRequired : LocalReaderError.unavailable
        }
    }
}

/// Limits how often CodeCaps asks Claude Code to renew its own login, and
/// makes overlapping refreshes share one run instead of spawning two.  The
/// default instance is process-wide; tests pass their own.
public final class ClaudeRenewalThrottle: @unchecked Sendable {
    public static let shared = ClaudeRenewalThrottle()

    public let minimumInterval: TimeInterval
    /// How soon a FAILED attempt may be tried again.  A refusal is not a
    /// reason to park the row for the full interval:  the owner was left
    /// looking at a Claude row with no quota for fifteen minutes after one
    /// bad attempt, and the plan's own state was never the problem
    /// (owner, 2026-11-30).
    public let failureInterval: TimeInterval
    private let lock = NSLock()
    private var lastAttempt: Date?
    private var lastAttemptFailed = false
    private var inFlight: Task<Void, Never>?

    public init(minimumInterval: TimeInterval = 15 * 60, failureInterval: TimeInterval = 60) {
        self.minimumInterval = minimumInterval
        self.failureInterval = failureInterval
    }

    /// Records that the attempt just run did not renew anything, so the next
    /// caller may try again after `failureInterval` instead of waiting out
    /// the full interval.
    func noteFailure(now: Date) {
        lock.lock()
        lastAttemptFailed = true
        lock.unlock()
    }

    /// Runs `action` unless an attempt started less than `minimumInterval`
    /// ago.  A caller that arrives while an attempt is running waits for it.
    /// Returns whether a renewal ran (or was joined), so the caller knows a
    /// re-read can be worthwhile.  Failed attempts count toward the interval,
    /// but only for `failureInterval`.
    func perform(now: Date, action: @escaping @Sendable () async -> Void) async -> Bool {
        let task: Task<Void, Never>
        var isOwner = false
        lock.lock()
        if let running = inFlight {
            task = running
        } else {
            if let last = lastAttempt {
                let elapsed = now.timeIntervalSince(last)
                let interval = lastAttemptFailed ? failureInterval : minimumInterval
                if elapsed >= 0, elapsed < interval {
                    lock.unlock()
                    return false
                }
            }
            lastAttempt = now
            lastAttemptFailed = false
            let created = Task { await action() }
            inFlight = created
            task = created
            isOwner = true
        }
        lock.unlock()
        await task.value
        if isOwner {
            lock.lock()
            inFlight = nil
            lock.unlock()
        }
        return true
    }
}


/// Keeps background Antigravity quota reads from overlapping two CLI
/// invocations or respawning on every tick: concurrent callers join the one
/// in-flight run, and a run that succeeded less than `minimumInterval` ago is
/// served from memory with its real fetch time.  Failures are never cached,
/// so the next tick tries again.  The default instance is process-wide; tests
/// pass their own.
public final class AntigravityRunCoordinator: @unchecked Sendable {
    public static let shared = AntigravityRunCoordinator()

    enum Outcome {
        case fetched(Data, at: Date)
        case cached(Data, at: Date)
        case failed(Error)
    }

    public let minimumInterval: TimeInterval
    private let lock = NSLock()
    private var inFlight: Task<Outcome, Never>?
    private var lastGood: (at: Date, data: Data)?
    private var waiters = 0
    private var generation = 0

    public convenience init(minimumInterval: TimeInterval = 3 * 60) {
        self.init(minimumInterval: minimumInterval, date: { Date() })
    }

    /// `date` stamps completed fetches; tests inject a controllable clock so
    /// fetch duration is visible without wall-clock sleeps.
    init(minimumInterval: TimeInterval, date: @escaping @Sendable () -> Date) {
        self.minimumInterval = minimumInterval
        self.date = date
    }

    private let date: @Sendable () -> Date

    /// Test seam: invoked after a caller registers, outside the lock - `true`
    /// when it joined the in-flight run, `false` when it owns a new run.
    /// Lets tests prove a second caller arrived mid-run without sleeps.
    var onRegister: (@Sendable (Bool) -> Void)?

    /// Test seam: invoked after the shared run's outcome arrives and before
    /// the caller's bookkeeping, `true` for the owner.  Lets tests park a
    /// finished caller between completion and bookkeeping without timing.
    var beforeBookkeeping: (@Sendable (Bool) async -> Void)?

    /// Resume-once box: a cancelled joiner returns promptly while the shared
    /// run keeps going for the callers that remain.
    private final class OutcomeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Outcome, Never>?

        func arm(_ continuation: CheckedContinuation<Outcome, Never>) {
            lock.lock()
            self.continuation = continuation
            lock.unlock()
        }

        func resume(with outcome: Outcome) {
            lock.lock()
            let continuation = continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(returning: outcome)
        }
    }

    /// Runs one shared operation.  `now` is the caller's clock for expiry
    /// checks; fetched data is stamped with the completion time.  A result is
    /// cached only when `isCacheable` accepts it, so bytes the caller will
    /// reject as unreadable are never served back as a good fetch.
    func perform(
        now: Date,
        operation: @escaping @Sendable () async throws -> Data,
        isCacheable: (@Sendable (Data) -> Bool)? = nil
    ) async -> Outcome {
        let task: Task<Outcome, Never>
        var isOwner = false
        lock.lock()
        if let running = inFlight {
            task = running
            waiters += 1
        } else {
            if let lastGood {
                let elapsed = now.timeIntervalSince(lastGood.at)
                if elapsed >= 0, elapsed < minimumInterval {
                    lock.unlock()
                    return .cached(lastGood.data, at: lastGood.at)
                }
            }
            let created = Task<Outcome, Never> {
                do {
                    let data = try await operation()
                    return .fetched(data, at: date())
                } catch {
                    return .failed(error)
                }
            }
            inFlight = created
            task = created
            isOwner = true
            waiters = 1
            generation += 1
        }
        let gen = generation
        lock.unlock()
        onRegister?(!isOwner)
        // The owner's cancellation kills the shared CLI run;  a joining
        // caller's cancellation leaves it alive for the callers that remain.
        // A result nobody is left to consume must not become the cached good
        // fetch.
        let outcome: Outcome
        if isOwner {
            outcome = await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                lock.lock()
                // A caller whose run has already rotated out must not count
                // itself against the generation that replaced it.
                let lastOne = gen == generation && waiters <= 1
                lock.unlock()
                task.cancel()
            }
        } else {
            // `Task.value` ignores cancellation, so race the shared run
            // against the caller's own cancellation: a cancelled joiner
            // returns `.failed(CancellationError())` at once instead of
            // hanging until the CLI run finishes.
            let box = OutcomeBox()
            outcome = await withTaskCancellationHandler {
                await withCheckedContinuation { (cont: CheckedContinuation<Outcome, Never>) in
                    box.arm(cont)
                    Task { box.resume(with: await task.value) }
                }
            } onCancel: {
                box.resume(with: .failed(CancellationError()))
                lock.lock()
                // A caller whose run has already rotated out must not count
                // itself against the generation that replaced it.
                let lastOne = gen == generation && waiters <= 1
                lock.unlock()
                if lastOne { task.cancel() }
            }
        }
        await beforeBookkeeping?(isOwner)
        lock.lock()
        // Bookkeeping applies only to the run this caller joined.  A caller
        // whose outcome arrived before a new run started must not decrement
        // the new run's waiters or clear its slot.
        if gen == generation {
            waiters = max(0, waiters - 1)
            if isOwner {
                inFlight = nil
                if case .fetched(let data, let at) = outcome,
                   !Task.isCancelled,
                   isCacheable?(data) ?? true {
                    lastGood = (at: at, data: data)
                }
            }
        }
        lock.unlock()
        return outcome
    }
}

/// What a candidate `antigravity-usage` executable is safe for; see
/// `LocalQuotaReader.antigravityCLIKind(at:)`.
enum AntigravityCLIKind: Equatable {
    case npmReader, agyBridge, unknown
}
