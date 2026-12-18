import Foundation
import WidgetKit
import SwiftUI

/// Timeline entry representing the state of AI subscription quotas.
public struct CodeCapsWidgetEntry: TimelineEntry {
    public let date: Date
    public let platforms: [WidgetPlatformItem]
    public let lastUpdated: Date?
    public let isPlaceholder: Bool
    /// The widget's own edit-sheet settings, carried on the entry because
    /// WidgetKit hands the content closure an entry and nothing else.  Nil for
    /// gallery placeholders, which then render the defaults.
    public let configuration: SelectQuotaIntent?

    public init(
        date: Date,
        platforms: [WidgetPlatformItem],
        lastUpdated: Date? = nil,
        isPlaceholder: Bool = false,
        configuration: SelectQuotaIntent? = nil
    ) {
        self.date = date
        self.platforms = platforms
        self.lastUpdated = lastUpdated.flatMap { $0 <= date ? $0 : nil }
        self.isPlaceholder = isPlaceholder
        self.configuration = configuration
    }

    /// Plans per row, from the edit sheet.  Defaults to one.
    public var rowLayout: WidgetRowLayout {
        configuration?.rowLayout ?? .onePlanPerRow
    }

    /// Quotas per provider from the edit sheet.  Defaults to two if available.
    public var quotasPerProvider: WidgetQuotasPerProvider {
        configuration?.quotasPerProvider ?? .twoIfAvailable
    }

    /// Which window stands in for a plan that reports two, from the edit sheet.
    public var windowPick: WidgetWindowPick {
        configuration?.windowPick ?? .mostUrgent
    }

    public var detailLevel: WidgetDetailLevel { configuration?.detailLevel ?? .automatic }

    public var macLayout: WidgetMacLayout { configuration?.macLayout ?? .standard }
    public var markStyle: WidgetMarkStyle { configuration?.markStyle ?? .brand }
    public var showsPlatformNames: Bool { configuration?.showsPlatformNames ?? false }
    public var showsLogo: Bool { configuration?.showsLogo ?? true }
    public var headerStyle: WidgetHeaderStyle { configuration?.headerStyle ?? .automatic }

    /// A presentation scope, not an account identity. Identical configurations
    /// share the selected detail and the Back action clears only this scope.
    public var detailScope: String {
        let selection = configuration?.quotas?.map(\.id).sorted() ?? []
        let target = selection.isEmpty
            ? configuration?.plan?.id ?? "all"
            : "quotas:" + selection.map { "\($0.utf8.count):\($0)" }.joined()
        return [target, rowLayout.rawValue,
         quotasPerProvider.rawValue, windowPick.rawValue, detailLevel.rawValue].joined(separator: "|")
    }
    /// The small widget gets its own scope so a tap there never changes what
    /// a larger widget with the same configuration shows, and vice versa.
    public var smallDetailScope: String { "small|" + detailScope }
    /// The small widget details the plan's own windows, so any plan resolves,
    /// not only ones with sub-model breakdowns.
    public var selectedSmallDetail: WidgetPlatformItem? {
        guard let id = UserDefaults(suiteName: WidgetSnapshotStore.appGroupId)?.string(forKey: "widgetDetail:" + smallDetailScope) else { return nil }
        return platforms.first { $0.id == id }
    }

    public var selectedDetail: WidgetPlatformItem? {
        guard let id = UserDefaults(suiteName: WidgetSnapshotStore.appGroupId)?.string(forKey: "widgetDetail:" + detailScope) else { return nil }
        return platforms.first { $0.id == id && $0.hasModelDetails }
    }

    /// Primary platform to display in single-provider focus widgets.
    /// Prefers the platform nearest to cap (lowest remaining percent), or the first platform.
    public var primaryPlatform: WidgetPlatformItem? {
        platforms.min { a, b in
            (a.remainingPercent ?? 100) < (b.remainingPercent ?? 100)
        } ?? platforms.first
    }
}

/// Helper for reading cached quota snapshots from the shared App Group container.
public enum WidgetSnapshotStore {
    #if os(macOS)
    public static let appGroupId = "CC8UTF7ATG.codecaps"
    #else
    public static let appGroupId = "group.com.simplewithus.codecaps"
    #endif

    private struct SnapshotEnvelope: Decodable {
        let windows: [SnapshotWindow]?
    }

    private struct SnapshotWindow: Decodable {
        let id: String
        let provider: String
        let label: String
        let occurredAt: String?
    }

