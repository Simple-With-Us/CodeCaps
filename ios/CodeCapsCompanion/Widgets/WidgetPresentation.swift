import Foundation
import SwiftUI

/// Sentence gap conforming to fleet-wide rule: two visible spaces between sentences.
public let widgetSentenceGap = "\u{00A0} "

/// Single quota allowance window represented in a widget.
public struct WidgetWindowItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let cadence: String
    public let remainingPercent: Double?
    public let absoluteRemaining: Double?
    public let resetAt: Date?
    public let isExhausted: Bool
    public let isMasked: Bool
    public let observedAt: Date?
    public let confirmedAt: Date?
    /// When the server last sighted this window's producer, and what that
    /// producer reported then (wire `producerLastSeenAt` / `producerStatus`,
    /// attached by Usage Monitor's projection from its liveness records).  A
    /// producer that keeps reporting an unchanged reading — or that reports
    /// it measured no usage in the current period — is alive, so its
    /// sighting vouches for the reading the way a confirmation does.  Nil in
    /// payloads recorded before the widget carried them.
    public let producerLastSeenAt: Date?
    public let producerStatus: String?
    /// True when the window is the extra allowance of another window on the
    /// same plan.  The label cannot answer this:  an extra allowance is
    /// rewritten into the same "Other limit" copy every unknown window gets,
    /// so the identity travels with the window.
    public let isExtraAllowance: Bool
    /// True when the window is a provider's supplementary video allowance
    /// beside the plan rather than inside it.  The identity is captured at
    /// construction from the wire fields (model id, model type, wire label):
    /// the display label cannot answer it, because the label rewrite drops
    /// the video tokens - a "Hailuo" daily arrives here as "1d window"
    /// (Kody review, PR #367).
    public let isSupplementaryVideoQuota: Bool
    /// True when the window is a per-model detail beside the plan (Anthropic's
    /// Fable, Antigravity's Argon) rather than one of the plan's own meters.
    /// The identity is captured at construction from the wire fields, for the
    /// same reason the video identity is:  the display label rewrite happens
    /// here, after the question has to be answered.
    public let isModelDetail: Bool
    /// Short distinguishing label for a bar when two bars share one cadence
    /// token (e.g. two "7d" bars).  "Free weekly limit" reads "weekly",
    /// "Additional tokens" reads "additional".  Empty when the row needs no
    /// qualifier.
    ///
    /// Owner 2026-10-21: the qualifier previously returned the hyphenated
    /// cadence form ("7-day", "5-hour", "1-month") and sat beside the
    /// cadence token in the same caption row, which made a `7d 7-day`
    /// duplicate on the Antigravity weekly row.  Short nouns that do not
    /// repeat the cadence are kept here, so two 7-day bars read "weekly" /
    /// "additional" (owner, 2026-10-21).
    ///
    /// The qualifier is resolved by the platform item that owns the sibling
    /// windows, because a lone bar printing "7d weekly" says the same thing
    /// twice (owner 2026-10-21).
    private let explicitBarQualifier: String
    private var generatedBarQualifier = ""
    public var barQualifier: String {
        explicitBarQualifier.isEmpty ? generatedBarQualifier : explicitBarQualifier
    }
    /// The producer's own window token, exactly as it arrived, or nil when the
    /// payload carried none.  The formatted cadence cannot stand in for it:  a
    /// billing cycle reads "1-month" like a monthly quota meter does, and only
    /// the token says which one it was.
    public let rawWindowToken: String?
    /// The wire label, exactly as it arrived, or nil when the item was built
    /// in code rather than parsed.  Cadence classification reads this, not the
    /// display copy:  the rewrite turns "general (interval window)" into
    /// "1-day window" and the interval wording the shared short/long rule
    /// needs is gone by pairing time (CC-223).
    public let wireLabel: String?
    /// The unit the allowance is counted in, when the payload names one
    /// ("USD", "credits", "requests").  A currency unit means the window is a
    /// money meter rather than a quota meter.
    public let quotaUnit: String?

    public init(
        id: String,
        label: String,
        cadence: String,
        remainingPercent: Double?,
        resetAt: Date?,
        isExhausted: Bool = false,
        isMasked: Bool = false,
        observedAt: Date? = nil,
        confirmedAt: Date? = nil,
        producerLastSeenAt: Date? = nil,
        producerStatus: String? = nil,
        barQualifier: String = "",
        isExtraAllowance: Bool = false,
        isSupplementaryVideoQuota: Bool = false,
        isModelDetail: Bool = false,
        absoluteRemaining: Double? = nil,
        rawWindowToken: String? = nil,
        wireLabel: String? = nil,
        quotaUnit: String? = nil
    ) {
        self.id = id
        self.label = label
        self.cadence = cadence
        self.remainingPercent = remainingPercent
        self.absoluteRemaining = absoluteRemaining
        self.resetAt = resetAt
        self.isExhausted = isExhausted
        self.isMasked = isMasked
        self.observedAt = observedAt
        self.confirmedAt = confirmedAt
        self.producerLastSeenAt = producerLastSeenAt
        self.producerStatus = producerStatus
        self.explicitBarQualifier = barQualifier
        self.rawWindowToken = rawWindowToken
        self.wireLabel = wireLabel
        self.quotaUnit = quotaUnit
        self.isExtraAllowance = isExtraAllowance
        self.isSupplementaryVideoQuota = isSupplementaryVideoQuota
        self.isModelDetail = isModelDetail
    }

    /// Whether the reading is old enough that the widget says when it was
    /// taken instead of pretending it is current.
    ///
    /// The rule is the shared one, `QuotaFreshnessRule`, so the widget ages a
    /// reading the way the Mac's dashboard and the cap rule do.
    public func isStale(now: Date = Date()) -> Bool {
        guard observedAt != nil else { return false }
        if producerReportsNoUsage(now: now) { return false }
        return !QuotaFreshnessRule.isReadingRecent(observedAt: freshnessObservation(now: now), now: now)
    }

    /// Whether this window's reading is recent enough to believe, by the shared
    /// rule the Mac's dashboard number and the cap rule use.
    ///
    /// A window whose reset has already passed is waiting for a fresh reading,
    /// so its old number says nothing about the plan now.
    public func isFresh(now: Date = Date()) -> Bool {
        if producerReportsNoUsage(now: now) { return true }
        return QuotaFreshnessRule.isFresh(observedAt: freshnessObservation(now: now), resetAt: resetAt, now: now)
    }

    /// The instant freshness is judged by:  the newest of the validated
    /// confirmation and the producer-liveness basis, else the reading's own
    /// observation time.  Internal rather than fileprivate so the widget's
    /// detail view dates its staleness cue by the same basis `isFresh` and
    /// `isStale` use, instead of the raw observation time, which could print
    /// a stale cue under a row the widget itself calls fresh.
    func freshnessObservation(now: Date) -> Date? {
        var candidates: [Date] = []
        if let confirmation = QuotaFreshnessRule.validConfirmation(
            confirmedAt, measuredAt: observedAt, resetAt: resetAt, now: now) {
            candidates.append(confirmation)
        }
        if let liveness = producerLivenessBasis(now: now) {
            candidates.append(liveness)
        }
        return candidates.max() ?? observedAt
    }

    /// The freshness basis a producer sighting contributes, mirroring
    /// QuotaCore's `QuotaWindowSnapshot`:  only a sighting whose producer
    /// reported the reading measured (`ok`) or unchanged (`no_change`)
    /// vouches for it, and only when the sighting is not older than the
    /// reading itself and not in the future — the same validation a widget
    /// confirmation gets.
    fileprivate func producerLivenessBasis(now: Date) -> Date? {
        guard let producerStatus, producerStatus == "ok" || producerStatus == "no_change"
        else { return nil }
        return QuotaFreshnessRule.validConfirmation(
            producerLastSeenAt, measuredAt: observedAt, resetAt: resetAt, now: now)
    }

    /// Whether the producer has been sighted recently reporting it measured
    /// nothing in this window's current period.  That report is itself
    /// current information about the window — the producer is alive and the
    /// allowance is untouched — so the row is current however old the last
    /// numeric reading is.  Mirrors QuotaCore's
    /// `QuotaWindowSnapshot.producerReportsNoUsage`, so the widget and the
    /// Mac answer the same question about one account the same way.
    public func producerReportsNoUsage(now: Date = Date()) -> Bool {
        producerStatus == "no_usage"
            && QuotaFreshnessRule.isReadingRecent(observedAt: producerLastSeenAt, now: now)
    }

    /// Whether this window's reading is newer than another's, so the fresher
    /// one wins the place in a row.
    public func isFresher(than other: WidgetWindowItem, now: Date = Date()) -> Bool {
        let mineFresh = isFresh(now: now)
        let theirsFresh = other.isFresh(now: now)
        if mineFresh != theirsFresh { return mineFresh }
        return (observedAt ?? .distantPast) > (other.observedAt ?? .distantPast)
    }

    public var displayPercent: String {
        if !isMasked, remainingPercent == nil, let count = absoluteRemaining, count.isFinite, count >= 0 {
            return "\(count.formatted(.number.precision(.fractionLength(0...2)))) left"
        }
        return WidgetPresentation.displayPercent(percent: remainingPercent, isMasked: isMasked)
    }

    /// A count without a known denominator is available quantity, not a percentage.
    public var isCountOnly: Bool {
        !isMasked && remainingPercent == nil && absoluteRemaining?.isFinite == true && (absoluteRemaining ?? -1) >= 0
    }

    public var statusColor: Color {
        if isCountOnly { return (absoluteRemaining ?? 0) > 0 ? .primary : WidgetPresentation.statusColor(percent: 0, isMasked: false) }
        return WidgetPresentation.statusColor(percent: remainingPercent, isMasked: isMasked)
    }

    public func countdown(now: Date = Date()) -> String {
        WidgetPresentation.formatCountdown(resetAt: resetAt, now: now)
    }

    /// Compact cadence token for the caption under a bar: `5h`, `7d`, `1m`.
    public var cadenceToken: String {
        let token = WidgetPresentation.shortCadence(cadence: cadence, label: label)
        return token == "+" ? (isExtraAllowance ? "Extra" : "Limit") : token
    }

    /// The caption this window's bar prints.
    ///
    /// The caption carries the qualifier,  so a surface that renders it cannot leave
    /// the qualifier out:  a caption built from the window and a caption built
    /// without it are different values,  and only the first one names the sibling.
    public var caption: QuotaWindowCaption {
        // One timestamp for both forms,  and the compact form derived from the
        // same filtered answer as the full line:  resetCaption blanks a past
        // reset,  so its compact partner must blank with it rather than print
        // a bare "due"  - and both must agree across a minute boundary.
        let now = Date()
        let reset = resetCaption(now: now)
        return QuotaWindowCaption(
            token: cadenceToken,
            qualifier: barQualifier,
            resetCaption: reset,
            compactResetCaption: reset.isEmpty ? "" : countdown(now: now)
        )
    }

    /// A copy of this window that prints the given qualifier in its caption
    /// row.  The platform item calls this once it knows the sibling windows.
    fileprivate func resolvingBarQualifier(_ qualifier: String) -> WidgetWindowItem {
        var copy = self
        copy.generatedBarQualifier = qualifier
        return copy
    }

    /// `Resets in 12d 22m`, or an empty string when the provider reports no reset.
    public func resetCaption(now: Date = Date()) -> String {
        WidgetPresentation.resetCaption(resetAt: resetAt, now: now)
    }

    /// How far through its period the window is, 0...1, or nil when the period
    /// is unknown.
    ///
    /// The shared resolver answers, the same one the Mac's caption and the
    /// Mac's marker ask, so the marker on a widget bar is drawn for the period
    /// the caption beside it names.
    public func elapsedFraction(now: Date = Date()) -> Double? {
        guard let resetAt else { return nil }
        guard let period = ResetAlarmCadence.resolve(token: cadence, label: label),
              let start = ResetAlarmCadence.start(of: period, endingAt: resetAt) else { return nil }
        let duration = resetAt.timeIntervalSince(start)
        guard duration > 0 else { return nil }
        let elapsed = now.timeIntervalSince(start)
        return min(1.0, max(0.0, elapsed / duration))
    }
}

