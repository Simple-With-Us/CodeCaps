import Foundation

/// The status values emitted by the Usage Monitor API.
public enum QuotaWindowStatus: String, Codable, Sendable {
    case available
    case nearCap = "near_cap"
    case exhausted
    case unknown

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = QuotaWindowStatus(rawValue: value) ?? .unknown
    }

    /// The single rule that turns a bounded remaining percentage into a status.
    /// Every reader and every export path uses this one derivation so a window
    /// can never claim "unknown" while reporting a real percentage.
    public static func derived(remainingPercent: Double?) -> QuotaWindowStatus {
        guard let value = remainingPercent else { return .unknown }
        if value == 0 { return .exhausted }
        return value < 20 ? .nearCap : .available
    }
}

public struct SkipModelType: Codable, Equatable, Sendable {
    public var instanceId: String
    public var model: String

    public init(instanceId: String, model: String) {
        self.instanceId = instanceId
        self.model = model
    }
}

/// A wire-compatible quota window.  Dates intentionally remain strings on the
/// wire because the web API uses ISO-8601 strings and older responses can carry
/// an invalid timestamp that must be displayed as stale rather than repaired.
public struct QuotaWindow: Codable, Equatable, Sendable {
    public var id: String
    public var provider: String
    public var providerKey: String?
    public var providerLabel: String?
    public var via: String?
    public var sourceApp: String?
    /// Durable producer identity, separate from the human-readable machine name.
    public var producerInstanceId: String?
    public var machine: String?
    public var modelId: String?
    public var modelType: String?
    public var label: String
    public var remainingPercent: Double?
    public var absoluteRemaining: Double?
    public var absoluteLimit: Double?
    public var quotaUnit: String?
    public var planName: String?
    public var planMetadata: PlanMetadata?
    /// Local display details; never encoded into fleet or handoff payloads.
    public var usageDetails: ProviderUsageDetails? = nil
    public var remainingUnknown: Bool
    public var isExhausted: Bool
    public var resetAt: String?
    public var window: String?
    public var status: QuotaWindowStatus
    public var skip: Bool
    public var skipReason: String?
    public var occurredAt: String
    public var source: String?
    /// When a collector last confirmed this exact reading unchanged, as an
    /// ISO-8601 string, when the server reports one (the quota-windows API's
    /// top-level `confirmedAt`).  A freshness input only: the reading's own
    /// `occurredAt` never moves.
    public var confirmedAt: String? = nil
    /// When this window's producer was last seen alive for this provider, as
    /// an ISO-8601 string, when the server reports one (the quota-windows
    /// API's `producerLastSeenAt`).  It dates the producer, not the reading:
    /// a producer that polls and finds nothing new still advances it.
    public var producerLastSeenAt: String? = nil
    /// What that producer's newest sighting reported (the quota-windows
    /// API's `producerStatus`): `ok`, `no_change`, `no_usage`,
    /// `no_allowance`, `no_readings`, `no_quota_windows`, `unavailable`,
    /// `access_token_missing`, `access_token_rejected`.  A `no_usage`
    /// sighting means the producer is alive and the provider reports the
    /// current window has not started.
    public var producerStatus: String? = nil
    /// When this window's period began, as an ISO-8601 string, when the provider
    /// says so explicitly (Cursor's `billingCycleStart`, Grok's and MiniMax's
    /// period start).  The elapsed-time marker prefers it over a start derived
    /// from the reset and the window's cadence.
    ///
    /// Deliberately not a coding key: it is a local display input, not part of
    /// the wire schema, so the fleet ingest payload and the handoff file are
    /// unchanged.  A window that arrives over the wire has none and falls back
    /// to the derived start.
    public var periodStart: String? = nil
    /// Whose quota this window is, for a reader that reuses one window id for
    /// whichever account is active (Grok Bot's `gbu`).  The reset alarm restarts
    /// a window's history when this changes, so switching accounts is never
    /// mistaken for a reset.  Local only, like `periodStart`: not a coding key.
    public var accountKey: String? = nil
    /// The collector that produced the reading this window shows, when the
    /// unified subscription pool filled the window in from another provider.
    ///
    /// It names the producer of the number, never the identity of the row:
    /// `source` keeps naming the row's own collector, and
    /// `producerInstanceId` keeps naming the installation that produced the
    /// push, because the fleet ownership rules read that field to decide
    /// whose copy a window is.  Local only, like `periodStart`: not a coding
    /// key, so the fleet ingest payload and the handoff file are unchanged.
    public var sharedPoolOrigin: String? = nil

    /// The server may confirm an unchanged reading without reporting a new
    /// observation.  This sidecar is intentionally invisible to reading
    /// equality and generic encoding (including transport and local handoff).
    private struct WidgetFreshness: Equatable, Sendable {
        var confirmedAt: Date? = nil
        var reportedAt: Date? = nil

        static func == (lhs: Self, rhs: Self) -> Bool { true }
    }

    private var widgetFreshness = WidgetFreshness()

    static let decodeWidgetFreshnessKey = CodingUserInfoKey(rawValue: "codecaps.decodeWidgetFreshness")!
    private enum WidgetFreshnessKeys: String, CodingKey { case confirmedAt, reportedAt }

    func widgetConfirmation(now: Date) -> Date? {
        // If either observation time is known, use the later one when checking
        // that the confirmation does not predate this measurement.  Do not let
        // the confirmation stand in for a missing original observed time.
        guard canonicalProviderKey == "muse-assist", !skip, let measuredAt = occurredDate,
              boundedRemainingPercent != nil || absoluteRemaining.map({ $0.isFinite && $0 >= 0 }) == true,
              resetDate.map({ $0 > now }) != false else { return nil }
        return QuotaFreshnessRule.validConfirmation(widgetFreshness.confirmedAt,
            measuredAt: max(measuredAt, widgetFreshness.reportedAt ?? measuredAt),
            resetAt: resetDate, now: now)
    }

    private enum CodingKeys: String, CodingKey {
        case id, provider, providerKey, providerLabel, via, sourceApp, modelId, modelType, label
        case remainingPercent, absoluteRemaining, absoluteLimit, quotaUnit, planName, planMetadata
        case remainingUnknown, isExhausted, resetAt, window, status, skip, skipReason
        case occurredAt, source, producerInstanceId, machine
        case confirmedAt, producerLastSeenAt, producerStatus
    }

