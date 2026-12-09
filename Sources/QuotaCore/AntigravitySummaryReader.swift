import Foundation

/// Reads grouped Antigravity quota through the CLI's quota-only command,
/// with the running language server as a fallback for older installations.
public struct AntigravitySummaryReader: Sendable {
    private let now: @Sendable () -> Date
    private let fetchSummary: @Sendable () async throws -> Data

    /// Whether the Antigravity IDE CLI asked for a sign-in that is still
    /// unanswered.  The weekly pool is only in the grouped reading, so this
    /// is what the app says when that reading is missing for want of a
    /// sign-in -- and it is the owner's to finish.
    public static var wantsSignIn: Bool {
        AntigravitySignInBackoff.shared.wantsSignIn(now: Date())
    }

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: @escaping @Sendable () -> Date = { Date() },
        fetchSummary: (@Sendable () async throws -> Data)? = nil,
        signInBackoff: AntigravitySignInBackoff = .shared
    ) {
        let home = homeDirectory.standardizedFileURL
        self.now = now
        self.fetchSummary = fetchSummary ?? Self.makeLocalFetcher(homeDirectory: home, signInBackoff: signInBackoff)
    }

    public func read() async -> LocalQuotaResult {
        do {
            let data = try await fetchSummary()
            guard data.count <= 1_048_576 else { throw SummaryError.tooLarge }
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw SummaryError.malformed }
            let response = Self.summaryResponse(root)
            let groups = (response["groups"] as? [[String: Any]]) ?? []
            let observed = now()
            var windows: [QuotaWindow] = []
            for group in groups {
                guard let displayName = ["displayName", "name", "id"]
                    .compactMap({ group[$0] as? String })
                    .first(where: { name in
                        ["argon", "gemini", "claude", "gpt", "third"].contains {
                            name.localizedCaseInsensitiveContains($0)
                        }
                    }) else { continue }
                let family: String?
                let modelId: String?
                if displayName.localizedCaseInsensitiveContains("argon") {
                    family = "Gemini Models"
                    modelId = "argon"
                } else if displayName.localizedCaseInsensitiveContains("gemini") {
                    family = "Gemini Models"
                    modelId = nil
                } else if displayName.localizedCaseInsensitiveContains("claude") || displayName.localizedCaseInsensitiveContains("gpt") || displayName.localizedCaseInsensitiveContains("third") {
                    family = "Third-Party Models"
                    modelId = nil
                } else {
                    family = nil
                    modelId = nil
                }
                guard let family else { continue }
                for bucket in (group["buckets"] as? [[String: Any]]) ?? [] {
                    guard let bucketID = summaryString(bucket, keys: ["bucketId", "id"]), let period = period(bucket) else { continue }
                    // A fraction this reader cannot interpret is not a fraction
                    // it may offer as remaining quota, so a value outside
                    // 0...1 is refused the same way an omitted value is:  no
                    // remaining, exhausted.  The provider's payload is a 0...1
                    // fraction, so a number outside that range means the shape
                    // changed and nothing in it can be believed.
                    let fraction = (finiteNumber(bucket["remainingFraction"]) ?? finiteNumber(bucket["remaining_fraction"]))
                        .flatMap { $0 >= 0 && $0 <= 1 ? $0 : nil }
                    let reset = summaryString(bucket, keys: ["resetTime", "reset_time"])
                    let cadenceName = period == "5h" ? QuotaWindowVocabulary.fiveHour : QuotaWindowVocabulary.sevenDay
                    let label = modelId == "argon"
                        ? "Gemini 4 Argon · \(cadenceName)"
                        : "\(family) · \(cadenceName)"
                    // A bucket that reports no fraction means none remains —
                    // it does not mean the reading is unknown.  Owner 2026-09-04:
                    // an omitted remaining value (N/A in the provider's table)
                    // means the allowance is spent, so "treat as exhausted 0%,
                    // not 'unknown' and not 100%".  The rest of the fleet says
                    // the same thing: the Usage Monitor collector turns a
                    // missing fraction into `isExhausted` with 0% remaining,
                    // and BotFleet's `isAntigravityModelCapped` counts a
                    // missing percentage as capped while `remainingPercentDisplay`
                    // shows 0% for it.
                    //
                    // Reading it as unknown here is what let the Mac offer quota
                    // that was not there.  An unknown weekly window drops out of
                    // its pool's count, so the five-hour window drove the pool's
                    // headline instead, and the row showed a number the owner
                    // could not act on while the pool was at its cap.
                    windows.append(QuotaWindow(
                        id: "local-mac:antigravity-summary:\(bucketID)",
                        provider: "Antigravity",
                        providerKey: "google-antigravity",
                        providerLabel: "Antigravity",
                        via: "antigravity",
                        sourceApp: "local-mac",
                        modelId: modelId,
                        modelType: modelId,
                        label: label,
                        remainingPercent: fraction.map { $0 * 100 } ?? 0,
                        remainingUnknown: false,
                        isExhausted: fraction == nil,
                        resetAt: reset,
                        window: period,
                        occurredAt: iso8601(observed),
                        source: "Antigravity quota summary"
                    ))
                }
            }
            guard !windows.isEmpty else { throw SummaryError.malformed }
            return LocalQuotaResult(windows: windows)
        } catch is CancellationError { return LocalQuotaResult(issues: ["google-antigravity": "Antigravity quota refresh was cancelled."]) }
        catch SummaryError.tooLarge { return LocalQuotaResult(issues: ["google-antigravity": "Antigravity quota response is too large."]) }
        catch SummaryError.signInRequired {
            return LocalQuotaResult(issues: ["google-antigravity": "The local Antigravity quota reader could not use its CLI sign-in.  This check is separate from the desktop app or a remote session.  CodeCaps uses `agy usage --json` and will not open a browser."])
        }
        catch { return LocalQuotaResult(issues: ["google-antigravity": "Antigravity grouped quota is unavailable."]) }
    }

    private func period(_ bucket: [String: Any]) -> String? {
        let value = (bucket["window"] as? String)?.lowercased()
        if value == "5h" || value == "weekly" { return value }
        let id = summaryString(bucket, keys: ["bucketId", "id"])?.lowercased() ?? ""
        if id.hasSuffix("-5h") { return "5h" }
        if id.hasSuffix("-weekly") { return "weekly" }
        return nil
    }

    /// The Antigravity IDE CLI, in the places the fleet installs it.
    static func cliPath(homeDirectory: URL) -> String? {
        [homeDirectory.appendingPathComponent(".local/bin/agy").path,
         homeDirectory.appendingPathComponent(".antigravity/bin/agy").path,
         "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The PATH a helper runs under, before the browser stub is prepended.
    static func standardPath(homeDirectory: URL) -> String {
        "\(homeDirectory.path)/.gbu/bin:\(homeDirectory.path)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
    }

    /// The CLI quota command returns its structured payload under
    /// command.data; the language-server RPC returns it under response.
    private static func summaryResponse(_ root: [String: Any]) -> [String: Any] {
        if let command = root["command"] as? [String: Any] {
            if let status = root["status"] as? String,
               !["success", "ok"].contains(status.lowercased()) { return [:] }
            if let data = command["data"] as? [String: Any] { return data }
        }
        return (root["response"] as? [String: Any]) ?? root
    }

    /// The Antigravity IDE CLI is sign-in-capable:  when its saved login is
    /// missing or rejected it drops into an interactive Google sign-in and
    /// opens the default browser, and a background poll has nowhere to put
    /// that flow (the same rule the npm reader obeys, and the reason the npm
    /// reader classifies its candidates before spawning).  Spawned here on
    /// every provider-check tick, it opened a browser window every three
    /// minutes and the flow could never complete — the parent kills the child
    /// at the deadline, so the sign-in never persisted and the next tick
    /// opened another window (owner, 2026-11-30).
    ///
    /// Two things changed with that bug:
    ///
    /// - The CLI runs under `AntigravityBrowserGuard`, so a sign-in attempt
    ///   can print its URL but can never open a window on the owner's screen.
    ///   It is the protection the npm reader gets from
    ///   `antigravity-usage login --no-browser`.
    /// - A sign-in the helper asks for is reported, not started:  the words it
    ///   spoke are read back and the helper is not asked again for an hour
    ///   (see `AntigravitySignInBackoff`), so a missing sign-in is one honest
    ///   message rather than a nag every three minutes.
    ///
    /// The CLI is still the route that reads the weekly pool:  the npm reader
    /// reports one figure per model and names no period at all, so the weekly
    /// window the owner reads as "7d" exists only here, and in the running
    /// IDE's own language server below.
    static func makeLocalFetcher(homeDirectory: URL,
                                 signInBackoff: AntigravitySignInBackoff = .shared) -> @Sendable () async throws -> Data {
        {
            let deadline = ProcessInfo.processInfo.systemUptime + 20
            func budget(_ maximum: TimeInterval) throws -> TimeInterval {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0 else { throw SummaryError.unavailable }
                return min(maximum, remaining)
            }
            // `agy usage --json` (v1.5.22+) neither runs an agent
            // turn nor spends model quota, and uses the CLI's own sign-in.
            // Do not require the interactive CLI or IDE to be running.
            //
            // A sign-in that was asked for and is still unanswered explains
            // the gap better than "unavailable", and it is the owner's to
            // finish -- so the reading keeps saying so until it is done.
            var signInAsked = signInBackoff.wantsSignIn(now: Date())
            if let path = cliPath(homeDirectory: homeDirectory),
               signInBackoff.mayProbe(now: Date()) {
                do {
                    let guardResult = try AntigravityBrowserGuard.stubbedPath(base: standardPath(homeDirectory: homeDirectory))
                    defer { guardResult.cleanup() }
                    let outcome = try await BoundedQuotaProcess().runReportingOutcome(
                        path: path, arguments: ["usage", "--json"],
                        home: homeDirectory, timeout: try budget(12), maxBytes: 1_048_576,
                        environment: AntigravityBrowserGuard.environment(path: guardResult.path))
                    if outcome.exitStatus == 0, !outcome.timedOut,
                       let root = try? JSONSerialization.jsonObject(with: outcome.stdout) as? [String: Any],
                       let groups = summaryResponse(root)["groups"] as? [[String: Any]], !groups.isEmpty {
                        return outcome.stdout
                    }
                    // It did not answer.  If it asked for a sign-in, that is
                    // the owner's to finish:  record the request (so it is
                    // asked once, not on every refresh) and say so, rather
                    // than reporting the platform as unavailable.
                    let spoken = String(decoding: outcome.stdout + outcome.stderr, as: UTF8.self)
                    if AntigravityBrowserGuard.mentionsSignIn(spoken) {
                        signInBackoff.noteSignInAsked(now: Date())
                        signInAsked = true
                    } else if outcome.timedOut || outcome.exitStatus != 0 {
                        // It could not answer this time.  That is a transient
                        // failure, not a sign-in request, so it is not
                        // reported as one -- the owner would run a sign-in
                        // that was never asked for.  The helper is still left
                        // alone for a few minutes, so a slow or broken one is
                        // not respawned on every three-minute tick.
                        signInBackoff.noteUnanswered(now: Date())
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { /* Try the running IDE’s grouped quota endpoint instead. */ }
            }
            // pgrep exits 1 when nothing matched, which is not a failure:
            // there is simply no running Antigravity to ask.  Treating that
            // as an error ended the search before the sign-in request below
            // could be reported, so the owner was told "unavailable" instead
            // of what he actually had to do.
            var pids = Data()
            do {
                pids = try await BoundedQuotaProcess().run(
                    path: "/usr/bin/pgrep", arguments: ["-f", "language_server|language-server|exa.language_server_pb|--csrf_token|/agy( |$)"],
                    home: homeDirectory, timeout: try budget(2), maxBytes: 16_384)
            } catch is CancellationError { throw CancellationError() }
            catch { pids = Data() }
            var candidates = 0
            for line in String(decoding: pids, as: UTF8.self).split(whereSeparator: \.isNewline).reversed() {
                try Task.checkCancellation()
                guard candidates < 4, ProcessInfo.processInfo.systemUptime < deadline else { break }
                guard let pid = Int32(line.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0,
                      let commandData = try? await BoundedQuotaProcess().run(
                        path: "/bin/ps", arguments: ["-p", "\(pid)", "-o", "command="],
                        home: homeDirectory, timeout: try budget(2), maxBytes: 65_536) else { continue }
                let command = String(decoding: commandData, as: UTF8.self)
                let identity = command.lowercased()
                let cli = identity.contains("/antigravity-cli/") || identity.contains("/antigravity_cli/")
                    || identity.split(whereSeparator: \.isWhitespace).first?.hasSuffix("/agy") == true
                guard cli || identity.contains("/antigravity/") || identity.contains("antigravity.app/")
                    || identity.contains("antigravity ide.app/") || identity.contains("--app_data_dir antigravity") else { continue }
                let csrf = argument(command, names: ["--csrf_token", "--csrf-token"]) ?? ""
                guard (cli && csrf.isEmpty) || validHeader(csrf) else { continue }
                candidates += 1
                var ports: [Int] = []
                // The ports the process names for itself come first:  the
                // listening sockets of an IDE process are many, and the two
                // attempts this candidate gets would otherwise be spent on
                // the wrong one.  The npm `antigravity-usage` reader reads
                // the same server and prefers the named port the same way.
                for name in ["--extension_server_port", "--https_server_port"] {
                    if let port = argument(command, names: [name]).flatMap(Int.init), !ports.contains(port) { ports.append(port) }
                }
                if let lsof = try? await BoundedQuotaProcess().run(
                    path: "/usr/sbin/lsof", arguments: ["-nP", "-iTCP", "-sTCP:LISTEN", "-a", "-p", "\(pid)", "-Fn"],
                    home: homeDirectory, timeout: try budget(2), maxBytes: 16_384) {
                    for port in lsofPorts(String(decoding: lsof, as: UTF8.self)) where !ports.contains(port) { ports.append(port) }
                }
                // Audit fix #5: at most two attempts per candidate, and a
                // 4xx (or a 2xx with no groups) is the process answering -
                // stop there and try the next candidate rather than burn the
                // deadline hammering ports on a server that already said no.
                if let data = await Self.attemptCandidate(csrf: csrf,
                                                          ports: Array(ports.filter({ (1...65535).contains($0) }).prefix(2)),
                                                          deadline: deadline,
                                                          fetch: Self.fetch) {
                    return data
                }
            }
            // Nothing answered.  A helper that asked for a sign-in explains
            // the gap better than "unavailable", because it is the owner's
            // to finish and nothing else will bring the weekly reading back.
            if signInAsked { throw SummaryError.signInRequired }
            throw SummaryError.unavailable
        }
    }

    private static func fetch(_ request: URLRequest) async throws -> Data {
        do {
            let (data, response) = try await BoundedHTTPFetch.data(for: request, timeout: request.timeoutInterval, maxBytes: 1_048_576, delegate: LocalTLSDelegate())
            if (200..<300).contains(response.statusCode) { return data }
            // Surface a 4xx distinctly so the caller can short-circuit the
            // candidate instead of treating it like a transport error.
            if (400..<500).contains(response.statusCode) { throw FetchFailure.clientError(response.statusCode) }
            throw FetchFailure.transport
        } catch is CancellationError {
            throw CancellationError()
        } catch let failure as BoundedHTTPFetch.Failure where failure == .tooLarge {
            throw SummaryError.tooLarge
        } catch let failure as FetchFailure {
            throw failure
        } catch {
            throw SummaryError.unavailable
        }
    }

    /// The per-candidate fan-out: HTTPS, then HTTP, on each port in `ports`,
    /// capped at two attempts.  A 4xx (or a 2xx with no groups) is the
    /// process answering; we stop here and return nil so the outer loop tries
    /// the next candidate instead of burning the deadline.
    ///
    /// Exposed as `static` (rather than free) so a unit test can drive it
    /// with a stubbed `fetch` and assert the short-circuit without spinning
    /// up an HTTP server on the test machine.
    static func attemptCandidate(csrf: String,
                                 ports: [Int],
                                 deadline: TimeInterval,
                                 fetch: @Sendable (URLRequest) async throws -> Data) async -> Data? {
        var attempts = 0
        let limit = 2
        outer: for port in ports.prefix(limit) {
            for scheme in ["https", "http"] {
                try? Task.checkCancellation()
                if attempts >= limit { break outer }
                guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
                attempts += 1
                let url = URL(string: "\(scheme)://127.0.0.1:\(port)/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary")!
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                // The Connect RPC server names its caller, and the npm
                // `antigravity-usage` reader sends the same metadata with
                // every request to the same service (dist/index.js,
                // ConnectClient.request).  A request without it was refused,
                // so the language-server route never answered and the weekly
                // reading came only from the CLI.
                request.httpBody = Data(#"{"metadata":{"ideName":"antigravity","extensionName":"antigravity","locale":"en"}}"#.utf8)
                request.timeoutInterval = min(3, deadline - ProcessInfo.processInfo.systemUptime)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
                if !csrf.isEmpty { request.setValue(csrf, forHTTPHeaderField: "X-Codeium-Csrf-Token") }
                do {
                    let data = try await fetch(request)
                    let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
                    let response = summaryResponse(root)
                    if let groups = response["groups"] as? [[String: Any]], !groups.isEmpty { return data }
                    return nil
                } catch let error as FetchFailure {
                    if case .clientError = error { return nil }
                    continue
                } catch is CancellationError { return nil }
                catch { continue }
            }
        }
        return nil
    }

    /// Split out from `SummaryError` so the caller can distinguish a server
    /// answer that means "stop" (4xx) from one that means "try the next port"
    /// (transport error or 5xx).
    enum FetchFailure: Error, Equatable {
        case clientError(Int)
        case transport
    }

    private enum SummaryError: Error { case unavailable, tooLarge, malformed, signInRequired }
}

private func summaryString(_ record: [String: Any], keys: [String]) -> String? {
    keys.compactMap { record[$0] as? String }
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { !$0.isEmpty }
}

private func finiteNumber(_ value: Any?) -> Double? {
    if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite { return number.doubleValue }
    if let string = value as? String, let number = Double(string), number.isFinite { return number }
    return nil
}

private func iso8601(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
private func validHeader(_ value: String) -> Bool { !value.isEmpty && value.utf8.count <= 4096 && !value.contains("\r") && !value.contains("\n") }
private func argument(_ command: String, names: [String]) -> String? {
    let tokens = command.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    for (index, item) in tokens.enumerated() {
        for name in names where item.hasPrefix(name + "=") { return String(item.dropFirst(name.count + 1)) }
        if names.contains(item), index + 1 < tokens.count { return tokens[index + 1] }
    }
    return nil
}
private func lsofPorts(_ output: String) -> [Int] {
    output.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).compactMap { line in
        guard line.hasPrefix("n"), let value = line.split(separator: ":").last else { return nil }
        let port = value.prefix(while: { $0.isNumber })
        return Int(port)
    }
}

private final class LocalTLSDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.host == "127.0.0.1", challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = challenge.protectionSpace.serverTrust { completionHandler(.useCredential, URLCredential(trust: trust)) } else { completionHandler(.performDefaultHandling, nil) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
