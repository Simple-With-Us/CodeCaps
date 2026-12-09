import Foundation

/// Canonical platform names for widget and companion surfaces.
///
/// Widget rows must never show a raw provider id slug (e.g. lowercase `cursor`).
/// Keys stay lowercase for wiring; titles are always owner-facing labels.
public enum WidgetPlatformDisplay {
    private static let titlesByCanonicalKey: [String: String] = [
        // The Mac calls this provider Claude (QuotaProviders.expected), and the
        // phone called it Claude Code, so the two apps of one product showed
        // the same plan under two different names.  One name, taken from the
        // Mac, so the surfaces agree.
        "anthropic": "Claude",
        "openai": "Codex",
        "google-antigravity": "Antigravity",
        "cursor": "Cursor",
        "xai": "xAI",
        "grok": "Grok",
        "grok-bot": "Grok Bot",
        "minimax": "MiniMax",
        "muse-assist": "Muse Assist",
        "muse-code": "Muse Code",
        "kimi": "Kimi",
        "zcode": "ZCode",
        "github-copilot": "GitHub Copilot",
        "windsurf": "Windsurf",
        "gemini-cli": "Gemini CLI",
    ]

    /// Resolves the human-readable platform title for a canonical provider key.
    public static func title(
        canonicalKey: String,
        manifestProviderLabel: String? = nil,
        wireProvider: String? = nil
    ) -> String {
        let key = canonicalKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let known = titlesByCanonicalKey[key] { return known }

        if let manifest = manifestProviderLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !manifest.isEmpty {
            let manifestKey = manifest.lowercased()
            if let known = titlesByCanonicalKey[manifestKey] { return known }
            if manifest != manifestKey || manifest.contains(" ") {
                return manifest
            }
        }

        if let wire = wireProvider?.trimmingCharacters(in: .whitespacesAndNewlines), !wire.isEmpty {
            if let known = titlesByCanonicalKey[wire.lowercased()] { return known }
            // Preserve mixed-case / spaced wire names; only fall through for
            // raw lowercase slugs that match the canonical key.
            if wire != wire.lowercased() || wire.contains(" ") {
                return wire
            }
        }

        if let known = titlesByCanonicalKey[key] { return known }
        return key
    }

    /// Whether `title` is just the lowercase provider id, not a display name.
    public static func isRawProviderSlug(_ title: String, canonicalKey: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let key = canonicalKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed == key && trimmed == trimmed.lowercased()
    }

    /// Resolves the human-readable platform subtitle, mirroring the Mac app's
    /// `displaySubtitle` and `planCostRenewalDetail`.
    ///
    /// Order of precedence:
    /// 1. Pool subtitle (e.g. "Gemini", "Third-Party" for Antigravity)
    /// 2. Custom subtitle if set by the user (`userSubtitle`)
    /// 3. Plan / Cost / Renewal string if `showCostAndRenewal` is enabled
    /// 4. User-entered plan name (`userPlanName`)
    /// 5. Detected/automatic plan name (`detectedPlanName` or `automaticPlanName`)
    /// 6. Provider-specific fallback (e.g. "free" for Muse Assist)
    public static func subtitle(
        planMetadata: PlanMetadata? = nil,
        automaticPlanName: String? = nil,
        poolSubtitle: String? = nil,
        providerKey: String? = nil
    ) -> String? {
        if let pool = poolSubtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !pool.isEmpty {
            return pool
        }
        if let meta = planMetadata {
            if let custom = meta.userSubtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                return custom
            }
            if meta.showCostAndRenewal == true {
                let plan = meta.userPlanName ?? meta.detectedPlanName ?? automaticPlanName ?? ""
                let cost = meta.userCostUsd ?? ""
                let renewal = (meta.userRenewalDateText ?? "").isEmpty ? "" : "Renews \(meta.userRenewalDateText!)"
                let parts = [plan, cost, renewal].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if !parts.isEmpty {
                    return parts.joined(separator: " · ")
                }
            }
            if let userPlan = meta.userPlanName?.trimmingCharacters(in: .whitespacesAndNewlines), !userPlan.isEmpty {
                return userPlan
            }
            if let detected = meta.detectedPlanName?.trimmingCharacters(in: .whitespacesAndNewlines), !detected.isEmpty {
                return detected
            }
        }
        if let auto = automaticPlanName?.trimmingCharacters(in: .whitespacesAndNewlines), !auto.isEmpty {
            return auto
        }
        let key = providerKey?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key == "muse-assist" {
            return "free"
        }
        return nil
    }
}