    /// Returns nil for malformed or unsupported data, and an empty array for a
    /// valid explicit empty snapshot.  The latter is authoritative: it means
    /// the source currently has no readings and must not resurrect stale cache.
    private static func decodeSnapshot(
        _ data: Data,
        platformOrder: [String],
        now: Date,
        manifest: [[String: Any]]? = nil
    ) -> [WidgetPlatformItem]? {
        guard let envelope = try? JSONDecoder().decode(SnapshotEnvelope.self, from: data),
              let windows = envelope.windows else {
            return nil
        }
        guard !windows.isEmpty else { return [] }
        let augmented: Data
        if let manifest, !manifest.isEmpty {
            augmented = injectManifest(into: data, manifest: manifest) ?? data
        } else {
            augmented = data
        }
        let platforms = WidgetPresentation.parseSnapshot(data: augmented, platformOrder: platformOrder, now: now)
        // A structurally valid snapshot with no visible rows after freshness
        // filtering is still authoritative empty — not a decode failure.
        return platforms
    }

    /// The iOS companion writes the manifest it parsed from the wire envelope
    /// into App Group shared defaults under "providerGroups" (JSON).  The
    /// widget bundle cannot share the same envelope struct, so it reads the
    /// manifest from defaults and stitches it back into the snapshot's JSON
    /// before decoding.  When the manifest is missing, the wire's own
    /// `providerGroups` field is what feeds `WidgetPresentation` — so older
    /// snapshots keep working.
    private static func injectManifest(into data: Data, manifest: [[String: Any]]) -> Data? {
        guard var object = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else { return nil }
        // Only touch the manifest key when the payload does not state its own
        // manifest state: overwriting an explicitly supplied manifest with
        // the cached copy would freeze server-side renames, new providers,
        // and sort changes until the companion app re-synced.  An explicitly
        // empty array is authoritative — it means "no manifest" (the same
        // signal `CompanionQuotaModel.parseSnapshot` honors by clearing its
        // persisted key) — so honor it instead of re-injecting the stale
        // cached copy, or the widget would never converge once the server
        // stops emitting provider groups.
        if object.keys.contains("providerGroups") {
            return data
        }
        object["providerGroups"] = manifest
        return try? JSONSerialization.data(withJSONObject: object, options: [])
    }

    /// Read the manifest from shared defaults.  Returns the parsed array of
    /// dictionaries, or nil if it isn't present / parseable.  Persisted by
    /// `CompanionQuotaModel.parseSnapshot` after each successful sync.
    private static func readPersistedManifest(defaults: UserDefaults) -> [[String: Any]]? {
        guard let blob = defaults.data(forKey: "providerGroups") else { return nil }
        return (try? JSONSerialization.jsonObject(with: blob, options: [])) as? [[String: Any]]
    }

    /// Read a genuinely reported timestamp, not the time we fetched or cached the file.
    /// Some producers report a clock ahead of the widget; ignore those records for the header.
    static func observedAt(in data: Data, now: Date) -> Date? {
        guard let envelope = try? JSONDecoder().decode(SnapshotEnvelope.self, from: data),
              let windows = envelope.windows else {
            return nil
        }
        let dates = windows.compactMap { window -> Date? in
            guard let occurredAt = window.occurredAt else { return nil }
            if let seconds = Double(occurredAt), seconds.isFinite {
                return Date(timeIntervalSince1970: seconds)
            }
            if let date = ISO8601DateFormatter().date(from: occurredAt) {
                return date
            }
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return fractional.date(from: occurredAt)
        }
        return dates.filter { $0 <= now }.max()
    }

    public static func readSnapshot(now: Date = Date()) -> (platforms: [WidgetPlatformItem], lastUpdated: Date?, isPlaceholder: Bool) {
        let defaults = UserDefaults(suiteName: appGroupId) ?? UserDefaults.standard
        let order = defaults.stringArray(forKey: "platformOrder") ?? []
        let manifest = readPersistedManifest(defaults: defaults)

        // 1. App Group container.  A successfully decoded snapshot (including
        // an explicit empty) is authoritative and must not resurrect stale rows
        // from lower stores.  Read or decode failures fall through.
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId) {
            let file = container.appendingPathComponent("quota-windows.json")
            if FileManager.default.fileExists(atPath: file.path) {
                if let data = try? Data(contentsOf: file) {
                    if let parsed = decodeSnapshot(data, platformOrder: order, now: now, manifest: manifest) {
                        let lastReported = observedAt(in: data, now: now)
                        switch AppGroupSnapshotReadPolicy.decision(
                            filePresent: true,
                            readSucceeded: true,
                            decodeSucceeded: true,
                            decodedExplicitlyEmpty: parsed.isEmpty
                        ) {
                        case .consultNextTier:
                            break
                        case .stopAuthoritativeEmpty:
                            return ([], lastReported, true)
                        case .stopAuthoritativeContent:
                            return (parsed, lastReported, false)
                        }
                    }
                }
            }
        }