/// Overarching platform section represented in a widget.
public struct WidgetPlatformItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let providerKey: String
    public let title: String
    public let subtitle: String
    public let remainingPercent: Double?
    public let resetAt: Date?
    public let isExhausted: Bool
    public let isMasked: Bool
    public let windows: [WidgetWindowItem]
    /// Server-supplied icon hint (Phase 2 backend manifest).  When nil the
    /// widget falls back to its built-in logo map (Phase 1 behaviour).
    public let iconHint: String?
    /// Server-supplied fallback window label (Phase 2 backend manifest).
    public let defaultWindowLabel: String?
    public let planMetadata: PlanMetadata?
    private let usesExplicitQuotaSelection: Bool

    /// Match the allowance, not its current collector, reading, or reset time.
    public func quotaChoiceID(for window: WidgetWindowItem) -> String {
        let series = WidgetPresentation.normalizedAllowanceSeries(
            providerKey: providerKey, series: WidgetPresentation.allowanceSeries(forWireId: window.id)
        )
        let cadence = WidgetPresentation.canonicalWireCadence(
            wireCadence: "", windowToken: window.rawWindowToken ?? window.cadence,
            label: window.wireLabel ?? window.label, resetAt: nil
        )
        let kind = window.isSupplementaryVideoQuota ? "video" : (window.isModelDetail ? "model" : "plan")
        return [id, kind, series, cadence].map { "\($0.utf8.count):\($0)" }.joined()
    }

    fileprivate func selectingQuotas(_ ids: Set<String>) -> Self? {
        var seen = Set<String>()
        let chosen = windows.filter {
            let key = quotaChoiceID(for: $0)
            return ids.contains(key) && seen.insert(key).inserted
        }
        guard !chosen.isEmpty else { return nil }
        let visible = chosen.filter { !$0.isMasked }
        let lead = (visible.isEmpty ? chosen : visible).min {
            ($0.remainingPercent ?? 100, $0.resetAt ?? .distantFuture)
                < ($1.remainingPercent ?? 100, $1.resetAt ?? .distantFuture)
        }
        return Self(
            id: id, providerKey: providerKey, title: title, subtitle: subtitle,
            remainingPercent: lead?.remainingPercent, resetAt: lead?.resetAt,
            isExhausted: lead?.isExhausted ?? false, isMasked: lead?.isMasked ?? false,
            windows: chosen, iconHint: iconHint, defaultWindowLabel: defaultWindowLabel,
            planMetadata: planMetadata, usesExplicitQuotaSelection: true
        )
    }

    /// The plan's own meters.  Per-model details (Fable, Argon) and
    /// supplementary video allowances sit beside the plan, not inside it, so
    /// a detail view or a focus bar picks from these.
    public var primaryWindows: [WidgetWindowItem] {
        if usesExplicitQuotaSelection { return windows }
        // A dollar balance is not a percentage of anything, so it never takes
        // a slot beside a real quota meter (owner 2026-11-09).  But a plan
        // whose only reading is a dollar balance still shows it, so the
        // widget never renders an empty row where the Mac draws a meter
        // (Sentry review, PR #439).
        return QuotaCapRule.meterWindows(
            windows.filter { !$0.isModelDetail && !$0.isSupplementaryVideoQuota }
        ) {
            QuotaCapRule.isMoneyMeter(cadenceToken: $0.rawWindowToken,
                                      quotaUnit: $0.quotaUnit,
                                      label: $0.label)
        }
    }

    /// The per-model detail windows beside the plan, in payload order.
    public var detailWindows: [WidgetWindowItem] {
        usesExplicitQuotaSelection ? [] : windows.filter { $0.isModelDetail }
    }

    /// Whether a detail scope exists for this platform at all:  a plan with
    /// no per-model rows has nothing to expand into.
    public var hasModelDetails: Bool { !detailWindows.isEmpty }

    /// The small widget's tap-through detail: the plan's own windows (5h, 7d)
    /// with their countdowns, one tap away from the countdown-free rows
    /// (owner 2026-11-09).  Sub-model breakdowns stay on the bigger widgets,
    /// which have the room.
    public var planDetailWindows: [WidgetWindowItem] {
        usesExplicitQuotaSelection ? windows : windows.filter { !$0.isSupplementaryVideoQuota && !$0.isModelDetail }
    }

    public init(
        id: String,
        providerKey: String,
        title: String,
        subtitle: String,
        remainingPercent: Double?,
        resetAt: Date?,
        isExhausted: Bool = false,
        isMasked: Bool = false,
        windows: [WidgetWindowItem] = [],
        iconHint: String? = nil,
        defaultWindowLabel: String? = nil,
        planMetadata: PlanMetadata? = nil,
        usesExplicitQuotaSelection: Bool = false
    ) {
        self.id = id
        self.providerKey = providerKey
        self.title = title
        self.subtitle = subtitle
        self.remainingPercent = remainingPercent
        self.resetAt = resetAt
        self.isExhausted = isExhausted
        self.isMasked = isMasked
        self.windows = WidgetPlatformItem.windowsResolvingBarQualifiers(windows)
        self.iconHint = iconHint
        self.defaultWindowLabel = defaultWindowLabel
        self.planMetadata = planMetadata
        self.usesExplicitQuotaSelection = usesExplicitQuotaSelection
    }

    /// Resolve every window's caption qualifier against its siblings.
    ///
    /// The qualifier is a cadence word, and a cadence word is only worth
    /// printing when another bar in the same platform shares the cadence: on
    /// a lone bar the widget printed "7d weekly", which says the same thing
    /// twice.  The resolution lives here, where the sibling windows are
    /// known, and not on the single window (owner 2026-10-21).
    private static func windowsResolvingBarQualifiers(_ windows: [WidgetWindowItem]) -> [WidgetWindowItem] {
        guard windows.count > 1 else {
            return windows.map { $0.resolvingBarQualifier("") }
        }
        let qualifiers = QuotaWindowVocabulary.barQualifiers(
            forBars: windows.map {
                QuotaWindowVocabulary.BarCaption(
                    cadence: $0.cadence,
                    label: $0.label,
                    isExtraAllowance: $0.isExtraAllowance
                )
            }
        )
        return windows.indices.map { windows[$0].resolvingBarQualifier(qualifiers[$0]) }
    }

    public var displayPercent: String {
        WidgetPresentation.displayPercent(percent: remainingPercent, isMasked: isMasked)
    }

    public var statusColor: Color {
        WidgetPresentation.statusColor(percent: remainingPercent, isMasked: isMasked)
    }

    public var accentColor: Color {
        WidgetPresentation.providerColor(providerKey: providerKey)
    }

    public func countdown(now: Date = Date()) -> String {
        WidgetPresentation.formatCountdown(resetAt: resetAt, now: now)
    }

    public func resetCaption(now: Date = Date()) -> String {
        WidgetPresentation.resetCaption(resetAt: resetAt, now: now)
    }

    /// Progress fraction in range 0.0...1.0 for gauges and progress bars.
    public var progressFraction: Double {
        if isMasked { return 0.0 }
        guard let pct = remainingPercent else { return 0.0 }
        return max(0.0, min(1.0, pct / 100.0))
    }


    public var elapsedFraction: Double? {
        primaryWindows.compactMap { $0.elapsedFraction() }.first
    }

    /// The window whose exhausted allowance caps this plan, honouring masked
    /// windows, with the soonest reset winning because that is the one that
    /// answers "when can I work again".  Mirrors
    /// `QuotaPlatformSection.atCapWindow()`.
    ///
    /// Only a fresh window may cap the plan.  A stale window said how the plan
    /// looked when the reading was taken, and the widget believed it:  every
    /// provider read "At Cap" beside bars the app had already recovered (owner,
    /// Oct-22-2026).
    public func atCapWindow(now: Date = Date()) -> WidgetWindowItem? {
        // A supplementary video quota is not the plan:  an exhausted video
        // pool never reports the subscription capped (Sentry review, PR
        // #369).  A platform that reports ONLY video windows keeps them -
        // they are all it has.
        // A per-model detail (Argon, Fable) is beside the plan for the same
        // reason:  its own spent limit does not cap the subscription.
        let planWindows = windows.filter { !$0.isSupplementaryVideoQuota && !$0.isModelDetail }
        // A single selected model or video allowance can report its own cap;
        // one exhausted selection cannot hide the other deliberately chosen meters.
        if usesExplicitQuotaSelection && windows.count > 1 { return nil }
        let capPool = planWindows.isEmpty ? windows : planWindows
        return capPool
            .filter { $0.isFresh(now: now) || (WidgetPresentation.isAtCap(percent: $0.remainingPercent, isExhausted: $0.isExhausted) && $0.resetAt != nil && $0.resetAt! > now) }
            .filter { !$0.isMasked && $0.remainingPercent != nil }
            .filter { WidgetPresentation.isAtCap(percent: $0.remainingPercent, isExhausted: $0.isExhausted) }
            .min { ($0.resetAt ?? .distantFuture) < ($1.resetAt ?? .distantFuture) }
    }

    func weeklyBesideCap(_ cap: WidgetWindowItem, now: Date = Date()) -> WidgetWindowItem? {
        QuotaCapRule.weeklyCompanion(
            capCadence: QuotaWindowVocabulary.atCapCadence(cadence: cap.cadence, resetAt: cap.resetAt),
            windows: windows,
            cadence: { QuotaWindowVocabulary.atCapCadence(cadence: $0.cadence, resetAt: $0.resetAt) },
            remaining: { $0.remainingPercent },
            isEligible: {
                $0.isFresh(now: now) && !$0.isMasked && !$0.isModelDetail
                    && !$0.isExtraAllowance && !$0.isSupplementaryVideoQuota
            }
        )
    }

    /// A separate extra balance remains visible even while the weekly window
    /// is spent. This does not change whether the weekly window is at cap.
    public var usableMuseExtra: WidgetWindowItem? {
        guard providerKey == "muse-assist" else { return nil }
        return windows.first { $0.isExtraAllowance && !$0.isMasked && (($0.remainingPercent ?? 0) > 0 || ($0.absoluteRemaining ?? 0) > 0) }
    }

    /// Whether this plan is at its cap on any window it reports honestly.
    /// Owner 2026-10-11: a capped plan shows no bars and says so in words.
    public var isAtCap: Bool { atCapWindow() != nil }

    /// The single window that stands in for this plan when a row shows one bar.
    ///
    /// A plan often reports two windows (Claude Code has a 5-hour and a 7-day
    /// cap), and a row is only wide enough for one bar.  The pick is explicit
    /// rather than incidental so the same rule holds on every surface:
    ///
    /// - `.mostUrgent` — the window with the least left in it, because that is
    ///   the one that will stop the owner working first.  Ties go to whichever
    ///   resets sooner.  This is the default.
    /// - `.resetsSoonest` — the window whose reset lands first, so the number
    ///   moves soonest.
    /// - `.longestRemaining` — the window with the most left, for a plan read
    ///   as headroom.
    ///
    /// A masked window can never win `.mostUrgent`, since "we cannot see this
    /// one" is not urgency.
    public func controllingWindow(_ pick: WidgetWindowPick = .mostUrgent) -> WidgetWindowItem? {
        guard !windows.isEmpty else { return nil }
        let visible = windows.filter { !$0.isMasked }
        let pool = visible.isEmpty ? windows : visible
        // A supplementary video quota is not the plan:  it never stands in
        // for the plan on any pick while the plan reports windows of its own
        // - a spent video pool at 0% otherwise wins `.mostUrgent` and the
        // gauge headlines the video figure beside a plan with headroom (QA
        // focus-small pixel 2026-11-06).  A platform that reports only video
        // windows keeps them.
        // Sub-model details (a spent Argon limit) are not the plan either:
        // they sit beside the pool as detail rows, so they can no more stand
        // in for it here than in the headline or the meter pair (line 338).
        let planPool = pool.filter { !$0.isSupplementaryVideoQuota && !$0.isModelDetail }
        let pickPool = usesExplicitQuotaSelection || planPool.isEmpty ? pool : planPool
        switch pick {
        case .mostHeadroom:
            // Counts have no denominator and cannot be ranked as 100% headroom.
            let comparable = pickPool.filter { $0.remainingPercent?.isFinite == true }
            return (comparable.isEmpty ? pickPool : comparable).max {
                ($0.remainingPercent ?? -1, $0.resetAt ?? .distantFuture)
                    < ($1.remainingPercent ?? -1, $1.resetAt ?? .distantFuture)
            }
        case .resetsSoonest:
            return pickPool.min {
                ($0.resetAt ?? .distantFuture) < ($1.resetAt ?? .distantFuture)
            }
        case .mostUrgent:
            return pickPool.min {
                // Least remaining first; soonest reset breaks the tie.
                let lhs = $0.remainingPercent ?? 100
                let rhs = $1.remainingPercent ?? 100
                if lhs != rhs { return lhs < rhs }
                return ($0.resetAt ?? .distantFuture) < ($1.resetAt ?? .distantFuture)
            }
        }
    }

    /// Muse Assist Extra is a second allowance even if the feed gives
    /// an absolute count rather than a percentage.  Never invent a missing
    /// reading or override an explicit widget quota selection.
    func overviewPair(now: Date) -> (window1: WidgetWindowItem, window2: WidgetWindowItem)? {
        if providerKey == "muse-assist", !usesExplicitQuotaSelection,
           let main = primaryWindows.first(where: { !$0.isExtraAllowance && !$0.isMasked }),
           let extra = windows.first(where: { $0.isExtraAllowance && !$0.isMasked
               && ($0.remainingPercent != nil || $0.absoluteRemaining != nil) }) {
            return (main, extra)
        }
        return dualWindows(now: now)
    }

    /// iPhone overview can keep the last known short reading beside a current
    /// weekly reading. It renders that reading as stale, never as live headroom.
    /// The snapshot's intake has already rejected expired third-party copies.
    func phoneOverviewWindows(_ mode: WidgetQuotasPerProvider, pick: WidgetWindowPick,
                              now: Date) -> [WidgetWindowItem] {
        guard mode == .twoIfAvailable else { return controllingWindow(pick).map { [$0] } ?? [] }
        if let pair = overviewPair(now: now) { return [pair.window1, pair.window2] }
        let known = primaryWindows.filter {
            !$0.isMasked && !$0.isExtraAllowance && $0.remainingPercent?.isFinite == true
                && !QuotaCapRule.isSubModelLimit(providerKey: providerKey, id: $0.id, label: $0.label)
                && !QuotaCapRule.isScopedPoolAllowance(providerKey: providerKey, id: $0.id, label: $0.label)
        }
        if !usesExplicitQuotaSelection,
           let weekly = known.first(where: { $0.cadenceToken == "7d" && $0.isFresh(now: now) }),
           let short = known.filter({ $0.cadenceToken == "5h" && !$0.isFresh(now: now) })
               .max(by: { ($0.observedAt ?? .distantPast) < ($1.observedAt ?? .distantPast) }) {
            return [short, weekly]
        }
        guard let single = controllingWindow(pick) else { return [] }
        if let extra = usableMuseExtra, extra.isCountOnly, extra.id != single.id, extra.isFresh(now: now) {
            return [single, extra]
        }
        return [single]
    }

    /// The pair of windows that represent this plan when a row displays two quota bars side by side.
    ///
    /// The pair is chosen by the shared rule (`QuotaWindowPairing.meterPair`),
    /// the one the Mac's Glance panel and the companion app use, so the three
    /// surfaces cannot disagree about which two meters a plan has.
    ///
    /// It used to be "the first two windows that carry a reading", which put
    /// MiniMax's video allowance beside the real five-hour meter:  the video
    /// allowance is a one-day window, so the row showed "5h" and "1d" while
    /// the weekly reading the owner routes on was nowhere.
    public func dualWindows(now: Date = Date()) -> (window1: WidgetWindowItem, window2: WidgetWindowItem)? {
        guard primaryWindows.count >= 2 else { return nil }
        let visible = primaryWindows.filter {
            !$0.isMasked && ($0.remainingPercent != nil || $0.absoluteRemaining != nil || $0.resetAt != nil)
        }
        guard visible.count >= 2 else { return nil }
        if usesExplicitQuotaSelection { return (visible[0], visible[1]) }
        let excludedIds = Set(visible.filter { window in
            (window.isExtraAllowance && window.remainingPercent == nil)
                || window.isSupplementaryVideoQuota
                || window.isModelDetail
                || QuotaCapRule.isSubModelLimit(
                    providerKey: providerKey, id: window.id, label: window.label)
                || QuotaCapRule.isScopedPoolAllowance(
                    providerKey: providerKey, id: window.id, label: window.label)
        }.map(\.id))
        let candidates = visible.map { window in
            return QuotaWindowPairing.MeterCandidate(
                id: window.id,
                remainingPercent: window.remainingPercent,
                resetAt: window.resetAt,
                isShort: QuotaMeterCadence.isShort(
                    windowToken: window.rawWindowToken,
                    label: window.wireLabel ?? window.label,
                    cadence: window.cadence,
                    resetAt: window.resetAt,
                    now: now,
                    isSupplementaryVideoQuota: window.isSupplementaryVideoQuota
                ),
                // A count-only extra allowance has no percentage to meter,
                // so it fills no pair slot beside a real meter (#360).
                isExcluded: (window.isExtraAllowance && window.remainingPercent == nil)
                    || window.isSupplementaryVideoQuota
                    || window.isModelDetail
                    || QuotaCapRule.isSubModelLimit(
                        providerKey: providerKey, id: window.id, label: window.label)
                    || QuotaCapRule.isScopedPoolAllowance(
                        providerKey: providerKey, id: window.id, label: window.label),
                // A reading of a period that has ended never takes a slot from
                // a live one.
                isLive: !QuotaFreshnessRule.isDeadCopy(observedAt: window.observedAt,
                                                       resetAt: window.resetAt,
                                                       now: now)
            )
        }
        let pair = QuotaWindowPairing.meterPair(candidates)
        guard let first = pair.short,
              let window1 = visible.first(where: { $0.id == first.id }) else { return nil }
        if let second = pair.long, let window2 = visible.first(where: { $0.id == second.id }) {
            return (window1, window2)
        }
        // The Mac may still draw two meters when pairing filled only one slot;
        // keep the other visible plan window rather than falling back to one bar.
        let ordered = visible.sorted { left, right in
            let ls = ResetAlarmCadence.periodSeconds(token: left.cadence, label: left.label) ?? .infinity
            let rs = ResetAlarmCadence.periodSeconds(token: right.cadence, label: right.label) ?? .infinity
            if ls != rs { return ls < rs }
            return left.id < right.id
        }
        // The fallback slot answers to the pairing rule, not just to
        // visibility:  a dead or uninformative window never pairs beside a
        // live meter.
        guard let window2 = ordered.first(where: { item -> Bool in
            guard item.id != window1.id, !excludedIds.contains(item.id) else { return false }
            // Liveness is judged on this very item, not on a same-id
            // candidate from another source:  a stale meter must not ride in
            // on a live duplicate's liveness.
            if QuotaFreshnessRule.isDeadCopy(observedAt: item.observedAt,
                                             resetAt: item.resetAt,
                                             now: now) { return false }
            return item.remainingPercent != nil || item.resetAt != nil
        }) else { return nil }
        if QuotaMeterCadence.isShort(
            windowToken: window1.rawWindowToken,
            label: window1.wireLabel ?? window1.label,
            cadence: window1.cadence,
            resetAt: window1.resetAt,
            now: now,
            isSupplementaryVideoQuota: window1.isSupplementaryVideoQuota
        ) {
            return (window1, window2)
        }
        return (window2, window1)
        // Supplementary video, scoped pools and sub-model limits are all
        // excluded by the shared rule above, so MiniMax's video daily never
        // displaces the weekly coding window and a plan with fewer than two
        // of its own windows has no pair (owner 2026-11-06: "Widget says 1d
        // instead of 7d").
    }
}