    public init(
        id: String,
        provider: String,
        providerKey: String? = nil,
        providerLabel: String? = nil,
        via: String? = nil,
        sourceApp: String? = nil,
        modelId: String? = nil,
        modelType: String? = nil,
        label: String,
        remainingPercent: Double? = nil,
        absoluteRemaining: Double? = nil,
        absoluteLimit: Double? = nil,
        quotaUnit: String? = nil,
        planName: String? = nil,
        planMetadata: PlanMetadata? = nil,
        remainingUnknown: Bool = false,
        isExhausted: Bool = false,
        resetAt: String? = nil,
        window: String? = nil,
        status: QuotaWindowStatus = .unknown,
        skip: Bool = false,
        skipReason: String? = nil,
        occurredAt: String,
        source: String? = nil,
        periodStart: String? = nil,
        accountKey: String? = nil,
        producerInstanceId: String? = nil,
        machine: String? = nil,
        sharedPoolOrigin: String? = nil,
        confirmedAt: String? = nil,
        producerLastSeenAt: String? = nil,
        producerStatus: String? = nil
    ) {
        self.id = id
        self.provider = provider
        self.providerKey = providerKey
        self.providerLabel = providerLabel
        self.via = via
        self.sourceApp = sourceApp
        self.producerInstanceId = producerInstanceId
        self.machine = machine
        self.modelId = modelId
        self.modelType = modelType
        self.label = label
        self.remainingPercent = remainingPercent
        self.absoluteRemaining = absoluteRemaining
        self.absoluteLimit = absoluteLimit
        self.quotaUnit = quotaUnit
        self.planName = planName
        self.planMetadata = planMetadata
        self.remainingUnknown = remainingUnknown
        self.isExhausted = isExhausted
        self.resetAt = resetAt
        self.window = window
        self.status = status
        self.skip = skip
        self.skipReason = skipReason
        self.occurredAt = occurredAt
        self.source = source
        self.periodStart = periodStart
        self.accountKey = accountKey
        self.sharedPoolOrigin = sharedPoolOrigin
        self.confirmedAt = confirmedAt
        self.producerLastSeenAt = producerLastSeenAt
        self.producerStatus = producerStatus
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        provider = try container.decode(String.self, forKey: .provider)
        providerKey = try container.decodeIfPresent(String.self, forKey: .providerKey)
        providerLabel = try container.decodeIfPresent(String.self, forKey: .providerLabel)
        via = try container.decodeIfPresent(String.self, forKey: .via)
        sourceApp = try container.decodeIfPresent(String.self, forKey: .sourceApp)
        producerInstanceId = try container.decodeIfPresent(String.self, forKey: .producerInstanceId)
        machine = try container.decodeIfPresent(String.self, forKey: .machine)
        modelId = try container.decodeIfPresent(String.self, forKey: .modelId)
        modelType = try container.decodeIfPresent(String.self, forKey: .modelType)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? provider
        remainingPercent = try container.decodeIfPresent(Double.self, forKey: .remainingPercent)
        absoluteRemaining = try container.decodeIfPresent(Double.self, forKey: .absoluteRemaining)
        absoluteLimit = try container.decodeIfPresent(Double.self, forKey: .absoluteLimit)
        quotaUnit = try container.decodeIfPresent(String.self, forKey: .quotaUnit)
        planName = try container.decodeIfPresent(String.self, forKey: .planName)
        planMetadata = try? container.decode(PlanMetadata.self, forKey: .planMetadata)
        remainingUnknown = try container.decodeIfPresent(Bool.self, forKey: .remainingUnknown) ?? false
        isExhausted = try container.decodeIfPresent(Bool.self, forKey: .isExhausted) ?? false
        resetAt = try container.decodeIfPresent(String.self, forKey: .resetAt)
        window = try container.decodeIfPresent(String.self, forKey: .window)
        status = try container.decodeIfPresent(QuotaWindowStatus.self, forKey: .status) ?? .unknown
        skip = try container.decodeIfPresent(Bool.self, forKey: .skip) ?? false
        skipReason = try container.decodeIfPresent(String.self, forKey: .skipReason)
        occurredAt = try container.decodeIfPresent(String.self, forKey: .occurredAt) ?? ""
        source = try container.decodeIfPresent(String.self, forKey: .source)
        confirmedAt = try container.decodeIfPresent(String.self, forKey: .confirmedAt)
        producerLastSeenAt = try container.decodeIfPresent(String.self, forKey: .producerLastSeenAt)
        producerStatus = try container.decodeIfPresent(String.self, forKey: .producerStatus)
        if decoder.userInfo[Self.decodeWidgetFreshnessKey] as? Bool == true,
           canonicalProviderKey == "muse-assist" {
            let presentation = try decoder.container(keyedBy: WidgetFreshnessKeys.self)
            widgetFreshness.confirmedAt = (try? presentation.decode(String.self, forKey: .confirmedAt))
                .flatMap(ISO8601Date.parse)
            widgetFreshness.reportedAt = (try? presentation.decode(String.self, forKey: .reportedAt))
                .flatMap(ISO8601Date.parse)
        }
    }

    public var occurredDate: Date? { ISO8601Date.parse(occurredAt) }
    public var resetDate: Date? { resetAt.flatMap(ISO8601Date.parse) }
    public var periodStartDate: Date? { periodStart.flatMap(ISO8601Date.parse) }
    public var confirmedDate: Date? { confirmedAt.flatMap(ISO8601Date.parse) }
    public var producerLastSeenDate: Date? { producerLastSeenAt.flatMap(ISO8601Date.parse) }

    /// The producer-liveness freshness basis for this window: the newest
    /// time the producer was seen alive AND vouching for this reading —
    /// an `ok` sighting (a fresh measurement or post) or a `no_change`
    /// sighting (the producer re-read the provider and found this reading
    /// unchanged) — validated like a confirmation: never before the
    /// reading, never in the future.  Every other status returns nil:
    /// `unavailable` and `no_allowance` do not vouch for a reading, and
    /// `no_usage` vouches for the producer rather than for a reading in a
    /// window that has not started, so the snapshot handles it separately.
    func producerLivenessBasis(now: Date) -> Date? {
        guard let lastSeen = producerLastSeenDate, let measuredAt = occurredDate,
              producerStatus == "ok" || producerStatus == "no_change" else { return nil }
        guard lastSeen >= measuredAt, lastSeen <= now else { return nil }
        return lastSeen
    }

    /// The canonical key used by native grouping and display.
    public var canonicalProviderKey: String {
        QuotaProviders.canonicalKey(provider: provider, providerKey: providerKey, via: via)
    }

    /// Video allowances are supplementary to MiniMax's coding subscription.
    public var isSupplementaryVideoQuota: Bool {
        QuotaCapRule.isSupplementaryVideoQuota(
            providerKey: canonicalProviderKey,
            modelId: modelId,
            modelType: modelType,
            label: label
        )
    }

    /// Extraneous weekly video quotas (e.g. 35/35) are omitted because the daily/interval allowance (5/5)
    /// is the true operative limit and weekly doesn't accumulate if not used daily.
    public var isExtraneousWeeklyVideoQuota: Bool {
        guard isSupplementaryVideoQuota else { return false }
        let token = (window ?? "").lowercased()
        let lbl = label.lowercased()
        let wid = id.lowercased()
        return token == "1w" || token == "weekly" || token == "7d"
            || lbl.contains("weekly") || wid.contains("weekly")
            || absoluteLimit == 35
    }

    /// Whether this window represents a model-specific sub-quota (e.g. Gemini 4 Argon or Claude Fable/Sonnet)
    /// rather than the platform's primary shared account/pool quota.
    public var isSubModelLimit: Bool {
        QuotaCapRule.isSubModelLimit(
            providerKey: canonicalProviderKey,
            id: id,
            modelId: modelId,
            modelType: modelType,
            label: label
        )
    }

    /// Whether this window is a scoped allowance that sits beside the
    /// subscription rather than inside it — Codex Code Review and additional
    /// rate-limit pools.  Like MiniMax's supplementary video quota, spending one
    /// of these is not the subscription hitting its cap, so it never stands in
    /// for a missing primary window.  A Claude or Gemini sub-model quota still
    /// does: that fallback exists so a plan whose windows are all sub-model
    /// quotas is not silently reported as never capped.
    public var isScopedPoolAllowance: Bool {
        QuotaCapRule.isScopedPoolAllowance(
            providerKey: canonicalProviderKey,
            id: id,
            modelId: modelId,
            modelType: modelType,
            label: label
        )
    }

    /// A bounded value suitable for display.  NaN and infinities are unknown.
    public var boundedRemainingPercent: Double? {
        guard !remainingUnknown, let value = remainingPercent, value.isFinite else { return nil }
        return min(100, max(0, value))
    }