/// The one percentage a plan card leads with.
///
/// It is the lowest honest reading on the card, except that a Muse Assist
/// extra balance takes over only when the weekly allowance is spent.
/// The weekly row below still shows its own 0%.
public enum CardHeadline {
    public struct Reading: Equatable {
        public var isMuseAssistExtra: Bool
        public var isMasked: Bool
        /// A scoped pool allowance (a code-review or per-model bucket) is a
        /// real meter, but it is not the plan's headline:  the cap rule skips
        /// it, and counting it made the headline say 0% under a card the cap
        /// rule did not call spent (CC-214).
        public var isScopedAllowance: Bool
        public var remainingPercent: Double?

        public init(isMuseAssistExtra: Bool, isMasked: Bool, isScopedAllowance: Bool = false, remainingPercent: Double?) {
            self.isMuseAssistExtra = isMuseAssistExtra
            self.isMasked = isMasked
            self.isScopedAllowance = isScopedAllowance
            self.remainingPercent = remainingPercent
        }
    }

    public static func percent(_ readings: [Reading]) -> Double? {
        let honest = readings.filter { !$0.isMasked && !$0.isScopedAllowance }
        if let extra = honest.first(where: { $0.isMuseAssistExtra }),
           let percent = extra.remainingPercent, percent.isFinite, percent > 0 {
            return percent
        }
        return honest.compactMap(\.remainingPercent).filter { $0.isFinite }.min()
    }
}

/// How "last updated" reads.  The time alone is enough for today, but a
/// reading from an earlier day has to say so, or a day-old snapshot looks
/// current.
public enum UpdatedStamp {
    public static func label(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}


/// The one rule that decides whether a reading is old enough that a surface
/// must date it, and the words every surface uses when it does.
///
/// The Mac's popover, the Mac's PiP, the phone and the widgets each answered
/// this question for themselves, and the Mac's answer for Muse Code was "no
/// marker at all", so one reading could read as current on one surface and as
/// stale on another (owner 2026-11-09).
///
/// Plain Foundation and no other QuotaCore type, so the companion and the
/// widget compile it beside the rules they already share.
public enum QuotaStalenessRule {
    /// Whether the reading is old enough that a surface must date it.
    ///
    /// A reading with no timestamp is unverified rather than stale, and a
    /// period that has already ended is the dead-copy path's business rather
    /// than a stale reading.
    public static func isStale(observedAt: Date?, resetAt: Date?, now: Date) -> Bool {
        guard let observedAt else { return false }
        if let resetAt, resetAt <= now { return false }
        return !QuotaFreshnessRule.isReadingRecent(observedAt: observedAt, now: now)
    }

    /// The cue a surface shows for a reading that is no longer current:
    /// `stale · updated 3:15 PM`, and `at cap · updated 3:15 PM` for a spent
    /// allowance, whose cap itself stays believed for the rest of its cycle.
    ///
    /// Nil for a fresh reading, for a reading the feed never dated, and for a
    /// period that has already ended.
    public static func cue(observedAt: Date?, resetAt: Date?, now: Date = Date(), isAtCap: Bool = false) -> String? {
        guard let observedAt,
              isStale(observedAt: observedAt, resetAt: resetAt, now: now) else { return nil }
        let word = isAtCap ? "at cap" : "stale"
        return "\(word) \u{00B7} updated \(UpdatedStamp.label(observedAt, now: now))"
    }

    /// The cue a surface shows for a reading that carries a number but no
    /// date the feed or the surface could parse.
    ///
    /// `cue` answers nil for an undated reading, and that is the right answer
    /// for the shared staleness rule: undated is unverified, not stale.  But a
    /// surface that renders the nil as no marker at all turns the hole into a
    /// claim - an undated bar looks exactly like a fresh one, which is how the
    /// phone showed an eighteen-hour-old feed as if it were current (owner,
    /// Nov-15-2026 screenshot: bars with no cue under a header that said the
    /// feed was from the night before).  A surface that renders a meter for a
    /// reading asks this, and either dates the reading or says the age is
    /// unknown; it never renders silence.
    public static func undatedCue(hasReading: Bool) -> String? {
        hasReading ? "unverified \u{00B7} age unknown" : nil
    }
}

/// Allowance identity and source selection shared by the companion and widgets.
public enum QuotaCardProjection {
    public struct Reading: Equatable, Sendable {
        public var id: String
        public var providerKey: String
        public var label: String
        public var window: String?
        public var modelId: String?
        public var modelType: String?
        public var remainingPercent: Double?
        public var absoluteRemaining: Double?
        public var resetAt: Date?
        public var reportedAt: Date?
        public var source: String?
        public var via: String?