/// Pure presentation logic and parser for WidgetKit widgets.
public enum WidgetPresentation {
    /// An empty selection preserves the current automatic widget. Missing
    /// selected readings never fall back to an unrelated provider or window.
    public static func filterSelectedQuotas(_ platforms: [WidgetPlatformItem], ids: Set<String>) -> [WidgetPlatformItem] {
        guard !ids.isEmpty else { return platforms }
        return platforms.compactMap { $0.selectingQuotas(ids) }
    }


    /// Whether a window's allowance is spent.
    ///
    /// The widget target cannot import QuotaCore as a module (it compiles its
    /// files by path rather than linking them), but the decision is not
    /// restated here anyway:  the target compiles `QuotaWindowVocabulary.swift`,
    /// so `QuotaCapRule` is in scope and this asks the one rule that owns the
    /// question.
    ///
    /// It used to spell the comparison out here, and then the app and the
    /// widget answered differently about one payload:  the app let a healthy
    /// weekly reading outrank the export's stale `isExhausted`, while the
    /// widget still let the flag win and masked the five-hour row as "n/a"
    /// (Sentry 18329264, Kody review 2026-10-22).  Asking the rule is what
    /// keeps them in step.
    public static func isAtCap(percent: Double?, isExhausted: Bool) -> Bool {
        QuotaCapRule.isExhausted(remainingPercent: percent, providerSaysExhausted: isExhausted)
    }