    /// Fills in the derived fields a reader left unset, so every window leaving
    /// this app carries the same contract.  A reader that builds a window
    /// without a status — the Antigravity grouped summary, for one — would
    /// otherwise publish `unknown` at zero remaining, and a consumer that trusts
    /// `status` or `isExhausted` would route to an exhausted pool.
    ///
    /// It only ever fills, never erases.  A source that reports a window as
    /// exhausted or skipped at a non-zero percentage knows something the
    /// percentage does not — a rejected session, a suspended plan, a cap the
    /// percentage lags behind — and this also runs on the display path, where
    /// restating those fields from the percentage alone would put a pool the
    /// provider called dead back in front of the user as live.  So the status is
    /// derived only when the source left it `unknown` and a bounded percentage
    /// is there to derive it from.  Applying this twice is a no-op.
    public func normalizedForExport() -> QuotaWindow {
        var copy = self
        // MiniMax has NO 4-hour window. The coding plan is 5 hours.
        // If an upstream fleet source, older cache, or rolling calculation
        // emits "4h" / "4-hour", normalize it to "5h" / "5-hour window".
        if copy.canonicalProviderKey == "minimax", !copy.isSupplementaryVideoQuota {
            let tok = (copy.window ?? "").lowercased()
            let lbl = copy.label.lowercased()
            if tok.contains("4h") || tok.contains("4-hour") || lbl.contains("4h") || lbl.contains("4-hour") || lbl.contains("4 hour") {
                copy.window = "5h"
                if lbl.contains("4h") || lbl.contains("4-hour") || lbl.contains("4 hour") {
                    copy.label = copy.label
                        .replacingOccurrences(of: "4-hour", with: "5-hour")
                        .replacingOccurrences(of: "4 hour", with: "5-hour")
                        .replacingOccurrences(of: "4h", with: "5h")
                }
            }
        }
        let bounded = boundedRemainingPercent
        copy.remainingPercent = bounded
        copy.remainingUnknown = bounded == nil
        copy.isExhausted = isExhausted || QuotaCapRule.isAtCap(remainingPercent: bounded)
        if copy.isExhausted {
            copy.status = .exhausted
        } else if status == .unknown, bounded != nil {
            copy.status = QuotaWindowStatus.derived(remainingPercent: bounded)
        }
        // `skip` means "a reading that must not be believed", which is not the
        // same question as "is the allowance spent".  The shared cap rule
        // answers the second one for any reading at or under the threshold,
        // and a spent window is still a window with a reading in it:  when
        // `skip` followed the rule, a window at 0.3% was dropped from the
        // picture in picture along with its cap line, while the menu bar still
        // announced the cap, so the same window was live in one place and
        // gone in the other (Kody review 2026-10-22).
        //
        // The provider's own exhausted word is believed only when the reading
        // disagrees with it, because only the provider knows why (a rejected
        // session, a suspended plan) and the reading cannot say.  It is also
        // the answer when there is no reading at all.  An exact zero is the
        // one reading that is never shown as a meter.
        //
        // The reading is what makes this rule safe to apply twice, which the
        // display path does:  the picture in picture rebuilds a snapshot from
        // an already derived window, and a rule that read the derived
        // `isExhausted` back as the provider's word would hide the window
        // again on the second pass.
        let providerWordCounts: Bool
        if let bounded {
            providerWordCounts = isExhausted && bounded > QuotaCapRule.spentThreshold
        } else {
            providerWordCounts = isExhausted
        }
        copy.skip = skip || bounded == 0 || providerWordCounts
        // The reason explains a skip, so it is attached to a skip and never
        // to a window that stays visible, and it never claims an exhaustion
        // the window does not have:  a provider that hides a healthy window
        // without saying why gets no reason at all, because "quota exhausted"
        // on a window with room left is a false claim, and a consumer that
        // filters on the reason would act on it (Kody review 2026-10-26).
        copy.skipReason = skipReason ?? (copy.skip && copy.isExhausted ? "quota exhausted" : nil)
        let monthlyHint = copy.canonicalProviderKey == "cursor"
            && copy.label.lowercased().contains("plan")
        if let rewritten = QuotaWindowVocabulary.sanitizeLabelIfNeeded(
            copy.label,
            windowToken: copy.window,
            resetAt: copy.resetDate,
            periodStart: copy.periodStartDate,
            monthlyHint: monthlyHint
        ) {
            copy.label = rewritten
        }
        return copy
    }

    /// Fills the stable installation id and machine label when a window still
    /// names only the shared CodeCaps producer.  Two Macs pushing as AgentBar
    /// must not share a fleet group merely because their display names match.
    public func filledInstallationProvenance(
        instanceId: String = QuotaPublisher.producerInstanceId,
        machine: String = QuotaPublisher.machineName
    ) -> QuotaWindow {
        var copy = self
        if copy.producerInstanceId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            copy.producerInstanceId = instanceId
        }
        if copy.machine?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            copy.machine = machine
        }
        return copy
    }
}

/// Additive per-provider terms the backend can carry on the manifest.
/// Currently a single `defaultWindowLabel` ("5h", "weekly", ...) used as a
/// fallback label when a provider has no windows yet.  Missing fields decode
/// as absent — never a decode failure — so older payloads keep working.
public struct QuotaProviderTerms: Codable, Equatable, Sendable {
    public var defaultWindowLabel: String?

    private enum CodingKeys: String, CodingKey {
        case defaultWindowLabel
    }

    public init(defaultWindowLabel: String? = nil) {
        self.defaultWindowLabel = defaultWindowLabel
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        defaultWindowLabel = try container.decodeIfPresent(String.self, forKey: .defaultWindowLabel)
    }
}

public struct QuotaProviderGroup: Codable, Equatable, Sendable {
    public var provider: String
    public var providerLabel: String
    public var via: String?
    public var expected: Bool
    public var windows: [QuotaWindow]
    /// Server-side ordering for the native section list.  Absent on legacy
    /// payloads and treated as zero (the older client-side expected list did
    /// its own ordering).  Sections sort ascending by it.
    public var sortOrder: Int?
    /// Optional brand-mark asset hint from the manifest.  The native logo
    /// resolver prefers this name when present, falling back to the built-in
    /// `resourceNames` map and finally to a neutral SF Symbol.
    public var iconHint: String?
    /// Per-provider fallback terms (currently a `defaultWindowLabel`).
    public var terms: QuotaProviderTerms?

    private enum CodingKeys: String, CodingKey {
        case provider, providerLabel, via, expected, windows
        case sortOrder, iconHint, terms
    }

    public init(
        provider: String,
        providerLabel: String,
        via: String? = nil,
        expected: Bool = false,
        windows: [QuotaWindow] = [],
        sortOrder: Int? = nil,
        iconHint: String? = nil,
        terms: QuotaProviderTerms? = nil
    ) {
        self.provider = provider
        self.providerLabel = providerLabel
        self.via = via
        self.expected = expected
        self.windows = windows
        self.sortOrder = sortOrder
        self.iconHint = iconHint
        self.terms = terms
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        provider = try container.decode(String.self, forKey: .provider)
        providerLabel = try container.decodeIfPresent(String.self, forKey: .providerLabel) ?? provider
        via = try container.decodeIfPresent(String.self, forKey: .via)
        expected = try container.decodeIfPresent(Bool.self, forKey: .expected) ?? false
        windows = try container.decodeIfPresent([QuotaWindow].self, forKey: .windows) ?? []
        sortOrder = try container.decodeIfPresent(Int.self, forKey: .sortOrder)
        iconHint = try container.decodeIfPresent(String.self, forKey: .iconHint)
        terms = try container.decodeIfPresent(QuotaProviderTerms.self, forKey: .terms)
    }
}

/// The providers this Mac reads locally.
///
/// A local window that carries no reading (a plan-details window) does not
/// mean this Mac reads that provider.  Counting it as one dropped the fleet's
/// live reading for the provider and left the row with no reading at all:  the
/// xAI row read "unavailable" while the fleet carried this Mac's own live
/// SuperGrok Heavy reading for it (owner, 2026-10-23).
public enum QuotaLocalScope {
    /// The provider keys this Mac has a local reading for.
    ///
    /// The local window is what greys out an ended period, so a provider
    /// without one has nothing to show for an expired reading, and a copy of
    /// that ended period must not stand in for a reading either.
    ///
    /// A window counts when it carries a percentage or an absolute balance,
    /// which is the codebase's own notion of a reading
    /// (`QuotaWindow.hasReading`):  several readers report an absolute balance
    /// and no percentage at all, and a provider read that way is read
    /// locally.  Counting only the percentages said otherwise, so the Mac
    /// merge did not hold the fleet out and another machine's reading of the
    /// same provider was merged into this Mac's row and labelled local, giving
    /// the row two readings where it had one.
    public static func providers(withReadings windows: [QuotaWindow]) -> Set<String> {
        Set(windows.filter { $0.hasReading }.map(\.canonicalProviderKey))
    }

    /// Own pushes have already been separated from foreign readings by
    /// FleetOrigin.split.  Keep an informative local copy when its push returns;
    /// an informative push can replace an empty local copy at the merge.
    /// Foreign producers are never deduped by this local adoption rule.
    public static func adoptedOwnPush(_ ownPush: [QuotaWindow], localWindows: [QuotaWindow]) -> [QuotaWindow] {
        let localProviders = providers(withReadings: localWindows)
        let localKeys = Set(localWindows.map(windowKey))
        return ownPush.filter {
            // A local reading still owns its provider.  An empty local copy
            // must not hide an informative returning push with the same key.
            !localProviders.contains($0.canonicalProviderKey)
                && (!localKeys.contains(windowKey($0)) || $0.hasReading)
        }
    }

    /// Only an informative adopted own push replaces its empty local copy.
    /// The collector's actual local windows are not changed by this merge view.
    public static func localWindowsForMerge(_ localWindows: [QuotaWindow], adopted: [QuotaWindow]) -> [QuotaWindow] {
        let replacementKeys = Set(adopted.filter { $0.hasReading }.map(windowKey))
        return localWindows.filter { $0.hasReading || !replacementKeys.contains(windowKey($0)) }
    }

