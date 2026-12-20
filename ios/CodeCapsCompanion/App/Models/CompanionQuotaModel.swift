import Foundation
import Security
import SwiftUI
import UserNotifications

#if os(iOS)
import UIKit
#endif

public struct CompanionInAppAlert: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let body: String
    public let kind: UsageAlertKind
    public let sourceInstanceId: String?
}

/// Whether the companion shows only this device's readings or every synced source.
public enum CompanionSourceScope: String, CaseIterable, Identifiable, Sendable {
    case thisIPhone = "This iPhone"
    case allSources = "All Sources"

    public var id: String { rawValue }

    /// The label the source-scope picker shows.
    ///
    /// The stored raw value still says "This iPhone" because that is what it
    /// always was and it is what a saved preference is keyed on.  The app
    /// ships for iPhone and iPad, and the label on screen has to name the
    /// device the reader is actually holding.
    public var displayTitle: String {
        title(for: Self.currentDeviceFamily)
    }

    /// The device word the picker label uses: "iPhone", "iPad" or "Mac".
    public static var currentDeviceFamily: String {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #else
        return "Mac"
        #endif
    }

    /// The label for a given device family.
    ///
    /// It is separate from the idiom lookup so the wording can be checked
    /// without a device.
    public func title(for family: String) -> String {
        switch self {
        case .thisIPhone: return "This \(family)"
        case .allSources: return rawValue
        }
    }
}
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Formats dates from ISO8601 strings or timestamp numbers.
public enum CompanionDateFormatter {
    private static let isoFormatter = ISO8601DateFormatter()
    private static let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    public static func date(from string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        if let parsed = isoFormatter.date(from: string) { return parsed }
        if let parsed = fractionalFormatter.date(from: string) { return parsed }
        if let seconds = Double(string), seconds.isFinite {
            return Date(timeIntervalSince1970: seconds)
        }
        return nil
    }
}

/// An individual quota window or time period within a platform.
public struct CompanionWindowItem: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let cadence: String
    public let remainingPercent: Double?
    public let resetAt: Date?
    public let source: String?
    public let via: String?
    public let isDuplicateSource: Bool
    public let isExhausted: Bool
    public let isMasked: Bool
    /// Whether this window is a supplementary video allowance beside the
    /// subscription rather than inside it.
    ///
    /// Computed with the shared `QuotaCapRule`, so the phone skips exactly the
    /// windows the Mac skips and the two surfaces cannot disagree about which
    /// window is allowed to stand in for a plan hitting its cap.
    public let isSupplementaryVideoQuota: Bool
    /// Whether this window is a scoped pool allowance beside the subscription.
    public let isScopedPoolAllowance: Bool
    /// Whether this window is a model-specific sub-quota rather than the
    /// platform's primary shared pool quota.
    public let isSubModelLimit: Bool
    public let absoluteRemaining: Double?
    public let absoluteLimit: Double?
    public let quotaUnit: String?
    /// When this feed last reported the window (wire `reportedAt`, else `occurredAt`).
    public let reportedAt: Date?
    public let confirmedAt: Date?
    /// When the server last sighted this window's producer, and what that
    /// producer reported then (wire `producerLastSeenAt` / `producerStatus`,
    /// attached by Usage Monitor's projection from its liveness records).  A
    /// producer that keeps reporting an unchanged reading — or that reports
    /// it measured no usage in the current period — is alive, so its
    /// sighting vouches for the reading the way a confirmation does.  Nil in
    /// snapshots recorded before the phone carried them.
    public let producerLastSeenAt: Date?
    public let producerStatus: String?
    public let producerInstanceId: String?
    /// Normalized allowance key used to pair primary and mirror windows.
    public let normalizedWindowKey: String
    /// The producer's own window token, exactly as it arrived, or nil when the
    /// payload carried none.  The Mac asks whether a token is present, not
    /// what it means, so a window's formatted `cadence` cannot stand in for it.
    public let rawWindowToken: String?
    /// The model a sub-model quota belongs to ("Fable"), in the provider's own
    /// words, resolved at build time through the shared `SubModelNaming` rule,
    /// so the phone names the window exactly the way the Mac does.  Nil for a
    /// primary window, and in snapshots recorded before the phone carried it.
    public let subModelName: String?

    public init(
        id: String,
        label: String,
        cadence: String,
        remainingPercent: Double?,
        resetAt: Date?,
        source: String? = nil,
        via: String? = nil,
        isDuplicateSource: Bool = false,
        isExhausted: Bool = false,
        isMasked: Bool = false,
        isSupplementaryVideoQuota: Bool = false,
        isScopedPoolAllowance: Bool = false,
        isSubModelLimit: Bool = false,
        absoluteRemaining: Double? = nil,
        absoluteLimit: Double? = nil,
        quotaUnit: String? = nil,
        reportedAt: Date? = nil,
        confirmedAt: Date? = nil,
        producerLastSeenAt: Date? = nil,
        producerStatus: String? = nil,
        normalizedWindowKey: String = "",
        producerInstanceId: String? = nil,
        rawWindowToken: String? = nil,
        subModelName: String? = nil
    ) {
        self.id = id
        self.rawWindowToken = rawWindowToken
        self.subModelName = subModelName
        self.label = label
        self.cadence = cadence
        self.remainingPercent = remainingPercent
        self.resetAt = resetAt
        self.source = source
        self.via = via
        self.isDuplicateSource = isDuplicateSource
        self.isExhausted = isExhausted
        self.isMasked = isMasked
        self.isSupplementaryVideoQuota = isSupplementaryVideoQuota
        self.isScopedPoolAllowance = isScopedPoolAllowance
        self.isSubModelLimit = isSubModelLimit
        self.absoluteRemaining = absoluteRemaining
        self.absoluteLimit = absoluteLimit
        self.quotaUnit = quotaUnit
        self.reportedAt = reportedAt
        self.confirmedAt = confirmedAt
        self.producerLastSeenAt = producerLastSeenAt
        self.producerStatus = producerStatus
        self.producerInstanceId = producerInstanceId
        self.normalizedWindowKey = normalizedWindowKey.isEmpty
            ? Self.fallbackNormalizedWindowKey(cadence: cadence, label: label, resetAt: resetAt)
            : normalizedWindowKey
    }

    static func fallbackNormalizedWindowKey(cadence: String, label: String, resetAt: Date?) -> String {
        QuotaWindowVocabulary.standardCadence(
            windowToken: cadence,
            label: label,
            resetAt: resetAt
        ).lowercased()
    }

    /// The same window, marked as a duplicate source or not.
    ///
    /// Which reading of a period is the row is decided by the reading's own
    /// age, so the two readings of one period can swap places, and the flag
    /// has to follow them:  the window that takes the row is the primary one
    /// again, and the one it replaced is the second source.
    func markedAsDuplicateSource(_ isDuplicate: Bool) -> CompanionWindowItem {
        CompanionWindowItem(
            id: id,
            label: label,
            cadence: cadence,
            remainingPercent: remainingPercent,
            resetAt: resetAt,
            source: source,
            via: via,
            isDuplicateSource: isDuplicate,
            isExhausted: isExhausted,
            isMasked: isMasked,
            isSupplementaryVideoQuota: isSupplementaryVideoQuota,
            isScopedPoolAllowance: isScopedPoolAllowance,
            isSubModelLimit: isSubModelLimit,
            absoluteRemaining: absoluteRemaining,
            absoluteLimit: absoluteLimit,
            quotaUnit: quotaUnit,
            reportedAt: reportedAt,
            confirmedAt: confirmedAt,
            producerLastSeenAt: producerLastSeenAt,
            producerStatus: producerStatus,
            normalizedWindowKey: normalizedWindowKey,
            producerInstanceId: producerInstanceId,
            rawWindowToken: rawWindowToken,
            subModelName: subModelName
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, cadence, remainingPercent, resetAt, source, via
        case isDuplicateSource, isExhausted, isMasked
        case isSupplementaryVideoQuota, isScopedPoolAllowance, isSubModelLimit
        case absoluteRemaining, absoluteLimit, quotaUnit
        case reportedAt, confirmedAt, observedAt, normalizedWindowKey, producerInstanceId, rawWindowToken, subModelName
        case producerLastSeenAt, producerStatus
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        label = try container.decode(String.self, forKey: .label)
        cadence = try container.decode(String.self, forKey: .cadence)
        producerInstanceId = try container.decodeIfPresent(String.self, forKey: .producerInstanceId)
        rawWindowToken = try container.decodeIfPresent(String.self, forKey: .rawWindowToken)
        subModelName = try container.decodeIfPresent(String.self, forKey: .subModelName)
        remainingPercent = try container.decodeIfPresent(Double.self, forKey: .remainingPercent)
        resetAt = try container.decodeIfPresent(Date.self, forKey: .resetAt)
        source = try container.decodeIfPresent(String.self, forKey: .source)
        via = try container.decodeIfPresent(String.self, forKey: .via)
        isDuplicateSource = try container.decodeIfPresent(Bool.self, forKey: .isDuplicateSource) ?? false
        isExhausted = try container.decodeIfPresent(Bool.self, forKey: .isExhausted) ?? false
        isMasked = try container.decodeIfPresent(Bool.self, forKey: .isMasked) ?? false
        isSupplementaryVideoQuota = try container.decodeIfPresent(Bool.self, forKey: .isSupplementaryVideoQuota) ?? false
        isScopedPoolAllowance = try container.decodeIfPresent(Bool.self, forKey: .isScopedPoolAllowance) ?? false
        isSubModelLimit = try container.decodeIfPresent(Bool.self, forKey: .isSubModelLimit) ?? false
        absoluteRemaining = try container.decodeIfPresent(Double.self, forKey: .absoluteRemaining)
        absoluteLimit = try container.decodeIfPresent(Double.self, forKey: .absoluteLimit)
        quotaUnit = try container.decodeIfPresent(String.self, forKey: .quotaUnit)
        reportedAt = try container.decodeIfPresent(Date.self, forKey: .reportedAt)
            ?? container.decodeIfPresent(Date.self, forKey: .observedAt)
        confirmedAt = try container.decodeIfPresent(Date.self, forKey: .confirmedAt)
        producerLastSeenAt = try container.decodeIfPresent(Date.self, forKey: .producerLastSeenAt)
        producerStatus = try container.decodeIfPresent(String.self, forKey: .producerStatus)
        let decodedKey = try container.decodeIfPresent(String.self, forKey: .normalizedWindowKey) ?? ""
        normalizedWindowKey = decodedKey.isEmpty
            ? Self.fallbackNormalizedWindowKey(cadence: cadence, label: label, resetAt: resetAt)
            : decodedKey
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(label, forKey: .label)
        try container.encode(cadence, forKey: .cadence)
        try container.encodeIfPresent(remainingPercent, forKey: .remainingPercent)
        try container.encodeIfPresent(resetAt, forKey: .resetAt)
        try container.encodeIfPresent(source, forKey: .source)
        try container.encodeIfPresent(via, forKey: .via)
        try container.encode(isDuplicateSource, forKey: .isDuplicateSource)
        try container.encode(isExhausted, forKey: .isExhausted)
        try container.encode(isMasked, forKey: .isMasked)
        try container.encode(isSupplementaryVideoQuota, forKey: .isSupplementaryVideoQuota)
        try container.encode(isScopedPoolAllowance, forKey: .isScopedPoolAllowance)
        try container.encode(isSubModelLimit, forKey: .isSubModelLimit)
        try container.encodeIfPresent(absoluteRemaining, forKey: .absoluteRemaining)
        try container.encodeIfPresent(absoluteLimit, forKey: .absoluteLimit)
        try container.encodeIfPresent(quotaUnit, forKey: .quotaUnit)
        try container.encodeIfPresent(reportedAt, forKey: .reportedAt)
        try container.encodeIfPresent(confirmedAt, forKey: .confirmedAt)
        try container.encodeIfPresent(producerLastSeenAt, forKey: .producerLastSeenAt)
        try container.encodeIfPresent(producerStatus, forKey: .producerStatus)
        try container.encodeIfPresent(producerInstanceId, forKey: .producerInstanceId)
        try container.encodeIfPresent(rawWindowToken, forKey: .rawWindowToken)
        try container.encodeIfPresent(subModelName, forKey: .subModelName)
        try container.encode(normalizedWindowKey, forKey: .normalizedWindowKey)
    }

    /// Whether `reportedAt` is within the disagreement alert freshness window.
    public func isFreshForSourceDiscrepancy(now: Date = Date()) -> Bool {
        FleetSourceDisagreement.isReportedWithinAlertWindow(reportedAt, now: now)
    }

    public var isMacCodeCapsReading: Bool {
        FleetMacReading.isMacCodeCapsReading(id: id, source: source, via: via)
    }

    /// Compact cadence beside a meter bar (`5h`, `7d`, `1m`, `+`), matching Mac Glance.
    public var meterCaption: String {
        // A window that states its cadence is read by that cadence.  The plan
        // label only hints at a month when the window names no cadence of its
        // own (owner 2026-11-09:  the Cursor pool window read `1m` while every
        // other xAI row read `7d`).
        let monthlyHint = cadence.isEmpty && label.lowercased().contains("plan")
        let token = QuotaWindowVocabulary.popoverCaption(
            windowToken: cadence.isEmpty ? nil : cadence,
            label: label,
            resetAt: resetAt,
            monthlyHint: monthlyHint
        )
        return token == "+" ? (QuotaWindowVocabulary.isExtraAllowanceLabel(label) ? "Extra" : "Limit") : token
    }

    /// The cadence in the words an at-cap line uses: "7-day", "5-hour".  The
    /// window already carries the canonical cadence, so this only re-derives it
    /// when a window arrived with something else.
    public var atCapCadenceLabel: String {
        QuotaWindowVocabulary.atCapCadence(cadence: cadence, resetAt: resetAt)
    }

    public var displayPercent: String {
        if isMasked { return "n/a" }
        guard let remainingPercent, remainingPercent.isFinite else { return "—" }
        return "\(Int(min(100, max(0, remainingPercent)).rounded()))%"
    }

    public var statusColor: Color {
        if isMasked { return .secondary }
        guard let remainingPercent, remainingPercent.isFinite else { return .secondary }
        if remainingPercent <= 0 { return CompanionTheme.danger }
        if remainingPercent < 20 { return CompanionTheme.warning }
        return CompanionTheme.accent
    }

    public func countdown(now: Date = Date()) -> String {
        guard let resetAt else { return "" }
        let seconds = resetAt.timeIntervalSince(now)
        guard seconds > 0 else { return "due" }
        let minutes = max(1, Int(ceil(seconds / 60)))
        if minutes >= 1440 { return "\(minutes / 1440)d \((minutes % 1440) / 60)h" }
        if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m" }
        return "\(minutes)m"
    }

    public func elapsedFraction(now: Date = Date()) -> Double? {
        guard let resetAt else {
            if let pct = remainingPercent, pct >= 100 { return 0.0 }
            return nil
        }
        // The shared resolver, the same one the Mac's caption and the Mac's
        // marker ask, so the marker on the phone is drawn for the period the
        // caption beside it names.
        guard let period = ResetAlarmCadence.resolve(token: cadence, label: label),
              let start = ResetAlarmCadence.start(of: period, endingAt: resetAt) else { return nil }
        let duration = resetAt.timeIntervalSince(start)
        guard duration > 0 else { return nil }
        let elapsed = now.timeIntervalSince(start)
        return min(1.0, max(0.0, elapsed / duration))
    }

    /// Whether this window's reading is recent enough to believe.
    ///
    /// The phone's windows come from a live pull of the same feed the Mac
    /// reads, and they carry the same timestamp:  the wire's `reportedAt` when
    /// it has one, else the reading's own `occurredAt`, which is the field the
    /// Mac calls `occurredAt` too.  So the phone asks the shared rule, with the
    /// shared threshold, and the two surfaces answer the same question about
    /// one account the same way.  A window whose reset has already passed is
    /// waiting for a fresh reading, so its old number says nothing about the
    /// plan now and it cannot bind a cap.
    public func isFresh(now: Date = Date()) -> Bool {
        if producerReportsNoUsage(now: now) { return true }
        return QuotaFreshnessRule.isFresh(observedAt: freshnessObservation(now: now), resetAt: resetAt, now: now)
    }

    fileprivate func freshnessObservation(now: Date) -> Date? {
        var candidates: [Date] = []
        if let confirmation = QuotaFreshnessRule.validConfirmation(
            confirmedAt, measuredAt: reportedAt, resetAt: resetAt, now: now) {
            candidates.append(confirmation)
        }
        if let liveness = producerLivenessBasis(now: now) {
            candidates.append(liveness)
        }
        return candidates.max() ?? reportedAt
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
            producerLastSeenAt, measuredAt: reportedAt, resetAt: resetAt, now: now)
    }

    /// Whether the producer has been sighted recently reporting it measured
    /// nothing in this window's current period.  That report is itself
    /// current information about the window — the producer is alive and the
    /// allowance is untouched — so the row is current however old the last
    /// numeric reading is.  Mirrors QuotaCore's
    /// `QuotaWindowSnapshot.producerReportsNoUsage`, so the phone and the
    /// Mac answer the same question about one account the same way.
    public func producerReportsNoUsage(now: Date = Date()) -> Bool {
        producerStatus == "no_usage"
            && QuotaFreshnessRule.isReadingRecent(observedAt: producerLastSeenAt, now: now)
    }

    /// The "how old is this number" cue for a live-period window whose
    /// reading is older than the shared freshness threshold.  The number
    /// stays - it is the last known state, not an invented one - but it is
    /// labeled stale with when the feed last reported it, the way the Mac's
    /// dashboard marks a stale reading instead of passing it off as current
    /// (Muse Code read 35% for days on a stalled pipeline while the plan was
    /// spent, owner 2026-11-06).  Nil when the reading is fresh; when the
    /// period has already ended, which the dead-copy path speaks for; when
    /// the window is masked; or when the feed never dated the reading, which
    /// is unverified rather than stale.
    ///
    /// An exhausted window keeps the cue too, worded as the last-known age
    /// rather than "stale":  the cap itself stays believed (that is
    /// `QuotaFreshnessRule.isFresh`'s at-cap branch, which exists so a spent
    /// allowance binds the cap for the rest of its cycle).  Nothing in this
    /// repo's readers skips polling while spent - each one runs on every
    /// refresh and restamps `occurredAt`.  Whether an external feed producer
    /// polls a spent allowance is not established here, so an old timestamp
    /// does not prove the feed stopped; it does mean the number has not been
    /// re-confirmed in that time, and the row must not read as a fresh
    /// confirmation of the cap.  Showing the age changes no cap, quota or
    /// alarm decision; it only dates the reading.
    public func staleReadingCue(now: Date = Date()) -> String? {
        guard !isMasked else { return nil }
        if producerReportsNoUsage(now: now) { return nil }
        if let cue = QuotaStalenessRule.cue(observedAt: freshnessObservation(now: now),
                                            resetAt: resetAt,
                                            now: now,
                                            isAtCap: isExhausted) {
            return cue
        }
        // Only an UNDATED reading falls through here: a dated one that cue
        // passed is fresh or its period ended, and both keep the silence the
        // shared rule chose.  A reading the feed never dated must not pass as
        // current - silence is what a fresh bar looks like, and this row's
        // number has no age to trust (owner, Nov-15-2026 stale-feed
        // screenshot).
        guard reportedAt == nil else { return nil }
        return QuotaStalenessRule.undatedCue(hasReading: remainingPercent != nil
            || absoluteRemaining != nil || absoluteLimit != nil)
    }

    /// The caption a meter or window row leads with:  the cadence, plus the
    /// model's own name when the cadence alone would leave two of the
    /// platform's bars reading the same - Claude's own weekly and the Fable
    /// weekly both said "7d" while reading 84% and 100% (owner, 2026-11-06).
    public var caption: String {
        guard let subModelName, !subModelName.isEmpty else { return meterCaption }
        return "\(meterCaption) \(subModelName)"
    }

    /// Companion meters use hyphenated cadence only; no secondary qualifier line.
    public var barQualifier: String { "" }

    /// Countdown or a placeholder when an extra allowance has no reset clock.
    public func meterCountdown(now: Date = Date()) -> String {
        if QuotaWindowVocabulary.isExtraAllowanceLabel(label), resetAt == nil { return "—" }
        let cd = countdown(now: now)
        return cd.isEmpty ? "—" : cd
    }

    public var isShortCadence: Bool {
        QuotaMeterCadence.isShort(
            windowToken: rawWindowToken,
            label: label,
            cadence: cadence,
            resetAt: resetAt,
            isSupplementaryVideoQuota: isSupplementaryVideoQuota
        )
    }

    public var cadencePeriodSeconds: TimeInterval {
        ResetAlarmCadence.periodSeconds(token: cadence, label: label)
            ?? (isShortCadence ? 5 * 3_600 : 7 * 86_400)
    }
}