    public static func displayPercent(percent: Double?, isMasked: Bool) -> String {
        if isMasked { return "n/a" }
        // A non-finite figure is no figure:  a NaN must not trap the
        // integer conversion (native probe, PR #367).
        guard let percent, percent.isFinite else { return "—" }
        return "\(Int(min(100, max(0, percent)).rounded()))%"
    }

    static func capCountdownText(window: WidgetWindowItem, now: Date) -> String {
        let cadence = QuotaWindowVocabulary.standardCadence(windowToken: window.rawWindowToken ?? window.cadence,
                                                           label: window.label, resetAt: window.resetAt)
        return QuotaWindowVocabulary.atCapSummary(cadence: cadence, resetAt: window.resetAt, now: now)
    }

    public static func statusColor(percent: Double?, isMasked: Bool) -> Color {
        if isMasked { return .secondary }
        guard let percent else { return .secondary }
        if percent <= 0 {
            return Color(red: 0.90, green: 0.25, blue: 0.25)
        }
        if percent < 20 {
            return Color(red: 0.95, green: 0.65, blue: 0.15)
        }
        return Color(red: 0.10, green: 0.70, blue: 0.45)
    }

    /// The share still available on a quota bar's right segment.
    ///
    /// The Mac's `Theme.barRemaining` stays green/teal regardless of how low
    /// the percentage is;  only the pill tints at the warning threshold.  The
    /// widget used `statusColor` on the bar itself, so Claude's long window
    /// read yellow while the Mac row stayed green (CC-223).
    public static let quotaBarRemainingColor = Color(red: 0.0, green: 0.38, blue: 0.37)

    public static func providerColor(providerKey: String) -> Color {
        let low = providerKey.lowercased()
        if low.contains("anthropic") || low.contains("claude") {
            return Color(red: 0.85, green: 0.45, blue: 0.30)
        }
        if low.contains("openai") || low.contains("codex") {
            return Color(red: 0.10, green: 0.68, blue: 0.52)
        }
        if low.contains("cursor") {
            return Color(red: 0.20, green: 0.55, blue: 0.92)
        }
        if low.contains("minimax") {
            return Color(red: 0.40, green: 0.45, blue: 0.95)
        }
        if low.contains("antigravity") || low.contains("google-antigravity") {
            return Color(red: 0.15, green: 0.72, blue: 0.68)
        }
        if low.contains("gemini") {
            return Color(red: 0.25, green: 0.60, blue: 0.95)
        }
        if low.contains("grok") || low.contains("xai") {
            return Color(red: 0.85, green: 0.85, blue: 0.90)
        }
        return Color(red: 0.15, green: 0.72, blue: 0.68) // CodeCaps Teal
    }

    public static func formatCountdown(resetAt: Date?, now: Date = Date()) -> String {
        guard let resetAt else { return "" }
        let seconds = resetAt.timeIntervalSince(now)
        guard seconds > 0 else { return "due" }
        let minutes = max(1, Int(ceil(seconds / 60)))
        if minutes >= 1440 {
            let days = minutes / 1440
            let hours = (minutes % 1440) / 60
            return "\(days)d\(hours > 0 ? " \(hours)h" : "")"
        }
        if minutes >= 60 {
            let hours = minutes / 60
            let mins = minutes % 60
            return "\(hours)h\(mins > 0 ? " \(mins)m" : "")"
        }
        return "\(minutes)m"
    }

    /// `Resets in 12d 22m`.  Two largest units at most, so a caption never
    /// grows long enough to crowd out the cadence token on the same line.
    /// Empty when there is nothing honest to say — an unknown reset stays
    /// blank rather than reading as "due".
    public static func resetCaption(resetAt: Date?, now: Date = Date()) -> String {
        guard let resetAt else { return "" }
        let countdown = formatCountdown(resetAt: resetAt, now: now)
        guard !countdown.isEmpty, countdown != "due" else { return "" }
        return "Resets in " + countdown
    }

    /// Compact cadence token for the caption under a bar.  Numeric tokens only,
    /// so a 5-hour window and a 7-day window read at the same weight and the
    /// caption cannot wrap: `5h`, `7d`, `1d`, `1m`.
    ///
    /// A billing cycle is `1m`, which is what the Mac app's compact rows already
    /// show for Cursor's "Included plan", so the two surfaces agree.
    public static func shortCadence(cadence: String, label: String) -> String {
        QuotaWindowVocabulary.popoverCaption(
            windowToken: cadence,
            label: label,
            isExtraAllowance: QuotaWindowVocabulary.isExtraAllowanceLabel(label)
        )
    }

    /// Small-widget caption: `7-day · 1d 14h` (hyphenated cadence, not "remaining").
    public static func smallWidgetCaption(window: WidgetWindowItem, now: Date = Date()) -> String {
        let cadence = window.cadence.isEmpty
            ? QuotaWindowVocabulary.standardCadence(windowToken: nil, label: window.label, resetAt: window.resetAt)
            : window.cadence
        let countdown = formatCountdown(resetAt: window.resetAt, now: now)
        if let cue = QuotaStalenessRule.cue(observedAt: window.freshnessObservation(now: now),
                                           resetAt: window.resetAt,
                                           now: now,
                                           isAtCap: window.isExhausted) {
            return countdown.isEmpty ? cue : "\(cadence) · \(cue)"
        }
        // Only an undated window falls through here: a dated one that cue
        // passed is fresh or its period ended, and both keep silence.  An
        // undated bar must not read as current - silence is what a fresh bar
        // looks like - but the reset stays dated, so the countdown stays in
        // the caption (Kody review, PR #528).  A window with no number at
        // all stays silent.
        if window.observedAt == nil,
           let cue = QuotaStalenessRule.undatedCue(hasReading: window.remainingPercent != nil
               || window.absoluteRemaining != nil) {
            return countdown.isEmpty ? cue : "\(cadence) · \(countdown) · \(cue)"
        }
        guard !countdown.isEmpty else { return cadence }
        return "\(cadence) · \(countdown)"
    }

    public static func parseDate(from string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        if let parsed = iso.date(from: string) { return parsed }
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = frac.date(from: string) { return parsed }
        if let seconds = Double(string), seconds.isFinite {
            return Date(timeIntervalSince1970: seconds)
        }
        return nil
    }

    // MARK: - Wire Parsing

    private struct WireEnvelope: Decodable {
        let windows: [WireRawWindow]?
        let providerGroups: [WireProviderGroup]?
        /// The installation that wrote this payload.
        ///
        /// Every window the fleet sends names a producer instance, so without
        /// the payload's own id there is no way to tell this installation's
        /// reading from a copy of another machine's.  Optional on decode, so an
        /// older Mac's file still parses and the widget keeps the older
        /// behaviour rather than guessing.
        let producerInstanceId: String?
    }

    private struct WireRawWindow: Decodable {
        let id: String
        let provider: String
        let providerKey: String?
        let label: String
        let remainingPercent: Double?
        let isExhausted: Bool?
        let modelType: String?
        let modelId: String?
        let window: String?
        let resetAt: String?
        let occurredAt: String?
        let reportedAt: String?
        let confirmedAt: String?
        let via: String?
        let source: String?
        let machine: String?
        let producerInstanceId: String?
        let producerLastSeenAt: String?
        let producerStatus: String?
        let remainingUnknown: Bool?
        let absoluteRemaining: Double?
        let quotaUnit: String?
        let plan: String?
        let planName: String?
        let planMetadata: PlanMetadata?
        let planDetectedName: String?
        let planUserName: String?
        let planUserCostUsd: String?
        let planUserRenewalDateText: String?
        let planUserSubtitle: String?
        let planShowCostAndRenewal: Bool?
        let planHasMismatch: Bool?
        let planUserUpdatedAt: Double?
        /// The server's canonical cadence token (`5h`, `7d`, `monthly`,
        /// `other:...`), one component of the allowance identity - never the
        /// identity alone (QA 2026-11-06).
        let windowKey: String?

        private enum CodingKeys: String, CodingKey {
            case id, provider, providerKey, label, remainingPercent, isExhausted
            case modelType, modelId, window, resetAt, occurredAt, reportedAt, confirmedAt, via, source, machine
            case producerInstanceId, producerLastSeenAt, producerStatus
            case remainingUnknown, absoluteRemaining, quotaUnit, plan, planName, planMetadata
            case planDetectedName, planUserName, planUserCostUsd, planUserRenewalDateText
            case planUserSubtitle, planShowCostAndRenewal, planHasMismatch, planUserUpdatedAt
            case windowKey
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            provider = try container.decode(String.self, forKey: .provider)
            providerKey = try container.decodeIfPresent(String.self, forKey: .providerKey)
            label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
            remainingPercent = try container.decodeIfPresent(Double.self, forKey: .remainingPercent)
            isExhausted = try container.decodeIfPresent(Bool.self, forKey: .isExhausted)
            modelType = try container.decodeIfPresent(String.self, forKey: .modelType)
            modelId = try container.decodeIfPresent(String.self, forKey: .modelId)
            window = try container.decodeIfPresent(String.self, forKey: .window)
            windowKey = try container.decodeIfPresent(String.self, forKey: .windowKey)
            resetAt = try container.decodeIfPresent(String.self, forKey: .resetAt)
            occurredAt = try container.decodeIfPresent(String.self, forKey: .occurredAt)
            reportedAt = try container.decodeIfPresent(String.self, forKey: .reportedAt)
            confirmedAt = try? container.decodeIfPresent(String.self, forKey: .confirmedAt)
            via = try container.decodeIfPresent(String.self, forKey: .via)
            source = try container.decodeIfPresent(String.self, forKey: .source)
            machine = try container.decodeIfPresent(String.self, forKey: .machine)
            producerInstanceId = try container.decodeIfPresent(String.self, forKey: .producerInstanceId)
            producerLastSeenAt = try container.decodeIfPresent(String.self, forKey: .producerLastSeenAt)
            producerStatus = try container.decodeIfPresent(String.self, forKey: .producerStatus)
            remainingUnknown = try container.decodeIfPresent(Bool.self, forKey: .remainingUnknown)
            absoluteRemaining = try container.decodeIfPresent(Double.self, forKey: .absoluteRemaining)
            quotaUnit = try container.decodeIfPresent(String.self, forKey: .quotaUnit)
            plan = try container.decodeIfPresent(String.self, forKey: .plan)
            planName = try container.decodeIfPresent(String.self, forKey: .planName)
            planMetadata = try container.decodeIfPresent(PlanMetadata.self, forKey: .planMetadata)
            planDetectedName = try container.decodeIfPresent(String.self, forKey: .planDetectedName)
            planUserName = try container.decodeIfPresent(String.self, forKey: .planUserName)
            if let costStr = try? container.decodeIfPresent(String.self, forKey: .planUserCostUsd) {
                planUserCostUsd = costStr
            } else if let costNum = try? container.decodeIfPresent(Double.self, forKey: .planUserCostUsd) {
                planUserCostUsd = String(costNum)
            } else {
                planUserCostUsd = nil
            }
            planUserRenewalDateText = try container.decodeIfPresent(String.self, forKey: .planUserRenewalDateText)
            planUserSubtitle = try container.decodeIfPresent(String.self, forKey: .planUserSubtitle)
            planShowCostAndRenewal = try container.decodeIfPresent(Bool.self, forKey: .planShowCostAndRenewal)
            planHasMismatch = try container.decodeIfPresent(Bool.self, forKey: .planHasMismatch)
            planUserUpdatedAt = try container.decodeIfPresent(Double.self, forKey: .planUserUpdatedAt)
        }