    /// The fleet's windows that may join this Mac's local list, and the
    /// own-push windows they supersede.
    ///
    /// A provider this Mac does not read locally takes its reading from the
    /// fleet, and the fleet's copy is the newer one whenever it was reported
    /// after this Mac's own push.  That is the Antigravity case:  the Mac's
    /// local reader needs a running Antigravity language server, and when
    /// there was none the row read "unavailable" while the fleet carried a
    /// fresh reading from this same Mac's collector, Argon included.
    ///
    /// The older own-push copy of the same period is dropped with the fleet's
    /// window, so one period can never be drawn twice:  the fleet's Gemini
    /// weekly and this Mac's older "Gemini 4 Argon · 7-day" are the same
    /// allowance read twice.
    ///
    /// A provider whose own push is the newer reading keeps it:  the fleet's
    /// copy is redundant then, and the rule does not change.
    public static func fleetFallback(
        fleet: [QuotaWindow],
        adopted: [QuotaWindow],
        localProviders: Set<String>,
        expectedKeys: [String] = fleetFallbackQuotaProviderKeys
    ) -> (fallback: [QuotaWindow], superseded: [QuotaWindow]) {
        var fallback: [QuotaWindow] = []
        var superseded: [QuotaWindow] = []
        // The grouped Linux Antigravity collector uses a distinct producer
        // instance. It is not proof of this Mac’s quota entitlement: keep its
        // readings in All Sources instead of adopting or superseding here.
        let localFallbackCandidates = fleet.filter { window in
            let instance = window.producerInstanceId?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return window.canonicalProviderKey != "google-antigravity"
                || instance?.hasPrefix("antigravity-linux-") != true
        }
        let fleetByProvider = Dictionary(grouping: localFallbackCandidates, by: \.canonicalProviderKey)
        let adoptedByProvider = Dictionary(grouping: adopted, by: \.canonicalProviderKey)

        for (key, windows) in fleetByProvider {
            // A provider this Mac reads itself keeps its own reading, and a
            // key nothing expects must not sprout a row.
            guard expectedKeys.contains(key), !localProviders.contains(key) else { continue }
            let own = adoptedByProvider[key] ?? []
            // Only a reading claims the provider.  This Mac's own plan
            // details carry no reading, so they never stand in for one and
            // never hold the fleet's live reading out of the row.
            let ownReadings = own.filter(\.hasReading)
            // The comparison is per period, not per provider:  a fresh
            // five-hour own reading must not hold back a newer weekly fleet
            // reading, and a stale weekly own copy must not admit a weekly
            // fleet window that is older than it.  The five-hour and weekly
            // meters are read and judged on their own (per periodKey).
            let ownByPeriod = Dictionary(grouping: ownReadings, by: Self.periodKey)
            for (period, periodWindows) in Dictionary(grouping: windows, by: Self.periodKey) {
                let fleetNewest = periodWindows.compactMap(\.occurredDate).max()
                let ownNewest = ownByPeriod[period]?.compactMap(\.occurredDate).max()
                guard let fleetNewest else {
                    // The fleet's windows carry no timestamp, so they cannot
                    // be shown to be newer than this Mac's own push.  A
                    // period this Mac never published is still served by
                    // them.
                    if ownNewest == nil { fallback.append(contentsOf: periodWindows) }
                    continue
                }
                if let ownNewest, ownNewest >= fleetNewest {
                    // This Mac's own reading of the period is the newer one:
                    // it keeps the row, and the fleet's copy is redundant.
                    continue
                }
                // The fleet's reading of the period is the newer one:  it
                // joins the row and this Mac's older copy of the same period
                // is dropped with it, so one period is never drawn twice.
                fallback.append(contentsOf: periodWindows)
                for ownWindow in ownByPeriod[period] ?? [] {
                    guard let ownDate = ownWindow.occurredDate, ownDate < fleetNewest else { continue }
                    superseded.append(ownWindow)
                }
            }
        }
        return (fallback, superseded)
    }

    /// The period a window measures, for comparing two readings of the same
    /// allowance.  The shared resolver, so "7d" and "weekly" are the same
    /// period.
    private static func periodKey(_ window: QuotaWindow) -> String {
        guard let seconds = ResetAlarmCadence.periodSeconds(token: window.window, label: window.label) else {
            // Two windows of unresolvable periods are not the same meter just
            // because neither resolves:  carry a per-window identity, or
            // unrelated periods would supersede each other and distinct
            // periods would drop as duplicates.
            return "unknown:\(window.window ?? "-")#\(window.label)"
        }
        return String(Int(seconds.rounded()))
    }

    private static func windowKey(_ window: QuotaWindow) -> [String] {
        let prefix = QuotaWindowVocabulary.localDeviceWindowPrefix
        let id = window.id.hasPrefix(prefix) ? String(window.id.dropFirst(prefix.count)) : window.id
        return [window.canonicalProviderKey, id]
    }
}

/// Response from GET /api/quota-windows.  `providerGroups` is additive and is
/// optional on decode so this remains compatible with the original response.
public struct QuotaResponse: Codable, Equatable, Sendable {
    public var generatedAt: String
    public var windows: [QuotaWindow]
    public var skipModelTypes: [SkipModelType]
    public var providerGroups: [QuotaProviderGroup]
    /// Batch-level producer identity when per-window fields are still absent.
    public var producerInstanceId: String?
    public var machine: String?

    public init(
        generatedAt: String,
        windows: [QuotaWindow] = [],
        skipModelTypes: [SkipModelType] = [],
        providerGroups: [QuotaProviderGroup] = [],
        producerInstanceId: String? = nil,
        machine: String? = nil
    ) {
        self.generatedAt = generatedAt
        self.windows = windows
        self.skipModelTypes = skipModelTypes
        self.providerGroups = providerGroups
        self.producerInstanceId = producerInstanceId
        self.machine = machine
    }

    private enum CodingKeys: String, CodingKey {
        case generatedAt, windows, skipModelTypes, providerGroups, producerInstanceId, machine
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        generatedAt = try container.decode(String.self, forKey: .generatedAt)
        var decodedWindows = try container.decode([QuotaWindow].self, forKey: .windows)
        skipModelTypes = try container.decodeIfPresent([SkipModelType].self, forKey: .skipModelTypes) ?? []
        providerGroups = try container.decodeIfPresent([QuotaProviderGroup].self, forKey: .providerGroups) ?? []
        let batchInstance = try container.decodeIfPresent(String.self, forKey: .producerInstanceId)
        let batchMachine = try container.decodeIfPresent(String.self, forKey: .machine)
        if batchInstance != nil || batchMachine != nil {
            decodedWindows = decodedWindows.map { window in
                var copy = window
                if let batch = batchInstance?.trimmingCharacters(in: .whitespacesAndNewlines), !batch.isEmpty,
                   copy.producerInstanceId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                    copy.producerInstanceId = batch
                }
                if let batch = batchMachine?.trimmingCharacters(in: .whitespacesAndNewlines), !batch.isEmpty,
                   copy.machine?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                    copy.machine = batch
                }
                return copy
            }
        }
        producerInstanceId = batchInstance
        machine = batchMachine
        windows = decodedWindows
    }
}

public enum QuotaFreshness: String, Sendable {
    case fresh
    case stale
    case awaitingRefresh
}