        public init(id: String, providerKey: String, label: String, window: String? = nil,
                    modelId: String? = nil, modelType: String? = nil,
                    remainingPercent: Double? = nil, absoluteRemaining: Double? = nil,
                    resetAt: Date? = nil, reportedAt: Date? = nil,
                    source: String? = nil, via: String? = nil) {
            self.id = id
            self.providerKey = providerKey
            self.label = label
            self.window = window
            self.modelId = modelId
            self.modelType = modelType
            self.remainingPercent = remainingPercent
            self.absoluteRemaining = absoluteRemaining
            self.resetAt = resetAt
            self.reportedAt = reportedAt
            self.source = source
            self.via = via
        }

        public var hasReading: Bool {
            remainingPercent?.isFinite == true
                || (absoluteRemaining?.isFinite == true && (absoluteRemaining ?? -1) >= 0)
        }

        /// Only these model limits have a separate detail in the companion.
        /// The identity fields are tokenized on non-alphanumeric characters
        /// and matched exactly, so a model id like "Fabled" or "fable-era"
        /// cannot be classified as the Fable limit by a substring accident
        /// (Kody review, PR #367).
        public var detailName: String? {
            let tokens = Set(
                [id, label, modelId ?? "", modelType ?? ""]
                    .joined(separator: " ")
                    .lowercased()
                    // A hyphen or underscore stays inside a token:  a
                    // model id like "fable-era" is one model, not the Fable
                    // limit; structural separators (":", "/", whitespace)
                    // are what split the fields.
                    .split(whereSeparator: { $0.isWhitespace || ":·/|,;".contains($0) })
                    .map(String.init))
            if providerKey == "anthropic", tokens.contains("fable") { return "Fable" }
            if providerKey == "google-antigravity", tokens.contains("argon") { return "Argon" }
            return nil
        }

        public var isQuota: Bool {
            let lower = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !id.lowercased().contains("plan-metadata"), lower != "plan details" else { return false }
            guard !QuotaCapRule.isSupplementaryVideoQuota(providerKey: providerKey, modelId: modelId,
                                                          modelType: modelType, label: label),
                  !QuotaCapRule.isScopedPoolAllowance(providerKey: providerKey, id: id, modelId: modelId,
                                                     modelType: modelType, label: label) else { return false }
            let subModel = QuotaCapRule.isSubModelLimit(providerKey: providerKey, id: id, modelId: modelId,
                                                      modelType: modelType, label: label)
            return !subModel || detailName != nil
        }

        public var allowanceKey: String {
            let cadence = QuotaWindowVocabulary.standardCadence(windowToken: window, label: label,
                                                                 resetAt: resetAt).lowercased()
            if let detailName { return detailName.lowercased() + ":" + cadence }
            if QuotaWindowVocabulary.isExtraAllowance(providerKey: providerKey, label: label, windowToken: window) {
                return "extra:" + cadence
            }
            // Primary model names describe observations of the same plan
            // allowance.  The provider prefixes the bare-cadence fallback so
            // distinct providers cannot collapse into one grouping bucket
            // (Kody review, PR #367).
            return providerKey.lowercased() + ":" + cadence
        }

        public var displayLabel: String {
            if let detailName { return detailName + " limit" }
            if QuotaWindowVocabulary.isExtraAllowanceLabel(label) { return label }
            return QuotaWindowVocabulary.windowLabel(windowToken: window, existingLabel: label, resetAt: resetAt)
        }
    }