        var resolvedPlanMetadata: PlanMetadata? {
            if let planMetadata {
                return planMetadata
            }
            if planUserName != nil || planDetectedName != nil || planUserCostUsd != nil || planUserRenewalDateText != nil || planUserSubtitle != nil || planShowCostAndRenewal != nil || planHasMismatch != nil {
                var meta = PlanMetadata(detectedPlanName: planDetectedName ?? planName ?? plan, customInfo: nil, providerKey: providerKey ?? provider)
                if let planUserName { meta.userPlanName = planUserName }
                if let planUserCostUsd { meta.userCostUsd = planUserCostUsd }
                if let planUserRenewalDateText { meta.userRenewalDateText = planUserRenewalDateText }
                if let planUserSubtitle { meta.userSubtitle = planUserSubtitle }
                if let planShowCostAndRenewal { meta.showCostAndRenewal = planShowCostAndRenewal }
                if let planHasMismatch { meta.hasMismatch = planHasMismatch }
                if let planUserUpdatedAt { meta.userUpdatedAt = planUserUpdatedAt }
                return meta
            }
            if let p = planName ?? plan, !p.isEmpty {
                return PlanMetadata(detectedPlanName: p, customInfo: nil, providerKey: providerKey ?? provider)
            }
            return nil
        }
    }

    /// Mirrors the backend manifest's provider group on the wire.  Optional
    /// fields decode as absent — older envelopes keep working.  `providerLabel`
    /// falls back to `provider` exactly like the canonical
    /// `QuotaProviderGroup` decoder, so a manifest group that omits the label
    /// can never make the whole `WireEnvelope` decode throw.
    private struct WireProviderGroup: Decodable {
        let provider: String
        let providerKey: String?
        let providerLabel: String
        let via: String?
        let sortOrder: Int?
        let iconHint: String?
        let terms: WireProviderTerms?

        private enum CodingKeys: String, CodingKey {
            case provider, providerKey, providerLabel, via, sortOrder, iconHint, terms
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            provider = try container.decode(String.self, forKey: .provider)
            providerLabel = try container.decodeIfPresent(String.self, forKey: .providerLabel) ?? provider
            providerKey = try container.decodeIfPresent(String.self, forKey: .providerKey)
            via = try container.decodeIfPresent(String.self, forKey: .via)
            sortOrder = try container.decodeIfPresent(Int.self, forKey: .sortOrder)
            iconHint = try container.decodeIfPresent(String.self, forKey: .iconHint)
            terms = try container.decodeIfPresent(WireProviderTerms.self, forKey: .terms)
        }
    }

    private struct WireProviderTerms: Decodable {
        let defaultWindowLabel: String?
    }