/// One textual detail row for a platform (detected plan, plan, cost, renewal, notes).
public struct CompanionProviderDetailRow: Identifiable, Codable, Equatable, Sendable {
    public let label: String
    public let value: String
    public var id: String { label }

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

/// An overarching platform section displayed in the CodeCaps iOS companion app.
/// Holds all active time periods / windows for that platform, plus any duplicate sources folded under it.
public struct CompanionQuotaItem: Identifiable, Codable, Equatable {
    public let id: String
    public let providerKey: String
    public let title: String
    public let subtitle: String?
    public let remainingPercent: Double?
    public let resetAt: Date?
    public let isExhausted: Bool
    /// This provider's own reset-alarm pick, shown by its row's bell while
    /// All is off.  Whether the alarm is actually on also depends on All.
    public var isAlarmEnabled: Bool
    public let windows: [CompanionWindowItem]
    public let duplicateWindows: [CompanionWindowItem]
    /// Server-supplied icon hint (Phase 2 backend manifest).  Optional, so
    /// older snapshots still decode; populated only when the iOS companion
    /// received an envelope with `providerGroups[].iconHint`.
    public let iconHint: String?
    /// Server-supplied fallback window label for this provider.  Used by the
    /// widget when the provider has no windows yet.
    public let defaultWindowLabel: String?
    public let planMetadata: PlanMetadata?
    /// When the newest dead copy was observed, if the payload carried any.
    /// A card whose windows are all copies of periods that have already ended
    /// says it is waiting for a fresh reading, with this time, instead of
    /// drawing nothing or reviving a figure whose window is over.
    public let deadCopyObservedAt: Date?

    public var companionDisplayTitle: String {
        if providerKey.lowercased().contains("alibaba") { return "Alibaba" }
        if providerKey == "github-copilot" || providerKey == "copilot" { return "Copilot" }
        return title
    }

    public var companionDisplaySubtitle: String? {
        // "Token Plan" in full, in the same subtitle style as "Gemini"
        // under Antigravity:  the plan's long name ("Alibaba Token Plan")
        // in this slot only truncated (owner 2026-12-01).  The Coding Plan
        // is a different product with its own key, so the match names the
        // plan, not just the vendor (Seer, PR #570).
        let key = providerKey.lowercased()
        if key.contains("alibaba"), key.contains("token") { return "Token Plan" }
        if key.contains("alibaba"), key.contains("coding") { return "Coding Plan" }
        // Older saved rows replaced the pool name with its exhaustion status.
        // The reset message already communicates that status separately.
        if key == "google-antigravity" {
            switch id {
            case "antigravity:gemini": return "Gemini"
            case "antigravity:third-party": return "Third-Party"
            default: break
            }
        }
        return subtitle
    }

    public var providerDetailRows: [CompanionProviderDetailRow] {
        var rows: [CompanionProviderDetailRow] = []
        if let meta = planMetadata {
            if let detected = meta.detectedPlanName, !detected.isEmpty {
                rows.append(.init(label: "Detected Plan", value: detected))
            }
            if let userPlan = meta.userPlanName, !userPlan.isEmpty {
                rows.append(.init(label: "Plan", value: userPlan))
            }
            if let cost = meta.userCostUsd, !cost.isEmpty {
                rows.append(.init(label: "Cost", value: cost))
            }
            if let renewal = meta.userRenewalDateText, !renewal.isEmpty {
                rows.append(.init(label: "Renewal", value: renewal))
            }
            if let customSubtitle = meta.userSubtitle, !customSubtitle.isEmpty {
                rows.append(.init(label: "Notes", value: customSubtitle))
            }
        }
        return rows
    }

    public var shortWindow: CompanionWindowItem? {
        if let short = windows.first(where: { $0.isShortCadence }) {
            return short
        }
        return windows.first
    }

    public var longWindow: CompanionWindowItem? {
        let nonShort = windows.filter { !$0.isShortCadence }
        if let match = nonShort.first(where: { $0.id != shortWindow?.id }) {
            return match
        }
        return windows.first(where: { $0.id != shortWindow?.id })
    }

    /// A platform card is expandable if it reports more than two allowance
    /// windows or holds provider plan details.
    public var isExpandable: Bool {
        windows.contains { $0.isSubModelLimit && ($0.label == "Fable limit" || $0.label == "Argon limit")
            && ($0.remainingPercent?.isFinite == true || $0.absoluteRemaining?.isFinite == true) }
    }

    public func cardDetailWindows(scope: CompanionSourceScope, now: Date = Date()) -> [CompanionWindowItem] {
        windows.filter { $0.isSubModelLimit }
    }

    /// Both feeds must report within this window for a source-disagreement banner.
    public static let sourceDiscrepancyFreshnessWindow: TimeInterval = FleetSourceDisagreement.alertFreshnessWindow

    public struct CardWindow: Equatable, Sendable {
        public let window: CompanionWindowItem
        public let updatedLabel: String?

        public init(window: CompanionWindowItem, updatedLabel: String?) {
            self.window = window
            self.updatedLabel = updatedLabel
        }
    }

    /// One discrepancy where an additional/duplicate source diverges from its matching primary window by at least 10 points.
    public struct SourceDiscrepancy: Identifiable, Equatable, Sendable {
        public var id: String { "\(primaryWindow.id)-\(duplicateWindow.id)" }
        public let primaryWindow: CompanionWindowItem
        public let duplicateWindow: CompanionWindowItem
        public let delta: Double
        public let description: String

        public init(primaryWindow: CompanionWindowItem, duplicateWindow: CompanionWindowItem, delta: Double, description: String) {
            self.primaryWindow = primaryWindow
            self.duplicateWindow = duplicateWindow
            self.delta = delta
            self.description = description
        }
    }

    /// Source disagreements when All Sources is on, the card shows a multi-source
    /// chip, and two fresh feeds for the same allowance differ by at least 10 points.
    public func sourceDiscrepancies(scope: CompanionSourceScope) -> [SourceDiscrepancy] {
        guard scope == .allSources, sourceCount >= 2 else { return [] }
        var results: [SourceDiscrepancy] = []
        let now = Date()
        for dup in duplicateWindows {
            guard let primary = windows.first(where: { $0.normalizedWindowKey == dup.normalizedWindowKey }) else {
                continue
            }
            if Self.sourceLooksLikeHostname(primary.source) || Self.sourceLooksLikeHostname(primary.via)
                || Self.sourceLooksLikeHostname(dup.source) || Self.sourceLooksLikeHostname(dup.via) {
                continue
            }
            let primaryReading = FleetSourceReading(
                remainingPercent: primary.remainingPercent,
                reportedAt: primary.reportedAt
            )
            let duplicateReading = FleetSourceReading(
                remainingPercent: dup.remainingPercent,
                reportedAt: dup.reportedAt
            )
            guard FleetSourceDisagreement.shouldShowDisagreementAlert(
                primary: primaryReading,
                duplicate: duplicateReading,
                now: now
            ) else { continue }
            guard let pPct = primary.remainingPercent, let dPct = dup.remainingPercent else { continue }
            let delta = abs(pPct - dPct)
            guard delta >= 10.0 else { continue }
            let desc = "Sources differ · \(Int(pPct.rounded()))% and \(Int(dPct.rounded()))%"
            results.append(SourceDiscrepancy(
                primaryWindow: primary,
                duplicateWindow: dup,
                delta: delta,
                description: desc
            ))
        }
        return results
    }

    public func hasSourceDiscrepancy(scope: CompanionSourceScope) -> Bool {
        guard scope == .allSources, sourceCount >= 2 else { return false }
        return !sourceDiscrepancies(scope: scope).isEmpty
    }

    /// Stable key for matching primary and mirror windows on the same allowance.
    static func allowanceKey(for window: CompanionWindowItem) -> String {
        window.normalizedWindowKey
    }

    private static func sourceLooksLikeHostname(_ value: String?) -> Bool {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return false }
        return raw.contains(".") && !raw.contains(" ")
    }

    /// Main-card windows: fresh Mac CodeCaps readings win; otherwise the newest feed with an Updated label.
    public func cardWindowRows(scope: CompanionSourceScope, now: Date = Date()) -> [CardWindow] {
        // A dollar balance is not a percentage of anything, so it never speaks
        // for the plan and it never draws a meter of its own (owner
        // 2026-11-09:  the Cursor card showed an empty `1-month | 1m | —` line
        // beside its one weekly meter).
        cardMeasuredRows(scope: scope, now: now).filter { !Self.isMoneyMeter($0.window) }
    }

    /// The card's measured windows, a dollar balance included.
    ///
    /// The headline and the cap verdict read the set without a dollar
    /// balance;  the two meters read it with one, because a dollar balance is
    /// all some plans have.
    private func cardMeasuredRows(scope: CompanionSourceScope, now: Date = Date()) -> [CardWindow] {
        // A scoped pool allowance (a code-review or per-model bucket) is not
        // a plan meter:  the cap rule skips it and the headline excludes it,
        // so drawing it as a bar put an empty meter beside a headline that
        // said otherwise (kody, PR #376).
        // A per-model detail (Fable) is a card detail row, not a card meter,
        // and a wire plan caption ("Plan" with no reading) is not an
        // allowance at all:  neither takes a short/long slot or the headline
        // (native probe, PR #367).
        let resolved = windows.filter { !$0.isScopedPoolAllowance && !$0.isSubModelLimit
                && !(($0.label == "Plan" || $0.cadence == "Plan") && $0.remainingPercent == nil) }
            .map { primary in
            let key = Self.allowanceKey(for: primary)
            // This iPhone: only this device's primary windows. All Sources: fold
            // in mirror feeds so Mac/fleet readings can win when fresher.
            let mirrors: [CompanionWindowItem]
            if scope == .allSources {
                mirrors = duplicateWindows.filter { Self.allowanceKey(for: $0) == key }
            } else {
                mirrors = []
            }
            let pool = mirrors.isEmpty ? [primary] : [primary] + mirrors
            return Self.resolveCardWindow(pool: pool, now: now)
        }
        return resolved.filter {
            let window = $0.window
            let measured = window.remainingPercent?.isFinite == true
                || (window.absoluteRemaining?.isFinite == true && (window.absoluteRemaining ?? -1) >= 0)
            return measured && !window.isSupplementaryVideoQuota && !window.isScopedPoolAllowance
                && (!window.isSubModelLimit || window.label == "Fable limit" || window.label == "Argon limit")
        }
    }

    /// The windows the card's two meters may be drawn from.
    private func cardMeterRows(scope: CompanionSourceScope, now: Date = Date()) -> [CardWindow] {
        let rows = QuotaCapRule.meterWindows(cardMeasuredRows(scope: scope, now: now)) {
            Self.isMoneyMeter($0.window)
        }
        let weekly = rows.filter { $0.window.meterCaption == "7d" }
        if providerKey == "grok-bot", let best = weekly.max(by: { lhs, rhs in
            let leftCurrent = Self.isCurrentMeter(lhs.window, now: now)
            let rightCurrent = Self.isCurrentMeter(rhs.window, now: now)
            if leftCurrent != rightCurrent { return !leftCurrent && rightCurrent }
            return (lhs.window.reportedAt ?? .distantPast) < (rhs.window.reportedAt ?? .distantPast)
        }) {
            // Grok Bot's card intentionally shows one bar. Keep any other
            // allowances visible in the details and history, not on this card.
            return [best]
        }
        if providerKey == "xai", weekly.contains(where: { Self.isCurrentMeter($0.window, now: now) }) {
            // A secondary old/undated reading used to show as a generic
            // red Error next to a working weekly bar. Keep it in Latest
            // Readings, but never put it beside a current headline.
            return rows.filter { Self.isCurrentMeter($0.window, now: now) }
        }
        return rows
    }

    private static func isCurrentMeter(_ window: CompanionWindowItem, now: Date) -> Bool {
        guard let reportedAt = window.reportedAt,
              reportedAt <= now.addingTimeInterval(QuotaFreshnessRule.maximumFutureSkew) else { return false }
        return window.staleReadingCue(now: now) == nil
            && !QuotaFreshnessRule.isDeadCopy(observedAt: reportedAt, resetAt: window.resetAt, now: now)
    }

    static func isMuseAssistExtra(providerKey: String, id: String, cadence: String?, label: String,
                                  resetAt: Date?) -> Bool {
        guard providerKey == "muse-assist" else { return false }
        if QuotaWindowVocabulary.isMuseAssistExtra(providerKey: providerKey, windowToken: cadence,
                                                    label: label, resetAt: resetAt) { return true }
        guard resetAt == nil else { return false }
        // Some producer envelopes preserve identity, but normalize the copy
        // to "Other limit" and attach an opaque cadence. Recover only the
        // explicit extra bucket, not an arbitrary untimed Muse limit.
        let series = CompanionQuotaModel.allowanceSeries(forWireId: id).lowercased()
        let tail = series.split(separator: ":").suffix(2).joined(separator: ":")
        return series == "extra" || tail == "muse-assist:extra" || cadence?.lowercased() == "extra"
    }

    func isExtraAllowance(_ window: CompanionWindowItem) -> Bool {
        Self.isMuseAssistExtra(providerKey: providerKey, id: window.id, cadence: window.rawWindowToken,
                               label: window.label, resetAt: window.resetAt)
    }

    /// Whether this window is a dollar balance rather than a quota meter.
    private static func isMoneyMeter(_ window: CompanionWindowItem) -> Bool {
        QuotaCapRule.isMoneyMeter(cadenceToken: window.rawWindowToken,
                                  quotaUnit: window.quotaUnit,
                                  label: window.label)
    }

    public func cardWindows(scope: CompanionSourceScope, now: Date = Date()) -> [CompanionWindowItem] {
        cardWindowRows(scope: scope, now: now).map(\.window)
    }

    public func cardShortWindow(scope: CompanionSourceScope, now: Date = Date()) -> CardWindow? {
        let resolved = cardMeterRows(scope: scope, now: now).filter { !$0.window.isSubModelLimit }
        if providerKey == "muse-assist" {
            if let weekly = resolved.first(where: {
                QuotaWindowVocabulary.isMuseAssistWeekly(
                    providerKey: providerKey,
                    windowToken: $0.window.rawWindowToken,
                    label: $0.window.label,
                    resetAt: $0.window.resetAt
                )
            }) {
                return weekly
            }
        }
        return cardMeterPair(resolved, now: now).short
    }

    public func cardLongWindow(scope: CompanionSourceScope, now: Date = Date()) -> CardWindow? {
        let resolved = cardMeterRows(scope: scope, now: now).filter { !$0.window.isSubModelLimit }
        if providerKey == "muse-assist" {
            if let extra = resolved.first(where: { isExtraAllowance($0.window) }) {
                return extra
            }
        }
        return cardMeterPair(resolved, now: now).long
    }

    /// The card's two meters, chosen by the shared rule.
    ///
    /// The phone used to pick the second meter by "the first window that is
    /// not short", which is not a rule:  MiniMax's video allowance is a
    /// one-day window beside the real weekly one, so it won the long slot and
    /// the weekly reading the owner actually routes on was pushed into the
    /// expanded list.  The shared rule (QuotaWindowPairing.meterPair) is
    /// the one the Mac's Glance panel uses:  the window nearest to its cap on
    /// each side, with the supplementary, scoped and sub-model allowances
    /// left out because none of them is the limit the plan is sold on.
    private func cardMeterPair(_ resolved: [CardWindow], now: Date = Date()) -> (short: CardWindow?, long: CardWindow?) {
        let candidates = resolved.map { row in
            QuotaWindowPairing.MeterCandidate(
                id: row.window.id,
                remainingPercent: row.window.remainingPercent,
                resetAt: row.window.resetAt,
                isShort: row.window.isShortCadence,
                isExcluded: row.window.isSupplementaryVideoQuota
                    || row.window.isScopedPoolAllowance
                    || row.window.isSubModelLimit
                    || row.window.isMasked,
                // A reading of a period that has ended never takes a slot from
                // a live one.
                isLive: !QuotaFreshnessRule.isDeadCopy(observedAt: row.window.reportedAt,
                                                       resetAt: row.window.resetAt,
                                                       now: now)
            )
        }
        let pair = QuotaWindowPairing.meterPair(candidates)
        func card(_ candidate: QuotaWindowPairing.MeterCandidate?) -> CardWindow? {
            guard let candidate else { return nil }
            return resolved.first(where: { $0.window.id == candidate.id })
        }
        return (card(pair.short), card(pair.long))
    }

    /// The card's headline percentage: the lowest honest reading on the card.
    ///
    /// A masked window is left out, because its reading is a number that must
    /// not be believed.  The five-hour window of a pool whose weekly cap is
    /// spent reports whatever it last saw, and the card put that on its
    /// headline while the label beside it said "n/a".
    public func cardRemainingPercent(scope: CompanionSourceScope, now: Date = Date()) -> Double? {
        let primary = cardWindows(scope: scope, now: now).filter { !$0.isSubModelLimit }
        let fresh = primary.filter { $0.isFresh(now: now) }
        let readings = (fresh.isEmpty ? primary : fresh).map { window in
            CardHeadline.Reading(
                isMuseAssistExtra: isExtraAllowance(window),
                isMasked: window.isMasked,
                isScopedAllowance: window.isScopedPoolAllowance,
                remainingPercent: window.remainingPercent
            )
        }
        return CardHeadline.percent(readings)
    }