    public static func antigravityPeriod(_ reading: Reading) -> String? {
        let token = (reading.window ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().replacingOccurrences(of: " ", with: "")
        let label = reading.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let weeklyLabels: Set<String> = ["weekly", "week", "7-day", "7 day", "7-day window", "7 day window"]
        let fiveHourLabels: Set<String> = ["5h", "5hr", "5-hour", "5 hours", "5-hour window", "5 hour window", "five_hour"]
        if ["weekly", "week", "1w", "7d", "168h", "10080m"].contains(token)
            || weeklyLabels.contains(label) { return "weekly" }
        if ["5h", "5hr", "5-hour", "5hours", "300m"].contains(token)
            || fiveHourLabels.contains(label) { return "5h" }
        // Pool copies from the antigravity-cli arrive without a window
        // token:  the period lives only in the label ("Third-Party · 7-day
        // window") or the model marker ("3p-weekly"), so exact matching
        // never classifies them, and an unclassified pool row drops out of
        // its card entirely - the Third-Party pool rendered empty on the
        // phone while the Mac showed it.
        let mt = (reading.modelType ?? "").lowercased()
        let mid = (reading.modelId ?? "").lowercased()
        // Only the Third-Party pool's own rows:  a Gemini copy that also
        // lacks a token keeps its old classification, so this card never
        // gains a row the Mac does not show.
        guard label.hasPrefix("third-party") || mt.hasPrefix("3p-") || mid.hasPrefix("3p-") else { return nil }
        // Exact tokens only: substring matching misclassifies canonical
        // window labels (kody rule).  A leading "3p-" pool prefix is
        // stripped so short markers ("3p-7d", "3p-5hr") classify like the
        // long forms.
        // Tokens stay grouped per field (kody):  a recombination that spans
        // the label/modelType/modelId boundary is not a phrase.
        let tokenFields = [label, mt, mid].map { field in
            field.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" })
                .map { $0.hasPrefix("3p-") ? String($0.dropFirst(3)) : String($0) }
        }
        // Catalogs mirror the exact-token lists above, short forms included
        // (kody:  week, 10080m and 5hours complete the round-1 ask).
        let weeklyTokens: Set<String> = ["weekly", "week", "7-day", "7d", "1w", "168h", "10080m"]
        let fiveHourTokens: Set<String> = ["5h", "5-hour", "5hr", "5hours", "300m"]
        // Space-separated phrases ("7 day", "5 hour") split into isolated
        // tokens that miss the hyphenated catalog entries.  Recombine
        // adjacent tokens with and without a hyphen so those labels
        // classify the same way as "7-day" / "5-hour" / "5hr".
        func matches(_ catalog: Set<String>) -> Bool {
            for tokens in tokenFields {
                if tokens.contains(where: catalog.contains) { return true }
                guard tokens.count >= 2 else { continue }
                for i in 0..<(tokens.count - 1) {
                    let hyphenated = tokens[i] + "-" + tokens[i + 1]
                    let glued = tokens[i] + tokens[i + 1]
                    if catalog.contains(hyphenated) || catalog.contains(glued) { return true }
                }
            }
            return false
        }
        if matches(weeklyTokens) { return "weekly" }
        if matches(fiveHourTokens) { return "5h" }
        return nil
    }

    /// A grouped Linux feed and a Mac feed are different producer scopes,
    /// not evidence of one entitlement. Use one scope for both mobile pools.
    /// Legacy feeds with no grouped Linux producer keep their current display.
    public static func antigravityScopeIndices(
        in readings: [Reading], producerIds: [String?], now: Date = Date()
    ) -> [Int] {
        guard readings.count == producerIds.count else { return [] }
        let ids = producerIds.map { raw -> String? in
            let id = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return id?.isEmpty == false ? id : nil
        }
        guard ids.contains(where: { $0?.hasPrefix("antigravity-linux-") == true }) else {
            return Array(readings.indices)
        }
        let groups = Dictionary(grouping: readings.indices, by: { ids[$0] })
        func score(_ indices: [Int]) -> (Int, Date) {
            var slots: Set<String> = []
            var newest = Date.distantPast
            for index in indices {
                let reading = readings[index]
                guard reading.isQuota, reading.detailName == nil, reading.hasReading,
                      let period = antigravityPeriod(reading),
                      QuotaFreshnessRule.isFresh(observedAt: reading.reportedAt, resetAt: reading.resetAt, now: now)
                else { continue }
                let name = [reading.id, reading.label, reading.modelId ?? "", reading.modelType ?? ""]
                    .joined(separator: " ").lowercased()
                let pool = (name.contains("gemini") || name.contains("argon")) ? "gemini" : "third-party"
                slots.insert(pool + ":" + period)
                newest = max(newest, reading.reportedAt ?? .distantPast)
            }
            return (slots.count, newest)
        }
        let ordered = groups.keys.sorted { ($0 ?? "") < ($1 ?? "") }
        // Rank complete current observations above a partial snapshot, then
        // use recency; tie-breaking by id stays stable across payload order.
        var best: [Int] = []
        var rank = (-1, Date.distantPast)
        for key in ordered {
            guard let indices = groups[key] else { continue }
            let candidate = score(indices)
            if candidate > rank {
                best = indices
                rank = candidate
            }
        }
        return best
    }

    /// Exported pool rows are authoritative; raw model observations fill only absent periods.
    public static func selectedPoolIndices(in readings: [Reading], poolKey: String, now: Date = Date()) -> [Int] {
        ["5h", "weekly"].compactMap { period in
            let indices = readings.indices.filter {
                readings[$0].detailName == nil && readings[$0].isQuota && antigravityPeriod(readings[$0]) == period
            }
            guard let pick = preferredIndex(in: indices.map { readings[$0] }, now: now,
                canonicalID: "antigravity:" + poolKey + ":" + period) else { return nil }
            return indices[pick]
        }
    }

    /// Prefer measurable, current Mac readings; otherwise use the newest current feed.
    /// An unknown placeholder never displaces a measured allowance.
    public static func preferredIndex(in readings: [Reading], now: Date = Date(),
                                      canonicalID: String? = nil) -> Int? {
        guard !readings.isEmpty else { return nil }
        let measured = readings.indices.filter { readings[$0].hasReading }
        let available = measured.isEmpty ? Array(readings.indices) : measured
        let fresh = available.filter {
            QuotaFreshnessRule.isFresh(observedAt: readings[$0].reportedAt, resetAt: readings[$0].resetAt, now: now)
        }
        let pool = fresh.isEmpty ? available : fresh
        if let canonicalID, let canonical = pool.first(where: { readings[$0].id == canonicalID }) {
            return canonical
        }
        let observations = pool.map {
            FleetQuotaObservation(remainingPercent: readings[$0].remainingPercent,
                                  reportedAt: readings[$0].reportedAt,
                                  isMacCodeCapsReading: FleetMacReading.isMacCodeCapsReading(
                                    id: readings[$0].id, source: readings[$0].source, via: readings[$0].via))
        }
        guard let pick = FleetMacReading.pickCardDisplay(from: observations, now: now) else { return pool.first }
        let chosen = pool[pick.chosenIndex]
        let chosenIsMac = observations[pick.chosenIndex].isMacCodeCapsReading
        let tied = pool.indices.filter {
            readings[pool[$0]].reportedAt == readings[chosen].reportedAt
                && observations[$0].isMacCodeCapsReading == chosenIsMac
        }.map { pool[$0] }
        return tied.min { (readings[$0].remainingPercent ?? .infinity) < (readings[$1].remainingPercent ?? .infinity) } ?? chosen
    }

    /// One honest row per allowance, primary periods first and model details last.
    /// Missing readings remain a provider status rather than an empty quota meter.
    public static func selectedIndices(in readings: [Reading], now: Date = Date()) -> [Int] {
        var groups: [String: [Int]] = [:]
        var order: [String] = []
        for index in readings.indices where readings[index].isQuota {
            let key = readings[index].allowanceKey
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(index)
        }
        let selected = order.compactMap { key -> Int? in
            guard let indices = groups[key],
                  let pick = preferredIndex(in: indices.map { readings[$0] }, now: now) else { return nil }
            let index = indices[pick]
            return readings[index].hasReading ? index : nil
        }
        return selected.sorted { left, right in
            let l = readings[left], r = readings[right]
            if (l.detailName != nil) != (r.detailName != nil) { return l.detailName == nil }
            if l.providerKey == "muse-assist" {
                let lExtra = QuotaWindowVocabulary.isExtraAllowance(providerKey: l.providerKey, label: l.label, windowToken: l.window)
                let rExtra = QuotaWindowVocabulary.isExtraAllowance(providerKey: r.providerKey, label: r.label, windowToken: r.window)
                if lExtra != rExtra { return !lExtra }
            }
            let lp = ResetAlarmCadence.periodSeconds(token: l.window, label: l.label) ?? .infinity
            let rp = ResetAlarmCadence.periodSeconds(token: r.window, label: r.label) ?? .infinity
            if lp != rp { return lp < rp }
            return left < right
        }
    }
}

// MARK: - Companion provider routing (iOS widgets + phone)

/// Canonical provider keys for companion/widget wire parsing.  Mirrors
/// `QuotaProviders.canonicalKey` on the Mac host so the two surfaces agree on
/// xAI vs Grok vs Grok Bot.
public enum CompanionProviderRouting {
    public static func canonicalKey(provider: String, providerKey: String?, via: String?) -> String {
        if let viaLower = via?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !viaLower.isEmpty {
            if viaLower == "antigravity" { return "google-antigravity" }
            if viaLower == "assist" || viaLower == "assistant" { return "muse-assist" }
            if viaLower == "code" { return "muse-code" }
        }
        let preferred = providerKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let raw = (preferred.isEmpty ? provider : preferred).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let aliases: [String: String] = [
            "anthropic": "anthropic", "claude": "anthropic", "claude-code": "anthropic", "claude.ai": "anthropic",
            "openai": "openai", "openai-codex": "openai", "codex": "openai",
            "google": "google-antigravity", "google-antigravity": "google-antigravity", "antigravity": "google-antigravity",
            "antigravity-cli": "google-antigravity", "gemini": "google-antigravity",
            "cursor": "cursor",
            "xai": "xai", "x-ai": "xai", "grok-build": "xai",
            "grok": "grok", "grok-cli": "grok",
            "grok-bot": "grok-bot", "grok bot": "grok-bot", "grokbot": "grok-bot",
            "minimax": "minimax", "minimax-code": "minimax",
            "muse-assist": "muse-assist", "muse assist": "muse-assist", "muse_assist": "muse-assist",
            "muse-assistant": "muse-assist", "muse assistant": "muse-assist",
            "muse-code": "muse-code", "muse code": "muse-code", "muse_code": "muse-code",
            "muse": "muse-assist", "muse-cli": "muse-assist", "muse-sdk": "muse-assist",
            "kimi": "kimi", "moonshot": "kimi", "moonshot-ai": "kimi",
            "zcode": "zcode", "z.ai": "zcode", "z-ai": "zcode", "zai": "zcode", "glm": "zcode", "glm-coding": "zcode",
            "gemini-cli": "gemini-cli",
            "copilot": "github-copilot", "github-copilot": "github-copilot", "github_copilot": "github-copilot",
            "windsurf": "windsurf", "codeium": "windsurf",
        ]
        return aliases[raw] ?? raw
    }
}

/// Bundled `provider-*` asset names for the iOS companion catalog.
public enum CompanionProviderMarkAssets {
    public static func catalogAssetName(providerKey: String, itemId: String? = nil) -> String? {
        let low = providerKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pool = (itemId ?? "").lowercased()
        if low.contains("antigravity") && pool.contains("gemini") { return "provider-gemini" }
        if low.contains("antigravity") && pool.contains("third-party") { return "provider-antigravity" }
        if low.contains("claude") || low.contains("anthropic") { return "provider-claude" }
        if low.contains("openai") || low.contains("codex") { return "provider-openai" }
        if low.contains("cursor") { return "provider-cursor" }
        if low.contains("minimax") { return "provider-minimax" }
        if low.contains("kimi") { return "provider-kimi" }
        if ["zcode", "z.ai", "z-ai", "zai"].contains(where: { low.contains($0) }) { return "provider-zai" }
        if low.contains("copilot") || pool.contains("copilot") { return "provider-copilot" }
        if low.contains("muse-assist") || low.contains("muse_assist") { return "provider-muse-assist" }
        if low.contains("muse-code") || low.contains("muse_code") { return "provider-muse-code" }
        if low.contains("muse") { return "provider-muse-assist" }
        if low.contains("antigravity") { return "provider-antigravity" }
        if low.contains("gemini") { return "provider-gemini" }
        // Alibaba's two plans share the one brand mark; MiMo and OpenCode Go
        // carry their own.  Checked after the established keys so an
        // overlapping substring cannot steal a row.
        if low.contains("alibaba") || low.contains("qwen") { return "provider-alibaba" }
        if low.contains("mimo") { return "provider-mimo" }
        if low.contains("opencode") { return "provider-opencode-go" }

        switch CompanionProviderRouting.canonicalKey(provider: providerKey, providerKey: providerKey, via: nil) {
        case "grok-bot": return "provider-grok-bot"
        case "xai": return "provider-xai"
        case "grok": return "provider-grok"
        default:
            if low.contains("grok-bot") { return "provider-grok-bot" }
            if low.contains("xai") { return "provider-xai" }
            if low.contains("grok") { return "provider-grok" }
            return nil
        }
    }
}