    /// MiniMax plan-level aliasing, bounded to the producer's own verified
    /// semantics:  the collector's parser defines the "coding-plan" headline
    /// as the general model's interval reading
    /// (scripts/lib/subscription-quota-parsers.mjs), so "general" and
    /// "coding-plan" name ONE allowance observed under two identities.
    /// Every other series - including any other MiniMax model - keeps its
    /// own identity.
    /// The cadence leg of the allowance identity, in the wire `windowKey`
    /// namespace:  a copy whose producer predates `windowKey` must still merge
    /// with its keyed copies, so the raw window token is canonicalised through
    /// the shared vocabulary and mapped back to the wire token - "weekly" and
    /// "7d" both land on "7d".  A token the vocabulary does not know passes
    /// through lowercased, so two distinct unknown buckets never collapse onto
    /// one key.  Same fix as the companion model (kody, PR #370).
    static func canonicalWireCadence(wireCadence: String, windowToken: String?, label: String, resetAt: Date?) -> String {
        if !wireCadence.isEmpty {
            return wireCadence.lowercased()
        }
        switch QuotaWindowVocabulary.standardCadence(windowToken: windowToken, label: label, resetAt: resetAt) {
        case QuotaWindowVocabulary.fiveHour: return "5h"
        case QuotaWindowVocabulary.oneDay: return "1d"
        case QuotaWindowVocabulary.sevenDay: return "7d"
        case QuotaWindowVocabulary.oneMonth: return "monthly"
        default:
            return (windowToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    static func normalizedAllowanceSeries(providerKey: String, series: String) -> String {
        if providerKey.lowercased().contains("minimax") {
            // Case-insensitive on purpose: a producer that ships `General`
            // or `Grok:Subscription` must hit the same alias as its lowercase
            // twin, or one allowance splits into two rows (kody, PR #369).
            var candidate = series.lowercased()
            // The codecaps local reader's bare ids carry a machine prefix
            // (local-mac:minimax:general:interval) where the collector's
            // copies carry the plain series ("general"), so a local copy
            // keyed apart from its collector twin and both 5h rows survived
            // the merge.  Strip the local-mac:<provider>: prefix and alias
            // the remainder through the same table;  the remainder keeps
            // the reader's cadence word (":interval", ":weekly"), which the
            // cadence leg of the key already separates, and
            // "minimax:general:weekly" is a table entry in its own right
            // (kody, PR #524).
            if candidate.hasPrefix("local-mac:") {
                let rest = candidate.dropFirst("local-mac:".count)
                if let providerEnd = rest.firstIndex(of: ":") {
                    candidate = String(rest[rest.index(after: providerEnd)...])
                }
            }
            switch candidate {
            case "general", "general:interval", "general:weekly",
                 "minimax:general", "minimax:general:weekly",
                 "minimax:general:interval", "minimax:coding-plan", "coding-plan":
                return "minimax:plan"
            default:
                break
            }
            // The local reader's other MiniMax series carry the same
            // cadence suffix (local-mac:minimax:video:interval reduces to
            // "video:interval") where the collector ships the bare series
            // ("video"), so the local copy keyed apart from its collector
            // twin and both video rows survived the merge.  Alias any
            // remaining cadence-suffixed or provider-prefixed form to its
            // base series;  the cadence leg of the key comes from the
            // window token, not the series, so this cannot fold one
            // model's distinct cadences together (kody, PR #524).
            var base = candidate
            if base.hasPrefix("minimax:") {
                base = String(base.dropFirst("minimax:".count))
            }
            for suffix in [":interval", ":weekly"] where base.hasSuffix(suffix) {
                base = String(base.dropLast(suffix.count))
                break
            }
            switch base {
            case "general", "minimax:general", "minimax:coding-plan", "coding-plan", "plan":
                return "minimax:plan"
            default:
                return base.isEmpty ? series : base
            }
        }
        // xAI's single subscription credit pool under two producer
        // vocabularies:  the codecaps local reader's id is
        // local-mac:grok:subscription (series "grok:subscription") while the
        // collector's parser emits bucketId "xai:subscription"
        // (scripts/lib/subscription-quota-parsers.mjs), and the app's own
        // UnifiedSubscriptionPool already unifies the two.  The qa4 wire
        // capture (2026-11-06) shows both copies at the same reset second
        // and reading.  Bounded to the subscription pool;  every other xAI
        // series keeps its own identity.
        if providerKey == "xai", series.lowercased() == "grok:subscription" {
            return "xai:subscription"
        }
        return series
    }

    /// The server's allowance identity for a wire window.  Usage Monitor
    /// deliberately keeps one window per producer for the same allowance;
    /// the series (`modelId ?? bucketId ?? provider:label` in
    /// projectQuotaWindows) is the identity those copies share, encoded in
    /// the wire id as `["producer", <instance>, <series>]` for attributed
    /// windows or carried as the bare id for legacy ones.
    static func allowanceSeries(forWireId id: String) -> String {
        guard id.hasPrefix("["),
              let data = id.data(using: .utf8),
              let parts = try? JSONDecoder().decode([String].self, from: data),
              parts.count == 3, parts[0] == "producer", !parts[2].isEmpty
        else { return id }
        return parts[2]
    }

    public static func parseSnapshot(
        data: Data,
        platformOrder: [String] = [],
        now: Date = Date()
    ) -> [WidgetPlatformItem] {
        guard let envelope = try? JSONDecoder().decode(WireEnvelope.self, from: data),
              let rawWindows = envelope.windows, !rawWindows.isEmpty else {
            return []
        }

        var antigravityWindows: [WireRawWindow] = []
        var nonAntigravityWindows: [WireRawWindow] = []

        for w in rawWindows {
            let pKey = (w.providerKey ?? w.provider).lowercased()
            let isAntigravity = pKey.contains("antigravity")
                || w.id.lowercased().contains("antigravity")
                || w.provider.lowercased().contains("antigravity")
            if isAntigravity {
                antigravityWindows.append(w)
            } else {
                nonAntigravityWindows.append(w)
            }
        }

        var platformGroups: [String: (providerKey: String, title: String, iconHint: String?, defaultWindowLabel: String?, windows: [WireRawWindow])] = [:]
        var platformKeyOrder: [String] = []

        for w in nonAntigravityWindows {
            let (platKey, platTitle, provKey) = canonicalPlatformKey(for: w, manifest: envelope.providerGroups)
            if platformGroups[platKey] == nil {
                let manifestHint = iconHint(for: platKey, in: envelope.providerGroups)
                let defaultLabel = defaultWindowLabel(for: platKey, in: envelope.providerGroups)
                platformGroups[platKey] = (providerKey: provKey, title: platTitle, iconHint: manifestHint, defaultWindowLabel: defaultLabel, windows: [])
                platformKeyOrder.append(platKey)
            }
            platformGroups[platKey]?.windows.append(w)
        }

        var platforms: [WidgetPlatformItem] = []

        // Server-first ordering when the envelope carries a manifest: walk the
        // manifest entries first so the provider list reflects the admin's
        // current sort order, then append any future keys that arrived in the
        // windows payload but were not in the manifest.  An empty manifest
        // keeps the legacy "first-seen-wins" order (the offline-fallback path).
        let manifest = envelope.providerGroups ?? []
        // Two manifest groups can alias to one canonical key (muse and
        // muse-assist, zcode and glm, kimi and moonshot):  building a
        // platform per entry made two items with one id, so the overview
        // widgets rendered the plan twice and the header counted both.
        // The phone's parse keeps the first occurrence of each key
        // (CC-214);  this twin now does the same (owner, 2026-12-06:
        // Muse Assist twice in both widget variants).
        var seenManifestKeys = Set<String>()
        let manifestKeys: [String] = manifest.isEmpty
            ? platformKeyOrder
            : manifest.compactMap { group in
                let key = canonicalManifestKey(provider: group.provider, providerKey: group.providerKey, via: group.via)
                return key.isEmpty ? nil : key
            }.filter { seenManifestKeys.insert($0).inserted }

        for platKey in manifestKeys {
            guard let group = platformGroups[platKey] else { continue }
            let built = buildPlatformItem(
                id: platKey,
                providerKey: group.providerKey,
                title: group.title,
                iconHint: group.iconHint,
                defaultWindowLabel: group.defaultWindowLabel,
                rawWindows: group.windows,
                now: now,
                ownInstanceId: envelope.producerInstanceId
            )
            platforms.append(built)
        }
        for platKey in platformKeyOrder where !manifestKeys.contains(platKey) {
            guard let group = platformGroups[platKey] else { continue }
            let built = buildPlatformItem(
                id: platKey,
                providerKey: group.providerKey,
                title: group.title,
                iconHint: group.iconHint,
                defaultWindowLabel: group.defaultWindowLabel,
                rawWindows: group.windows,
                now: now,
                ownInstanceId: envelope.producerInstanceId
            )
            platforms.append(built)
        }

        // Apply the same producer boundary as the companion.
        let antigravityReadings = antigravityWindows.map { quotaReading($0, providerKey: "google-antigravity") }
        let scope = QuotaCardProjection.antigravityScopeIndices(
            in: antigravityReadings, producerIds: antigravityWindows.map(\.producerInstanceId), now: now)
        antigravityWindows = scope.map { antigravityWindows[$0] }
        if !antigravityWindows.isEmpty {
            let geminiWindows = antigravityWindows.filter {
                let s = ($0.id + " " + $0.label + " " + ($0.modelType ?? "") + " " + ($0.modelId ?? "")).lowercased()
                return s.contains("gemini") || s.contains("argon")
            }
            let thirdPartyWindows = antigravityWindows.filter {
                let s = ($0.id + " " + $0.label + " " + ($0.modelType ?? "") + " " + ($0.modelId ?? "")).lowercased()
                return !s.contains("gemini") && !s.contains("argon")
            }

            if let item = consolidateAntigravityPool(
                poolKey: "gemini",
                title: "Gemini",
                windows: geminiWindows,
                now: now,
                iconHint: iconHint(for: "google-antigravity:gemini", in: manifest) ?? "gemini-color",
                defaultLabel: defaultWindowLabel(for: "google-antigravity", in: manifest),
                ownInstanceId: envelope.producerInstanceId
            ) {
                platforms.append(item)
            }

            if let item = consolidateAntigravityPool(
                poolKey: "third-party",
                title: "Third-Party",
                windows: thirdPartyWindows,
                now: now,
                iconHint: "antigravity",
                defaultLabel: defaultWindowLabel(for: "google-antigravity", in: manifest),
                ownInstanceId: envelope.producerInstanceId
            ) {
                platforms.append(item)
            }
        }

        // Apply platform order if specified
        if !platformOrder.isEmpty {
            var orderMap: [String: Int] = [:]
            for (idx, key) in platformOrder.enumerated() {
                orderMap[key] = idx
            }
            platforms.sort { a, b in
                let idxA = orderMap[a.id] ?? orderMap[a.providerKey] ?? 999
                let idxB = orderMap[b.id] ?? orderMap[b.providerKey] ?? 999
                if idxA != idxB { return idxA < idxB }
                return a.title < b.title
            }
        }

        return platforms
    }

    private static func quotaReading(_ wire: WireRawWindow, providerKey: String) -> QuotaCardProjection.Reading {
        QuotaCardProjection.Reading(id: wire.id, providerKey: providerKey, label: wire.label,
            window: wire.window, modelId: wire.modelId, modelType: wire.modelType,
            remainingPercent: wire.remainingUnknown == true ? nil : wire.remainingPercent,
                absoluteRemaining: wire.absoluteRemaining,
            resetAt: parseDate(from: wire.resetAt),
            reportedAt: parseDate(from: wire.reportedAt) ?? parseDate(from: wire.occurredAt),
            source: wire.source, via: wire.via)
    }

    /// Build a single WidgetPlatformItem from a window group + manifest hints.
    private static func buildPlatformItem(
        id: String,
        providerKey: String,
        title: String,
        iconHint: String?,
        defaultWindowLabel: String?,
        rawWindows: [WireRawWindow],
        now: Date,
        ownInstanceId: String? = nil
    ) -> WidgetPlatformItem {
        var providerPlanMetadata: PlanMetadata? = nil
        for w in rawWindows {
            if let meta = w.resolvedPlanMetadata {
                if providerPlanMetadata == nil {
                    providerPlanMetadata = meta
                } else {
                    if providerPlanMetadata?.userPlanName == nil { providerPlanMetadata?.userPlanName = meta.userPlanName }
                    if providerPlanMetadata?.userCostUsd == nil { providerPlanMetadata?.userCostUsd = meta.userCostUsd }
                    if providerPlanMetadata?.userRenewalDateText == nil { providerPlanMetadata?.userRenewalDateText = meta.userRenewalDateText }
                    if providerPlanMetadata?.userSubtitle == nil { providerPlanMetadata?.userSubtitle = meta.userSubtitle }
                    if providerPlanMetadata?.detectedPlanName == nil { providerPlanMetadata?.detectedPlanName = meta.detectedPlanName }
                    if providerPlanMetadata?.showCostAndRenewal == nil { providerPlanMetadata?.showCostAndRenewal = meta.showCostAndRenewal }
                }
            }
        }

        let liveWindows = rawWindows.filter { w in
            let reading = quotaReading(w, providerKey: providerKey)
            let lowId = w.id.lowercased()
            let lowLabel = w.label.lowercased()
            // The shared intake gate stays:  a scoped pool (a code-review or
            // per-model bucket) or a per-model limit that names no detail is
            // not the plan's own quota - it never earns a row, a meter, the
            // headline or the cap, exactly as on the phone (PR #376 parity).
            // The one case the gate misclassifies is the supplementary video
            // allowance:  that is a real row beside the plan, not a
            // non-quota, so it survives intake flagged, and the plan-state,
            // cap, pair and headline exclusions keep it off the plan's own
            // bars (the qa6 wire contract, PR #369).
            let isSupplementaryVideo = QuotaCapRule.isSupplementaryVideoQuota(
                providerKey: providerKey, modelId: w.modelId, modelType: w.modelType, label: w.label)
            guard reading.isQuota || isSupplementaryVideo else { return false }
            // Producer-scoped window ids are serialized JSON, so they end in
            // `"]`, not in the bare token:  match the metadata marker
            // anywhere in the id (Kody review, PR #387).
            if lowId.contains("plan-metadata") || lowLabel == "plan details" {
                return false
            }
            // A copy that says it does not know the reading, carries no
            // figure and names no reset is a status note, not a window:  it
            // never earns a row (the phone's intake keeps the same rule).
            if (w.remainingUnknown == true || lowLabel.contains("plan details"))
                && w.remainingPercent == nil
                && w.absoluteRemaining == nil
                && parseDate(from: w.resetAt) == nil
                && !QuotaWindowVocabulary.isExtraAllowanceLabel(w.label) {
                return false
            }
            if QuotaWindowVocabulary.isOwnDeviceWindow(id: w.id, source: w.source, machine: w.machine,
                producerInstanceId: w.producerInstanceId, ownInstanceId: ownInstanceId) { return true }
            return !QuotaFreshnessRule.isDeadCopy(observedAt: reading.reportedAt, resetAt: reading.resetAt, now: now)
        }

        var windowByCadence: [String: WidgetWindowItem] = [:]
        var cadenceOrder: [String] = []
        var childWindows: [WidgetWindowItem] = []

        for w in liveWindows {
            // The wire's plan-metadata rows are captions, not allowances:  a
            // bare "Plan" or "Plan Details" row carries no reading, and if it
            // were carried it would take a bar slot beside the plan's own
            // meters (native probe, PR #367).
            let trimmedLabel = w.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard trimmedLabel != "plan details",
                  !(trimmedLabel == "plan" && w.remainingPercent == nil) else { continue }
            let parsedReset = parseDate(from: w.resetAt)
            let observed = parseDate(from: w.reportedAt) ?? parseDate(from: w.occurredAt)
            let effectiveWindowToken = QuotaWindowVocabulary.authoritativeWindowToken(
                providerKey: providerKey,
                id: w.id,
                modelId: [w.modelId, w.modelType].compactMap {
                    $0?.trimmingCharacters(in: .whitespacesAndNewlines)
                }.first { !$0.isEmpty },
                label: w.label,
                windowToken: w.window,
                windowKey: w.windowKey
            )
            let cadence = formatCadence(w.label, window: effectiveWindowToken, resetAt: parsedReset)
            let pct = w.remainingPercent
            // The one shared rule decides, as it does on the phone and on the
            // Mac:  a reading outranks the export's stale exhausted word, and
            // the word is the fallback for a window that reports no figure.
            let exhausted = QuotaCapRule.isExhausted(remainingPercent: pct,
                                                      providerSaysExhausted: w.isExhausted ?? false)
            var displayLabel = QuotaWindowVocabulary.windowLabel(
                windowToken: effectiveWindowToken,
                existingLabel: w.label.isEmpty ? cadence : w.label,
                resetAt: parsedReset
            )
            //  The extra-allowance identity is read off the wire label, not
            //  off the display label:  the display copy rewrites an extra
            //  allowance into the same "Other limit" text every unknown
            //  window gets, so by the time the qualifier is resolved the
            //  difference is gone.
            let isExtraAllowance = QuotaWindowVocabulary.isExtraAllowance(
                providerKey: providerKey,
                label: w.label,
                windowToken: w.window
            )

            // The supplementary-video identity is read off the wire fields,
            // not off the display label, for the same reason as the extra
            // allowance above:  the label rewrite turns a "Hailuo" daily into
            // "1d window" and the video tokens are gone by the time
            // dualWindows would look for them (Kody review, PR #367).
            let isSupplementaryVideo = QuotaCapRule.isSupplementaryVideoQuota(
                providerKey: providerKey,
                modelId: w.modelId,
                modelType: w.modelType,
                label: w.label
            )
            // The per-model detail identity is answered the same way, at
            // construction, from the same wire fields; the detail row then
            // carries its canonical "<Model> limit" display label.
            let detailName = QuotaCardProjection.Reading(
                id: w.id, providerKey: providerKey, label: w.label, window: w.window,
                modelId: w.modelId, modelType: w.modelType).detailName
            let isModelDetail = detailName != nil
            if isModelDetail {
                displayLabel = detailName! + " limit"
            }

            let item = WidgetWindowItem(
                id: w.id,
                label: displayLabel,
                cadence: cadence,
                remainingPercent: pct,
                resetAt: parsedReset,
                isExhausted: exhausted,
                isMasked: false,
                observedAt: observed,
                confirmedAt: providerKey == "muse-assist" ? parseDate(from: w.confirmedAt) : nil,
                producerLastSeenAt: parseDate(from: w.producerLastSeenAt),
                producerStatus: w.producerStatus,
                isExtraAllowance: isExtraAllowance,
                isSupplementaryVideoQuota: isSupplementaryVideo,
                isModelDetail: isModelDetail,
                absoluteRemaining: w.absoluteRemaining,
                rawWindowToken: effectiveWindowToken,
                wireLabel: w.label,
                quotaUnit: w.quotaUnit
            )

            // One window per allowance, and the freshest one.  The payload
            // carries a fleet or collector copy beside the local window, and
            // the copy is often days old, so taking the first one in payload
            // order let a stale copy win and the widget show figures the app
            // had already replaced (owner, Oct-22-2026).
            // The allowance identity is the triple of video class, aliased
            // series, and canonical cadence:  the video class partitions
            // first so a supplementary video window can never fold into a
            // plan window;  the aliased series joins cross-producer copies
            // of one allowance (codecaps "general" beside the collector's
            // "minimax:coding-plan" headline - the producer parser defines
            // them as one reading) while keeping Copilot's distinct buckets
            // apart;  the canonical cadence keeps one model's 5-hour,
            // daily and weekly windows separate (QA real-payload fixture
            // 2026-11-06, Tests/Fixtures/qa3-wire-regression-fixture.json).
            let wireCadence = (w.windowKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let cadenceKey = (item.isSupplementaryVideoQuota ? "video|" : "plan|")
                + Self.normalizedAllowanceSeries(providerKey: providerKey, series: Self.allowanceSeries(forWireId: w.id))
                + "|" + Self.canonicalWireCadence(
                    wireCadence: effectiveWindowToken == w.window ? wireCadence : "",
                    windowToken: effectiveWindowToken,
                    label: w.label,
                    resetAt: parsedReset
                )
            if let current = windowByCadence[cadenceKey] {
                if item.isFresher(than: current, now: now) {
                    windowByCadence[cadenceKey] = item
                }
            } else {
                cadenceOrder.append(cadenceKey)
                windowByCadence[cadenceKey] = item
            }
        }
        childWindows = cadenceOrder.compactMap { windowByCadence[$0] }

        // Standardize cadence order: shorter periods (e.g. 5-hour) precede longer periods (e.g. weekly).
        childWindows.sort { left, right in
            let lPeriod = ResetAlarmCadence.periodSeconds(token: left.cadence, label: left.label) ?? 86400
            let rPeriod = ResetAlarmCadence.periodSeconds(token: right.cadence, label: right.label) ?? 86400
            if lPeriod != rPeriod {
                return lPeriod < rPeriod
            }
            return left.id < right.id
        }

        // The headline reads the fresh windows, the way the Mac's dashboard row
        // does:  a stale reading says how the plan looked when it was taken.
        // The last known reading stands in when nothing is fresh, so a row with
        // no live reading still shows what it last knew, beside the time it
        // was taken.
        // A supplementary video quota sits beside the subscription, not
        // inside it:  it never caps the plan or drags its headline, the
        // same exclusion the phone's atCapWindow and dualWindows already
        // apply (Sentry review, PR #369).
        // Sub-model details sit beside the plan here too:  a spent Fable or
        // Argon limit must not cap the generic headline any more than it may
        // win the single-bar pick or drag the antigravity pool headline.
        let planStateWindows = childWindows.filter { !$0.isSupplementaryVideoQuota && !$0.isModelDetail }
        let stateWindows = planStateWindows.isEmpty ? childWindows : planStateWindows
        let freshWindows = stateWindows.filter { $0.isFresh(now: now) }
        let freshPercent = freshWindows.compactMap(\.remainingPercent).min()
        let lastKnownPercent = stateWindows.compactMap(\.remainingPercent).min()
        // Only a fresh window may cap the plan.
        let atCap = freshWindows.first {
            WidgetPresentation.isAtCap(percent: $0.remainingPercent, isExhausted: $0.isExhausted)
        }
        let controllingPct = atCap?.remainingPercent ?? freshPercent ?? lastKnownPercent
        let isExhausted = atCap != nil
        let nearestReset = childWindows.compactMap(\.resetAt).filter { $0 > now }.min()
            ?? childWindows.compactMap(\.resetAt).min()

        let automaticPlan = rawWindows.compactMap(\.planName).first(where: { !$0.isEmpty })
            ?? rawWindows.compactMap(\.plan).first(where: { !$0.isEmpty })
            ?? providerPlanMetadata?.detectedPlanName
        let resolvedSubtitle = WidgetPlatformDisplay.subtitle(
            planMetadata: providerPlanMetadata,
            automaticPlanName: automaticPlan,
            poolSubtitle: nil,
            providerKey: providerKey
        )
        let subtitle: String
        if let resolvedSubtitle, !resolvedSubtitle.isEmpty {
            subtitle = resolvedSubtitle
        } else if let firstCadence = childWindows.first?.cadence, !firstCadence.isEmpty {
            subtitle = firstCadence
        } else if let defaultWindowLabel, !defaultWindowLabel.isEmpty {
            subtitle = defaultWindowLabel
        } else {
            subtitle = "Subscription Plan"
        }

        return WidgetPlatformItem(
            id: id,
            providerKey: providerKey,
            title: title,
            subtitle: subtitle,
            remainingPercent: controllingPct,
            resetAt: nearestReset,
            isExhausted: isExhausted,
            isMasked: false,
            windows: childWindows,
            iconHint: iconHint,
            defaultWindowLabel: defaultWindowLabel,
            planMetadata: providerPlanMetadata
        )
    }

    private static func consolidateAntigravityPool(
        poolKey: String,
        title: String,
        windows: [WireRawWindow],
        now: Date,
        iconHint: String? = nil,
        defaultLabel: String? = nil,
        ownInstanceId: String? = nil
    ) -> WidgetPlatformItem? {
        guard !windows.isEmpty else { return nil }
        // A copy of a period that ended before the last refresh is not a
        // reading, so it never joins the pool.  The rule is the shared one,
        // asked with the reading's own observation time, and it only judges
        // copies:  this Mac's own reading keeps the pool alive, so an expired
        // one greys out instead of vanishing.
        let liveWindows = windows.filter { w in
            if QuotaWindowVocabulary.isOwnDeviceWindow(id: w.id,
                                                        source: w.source,
                                                        machine: w.machine,
                                                        producerInstanceId: w.producerInstanceId,
                                                        ownInstanceId: ownInstanceId) {
                return true
            }
            return !QuotaFreshnessRule.isDeadCopy(observedAt: parseDate(from: w.reportedAt) ?? parseDate(from: w.occurredAt),
                                                  resetAt: parseDate(from: w.resetAt),
                                                  now: now)
        }
        // A pool whose copies have all expired still renders:  it keeps the
        // windows it had, so the row survives rather than disappearing.
        let windows = liveWindows.isEmpty ? windows : liveWindows
        guard !windows.isEmpty else { return nil }

        var childWindows: [WidgetWindowItem] = []
        var fiveHourWin: WireRawWindow?
        var weeklyWin: WireRawWindow?

        /// Whether a window's reading is recent enough to believe, by the
        /// shared rule.
        func isFresh(_ window: WireRawWindow?) -> Bool {
            guard let window else { return false }
            return QuotaFreshnessRule.isFresh(observedAt: parseDate(from: window.reportedAt) ?? parseDate(from: window.occurredAt),
                                              resetAt: parseDate(from: window.resetAt),
                                              now: now)
        }

        /// The freshest window wins, not the smallest reading.  The payload
        /// carries pool copies that are days old and read zero, and taking the
        /// smallest reading picked those, so the widget said the pool was spent
        /// while the app had already recovered it (owner, Oct-22-2026).
        func isFresher(_ candidate: WireRawWindow, than current: WireRawWindow?) -> Bool {
            guard let current else { return true }
            let candidateFresh = isFresh(candidate)
            let currentFresh = isFresh(current)
            if candidateFresh != currentFresh { return candidateFresh }
            return (parseDate(from: candidate.occurredAt) ?? .distantPast)
                > (parseDate(from: current.occurredAt) ?? .distantPast)
        }

        let readings = windows.map { quotaReading($0, providerKey: "google-antigravity") }
        let selected = QuotaCardProjection.selectedPoolIndices(in: readings, poolKey: poolKey, now: now).map { windows[$0] }
        fiveHourWin = selected.first { QuotaCardProjection.antigravityPeriod(quotaReading($0, providerKey: "google-antigravity")) == "5h" }
        weeklyWin = selected.first { QuotaCardProjection.antigravityPeriod(quotaReading($0, providerKey: "google-antigravity")) == "weekly" }

        let weeklyPct = weeklyWin?.remainingPercent
        // Only a fresh window may spend the pool.  A pool copy that is days old
        // is not evidence about the pool now.
        let weeklyExhausted = isFresh(weeklyWin)
            && QuotaCapRule.isExhausted(remainingPercent: weeklyPct,
                                        providerSaysExhausted: weeklyWin?.isExhausted ?? false)

        if let f = fiveHourWin {
            let reset = parseDate(from: f.resetAt)
            let fiveHourSpent = isFresh(fiveHourWin)
                && QuotaCapRule.isExhausted(remainingPercent: f.remainingPercent,
                                            providerSaysExhausted: f.isExhausted ?? false)
            childWindows.append(WidgetWindowItem(
                id: f.id,
                label: "5-hour window",
                cadence: "5h",
                // The reading the phone would publish for the same window, so
                // a spent allowance the payload left without a figure still
                // carries one here and its cap line survives.
                remainingPercent: QuotaCapRule.publishedReading(remainingPercent: f.remainingPercent,
                                                                allowanceSpent: fiveHourSpent),
                resetAt: reset,
                isExhausted: fiveHourSpent,
                isMasked: weeklyExhausted,
                observedAt: parseDate(from: f.reportedAt) ?? parseDate(from: f.occurredAt),
                producerLastSeenAt: parseDate(from: f.producerLastSeenAt),
                producerStatus: f.producerStatus
            ))
        }

        // Sub-model limits (Argon) are details beside the pool, not pool
        // meters:  the pool rows stay the plan's own five-hour and weekly
        // windows (native probe: gemini detailWindows == ["Argon limit"]).
        for w in windows where !childWindows.contains(where: { $0.id == w.id }) {
            let reading = QuotaCardProjection.Reading(
                id: w.id, providerKey: "google-antigravity", label: w.label, window: w.window,
                modelId: w.modelId, modelType: w.modelType)
            guard let detail = reading.detailName else { continue }
            childWindows.append(WidgetWindowItem(
                id: w.id,
                label: detail + " limit",
                cadence: shortCadence(cadence: w.window ?? "", label: w.label),
                remainingPercent: w.remainingPercent,
                resetAt: parseDate(from: w.resetAt),
                isExhausted: QuotaCapRule.isExhausted(remainingPercent: w.remainingPercent,
                                                      providerSaysExhausted: w.isExhausted ?? false),
                observedAt: parseDate(from: w.reportedAt) ?? parseDate(from: w.occurredAt),
                producerLastSeenAt: parseDate(from: w.producerLastSeenAt),
                producerStatus: w.producerStatus,
                isModelDetail: true
            ))
        }

        if let w = weeklyWin {
            let reset = parseDate(from: w.resetAt)
            childWindows.append(WidgetWindowItem(
                id: w.id,
                label: "Weekly cap",
                cadence: "Weekly",
                // A weekly the provider reports as gone without a figure
                // publishes zero here too, so the widget carries the same
                // reading as the phone and the Mac for one account.
                remainingPercent: QuotaCapRule.publishedReading(remainingPercent: w.remainingPercent,
                                                                allowanceSpent: weeklyExhausted),
                resetAt: reset,
                isExhausted: weeklyExhausted,
                isMasked: false,
                observedAt: parseDate(from: w.reportedAt) ?? parseDate(from: w.occurredAt),
                producerLastSeenAt: parseDate(from: w.producerLastSeenAt),
                producerStatus: w.producerStatus
            ))
        }

        // The headline reads the pool's own meters only:  a spent per-model
        // detail (a 0% Argon limit) sits beside the pool and must not drag
        // its figure to zero - the same exclusion the phone's
        // cardRemainingPercent applies with isSubModelLimit.
        let primary = childWindows.filter { !$0.isModelDetail }
        let fresh = primary.filter { $0.isFresh(now: now) && !$0.isMasked }
        let fallback = primary.filter { !$0.isMasked }
        let controllingPct = (fresh.isEmpty ? fallback : fresh).compactMap(\.remainingPercent).min()
        let isExhausted = weeklyExhausted || QuotaCapRule.isAtCap(remainingPercent: fresh.compactMap(\.remainingPercent).min())
        // Sub-model details arrive only through the detail loop above:
        // appending buildPlatformItem's detailWindows here added a second
        // copy of every Argon row beside the loop's own (native probe:
        // gemini detailWindows == ["Argon limit"], not two).
        let nearestReset = childWindows.compactMap(\.resetAt).filter { $0 > now }.min()
            ?? childWindows.compactMap(\.resetAt).min()

        let poolSub = poolKey == "gemini" ? "Gemini" : "Third-Party"
        let subtitle = WidgetPlatformDisplay.subtitle(
            planMetadata: nil,
            automaticPlanName: nil,
            poolSubtitle: poolSub,
            providerKey: "google-antigravity"
        ) ?? (poolKey == "gemini" ? "Gemini Models" : "Third-Party Models")

        return WidgetPlatformItem(
            id: "antigravity-\(poolKey)",
            providerKey: "google-antigravity",
            title: title,
            subtitle: subtitle,
            remainingPercent: controllingPct,
            resetAt: nearestReset,
            isExhausted: isExhausted,
            isMasked: false,
            windows: childWindows,
            iconHint: iconHint,
            defaultWindowLabel: defaultLabel,
            planMetadata: nil
        )
    }

    private static func canonicalPlatformKey(
        for raw: WireRawWindow,
        manifest: [WireProviderGroup]? = nil
    ) -> (key: String, title: String, providerKey: String) {
        let legacy = canonicalPlatformKeyLegacy(for: raw)
        // Server-first: when the manifest lists this provider, its label
        // wins.  Generic over the manifest's keys, so a provider added purely
        // via the backend manifest gets its server label with no app change.
        // (The manifest lookup is by the window's canonical key — never by
        // substring — so unrelated windows can never collapse onto one entry.)
        if let manifest,
           let group = manifest.first(where: {
               canonicalManifestKey(provider: $0.provider, providerKey: $0.providerKey, via: $0.via) == legacy.key
           }) {
            let label = group.providerLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = WidgetPlatformDisplay.title(
                canonicalKey: legacy.key,
                manifestProviderLabel: label.isEmpty ? nil : label,
                wireProvider: raw.provider
            )
            return (legacy.key, title, legacy.providerKey)
        }
        let title = WidgetPlatformDisplay.title(
            canonicalKey: legacy.key,
            manifestProviderLabel: legacy.title,
            wireProvider: raw.provider
        )
        return (legacy.key, title, legacy.providerKey)
    }

    /// The pre-manifest hardcoded mapping.  Kept as the offline fallback and
    /// as the canonical-key computation the manifest lookup keys off.
    private static func canonicalPlatformKeyLegacy(for raw: WireRawWindow) -> (key: String, title: String, providerKey: String) {
        let pKey = (raw.providerKey ?? raw.provider).lowercased()
        let prov = raw.provider.lowercased()
        let id = raw.id.lowercased()

        if pKey.contains("anthropic") || prov.contains("anthropic") || prov.contains("claude") {
            return ("anthropic", WidgetPlatformDisplay.title(canonicalKey: "anthropic"), "anthropic")
        }
        if pKey.contains("openai") || prov.contains("openai") || prov.contains("codex") {
            return ("openai", "Codex", "openai")
        }
        if pKey.contains("minimax") || prov.contains("minimax") {
            return ("minimax", "MiniMax", "minimax")
        }
        // Before the legacy substring rules: any "code"-bearing id (for
        // example local-mac:zcode:...) would otherwise land on Muse Code.
        if pKey.contains("zcode") || prov.contains("zcode") || pKey == "z.ai" || prov == "z.ai" || id.contains("zcode") {
            return ("zcode", "ZCode", "zcode")
        }
        if pKey.contains("muse-assist") || prov.contains("muse-assist") || prov.contains("muse assist") || id.contains("assist") {
            return ("muse-assist", "Muse Assist", "muse-assist")
        }
        if pKey.contains("muse-code") || prov.contains("muse-code") || prov.contains("muse code") || id.hasPrefix("local-mac:muse-code:") {
            return ("muse-code", "Muse Code", "muse-code")
        }
        if pKey.contains("muse") || prov.contains("muse") {
            return ("muse-assist", "Muse Assist", "muse-assist")
        }
        if pKey.contains("grok-bot") || prov.contains("grok-bot") || prov.contains("grok bot") || id.contains("grok-bot") {
            return ("grok-bot", "Grok Bot", "grok-bot")
        }
        if pKey.contains("cursor") || prov.contains("cursor") {
            return ("cursor", "Cursor", "cursor")
        }
        let canonical = CompanionProviderRouting.canonicalKey(
            provider: raw.provider, providerKey: raw.providerKey, via: raw.via)
        if canonical == "xai" {
            return ("xai", WidgetPlatformDisplay.title(canonicalKey: "xai", wireProvider: raw.provider), "xai")
        }
        if canonical == "grok" {
            return ("grok", WidgetPlatformDisplay.title(canonicalKey: "grok", wireProvider: raw.provider), "grok")
        }
        let fallbackKey = canonicalManifestKey(
            provider: raw.provider, providerKey: raw.providerKey, via: raw.via)
        let key = fallbackKey.isEmpty ? "other" : fallbackKey
        let title = WidgetPlatformDisplay.title(canonicalKey: key, wireProvider: raw.provider)
        return (key, title, fallbackKey.isEmpty ? key : fallbackKey)
    }

    /// Mirror of `QuotaProviders.canonicalKey` for the wire manifest.  Kept
    /// local because the widget bundle cannot import the Mac-side helpers.
    static func canonicalManifestKey(provider: String, providerKey: String? = nil, via: String?) -> String {
        CompanionProviderRouting.canonicalKey(provider: provider, providerKey: providerKey, via: via)
    }

    /// The manifest's `iconHint` for the canonicalized key, if any.
    private static func iconHint(for canonicalKey: String, in manifest: [WireProviderGroup]?) -> String? {
        guard let manifest else { return nil }
        return manifest.first {
            canonicalManifestKey(provider: $0.provider, providerKey: $0.providerKey, via: $0.via) == canonicalKey
        }?.iconHint
    }

    /// The manifest's `terms.defaultWindowLabel` for the canonicalized key.
    private static func defaultWindowLabel(for canonicalKey: String, in manifest: [WireProviderGroup]?) -> String? {
        guard let manifest else { return nil }
        return manifest.first {
            canonicalManifestKey(provider: $0.provider, providerKey: $0.providerKey, via: $0.via) == canonicalKey
        }?.terms?.defaultWindowLabel
    }

    public static func formatCadence(_ label: String, window: String? = nil, resetAt: Date? = nil) -> String {
        QuotaWindowVocabulary.standardCadence(
            windowToken: window,
            label: label,
            resetAt: resetAt,
            periodStart: nil
        )
    }

    // MARK: - Placeholder Data for Previews and Gallery

    public static var placeholders: [WidgetPlatformItem] {
        let now = Date()
        return [
            WidgetPlatformItem(
                id: "anthropic",
                providerKey: "anthropic",
                title: WidgetPlatformDisplay.title(canonicalKey: "anthropic"),
                subtitle: "5h · 7d",
                remainingPercent: 82.0,
                resetAt: now.addingTimeInterval(3600 * 3 + 720),
                isExhausted: false,
                isMasked: false,
                windows: [
                    WidgetWindowItem(
                        id: "claude-5h",
                        label: "5-hour window",
                        cadence: "5h",
                        remainingPercent: 82.0,
                        resetAt: now.addingTimeInterval(3600 * 3 + 720)
                    ),
                    WidgetWindowItem(
                        id: "claude-7d",
                        label: "7-day window",
                        cadence: "7d",
                        remainingPercent: 64.0,
                        resetAt: now.addingTimeInterval(3600 * 24 * 4)
                    )
                ]
            ),
            WidgetPlatformItem(
                id: "cursor",
                providerKey: "cursor",
                title: "Cursor",
                subtitle: "Monthly",
                remainingPercent: 45.0,
                resetAt: now.addingTimeInterval(3600 * 24 * 12),
                isExhausted: false,
                isMasked: false,
                windows: [
                    WidgetWindowItem(
                        id: "cursor-monthly",
                        label: "Monthly window",
                        cadence: "Monthly",
                        remainingPercent: 45.0,
                        resetAt: now.addingTimeInterval(3600 * 24 * 12)
                    )
                ]
            ),
            // The decisive MiniMax edge case, not a happy-path row:  the
            // supplementary video daily sits between the plan's own windows
            // with the rewritten display label the widget actually receives
            // ("1d window" - the rewrite drops the Hailuo/video tokens) and
            // the carried identity flag.  A selection regression shows up in
            // the render as a "1d" bar displacing the weekly coding window
            // (owner 2026-11-06: "Widget says 1d instead of 7d").
            WidgetPlatformItem(
                id: "minimax",
                providerKey: "minimax",
                title: "MiniMax",
                subtitle: "5h · 7d",
                remainingPercent: 5.0,
                resetAt: now.addingTimeInterval(300000),
                isExhausted: false,
                isMasked: false,
                windows: [
                    WidgetWindowItem(
                        id: "minimax-5h",
                        label: "5-hour window",
                        cadence: "5h",
                        remainingPercent: 81.0,
                        resetAt: now.addingTimeInterval(7000)
                    ),
                    WidgetWindowItem(
                        id: "minimax-video",
                        label: "1d window",
                        cadence: "1d",
                        remainingPercent: 100.0,
                        resetAt: now.addingTimeInterval(70000),
                        isSupplementaryVideoQuota: true
                    ),
                    WidgetWindowItem(
                        id: "minimax-7d",
                        label: "weekly window",
                        cadence: "7d",
                        remainingPercent: 5.0,
                        resetAt: now.addingTimeInterval(300000)
                    )
                ]
            ),
            WidgetPlatformItem(
                id: "antigravity-gemini",
                providerKey: "google-antigravity",
                title: "Gemini",
                subtitle: "5h · 7d",
                remainingPercent: 74.0,
                resetAt: now.addingTimeInterval(3600 * 24 * 5),
                isExhausted: false,
                isMasked: false,
                windows: [
                    WidgetWindowItem(
                        id: "antigravity-gemini-5h",
                        label: "5-hour window",
                        cadence: "5h",
                        remainingPercent: 74.0,
                        resetAt: now.addingTimeInterval(3600 * 4)
                    ),
                    WidgetWindowItem(
                        id: "antigravity-gemini-weekly",
                        label: "Weekly cap",
                        cadence: "Weekly",
                        remainingPercent: 88.0,
                        resetAt: now.addingTimeInterval(3600 * 24 * 5)
                    )
                ]
            )
        ]
    }
}