    public func cardDisplayPercent(scope: CompanionSourceScope, now: Date = Date()) -> String {
        guard let remainingPercent = cardRemainingPercent(scope: scope, now: now), remainingPercent.isFinite else { return "—" }
        return "\(Int(min(100, max(0, remainingPercent)).rounded()))%"
    }

    public func cardStatusColor(scope: CompanionSourceScope, now: Date = Date()) -> Color {
        guard let remainingPercent = cardRemainingPercent(scope: scope, now: now), remainingPercent.isFinite else { return .secondary }
        if remainingPercent <= 0 { return CompanionTheme.danger }
        if remainingPercent < 20 { return CompanionTheme.warning }
        return CompanionTheme.accent
    }

    public var sourceDetailWindows: [CompanionWindowItem] {
        windows + duplicateWindows
    }

    public func isStaleInSourceDetail(_ window: CompanionWindowItem, scope: CompanionSourceScope, now: Date = Date()) -> Bool {
        let key = Self.allowanceKey(for: window)
        let peers = sourceDetailWindows.filter { Self.allowanceKey(for: $0) == key }
        guard peers.count > 1 else { return false }
        let displayed = Self.resolveCardWindow(pool: peers, now: now).window
        return window.id != displayed.id
    }

    private static func resolveCardWindow(pool: [CompanionWindowItem], now: Date) -> CardWindow {
        let measured = pool.filter { $0.remainingPercent?.isFinite == true || $0.absoluteRemaining?.isFinite == true }
        let available = measured.isEmpty ? pool : measured
        let fresh = available.filter { $0.isFresh(now: now) }
        let candidates = fresh.isEmpty ? available : fresh
        let observations = candidates.map {
            FleetQuotaObservation(
                remainingPercent: $0.remainingPercent,
                reportedAt: $0.reportedAt,
                isMacCodeCapsReading: $0.isMacCodeCapsReading
            )
        }
        if let pick = FleetMacReading.pickCardDisplay(from: observations, now: now) {
            return CardWindow(window: candidates[pick.chosenIndex], updatedLabel: pick.updatedLabel)
        }
        return CardWindow(window: candidates[0], updatedLabel: nil)
    }

    public var sourceCount: Int {
        Set(windows.compactMap(\.source) + duplicateWindows.compactMap(\.source)).count
    }

    public init(
        id: String,
        providerKey: String,
        title: String,
        subtitle: String?,
        remainingPercent: Double?,
        resetAt: Date?,
        isExhausted: Bool,
        isAlarmEnabled: Bool,
        windows: [CompanionWindowItem] = [],
        duplicateWindows: [CompanionWindowItem] = [],
        iconHint: String? = nil,
        defaultWindowLabel: String? = nil,
        planMetadata: PlanMetadata? = nil,
        deadCopyObservedAt: Date? = nil
    ) {
        self.id = id
        self.providerKey = providerKey
        self.title = title
        self.subtitle = subtitle
        self.remainingPercent = remainingPercent
        self.resetAt = resetAt
        self.isExhausted = isExhausted
        self.isAlarmEnabled = isAlarmEnabled
        self.windows = windows
        self.duplicateWindows = duplicateWindows
        self.iconHint = iconHint
        self.defaultWindowLabel = defaultWindowLabel
        self.planMetadata = planMetadata
        self.deadCopyObservedAt = deadCopyObservedAt
    }

    public var displayPercent: String {
        guard let remainingPercent, remainingPercent.isFinite else { return "—" }
        return "\(Int(min(100, max(0, remainingPercent)).rounded()))%"
    }

    public var statusColor: Color {
        guard let remainingPercent, remainingPercent.isFinite else { return .secondary }
        if remainingPercent <= 0 { return CompanionTheme.danger }
        if remainingPercent < 20 { return CompanionTheme.warning }
        return CompanionTheme.accent
    }

    /// The window that binds this provider's cap: a spent allowance, and among
    /// the spent ones the one that resets last, because the plan stays capped
    /// until that window recovers.
    ///
    /// Mirrors the Mac's `QuotaPlatformSection.atCapWindow()`, through the
    /// shared `QuotaCapRule`, so the two surfaces cannot disagree:
    ///
    /// - A window with no reading reports no cap.  When there is a reading it
    ///   decides, so a provider's exhausted word cannot override a reading that
    ///   says there is room left.  The phone used to let it, and could announce
    ///   a cap directly above a meter that read 50%.
    /// - A stale window reports no cap.  A reading taken days ago says how the
    ///   plan looked then, not how it looks now.
    /// - A supplementary video allowance and a scoped pool allowance are
    ///   skipped:  they sit beside the subscription rather than inside it.
    /// - A primary window beats a sub-model window, so a plan with a window of
    ///   its own is capped by that one.
    /// - A masked window is skipped, because a masked reading is a real number
    ///   that must not be believed and only the Antigravity pool knows that.
    ///
    /// The windows are the card's own, resolved for the scope in view, so the
    /// cap line can never contradict the meters and the headline beside it.
    ///
    /// Owner 2026-10-21: the phone said nothing when a provider was at its
    /// cap, so a capped Codex or Antigravity plan looked like any other.
    public func atCapWindow(scope: CompanionSourceScope = .allSources, now: Date = Date()) -> CompanionWindowItem? {
        let windows = cardWindows(scope: scope, now: now)
        let facts = windows.map {
            QuotaCapRule.WindowFacts(
                id: $0.id,
                remainingPercent: $0.remainingPercent,
                resetAt: $0.resetAt,
                isFresh: $0.isFresh(now: now),
                isMasked: $0.isMasked,
                isSupplementaryVideoQuota: $0.isSupplementaryVideoQuota,
                isScopedPoolAllowance: $0.isScopedPoolAllowance,
                isSubModelLimit: $0.isSubModelLimit
            )
        }
        guard let bindingIndex = QuotaCapRule.bindingWindowIndex(in: facts) else { return nil }
        return windows[bindingIndex]
    }

    /// "7-day cap resets in 1d 13h" — the same wording the Mac's menu-bar
    /// window and PiP use, so one plan reads the same on both surfaces.
    public func atCapSummary(scope: CompanionSourceScope = .allSources, now: Date = Date()) -> String? {
        guard let window = atCapWindow(scope: scope, now: now) else { return nil }
        return QuotaWindowVocabulary.atCapSummary(cadence: window.atCapCadenceLabel,
                                                  resetAt: window.resetAt,
                                                  now: now)
    }

    /// Short weekday + time for the cap reset, matching Mac Glance e.g. "Tue 5:00 PM".
    public func atCapResetExactTime(scope: CompanionSourceScope = .allSources, now: Date = Date()) -> String? {
        guard let window = atCapWindow(scope: scope, now: now),
              let reset = window.resetAt, reset > now else { return nil }
        return reset.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    /// Dates the cap reading when it is old.  A capped card hides the meters,
    /// so without this line an at-cap row carries no age at all:  the cap
    /// itself stays believed for the rest of its cycle (that is the shared
    /// rule's at-cap branch), but an old timestamp means the reading has not
    /// been re-confirmed, and the line must not pass as a fresh confirmation
    /// (QA pixel review 2026-11-06: fully-at-cap card showed cap and reset
    /// with no timestamp).  Nil when the reading is recent; a reading the
    /// feed never dated says its age is unknown rather than passing silently,
    /// which is the same honesty the meters show.  This only dates the
    /// reading; it changes no cap, quota or alarm decision.
    public func atCapReadingAgeCue(scope: CompanionSourceScope = .allSources, now: Date = Date()) -> String? {
        guard let window = atCapWindow(scope: scope, now: now) else { return nil }
        guard let reportedAt = window.reportedAt else {
            return QuotaStalenessRule.undatedCue(hasReading: true)
        }
        guard !QuotaFreshnessRule.isReadingRecent(observedAt: window.freshnessObservation(now: now), now: now) else { return nil }
        return "updated \(UpdatedStamp.label(reportedAt, now: now))"
    }

    public var elapsedFraction: Double? {
        windows.compactMap { $0.elapsedFraction() }.first
    }

    public var providerLogoName: String? {
        let lowId = id.lowercased()
        if lowId.contains("gemini") { return "provider-gemini" }
        if lowId.contains("third-party") { return "provider-antigravity" }
        return CompanionProviderMarkAssets.catalogAssetName(providerKey: providerKey, itemId: id)
    }

    public var fallbackSymbolName: String {
        "questionmark.square.dashed"
    }

    public func countdown(now: Date = Date()) -> String {
        guard let resetAt else { return "" }
        let seconds = resetAt.timeIntervalSince(now)
        guard seconds > 0 else { return "due" }
        let minutes = max(1, Int(ceil(seconds / 60)))
        if minutes >= 1440 { return "\(minutes / 1440)d \((minutes % 1440) / 60)h" }
        if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m" }
        return "\(minutes)m"
    }
}

/// Foreground notification delegate for iOS, ensuring alerts and test notifications
/// show banners and play sound even when the user is actively viewing the app.
public final class CompanionNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    public static let shared = CompanionNotificationDelegate()

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        #if os(iOS)
        Task { @MainActor in
            completionHandler(RemotePushRegistration.shared.presentationOptions(for: notification))
        }
        #else
        if #available(iOS 14.0, *) {
            completionHandler([.banner, .sound, .badge, .list])
        } else {
            completionHandler([.alert, .sound, .badge])
        }
        #endif
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        #if os(iOS)
        Task { @MainActor in
            RemotePushRegistration.shared.recordReceived(notification: response.notification)
            completionHandler()
        }
        #else
        completionHandler()
        #endif
    }
}

/// The core observable model driving the CodeCaps iOS companion app.
///
/// Designed to be lightweight and zero-cloud or endpoint-driven:
/// 1. Can pull directly from the Mac's QuotaPublisher sync endpoint.
/// 2. Can read quota snapshots synced via iCloud Drive / App Group container.
/// 3. Manages iOS local notifications and Apple Watch alerts when quotas reset,
///    by the same rules as the Mac app (`ResetAlarmTracker`, shared).
/// 4. Groups windows into overarching platforms with multiple expandable time periods.
/// 5. Folds duplicate sources for the same data under the overarching platform.
/// 6. Supports customizable platform ordering matching the macOS preference.
@MainActor
public final class CompanionQuotaModel: ObservableObject {
    /// One authoritative App Group identifier per platform (kody).  The
    /// widget-probe launch hook runs off the main actor, so the constant is
    /// nonisolated;  appGroupId derives from it and stays platform-conditional.
    #if os(macOS)
    public nonisolated static let codeCapsAppGroupId = "CC8UTF7ATG.codecaps"
    #else
    public nonisolated static let codeCapsAppGroupId = "group.com.simplewithus.codecaps"
    #endif
    public static let appGroupId = codeCapsAppGroupId