        // 2. Sandbox Application Support
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let file = appSupport.appendingPathComponent("CodeCaps/quota-windows.json")
            if let data = try? Data(contentsOf: file) {
                let parsed = decodeSnapshot(data, platformOrder: order, now: now, manifest: manifest) ?? []
                if !parsed.isEmpty {
                    return (parsed, observedAt(in: data, now: now), false)
                }
            }
        }

        // 3. Sandbox Caches
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let file = caches.appendingPathComponent("quota-windows.json")
            if let data = try? Data(contentsOf: file) {
                let parsed = decodeSnapshot(data, platformOrder: order, now: now, manifest: manifest) ?? []
                if !parsed.isEmpty {
                    return (parsed, observedAt(in: data, now: now), false)
                }
            }
        }

        // 4. macOS Host Application Support (CodeCaps or Usage Monitor path)
        for subpath in ["CodeCaps/quota-windows.json", "Usage Monitor/quota-windows.json"] {
            let hostPath = ("~/Library/Application Support/\(subpath)" as NSString).expandingTildeInPath
            if let data = try? Data(contentsOf: URL(fileURLWithPath: hostPath)) {
                let parsed = decodeSnapshot(data, platformOrder: order, now: now, manifest: manifest) ?? []
                if !parsed.isEmpty {
                    return (parsed, observedAt(in: data, now: now), false)
                }
            }
        }

        // 5. Unconfigured / no data synced state (honest empty state, no fake numbers)
        return ([], nil, true)
    }

    /// Pulls a fresh snapshot only for iOS widget timelines and only when the
    /// app has configured an HTTPS endpoint.  Failure leaves the dated shared
    /// cache untouched so a transient network error never fabricates freshness.
    #if os(iOS)
    public static func refreshFromConfiguredEndpoint(
        now: Date = Date(),
        configuration: URLSessionConfiguration = .ephemeral
    ) async -> (platforms: [WidgetPlatformItem], lastUpdated: Date?, isPlaceholder: Bool) {
        let cached = readSnapshot(now: now)
        guard let defaults = UserDefaults(suiteName: appGroupId),
              let endpoint = defaults.string(forKey: "companionSyncEndpoint"),
              !endpoint.isEmpty,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId) else {
            return cached
        }
        let tokenStore = CompanionReadTokenStore(accessGroup: appGroupId)
        let tokenState = tokenStore.readForWidget(shared: defaults)
        if case .unavailable = tokenState { return cached }
        let readToken = tokenState.token ?? ""
        let manifest = readPersistedManifest(defaults: defaults)
        do {
            let data = try await WidgetSnapshotFetcher.fetch(
                endpoint: endpoint,
                bearerToken: readToken,
                configuration: configuration
            )
            guard let platforms = decodeSnapshot(data, platformOrder: defaults.stringArray(forKey: "platformOrder") ?? [], now: now, manifest: manifest) else {
                return cached
            }
            guard defaults.string(forKey: "companionSyncEndpoint") == endpoint,
                  tokenStore.readForWidget(shared: defaults) == tokenState else {
                return readSnapshot(now: now)
            }
            let file = container.appendingPathComponent("quota-windows.json")
            try data.write(to: file, options: .atomic)
            let lastReported = observedAt(in: data, now: now)
            if let lastReported {
                try? FileManager.default.setAttributes([.modificationDate: lastReported], ofItemAtPath: file.path)
            }
            return (platforms, lastReported, platforms.isEmpty)
        } catch {
            return cached
        }
    }
    #endif
}

/// Timeline construction shared by the configurable widget providers.
///
/// The provider itself lives with the intent, because an `AppIntentConfiguration`
/// needs an `AppIntentTimelineProvider`; only the refresh policy is common, so
/// that is all that lives here.
enum WidgetTimelineBuilder {

    /// `showing` narrows the entry to a configured plan; the refresh schedule
    /// still comes from the full snapshot, because a plan that is not on screen
    /// can still be the one that needs a timely reload.
    static func makeTimeline(
        _ snapshot: (platforms: [WidgetPlatformItem], lastUpdated: Date?, isPlaceholder: Bool),
        now: Date,
        showing: [WidgetPlatformItem]? = nil,
        configuration: SelectQuotaIntent? = nil
    ) -> Timeline<CodeCapsWidgetEntry> {
        let entry = CodeCapsWidgetEntry(
            date: now,
            platforms: showing ?? snapshot.platforms,
            lastUpdated: snapshot.lastUpdated,
            isPlaceholder: snapshot.isPlaceholder,
            configuration: configuration
        )
        var nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: now)
            ?? now.addingTimeInterval(900)
        let imminentResets = snapshot.platforms.compactMap(\.resetAt).filter { $0 > now && $0 < nextRefresh }
        if let earliestReset = imminentResets.min() {
            nextRefresh = earliestReset.addingTimeInterval(30)
        }
        return Timeline(entries: [entry], policy: .after(nextRefresh))
    }
}
