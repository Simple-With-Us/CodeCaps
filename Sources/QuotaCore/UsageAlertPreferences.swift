import Foundation

/// Provider bells are evaluated against the current snapshot, never a previous account's rows.
public enum CompanionResetAlertPolicy {
    public static func allProviders(saved: Bool?, legacy: Bool?) -> Bool {
        saved ?? legacy ?? false
    }

    /// Nil means the snapshot cannot identify an unambiguous provider choice yet.
    public static func selection(all: Bool, selected: Set<String>, provider: String,
                                 currentOwnerIDs: [String]) -> Bool? {
        if all { return true }
        guard !currentOwnerIDs.isEmpty else { return nil }
        if selected.contains(provider) { return true }
        let choices = Set(currentOwnerIDs.map { selected.contains($0) })
        return choices.count == 1 ? choices.first : nil
    }
}

/// Decode the complete removal acknowledgment before retiring local cleanup state.
public struct CompanionPushRemovalAcknowledgment: Decodable {
    public let ok: Bool
    public let applied: Bool
    public let removed: Bool
    public let generation: Int

    public func confirmsRemoval(requestedGeneration: Int) -> Bool {
        ok && applied && removed && generation == requestedGeneration
            && generation >= 0 && generation <= 9_000_000_000_000_000
    }
}

/// Stable categories shared by Mac, companion, and remote notification payloads.
///
/// Raw values are the stable alert-kind identifiers every delivery channel
/// selects on — including a future per-kind channel opt-in — so a case's
/// raw value must never be renamed once shipped.
public enum UsageAlertKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case anomaly, runaway, vendorReset, quotaReset, quotaExhaustion
    // Renamed before the plugin's first release: this kind was
    // `museCodeContributorBelow100` while the finding was a contributor
    // token share.  The finding is now event-based (a session on a standard
    // model), so the identifier names that instead.  Preferences are stored
    // keyed by raw-value strings, so an install that saved options under
    // the old key simply never reads that entry again, and `load` backfills
    // this kind from its shipped default — no migration is needed.
    case museCodeBurn, museCodeStandardSession

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .anomaly: return "Usage Anomalies"
        case .runaway: return "Runaway Usage"
        case .vendorReset: return "Vendor Quota Resets"
        case .quotaReset: return "Scheduled Quota Resets"
        case .quotaExhaustion: return "Quota Exhaustion"
        case .museCodeBurn: return "Muse Burn"
        case .museCodeStandardSession: return "Muse Standard Sessions"
        }
    }
    public var detail: String {
        switch self {
        case .anomaly: return "Usage exceeds your recent average."
        case .runaway: return "Usage exceeds your recent peak."
        case .vendorReset: return "A provider restores quota before its scheduled reset."
        case .quotaReset: return "A quota window resets on schedule."
        case .quotaExhaustion: return "A quota window reaches its limit."
        case .museCodeBurn: return "Muse token burn passes the plugin threshold on standard models."
        case .museCodeStandardSession: return "A Muse session starts on, or switches to, a standard model."
        }
    }
}

/// Personal notification choices stay on the device, outside Infisical.
public struct UsageAlertOption: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var notification: Bool
    public var popup: Bool
    public var sound: ResetAlarmSound
    public var wantsSystemNotification: Bool { enabled && notification }
    public var wantsInAppMessage: Bool { enabled && popup }
    public var hasDelivery: Bool { wantsSystemNotification || wantsInAppMessage }

    public init(enabled: Bool = false, notification: Bool = true,
                popup: Bool = false, sound: ResetAlarmSound = .systemDefault) {
        self.enabled = enabled
        self.notification = notification
        self.popup = popup
        self.sound = sound
    }
}

public struct UsageAlertPreferences: Codable, Equatable, Sendable {
    public var options: [String: UsageAlertOption]
    /// Remote reset controls name whole providers; pool subsets remain local choices.
    public var resetProviders: CompanionResetProviderPreferences?
    public var sourceInstanceId: String?

    public init(options: [String: UsageAlertOption] = [:]) {
        self.options = options
        self.resetProviders = nil
        self.sourceInstanceId = nil
    }

    public subscript(kind: UsageAlertKind) -> UsageAlertOption {
        get { options[kind.rawValue] ?? UsageAlertOption() }
        set { options[kind.rawValue] = newValue }
    }