    public static let customMarksDirectory: URL = {
        let fm = FileManager.default
        let base = fm.containerURL(forSecurityApplicationGroupIdentifier: appGroupId)
            ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("CodeCaps/CustomMarks", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }()

    public static func customMarkURL(for providerKey: String, isDarkMode: Bool = false) -> URL? {
        let key = providerKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let fm = FileManager.default
        var candidateDirs: [URL] = [customMarksDirectory]
        if let appGroup = fm.containerURL(forSecurityApplicationGroupIdentifier: appGroupId) {
            let appGroupMarks = appGroup.appendingPathComponent("CustomMarks", isDirectory: true)
            if !candidateDirs.contains(appGroupMarks) {
                candidateDirs.insert(appGroupMarks, at: 0)
            }
        }
        for dir in candidateDirs {
            if isDarkMode {
                for ext in ["png", "svg", "jpg", "jpeg"] {
                    let darkUrl = dir.appendingPathComponent("\(key)-dark.\(ext)")
                    if fm.fileExists(atPath: darkUrl.path) { return darkUrl }
                }
            }
            for ext in ["png", "svg", "jpg", "jpeg"] {
                let url = dir.appendingPathComponent("\(key).\(ext)")
                if fm.fileExists(atPath: url.path) { return url }
            }
        }
        return nil
    }

    public static func customMarkMode(for providerKey: String) -> String {
        let key = providerKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let defaults = UserDefaults(suiteName: appGroupId) ?? UserDefaults.standard
        return defaults.string(forKey: "customMarkMode_\(key)") ?? "color"
    }

    private var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: Self.appGroupId) ?? UserDefaults.standard
    }

    public struct HistoryPoint: Codable, Identifiable {
        public let date: Date
        public let remaining: Double
        public let resetAt: Date?
        public let window: String
        let allowance: String?
        let feed: String?
        // Some attributed fleet collectors use durable names instead of UUIDs.
        // Keep these graph-only: reset inference retains its prior UUID policy.
        let namedProducerFeed: String?
        let cadenceToken: String?
        private var dateKey: String { String(date.timeIntervalSinceReferenceDate) }

        // Unknown-source observations (including previously saved history)
        // are plotted as points, never joined or classified as resets.
        var verifiedSeries: String? {
            guard let allowance, let feed else { return nil }
            return "\(allowance.utf8.count):\(allowance)\(feed)"
        }
        var chartSeries: String { verifiedSeries ?? "isolated:\(id)" }
        var chartContinuitySeries: String? {
            if let verifiedSeries { return verifiedSeries }
            guard let allowance, let namedProducerFeed else { return nil }
            return "named:\(allowance.utf8.count):\(allowance)\(namedProducerFeed)"
        }
        public var id: String { "\(chartContinuitySeries ?? allowance ?? window):\(dateKey)" }
        var legendLabel: String { window }

        init(date: Date, remaining: Double, resetAt: Date?, window: String,
             allowance: String? = nil, feed: String? = nil, namedProducerFeed: String? = nil,
             cadenceToken: String? = nil) {
            self.date = date
            self.remaining = remaining
            self.resetAt = resetAt
            self.window = window
            self.allowance = allowance
            self.feed = feed
            self.namedProducerFeed = namedProducerFeed
            self.cadenceToken = cadenceToken
        }
    }

    @Published public var items: [CompanionQuotaItem] = []
    @Published public private(set) var hiddenPlatformIds: Set<String> = []
    @Published public private(set) var usageHistory: [String: [HistoryPoint]] = [:]

    public func setPlatformVisible(_ id: String, visible: Bool) {
        if visible { hiddenPlatformIds.remove(id) } else { hiddenPlatformIds.insert(id) }
        sharedDefaults.set(hiddenPlatformIds.sorted(), forKey: "companionHiddenPlatforms")
    }

    public var displayPlatforms: [CompanionQuotaItem] {
        Self.displayPlatforms(items, now: Date())
    }

    public var visiblePlatforms: [CompanionQuotaItem] {
        displayPlatforms.filter { !hiddenPlatformIds.contains($0.id) }
    }

    static func displayPlatforms(_ items: [CompanionQuotaItem], now: Date) -> [CompanionQuotaItem] {
        let members = QuotaWindowVocabulary.subscriptionPoolProviderKeys
        func isPoolWindow(_ window: CompanionWindowItem, for item: CompanionQuotaItem) -> Bool {
            !window.isSupplementaryVideoQuota && QuotaWindowVocabulary.isSharedSubscriptionWindow(
                providerKey: item.providerKey, bucketID: allowanceSeries(forWireId: window.id),
                label: window.label, unit: window.quotaUnit, cadence: window.rawWindowToken
            )
        }
        func poolWindows(_ item: CompanionQuotaItem) -> [CompanionWindowItem] {
            guard members.contains(item.providerKey) else { return [] }
            return (item.windows + item.duplicateWindows).filter { window in
                guard !window.isMasked, window.remainingPercent?.isFinite == true,
                      window.isFresh(now: now), let seen = window.reportedAt, seen <= now else { return false }
                return isPoolWindow(window, for: item)
            }
        }
        let candidates = items.flatMap { item in poolWindows(item).map { (item: item, window: $0) } }
        guard let donor = candidates.max(by: {
            ($0.window.reportedAt ?? .distantPast) < ($1.window.reportedAt ?? .distantPast)
        }) else { return items }
        let missing = members.sorted().filter { key in !items.contains { $0.providerKey == key } }
        let placeholders = missing.map { key in
            CompanionQuotaItem(id: key, providerKey: key, title: WidgetPlatformDisplay.title(canonicalKey: key),
                               subtitle: nil, remainingPercent: nil, resetAt: nil,
                               isExhausted: false, isAlarmEnabled: false)
        }
        return (items + placeholders).map { item in
            guard members.contains(item.providerKey), poolWindows(item).isEmpty else { return item }
            let w = donor.window
            let borrowed = CompanionWindowItem(
                id: "companion-fallback:\(item.id)", label: "Shared xAI allowance",
                cadence: "7d", remainingPercent: w.remainingPercent, resetAt: w.resetAt,
                source: donor.item.companionDisplayTitle, isExhausted: w.isExhausted,
                reportedAt: w.reportedAt, rawWindowToken: "7d"
            )
            // Display-only: no synthetic observations, alarms, or plan identity.
            return CompanionQuotaItem(id: item.id, providerKey: item.providerKey, title: item.title,
                subtitle: item.subtitle, remainingPercent: item.remainingPercent, resetAt: item.resetAt,
                isExhausted: item.isExhausted, isAlarmEnabled: item.isAlarmEnabled,
                windows: [borrowed] + item.windows.filter { !isPoolWindow($0, for: item) },
                duplicateWindows: item.duplicateWindows.filter { !isPoolWindow($0, for: item) },
                iconHint: item.iconHint, defaultWindowLabel: item.defaultWindowLabel,
                planMetadata: item.planMetadata, deadCopyObservedAt: item.deadCopyObservedAt)
        }
    }

    private func recordHistory(from items: [CompanionQuotaItem], now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-30 * 86_400)
        var next = usageHistory.mapValues { $0.filter { $0.date >= cutoff } }.filter { !$0.value.isEmpty }
        for item in items {
            let points = Self.appendingHistory(for: item, to: next[item.id] ?? [], now: now)
            if !points.isEmpty { next[item.id] = points }
        }
        if next.count > 48 {
            let keep = next.keys.sorted {
                (next[$0]?.last?.date ?? .distantPast) > (next[$1]?.last?.date ?? .distantPast)
            }.prefix(48)
            let retained = Set(keep)
            next = next.filter { retained.contains($0.key) }
        }
        usageHistory = next
        if let data = try? JSONEncoder().encode(next), data != sharedDefaults.data(forKey: "companionUsageHistoryV1") {
            sharedDefaults.set(data, forKey: "companionUsageHistoryV1")
        }
    }

    static func appendingHistory(for item: CompanionQuotaItem, to old: [HistoryPoint], now: Date) -> [HistoryPoint] {
        let cutoff = now.addingTimeInterval(-30 * 86_400)
        var points = old.filter { $0.date >= cutoff }
        var existing = Set(points.map(\.id))
        var latest = Dictionary(grouping: points.compactMap { point in
            point.chartContinuitySeries.map { ($0, point) }
        }, by: { $0.0 })
            .compactMapValues { $0.map { $0.1 }.max { $0.date < $1.date } }
        // Take actual observations rather than whichever source won the card.
        // Submodel limits are readings in their own right, not card fillers.
        let incoming = (item.windows + item.duplicateWindows).sorted {
            ($0.reportedAt ?? .distantPast) < ($1.reportedAt ?? .distantPast)
        }
        for window in incoming {
            guard !window.isMasked, !window.isSupplementaryVideoQuota,
                  !window.id.hasPrefix("companion-fallback:"), !window.id.hasPrefix("shared-pool:"),
                  !QuotaCapRule.isMoneyMeter(cadenceToken: window.rawWindowToken,
                                            quotaUnit: window.quotaUnit, label: window.label),
                  let percent = window.remainingPercent, percent.isFinite,
                  let date = window.reportedAt, date >= cutoff, date <= now else { continue }
            let feed = window.producerInstanceId.flatMap(UUID.init(uuidString:)).map {
                // Keep distinct collector routes on the same machine apart.
                let route = window.via ?? window.source ?? ""
                return "\($0.uuidString.lowercased()):\(route):\(window.id)"
            }
            let namedProducerFeed = window.producerInstanceId.flatMap { raw -> String? in
                guard feed == nil, !raw.isEmpty, raw == raw.trimmingCharacters(in: .whitespacesAndNewlines) else {
                    return nil
                }
                // Use explicit producer identity, never an inferred machine
                // or label. Length-prefix arbitrary components to avoid collisions.
                let route = window.via ?? window.source ?? ""
                return "\(raw.utf8.count):\(raw)\(route.utf8.count):\(route)\(window.id)"
            }
            let point = HistoryPoint(date: date, remaining: min(100, max(0, percent)), resetAt: window.resetAt,
                                     window: window.subModelName ?? window.label,
                                     allowance: window.normalizedWindowKey, feed: feed, namedProducerFeed: namedProducerFeed,
                                     cadenceToken: window.rawWindowToken ?? window.cadence)
            if let series = point.chartContinuitySeries, let previous = latest[series] {
                guard date > previous.date else { continue }
                if point.remaining == previous.remaining, point.resetAt == previous.resetAt,
                   date.timeIntervalSince(previous.date) < 900 { continue }
            }
            guard existing.insert(point.id).inserted else { continue }
            if let series = point.chartContinuitySeries { latest[series] = point }
            points.append(point)
        }
        return Array(points.sorted { $0.date < $1.date }.suffix(512))
    }

    static func historyLineSeries(in points: [HistoryPoint], providerKey: String) -> [String: String] {
        let entries = points.compactMap { point in point.chartContinuitySeries.map { ($0, point) } }
        var result: [String: String] = [:]
        for (series, group) in Dictionary(grouping: entries, by: { $0.0 }) {
            let ordered = group.map { $0.1 }.sorted { $0.date < $1.date }
            var segment = 0
            var segmentIDs: [String] = []
            func finishSegment() {
                guard segmentIDs.count >= 2 else { return }
                for id in segmentIDs { result[id] = "\(series.utf8.count):\(series):\(segment)" }
            }
            var previous: HistoryPoint?
            for point in ordered {
                let maxGap = ResetAlarmCadence.chartGapLimit(token: point.cadenceToken, label: point.window,
                                                            providerKey: providerKey)
                if let before = previous,
                   point.date.timeIntervalSince(before.date) > maxGap
                   || point.remaining > before.remaining
                   || (before.resetAt.map { $0 > before.date && $0 <= point.date } ?? false) {
                    finishSegment()
                    segment += 1
                    segmentIDs.removeAll()
                }
                segmentIDs.append(point.id)
                previous = point
            }
            finishSegment()
        }
        return result
    }

    public static func unexpectedResets(in points: [HistoryPoint]) -> [HistoryPoint] {
        Dictionary(grouping: points.filter { $0.verifiedSeries != nil }, by: \.chartSeries).values.flatMap { series in
            let ordered = series.sorted { $0.date < $1.date }
            return zip(ordered, ordered.dropFirst()).compactMap { pair -> HistoryPoint? in
                let (before, after) = pair
                guard let expected = before.resetAt, let replacement = after.resetAt,
                      expected.timeIntervalSince(after.date) >= 600,
                      replacement.timeIntervalSince(expected) >= 600,
                      after.remaining - before.remaining >= 5 else { return nil }
                return after
            }
        }.sorted { $0.date > $1.date }
    }
    @Published public var sourceScope: CompanionSourceScope = .allSources
    @Published public var isRefreshing: Bool = false
    @Published public var lastUpdated: Date?
    /// Last failure worth telling the owner about.
    @Published public var lastError: String?
    /// Result of the most recent test notification, mirroring the macOS sheet.
    @Published public var testNotificationOutcome: TestNotificationOutcome?
    /// Whether the system reports notifications as denied, so the sheet can
    /// offer a route into Settings instead of a button that does nothing.
    @Published public var notificationsDenied = false
    @Published public private(set) var notificationStatus = "Checking system notification settings."
    @Published public var inAppAlert: CompanionInAppAlert?
    private var inAppQueue: [CompanionInAppAlert] = []
    private var inAppQueueGeneration: UInt64 = 0
    @Published public private(set) var alertSourceDevices: [String: String] = [:]
    @Published public var foregroundRefreshSeconds: Int = {
        let saved = UserDefaults.standard.object(forKey: "companionForegroundRefreshSeconds") as? Int ?? 60
        return [0, 30, 60, 300].contains(saved) ? saved : 60
    }() {
        didSet { UserDefaults.standard.set(foregroundRefreshSeconds, forKey: "companionForegroundRefreshSeconds") }
    }
    /// This device's Your Plans display preference; the widget has its own setting.
    @Published public var showsPlatformNames: Bool =
        UserDefaults.standard.object(forKey: "companionShowsPlatformNames") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsPlatformNames, forKey: "companionShowsPlatformNames") }
    }
    /// True when at least one real reading has been parsed.
    @Published public var hasDataSource = false
    /// The installation that wrote the payload the phone is reading.
    ///
    /// The payload names it, so the phone can tell this installation's own
    /// reading from a copy of another machine's.  Nil when the payload does
    /// not say, and the phone then keeps the older behaviour rather than
    /// guessing which installation it is reading for.
    private var payloadProducerInstanceId: String?
    @Published public private(set) var tokenStorageError: String?
    private let tokenStore: CompanionReadTokenStore

    /// Customizable platform display order.  Persisted to UserDefaults and App Group.
    @Published public var platformOrder: [String] {
        didSet {
            UserDefaults.standard.set(platformOrder, forKey: "platformOrder")
            sharedDefaults.set(platformOrder, forKey: "platformOrder")
            self.items = sortPlatforms(self.items)
        }
    }

    @Published public var syncEndpoint: String {
        didSet {
            syncConfigurationRevision &+= 1
            UserDefaults.standard.set(syncEndpoint, forKey: "companionSyncEndpoint")
            sharedDefaults.set(syncEndpoint, forKey: "companionSyncEndpoint")
        }
    }
    @Published public var syncToken: String {
        didSet {
            let status = tokenStore.save(syncToken, shared: sharedDefaults, standard: .standard)
            guard status == errSecSuccess else {
                syncToken = oldValue
                tokenStorageError = "Could not save the sync token in Keychain (error \(status))."
                    + sentenceGap + "The previous token remains in use."
                return
            }
            tokenStorageError = nil
            syncConfigurationRevision &+= 1
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
            #endif
        }
    }

    /// Clears the Keychain item and both legacy preferences through the same
    /// persistence path as clearing the secure field.
    public func removeSyncToken() {
        syncToken = ""
    }
    private var syncConfigurationRevision = 0
    /// All: every provider's reset alarm is on, and rows show no bells.  Off:
    /// only the providers in `alarmProviderIds` alarm.  The same model as the
    /// Mac app's All bell.
    @Published public var alarmsAll: Bool {
        didSet {
            sharedDefaults.set(alarmsAll, forKey: AlarmKeys.all)
            synchronizeRemoteAlertChoices()
            if alarmsAll && !oldValue { Task { await requestNotificationPermission() } }
        }
    }

    /// The providers picked one by one.  Kept while All is on, so turning All
    /// off again restores the owner's own selection.
    @Published public private(set) var alarmProviderIds: Set<String> {
        didSet {
            sharedDefaults.set(alarmProviderIds.sorted(), forKey: AlarmKeys.providers)
            synchronizeRemoteAlertChoices()
        }
    }

    /// Keys for the alarm choices and the tracker's state.
    enum AlarmKeys {
        static let all = "companionResetAlarmAll"
        static let providers = "companionResetAlarmProviders"
        static let trackerState = "companionResetAlarmTrackerState"
        /// Read once, by the migration, and removed.
        static let legacyNotifyOnReset = "companionNotifyOnReset"
        static let legacyArmedIds = "armedResetAlarmSectionIds"
    }

    /// The sound the reset alarm plays.  Persisted into the App Group
    /// container so a sound chosen on the Mac reads back on the
    /// companion app and survives a fresh launch on the iPhone.
    @Published public var alarmSound: ResetAlarmSound {
        didSet {
            UserDefaults.standard.set(alarmSound.rawValue, forKey: "companionAlarmSound")
            sharedDefaults.set(alarmSound.rawValue, forKey: "alarmSound")
        }
    }

    /// The reset detector, shared with the Mac app.  Its state is saved after
    /// every evaluation, so a relaunch neither loses a reset that came due nor
    /// announces one twice.
    private var alarmTracker: ResetAlarmTracker
    @Published public var alertPreferences: UsageAlertPreferences {
        didSet {
            alertPreferences.save(to: sharedDefaults, key: "companionAlertPreferences")
            let presentationChanged = alertPreferences.sourceInstanceId != oldValue.sourceInstanceId
                || UsageAlertKind.allCases.contains { alertPreferences[$0].wantsInAppMessage != oldValue[$0].wantsInAppMessage }
            if presentationChanged { inAppQueueGeneration &+= 1 }
            if alertPreferences.sourceInstanceId != oldValue.sourceInstanceId {
                inAppQueue = []
                inAppAlert = nil
                deliveredQuotaEvents = [:]
                sharedDefaults.removeObject(forKey: "companionDeliveredQuotaEvents")
            }
            if presentationChanged {
                inAppQueue.removeAll { !canPresentInApp($0, generation: inAppQueueGeneration) }
                if let current = inAppAlert, !canPresentInApp(current, generation: inAppQueueGeneration) { inAppAlert = nil }
                if inAppAlert == nil { scheduleNextInAppAlert() }
            }
            for (id, alert) in retryAlerts where !alertPreferences[alert.kind].hasDelivery {
                announcedAlertIds.insert(id)
                retryAlerts.removeValue(forKey: id)
            }
            persistRetryAlerts()
            NotificationCenter.default.post(name: Notification.Name("CodeCapsAlertPreferencesChanged"), object: nil)
            if UsageAlertKind.allCases.contains(where: { alertPreferences[$0].enabled && alertPreferences[$0].notification }) {
                Task { await requestNotificationPermission() }
            }
        }
    }

    public func synchronizeRemoteAlertChoices() {
        var choices = alertPreferences
        let owners = Dictionary(grouping: items, by: \.providerKey).mapValues { $0.map(\.id) }
        choices.resetProviders = CompanionAlertSourcePolicy.remoteResetProviders(
            all: alarmsAll, selected: alarmProviderIds, ownerIDsByProvider: owners)
        if choices != alertPreferences { alertPreferences = choices }
    }

    public func setRemoteResetProvider(_ provider: String, enabled: Bool) {
        let owners = items.filter { $0.providerKey == provider }.map(\.id)
        if enabled {
            alarmProviderIds.formUnion(owners)
            Task { await requestNotificationPermission() }
        } else {
            alarmProviderIds.subtract(owners)
            alarmProviderIds.remove(provider)
        }
        for index in items.indices { items[index].isAlarmEnabled = alarmProviderIds.contains(items[index].id) }
    }

    public func remoteResetProviderIsSelected(_ provider: String) -> Bool {
        alertPreferences.resetProviders?.providerIDs.contains(provider) ?? false
    }

    public func presentInAppAlert(id: String, kind: UsageAlertKind, title: String, body: String, sourceInstanceId: String? = nil) {
        let alert = CompanionInAppAlert(id: id, title: title, body: body, kind: kind, sourceInstanceId: sourceInstanceId)
        guard canPresentInApp(alert, generation: inAppQueueGeneration) else { return }
        var seen = sharedDefaults.stringArray(forKey: "companionInAppAlertIDs") ?? []
        guard !seen.contains(id) else { return }
        seen.append(id)
        sharedDefaults.set(Array(seen.suffix(200)), forKey: "companionInAppAlertIDs")
        guard inAppAlert?.id != id, !inAppQueue.contains(where: { $0.id == id }) else { return }
        if inAppAlert == nil { inAppAlert = alert }
        else { inAppQueue.append(alert) }
    }

    public func dismissInAppAlert() {
        inAppAlert = nil
        scheduleNextInAppAlert()
    }

    private func canPresentInApp(_ alert: CompanionInAppAlert, generation: UInt64) -> Bool {
        CompanionInAppAlertPolicy.canPresent(option: alertPreferences[alert.kind],
            selectedSource: alertPreferences.sourceInstanceId, reportedSource: alert.sourceInstanceId,
            scheduledGeneration: generation, currentGeneration: inAppQueueGeneration)
    }

    private func scheduleNextInAppAlert() {
        guard !inAppQueue.isEmpty else { return }
        let generation = inAppQueueGeneration
        Task { @MainActor in
            await Task.yield()
            guard generation == inAppQueueGeneration, inAppAlert == nil else { return }
            inAppQueue.removeAll { !canPresentInApp($0, generation: generation) }
            if !inAppQueue.isEmpty { inAppAlert = inAppQueue.removeFirst() }
        }
    }
    private var pendingAlertIds = Set<String>()
    private var pendingQuotaEvents = Set<String>()
    private var remoteQuotaEvents = Set<String>()
    private var exhaustionState: [String: Bool] = [:]
    private var alertTrackingStartedAt: Date = .distantFuture
    private var alertForegroundSince: Date?

    func setAlertForeground(active: Bool, now: Date = Date()) {
        if active {
            if alertForegroundSince == nil { alertForegroundSince = now }
        } else {
            alertForegroundSince = nil
        }
    }

    private func canAnnouncePolledAlert(at occurredAt: Date, now: Date = Date()) -> Bool {
        occurredAt >= alertTrackingStartedAt &&
            CompanionAlertSourcePolicy.shouldAnnouncePolledAlert(
                occurredAt: occurredAt, foregroundSince: alertForegroundSince, now: now)
    }
    private var exhaustionObservedAt: [String: Date] = [:]
    private var deliveredQuotaEvents: [String: Date] = [:]
    private struct RetryAlert: Codable {
        let kind: UsageAlertKind
        let title: String
        let body: String
        let eventKey: String?
        let createdAt: Date
        let sourceInstanceId: String?
    }
    private var retryAlerts: [String: RetryAlert] = [:]

    public init() {
        let defaults = UserDefaults(suiteName: Self.appGroupId) ?? UserDefaults.standard
        let store = CompanionReadTokenStore(accessGroup: Self.appGroupId)
        let tokenState = store.loadAndMigrate(shared: defaults, standard: .standard)
        self.tokenStore = store
        self.syncEndpoint = defaults.string(forKey: "companionSyncEndpoint")
            ?? UserDefaults.standard.string(forKey: "companionSyncEndpoint") ?? ""
        self.syncToken = tokenState.token ?? ""

        // One-time migration of the two old mechanisms: a global "notify on
        // quota reset" switch, and one-shot bells armed per row.  The switch
        // meant "every provider", which is All; the bells meant "this row",
        // which is a per-provider pick.  Fresh installs require explicit opt-in.
        let legacyGlobal = defaults.object(forKey: AlarmKeys.legacyNotifyOnReset) as? Bool
            ?? UserDefaults.standard.object(forKey: AlarmKeys.legacyNotifyOnReset) as? Bool
        let hadResetPreferences = defaults.object(forKey: AlarmKeys.all) != nil
            || defaults.object(forKey: AlarmKeys.providers) != nil || legacyGlobal != nil
            || defaults.object(forKey: AlarmKeys.legacyArmedIds) != nil
        let all = CompanionResetAlertPolicy.allProviders(
            saved: defaults.object(forKey: AlarmKeys.all) as? Bool, legacy: legacyGlobal)
        let providers = Set(defaults.stringArray(forKey: AlarmKeys.providers)
                            ?? defaults.stringArray(forKey: AlarmKeys.legacyArmedIds) ?? [])
        defaults.set(all, forKey: AlarmKeys.all)
        defaults.set(providers.sorted(), forKey: AlarmKeys.providers)
        defaults.removeObject(forKey: AlarmKeys.legacyNotifyOnReset)
        defaults.removeObject(forKey: AlarmKeys.legacyArmedIds)
        UserDefaults.standard.removeObject(forKey: AlarmKeys.legacyNotifyOnReset)
        self.alarmsAll = all
        self.alarmProviderIds = providers
        self.alarmTracker = ResetAlarmTracker(
            state: ResetAlarmTrackerState.decoded(from: defaults.data(forKey: AlarmKeys.trackerState)))

        let sharedRaw = defaults.string(forKey: "alarmSound")
            ?? UserDefaults.standard.string(forKey: "companionAlarmSound")
        let migratedSound = sharedRaw.flatMap(ResetAlarmSound.init(rawValue:)) ?? .systemDefault
        self.alarmSound = migratedSound

        self.alertPreferences = UsageAlertPreferences.load(
            from: defaults, key: "companionAlertPreferences", resetEnabled: hadResetPreferences && (all || !providers.isEmpty),
            resetSound: migratedSound)
        self.platformOrder = defaults.stringArray(forKey: "platformOrder")
            ?? UserDefaults.standard.stringArray(forKey: "platformOrder") ?? []
        self.alertPreferences.save(to: defaults, key: "companionAlertPreferences")
        synchronizeRemoteAlertChoices()
        let trackingStart = defaults.object(forKey: "companionAlertTrackingStartedAt") as? Date ?? Date()
        self.alertTrackingStartedAt = trackingStart
        defaults.set(trackingStart, forKey: "companionAlertTrackingStartedAt")
        self.exhaustionState = defaults.dictionary(forKey: "companionExhaustionState") as? [String: Bool] ?? [:]
        self.exhaustionObservedAt = defaults.dictionary(forKey: "companionExhaustionObservedAt") as? [String: Date] ?? [:]
        self.deliveredQuotaEvents = defaults.dictionary(forKey: "companionDeliveredQuotaEvents") as? [String: Date] ?? [:]
        if let data = defaults.data(forKey: "companionRetryAlerts") {
            self.retryAlerts = (try? JSONDecoder().decode([String: RetryAlert].self, from: data)) ?? [:]
        }

        // Register the foreground notification delegate so test notifications
        // and reset alerts display banners and play sounds immediately.
        UNUserNotificationCenter.current().delegate = CompanionNotificationDelegate.shared

        Task { await refreshNotificationAuthorization() }
        hiddenPlatformIds = Set(defaults.stringArray(forKey: "companionHiddenPlatforms") ?? [])
        if let data = defaults.data(forKey: "companionUsageHistoryV1"),
           let saved = try? JSONDecoder().decode([String: [HistoryPoint]].self, from: data) {
            usageHistory = saved
        }
        loadLocalFallback()
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-previewAlertOptions") {
            var preview = alertPreferences
            for kind in UsageAlertKind.allCases {
                preview[kind] = UsageAlertOption(enabled: true, notification: false, popup: true, sound: .glass)
            }
            alertPreferences = preview
        }
        #endif
        switch tokenState {
        case .legacy(_, let status), .unavailable(let status):
            tokenStorageError = "Keychain could not secure the saved token (error \(status))."
                + sentenceGap + "It remains in preferences until you save it again."
        case .token, .missing:
            break
        }
    }

    /// Asks for notification permission and reports whether it was granted.
    @discardableResult
    public func requestNotificationPermission() async -> Bool {
        #if DEBUG && os(iOS) && targetEnvironment(simulator)
        // The Home Screen probe launches a disposable simulator app to seed
        // the widget. A permission sheet can cover SpringBoard when it goes
        // home; this probe never tests notifications or changes their settings.
        // The App Store screenshot harness is in the same position:  the
        // prompt hangs over the screen while it waits for an answer, and the
        // permission cannot be settled from outside the app (the simctl
        // privacy command has no notifications service), so the harness
        // launches with its own argument through this same guard and the
        // request is never made.
        if ProcessInfo.processInfo.arguments.contains("-CCWidgetProbeTouchGroupContainer")
            || ProcessInfo.processInfo.arguments.contains("-CCMarketingCapture") {
            return false
        }
        #endif
        do {
            let granted = try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])
            notificationsDenied = !granted
            await refreshNotificationAuthorization()
            return granted
        } catch {
            notificationsDenied = true
            return false
        }
    }

    /// Reads the real authorization state so the sheet can act on it.
    public func refreshNotificationAuthorization() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationsDenied = (settings.authorizationStatus == .denied)
        let authorization: String
        switch settings.authorizationStatus {
        case .notDetermined: authorization = "Permission has not been requested."
        case .denied: authorization = "System notifications are denied."
        case .authorized: authorization = "System notifications are allowed."
        case .provisional: authorization = "System notifications are delivered quietly."
        #if os(iOS)
        case .ephemeral: authorization = "Temporary notification permission is active."
        #endif
        @unknown default: authorization = "System notification permission is unknown."
        }
        notificationStatus = authorization + sentenceGap
            + "Banners: \(settings.alertSetting == .enabled ? "allowed" : "off"); sounds: \(settings.soundSetting == .enabled ? "allowed" : "off")."
    }

    /// Sends a test notification and reports what happened, matching the macOS button.
    public func sendTestNotification() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            guard await requestNotificationPermission() else {
                testNotificationOutcome = .denied
                return
            }
        } else if settings.authorizationStatus == .denied {
            notificationsDenied = true
            testNotificationOutcome = .denied
            return
        }

        notificationsDenied = false
        // Re-affirm foreground notification delegate
        UNUserNotificationCenter.current().delegate = CompanionNotificationDelegate.shared

        let content = UNMutableNotificationContent()
        content.title = "CodeCaps Reset Alert Test"
        content.body = alarmSound == .silent
            ? "Notification banners are working with sound set to Silent."
            : "Notification banners and the selected sound are working."
        content.sound = AlarmSoundPlayer.notificationSound(for: alarmSound)

        // Trigger with a brief delay (0.2s) ensures clean system dispatch
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.2, repeats: false)
        let request = UNNotificationRequest(
            identifier: "codecaps.companion.test.\(Date().timeIntervalSince1970)",
            content: content,
            trigger: trigger
        )
        do {
            try await UNUserNotificationCenter.current().add(request)
            testNotificationOutcome = .sent
        } catch {
            testNotificationOutcome = .failed(error.localizedDescription)
        }
    }

    /// Whether `itemId`'s reset alarm is on: every provider under All,
    /// otherwise only the ones picked.
    public func isAlarmOn(for itemId: String) -> Bool {
        alarmsAll || alarmProviderIds.contains(itemId)
    }

    /// Turns one provider's alarm on or off; what a row's bell does while All is off.
    public func toggleProviderAlarm(for itemId: String) {
        let enabled = !alarmProviderIds.contains(itemId)
        if enabled {
            alarmProviderIds.insert(itemId)
            Task { await requestNotificationPermission() }
        } else {
            alarmProviderIds.remove(itemId)
        }
        if let index = items.firstIndex(where: { $0.id == itemId }) {
            items[index].isAlarmEnabled = enabled
        }
    }

    // MARK: - Platform Reordering

    public func movePlatform(from source: IndexSet, to destination: Int) {
        var current = items.map(\.id)
        current.move(fromOffsets: source, toOffset: destination)
        platformOrder = current
    }

    public func movePlatformUp(id: String) {
        var current = items.map(\.id)
        guard let idx = current.firstIndex(of: id), idx > 0 else { return }
        current.swapAt(idx, idx - 1)
        platformOrder = current
    }

    public func movePlatformDown(id: String) {
        var current = items.map(\.id)
        guard let idx = current.firstIndex(of: id), idx < current.count - 1 else { return }
        current.swapAt(idx, idx + 1)
        platformOrder = current
    }

    public func resetPlatformOrder() {
        platformOrder = []
    }

    private func sortPlatforms(_ list: [CompanionQuotaItem]) -> [CompanionQuotaItem] {
        guard !platformOrder.isEmpty else { return list }
        var orderMap: [String: Int] = [:]
        for (idx, key) in platformOrder.enumerated() {
            orderMap[key] = idx
        }
        return list.sorted { a, b in
            let idxA = orderMap[a.id] ?? orderMap[a.providerKey] ?? 999
            let idxB = orderMap[b.id] ?? orderMap[b.providerKey] ?? 999
            if idxA != idxB { return idxA < idxB }
            return a.title < b.title
        }
    }

    /// Newest moment the readings themselves were reported (wire
    /// `reportedAt`, else `occurredAt`, per window), never the fetch time:
    /// a successful pull of old data must not make it look fresh.
    private var latestObservedAt: Date? {
        items.flatMap { $0.windows + $0.duplicateWindows }
            .compactMap(\.reportedAt).max()
    }

    public func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        var failure: String?
        let requestedRevision = syncConfigurationRevision
        let requestedEndpoint = syncEndpoint
        let requestedToken = syncToken

        // Attempt endpoint fetch if configured.  Go through the shared
        // fetcher the widgets use: it refuses non-HTTPS (loopback HTTP
        // aside) and cross-origin redirects, sanitizes the token, and caps
        // the body, so the Bearer [REDACTED] cannot leak to a redirected origin
        // and a huge response cannot stall or exhaust the app.
        if !requestedEndpoint.isEmpty {
            do {
                let data = try await WidgetSnapshotFetcher.fetch(
                    endpoint: requestedEndpoint,
                    bearerToken: requestedToken
                )
                guard requestedRevision == syncConfigurationRevision,
                      requestedEndpoint == syncEndpoint,
                      requestedToken == syncToken else { return }
                if parseSnapshot(data: data) {
                    let widgetSnapshotSaved = saveLocalSnapshot(data: data)
                    lastError = widgetSnapshotSaved
                        ? nil
                        : "Quota readings loaded, but widget sharing is unavailable." + sentenceGap
                            + "Install the latest CodeCaps build and reopen the app."
                    lastUpdated = hasDataSource ? latestObservedAt : nil
                    return
                }
                failure = "The share address returned a reading CodeCaps could not read." + sentenceGap
                    + "Check the address and try again."
            } catch let error as WidgetSnapshotFetcher.FetchError {
                guard requestedRevision == syncConfigurationRevision,
                      requestedEndpoint == syncEndpoint,
                      requestedToken == syncToken else { return }
                switch error {
                case .unacceptableStatus(let status):
                    failure = "The share address answered \(status)." + sentenceGap
                        + "Check the address and access code in Settings."
                case .invalidHTTPSURL:
                    failure = "That share address is not allowed." + sentenceGap
                        + "Use an https address. A local address on this device may use http."
                case .invalidToken:
                    failure = "The access code is not usable." + sentenceGap
                        + "Paste the access code again in Settings."
                case .responseTooLarge:
                    failure = "The response from the share address is too large." + sentenceGap
                        + "Check the address and try again."
                case .nonHTTPResponse:
                    failure = "The share address did not answer." + sentenceGap
                        + "Check the address and try again."
                }
            } catch {
                guard requestedRevision == syncConfigurationRevision,
                      requestedEndpoint == syncEndpoint,
                      requestedToken == syncToken else { return }
                // A pull the system cancelled is not an endpoint failure:
                // SwiftUI re-identifies the polling task on a scene-phase
                // change and cancels the in-flight URLSession call, which
                // used to land here as the banner's "cancelled" line.  The
                // next poll runs against the same configuration, so keep the
                // existing readings and stay quiet (CC-214).
                if error is CancellationError { return }
                if let urlError = error as? URLError, urlError.code == .cancelled { return }
                failure = "Could not reach the share address." + sentenceGap
                    + "Check the address and access code in Settings."
            }
        }

        loadLocalFallback()

        if let failure {
            lastError = failure
        } else if hasDataSource {
            lastError = nil
        } else {
            lastError = "No readings yet." + sentenceGap
                + "Add a share address, or open CodeCaps on your Mac."
        }
        if hasDataSource, let latestObservedAt {
            lastUpdated = latestObservedAt
        }
    }

    private struct WireEnvelope: Decodable {
        let windows: [WireRawWindow]?
        let customMarks: [String: WireCustomMark]?
        let providerGroups: [WireProviderGroup]?
        /// The installation that wrote this payload.
        ///
        /// Every window the fleet sends names a producer instance, so without
        /// the payload's own id there is no way to tell this installation's
        /// reading from a copy of another machine's.  Optional on decode, so an
        /// older Mac's file still parses and the phone keeps the older
        /// behaviour rather than guessing.
        let producerInstanceId: String?
        /// Alerts the Mac has already decided to raise.
        ///
        /// Owner request, 2026-10-08: "iOS should have info about heavy
        /// anomalies in usage or runaway usage like the mac."  The decision is
        /// made on the Mac because that is where the burn-rate history lives —
        /// a per-machine file of measured hourly intervals the phone has no way
        /// to reproduce.  Recomputing here would mean the two surfaces
        /// disagreeing about whether something was anomalous, which is worse
        /// than one surface staying quiet.
        ///
        /// Optional, so an older Mac's file still decodes and the companion
        /// simply has nothing extra to raise.
        let alerts: [WireAlert]?
    }

    /// One alert the Mac has already raised a verdict on.
    private struct WireAlert: Decodable, Equatable {
        let id: String
        let kind: String
        let providerKey: String
        let providerTitle: String
        let windowLabel: String
        let summary: String
        let occurredAt: String
        let sourceInstanceId: String?
    }

    private struct WireCustomMark: Decodable {
        let data: String
        let darkData: String?
        let mode: String
        let ext: String
    }

    // Internal rather than private so the mirrored package tests can feed
    // wire rows to the intake predicate (WidgetParseContractTests).
    struct WireRawWindow: Decodable {
        let id: String
        let provider: String
        let providerKey: String?
        let label: String
        let remainingPercent: Double?
        let isExhausted: Bool?
        let modelType: String?
        let modelId: String?
        let window: String?
        let source: String?
        let via: String?
        let resetAt: String?
        let occurredAt: String?
        let reportedAt: String?
        let confirmedAt: String?
        let quotaUnit: String?
        let absoluteRemaining: Double?
        let absoluteLimit: Double?
        let skip: Bool?
        let skipReason: String?
        let producerInstanceId: String?
        /// Producer liveness, attached by the server's projection from its
        /// liveness records:  when this window's producer was last sighted
        /// and what it reported then.  Decoded so the freshness basis can
        /// count a live producer's sighting, not only the reading's own age.
        let producerLastSeenAt: String?
        let producerStatus: String?
        let machine: String?
        let remainingUnknown: Bool?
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
        /// The server's canonical cadence token, one component of the
        /// allowance identity - never the identity alone (QA 2026-11-06).
        let windowKey: String?
        /// The server's canonical allowance key (`5h`, `7d`,
        /// `other:premium_interactions`, ...), normalized across producers by
        /// Usage Monitor.  Nil only on feeds that predate it.

        private enum CodingKeys: String, CodingKey {
            case id, provider, providerKey, label, remainingPercent, isExhausted
            case modelType, modelId, window, source, via, resetAt, occurredAt, reportedAt, confirmedAt
            case quotaUnit, absoluteRemaining, absoluteLimit, skip, skipReason
            case producerInstanceId, producerLastSeenAt, producerStatus
            case machine, remainingUnknown, plan, planName, planMetadata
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
            source = try container.decodeIfPresent(String.self, forKey: .source)
            via = try container.decodeIfPresent(String.self, forKey: .via)
            resetAt = try container.decodeIfPresent(String.self, forKey: .resetAt)
            occurredAt = try container.decodeIfPresent(String.self, forKey: .occurredAt)
            reportedAt = try container.decodeIfPresent(String.self, forKey: .reportedAt)
            confirmedAt = try? container.decodeIfPresent(String.self, forKey: .confirmedAt)
            quotaUnit = try container.decodeIfPresent(String.self, forKey: .quotaUnit)
            absoluteRemaining = try container.decodeIfPresent(Double.self, forKey: .absoluteRemaining)
            absoluteLimit = try container.decodeIfPresent(Double.self, forKey: .absoluteLimit)
            skip = try container.decodeIfPresent(Bool.self, forKey: .skip)
            skipReason = try container.decodeIfPresent(String.self, forKey: .skipReason)
            producerInstanceId = try container.decodeIfPresent(String.self, forKey: .producerInstanceId)
            producerLastSeenAt = try container.decodeIfPresent(String.self, forKey: .producerLastSeenAt)
            producerStatus = try container.decodeIfPresent(String.self, forKey: .producerStatus)
            machine = try container.decodeIfPresent(String.self, forKey: .machine)
            remainingUnknown = try container.decodeIfPresent(Bool.self, forKey: .remainingUnknown)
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
    /// can never make the whole `WireEnvelope` decode throw.  Encodable so
    /// the parsed manifest can be persisted for the widget byte-for-byte.
    private struct WireProviderGroup: Codable {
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

    private struct WireProviderTerms: Codable {
        let defaultWindowLabel: String?
    }

    // MARK: - Alerts from the Mac

    /// Alert ids already announced, so a payload rewritten on every refresh
    /// raises each one once rather than once per poll.
    private var announcedAlertIds: Set<String> {
        get {
            let stored = UserDefaults.standard.stringArray(forKey: "announcedAlertIds") ?? []
            return Set(stored)
        }
        set {
            // Preferences require a property-list array, not an ArraySlice.
            UserDefaults.standard.set(Array(Array(newValue).suffix(200)), forKey: "announcedAlertIds")
        }
    }

    /// Raise each alert the Mac decided on that this phone has not announced.
    ///
    /// The Mac is the only surface that can make this call: the rules compare
    /// against its burn-rate history, a per-machine file of measured hourly
    /// intervals that does not exist on the phone.  So the phone announces what
    /// it is told, rather than deciding for itself — which also means the two
    /// surfaces cannot disagree about whether something counted as runaway.
    private func raisePendingAlerts(_ alerts: [WireAlert]) {
        remoteQuotaEvents = []
        for alert in alerts {
            guard let kind = UsageAlertKind(rawValue: alert.kind) else { continue }
            let sourceInstanceId = CompanionAlertSourcePolicy.sourceInstanceId(alertID: alert.id)
            guard CompanionAlertSourcePolicy.matches(selected: alertPreferences.sourceInstanceId, reported: sourceInstanceId) else {
                announcedAlertIds.insert(alert.id)
                continue
            }
            guard let occurred = CompanionDateFormatter.date(from: alert.occurredAt),
                  canAnnouncePolledAlert(at: occurred) else {
                announcedAlertIds.insert(alert.id)
                continue
            }
            let provider = CompanionAlertSourcePolicy.canonicalResetProvider(
                Self.canonicalManifestKey(provider: alert.providerKey, via: nil))
            let eventKey = Self.quotaEventKey(kind: kind, provider: provider, label: alert.windowLabel,
                                              sourceInstanceId: sourceInstanceId)
            remoteQuotaEvents.insert(eventKey)
            if (kind == .quotaReset || kind == .vendorReset),
               alertPreferences[kind].enabled && (alertPreferences[kind].notification || alertPreferences[kind].popup) {
                guard let selected = resetSelection(for: provider) else {
                    retryAlerts[alert.id] = RetryAlert(kind: kind, title: "\(kind.title): \(alert.providerTitle)",
                        body: alert.summary, eventKey: eventKey, createdAt: occurred, sourceInstanceId: sourceInstanceId)
                    persistRetryAlerts()
                    continue
                }
                guard selected else {
                    announcedAlertIds.insert(alert.id)
                    continue
                }
            }
            let quotaEvent = kind == .quotaReset || kind == .vendorReset || kind == .quotaExhaustion
            deliverAlert(id: alert.id, kind: kind, title: "\(kind.title): \(alert.providerTitle)", body: alert.summary,
                         occurredAt: occurred, eventKey: quotaEvent ? eventKey : nil, sourceInstanceId: sourceInstanceId)
        }
    }

    private func resetSelection(for provider: String) -> Bool? {
        CompanionResetAlertPolicy.selection(all: alarmsAll, selected: alarmProviderIds,
            provider: provider, currentOwnerIDs: items.filter { $0.providerKey == provider }.map(\.id))
    }

    private func retryPendingAlerts() {
        for (id, alert) in retryAlerts {
            guard canAnnouncePolledAlert(at: alert.createdAt),
                  CompanionAlertSourcePolicy.matches(selected: alertPreferences.sourceInstanceId, reported: alert.sourceInstanceId) else {
                announcedAlertIds.insert(id)
                retryAlerts.removeValue(forKey: id)
                persistRetryAlerts()
                continue
            }
            if (alert.kind == .quotaReset || alert.kind == .vendorReset),
               alertPreferences[alert.kind].enabled && (alertPreferences[alert.kind].notification || alertPreferences[alert.kind].popup) {
                guard let provider = alert.eventKey?.split(separator: "|").dropFirst().first,
                      let selected = resetSelection(for: String(provider)) else { continue }
                guard selected else {
                    announcedAlertIds.insert(id)
                    retryAlerts.removeValue(forKey: id)
                    persistRetryAlerts()
                    continue
                }
            }
            deliverAlert(id: id, kind: alert.kind, title: alert.title, body: alert.body, occurredAt: alert.createdAt, eventKey: alert.eventKey,
                         sourceInstanceId: alert.sourceInstanceId)
        }
    }

    static func quotaEventKey(kind: UsageAlertKind, provider: String, label: String, sourceInstanceId: String? = nil) -> String {
        let window = ResetAlarmCadence.periodSeconds(token: label, label: label).map { String($0) }
            ?? label.lowercased()
        return "\(kind.rawValue)|\(provider)|\(window)|\(sourceInstanceId?.lowercased() ?? "unknown")"
    }

    private func persistRetryAlerts() {
        if let data = try? JSONEncoder().encode(retryAlerts) {
            sharedDefaults.set(data, forKey: "companionRetryAlerts")
        }
    }

    /// Disabled events are consumed; accepted notifications are marked after enqueue succeeds.
    private func deliverAlert(id: String, kind: UsageAlertKind, title: String, body: String, occurredAt: Date, eventKey: String? = nil,
                              sourceInstanceId: String? = nil) {
        guard canAnnouncePolledAlert(at: occurredAt),
              !announcedAlertIds.contains(id), !pendingAlertIds.contains(id) else { return }
        if let eventKey, pendingQuotaEvents.contains(eventKey) { return }
        let option = alertPreferences[kind]
        if let saved = sharedDefaults.dictionary(forKey: "companionDeliveredQuotaEvents") as? [String: Date] {
            deliveredQuotaEvents.merge(saved) { max($0, $1) }
        }
        let recentlyDelivered = eventKey.flatMap { deliveredQuotaEvents[$0] }.map { Date().timeIntervalSince($0) < 90 } ?? false
        guard option.hasDelivery && !recentlyDelivered else {
            announcedAlertIds.insert(id)
            retryAlerts.removeValue(forKey: id)
            persistRetryAlerts()
            return
        }
        retryAlerts[id] = RetryAlert(kind: kind, title: title, body: body, eventKey: eventKey,
                                    createdAt: occurredAt,
                                    sourceInstanceId: sourceInstanceId ?? alertPreferences.sourceInstanceId)
        persistRetryAlerts()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = AlarmSoundPlayer.notificationSound(for: option.sound)
        pendingAlertIds.insert(id)
        if let eventKey { pendingQuotaEvents.insert(eventKey) }
        Task { @MainActor in
            defer {
                pendingAlertIds.remove(id)
                if let eventKey { pendingQuotaEvents.remove(eventKey) }
            }
            do {
                #if os(iOS)
                // Reconcile background APNs before polling announces the same wire ID.
                let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
                for notification in delivered {
                    RemotePushRegistration.shared.recordReceived(notification: notification)
                }
                if announcedAlertIds.contains(id) {
                    retryAlerts.removeValue(forKey: id)
                    persistRetryAlerts()
                    return
                }
                #endif
                guard canAnnouncePolledAlert(at: occurredAt),
                      CompanionAlertSourcePolicy.matches(selected: alertPreferences.sourceInstanceId,
                                                         reported: retryAlerts[id]?.sourceInstanceId) else {
                    announcedAlertIds.insert(id)
                    retryAlerts.removeValue(forKey: id)
                    persistRetryAlerts()
                    return
                }
                if (kind == .quotaReset || kind == .vendorReset),
                   alertPreferences[kind].enabled && (alertPreferences[kind].notification || alertPreferences[kind].popup) {
                    guard let provider = eventKey?.split(separator: "|").dropFirst().first,
                          let selected = resetSelection(for: String(provider)) else { return }
                    guard selected else {
                        announcedAlertIds.insert(id)
                        retryAlerts.removeValue(forKey: id)
                        persistRetryAlerts()
                        return
                    }
                }
                guard alertPreferences[kind].enabled && (alertPreferences[kind].notification || alertPreferences[kind].popup) else {
                    announcedAlertIds.insert(id)
                    retryAlerts.removeValue(forKey: id)
                    persistRetryAlerts()
                    return
                }
                presentInAppAlert(id: id, kind: kind, title: title, body: body,
                                  sourceInstanceId: retryAlerts[id]?.sourceInstanceId)
                content.sound = AlarmSoundPlayer.notificationSound(for: alertPreferences[kind].sound)
                if alertPreferences[kind].notification {
                    try await UNUserNotificationCenter.current().add(
                        UNNotificationRequest(identifier: "codecaps.alert.\(id)", content: content, trigger: nil))
                }
                announcedAlertIds.insert(id)
                retryAlerts.removeValue(forKey: id)
                persistRetryAlerts()
                if let eventKey {
                    deliveredQuotaEvents[eventKey] = Date()
                    deliveredQuotaEvents = deliveredQuotaEvents.filter { Date().timeIntervalSince($0.value) < 90 }
                    sharedDefaults.set(deliveredQuotaEvents, forKey: "companionDeliveredQuotaEvents")
                }
            } catch {
                lastError = "An alert could not be delivered." + sentenceGap + error.localizedDescription
            }
        }
    }

    @discardableResult
    func parseSnapshot(data: Data) -> Bool {
        guard let envelope = try? JSONDecoder().decode(WireEnvelope.self, from: data),
              let rawWindows = envelope.windows else { return false }
        // The payload names the installation that wrote it, so the phone can
        // tell that installation's own reading from a copy of another
        // machine's.  A payload that does not say leaves it unknown.
        payloadProducerInstanceId = envelope.producerInstanceId
        alertSourceDevices = rawWindows.reduce(into: [:]) { devices, window in
            guard let raw = window.producerInstanceId, let id = UUID(uuidString: raw) else { return }
            devices[id.uuidString.lowercased()] = window.machine ?? "Mac (\(id.uuidString.prefix(8)))"
        }
        guard !rawWindows.isEmpty else {
            items = []
            synchronizeRemoteAlertChoices()
            retryPendingAlerts()
            raisePendingAlerts(envelope.alerts ?? [])
            hasDataSource = false
            lastUpdated = nil
            evaluateResets(newItems: [])
            return true
        }
        hasDataSource = true

        if let customMarks = envelope.customMarks, !customMarks.isEmpty {
            let dir = Self.customMarksDirectory
            let defaults = sharedDefaults
            for (key, mark) in customMarks {
                guard !key.isEmpty,
                      key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }),
                      ["png", "jpg", "jpeg", "svg", "webp"].contains(mark.ext.lowercased()) else { continue }
                if let raw = Data(base64Encoded: mark.data) {
                    try? raw.write(to: dir.appendingPathComponent("\(key).\(mark.ext)"), options: .atomic)
                }
                if let darkStr = mark.darkData, let rawDark = Data(base64Encoded: darkStr) {
                    try? rawDark.write(to: dir.appendingPathComponent("\(key)-dark.\(mark.ext)"), options: .atomic)
                }
                defaults.set(mark.mode, forKey: "customMarkMode_\(key)")
            }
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
                let id = [w.id, w.modelId, w.modelType, w.label].compactMap { $0 }.joined(separator: " ").lowercased()
                let isMiniMaxVideo = (pKey.contains("minimax") || w.provider.lowercased().contains("minimax"))
                    && (id.contains("video") || id.contains("hailuo"))
                if !isMiniMaxVideo {
                    nonAntigravityWindows.append(w)
                }
            }
        }

        var platformGroups: [String: (providerKey: String, title: String, iconHint: String?, windows: [WireRawWindow])] = [:]
        var platformKeyOrder: [String] = []

        for w in nonAntigravityWindows {
            let (platKey, platTitle, provKey) = Self.canonicalPlatformKey(for: w, manifest: envelope.providerGroups)
            if platformGroups[platKey] == nil {
                let manifestHint = Self.iconHint(for: platKey, in: envelope.providerGroups)
                platformGroups[platKey] = (providerKey: provKey, title: platTitle, iconHint: manifestHint, windows: [])
                platformKeyOrder.append(platKey)
            }
            platformGroups[platKey]?.windows.append(w)
        }

        var newItems: [CompanionQuotaItem] = []

        // Server-first ordering when the envelope carries a manifest: walk the
        // manifest entries first so the provider list reflects the admin's
        // current sort order, then append any future keys that arrived in the
        // windows payload but were not in the manifest.  An empty manifest
        // keeps the legacy "first-seen-wins" order (the offline-fallback path).
        let manifest = envelope.providerGroups ?? []
        // Two manifest groups can alias to one canonical key (zcode and glm,
        // kimi and moonshot):  building a card per entry made two items with
        // one id, which SwiftUI's ForEach cannot place, and the header
        // counted both.  Keep the first occurrence of each key (CC-214).
        var seenManifestKeys = Set<String>()
        let manifestKeys: [String] = manifest.isEmpty
            ? platformKeyOrder
            : manifest.compactMap { group in
                let key = Self.canonicalManifestKey(provider: group.provider, providerKey: group.providerKey, via: group.via)
                return key.isEmpty ? nil : key
            }.filter { seenManifestKeys.insert($0).inserted }

        for platKey in manifestKeys {
            guard let group = platformGroups[platKey] else { continue }
            let item = buildPlatformSection(
                id: platKey,
                providerKey: group.providerKey,
                title: group.title,
                iconHint: group.iconHint,
                rawWindows: group.windows
            )
            newItems.append(item)
        }
        // Future keys: in the windows payload but not in the manifest.
        for platKey in platformKeyOrder where !manifestKeys.contains(platKey) {
            guard let group = platformGroups[platKey] else { continue }
            let item = buildPlatformSection(
                id: platKey,
                providerKey: group.providerKey,
                title: group.title,
                iconHint: group.iconHint,
                rawWindows: group.windows
            )
            newItems.append(item)
        }

        // Select a single producer before constructing either pool, so the
        // meters, plan information and details cannot span Mac and server.
        let antigravityReadings = antigravityWindows.map {
            QuotaCardProjection.Reading(id: $0.id, providerKey: "google-antigravity", label: $0.label,
                window: $0.window, modelId: $0.modelId, modelType: $0.modelType,
                remainingPercent: $0.remainingUnknown == true ? nil : $0.remainingPercent,
                absoluteRemaining: $0.absoluteRemaining,
                resetAt: CompanionDateFormatter.date(from: $0.resetAt), reportedAt: Self.reportedAt(from: $0),
                source: $0.source, via: $0.via)
        }
        let scope = QuotaCardProjection.antigravityScopeIndices(
            in: antigravityReadings, producerIds: antigravityWindows.map(\.producerInstanceId))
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

            if let geminiItem = consolidateAntigravityPool(
                poolKey: "gemini",
                title: "Antigravity",
                defaultSubtitle: "Gemini",
                windows: geminiWindows
            ) {
                newItems.append(geminiItem)
            }

            if let thirdPartyItem = consolidateAntigravityPool(
                poolKey: "third-party",
                title: "Antigravity",
                defaultSubtitle: "Third-Party",
                windows: thirdPartyWindows
            ) {
                newItems.append(thirdPartyItem)
            }
        }

        // Persist the manifest into the App Group so the widget reads the same
        // labels/order/icon hints without redeclaring its own hardcoded table.
        // Encoded with JSONEncoder (never hand-rolled dictionaries: a nil
        // value in a [String: Any?] dictionary makes JSONSerialization throw,
        // which would silently skip persisting the manifest altogether).
        // Only touch the persisted key when the envelope actually supplied the
        // field: a local fallback file the Mac app wrote without a manifest
        // must not wipe a manifest a prior network sync persisted.
        if let groups = envelope.providerGroups {
            if groups.isEmpty {
                sharedDefaults.removeObject(forKey: "providerGroups")
            } else if let data = try? JSONEncoder().encode(groups) {
                sharedDefaults.set(data, forKey: "providerGroups")
            }
        }

        let sortedItems = sortPlatforms(newItems)
        self.items = sortedItems
        recordHistory(from: sortedItems)
        synchronizeRemoteAlertChoices()
        retryPendingAlerts()
        raisePendingAlerts(envelope.alerts ?? [])
        evaluateResets(newItems: sortedItems)
        evaluateExhaustion(newItems: sortedItems)
        return true
    }

    private static func reportedAt(from wire: WireRawWindow) -> Date? {
        if let reportedAt = wire.reportedAt,
           let parsed = CompanionDateFormatter.date(from: reportedAt) {
            return parsed
        }
        return CompanionDateFormatter.date(from: wire.occurredAt)
    }

    /// The phone's wire-intake rule, lifted out of `buildPlatformSection`
    /// unchanged so the mirrored package tests can exercise it directly:  a
    /// scoped pool or detail-less model limit is not the plan's quota (the
    /// shared gate), a plan-metadata id or caption is not a window, a
    /// reading-less status note is not a window, a dead copy is not a
    /// reading, and this device's own window always survives.
    static func admitsToIntake(_ w: WireRawWindow, providerKey: String,
                               ownInstanceId: String?, now: Date,
                               newestDeadCopyObservedAt: inout Date?) -> Bool {
        let reading = QuotaCardProjection.Reading(id: w.id, providerKey: providerKey, label: w.label,
            window: w.window, modelId: w.modelId, modelType: w.modelType,
            remainingPercent: w.remainingUnknown == true ? nil : w.remainingPercent,
            absoluteRemaining: w.absoluteRemaining,
            resetAt: CompanionDateFormatter.date(from: w.resetAt), reportedAt: Self.reportedAt(from: w),
            source: w.source, via: w.via)
        guard reading.isQuota else { return false }
        let lowId = w.id.lowercased()
        let lowLabel = w.label.lowercased()
        // Producer-scoped window ids are serialized JSON, so they end in
        // `"]`, not in the bare token:  match the metadata marker anywhere
        // in the id, the same shape the widget's intake uses (PR #387).
        if lowId.contains("plan-metadata") || lowLabel == "plan details" {
            return false
        }
        if (w.remainingUnknown == true || lowLabel.contains("plan details"))
            && w.remainingPercent == nil
            && CompanionDateFormatter.date(from: w.resetAt) == nil
            && !QuotaWindowVocabulary.isExtraAllowanceLabel(w.label) {
            return false
        }
        if QuotaWindowVocabulary.isOwnDeviceWindow(id: w.id,
                                                    source: w.source,
                                                    machine: w.machine,
                                                    producerInstanceId: w.producerInstanceId,
                                                    ownInstanceId: ownInstanceId) {
            return true
        }
        let observedAt = CompanionDateFormatter.date(from: w.occurredAt)
        if QuotaFreshnessRule.isDeadCopy(observedAt: observedAt,
                                         resetAt: CompanionDateFormatter.date(from: w.resetAt),
                                         now: now) {
            if let observedAt, observedAt > newestDeadCopyObservedAt ?? .distantPast {
                newestDeadCopyObservedAt = observedAt
            }
            return false
        }
        return true
    }

    private func buildPlatformSection(
        id: String,
        providerKey: String,
        title: String,
        iconHint: String? = nil,
        rawWindows: [WireRawWindow]
    ) -> CompanionQuotaItem {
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

        func reading(_ wire: WireRawWindow) -> QuotaCardProjection.Reading {
            QuotaCardProjection.Reading(id: wire.id, providerKey: providerKey, label: wire.label,
                window: wire.window, modelId: wire.modelId, modelType: wire.modelType,
                remainingPercent: wire.remainingUnknown == true ? nil : wire.remainingPercent,
                absoluteRemaining: wire.absoluteRemaining,
                resetAt: CompanionDateFormatter.date(from: wire.resetAt), reportedAt: Self.reportedAt(from: wire),
                source: wire.source, via: wire.via)
        }

        var primaryWindows: [CompanionWindowItem] = []
        var duplicateWindows: [CompanionWindowItem] = []
        var primaryIndexByCadenceKey: [String: Int] = [:]
        var primaryWireByCadenceKey: [String: WireRawWindow] = [:]
        let now = Date()
        /// The newest copy the freshness rule retires still says when the
        /// provider was last heard from, so a card whose every window is a
        /// dead copy can say so, with that time, instead of drawing nothing.
        var newestDeadCopyObservedAt: Date? = nil

        // A copy of a period that ended before the last refresh carries no
        // live reading, so it never becomes a row here either.  The rule is
        // the shared one, the same the Mac and the widget ask, so the three
        // surfaces cannot drift apart, and it is asked with the reading's own
        // observation time.  It only judges copies:  this Mac's own reading
        // keeps its row, so an expired one greys out instead of vanishing.
        let liveWindows = rawWindows.filter { w in
            Self.admitsToIntake(w, providerKey: providerKey,
                                ownInstanceId: payloadProducerInstanceId,
                                now: now, newestDeadCopyObservedAt: &newestDeadCopyObservedAt)
        }

        /// Whether a window's reading is recent enough to believe, by the
        /// shared rule, asked with the reading's own observation time.
        func isFresh(_ window: WireRawWindow) -> Bool {
            QuotaFreshnessRule.isFresh(observedAt: CompanionDateFormatter.date(from: window.occurredAt),
                                        resetAt: CompanionDateFormatter.date(from: window.resetAt),
                                        now: now)
        }

        /// The freshest window wins, not the first one in payload order.
        ///
        /// The payload carries a fleet copy beside the local window, and the
        /// copy is often days old and reads zero, so taking the first match
        /// let the stale copy win and the phone showed figures the widget had
        /// already replaced (owner, Oct-22-2026).  The widget asks the same
        /// question the same way, so the two cannot drift.
        func isFresher(_ candidate: WireRawWindow, than current: WireRawWindow) -> Bool {
            QuotaCardProjection.preferredIndex(in: [reading(current), reading(candidate)], now: now) == 1
        }

        for w in liveWindows {
            let parsedReset = CompanionDateFormatter.date(from: w.resetAt)
            let parsedReportedAt = Self.reportedAt(from: w)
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
            let cadence = Self.formatCadence(w.label, window: effectiveWindowToken, resetAt: parsedReset)
            let isExtra = CompanionQuotaItem.isMuseAssistExtra(providerKey: providerKey, id: w.id,
                cadence: effectiveWindowToken, label: w.label, resetAt: parsedReset)
            let displayLabel = isExtra ? "Extra allowance" : reading(w).displayLabel
            let pct = reading(w).remainingPercent
            // A reading decides, as it does on every surface:  the export never
            // clears `isExhausted`, so a stale word must not outvote a reading
            // that says there is room left.  The provider's word is the
            // fallback for a window that reports no figure at all.
            let exhausted = QuotaCapRule.isExhausted(remainingPercent: pct,
                                                      providerSaysExhausted: w.isExhausted ?? false)

            let modelQualifier = (w.modelId ?? "").lowercased()
            let isMiniMax = providerKey.lowercased().contains("minimax") || id.lowercased().contains("minimax")
            let effectiveQualifier = isMiniMax ? "" : modelQualifier
            // One row per allowance, keyed on the server's series identity
            // from the wire id:  Usage Monitor deliberately keeps one window
            // per producer for the same allowance, and the series
            // (modelId ?? bucketId ?? provider:label in projectQuotaWindows)
            // is what the codecaps and collector copies share.  The
            // canonical windowKey is NOT the identity:  Copilot's Chat and
            // Completions buckets are both "monthly", and MiniMax's
            // supplementary video weekly shares "7d" with the plan's weekly,
            // so a windowKey dedupe merges distinct allowances (QA
            // 2026-11-06).
            // The allowance identity is the triple of video class, aliased
            // series, and canonical cadence:  video partitions first so a
            // supplementary video window can never fold into a plan window;
            // the aliased series joins cross-producer copies of one
            // allowance (codecaps "general" beside the collector's
            // "minimax:coding-plan" headline) while keeping Copilot's
            // distinct buckets apart;  the canonical cadence keeps one
            // model's 5-hour, daily and weekly windows separate (QA
            // real-payload fixture 2026-11-06).
            let isVideoWire = QuotaCapRule.isSupplementaryVideoQuota(
                providerKey: Self.canonicalManifestKey(provider: w.provider, providerKey: w.providerKey, via: w.via),
                modelId: w.modelId, modelType: w.modelType, label: w.label)
            let wireCadence = (w.windowKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let allowanceKey = (isVideoWire ? "video|" : "plan|")
                + Self.normalizedAllowanceSeries(providerKey: providerKey, series: Self.allowanceSeries(forWireId: w.id))
                + "|" + Self.canonicalWireCadence(
                    wireCadence: effectiveWindowToken == w.window ? wireCadence : "",
                    windowToken: effectiveWindowToken,
                    label: w.label,
                    resetAt: parsedReset
                )
            let cadenceKey = effectiveQualifier.isEmpty
                ? allowanceKey
                : "\(effectiveQualifier):\(allowanceKey)"

            // The shared cap rule needs the window's own label, not the
            // display label:  the Mac reads the reader's own label, and that is
            // where the "argon" and "video" signals live.
            let capFlags = Self.capRuleFlags(
                provider: w.provider,
                providerKey: w.providerKey,
                via: w.via,
                id: w.id,
                modelId: w.modelId,
                modelType: w.modelType,
                label: w.label
            )

            // A window that repeats a period already in the row is a second
            // source of it.  Which of the two is the row is decided by the
            // reading's own age, not by the order the payload happened to
            // carry them in.
            let isDuplicate = primaryIndexByCadenceKey[cadenceKey] != nil

            let windowItem = CompanionWindowItem(
                id: w.id,
                label: displayLabel,
                cadence: cadence,
                remainingPercent: pct,
                resetAt: parsedReset,
                source: w.source,
                via: w.via,
                isDuplicateSource: isDuplicate,
                isExhausted: exhausted,
                isMasked: false,
                isSupplementaryVideoQuota: capFlags.isSupplementaryVideoQuota,
                isScopedPoolAllowance: capFlags.isScopedPoolAllowance,
                isSubModelLimit: capFlags.isSubModelLimit,
                absoluteRemaining: w.absoluteRemaining,
                absoluteLimit: w.absoluteLimit,
                quotaUnit: w.quotaUnit,
                reportedAt: parsedReportedAt,
                confirmedAt: providerKey == "muse-assist"
                    ? CompanionDateFormatter.date(from: w.confirmedAt) : nil,
                producerLastSeenAt: CompanionDateFormatter.date(from: w.producerLastSeenAt),
                producerStatus: w.producerStatus,
                normalizedWindowKey: cadenceKey,
                producerInstanceId: w.producerInstanceId,
                rawWindowToken: effectiveWindowToken,
                // The same question the Mac asks, with the reader's own
                // label, model type and model id:  that is where the "fable"
                // and "argon" signals live, not in the display label.
                subModelName: SubModelNaming.name(
                    isSubModelLimit: capFlags.isSubModelLimit,
                    canonicalProviderKey: providerKey,
                    label: w.label,
                    modelType: w.modelType,
                    modelId: w.modelId
                )
            )

            if let index = primaryIndexByCadenceKey[cadenceKey],
               let current = primaryWireByCadenceKey[cadenceKey] {
                if isFresher(w, than: current) {
                    // The fresher reading takes the row, and the one it
                    // replaces becomes a second source beside it.  Neither is
                    // dropped:  the row still says how many sources it has.
                    duplicateWindows.append(primaryWindows[index].markedAsDuplicateSource(true))
                    primaryWindows[index] = windowItem.markedAsDuplicateSource(false)
                    primaryWireByCadenceKey[cadenceKey] = w
                } else {
                    duplicateWindows.append(windowItem)
                }
            } else {
                primaryIndexByCadenceKey[cadenceKey] = primaryWindows.count
                primaryWireByCadenceKey[cadenceKey] = w
                primaryWindows.append(windowItem)
            }
        }

        // Standardize cadence order: shorter periods (e.g. 5-hour) precede longer periods (e.g. weekly).
        primaryWindows.sort { left, right in
            if left.isSubModelLimit != right.isSubModelLimit { return !left.isSubModelLimit }
            if providerKey == "muse-assist" {
                let leftWeekly = QuotaWindowVocabulary.isMuseAssistWeekly(
                    providerKey: providerKey, windowToken: left.rawWindowToken, label: left.label, resetAt: left.resetAt)
                let rightWeekly = QuotaWindowVocabulary.isMuseAssistWeekly(
                    providerKey: providerKey, windowToken: right.rawWindowToken, label: right.label, resetAt: right.resetAt)
                if leftWeekly != rightWeekly { return leftWeekly }
                let leftExtra = QuotaWindowVocabulary.isMuseAssistExtra(
                    providerKey: providerKey, windowToken: left.rawWindowToken, label: left.label, resetAt: left.resetAt)
                let rightExtra = QuotaWindowVocabulary.isMuseAssistExtra(
                    providerKey: providerKey, windowToken: right.rawWindowToken, label: right.label, resetAt: right.resetAt)
                if leftExtra != rightExtra { return !leftExtra }
            }
            if left.isShortCadence != right.isShortCadence {
                return left.isShortCadence && !right.isShortCadence
            }
            if left.cadencePeriodSeconds != right.cadencePeriodSeconds {
                return left.cadencePeriodSeconds < right.cadencePeriodSeconds
            }
            return left.id < right.id
        }

        // Controlling percentage is the minimum among primary non-masked windows
        let primaryReadings = primaryWindows.filter { !$0.isSubModelLimit && !$0.isScopedPoolAllowance }
        let freshReadings = primaryReadings.filter { $0.isFresh(now: now) }
        let controllingPct = (freshReadings.isEmpty ? primaryReadings : freshReadings).compactMap(\.remainingPercent).min()
        //  Each window above already decided through the shared rule, so the
        //  pool is exhausted when any of them is.  Evaluating the provider's
        //  word against `controllingPct` instead would compare a reading that
        //  belongs to a *different* window with the word of the window that
        //  has no reading at all:  a weekly the provider reports as gone,
        //  beside a healthy five-hour reading, would report the plan live.
        //
        //  The window kinds the shared rule excludes are excluded here too.
        //  `QuotaCapRule.bindingWindowIndex` never binds a sub model limit, a
        //  scoped pool allowance or a supplementary video quota, so the
        //  phone's own `atCapWindow()` and the Mac's
        //  `QuotaPlatformSection.atCapWindow()` both ignore them.  Counting
        //  them here let one of those windows report the whole plan spent
        //  while the two surfaces that answer the owner's question said the
        //  plan still had headroom.
        let isExhausted = primaryWindows.contains {
            !$0.isSupplementaryVideoQuota
                && !$0.isScopedPoolAllowance
                && !$0.isSubModelLimit
                && $0.isExhausted
        }

        // Nearest future reset time, over the same window kinds the headline
        // and the cap rule read: a supplementary video window's reset used to
        // drive the plan's caption while its reading was ignored (kody, PR
        // #369).
        let captionWindows = primaryWindows.filter {
            !$0.isSupplementaryVideoQuota && !$0.isScopedPoolAllowance && !$0.isSubModelLimit
        }
        let futureResets = captionWindows.compactMap(\.resetAt).filter { $0 > now }
        let nearestReset = futureResets.min() ?? captionWindows.compactMap(\.resetAt).min()

        let automaticPlan = rawWindows.compactMap(\.planName).first(where: { !$0.isEmpty })
            ?? rawWindows.compactMap(\.plan).first(where: { !$0.isEmpty })
            ?? providerPlanMetadata?.detectedPlanName
        let resolvedSubtitle = WidgetPlatformDisplay.subtitle(
            planMetadata: providerPlanMetadata,
            automaticPlanName: automaticPlan,
            poolSubtitle: nil,
            providerKey: providerKey
        )
        let subtitle = resolvedSubtitle ?? Self.subtitlePhrase(for: primaryWindows, fallback: title)
        let displayTitle = WidgetPlatformDisplay.title(
            canonicalKey: providerKey,
            manifestProviderLabel: title,
            wireProvider: nil
        )

        return CompanionQuotaItem(
            id: id,
            providerKey: providerKey,
            title: displayTitle,
            subtitle: subtitle,
            remainingPercent: controllingPct,
            resetAt: nearestReset,
            isExhausted: isExhausted,
            isAlarmEnabled: alarmProviderIds.contains(id),
            windows: primaryWindows,
            duplicateWindows: duplicateWindows,
            iconHint: iconHint,
            planMetadata: providerPlanMetadata,
            deadCopyObservedAt: newestDeadCopyObservedAt
        )
    }

    private func consolidateAntigravityPool(
        poolKey: String,
        title: String,
        defaultSubtitle: String,
        windows: [WireRawWindow]
    ) -> CompanionQuotaItem? {
        guard !windows.isEmpty else { return nil }
        let now = Date()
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
                                                        ownInstanceId: payloadProducerInstanceId) {
                return true
            }
            return !QuotaFreshnessRule.isDeadCopy(observedAt: CompanionDateFormatter.date(from: w.occurredAt),
                                                  resetAt: CompanionDateFormatter.date(from: w.resetAt),
                                                  now: now)
        }
        // A pool whose copies have all expired still renders:  it keeps the
        // windows it had, so the row survives rather than disappearing.
        let windows = liveWindows.isEmpty ? windows : liveWindows
        guard !windows.isEmpty else { return nil }

        let itemId = "antigravity:\(poolKey)"

        /// Whether a window's reading is recent enough to believe, by the
        /// shared rule.
        func isFresh(_ window: WireRawWindow?) -> Bool {
            guard let window else { return false }
            return QuotaFreshnessRule.isFresh(observedAt: CompanionDateFormatter.date(from: window.occurredAt),
                                              resetAt: CompanionDateFormatter.date(from: window.resetAt),
                                              now: now)
        }

        /// The freshest window wins, not the first one in payload order.
        ///
        /// The payload carries pool copies that are days old and read zero, and
        /// taking the first match picked those, so the phone said the pool was
        /// spent while the widget had already seen it recover (owner,
        /// Oct-22-2026).  The widget asks the same question the same way, so
        /// the two cannot drift.
        func isFresher(_ candidate: WireRawWindow, than current: WireRawWindow?) -> Bool {
            guard let current else { return true }
            let candidateFresh = isFresh(candidate)
            let currentFresh = isFresh(current)
            if candidateFresh != currentFresh { return candidateFresh }
            return (CompanionDateFormatter.date(from: candidate.occurredAt) ?? .distantPast)
                > (CompanionDateFormatter.date(from: current.occurredAt) ?? .distantPast)
        }

        let facts = windows.map {
            QuotaCardProjection.Reading(id: $0.id, providerKey: "google-antigravity", label: $0.label,
                window: $0.window, modelId: $0.modelId, modelType: $0.modelType,
                remainingPercent: $0.remainingPercent, absoluteRemaining: $0.absoluteRemaining,
                resetAt: CompanionDateFormatter.date(from: $0.resetAt), reportedAt: Self.reportedAt(from: $0),
                source: $0.source, via: $0.via)
        }
        let selected = QuotaCardProjection.selectedPoolIndices(in: facts, poolKey: poolKey, now: now).map { windows[$0] }
        let weeklyWin = selected.first { Self.antigravityPeriod(of: $0) == "weekly" }
        let fiveHourWin = selected.first { Self.antigravityPeriod(of: $0) == "5h" }

        let weeklyPct = weeklyWin?.remainingPercent
        // Only a fresh window may spend the pool.  A pool copy that is days old
        // is not evidence about the pool now, and an ended period cannot
        // exhaust it:  the row still renders with its stale windows greying
        // out, but it does not claim the pool is spent.  The widget asks the
        // same question the same way, so the two cannot drift.
        //
        // A reading decides, exactly as the Mac's `AntigravityQuotaGroups.weeklyIsSpent`
        // and the shared rule do:  the export never clears `isExhausted`, so
        // letting the wire's exhausted word override a healthy reading made
        // the phone call a live pool exhausted while the Mac kept it live, and
        // the two surfaces told the owner different things about one account.
        let weeklyExhausted = isFresh(weeklyWin)
            && QuotaCapRule.isExhausted(remainingPercent: weeklyPct,
                                        providerSaysExhausted: weeklyWin?.isExhausted ?? false)

        let isExhausted: Bool

        // The headline reads the fresh windows, the way the Mac's dashboard row
        // does, and falls back to the last known reading when nothing is
        // fresh:  a stale window says how the pool looked when the reading was
        // taken, and it must not drive the pool now.
        let freshPercents = [
            fiveHourWin.flatMap { isFresh($0) ? $0.remainingPercent : nil },
            weeklyWin.flatMap { isFresh($0) ? $0.remainingPercent : nil }
        ].compactMap { $0 }

        if weeklyExhausted && weeklyWin != nil {
            isExhausted = true
        } else {
            isExhausted = QuotaCapRule.isAtCap(remainingPercent: freshPercents.min())
        }

        // Collapse the pool's observations into one row per period.
        //
        // Antigravity sells two shared pools, each with a short and a weekly
        // cap.  Per-model reports are *observations of those pools*, never
        // separate quotas, so listing one row per model contradicted the pool
        // the card is already named for and buried the two numbers that matter.
        // This mirrors `AntigravityQuotaGroups.normalize` on the macOS side:
        // prefer the latest observation of a period, break ties with the lower
        // value, and never average or add.
        let childWindows = Self.periodRows(
            poolKey: poolKey,
            windows: selected,
            weeklyExhausted: weeklyExhausted
        )
        let detailReports = windows.filter {
            [$0.id, $0.label, $0.modelId ?? "", $0.modelType ?? ""].joined(separator: " ")
                .localizedCaseInsensitiveContains("argon")
        }
        let details = buildPlatformSection(id: itemId, providerKey: "google-antigravity", title: title,
            rawWindows: detailReports).windows
        let projectedWindows = childWindows + details

        let nearestReset = childWindows.compactMap(\.resetAt).filter { $0 > now }.min()
            ?? childWindows.compactMap(\.resetAt).min()

        return CompanionQuotaItem(
            id: itemId,
            providerKey: "google-antigravity",
            title: title,
            subtitle: defaultSubtitle,
            remainingPercent: childWindows.filter { !$0.isMasked }.compactMap(\.remainingPercent).min(),
            resetAt: nearestReset,
            isExhausted: isExhausted,
            isAlarmEnabled: alarmProviderIds.contains(itemId),
            windows: projectedWindows,
            duplicateWindows: [],
            iconHint: poolKey == "third-party" ? "antigravity" : "gemini"
        )
    }

    /// The two periods an Antigravity pool is sold in, in display order.
    private static let antigravityPeriodOrder = ["5h", "weekly"]

    /// Whether a raw window reports the pool's short or its weekly cap, or
    /// `nil` when it reports neither.
    ///
    /// Mirrors `AntigravityQuotaGroups.cadence`: a weekly reading has to be
    /// explicitly identified rather than inferred from a reset distance, because
    /// a reset's distance is not a duration.
    ///
    /// `nil` is the common case, and it is a *discard*, not a third period.  A
    /// window like "Claude Opus 4.6 (Thinking)" or "GPT-OSS 120B (Medium)" names
    /// one model, not a period, so it is an observation of the pool's short cap
    /// and not a row of its own.  `AntigravityQuotaGroups.normalize` drops these
    /// from the export for exactly this reason, and the Mac shows two periods per
    /// pool because of it.
    private static func antigravityPeriod(of w: WireRawWindow) -> String? {
        let token = (w.window ?? "").lowercased().replacingOccurrences(of: " ", with: "")
        let label = w.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let weeklyLabels: Set<String> = ["weekly", "week", "7-day", "7 day", "7-day window", "7 day window"]
        let fiveHourLabels: Set<String> = ["5h", "5hr", "5-hour", "5 hours", "5-hour window", "5 hour window", "five_hour"]
        if ["weekly", "week", "1w", "7d", "168h", "10080m"].contains(token)
            || weeklyLabels.contains(label) {
            return "weekly"
        }
        if ["5h", "5hr", "5-hour", "5hours", "300m"].contains(token)
            || fiveHourLabels.contains(label) {
            return "5h"
        }
        // KEEP THIS FALLBACK IN SYNC with QuotaCardProjection.antigravityPeriod.
        // antigravity-cli pool copies carry no window token:  the period
        // lives in the label ("Third-Party · 7-day window") or the model
        // marker ("3p-weekly"), and an unclassified pool row drops out of
        // the card, leaving the Third-Party pool empty.
        let mt = (w.modelType ?? "").lowercased()
        let mid = (w.modelId ?? "").lowercased()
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
        if matches(weeklyTokens) {
            return "weekly"
        }
        if matches(fiveHourTokens) {
            return "5h"
        }
        return nil
    }

    /// The two rows an Antigravity pool shows: five-hour first, then weekly.
    private static func periodRows(
        poolKey: String,
        windows: [WireRawWindow],
        weeklyExhausted: Bool
    ) -> [CompanionWindowItem] {
        var buckets: [String: [WireRawWindow]] = [:]
        for w in windows {
            guard let period = antigravityPeriod(of: w) else { continue }
            buckets[period, default: []].append(w)
        }

        return antigravityPeriodOrder.compactMap { period in
            guard let candidates = buckets[period], !candidates.isEmpty else { return nil }

            // A pool period is one shared allowance, so one row reports it.  When
            // the payload carries the pool's own aggregate row -- the Mac exports
            // one per family per period, "Third-Party Models · Weekly" -- prefer
            // it, because that is the reading every surface agrees on.  Otherwise
            // take the latest observation, breaking a tie between two models of
            // the same pool with the lower value.  Never averaged, never added.
            let canonicalID = "antigravity:\(poolKey):\(period)"
            let driving = candidates.first { $0.id == canonicalID } ?? candidates.first
            guard let driving else { return nil }

            // A weekly the provider reports as gone without a figure still has to
            // publish a reading:  the shared cap rule only binds a window that
            // carries one, so without it the phone's cap line never appears.
            // The Mac does the same in `AntigravityQuotaGroups.pools`.
            //
            // The row's own provider word counts as well as the pool's:
            // `weeklyExhausted` is keyed off `weeklyWin`, chosen by scanning
            // ids and labels, while this row is built from `driving`, chosen
            // from the period buckets.  When the two pick different windows a
            // weekly the provider reports as gone would publish no reading and
            // never bind, or would publish a healthy reading under a headline
            // that says the weekly is exhausted.  A reading still outranks the
            // word, so this only decides the reading-less case.
            let providerSaysSpent = driving.isExhausted ?? false
            //  A spent allowance publishes zero, whichever period it belongs
            //  to.  The row's own provider word counts, not only the weekly
            //  pool's:  a spent five hour allowance that carries no figure
            //  used to publish nothing here while the widget published zero
            //  for the same window, so one payload showed a zero bar on one
            //  surface and a dash on the other.  The reading still outranks
            //  the word, so this only decides the reading less case.
            let allowanceSpent = providerSaysSpent || (period == "weekly" && weeklyExhausted)
            let pct = QuotaCapRule.publishedReading(
                remainingPercent: driving.remainingPercent,
                allowanceSpent: allowanceSpent)
            let exhausted = QuotaCapRule.isExhausted(remainingPercent: pct,
                                                      providerSaysExhausted: providerSaysSpent)
            let parsedReset = CompanionDateFormatter.date(from: driving.resetAt)
            let cadenceToken = period == "5h" ? QuotaWindowVocabulary.fiveHour : QuotaWindowVocabulary.sevenDay
            let displayLabel = QuotaWindowVocabulary.windowLabel(
                windowToken: period == "5h" ? "5h" : "7d",
                existingLabel: cadenceToken,
                resetAt: parsedReset
            )
            let capFlags = Self.capRuleFlags(
                provider: driving.provider,
                providerKey: driving.providerKey,
                via: driving.via,
                id: driving.id,
                modelId: driving.modelId,
                modelType: driving.modelType,
                label: driving.label
            )

            return CompanionWindowItem(
                id: canonicalID,
                label: displayLabel,
                cadence: cadenceToken,
                remainingPercent: pct,
                resetAt: parsedReset,
                source: driving.source,
                via: driving.via,
                isDuplicateSource: false,
                isExhausted: exhausted,
                // A five-hour cap means nothing while the pool's weekly cap is
                // spent, so it is reported as not applicable rather than as a
                // number the owner cannot act on.
                isMasked: period == "5h" && weeklyExhausted,
                isSupplementaryVideoQuota: capFlags.isSupplementaryVideoQuota,
                isScopedPoolAllowance: capFlags.isScopedPoolAllowance,
                isSubModelLimit: capFlags.isSubModelLimit,
                absoluteRemaining: nil,
                absoluteLimit: nil,
                quotaUnit: nil,
                reportedAt: Self.reportedAt(from: driving),
                producerLastSeenAt: CompanionDateFormatter.date(from: driving.producerLastSeenAt),
                producerStatus: driving.producerStatus,
                normalizedWindowKey: cadenceToken.lowercased(),
                producerInstanceId: driving.producerInstanceId
            )
        }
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
        let fallbackKey = canonicalManifestKey(provider: raw.provider, providerKey: raw.providerKey, via: raw.via)
        let key = fallbackKey.isEmpty ? "other" : fallbackKey
        let title = WidgetPlatformDisplay.title(canonicalKey: key, wireProvider: raw.provider)
        return (key, title, fallbackKey.isEmpty ? key : fallbackKey)
    }

    /// Mirror of `QuotaProviders.canonicalKey` for the wire manifest.  Kept
    /// local because the iOS bundle cannot import the Mac-side helpers; the
    /// aliases match.
    ///
    /// The provider key is preferred over the provider name, exactly as the
    /// Mac prefers it, so a window canonicalises to the same key on both
    /// surfaces.
    static func canonicalManifestKey(provider: String, providerKey: String? = nil, via: String?) -> String {
        CompanionProviderRouting.canonicalKey(provider: provider, providerKey: providerKey, via: via)
    }

    /// The three window kinds the shared cap rule needs, for one wire window.
    ///
    /// The provider key is canonicalised the way the Mac canonicalises a
    /// window's own provider, so the phone asks `QuotaCapRule` the same
    /// question the Mac asks and the two surfaces skip the same windows.
    /// The cadence leg of the allowance identity, in the wire `windowKey`
    /// namespace.  A copy whose producer predates `windowKey` must still merge
    /// with its keyed copies (kody, PR #370), so the raw window token is
    /// canonicalised through the shared vocabulary and mapped back to the wire
    /// token:  "weekly" and "7d" both land on "7d".  A token the vocabulary
    /// does not know passes through lowercased, so two distinct unknown
    /// buckets never collapse onto one key.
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

    /// The server's allowance identity for a wire window.  Usage Monitor
    /// deliberately keeps one window per producer for the same allowance;
    /// the series (`modelId ?? bucketId ?? provider:label` in
    /// projectQuotaWindows) is the identity those copies share, encoded in
    /// the wire id as `["producer", <instance>, <series>]` for attributed
    /// windows or carried as the bare id for legacy ones.
    nonisolated static func allowanceSeries(forWireId id: String) -> String {
        guard id.hasPrefix("["),
              let data = id.data(using: .utf8),
              let parts = try? JSONDecoder().decode([String].self, from: data),
              parts.count == 3, parts[0] == "producer", !parts[2].isEmpty
        else { return id }
        return parts[2]
    }

    /// MiniMax plan-level aliasing, bounded to the producer's own verified
    /// semantics:  the collector's parser defines the "coding-plan" headline
    /// as the general model's interval reading
    /// (scripts/lib/subscription-quota-parsers.mjs), so "general" and
    /// "coding-plan" name ONE allowance observed under two identities.
    /// The normalization mirrors the widget's exactly, so the phone and
    /// the widget derive identical allowance keys for the same snapshot.
    static func normalizedAllowanceSeries(providerKey: String, series: String) -> String {
        if providerKey.lowercased().contains("minimax") {
            // Mirrors WidgetPresentation.normalizedAllowanceSeries so the
            // phone and the widget derive identical allowance keys for the
            // same snapshot (CC-223 parity):  matching is case-insensitive,
            // the local reader's local-mac:<provider>: prefix is stripped,
            // the general family aliases to the one plan allowance, and
            // any remaining cadence-suffixed or provider-prefixed series
            // aliases to its base series (kody, PR #524).
            var candidate = series.lowercased()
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

    static func capRuleFlags(
        provider: String,
        providerKey: String?,
        via: String?,
        id: String,
        modelId: String?,
        modelType: String?,
        label: String
    ) -> (isSupplementaryVideoQuota: Bool, isScopedPoolAllowance: Bool, isSubModelLimit: Bool) {
        let canonical = canonicalManifestKey(provider: provider, providerKey: providerKey, via: via)
        return (
            isSupplementaryVideoQuota: QuotaCapRule.isSupplementaryVideoQuota(
                providerKey: canonical, modelId: modelId, modelType: modelType, label: label),
            isScopedPoolAllowance: QuotaCapRule.isScopedPoolAllowance(
                providerKey: canonical, id: id, modelId: modelId, modelType: modelType, label: label),
            isSubModelLimit: QuotaCapRule.isSubModelLimit(
                providerKey: canonical, id: id, modelId: modelId, modelType: modelType, label: label)
        )
    }

    /// The manifest's `iconHint` for the canonicalized key, if any.
    private static func iconHint(for canonicalKey: String, in manifest: [WireProviderGroup]?) -> String? {
        guard let manifest else { return nil }
        return manifest.first {
            canonicalManifestKey(provider: $0.provider, providerKey: $0.providerKey, via: $0.via) == canonicalKey
        }?.iconHint
    }

    /// Card subtitle cadences use the same hyphenated vocabulary as meter captions.
    static func subtitlePhrase(for windows: [CompanionWindowItem], fallback: String) -> String {
        guard !windows.isEmpty else { return fallback }
        var seen = Set<String>()
        let uniqueTokens: [String] = windows.compactMap { window in
            let token = window.meterCaption
            guard !seen.contains(token) else { return nil }
            seen.insert(token)
            return token
        }
        guard !uniqueTokens.isEmpty else { return fallback }
        if uniqueTokens.count == 1 { return uniqueTokens[0] }
        if uniqueTokens.count == 2 {
            let first = windows.first { $0.meterCaption == uniqueTokens[0] }
            let second = windows.first { $0.meterCaption == uniqueTokens[1] }
            if let first, let second, first.isShortCadence != second.isShortCadence {
                let short = first.isShortCadence ? uniqueTokens[0] : uniqueTokens[1]
                let long = first.isShortCadence ? uniqueTokens[1] : uniqueTokens[0]
                return "\(short) & \(long)"
            }
            return "\(uniqueTokens[0]) & \(uniqueTokens[1])"
        }
        return uniqueTokens.joined(separator: " · ")
    }

    public static func formatCadence(_ label: String, window: String? = nil, resetAt: Date? = nil) -> String {
        let combined = "\(label) \(window ?? "")".lowercased()
        // MiniMax coding plan / interval is a 5-hour window even when the wire
        // token is opaque; classify before vocabulary so export matches Mac.
        let token: String?
        if combined.contains("coding plan") || combined.contains("interval") {
            token = "5h"
        } else {
            token = window
        }
        return QuotaWindowVocabulary.standardCadence(
            windowToken: token,
            label: label,
            resetAt: resetAt,
            periodStart: nil
        )
    }

    /// Feeds one snapshot's windows through the tracker, saves its state, and
    /// notifies once per provider for every alarm that is on.
    ///
    /// Every provider is tracked whether or not its alarm is on, so turning one
    /// on later starts from a real history rather than a blank one.
    private func evaluateResets(newItems: [CompanionQuotaItem]) {
        let now = Date()
        let before = alarmTracker.state
        let observations = Self.resetAlarmObservations(for: newItems, sourceInstanceId: alertPreferences.sourceInstanceId).filter {
            guard let observedAt = $0.observedAt else { return false }
            return observedAt <= now && now.timeIntervalSince(observedAt) <= FleetSourceDisagreement.alertFreshnessWindow
        }
        let events = alarmTracker.process(observations, now: now)
        if alarmTracker.state != before, let data = alarmTracker.state.encoded() {
            sharedDefaults.set(data, forKey: AlarmKeys.trackerState)
        }

        for event in events where isAlarmOn(for: event.providerId) {
            let kind: UsageAlertKind = event.isVendorReset ? .vendorReset : .quotaReset
            let provider = newItems.first { $0.id == event.providerId }?.providerKey ?? event.providerId
            let source = CompanionAlertSourcePolicy.instanceId(observationScope: event.scope)
            let eventKey = Self.quotaEventKey(kind: kind, provider: provider, label: event.windowLabel, sourceInstanceId: source)
            guard !remoteQuotaEvents.contains(eventKey),
                  let occurredAt = ResetAlarmMessage.observedOccurrence(for: event, in: observations) else { continue }
            let message = ResetAlarmMessage.content(for: [event])
            let key = "\(kind.rawValue)|\(event.scope)|\(event.providerId)|\(event.windowLabel)|\(occurredAt.timeIntervalSince1970)"
            deliverAlert(id: key, kind: kind, title: message.title, body: message.body, occurredAt: occurredAt, eventKey: eventKey, sourceInstanceId: source)
        }
    }

    private func evaluateExhaustion(newItems: [CompanionQuotaItem]) {
        for item in newItems {
            for window in item.windows where !window.isDuplicateSource && !window.isMasked {
                guard CompanionAlertSourcePolicy.matches(selected: alertPreferences.sourceInstanceId,
                                                         reported: window.producerInstanceId) else { continue }
                guard window.isFreshForSourceDiscrepancy(),
                      window.remainingPercent != nil || window.isExhausted else { continue }
                let source = CompanionAlertSourcePolicy.canonicalInstanceId(window.producerInstanceId)
                let key = CompanionAlertSourcePolicy.observationIdentity(provider: item.id, window: window.normalizedWindowKey,
                                                                          reportedInstanceId: source)
                guard let observedAt = window.reportedAt,
                      observedAt <= Date(),
                      observedAt > (exhaustionObservedAt[key] ?? .distantPast) else { continue }
                exhaustionObservedAt[key] = observedAt
                //  The shared cap rule decides, exactly as the Mac's own
                //  exhaustion path does:  the reading decides when there is
                //  one, and the provider's own exhausted word is the fallback
                //  for a window that reports no figure at all.
                let exhausted = QuotaCapRule.isExhausted(remainingPercent: window.remainingPercent,
                                                          providerSaysExhausted: window.isExhausted)
                let previous = exhaustionState[key]
                exhaustionState[key] = exhausted
                let eventKey = Self.quotaEventKey(kind: .quotaExhaustion, provider: item.providerKey, label: window.cadence,
                                                 sourceInstanceId: window.producerInstanceId)
                if !exhausted { deliveredQuotaEvents.removeValue(forKey: eventKey) }
                guard previous == false && exhausted,
                      !remoteQuotaEvents.contains(eventKey) else { continue }
                deliverAlert(id: "exhaustion|\(key)|\(window.reportedAt?.timeIntervalSince1970 ?? Date().timeIntervalSince1970)",
                             kind: .quotaExhaustion, title: "Quota Exhausted: \(item.title)",
                             body: "\(window.label) has reached its limit.", occurredAt: observedAt, eventKey: eventKey, sourceInstanceId: source)
            }
        }
        sharedDefaults.set(exhaustionState, forKey: "companionExhaustionState")
        sharedDefaults.set(exhaustionObservedAt, forKey: "companionExhaustionObservedAt")
    }

    /// One observation per primary window; a masked window reports no
    /// percentage, because its percentage must not be believed.
    static func resetAlarmObservations(for items: [CompanionQuotaItem], sourceInstanceId: String? = nil) -> [ResetAlarmObservation] {
        items.flatMap { item in
            item.windows.filter { !$0.isDuplicateSource && CompanionAlertSourcePolicy.matches(
                selected: sourceInstanceId, reported: $0.producerInstanceId) }.map { window in
                let period = ResetAlarmCadence.periodSeconds(
                    token: nil,
                    label: window.cadence,
                    monthlyHint: item.providerKey == "cursor" && window.cadence.lowercased().contains("plan"))
                return ResetAlarmObservation(
                    scope: CompanionAlertSourcePolicy.observationScope(reportedInstanceId: window.producerInstanceId),
                    providerId: item.id,
                    providerTitle: item.title,
                    windowId: window.normalizedWindowKey,
                    windowLabel: period.map(ResetAlarmCadence.caption(forPeriod:)) ?? window.cadence,
                    periodSeconds: period,
                    resetAt: window.resetAt,
                    remainingPercent: window.isMasked ? nil : window.remainingPercent,
                    observedAt: window.reportedAt)
            }
        }
    }

    static func notificationSound(for sound: ResetAlarmSound) -> UNNotificationSound? {
        AlarmSoundPlayer.notificationSound(for: sound)
    }

    private func loadLocalFallback() {
        // 1. First check shared App Group container
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupId) {
            let sharedFile = container.appendingPathComponent("quota-windows.json")
            if FileManager.default.fileExists(atPath: sharedFile.path) {
                if let data = try? Data(contentsOf: sharedFile) {
                    let parsed = parseSnapshot(data: data)
                    let decodedEmpty = parsed && items.isEmpty
                    switch AppGroupSnapshotReadPolicy.decision(
                        filePresent: true,
                        readSucceeded: true,
                        decodeSucceeded: parsed,
                        decodedExplicitlyEmpty: decodedEmpty
                    ) {
                    case .consultNextTier:
                        break
                    case .stopAuthoritativeEmpty, .stopAuthoritativeContent:
                        // A fallback render is the snapshot's age, not a fresh pull, so
                        // the stamp always says what the file says (CC-214).
                        if let attrs = try? FileManager.default.attributesOfItem(atPath: sharedFile.path),
                           let modDate = attrs[.modificationDate] as? Date {
                            self.lastUpdated = modDate
                        }
                        return
                    }
                }
            }
        }

        // 2. Check local sandbox Application Support
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let localFile = appSupport.appendingPathComponent("CodeCaps/quota-windows.json")
            if FileManager.default.fileExists(atPath: localFile.path),
               let data = try? Data(contentsOf: localFile) {
                if parseSnapshot(data: data) {
                    // A fallback render is the snapshot's age, not a fresh pull, so
                       // the stamp always says what the file says (CC-214).
                       if let attrs = try? FileManager.default.attributesOfItem(atPath: localFile.path),
                       let modDate = attrs[.modificationDate] as? Date {
                        self.lastUpdated = modDate
                    }
                    return
                }
            }
        }

        // 3. Check local sandbox Caches
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let cacheFile = caches.appendingPathComponent("quota-windows.json")
            if FileManager.default.fileExists(atPath: cacheFile.path),
               let data = try? Data(contentsOf: cacheFile) {
                if parseSnapshot(data: data) {
                    // A fallback render is the snapshot's age, not a fresh pull, so
                       // the stamp always says what the file says (CC-214).
                       if let attrs = try? FileManager.default.attributesOfItem(atPath: cacheFile.path),
                       let modDate = attrs[.modificationDate] as? Date {
                        self.lastUpdated = modDate
                    }
                    return
                }
            }
        }

        #if targetEnvironment(simulator)
        // In the simulator, probe the host Mac's Application Support directory directly
        if let pw = getpwuid(getuid()), let homeDir = pw.pointee.pw_dir {
            let hostHome = String(cString: homeDir)
            let hostPath = "\(hostHome)/Library/Application Support/Usage Monitor/quota-windows.json"
            if FileManager.default.fileExists(atPath: hostPath),
               let data = try? Data(contentsOf: URL(fileURLWithPath: hostPath)) {
                if parseSnapshot(data: data) {
                    // A fallback render is the snapshot's age, not a fresh pull, so
                       // the stamp always says what the file says (CC-214).
                       if let attrs = try? FileManager.default.attributesOfItem(atPath: hostPath),
                       let modDate = attrs[.modificationDate] as? Date {
                        self.lastUpdated = modDate
                    }
                    return
                }
            }
        }
        #endif

        // On macOS or local simulator, check user Library
        let fallbackPath = ("~/Library/Application Support/Usage Monitor/quota-windows.json" as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: fallbackPath),
           let data = try? Data(contentsOf: URL(fileURLWithPath: fallbackPath)) {
            if parseSnapshot(data: data) {
                // A fallback render is the snapshot's age, not a fresh pull, so
                   // the stamp always says what the file says (CC-214).
                   if let attrs = try? FileManager.default.attributesOfItem(atPath: fallbackPath),
                   let modDate = attrs[.modificationDate] as? Date {
                    self.lastUpdated = modDate
                }
                return
            }
        }

        if items.isEmpty {
            items = []
        }
    }

    /// Persists the latest fetched snapshot to local storage so future launches
    /// immediately have quota data even before a network request completes.
    @discardableResult
    private func saveLocalSnapshot(data: Data) -> Bool {
        var sharedSnapshotSaved = false
        // Widgets cannot read the app's private fallback directories.  Report
        // a missing or unwritable group container instead of silently making
        // the readings look shared when the signed app lacks this capability.
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupId) {
            let sharedFile = container.appendingPathComponent("quota-windows.json")
            do {
                try data.write(to: sharedFile, options: .atomic)
                sharedSnapshotSaved = true
            } catch {
                NSLog("CodeCaps could not write widget snapshot to app group %@: %@", Self.appGroupId, error.localizedDescription)
            }
        } else {
            NSLog("CodeCaps has no container for widget app group %@; widget readings will remain unavailable until signing is fixed.", Self.appGroupId)
        }

        // 2. Local sandbox Application Support directory
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let dir = appSupport.appendingPathComponent("CodeCaps", isDirectory: true)
            let localFile = dir.appendingPathComponent("quota-windows.json")
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try data.write(to: localFile, options: .atomic)
            } catch {
                NSLog("CodeCaps could not cache quota snapshot in Application Support: %@", error.localizedDescription)
            }
        }

        // 3. Local sandbox Caches directory
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let cacheFile = caches.appendingPathComponent("quota-windows.json")
            do {
                try data.write(to: cacheFile, options: .atomic)
            } catch {
                NSLog("CodeCaps could not cache quota snapshot in Caches: %@", error.localizedDescription)
            }
        }
        #if canImport(WidgetKit)
        if sharedSnapshotSaved {
            WidgetCenter.shared.reloadAllTimelines()
        }
        #endif
        return sharedSnapshotSaved
    }
}