/// A window evaluated against a particular clock.  Freshness is never cached;
/// call `snapshot(now:)` again when the UI timer advances.
public struct QuotaWindowSnapshot: Equatable, Sendable {
    public let window: QuotaWindow
    public let remainingPercent: Double?
    public let status: QuotaWindowStatus
    public let freshness: QuotaFreshness
    public let observedAt: Date?
    /// The instant freshness was judged by:  the server's validated
    /// confirmation of this reading when it carries one, else the reading's
    /// own observation time (`observedAt`).
    ///
    /// The widget and the phone already judge a window by its confirmation
    /// when the server has confirmed the reading unchanged — a producer can
    /// confirm an allowance without taking a new sample — so a reading
    /// observed two days ago and confirmed five minutes ago is current
    /// there.  This snapshot judged by the observation alone, so the same
    /// row read stale on the Mac (Jet, seq 587).  The basis is the same
    /// validated confirmation the App Group writer stamps into the widget
    /// snapshot, so the surfaces cannot disagree about whether a row is
    /// current.
    ///
    /// Presentation age only:  `observedAt` still names when the reading
    /// was taken, and reading identity, history, reset text and alerts
    /// keep using it.
    ///
    /// The basis also takes the producer's liveness sighting into account:
    /// the server's top-level `confirmedAt` (a confirmation this snapshot
    /// previously only honoured through the widget sidecar) and a
    /// `producerLastSeenAt` whose status vouches for the reading (`ok` or
    /// `no_change`) both count, each validated the same way, and the
    /// latest of the candidates wins.  A producer that polls every fifteen
    /// minutes and finds its reading unchanged therefore keeps the row
    /// current without the reading ever looking newly measured.
    public let freshnessObservedAt: Date?
    public let resetAt: Date?
    /// When this window's producer was last seen alive, when the server
    /// reported it.  Presentation only, like `freshnessObservedAt`.
    public let producerLastSeenAt: Date?
    /// What that producer's newest sighting reported, when the server
    /// reported one.  See `QuotaWindow.producerStatus`.
    public let producerStatus: String?
    /// The producer is alive and its newest sighting says the current
    /// window has not started (`no_usage`), with that sighting still
    /// recent: the row is current, there is simply no activity to read
    /// yet, and the last real readings stand as readings of their own
    /// time.  When the sighting ages out, the ordinary rules judge the
    /// row again, so a producer that stops polling still goes stale.
    public let producerReportsNoUsage: Bool

    public var isFresh: Bool { freshness == .fresh }
    public var isStale: Bool { freshness == .stale }
    public var isAwaitingRefresh: Bool { freshness == .awaitingRefresh }
    public var isUnknown: Bool { remainingPercent == nil }

    /// Whether this window's allowance is spent.
    ///
    /// The one rule every surface asks, so "at its cap" cannot mean two
    /// different things in two places.  The reading decides whenever there is
    /// one: a number of zero is a spent allowance, and a number above zero is
    /// headroom — even when the window still carries an `isExhausted` flag,
    /// which `normalizedForExport` never clears and which would otherwise keep
    /// reporting a cap long after the allowance came back.
    ///
    /// With no reading at all, the provider's own word is the only evidence, so
    /// an explicit exhausted flag still counts.  With neither, the window is
    /// unreadable rather than spent, and it keeps the neutral track.
    public var isAtCap: Bool {
        if let remainingPercent { return QuotaCapRule.isAtCap(remainingPercent: remainingPercent) }
        return window.isExhausted
    }

    public init(window: QuotaWindow, now: Date = Date()) {
        let normalized = window.normalizedForExport()
        self.window = normalized
        self.observedAt = normalized.occurredDate
        let serverConfirmation = QuotaFreshnessRule.validConfirmation(
            normalized.confirmedDate,
            measuredAt: normalized.occurredDate,
            resetAt: normalized.resetDate,
            now: now)
        self.freshnessObservedAt = [normalized.widgetConfirmation(now: now),
                                    serverConfirmation,
                                    normalized.producerLivenessBasis(now: now),
                                    normalized.occurredDate]
            .compactMap { $0 }.max() ?? normalized.occurredDate
        self.resetAt = normalized.resetDate
        self.remainingPercent = normalized.boundedRemainingPercent
        self.status = normalized.status
        self.producerLastSeenAt = normalized.producerLastSeenDate
        self.producerStatus = normalized.producerStatus
        self.producerReportsNoUsage = normalized.producerStatus == "no_usage"
            && QuotaFreshnessRule.isReadingRecent(
                observedAt: normalized.producerLastSeenDate, now: now)

        let isAtCap = remainingPercent.map { QuotaCapRule.isAtCap(remainingPercent: $0) } ?? normalized.isExhausted
        let duration = resetAt.flatMap { end in
            ResetAlarmCadence.duration(
                token: normalized.window,
                label: normalized.label,
                providerKey: normalized.canonicalProviderKey,
                isSupplementaryVideoQuota: normalized.isSupplementaryVideoQuota,
                endingAt: end
            )
        }

        let isFreshReading = QuotaFreshnessRule.isFresh(
            observedAt: freshnessObservedAt,
            resetAt: resetAt,
            now: now,
            isAtCap: isAtCap,
            cadenceDuration: duration
        )

        if producerReportsNoUsage {
            // The producer is alive and the current window has not
            // started: the row is current with nothing to read yet, even
            // though the last reading's own period has rolled over.
            freshness = .fresh
        } else if let resetAt, resetAt <= now {
            freshness = .awaitingRefresh
        } else if isFreshReading {
            freshness = .fresh
        } else {
            freshness = .stale
        }
    }
}

public struct QuotaPlatformSection: Equatable, Sendable {
    public let providerKey: String
    public let providerLabel: String
    public let via: String?
    public let expected: Bool
    public let windows: [QuotaWindowSnapshot]
    /// Server-supplied brand-mark hint, when the backend manifest names one.
    /// `PlatformLogo` prefers this when present and falls back to the built-in
    /// resource map.  Nil for sections that never had a manifest entry.
    public let iconHint: String?

    public var isMissing: Bool { expected && windows.isEmpty }
    public var hasFreshReport: Bool {
        windows.contains { $0.isFresh && $0.remainingPercent != nil }
    }

    public init(
        providerKey: String,
        providerLabel: String,
        via: String? = nil,
        expected: Bool,
        windows: [QuotaWindowSnapshot],
        iconHint: String? = nil
    ) {
        self.providerKey = providerKey
        self.providerLabel = providerLabel
        self.via = via
        self.expected = expected
        self.windows = windows
        self.iconHint = iconHint
    }

    /// The window whose exhausted allowance caps this plan, and whose reset is
    /// therefore the one worth counting down to.
    ///
    /// A plan is capped when *any* of its real windows is at its cap, not when
    /// all of them are: Claude's weekly allowance being spent stops Claude
    /// working, whatever its 5-hour window still says.  That is the whole
    /// reason the popover used to show a green bar labelled 100% beside a plan
    /// that could not be used at all.
    ///
    /// Windows that cannot vouch for themselves are skipped: MiniMax's
    /// supplementary video quota and Codex's scoped Code Review and additional
    /// pools are allowances beside the subscription rather than the
    /// subscription, and a window with no reading reports no cap at all.  A
    /// plan whose only windows are skipped is not treated as capped.
    ///
    /// When several windows are spent, the one that resets last is the binding
    /// limit — the plan stays capped until that window recovers.
    ///
    /// Masked windows — a real number that must not be believed, which only the
    /// Antigravity pool grouper knows about — are filtered by the caller, in
    /// `DisplaySection.atCapWindow()`.
    public func atCapWindow() -> QuotaWindowSnapshot? {
        let facts = windows.map {
            QuotaCapRule.WindowFacts(
                id: $0.window.id,
                remainingPercent: $0.remainingPercent,
                resetAt: $0.resetAt,
                isFresh: $0.isFresh,
                isSupplementaryVideoQuota: $0.window.isSupplementaryVideoQuota,
                isScopedPoolAllowance: $0.window.isScopedPoolAllowance,
                isSubModelLimit: $0.window.isSubModelLimit
            )
        }
        guard let bindingIndex = QuotaCapRule.bindingWindowIndex(in: facts) else { return nil }
        return windows[bindingIndex]
    }

    /// Whether this plan is at its cap on any window it reports honestly.
    public var isAtCap: Bool { atCapWindow() != nil }
}

public extension QuotaResponse {
    /// Recomputes all timestamps and bounded percentages using `now`.
    func normalized(now: Date = Date()) -> QuotaResponse {
        var copy = self
        copy.windows = windows.map { $0.normalized() }
        copy.providerGroups = providerGroups.map { group in
            var groupCopy = group
            groupCopy.windows = group.windows.map { $0.normalized() }
            return groupCopy
        }
        return copy
    }