    /// Preserve existing reset and runaway opt-ins when adopting category settings.
    public static func load(from defaults: UserDefaults, key: String,
                            resetEnabled: Bool, resetSound: ResetAlarmSound,
                            runawayEnabled: Bool = false) -> Self {
        if let data = defaults.data(forKey: key),
           var saved = try? JSONDecoder().decode(Self.self, from: data) {
            // Kinds added after the owner's preferences were first saved
            // start from their shipped default rather than the subscript's
            // disabled fallback, until the owner changes them.
            for kind in [UsageAlertKind.museCodeBurn, .museCodeStandardSession]
            where saved.options[kind.rawValue] == nil {
                saved[kind] = UsageAlertOption(enabled: true)
            }
            return saved
        }
        var result = Self()
        for kind in UsageAlertKind.allCases {
            let enabled: Bool
            switch kind {
            case .quotaReset, .vendorReset: enabled = resetEnabled
            case .anomaly, .runaway: enabled = runawayEnabled
            case .quotaExhaustion: enabled = false
            // The Muse monitor is the feature these kinds exist for, so
            // they ship enabled; the owner can turn either off in
            // Alerts & Alarms without touching the other.
            case .museCodeBurn, .museCodeStandardSession: enabled = true
            }
            result[kind] = UsageAlertOption(enabled: enabled, sound: resetSound)
        }
        return result
    }

    public func save(to defaults: UserDefaults, key: String) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: key)
    }
}

public struct CompanionResetProviderPreferences: Codable, Equatable, Sendable {
    public var all: Bool
    public var providerIDs: [String]

    public init(all: Bool, providerIDs: [String]) {
        self.all = all
        self.providerIDs = providerIDs.sorted()
    }
}

public enum CompanionAlertSourcePolicy {
    /// Polling is a foreground fallback, not a queue of notifications for the next launch.
    /// Remote Apple notifications are delivered independently of this rule.
    public static func shouldAnnouncePolledAlert(occurredAt: Date, foregroundSince: Date?, now: Date) -> Bool {
        guard let foregroundSince else { return false }
        return occurredAt >= foregroundSince && occurredAt <= now &&
            now.timeIntervalSince(occurredAt) <= 15 * 60
    }

    public static func canonicalInstanceId(_ value: String?) -> String? {
        value.flatMap(UUID.init(uuidString:))?.uuidString.lowercased()
    }

    public static func observationScope(reportedInstanceId: String?) -> String {
        "companion:" + (canonicalInstanceId(reportedInstanceId) ?? "unknown")
    }

    public static func instanceId(observationScope: String) -> String? {
        guard observationScope.hasPrefix("companion:") else { return nil }
        return canonicalInstanceId(String(observationScope.dropFirst("companion:".count)))
    }

    public static func observationIdentity(provider: String, window: String, reportedInstanceId: String?) -> String {
        observationScope(reportedInstanceId: reportedInstanceId) + "|" + provider + "|" + window
    }

    public static func canonicalResetProvider(_ provider: String) -> String {
        switch provider.lowercased() {
        case "google-antigravity:gemini", "google-antigravity:third-party": return "google-antigravity"
        default: return provider
        }
    }
    /// Only the explicit producer UUID in the wire identity establishes a device.
    public static func sourceInstanceId(alertID: String) -> String? {
        let parts = alertID.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].count == 64,
              parts[1].allSatisfy({ "0123456789abcdefABCDEF".contains($0) }),
              let uuid = UUID(uuidString: String(parts[0])) else { return nil }
        return uuid.uuidString.lowercased()
    }

    public static func matches(selected: String?, reported: String?) -> Bool {
        guard let selected else { return true }
        guard let selectedID = UUID(uuidString: selected), let reported,
              let reportedID = UUID(uuidString: reported) else { return false }
        return selectedID == reportedID
    }

    public static func remoteResetProviders(all: Bool, selected: Set<String>,
                                             ownerIDsByProvider: [String: [String]]) -> CompanionResetProviderPreferences {
        let providers = ownerIDsByProvider.compactMap { provider, owners in
            !owners.isEmpty && (selected.contains(provider) || owners.allSatisfy(selected.contains)) ? provider : nil
        }
        return CompanionResetProviderPreferences(all: all, providerIDs: providers)
    }
}

public enum CompanionInAppAlertPolicy {
    public static func canPresent(option: UsageAlertOption, selectedSource: String?, reportedSource: String?,
                                  scheduledGeneration: UInt64, currentGeneration: UInt64) -> Bool {
        scheduledGeneration == currentGeneration && option.wantsInAppMessage
            && CompanionAlertSourcePolicy.matches(selected: selectedSource, reported: reportedSource)
    }
}