    /// The Grok subscription credits pool is reported twice: the local CLI
    /// reader files it under `grok`, while the fleet collector buckets the
    /// same payload as `xai:subscription`.  When both carry a subscription
    /// window, keep the fresher reading and drop the staler duplicate, so
    /// the two rows can never disagree about one pool.  Any other xAI
    /// window (API usage, a different cadence) is untouched.
    static func dedupedGrokSubscription(_ windows: [QuotaWindow]) -> [QuotaWindow] {
        // The one Grok credits pool, identified by exact component equality on the
        // window id.  Ids carry an optional source prefix
        // (`local-mac:grok:subscription`), so the canonical form is the last
        // two components: `<providerKey>:<token>`, each compared in full.
        // `grok:legacy:subscription` names a different window and is not the
        // pool; `xai:api-monthly` is not the pool either.
        //
        // A window the unified subscription pool filled in is not a second
        // report of the pool: it is the pool's own participant row.  The
        // Grok row and the xAI row of one shared pool then tie on time, and
        // the tie used to drop one of them from the dashboard, taking the
        // live reading with it.  The pool's rows are left alone here, and
        // the two collectors' own reports are still deduped.
        func isPool(_ window: QuotaWindow) -> Bool {
            guard window.sharedPoolOrigin == nil else { return false }
            // A pulled id wraps the bucket in its producer's scope
            // (`["producer","<id>","xai:subscription"]`); the bucket is what
            // names the pool (CC-236).  The fleet also files the Grok
            // credits payload under the xAI key with bucket
            // `grok:subscription`, which `UnifiedSubscriptionPool.isPoolWindow`
            // already accepts.  Comparing the bucket's provider segment to
            // `canonicalProviderKey` missed that copy, so a local grok
            // window and the fleet xAI copy of the same pool both survived.
            guard UnifiedSubscriptionPool.isPoolWindow(window) else { return false }
            return UnifiedSubscriptionPool.bucketId(of: window.id)
                .split(separator: ":")
                .last == "subscription"
        }
        // The fleet's filing of the Grok credits payload under the xAI key
        // (bucket `grok:subscription`) is the xAI row's own live reading:
        // this Mac reads no xAI quota itself.  It drops a staler local grok
        // duplicate, but a local grok reading that is as fresh or fresher
        // never drops it, or the xAI row is left with no reading at all a
        // minute after the refresh filled it (FleetRowSourceTests, owner
        // 2026-10-23).  The fleet's live reading wins over the file poll.
        func isFleetGrokFiling(_ window: QuotaWindow) -> Bool {
            guard window.canonicalProviderKey == "xai" else { return false }
            let parts = UnifiedSubscriptionPool.bucketId(of: window.id).split(separator: ":")
            return parts.count >= 2
                && parts[parts.count - 2] == "grok"
                && parts[parts.count - 1] == "subscription"
        }
        guard let grokIndex = windows.firstIndex(where: { isPool($0) && $0.canonicalProviderKey == "grok" })
        else { return windows }
        let grokDate = windows[grokIndex].occurredDate ?? .distantPast
        guard let xaiIndex = windows.firstIndex(where: {
            isPool($0) && $0.canonicalProviderKey == "xai"
                && !(isFleetGrokFiling($0) && ($0.occurredDate ?? .distantPast) <= grokDate)
        })
        else { return windows }
        let xaiDate = windows[xaiIndex].occurredDate ?? .distantPast
        var copy = windows
        copy.remove(at: grokDate >= xaiDate ? xaiIndex : grokIndex)
        return copy
    }

    /// Returns the stable native dashboard order, followed by future provider
    /// keys supplied by the server.  Missing expected providers are explicit.
    ///
    /// Server-first: every provider the manifest lists drives both the section
    /// order and its label.  The hardcoded `QuotaProviders.expected` list only
    /// runs when the server returns an empty `providerGroups` array — i.e. the
    /// offline fallback / pre-manifest backend path.  That branch is kept as a
    /// safety net for first-launch installs before a sync has completed.
    func platformSections(now: Date = Date()) -> [QuotaPlatformSection] {
        // Collect every reading the response carries, then dedupe once over
        // the whole collection.  Dedupe before the provider groups are
        // merged would drop the fleet `xai:subscription` only for a group to
        // hand back the same duplicate moments later — the one disagreement
        // this dedupe exists to remove, reached by the additive manifest path.
        var collected = windows.map { $0.normalized() }
        // Older responses may not have top-level windows but do have the
        // additive provider groups.  Fill only absent IDs to avoid duplicates.
        var seen = Set(collected.map { "\($0.canonicalProviderKey):\($0.id)" })
        for group in providerGroups {
            for window in group.windows.map({ $0.normalized() }) where seen.insert("\(window.canonicalProviderKey):\(window.id)").inserted {
                collected.append(window)
            }
        }
        let normalizedWindows = Self.dedupedGrokSubscription(collected)
        // A provider whose every reading the dedupe removed is not missing:
        // its one pool is shown on the other row.  Keep it out of the
        // sections, or its expected-provider entry renders an empty card
        // ("Quota unavailable") beside the row that carries the reading.
        let emptiedByDedupe = Set(collected.map(\.canonicalProviderKey))
            .subtracting(normalizedWindows.map(\.canonicalProviderKey))
        var grouped = Dictionary<String, [QuotaWindow]>(minimumCapacity: normalizedWindows.count)
        for window in normalizedWindows {
            grouped[window.canonicalProviderKey, default: []].append(window)
        }

        // Build the manifest view: key, label, via, expected, iconHint, and
        // sort order, keyed by canonical key.  Groups that canonicalize to
        // the same key merge onto one entry (first-seen fields win) instead
        // of producing two sections with the same providerKey.  Future keys
        // without a manifest entry still cannot collide with a
        // canonicalized form.
        var manifest: [(key: String, label: String, labelFromServer: Bool, via: String?, expected: Bool, iconHint: String?, sortOrder: Int?)] = []
        if providerGroups.isEmpty {
            // OFFLINE FALLBACK: server returned no provider groups.  Use the
            // bundled list as the only source of order/labels.  An admin who
            // adds a provider must ship it through the server manifest, not by
            // editing this list.
            for provider in QuotaProviders.expected {
                manifest.append((provider.key, provider.label, false, provider.via, true, nil, 0))
            }
        } else {
            // Server-first: the manifest is authoritative.  Iterate in the
            // server-supplied array order (it already arrives sorted by
            // sortOrder), merging groups that canonicalize to the same key
            // (e.g. two `via == "antigravity"` groups fold onto
            // "google-antigravity") onto the first entry instead of emitting
            // duplicate sections with the same providerKey.  Fields the
            // first entry lacked are filled in from the later group; a
            // non-empty server label in a later group also replaces the
            // hardcoded fallback the entry carried when its own group
            // omitted the label.
            var manifestIndex: [String: Int] = [:]
            for group in providerGroups {
                let key = QuotaProviders.canonicalKey(provider: group.provider, providerKey: nil, via: group.via)
                guard !QuotaProviders.hidden.contains(key) else { continue }
                if let existing = manifestIndex[key] {
                    var entry = manifest[existing]
                    let serverLabel = group.providerLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !entry.labelFromServer, !serverLabel.isEmpty {
                        entry.label = serverLabel
                        entry.labelFromServer = true
                    }
                    entry.via = entry.via ?? group.via
                    entry.expected = entry.expected || group.expected
                    entry.iconHint = entry.iconHint ?? group.iconHint
                    entry.sortOrder = entry.sortOrder ?? group.sortOrder
                    manifest[existing] = entry
                } else {
                    manifestIndex[key] = manifest.count
                    let trimmed = group.providerLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                    let label = trimmed.isEmpty ? QuotaProviders.label(for: key) : trimmed
                    manifest.append((key, label, !trimmed.isEmpty, group.via, group.expected, group.iconHint, group.sortOrder))
                }
            }
            // Re-sort only when at least one group actually supplied a
            // `sortOrder`.  A Phase-1 backend emits `providerGroups` with no
            // `sortOrder` at all; a tiebreak over all-zero orders would reorder
            // the dashboard alphabetically by label, contradict the documented
            // server order, and make the curated `QuotaProviders.expected`
            // order unreachable.  With no `sortOrder` anywhere, the server's
            // array order stands.
            if manifest.contains(where: { $0.sortOrder != nil }) {
                manifest.sort { lhs, rhs in
                    let l = lhs.sortOrder ?? 0
                    let r = rhs.sortOrder ?? 0
                    if l != r { return l < r }
                    return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
                }
            }
        }

        var sections: [QuotaPlatformSection] = []
        for entry in manifest where !emptiedByDedupe.contains(entry.key) {
            sections.append(makeSection(key: entry.key, label: entry.label, via: entry.via, expected: entry.expected, iconHint: entry.iconHint, grouped: grouped, now: now))
        }

        // Future keys: windows whose canonical key is in neither the manifest
        // nor the hidden set.  These still need a section, with the server's
        // group label winning over the hardcoded one.
        let knownKeys = Set(manifest.map(\.key))
        let futureKeys = grouped.keys.filter { key in
            !QuotaProviders.hidden.contains(key) && !knownKeys.contains(key)
        }.sorted()
        for key in futureKeys {
            let group = providerGroups.first { QuotaProviders.canonicalKey(provider: $0.provider, providerKey: nil, via: $0.via) == key }
            let groupLabel = group?.providerLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = groupLabel?.isEmpty == false ? groupLabel! : QuotaProviders.label(for: key)
            sections.append(makeSection(key: key, label: label, via: group?.via, expected: false, iconHint: group?.iconHint, grouped: grouped, now: now))
        }
        return sections
    }

    private func makeSection(
        key: String,
        label: String,
        via: String?,
        expected: Bool,
        iconHint: String? = nil,
        grouped: [String: [QuotaWindow]],
        now: Date
    ) -> QuotaPlatformSection {
        let reports = (key == "google-antigravity"
            ? AntigravityQuotaGroups.normalize(grouped[key] ?? [], includeMissing: true)
            : grouped[key] ?? [])
        let snapshots = reports.map { QuotaWindowSnapshot(window: $0, now: now) }
            .sorted { left, right in
                if key == "google-antigravity" { return left.window.id < right.window.id }
                // Cadence order: shorter periods (e.g. 5-hour) precede longer periods (e.g. weekly) across all platforms.
                let lPeriod = ResetAlarmCadence.periodSeconds(token: left.window.window, label: left.window.label)
                let rPeriod = ResetAlarmCadence.periodSeconds(token: right.window.window, label: right.window.label)
                if let lp = lPeriod, let rp = rPeriod, lp != rp {
                    return lp < rp
                }
                if lPeriod != nil && rPeriod == nil { return true }
                if lPeriod == nil && rPeriod != nil { return false }

                // Fresh low remaining values are actionable.  Stale and
                // awaiting-refresh values stay after fresh values and do not
                // compete with a real percentage.
                if left.isFresh != right.isFresh { return left.isFresh }
                if left.isFresh, left.remainingPercent != right.remainingPercent {
                    switch (left.remainingPercent, right.remainingPercent) {
                    case let (l?, r?): return l < r
                    case (_?, nil): return true
                    case (nil, _?): return false
                    default: break
                    }
                }
                return left.window.label.localizedCaseInsensitiveCompare(right.window.label) == .orderedAscending
            }
        return QuotaPlatformSection(providerKey: key, providerLabel: label, via: via, expected: expected, windows: snapshots, iconHint: iconHint)
    }
}

private extension QuotaWindow {
    func normalized() -> QuotaWindow {
        var copy = self
        copy.providerKey = canonicalProviderKey
        copy.providerLabel = providerLabel ?? QuotaProviders.label(for: copy.providerKey ?? copy.provider)
        copy.remainingPercent = boundedRemainingPercent
        copy.remainingUnknown = copy.remainingPercent == nil
        return copy
    }
}

/// Memoizes parsed ISO-8601 instants.
///
/// Parsing one instant is not cheap.  `ISO8601DateFormatter` builds a fresh
/// ICU calendar for every call, and ICU loads — then tears down — its
/// date-format symbol tables from resources each time, which is what a hang
/// capture shows as `icu::DateFormatSymbols::loadAllSymbols` underneath
/// `udat_parseCalendar`.
///
/// Every window is parsed four times per `platformSections` call: twice for
/// the snapshot, and twice more in `normalizedForExport`.  `displaySections`
/// is a computed property, so each of its readers recomputed the whole set,
/// and the main thread paid that cost thousands of times per view update.
/// That is what pushed it past two seconds and produced the "App hanging for
/// at least 2000 ms" reports.
///
/// The same instants are parsed over and over, so the results are memoized.
/// The cache is bounded, and the lock also keeps the two shared formatters
/// off concurrent callers, because `ISO8601DateFormatter` is not itself
/// thread-safe.
final class ISO8601DateMemo: @unchecked Sendable {
    static let shared = ISO8601DateMemo()

    private let lock = NSLock()
    private var cache: [String: Date] = [:]
    /// Bounded, so a long-lived menu bar app cannot grow the cache forever.
    private let cacheLimit = 1024

    /// How many instants were actually parsed.  A test reads this to prove
    /// the memo works rather than trusting the comment above it.
    private(set) var parseCount = 0

    func date(from value: String) -> Date? {
        guard !value.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[value] { return hit }
        let parsed = ISO8601DateMemo.fractional.date(from: value)
            ?? ISO8601DateMemo.standard.date(from: value)
        parseCount += 1
        if let parsed {
            if cache.count >= cacheLimit { cache.removeAll(keepingCapacity: true) }
            cache[value] = parsed
        }
        return parsed
    }

    /// Test hook: drops every memoized instant.
    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        cache.removeAll()
    }

    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let standard: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}

private enum ISO8601Date {
    static func parse(_ value: String) -> Date? {
        ISO8601DateMemo.shared.date(from: value)
    }
}

enum QuotaProviders {
    struct Expected {
        let key: String
        let label: String
        let via: String?
    }

    // deepseek is retired as a quota provider (no local reader ever existed for it);
    // hidden also drops any server-pulled window that still canonicalizes to it.
    static let hidden: Set<String> = ["windsurf", "deepseek", "gemini-cli"]

    static let expected: [Expected] = [
        Expected(key: "anthropic", label: "Claude", via: nil),
        Expected(key: "openai", label: "Codex", via: nil),
        Expected(key: "google-antigravity", label: "Antigravity", via: "antigravity"),
        Expected(key: "cursor", label: "Cursor", via: nil),
        Expected(key: "github-copilot", label: "GitHub Copilot", via: nil),
        Expected(key: "xai", label: "xAI", via: nil),
        Expected(key: "grok", label: "Grok", via: nil),
        Expected(key: "grok-bot", label: "Grok Bot", via: "cursor"),
        Expected(key: "minimax", label: "MiniMax", via: nil),
        Expected(key: "muse-assist", label: "Muse Assist", via: nil),
        Expected(key: "muse-code", label: "Muse Code", via: nil),
        Expected(key: "kimi", label: "Kimi", via: nil),
        Expected(key: "zcode", label: "ZCode", via: nil),
    ]

    // Recognize these windows without creating permanent "no report" rows for
    // users who have not opted into their local readers.
    static let optionalTokenPlanLabels: [String: String] = [
        "alibaba-token-plan": "Alibaba Token Plan",
        "alibaba-coding-plan": "Alibaba Coding Plan",
        "mimo-token-plan": "Xiaomi MiMo Token Plan",
        "opencode-go": "OpenCode Go",
    ]

    static func canonicalKey(provider: String, providerKey: String?, via: String?) -> String {
        if let viaLower = via?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            if viaLower == "antigravity" {
                return "google-antigravity"
            }
            if viaLower == "assist" || viaLower == "assistant" {
                return "muse-assist"
            }
            if viaLower == "code" {
                return "muse-code"
            }
        }
        let raw = (providerKey?.isEmpty == false ? providerKey! : provider)
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let aliases: [String: String] = [
            "anthropic": "anthropic", "claude": "anthropic", "claude-code": "anthropic", "claude.ai": "anthropic",
            "openai": "openai", "openai-codex": "openai", "codex": "openai",
            "google": "google-antigravity", "google-antigravity": "google-antigravity", "antigravity": "google-antigravity", "antigravity-cli": "google-antigravity", "gemini": "google-antigravity",
            "cursor": "cursor",
            "xai": "xai", "x-ai": "xai", "grok-build": "xai",
            "grok": "grok", "grok-cli": "grok",
            "grok-bot": "grok-bot", "grok bot": "grok-bot", "grokbot": "grok-bot",
            "minimax": "minimax", "minimax-code": "minimax",
            "muse-assist": "muse-assist", "muse assist": "muse-assist", "muse_assist": "muse-assist", "muse-assistant": "muse-assist", "muse assistant": "muse-assist",
            "muse-code": "muse-code", "muse code": "muse-code", "muse_code": "muse-code",
            // `muse` is what `subscription-status-cli` reports, and its windows
            // are "Additional tokens" / "Free weekly limit" -- Muse Assist, per
            // the owner 2026-10-09.  It was aliased to `muse-code` here, which
            // filed every Assist reading under Muse Code: both rows then showed
            // "no report" while the data sat in the handoff, correctly formed.
            "muse": "muse-assist", "muse-cli": "muse-assist", "muse-sdk": "muse-assist",
            "kimi": "kimi", "moonshot": "kimi", "moonshot-ai": "kimi",
            "zcode": "zcode", "z.ai": "zcode", "z-ai": "zcode", "zai": "zcode", "glm": "zcode", "glm-coding": "zcode",
            "gemini-cli": "gemini-cli",
            "copilot": "github-copilot", "github-copilot": "github-copilot", "github_copilot": "github-copilot",
            "windsurf": "windsurf", "codeium": "windsurf",
        ]
        return aliases[raw] ?? raw
    }

    static func label(for key: String) -> String {
        expected.first(where: { $0.key == key })?.label ?? optionalTokenPlanLabels[key] ?? key
    }
}

/// Public aliases mirror the web quota projection helpers while retaining the
/// optional additive provider identity fields used by the native client.
public let expectedQuotaProviderKeys: [String] = QuotaProviders.expected.map(\.key)
public let EXPECTED_QUOTA_PROVIDERS: [String] = expectedQuotaProviderKeys

/// Providers that may show an actual fleet reading without requiring a
/// permanent placeholder on devices that have not configured the reader.
public let fleetFallbackQuotaProviderKeys: [String] =
    expectedQuotaProviderKeys + QuotaProviders.optionalTokenPlanLabels.keys.sorted()

public func quotaProviderKey(_ provider: String, providerKey: String? = nil, via: String? = nil) -> String {
    QuotaProviders.canonicalKey(provider: provider, providerKey: providerKey, via: via)
}

public func quotaProviderLabel(_ provider: String, providerKey: String? = nil, via: String? = nil) -> String {
    QuotaProviders.label(for: quotaProviderKey(provider, providerKey: providerKey, via: via))
}

public func quotaProviderVia(_ provider: String, providerKey: String? = nil, via: String? = nil) -> String? {
    if let via, !via.isEmpty { return via }
    return quotaProviderKey(provider, providerKey: providerKey, via: via) == "google-antigravity" ? "antigravity" : nil
}

// MARK: - Window Pacing & Timespan Calculations

public struct WindowPacing: Equatable, Sendable {
    public let durationSeconds: TimeInterval
    public let elapsedSeconds: TimeInterval
    public let timeElapsedPercent: Double // 0.0 - 100.0
    public let quotaUsedPercent: Double // 0.0 - 100.0
    public let isUnderCapPace: Bool
    public let paceRatio: Double
    public let timeElapsedLabel: String
    public let resetLabel: String
    public let paceDescription: String

    public static func calculate(
        windowToken: String?,
        windowLabel: String,
        resetAt: Date?,
        remainingPercent: Double?,
        now: Date = Date(),
        periodStart: Date? = nil,
        providerKey: String? = nil,
        isSupplementaryVideoQuota: Bool = false,
        calendar: Calendar = QuotaPeriod.billingCalendar
    ) -> WindowPacing? {
        guard let resetAt, let remainingPercent else { return nil }
        // The same span the elapsed-time marker draws, so the bar and its
        // "Day 3 of 7" caption can never disagree: an explicit start wins, and a
        // monthly window is a calendar month rather than a flat 30 days.
        guard let span = QuotaPeriodSpan.resolve(
            token: windowToken,
            label: windowLabel,
            resetAt: resetAt,
            explicitStart: periodStart,
            providerKey: providerKey,
            isSupplementaryVideoQuota: isSupplementaryVideoQuota,
            calendar: calendar
        ) else {
            return nil
        }
        let durationSeconds = span.duration
        guard durationSeconds > 0 else { return nil }

        let windowStart = span.start
        let elapsed = max(0, min(durationSeconds, now.timeIntervalSince(windowStart)))
        let timePercent = min(100, max(0, (elapsed / durationSeconds) * 100))
        let usedPercent = min(100, max(0, 100 - remainingPercent))

        let remainingSeconds = max(0, resetAt.timeIntervalSince(now))
        let isUnderCap = usedPercent <= (timePercent + 5.0) // 5% grace buffer

        let timeElapsedLabel: String
        if durationSeconds >= 86400 * 6 { // Weekly / 7-day
            let elapsedDays = Int(ceil(elapsed / 86400))
            let totalDays = Int(round(durationSeconds / 86400))
            timeElapsedLabel = "Day \(max(1, elapsedDays)) of \(totalDays)"
        } else if durationSeconds >= 86400 { // Daily / 24-hour
            let elapsedHours = Int(elapsed / 3600)
            timeElapsedLabel = "\(elapsedHours)h of 24h elapsed"
        } else { // 5-hour, 1-hour, etc.
            let elapsedHours = Int(elapsed / 3600)
            let elapsedMins = Int((elapsed.truncatingRemainder(dividingBy: 3600)) / 60)
            if elapsedHours > 0 {
                timeElapsedLabel = "\(elapsedHours)h \(elapsedMins)m elapsed"
            } else {
                timeElapsedLabel = "\(elapsedMins)m elapsed"
            }
        }

        let resetLabel: String
        let remMinutes = max(1, Int(ceil(remainingSeconds / 60)))
        if remMinutes >= 1440 {
            resetLabel = "Resets in \(remMinutes / 1440)d \((remMinutes % 1440) / 60)h"
        } else if remMinutes >= 60 {
            resetLabel = "Resets in \(remMinutes / 60)h \(remMinutes % 60)m"
        } else {
            resetLabel = "Resets in \(remMinutes)m"
        }

        let paceRatio = timePercent > 0 ? (usedPercent / timePercent) : 1.0
        let paceDescription: String
        if usedPercent == 0 {
            paceDescription = "0% used · Fully available"
        } else if isUnderCap {
            paceDescription = "On track · \(Int(usedPercent.rounded()))% used at \(Int(timePercent.rounded()))% of window"
        } else {
            paceDescription = "Ahead of pace · \(Int(usedPercent.rounded()))% used at \(Int(timePercent.rounded()))% of window"
        }

        return WindowPacing(
            durationSeconds: durationSeconds,
            elapsedSeconds: elapsed,
            timeElapsedPercent: timePercent,
            quotaUsedPercent: usedPercent,
            isUnderCapPace: isUnderCap,
            paceRatio: paceRatio,
            timeElapsedLabel: timeElapsedLabel,
            resetLabel: resetLabel,
            paceDescription: paceDescription
        )
    }

    /// The loose parser's answer, in seconds.
    ///
    /// It comes from the shared resolver, `ResetAlarmCadence.resolve`, so the
    /// prose that names a period reads the same way here as it does beside the
    /// Mac's caption, the phone's marker and the widget's marker (owner,
    /// Oct-22-2026).
    public static func parseDurationSeconds(token: String?, label: String) -> TimeInterval? {
        guard let period = ResetAlarmCadence.resolve(token: token, label: label) else { return nil }
        return ResetAlarmCadence.seconds(for: period)
    }
}

public extension QuotaWindowSnapshot {
    func pacing(now: Date = Date(), calendar: Calendar = QuotaPeriod.billingCalendar) -> WindowPacing? {
        WindowPacing.calculate(
            windowToken: window.window,
            windowLabel: window.label,
            resetAt: resetAt,
            remainingPercent: remainingPercent,
            now: now,
            periodStart: window.periodStartDate,
            providerKey: window.canonicalProviderKey,
            isSupplementaryVideoQuota: window.isSupplementaryVideoQuota,
            calendar: calendar
        )
    }
}

// MARK: - Billing Renewal

/// The Renewal Date field is a free-text override.  When the owner has not
/// typed one, a platform that actually reports a billing-cycle end (Cursor's
/// `billingCycleEnd`) fills it in.  A 5-hour or weekly quota reset is not a
/// plan renewal, so those windows are ignored.
public enum BillingRenewal {
    public static func text(
        for windows: [QuotaWindow],
        now: Date = Date(),
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String? {
        let dates = windows.compactMap { window -> Date? in
            guard window.window == "billing-cycle" else { return nil }
            return window.resetDate
        }
        guard let date = dates.filter({ $0 > now }).min() ?? dates.max() else { return nil }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter.string(from: date)
    }
}
