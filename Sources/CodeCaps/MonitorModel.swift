import Combine
import Foundation
import CryptoKit
import QuotaCore
import SwiftUI
#if canImport(WidgetKit)
import WidgetKit
#endif

enum DisplayMode: String, CaseIterable, Identifiable {
    case menuBar, dock, both
    var id: String { rawValue }
    var title: String {
        switch self {
        case .menuBar: return "Menu Bar"
        case .dock: return "Dock"
        case .both: return "Both"
        }
    }
}

/// How the status item's own mark is drawn, independent of the per-provider
/// Logo Style that governs the popover and sidebar.
///
/// The menu bar sits on a system surface the owner does not control, and the
/// status item is selected and tinted by macOS, so an owner often wants the
/// silhouette there even while the popover shows the brand colour.  That used
/// to mean editing each provider one at a time.
public enum MenuBarMarkStyle: String, CaseIterable, Identifiable {
    case followProvider
    case lightDark
    case colour

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .followProvider: return "Match Provider"
        case .lightDark: return "Light/Dark"
        case .colour: return "Colour"
        }
    }

    /// The style to actually draw with, given what the provider is set to.
    public func resolved(_ providerStyle: MarkStyle) -> MarkStyle {
        switch self {
        case .followProvider: return providerStyle
        case .lightDark: return .template
        case .colour: return .standard
        }
    }
}

public enum MenuBarStyle: String, CaseIterable, Identifiable {
    case symbolOnly = "symbolOnly"
    case symbolAndPercent = "symbolAndPercent"
    case percentOnly = "percentOnly"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .symbolOnly: return "Symbol Only"
        case .symbolAndPercent: return "Symbol & Percentage"
        case .percentOnly: return "Percentage Only"
        }
    }
}

public enum QuotaViewLayout: String, CaseIterable, Identifiable {
    case summary = "allAtOnce"
    case detailed = "detailed"
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .summary: return "Compact"
        case .detailed: return "Detailed"
        }
    }
}

/// Which appearance the app forces.  `system` follows the Mac's own setting.
enum AppAppearance: String, CaseIterable, Identifiable {
    case light, dark, system
    var id: String { rawValue }
    var title: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        case .system: return "System"
        }
    }
}

/// Which readings the Glance list shows.  One set at a time: the header's
/// two-box switch flips between them, and the choice survives a relaunch.
///
/// The raw values predate the "From Mac" / "From Fleet" names (owner ruling
/// 2026-09-30) and are what an existing install's defaults already hold, so
/// they stay as they are.
enum GlanceViewMode: String, CaseIterable, Identifiable {
    case fromMac = "thisMac"
    case fromFleet = "fleetReported"

    var id: String { rawValue }

    /// Title Case: the label on the switch itself, and what VoiceOver says.
    ///
    /// Owner wording, 2026-10-08: the second box was "From Fleet", which read
    /// as a *different* set of sources rather than everything.  It has always
    /// been the union — the Mac's own readings plus whatever the fleet
    /// reported — so it now says so.
    var title: String {
        switch self {
        case .fromMac: return "From Mac"
        case .fromFleet: return "All Sources"
        }
    }

    /// What the list becomes when this side is picked: the switch's tooltip,
    /// and the hint VoiceOver adds after the label.
    var detail: String {
        switch self {
        case .fromMac: return "Quotas this Mac reads from the AI tools signed in on it."
        case .fromFleet: return "Every source at once: this Mac's own quotas plus those your other machines report."
        }
    }
}

/// Whether a provider's windows were read on this Mac or pulled from the fleet.
enum QuotaOrigin: Equatable, Sendable {
    case local, fleet
}

/// Pulled windows that share one origin, before they are turned into rows.
struct FleetWindowGroup: Equatable {
    let id: String
    let title: String
    let windows: [QuotaWindow]
}

/// One reporting source's worth of fleet rows: everything the payload
/// attributes to one `source` or `sourceApp` (`FleetOrigin.identity`), which is
/// a machine only some of the time.
struct FleetGroup: Identifiable, Equatable {
    let id: String
    let title: String
    let windowCount: Int
    let rows: [DisplaySection]
}

struct MenuBarRotationEntry: Codable, Identifiable, Equatable {
    let id: String
    let label: String
}

enum MenuBarQuotaPace: Equatable {
    case neutral, usingSlowly, usingFast

    static func measured(remaining: Double, elapsed: Double?) -> Self {
        guard let elapsed, elapsed > 0, elapsed < 1 else { return .neutral }
        let delta = remaining - (1 - elapsed) * 100
        // Ignore rounding noise around exact pace.
        if delta > 1 { return .usingSlowly }
        if delta < -1 { return .usingFast }
        return .neutral
    }
}

@MainActor
final class MonitorModel: ObservableObject {
    @Published var glanceAttachedToMenuBar: Bool {
        didSet { defaults.set(glanceAttachedToMenuBar, forKey: "glanceAttachedToMenuBar") }
    }

    @Published var displayMode: DisplayMode {
        didSet { defaults.set(displayMode.rawValue, forKey: "displayMode") }
    }
    @Published var menuBarStyle: MenuBarStyle {
        didSet { defaults.set(menuBarStyle.rawValue, forKey: "menuBarStyle") }
    }
    @Published var menuBarMarkStyle: MenuBarMarkStyle {
        didSet {
            defaults.set(menuBarMarkStyle.rawValue, forKey: "menuBarMarkStyle")
            invalidateProviderMarkCaches()
        }
    }
    /// The accent colour.  Stored through `AccentChoice` so the swatch, the
    /// default and the `Theme` lookup all read the same value.
    @Published var accent: AccentChoice {
        didSet {
            AccentChoice.current = accent
            invalidateProviderMarkCaches()
        }
    }

    /// The accent as a drawable colour, resolved the same way `Theme.accent`
    /// resolves it.
    ///
    /// Surfaces that are already on screen when the owner picks a colour must
    /// read *this* rather than `Theme.accent`.  `Theme.accent` is a computed
    /// `UserDefaults` read: nothing observes it, so a SwiftUI body that is
    /// already displayed is never re-evaluated and keeps drawing the colour it
    /// resolved when it was built.  That is why the Glance popover — a separate
    /// window, usually already open when the swatch is clicked — kept its old
    /// accent on From Mac / From Fleet, the alarm bell and Dashboard.
    var accentColor: Color {
        // Reads `accent` on purpose.  SwiftUI registers the dependency during
        // body evaluation, so touching the `@Published` property here is what
        // makes an on-screen surface re-render when the owner picks a colour.
        // Reading `Theme.accent` instead would resolve the same colour but
        // register nothing, which is the bug this replaces.
        _ = accent
        return Theme.accent
    }
    @Published var highContrast: Bool {
        didSet { defaults.set(highContrast, forKey: "highContrast") }
    }
    /// Runaway-agent detection.  `AnomalyDetector` shipped in QuotaCore pure
    /// and tested but nothing called it; these are its two thresholds, exposed
    /// because "5x my average" is the wrong number for someone who writes long
    /// agents on purpose and the right one for someone who does not.
    @Published var anomalyBaselineMultiplier: Double {
        didSet {
            defaults.set(anomalyBaselineMultiplier, forKey: "anomalyBaselineMultiplier")
            refreshRunawayUsageState(recordSamples: false)
        }
    }
    @Published var anomalyPeakMultiplier: Double {
        didSet {
            defaults.set(anomalyPeakMultiplier, forKey: "anomalyPeakMultiplier")
            refreshRunawayUsageState(recordSamples: false)
        }
    }
    @Published var burnRateAlertsEnabled: Bool {
        didSet {
            defaults.set(burnRateAlertsEnabled, forKey: "burnRateAlertsEnabled")
            for kind: UsageAlertKind in [.anomaly, .runaway] {
                var option = alarmManager.preferences[kind]
                option.enabled = burnRateAlertsEnabled
                alarmManager.preferences[kind] = option
            }
            refreshRunawayUsageState(recordSamples: false)
        }
    }
    @Published private(set) var activeRunawayAnomalies: [AnomalyDetector.Anomaly] = []
    private var detectedUsageAnomalies: [AnomalyDetector.Anomaly] = []
    private var anomalyOccurrences: [String: Date] = [:]
    private var anomalyOccurrencePayloads: [String: LocalQuotaSnapshot.AlertPayload] = [:]
    private var anomalyLocalEligibility: [String: Bool] = [:]
    private struct ExhaustionObservationState: Codable {
        var observedAt: Date
        var alert: LocalQuotaSnapshot.AlertPayload?
    }
    private var exhaustionObservationState: [String: ExhaustionObservationState] = [:]
    private static let anomalyOccurrencesKey = "usageAlertAnomalyOccurrences"
    private static let anomalyPayloadsKey = "usageAlertAnomalyPayloads"
    private static let exhaustionObservationKey = "usageAlertExhaustionObservations"

    // MARK: - Running-out warnings

    /// Whether to warn at all when a quota window is projected to run out before
    /// its next reset.  Owner 2026-10-10: "Can we please have a warning alert
    /// pop up … to tell users that they are at high risk of hitting limit for X
    /// platform within the next ~X minutes?"
    @Published var exhaustionAlertsEnabled: Bool {
        didSet {
            defaults.set(exhaustionAlertsEnabled, forKey: "exhaustionAlertsEnabled")
            if exhaustionAlertsEnabled && exhaustionPushEnabled {
                Task { await alarmManager.requestNotificationPermission() }
            }
            if !exhaustionAlertsEnabled {
                // Drop any pending warning state so re-enabling does not fire
                // for a window that was already at risk when it was switched off.
                exhaustionWarnings = [:]
                exhaustionNotifiedAt = [:]
            }
        }
    }

    /// A real popup window naming the platform and its headroom.  The owner
    /// asked for "literal pop up window option and push notification option" as
    /// two separately choosable things, so they are two switches rather than
    /// one.
    @Published var exhaustionPopupEnabled: Bool {
        didSet { defaults.set(exhaustionPopupEnabled, forKey: "exhaustionPopupEnabled") }
    }

    /// A macOS notification: quieter than a window, still says which platform.
    @Published var exhaustionPushEnabled: Bool {
        didSet {
            defaults.set(exhaustionPushEnabled, forKey: "exhaustionPushEnabled")
            if exhaustionAlertsEnabled && exhaustionPushEnabled {
                Task { await alarmManager.requestNotificationPermission() }
            }
        }
    }

    /// How far ahead to warn, in minutes.  The owner said "about 5-15min" and
    /// accepted that it cannot be exact; a shorter horizon is noisier and a
    /// longer one arrives too late to wind work up.
    @Published var exhaustionWarningMinutes: Double {
        didSet { defaults.set(exhaustionWarningMinutes, forKey: "exhaustionWarningMinutes") }
    }

    /// The current forecast per window, keyed `providerKey|windowId`, and when
    /// each was last announced so a window cannot re-announce every refresh.
    @Published private(set) var exhaustionWarnings: [String: QuotaExhaustionForecast] = [:]

    /// The forecast for one window, for the row that draws it.
    public func exhaustionForecast(providerKey: String, windowId: String) -> QuotaExhaustionForecast? {
        exhaustionWarnings["\(providerKey)|\(windowId)"]
    }

    /// Whether a whole platform should be drawn as at risk: any one of its
    /// windows heading for the cap is enough, which is what the owner asked
    /// for — the whole row dims, not just one meter.
    public func platformIsAtRisk(_ providerKey: String) -> Bool {
        guard exhaustionAlertsEnabled else { return false }
        return exhaustionWarnings.contains { key, forecast in
            key.hasPrefix("\(providerKey)|") && forecast.warrantsWarning
        }
    }
    @Published private(set) var exhaustionNotifiedAt: [String: TimeInterval] = [:]

    /// How long one window stays quiet after it has announced, in seconds.
    /// A window being drained over an hour would otherwise announce every
    /// refresh and become exactly the alert the owner learns to dismiss.
    static let exhaustionCooldown: TimeInterval = 30 * 60

    /// Whether any delivery method is actually selected: turning the master
    /// switch on with both channels off would look armed and do nothing.
    var exhaustionDeliveryEnabled: Bool { exhaustionPopupEnabled || exhaustionPushEnabled }

    /// What the popup window shows, set when a warning fires.  Non-nil while
    /// the window is up; dismissed by the owner or by a newer warning.
    struct ExhaustionPopup: Equatable, Identifiable {
        let id = UUID()
        /// The window key this warning came from, so dismissing it can stamp
        /// the right cooldown entry rather than guessing.
        let windowKey: String
        let platformLabel: String
        let headroom: String
        let shownAt: Date
    }
    @Published var exhaustionPopup: ExhaustionPopup?

    /// Close the warning window.  Clears the popup so it does not reappear for
    /// a warning already shown, and stamps it as announced so the next read
    /// inside the cooldown stays quiet rather than popping the window back up.
    func dismissExhaustionPopup() {
        if let popup = exhaustionPopup {
            exhaustionNotifiedAt[popup.windowKey] = now.timeIntervalSince1970
        }
        exhaustionPopup = nil
    }
    /// Windows whose baseline is currently invalid because the plan/quota size
    /// changed (automatic discontinuity detection) or the owner noted a change
    /// in the Dashboard text.  The runaway detector stands down for these; the UI
    /// shows the informational plan-change state instead of an alert.
    @Published private(set) var activePlanChanges: [AnomalyDetector.PlanChange] = []
    @Published var dismissedPlanChangeIds: Set<String> {
        didSet {
            defaults.set(Array(dismissedPlanChangeIds), forKey: "dismissedPlanChangeIds")
        }
    }

    var visiblePlanChanges: [AnomalyDetector.PlanChange] {
        activePlanChanges.filter { !dismissedPlanChangeIds.contains($0.planChangeId) }
    }

    func dismissPlanChange(_ id: String) {
        dismissedPlanChangeIds.insert(id)
    }
    @Published public private(set) var runawayAlertHistory: [RunawayAlertRecord] = []

    // MARK: - Muse Plugin

    /// Latest Muse session-store reading, for the Plugins section.
    @Published private(set) var museCodeReport: MuseCodeSessionReport?
    @Published private(set) var museCodeIssue: String?
    /// The alerts the current reading produces.  Both stay visible on the
    /// plugin page whether or not their delivery is inside a cooldown.
    @Published private(set) var museCodeBurnAlert: MuseCodeBurnMonitor.BurnAlert?
    /// The most recent standard-session event the detector fired.  Unlike
    /// the burn alert this is an event, not a state: it stays on the page
    /// (with its observed time in the body) until a newer event replaces it.
    @Published private(set) var museCodeStandardSessionAlert: MuseCodeStandardSessionEvent?
    @Published private(set) var museCodeBridgeStatus: String?
    /// Token threshold for the burn alert in the trailing 90-minute window.
    /// A per-user tunable, so it stays in UserDefaults like the burn-rate
    /// multipliers (see INFISICAL.md), never in Infisical.
    @Published var museCodeBurnThresholdTokens: Int {
        didSet {
            defaults.set(museCodeBurnThresholdTokens, forKey: "museCodeBurnThresholdTokens")
            if let museCodeReport { evaluateMuseCodeAlerts(report: museCodeReport) }
        }
    }
    /// Ships on: the warning is the feature the plugin exists for.  Either
    /// alert kind can still be turned off on its own in Alerts & Alarms.
    @Published var museCodeBurnAlertsEnabled: Bool {
        didSet {
            defaults.set(museCodeBurnAlertsEnabled, forKey: "museCodeBurnAlertsEnabled")
            if museCodeBurnAlertsEnabled {
                Task { await alarmManager.requestNotificationPermission() }
                if let museCodeReport { evaluateMuseCodeAlerts(report: museCodeReport) }
            } else {
                museCodeBurnAlert = nil
                museCodeStandardSessionAlert = nil
            }
        }
    }
    /// Whether the plugin also posts its session token events to Usage
    /// Monitor through the sync endpoint.  Off by default: the local monitor
    /// is the feature; the bridge is provenance for the server.
    @Published var museCodeUsageBridgeEnabled: Bool {
        didSet {
            defaults.set(museCodeUsageBridgeEnabled, forKey: "museCodeUsageBridgeEnabled")
            guard oldValue != museCodeUsageBridgeEnabled else { return }
            museCodeBridgeGeneration &+= 1
            if museCodeUsageBridgeEnabled, let museCodeReport {
                enqueueMuseCodeBridge(report: museCodeReport)
            } else {
                museCodePendingBridgeReport = nil
                museCodeBridgeStatus = "Bridge off."
            }
        }
    }
    @Published private(set) var museCodeHasSavedIngestToken: Bool
    @Published private(set) var museCodeIngestTokenStatus: String?
    @Published private(set) var museCodeIngestTokenBusy = false

    public var resetAlertHistory: [ResetAlertRecord] {
        alarmManager.alertHistory
    }
    @Published var menuBarQuotaSelection: String {
        didSet {
            defaults.set(menuBarQuotaSelection, forKey: "menuBarQuotaSelection")
            if oldValue != menuBarQuotaSelection { restartMenuBarRotation() }
        }
    }
    @Published var menuBarPaceFont: Bool {
        didSet { defaults.set(menuBarPaceFont, forKey: "menuBarPaceFont") }
    }
    static let menuBarRotationPreset = "rotate_selected"
    static let menuBarRotationRange = 2...120
    @Published var menuBarRotationInterval: Int {
        didSet {
            defaults.set(menuBarRotationInterval, forKey: "menuBarRotationInterval")
            if oldValue != menuBarRotationInterval { restartMenuBarRotation() }
        }
    }
    @Published private(set) var menuBarRotationEntries: [MenuBarRotationEntry] {
        didSet {
            defaults.set(try? JSONEncoder().encode(menuBarRotationEntries), forKey: "menuBarRotationEntries")
            restartMenuBarRotation()
        }
    }
    @Published private var menuBarRotationIndex = 0
    private var menuBarRotationTimer: Timer?

    @Published var viewLayout: QuotaViewLayout {
        didSet { defaults.set(viewLayout.rawValue, forKey: "quotaViewLayout") }
    }
    @Published var platformOrder: [String] {
        didSet {
            defaults.set(platformOrder, forKey: "platformOrder")
            sectionsCache = nil
        }
    }
    @Published var platformCustomInfo: [String: PlatformCustomInfo] {
        didSet {
            if let data = try? JSONEncoder().encode(platformCustomInfo) {
                defaults.set(data, forKey: "platformCustomInfo")
            }
        }
    }
    /// Per-provider mark style.  Defaults to `template` so the menu bar still
    /// reads on Light and Dark surfaces; `standard` keeps the brand colors,
    /// `custom` resolves to a user-supplied file.  Persisted as a JSON map so
    /// new providers land on the default without an explicit row.
    @Published var markStyles: [String: MarkStyle] {
        didSet {
            if let data = try? JSONEncoder().encode(markStyles) {
                defaults.set(data, forKey: "markStyles")
            }
        }
    }
    /// Resolved absolute paths for any `custom` mark — written by Settings
    /// after a file picker returns.  Stored separately so a missing file (the
    /// owner deleted it from disk) can be reported as such, and so we can
    /// render the path in the Settings UI without re-scanning the directory.
    @Published var customMarkPaths: [String: String] {
        didSet { defaults.set(customMarkPaths, forKey: "customMarkPaths") }
    }
    /// Presentation mode for a custom mark: `.color` keeps original colors,
    /// `.template` renders as adaptive light/dark silhouette.
    @Published var customMarkModes: [String: CustomMarkMode] {
        didSet {
            if let data = try? JSONEncoder().encode(customMarkModes) {
                defaults.set(data, forKey: "customMarkModes")
            }
        }
    }
    /// Optional Dark mode variant paths for custom marks.
    @Published var customMarkDarkPaths: [String: String] {
        didSet { defaults.set(customMarkDarkPaths, forKey: "customMarkDarkPaths") }
    }
    private var sharedChartDonors = BurnRateMonitor.SharedChartDonors()

    @Published private(set) var response = QuotaResponse(generatedAt: "") {
        didSet { sectionsCache = nil }
    }
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastChecked: Date?
    @Published private(set) var issues: [String: String] = [:]
    /// Provider keys whose saved login is on this Mac but unreadable until the
    /// owner allows this build once.  Drives the Allow Access To Claude Code
    /// button and the Open Dashboard affordance beside the issue text.
    @Published private(set) var consentNeeded: Set<String> = []
    @Published private(set) var serverError: String?
    @Published private(set) var handoffError: String?
    @Published private(set) var widgetSharingError: String?
    /// Serial chain of background snapshot writes.  Encoding and writing the
    /// handoff and widget files for a large fleet pull used to run on the main
    /// actor and hang the UI (BOTFLEET-5B); each write now runs off-main, in
    /// order, after the one before it.
    private var snapshotWriteChain: Task<Void, Never>?
    private(set) var snapshotWritesClosedForTermination = false
    @Published private(set) var now = Date() {
        didSet { sectionsCache = nil }
    }

    // Local & Remote Reading
    @Published private(set) var localEnabled: Bool
    @Published private(set) var providerChecksEnabled: Bool
    @Published private(set) var sessionFileChecksEnabled: Bool
    @Published var providerCheckCadence: SourceRefreshCadence {
        didSet {
            defaults.set(providerCheckCadence.rawValue, forKey: SourceRefreshPreference.providerMinutes)
            scheduleSourceTimers()
        }
    }
    @Published var sessionFileCadence: SourceRefreshCadence {
        didSet {
            defaults.set(sessionFileCadence.rawValue, forKey: SourceRefreshPreference.sessionMinutes)
            scheduleSourceTimers()
        }
    }
    @Published private(set) var serverEnabled: Bool
    @Published private(set) var endpoint: String
    @Published private(set) var hasSavedToken: Bool
    /// Whether this build can actually read the saved Read Token.  A rebuild
    /// under a different code identity leaves the item on disk and unreadable,
    /// and the owner needs to be told that in words rather than left with a
    /// pull that quietly fails.
    @Published private(set) var readTokenState: SavedTokenState = .none

    // Remote Sync / Push Sharing
    @Published private(set) var syncEnabled: Bool
    @Published private(set) var syncEndpoint: String
    @Published private(set) var syncFormat: QuotaSyncFormat
    @Published private(set) var hasSavedSyncToken: Bool
    /// The same, for the Push Token.
    @Published private(set) var syncTokenState: SavedTokenState = .none
    @Published private(set) var lastSyncTime: Date?
    @Published private(set) var lastSyncStatus: String?
    /// The last push failure, kept separately from `lastSyncStatus` so Settings
    /// can show it under the group that owns it.
    @Published private(set) var lastSyncError: String?
    @Published private(set) var isSyncing = false
    @Published private(set) var lastPullTime: Date?

    /// Whether the push feed the iPhone and widgets read has gone quiet.
    ///
    /// Sharing on but no successful push within the shared freshness window
    /// means every downstream surface is aging out.  Surfaced in the Glance
    /// footer rather than only in Settings text: the push died silently once
    /// (a failed token read stays failed until re-authorization) and the
    /// owner saw accurate local numbers for a day while the phone starved
    /// (owner, Nov-15-2026: phone frozen at the night's snapshot).
    var isShareFeedStale: Bool {
        guard syncEnabled else { return false }
        // The newest successful push is what downstream surfaces age on: a
        // transient error right after a fresh success must not flag the chip
        // (Kody review, PR #528), but sharing with nothing pushed yet must.
        guard let lastSyncTime else { return true }
        return Date().timeIntervalSince(lastSyncTime) >= QuotaFreshnessRule.staleAfter
    }

    /// The footer chip's help text: what is wrong and where to fix it.
    var shareFeedStaleHelp: String {
        let last = lastSyncTime.map { $0.formatted(date: .omitted, time: .shortened) } ?? "never"
        if let error = lastSyncError {
            let state = isShareFeedStale ? "stale" : "sync error"
            return "iPhone feed \(state), last push \(last)." + sentenceGap + error
                + sentenceGap + "Click for Sync settings."
        }
        return "iPhone feed stale, last push \(last)." + sentenceGap + "Click for Sync settings."
    }

    // Presentation
    @Published var appearance: AppAppearance {
        didSet { defaults.set(appearance.rawValue, forKey: "appearance") }
    }
    /// From Mac or From Fleet, remembered across launches.
    @Published var glanceView: GlanceViewMode {
        didSet { defaults.set(glanceView.rawValue, forKey: "glanceView") }
    }

    // PiP Floating HUD Widget
    @Published var isPipEnabled: Bool {
        didSet {
            defaults.set(isPipEnabled, forKey: "isPipEnabled")
            if oldValue && !isPipEnabled && pipOpenWhenLow {
                PipLowQuota.noteUserClosedPip(session: &pipLowQuotaSession)
            }
            if presentsPipWindows { PipWidgetController.shared.update(model: self) }
        }
    }
    @Published var pipPinnedRowIds: Set<String> {
        didSet {
            defaults.set(Array(pipPinnedRowIds), forKey: "pipPinnedRowIds")
            if presentsPipWindows { PipWidgetController.shared.update(model: self) }
        }
    }
    @Published var pipRowOrder: [String] {
        didSet {
            defaults.set(pipRowOrder, forKey: "pipRowOrder")
            if presentsPipWindows { PipWidgetController.shared.update(model: self) }
        }
    }
    /// Rows temporarily added because a quota crossed the low threshold.
    @Published var pipAutoAddedRowIds: Set<String> {
        didSet {
            defaults.set(Array(pipAutoAddedRowIds), forKey: "pipAutoAddedRowIds")
            if presentsPipWindows { PipWidgetController.shared.update(model: self) }
        }
    }
    @Published var pipOpenWhenLow: Bool {
        didSet {
            defaults.set(pipOpenWhenLow, forKey: "pipOpenWhenLow")
            if !pipOpenWhenLow {
                pipLowQuotaSession = PipLowQuotaSession()
                pipAutoAddedRowIds = []
            } else {
                evaluatePipLowQuota()
            }
        }
    }
    @Published var pipLowThresholdPercent: Int {
        didSet {
            let clamped = PipLowQuota.thresholdChoices.contains(pipLowThresholdPercent)
                ? pipLowThresholdPercent
                : PipLowQuota.defaultThreshold
            if clamped != pipLowThresholdPercent { pipLowThresholdPercent = clamped; return }
            defaults.set(pipLowThresholdPercent, forKey: "pipLowThresholdPercent")
            evaluatePipLowQuota()
        }
    }
    var pipLowQuotaSession = PipLowQuotaSession()

    // Dynamic Pacing Highlights
    @Published var pacingColorHighlights: Bool {
        didSet { defaults.set(pacingColorHighlights, forKey: "pacingColorHighlights") }
    }

    /// Where each provider's windows came from on the last refresh.
    @Published private(set) var originByProvider: [String: QuotaOrigin] = [:]

    /// Per-provider source ranking.  Each value is the ordered list of source
    /// IDs the owner wants to consider for that providerKey, highest priority
    /// first.  A source that has never been seen stays out of the list until
    /// it has produced at least one window.  Persisted as a JSON map so new
    /// providers land on the default (insertion order = observed order).
    @Published var sourceRank: [String: [String]] {
        didSet {
            if let data = try? JSONEncoder().encode(sourceRank) {
                defaults.set(data, forKey: "sourceRank")
            }
        }
    }
    /// Source IDs the owner has turned off, across every provider.  Disabled
    /// windows are dropped from `freshWindows`, the menu bar, the Console
    /// cards, and the Glance popover — they are still observed, so an owner
    /// who re-enables a source gets its windows back on the next refresh
    /// without re-pairing.
    @Published var disabledSources: Set<String> {
        didSet { defaults.set(Array(disabledSources), forKey: "disabledSources") }
    }
    /// Platform (canonical provider) keys the owner has hidden from the
    /// dashboard.  Hidden platforms are dropped from `freshWindows` and
    /// `displaySections` — the menu bar, the Glance popover, and the Console
    /// cards — but they are still observed, so re-enabling one restores its
    /// rows on the next refresh without re-pairing.
    @Published var hiddenProviderKeys: Set<String> {
        didSet { defaults.set(Array(hiddenProviderKeys), forKey: "hiddenProviderKeys") }
    }
    @Published private(set) var optionalQuotaReaderPreferences: QuotaReaderPreferences

    public let alarmManager: ResetAlarmManager
    let autoStartNudges: AutoStartNudgeController
    let smsAlerts: SMSAlertController
    let zAIQuotaSetup: ZAIQuotaSetupController

    /// App-level alert fan-out.  Producers emit `CodeCapsAlertEvent`s here
    /// and registered channels deliver them; today the only channel is the
    /// local alert surface, and a future channel registers here once rather
    /// than inside any producer.
    lazy var alertDispatcher: CodeCapsAlertDispatcher = {
        let dispatcher = CodeCapsAlertDispatcher()
        dispatcher.register(LocalAlertChannel(manager: alarmManager))
        return dispatcher
    }()

    private let presentsPipWindows: Bool
    private let defaults: UserDefaults
    private let burnRateHistoryURL: URL
    private var fleetChartHistoryURL: URL {
        burnRateHistoryURL.deletingLastPathComponent().appendingPathComponent("fleet-quota-chart-samples.jsonl")
    }
    /// Memoized historySamples(): the burn-rate file is parsed once per
    /// on-disk change instead of once per view construction (UsageHistoryView
    /// init runs on every SwiftUI body evaluation).  Keyed on the file's
    /// modification date + size; appends and trims both change those.
    private var historySamplesCache: (modification: Date?, size: Int, samples: [AnomalyDetector.Sample])?
    private var lastRunawayAlertAt: [String: Double] = [:]
    private var hasCurrentLocalRead = false
    var localResultForTesting: LocalQuotaResult?
    var localReadForTesting: (@MainActor () async -> LocalQuotaResult?)?
    var sessionFileReadForTesting: (@MainActor () async -> LocalQuotaResult)?
    var sessionAccountIDForTesting: (@MainActor () async -> String?)?
    var handoffWriteForTesting: (([QuotaWindow]) -> Void)?
    var widgetWriteForTesting: (([QuotaWindow]) -> Void)?
    var serverFetchForTesting: (@MainActor () async throws -> QuotaResponse)?
    /// Replaces `Date()` for one refresh so a test can age a stored fleet
    /// window across the dead-copy boundary without waiting out the clock.
    var nowForTesting: (@MainActor () -> Date)?
    var syncTokenReadForTesting: (@MainActor () async -> String?)?
    var readTokenReadForTesting: (@MainActor () async -> String?)?
    var settingsWriteForTesting: (@MainActor (String, String) async throws -> Void)?
    var pushForTesting: (@MainActor ([QuotaWindow], URL, String?, QuotaSyncFormat) async throws -> QuotaPublishResult)?
    var runawayNotificationForTesting: ((BurnRateNotification) -> Void)?
    var museCodeReadForTesting: (@MainActor () async -> MuseCodeSessionResult?)?
    var museCodePublishForTesting: (@MainActor ([[String: Any]], URL, String?) async throws -> MuseCodeIngestSummary)?
    var museCodeTokenReadForTesting: (@MainActor () async -> String?)?
    var museCodeTokenSaveForTesting: (@MainActor (String) async throws -> Void)?
    var museCodeTokenDeleteForTesting: (@MainActor () async throws -> Void)?
    var museCodeTokenReauthorizeForTesting: (@MainActor () async -> String?)?
    var museCodeAlertSynchronizeForTesting: (@MainActor (String) -> Bool)?
    private var museCodeBridgeGeneration: UInt64 = 0
    private var museCodeBridgeTask: Task<Void, Never>?
    private var museCodePendingBridgeReport: MuseCodeSessionReport?
    var museCodeBridgeTaskForTesting: Task<Void, Never>? { museCodeBridgeTask }
    private var lastMuseCodeBurnAlertAt: Double = 0
    /// The standard-session detector's tracked state, persisted across
    /// launches with the same JSON-in-UserDefaults pattern as the bridge
    /// baselines, so a session already reported does not refire after a
    /// restart.  An earlier build persisted a
    /// `museCodeContributorBelow100Active` bool for the share-based edge
    /// trigger; that key is abandoned unread.
    private var museCodeStandardSessionDetector = MuseCodeStandardSessionDetector()
    private static let museCodeDetectorKey = "museCodeStandardSessionDetector"
    private var museCodeRequest: Task<Void, Never>?
    private var museCodeReadGeneration: UInt64 = 0
    private let museCodePoster = MuseCodeSessionPoster()
    var exhaustionNotificationForTesting: ((String, String) -> Void)?
    var exhaustionHistoryURLForTesting: URL?
    var skipsSnapshotIOForTesting = false
    private var localWindows: [QuotaWindow] = []
    var detectedPlanWindows: [QuotaWindow] { localWindows }
    private var providerResult: LocalQuotaResult?
    private var sessionFileResult: LocalQuotaResult?
    private var currentCodexAccountID: String?
    private let sessionFileReader = CodexSessionQuotaReader()
    private var serverWindows: [QuotaWindow] = []
    var serverWindowsForTesting: [QuotaWindow] { serverWindows }
    @Published private(set) var fleetWindowGroups: [FleetWindowGroup] = []
    private var refreshTimer: Timer?
    private var sessionFileTimer: Timer?
    private var hasStarted = false
    private var clockTimer: Timer?
    private var planMetadataExportTask: Task<Void, Never>?
    var planMetadataExportTaskForTesting: Task<Void, Never>? { planMetadataExportTask }
    private var request: Task<Void, Never>?
    private var sessionFileRequest: Task<Void, Never>?
    var sessionFileTaskForTesting: Task<Void, Never>? { sessionFileRequest }
    private var sessionFileRevision = 0
    var refreshTaskForTesting: Task<Void, Never>? { request }
    private var revision = 0
    private var pushRevision = 0
    private var pushTask: Task<PushOutcome, Never>?
    private let publisher = QuotaPublisher()
    private let usageAlertPublisher = UsageAlertPublisher()
    @Published var remoteAlertRelayEnabled: Bool {
        didSet { defaults.set(remoteAlertRelayEnabled, forKey: "remoteAlertRelayEnabled") }
    }
    @Published private(set) var remoteAlertRelayError: String?
    /// Re-publishes the alarm manager's changes, so a view that observes this
    /// model redraws when All or a provider's bell flips.
    private var alarmChanges: AnyCancellable?
    private var autoStartChanges: AnyCancellable?
    private var smsChanges: AnyCancellable?
    private var zAIQuotaChanges: AnyCancellable?
    /// Re-checks the saved-token states when `TokenStore` gains a token nobody
    /// was waiting for, so the Re-Authorize button clears without a refresh.
    private var tokenChanges: AnyCancellable?
    /// Redraws rows when the background custom-mark index finishes.  The rows
    /// themselves only read that index.
    private var markCatalogChanges: AnyCancellable?

    private enum PushOutcome {
        case success(QuotaPublishResult)
        case failure(String)
        case noPublishableWindows
        case cancelled
    }

    init(defaults: UserDefaults = .standard, burnRateHistoryURL: URL? = nil, presentsPipWindows: Bool = true) {
        self.presentsPipWindows = presentsPipWindows
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.anomalyOccurrencesKey),
           let saved = try? JSONDecoder().decode([String: Date].self, from: data) {
            self.anomalyOccurrences = saved
        }
        if let data = defaults.data(forKey: Self.anomalyPayloadsKey),
           let saved = try? JSONDecoder().decode([String: LocalQuotaSnapshot.AlertPayload].self, from: data) {
            self.anomalyOccurrencePayloads = saved
        }
        self.anomalyLocalEligibility = defaults.dictionary(forKey: "anomalyLocalEligibility") as? [String: Bool] ?? [:]
        if let data = defaults.data(forKey: Self.exhaustionObservationKey),
           let saved = try? JSONDecoder().decode([String: ExhaustionObservationState].self, from: data) {
            self.exhaustionObservationState = saved
            self.activeExhaustionAlerts = saved.compactMapValues(\.alert)
        }
        self.burnRateHistoryURL = burnRateHistoryURL ?? BurnRateMonitor.historyURL
        self.lastRunawayAlertAt = defaults.dictionary(forKey: "runawayAlertLastSent") as? [String: Double] ?? [:]
        glanceAttachedToMenuBar = defaults.object(forKey: "glanceAttachedToMenuBar") as? Bool ?? true
        displayMode = DisplayMode(rawValue: defaults.string(forKey: "displayMode") ?? "") ?? .both
        menuBarStyle = MenuBarStyle(rawValue: defaults.string(forKey: "menuBarStyle") ?? "") ?? .symbolAndPercent
        menuBarMarkStyle = MenuBarMarkStyle(rawValue: defaults.string(forKey: "menuBarMarkStyle") ?? "")
            ?? .followProvider
        accent = AccentChoice.current
        highContrast = defaults.bool(forKey: "highContrast")
        burnRateAlertsEnabled = defaults.object(forKey: "burnRateAlertsEnabled") as? Bool ?? false
        // The running-out warnings default ON, because the whole point is to
        // catch a quota before it strands a run of work.  Popup is the default
        // channel because the owner asked for a window first; push is on too so
        // it is useful without a second trip to the Dashboard, and either can be
        // switched off independently.
        exhaustionAlertsEnabled = defaults.object(forKey: "exhaustionAlertsEnabled") as? Bool ?? true
        exhaustionPopupEnabled = defaults.object(forKey: "exhaustionPopupEnabled") as? Bool ?? true
        exhaustionPushEnabled = defaults.object(forKey: "exhaustionPushEnabled") as? Bool ?? true
        exhaustionWarningMinutes = defaults.object(forKey: "exhaustionWarningMinutes") as? Double
            ?? (QuotaExhaustionForecast.warningHorizon / 60)
        anomalyBaselineMultiplier = defaults.object(forKey: "anomalyBaselineMultiplier") as? Double
            ?? BurnRateMonitor.recommendedBaselineMultiplier
        anomalyPeakMultiplier = defaults.object(forKey: "anomalyPeakMultiplier") as? Double
            ?? BurnRateMonitor.recommendedPeakMultiplier
        menuBarQuotaSelection = defaults.string(forKey: "menuBarQuotaSelection") ?? "smart_pair"
        menuBarPaceFont = defaults.bool(forKey: "menuBarPaceFont")
        let storedRotationInterval = defaults.integer(forKey: "menuBarRotationInterval")
        menuBarRotationInterval = Self.menuBarRotationRange.contains(storedRotationInterval) ? storedRotationInterval : 10
        menuBarRotationEntries = defaults.data(forKey: "menuBarRotationEntries")
            .flatMap { try? JSONDecoder().decode([MenuBarRotationEntry].self, from: $0) } ?? []
        if let alertData = defaults.data(forKey: "runawayAlertHistory"),
           let history = try? JSONDecoder().decode([RunawayAlertRecord].self, from: alertData) {
            runawayAlertHistory = history
        } else {
            runawayAlertHistory = []
        }
        viewLayout = QuotaViewLayout(rawValue: defaults.string(forKey: "quotaViewLayout") ?? "") ?? .summary
        platformOrder = defaults.stringArray(forKey: "platformOrder") ?? []
        dismissedPlanChangeIds = Set(defaults.stringArray(forKey: "dismissedPlanChangeIds") ?? [])
        if let customData = defaults.data(forKey: "platformCustomInfo"),
           let decoded = try? JSONDecoder().decode([String: PlatformCustomInfo].self, from: customData) {
            platformCustomInfo = decoded
        } else {
            platformCustomInfo = [:]
        }
        if let styleData = defaults.data(forKey: "markStyles"),
           let decoded = try? JSONDecoder().decode([String: MarkStyle].self, from: styleData) {
            markStyles = decoded
        } else {
            markStyles = [:]
        }
        customMarkPaths = (defaults.dictionary(forKey: "customMarkPaths") as? [String: String]) ?? [:]
        if let modeData = defaults.data(forKey: "customMarkModes"),
           let decoded = try? JSONDecoder().decode([String: CustomMarkMode].self, from: modeData) {
            customMarkModes = decoded
        } else {
            customMarkModes = [:]
        }
        customMarkDarkPaths = (defaults.dictionary(forKey: "customMarkDarkPaths") as? [String: String]) ?? [:]
        if let rankData = defaults.data(forKey: "sourceRank"),
           let decoded = try? JSONDecoder().decode([String: [String]].self, from: rankData) {
            sourceRank = decoded
        } else {
            sourceRank = [:]
        }
        disabledSources = Set((defaults.stringArray(forKey: "disabledSources") ?? []))
        // Normalize on load, matching setProviderVisible:  values written by an
        // older format or by hand must not resurrect a hidden platform, and a
        // blank entry must not defeat the isEmpty fast path.
        hiddenProviderKeys = Set((defaults.stringArray(forKey: "hiddenProviderKeys") ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty })
        optionalQuotaReaderPreferences = QuotaReaderPreferences.load(from: defaults)
        localEnabled = defaults.object(forKey: "localEnabled") as? Bool ?? true
        glanceLogosFollowAccent = defaults.bool(forKey: "glanceLogosFollowAccent")
        pipBackground = PipBackground(rawValue: defaults.string(forKey: "pipBackground") ?? "") ?? .black
        pipLogoStyle = PipLogoStyle(rawValue: defaults.string(forKey: "pipLogoStyle") ?? "") ?? .automatic
        pipShowProviderNames = defaults.bool(forKey: "pipShowProviderNames")
        providerChecksEnabled = SourceRefreshPreference.enabled(SourceRefreshPreference.providerEnabled, defaults: defaults)
        sessionFileChecksEnabled = SourceRefreshPreference.enabled(SourceRefreshPreference.sessionEnabled, defaults: defaults)
        providerCheckCadence = SourceRefreshPreference.cadence(SourceRefreshPreference.providerMinutes,
                                                               fallback: .five, defaults: defaults)
        sessionFileCadence = SourceRefreshPreference.cadence(SourceRefreshPreference.sessionMinutes,
                                                              fallback: .one, defaults: defaults)
        serverEnabled = defaults.bool(forKey: "serverEnabled")
        hasSavedToken = defaults.bool(forKey: "hasSavedToken")
        syncEnabled = defaults.bool(forKey: "syncEnabled")
        hasSavedSyncToken = defaults.bool(forKey: "hasSavedSyncToken")

        endpoint = defaults.string(forKey: "endpoint") ?? ""
        syncEndpoint = defaults.string(forKey: "syncEndpoint") ?? ""
        syncFormat = QuotaSyncFormat(rawValue: defaults.string(forKey: "syncFormat") ?? "") ?? .usageMonitorV2
        remoteAlertRelayEnabled = defaults.bool(forKey: "remoteAlertRelayEnabled")
        museCodeBurnThresholdTokens = defaults.object(forKey: "museCodeBurnThresholdTokens") as? Int
            ?? MuseCodeBurnMonitor.defaultThresholdTokens
        museCodeBurnAlertsEnabled = defaults.object(forKey: "museCodeBurnAlertsEnabled") as? Bool ?? true
        museCodeUsageBridgeEnabled = defaults.bool(forKey: "museCodeUsageBridgeEnabled")
        museCodeHasSavedIngestToken = defaults.bool(forKey: "museCodeHasSavedIngestToken")
        lastMuseCodeBurnAlertAt = defaults.double(forKey: "museCodeBurnLastSent")
        if let data = defaults.data(forKey: Self.museCodeDetectorKey),
           let saved = try? JSONDecoder().decode(MuseCodeStandardSessionDetector.self, from: data) {
            museCodeStandardSessionDetector = saved
        }

        alarmManager = ResetAlarmManager(defaults: defaults)
        autoStartNudges = AutoStartNudgeController(defaults: defaults)
        smsAlerts = SMSAlertController(defaults: defaults)
        zAIQuotaSetup = ZAIQuotaSetupController(defaults: defaults)

        appearance = AppAppearance(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system
        glanceView = GlanceViewMode(rawValue: defaults.string(forKey: "glanceView") ?? "") ?? .fromMac
        isPipEnabled = defaults.bool(forKey: "isPipEnabled")
        pipPinnedRowIds = Set(defaults.stringArray(forKey: "pipPinnedRowIds") ?? [])
        pipRowOrder = defaults.stringArray(forKey: "pipRowOrder") ?? []
        pipAutoAddedRowIds = Set(defaults.stringArray(forKey: "pipAutoAddedRowIds") ?? [])
        pipOpenWhenLow = defaults.bool(forKey: "pipOpenWhenLow")
        let storedThreshold = defaults.integer(forKey: "pipLowThresholdPercent")
        pipLowThresholdPercent = PipLowQuota.thresholdChoices.contains(storedThreshold)
            ? storedThreshold
            : PipLowQuota.defaultThreshold
        pacingColorHighlights = defaults.object(forKey: "pacingColorHighlights") as? Bool ?? true
        alarmChanges = alarmManager.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        autoStartChanges = autoStartNudges.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        smsChanges = smsAlerts.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        zAIQuotaChanges = zAIQuotaSetup.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        zAIQuotaSetup.changed = { [weak self] in self?.zAIQuotaSetupChanged() }
        alarmManager.additionalDelivery = { [weak self] kind, title, body, identifier in
            self?.smsAlerts.deliver(kind: kind.rawValue, title: title, body: body, eventID: identifier)
        }
        tokenChanges = NotificationCenter.default.publisher(for: TokenStore.tokenBecameAvailable)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                // Answered from the cache: a token already held, or already
                // failed, is not asked for again.
                Task { @MainActor in await self?.refreshSavedTokenStates() }
            }
        markCatalogChanges = NotificationCenter.default.publisher(for: PlatformLogoImage.marksDidResolve)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
    }

    /// `sections` and `displaySections` are read dozens of times per Glance,
    /// Console and status-bar update (every row, the runaway footer once per
    /// anomaly, every menu-bar option).  Rebuilding them on each read ran the
    /// whole platform pipeline (dedupe, manifest, Antigravity pool matching)
    /// on the main thread every time, which is the shared cost behind the
    /// "App hanging for at least 2000 ms" reports on build 312.  They depend
    /// only on `response`, `now` and `platformOrder`, so they are built once
    /// and dropped whenever one of those changes.
    private struct SectionsCache {
        let sections: [QuotaPlatformSection]
        var displaySections: [DisplaySection]?
    }
    private var sectionsCache: SectionsCache?

    var sections: [QuotaPlatformSection] {
        if let cached = sectionsCache { return cached.sections }
        let built = buildSections()
        sectionsCache = SectionsCache(sections: built, displaySections: nil)
        return built
    }

    private func buildSections() -> [QuotaPlatformSection] {
        let base = response.platformSections(now: now)
        if platformOrder.isEmpty { return base }
        var orderMap: [String: Int] = [:]
        for (idx, key) in platformOrder.enumerated() {
            orderMap[key] = idx
        }
        return base.sorted { (a, b) -> Bool in
            let idxA = orderMap[a.providerKey] ?? 999
            let idxB = orderMap[b.providerKey] ?? 999
            if idxA != idxB { return idxA < idxB }
            return a.providerLabel < b.providerLabel
        }
    }
    /// One row per platform, except Antigravity, which is one row per pool.
    /// Every surface that lists platforms reads this rather than `sections`.
    /// All platform rows, before the owner's hidden set is applied.  Alarm
    /// and anomaly surfaces read this:  a hidden platform is display-only
    /// hidden, so its reset bells and runaway alerts keep working.
    var unfilteredDisplaySections: [DisplaySection] {
        if let rows = sectionsCache?.displaySections { return rows }
        let rows = sections.flatMap { DisplaySection.rows(for: $0, now: now) }
        sectionsCache?.displaySections = rows
        return rows
    }

    var displaySections: [DisplaySection] {
        let unfiltered = unfilteredDisplaySections
        guard !hiddenProviderKeys.isEmpty else { return unfiltered }
        // Canonicalize through isProviderVisible, so a raw provider key that
        // differs in case or whitespace filters like its canonical form.
        return unfiltered.filter { isProviderVisible($0.providerKey) }
    }

    func historySamples() -> [AnomalyDetector.Sample] {
        let attrs = try? FileManager.default.attributesOfItem(atPath: burnRateHistoryURL.path)
        let modification = attrs?[.modificationDate] as? Date
        let size = (attrs?[.size] as? Int) ?? -1
        if let cache = historySamplesCache,
           cache.modification == modification, cache.size == size {
            return cache.samples
        }
        let samples = BurnRateMonitor.loadSamples(historyURL: burnRateHistoryURL)
        historySamplesCache = (modification, size, samples)
        return samples
    }

    /// Keep local history/alert attribution strict, but decide per quota window.
    func localHistoryWindowIDs(for row: DisplaySection) -> Set<String> {
        // Display sections canonicalize labels and percentages.  Compare both
        // sides in that same form while retaining account and machine provenance.
        let local = QuotaResponse(generatedAt: "", windows: localWindows).platformSections(now: now)
            .flatMap { $0.windows.map(\.window) }
            .map { window -> QuotaWindow in
                var copy = window
                copy.sharedPoolOrigin = nil
                return copy
            }
        let selected = QuotaResponse(generatedAt: "", windows: row.section.windows.map(\.window))
            .normalized().windows
            .map { window -> QuotaWindow in
                var copy = window
                copy.sharedPoolOrigin = nil
                return copy
            }
        return Set(selected.filter { local.contains($0) }.map(\.id))
    }

    func hasLocalHistorySource(for row: DisplaySection) -> Bool {
        let ids = Set(row.section.windows.map { $0.window.id })
        return !ids.isEmpty && ids.isSubset(of: localHistoryWindowIDs(for: row))
    }

    private func shareDashboardWindows(_ windows: [QuotaWindow]) -> [QuotaWindow] {
        var donors = BurnRateMonitor.SharedChartDonors(
            eligibleKeys: Set(serverWindows.compactMap(BurnRateMonitor.fleetChartKey)),
            localWindows: localWindows
        )
        let shared = UnifiedSubscriptionPool.share(
            windows: windows, now: now, targetKeys: UnifiedSubscriptionPool.participantKeys
        ) { display, donor in
            donors.record(display: display, donor: donor)
        }
        sharedChartDonors = donors
        return shared
    }

    func chartHistorySamples(for row: DisplaySection) -> [AnomalyDetector.Sample] {
        let localIDs = localHistoryWindowIDs(for: row)
        let selected = row.section.windows.map(\.window)
        func donor(for window: QuotaWindow) -> BurnRateMonitor.SharedChartDonors.Source? {
            if window.sharedPoolOrigin == nil {
                return BurnRateMonitor.fleetChartKey(window) == nil ? nil : .fleet(window)
            }
            return sharedChartDonors.donor(for: window)
        }
        let needsLocal = !localIDs.isEmpty || selected.contains {
            if case .local = donor(for: $0) { return true }
            return false
        }
        let needsFleet = selected.contains {
            if case .fleet = donor(for: $0) { return !localIDs.contains($0.id) }
            return false
        }
        let local = needsLocal ? historySamples() : []
        let fleet = needsFleet ? BurnRateMonitor.loadSamples(historyURL: fleetChartHistoryURL) : []
        var seen = Set<String>()
        return selected.compactMap { window -> [AnomalyDetector.Sample]? in
            guard seen.insert(window.id).inserted else { return nil }
            var samples: [AnomalyDetector.Sample]
            if localIDs.contains(window.id) {
                samples = local.filter { $0.providerKey == window.canonicalProviderKey && $0.windowId == window.id }
            } else {
                switch donor(for: window) {
                case .local(let source):
                    samples = BurnRateMonitor.localAliasChartSamples(for: source, displayedAs: window, in: local)
                case .fleet(let source):
                    samples = BurnRateMonitor.fleetChartSamples(for: source, displayedAs: window, in: fleet)
                case nil:
                    samples = []
                }
            }
            // Real current readings can seed a graph immediately, including a
            // source with no stable identity yet. Never give one a fake time.
            if let current = BurnRateMonitor.chartSample(window, now: now),
               !samples.contains(where: { $0.observedAt == current.observedAt }) {
                samples.append(current)
            }
            return samples
        }.flatMap { $0 }
    }

    /// Windows whose percentage is real but meaningless: a five-hour Antigravity
    /// window under a pool whose weekly cap is already spent.  They are shown as
    /// "n/a" and never counted as near cap or picked as the lowest.
    var maskedWindowIds: Set<String> {
        AntigravityQuotaGroups.maskedWindowIds(
            in: sections.filter { $0.providerKey == AntigravityDisplay.providerKey }
                .flatMap { $0.windows.map(\.window) },
            now: now)
    }

    var freshWindows: [QuotaWindowSnapshot] {
        let masked = maskedWindowIds
        let visible = sections.flatMap(\.windows).filter {
            $0.isFresh && $0.window.hasReading && !$0.window.isSupplementaryVideoQuota
                && !masked.contains($0.window.id)
                && rowIssue(for: $0.window.canonicalProviderKey) == nil
                && !hiddenProviderKeys.contains($0.window.canonicalProviderKey)
                && !disabledSources.contains($0.window.source ?? "")
        }
        // Order by provider rank, then by source rank within the provider, so
        // the menu bar, Glance, and Console cards all see the same preferred
        // window for a given provider and never disagree on the picked value.
        let rankByProvider = sourceRank
        return visible.sorted { lhs, rhs in
            let lProvider = lhs.window.canonicalProviderKey
            let rProvider = rhs.window.canonicalProviderKey
            let lSourceRank = rankByProvider[lProvider]?.firstIndex(of: lhs.window.source ?? "") ?? Int.max
            let rSourceRank = rankByProvider[rProvider]?.firstIndex(of: rhs.window.source ?? "") ?? Int.max
            if lProvider != rProvider { return lProvider < rProvider }
            if lSourceRank != rSourceRank { return lSourceRank < rSourceRank }
            return lhs.observedAt ?? .distantPast > rhs.observedAt ?? .distantPast
        }
    }
    var reportingCount: Int { Set(freshWindows.map { $0.window.canonicalProviderKey }).count }
    var nearCapCount: Int { freshWindows.filter { ($0.remainingPercent ?? 100) <= 20 }.count }
    var nextReset: Date? { freshWindows.compactMap(\.resetAt).filter { $0 > now }.min() }

    /// Automatic fleet-wide menu-bar preset choices.
    var menuBarAutomaticOptions: [(id: String, label: String)] {
        [
            (id: "most_urgent_5h", label: "Most Urgent 5h"),
            (id: "most_urgent_weekly", label: "Most Urgent Weekly"),
            (id: "smart_pair", label: "Smart Pair"),
            (id: "auto_lowest_active", label: "Lowest active quota"),
            (id: "auto_lowest", label: "Lowest quota"),
            (id: Self.menuBarRotationPreset, label: "Rotate selected quotas"),
        ]
    }

    /// Options to pin to a platform and show both quotas side by side.
    var menuBarPlatformPairOptions: [(id: String, label: String)] {
        displaySections.compactMap { row in
            let windows = row.section.windows.filter {
                $0.isFresh && $0.window.hasReading && !$0.window.isSupplementaryVideoQuota && !row.isMasked($0)
            }
            guard windows.count >= 2 else { return nil }
            return (id: "platform_pair:\(row.id)", label: "Pin to \(row.title) (Both Quotas)")
        }
    }

    /// Options to pin to a platform and show its lowest quota.
    var menuBarPlatformSingleOptions: [(id: String, label: String)] {
        displaySections.map { row in
            (id: "platform:\(row.id)", label: "Pin to \(row.title)")
        }
    }

    /// Specific individual quota windows.
    var menuBarIndividualWindowOptions: [(id: String, label: String)] {
        var result: [(id: String, label: String)] = []
        for row in displaySections {
            let windows = row.section.windows.filter {
                $0.isFresh && $0.window.hasReading && !$0.window.isSupplementaryVideoQuota && !row.isMasked($0)
            }
            for snapshot in windows {
                let label = "\(row.title) · \(AntigravityDisplay.windowLabel(snapshot.window.label))"
                result.append((id: snapshot.window.id, label: label))
            }
        }
        return result
    }

    var menuBarRotationOptions: [MenuBarRotationEntry] {
        let available = Set(freshWindows.filter { $0.remainingPercent != nil }.map(\.window.id))
        var seen = Set<String>()
        let current = menuBarIndividualWindowOptions.compactMap { option -> MenuBarRotationEntry? in
            guard available.contains(option.id), seen.insert(option.id).inserted else { return nil }
            return MenuBarRotationEntry(id: option.id, label: option.label)
        }
        let unavailable = menuBarRotationEntries.filter { !seen.contains($0.id) }
            .map { MenuBarRotationEntry(id: $0.id, label: $0.label + " (unavailable)") }
        return current + unavailable
    }

    func setMenuBarRotationEntry(_ option: MenuBarRotationEntry, enabled: Bool) {
        let contains = menuBarRotationEntries.contains { $0.id == option.id }
        guard contains != enabled else { return }
        if enabled {
            menuBarRotationEntries.append(option)
        } else {
            menuBarRotationEntries.removeAll { $0.id == option.id }
        }
    }

    func advanceMenuBarRotation() {
        let count = menuBarRotationTargets.count
        guard count > 1 else { return }
        menuBarRotationIndex = (menuBarRotationIndex + 1) % count
    }

    private var menuBarRotationTargets: [QuotaWindowSnapshot] {
        var current: [String: QuotaWindowSnapshot] = [:]
        for snapshot in freshWindows where snapshot.remainingPercent != nil {
            if current[snapshot.window.id] == nil { current[snapshot.window.id] = snapshot }
        }
        var seen = Set<String>()
        return menuBarRotationEntries.compactMap { entry in
            guard seen.insert(entry.id).inserted else { return nil }
            return current[entry.id]
        }
    }

    private func restartMenuBarRotation() {
        menuBarRotationTimer?.invalidate()
        menuBarRotationTimer = nil
        if menuBarRotationIndex != 0 { menuBarRotationIndex = 0 }
        guard hasStarted, menuBarQuotaSelection == Self.menuBarRotationPreset,
              menuBarRotationEntries.count > 1 else { return }
        let interval = min(max(menuBarRotationInterval, Self.menuBarRotationRange.lowerBound),
                           Self.menuBarRotationRange.upperBound)
        let timer = Timer(timeInterval: TimeInterval(interval), repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.hasStarted, self.menuBarQuotaSelection == Self.menuBarRotationPreset else { return }
                self.advanceMenuBarRotation()
            }
        }
        timer.tolerance = TimeInterval(interval) * 0.1
        RunLoop.main.add(timer, forMode: .common)
        menuBarRotationTimer = timer
    }

    /// All individual quotas available for pinning to the menu bar.
    var availableMenuBarQuotas: [(id: String, label: String)] {
        var result = menuBarAutomaticOptions + menuBarPlatformPairOptions + menuBarPlatformSingleOptions + menuBarIndividualWindowOptions
        // A pinned window can be absent — a retired platform, a reader that is
        // signed out, a refresh that failed.  Without a matching tag the Picker
        // draws empty and says nothing, so the selection carries its own row
        // rather than being silently dropped, which would lose the pin.
        if !result.contains(where: { $0.id == menuBarQuotaSelection }) {
            result.append((id: menuBarQuotaSelection, label: "Pinned quota unavailable"))
        }
        return result
    }

    /// The row a window belongs to, so the menu bar and the Next Reset tile can
    /// name the Antigravity pool rather than the platform.
    func displayRow(for window: QuotaWindow) -> DisplaySection? {
        displaySections.first { $0.section.windows.contains { $0.window.id == window.id } }
    }

    /// The window that should drive the menu bar display.
    var menuBarTargetSnapshot: QuotaWindowSnapshot? {
        menuBarTargetSnapshots.first
    }

    /// The one or two readings represented by the current menu-bar preset.
    var menuBarTargetSnapshots: [QuotaWindowSnapshot] {
        switch menuBarQuotaSelection {
        case Self.menuBarRotationPreset:
            let targets = menuBarRotationTargets
            return targets.isEmpty ? [] : [targets[menuBarRotationIndex % targets.count]]
        case "most_urgent_5h":
            return [pickMenuBarTarget(from: freshWindows.filter { !$0.window.isSubModelLimit }.filter(isFiveHourMenuBarWindow))].compactMap { $0 }
        case "most_urgent_weekly":
            return [pickMenuBarTarget(from: freshWindows.filter { !$0.window.isSubModelLimit }.filter(isWeeklyMenuBarWindow))].compactMap { $0 }
        case "smart_pair":
            return smartPairTargets
        case "auto_lowest_active":
            // Prefer the highest-ranked fresh window from a provider that has
            // any non-zero quota; this is what "auto" means once the owner has
            // ranked sources.  The pre-rank behaviour (lowest % across all
            // windows) is preserved by the fallback when no rank is set.
            let candidates = freshWindows.filter { !$0.window.isSubModelLimit }
            let nonZero = candidates.filter { ($0.remainingPercent ?? 0) > 0 }
            let pool = nonZero.isEmpty ? candidates : nonZero
            return [pickMenuBarTarget(from: pool)].compactMap { $0 }
        case "auto_lowest":
            let candidates = freshWindows.filter { !$0.window.isSubModelLimit }
            return [pickMenuBarTarget(from: candidates.isEmpty ? freshWindows : candidates)].compactMap { $0 }
        default:
            if menuBarQuotaSelection.hasPrefix("platform_pair:") {
                let rowID = String(menuBarQuotaSelection.dropFirst("platform_pair:".count))
                guard let row = displaySections.first(where: { $0.id == rowID }) else { return [] }
                let scopedPair = glanceMeterPair(for: row, now: now)
                if let short = scopedPair.short, let weekly = scopedPair.long {
                    return [short, weekly]
                }
                let valid = row.section.windows.filter {
                    $0.isFresh && $0.window.hasReading && !$0.window.isSupplementaryVideoQuota && !$0.window.isSubModelLimit && !row.isMasked($0)
                }
                if valid.count >= 2 {
                    return [valid[0], valid[1]]
                }
                return valid.prefix(1).map { $0 }
            }
            if menuBarQuotaSelection.hasPrefix("platform:") {
                let rowID = String(menuBarQuotaSelection.dropFirst("platform:".count))
                guard let row = displaySections.first(where: { $0.id == rowID }) else { return [] }
                let rowIDs = Set(row.section.windows.map { $0.window.id })
                let targets = freshWindows.filter { rowIDs.contains($0.window.id) && !$0.window.isSubModelLimit }
                return [pickMenuBarTarget(from: targets.isEmpty ? freshWindows.filter { rowIDs.contains($0.window.id) } : targets)].compactMap { $0 }
            }
            // An explicit pin is honoured regardless of rank — the owner asked
            // for this specific window and we do not second-guess.
            if let pinned = freshWindows.first(where: { $0.window.id == menuBarQuotaSelection }) {
                return [pinned]
            }
            return [pickMenuBarTarget(from: freshWindows)].compactMap { $0 }
        }
    }

    private var smartPairTargets: [QuotaWindowSnapshot] {
        let currentIDs = Set(freshWindows.map { "\($0.window.canonicalProviderKey):\($0.window.id)" })
        let rows: [(targets: [QuotaWindowSnapshot], urgency: Double)] = displaySections.compactMap { row in
            let windows = row.section.windows.filter {
                currentIDs.contains("\($0.window.canonicalProviderKey):\($0.window.id)")
            }
            guard !windows.isEmpty else { return nil }
            let pairWindows = windows.filter { !$0.window.isSubModelLimit && (isShortMenuBarWindow($0) || isWeeklyMenuBarWindow($0)) }
            let scopedSection = QuotaPlatformSection(providerKey: row.section.providerKey,
                                                     providerLabel: row.section.providerLabel,
                                                     via: row.section.via,
                                                     expected: row.section.expected,
                                                     windows: pairWindows)
            let scopedMinPercent = pairWindows.compactMap(\.remainingPercent).min()
            let scopedRow = DisplaySection(id: row.id,
                                           providerKey: row.providerKey,
                                           title: row.title,
                                           platformTitle: row.platformTitle,
                                           section: scopedSection,
                                           poolKey: row.poolKey,
                                           remainingPercent: windows.compactMap(\.remainingPercent).min(),
                                           resetAt: windows.compactMap(\.resetAt).min(),
                                           maskedWindowIds: row.maskedWindowIds,
                                           drivingWindowId: scopedMinPercent.flatMap({ mp in pairWindows.first(where: { $0.remainingPercent == mp })?.window.id }))
            let pair = glanceMeterPair(for: scopedRow, now: now)
            let selected: [QuotaWindowSnapshot]
            if let short = pair.short, let weekly = pair.long,
               isShortMenuBarWindow(short), isWeeklyMenuBarWindow(weekly) {
                selected = weekly.remainingPercent == 0 ? [weekly] : [short, weekly]
            } else {
                let candidates = windows.filter { $0.window.hasReading }.compactMap { snapshot -> (QuotaWindowSnapshot, Double)? in
                    guard let urgency = Self.smartPairUrgency(snapshot) else { return nil }
                    return (snapshot, urgency)
                }
                guard let urgent = candidates.min(by: { $0.1 < $1.1 }) else { return nil }
                selected = [urgent.0]
                return (selected, urgent.1)
            }
            return (selected, selected.compactMap { Self.smartPairUrgency($0) ?? $0.remainingPercent }.min() ?? 100)
        }
        return rows.min(by: { $0.urgency < $1.urgency })?.targets ?? []
    }

    /// Comparable urgency for smart-pair (percent scale).  Uses
    /// `remainingPercent` when present; otherwise derives from absolute
    /// remaining/limit so CC-193 credits windows can compete without a
    /// fabricated 100% rank.
    private static func smartPairUrgency(_ snapshot: QuotaWindowSnapshot) -> Double? {
        if let percent = snapshot.remainingPercent { return percent }
        if let remaining = snapshot.window.absoluteRemaining,
           let limit = snapshot.window.absoluteLimit, limit > 0 {
            return remaining / limit * 100
        }
        return nil
    }

    private func menuBarPeriodSeconds(_ snapshot: QuotaWindowSnapshot) -> TimeInterval? {
        ResetAlarmCadence.periodSeconds(token: snapshot.window.window, label: snapshot.window.label)
    }

    private func isFiveHourMenuBarWindow(_ snapshot: QuotaWindowSnapshot) -> Bool {
        menuBarPeriodSeconds(snapshot) == 5 * 3_600
    }

    private func isShortMenuBarWindow(_ snapshot: QuotaWindowSnapshot) -> Bool {
        guard let seconds = menuBarPeriodSeconds(snapshot) else { return false }
        return seconds < 86_400
    }

    private func isWeeklyMenuBarWindow(_ snapshot: QuotaWindowSnapshot) -> Bool {
        menuBarPeriodSeconds(snapshot) == 7 * 86_400
    }

    /// Pick the menu-bar target from `pool` by lowest remaining percent.
    /// When the owner has ranked sources, the comparison uses the rank to
    /// break a tie so two windows with the same percentage prefer the
    /// higher-ranked source.
    private func pickMenuBarTarget(from pool: [QuotaWindowSnapshot]) -> QuotaWindowSnapshot? {
        guard !pool.isEmpty else { return nil }
        return pool.min { lhs, rhs in
            let lPct = lhs.remainingPercent ?? 100
            let rPct = rhs.remainingPercent ?? 100
            if lPct != rPct { return lPct < rPct }
            // Tie-break by rank within the same provider.
            if lhs.window.canonicalProviderKey == rhs.window.canonicalProviderKey {
                let rank = sourceRank[lhs.window.canonicalProviderKey] ?? []
                let lRank = rank.firstIndex(of: lhs.window.source ?? "") ?? Int.max
                let rRank = rank.firstIndex(of: rhs.window.source ?? "") ?? Int.max
                if lRank != rRank { return lRank < rRank }
            }
            return lhs.observedAt ?? .distantPast > rhs.observedAt ?? .distantPast
        }
    }

    var menuBarPercentageParts: [(text: String, pace: MenuBarQuotaPace)] {
        menuBarTargetSnapshots.compactMap { snapshot in
            guard let remaining = snapshot.remainingPercent else { return nil }
            let pace: MenuBarQuotaPace = menuBarPaceFont
                ? .measured(remaining: remaining, elapsed: snapshot.elapsedFraction(now: now))
                : .neutral
            return ("\(Int(remaining.rounded()))%", pace)
        }
    }

    var menuBarTitle: String {
        guard menuBarStyle != .symbolOnly else { return "" }
        let values = menuBarPercentageParts.map(\.text)
        return values.isEmpty ? "—" : values.joined(separator: " / ")
    }

    // MARK: - Source ranking

    /// The distinct source IDs observed on the most recent refresh for
    /// `providerKey`, in the order the owner has them ranked.  Sources that
    /// have never been ranked land at the tail in their natural order so a
    /// fresh reader is visible the first time it reports.  Windows without a
    /// source string (the field is optional on the wire) are filtered out —
    /// there is nothing to toggle or rank against an empty identifier.
    func availableSources(for providerKey: String) -> [String] {
        let observed = sections.flatMap { $0.windows }
            .filter { $0.window.canonicalProviderKey == providerKey }
            .compactMap { $0.window.source?.isEmpty == false ? $0.window.source : nil }
            .reduce(into: [String]()) { acc, source in
                if !acc.contains(source) { acc.append(source) }
            }
        let ranked = sourceRank[providerKey] ?? []
        let rankIndex = Dictionary(uniqueKeysWithValues: ranked.enumerated().map { ($1, $0) })
        return observed.sorted { lhs, rhs in
            switch (rankIndex[lhs], rankIndex[rhs]) {
            case let (l?, r?): return l < r
            case (_?, nil):    return true
            case (nil, _?):    return false
            case (nil, nil):   return lhs < rhs
            }
        }
    }

    /// Windows for `providerKey` with disabled sources dropped and the rest
    /// sorted by rank.  Unranked sources keep their observed order.  Used by
    /// both the Console cards and the menu-bar target picker so the two
    /// surfaces never disagree on which source a number came from.
    func orderedWindows(for providerKey: String) -> [QuotaWindowSnapshot] {
        let all = sections.flatMap { $0.windows }.filter { $0.window.canonicalProviderKey == providerKey }
        let visible = all.filter { snapshot in
            guard let source = snapshot.window.source, !source.isEmpty else { return false }
            return !disabledSources.contains(source)
        }
        let ranked = sourceRank[providerKey] ?? []
        let rankIndex = Dictionary(uniqueKeysWithValues: ranked.enumerated().map { ($1, $0) })
        return visible.sorted { lhs, rhs in
            let lSource = lhs.window.source ?? ""
            let rSource = rhs.window.source ?? ""
            switch (rankIndex[lSource], rankIndex[rSource]) {
            case let (l?, r?): return l < r
            case (_?, nil):    return true
            case (nil, _?):    return false
            case (nil, nil):
                return lhs.observedAt ?? .distantPast > rhs.observedAt ?? .distantPast
            }
        }
    }

    /// Persist a fresh ranking for `providerKey`.  Sources not in the new
    /// order are appended at the tail so reordering never drops a source the
    /// owner is still using.
    func setSourceRank(_ rank: [String], for providerKey: String) {
        let key = providerKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let known = Set(availableSources(for: key))
        let head = rank.filter { known.contains($0) }
        let tail = known.subtracting(head)
        let merged = head + Array(tail).sorted()
        guard sourceRank[key] != merged else { return }
        sourceRank[key] = merged
    }

    func moveSource(_ source: String, by delta: Int, for providerKey: String) {
        let key = providerKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var current = sourceRank[key] ?? availableSources(for: key)
        guard let idx = current.firstIndex(of: source) else { return }
        let target = idx + delta
        guard target >= 0 && target < current.count else { return }
        current.swapAt(idx, target)
        sourceRank[key] = current
    }

    func isOptionalQuotaReaderEnabled(_ readerID: String) -> Bool {
        optionalQuotaReaderPreferences.isEnabled(readerID)
    }

    func setOptionalQuotaReaderEnabled(_ enabled: Bool, readerID: String) {
        // Consult a freshly configured registry, not the launch-time
        // `builtIn` snapshot, so a plugin file dropped into the Plugins
        // folder can be toggled without relaunching the app.  Building the
        // registry only creates factory closures; none is invoked here.
        let live = LocalQuotaReaderRegistry.configured(
            zCodeCredentialProvider: { nil }, mimoCredentialProvider: { nil },
            pluginDescriptors: EndpointPluginLoader.loadCached())
        guard live.optionalRegistrations.contains(where: { $0.id == readerID }),
              optionalQuotaReaderPreferences.isEnabled(readerID) != enabled else { return }
        var preferences = optionalQuotaReaderPreferences
        preferences.setEnabled(enabled, for: readerID)
        optionalQuotaReaderPreferences = preferences
        preferences.save(to: defaults)
        invalidateRefresh()
        if !enabled, let providerResult {
            // Built-in optional readers use their provider key as their id;
            // a plugin's id is `plugin:<slug>` while its windows carry its
            // own provider key, so resolve the key before purging.
            let providerKey = live.optionalRegistrations
                .first { $0.id == readerID }?.configurationMetadata["providerKey"] ?? readerID
            self.providerResult = LocalQuotaResult(
                windows: providerResult.windows.filter { $0.canonicalProviderKey != providerKey },
                issues: providerResult.issues.filter { $0.key != providerKey },
                consentNeeded: providerResult.consentNeeded.subtracting([providerKey]))
            rebuildLocalState(recordSamples: false)
        }
        if providerChecksEnabled || serverEnabled { refreshProviderChecks() }
    }

    func tokenPlanCredentialChanged(enabled: Bool) {
        let readerID = "mimo-token-plan"
        if isOptionalQuotaReaderEnabled(readerID) {
            // Flush the prior account's reading before showing a replacement.
            setOptionalQuotaReaderEnabled(false, readerID: readerID)
        }
        if enabled { setOptionalQuotaReaderEnabled(true, readerID: readerID) }
    }

    private func zAIQuotaSetupChanged() {
        invalidateRefresh()
        if let providerResult {
            self.providerResult = LocalQuotaResult(
                windows: providerResult.windows.filter { $0.canonicalProviderKey != "zcode" },
                issues: providerResult.issues.filter { $0.key != "zcode" },
                consentNeeded: providerResult.consentNeeded.subtracting(["zcode"]))
            rebuildLocalState(recordSamples: false)
        }
        if localEnabled && providerChecksEnabled && isOptionalQuotaReaderEnabled("zcode") { refreshProviderChecks() }
    }

    /// Whether the platform is currently shown in the dashboard (Glance
    /// popover, Console cards, and menu-bar candidates).
    func isProviderVisible(_ providerKey: String) -> Bool {
        !hiddenProviderKeys.contains(
            providerKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// Show or hide a whole platform in the dashboard.  The platform keeps
    /// refreshing either way; hiding only affects display surfaces.
    func setProviderVisible(_ visible: Bool, providerKey: String) {
        let key = providerKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return }
        var hidden = hiddenProviderKeys
        if visible { hidden.remove(key) } else { hidden.insert(key) }
        guard hidden != hiddenProviderKeys else { return }
        hiddenProviderKeys = hidden
    }

    func setSourceEnabled(_ enabled: Bool, _ source: String, for providerKey: String) {
        var disabled = disabledSources
        if enabled { disabled.remove(source) } else { disabled.insert(source) }
        guard disabled != disabledSources else { return }
        disabledSources = disabled
        _ = providerKey // source keys are global; providerKey is for future per-provider disable
    }

    // MARK: - Test injection
    //
    // The reader pipeline is async and platform-bound.  Tests that need a
    // known set of windows inject through this seam so the rank/filter logic
    // can be exercised in isolation.

    func injectForTests(sections: [QuotaPlatformSection], now: Date = Date(),
                        issues: [String: String] = [:]) {
        self.response = QuotaResponse(
            generatedAt: ISO8601DateFormatter().string(from: now),
            windows: sections.flatMap { $0.windows.map(\.window) }
        )
        self.now = now
        self.issues = issues
    }

    /// Advances the clock alone, without replacing `response`, so a test can
    /// check that `now` invalidates the sections cache on its own.
    func injectNowForTests(_ now: Date) {
        self.now = now
    }

    func injectLocalHistorySourceForTests(_ windows: [QuotaWindow]) {
        localWindows = windows
    }

    /// The fleet half of the seam: pulled windows grouped by origin, plus the
    /// time the header shows, for the Glance tests and renders.
    func injectFleetForTests(groups: [FleetWindowGroup], checkedAt: Date? = nil) {
        self.fleetWindowGroups = groups
        if let checkedAt {
            self.lastChecked = checkedAt
            self.lastPullTime = checkedAt
        }
    }

    func injectRunawayAnomaliesForTests(_ anomalies: [AnomalyDetector.Anomaly]) {
        let measured = Set(anomalyOccurrences.keys.map { String($0.split(separator: "|").dropLast().joined(separator: "|")) })
        updateActiveAnomalies(anomalies, measuredWindowKeys: measured)
        activeRunawayAnomalies = anomalies
    }

    private func updateActiveAnomalies(_ anomalies: [AnomalyDetector.Anomaly], measuredWindowKeys: Set<String> = []) {
        detectedUsageAnomalies = anomalies
        activeRunawayAnomalies = anomalies.filter {
            alarmManager.preferences[$0.kind == .vsPeak ? .runaway : .anomaly].enabled
        }
        let liveAnomalyKeys = Set(anomalies.map { Self.runawayKey($0.providerKey, $0.windowId) + "|" + $0.kind.rawValue })
        let before = anomalyOccurrences
        anomalyOccurrences = anomalyOccurrences.filter { entry in
            liveAnomalyKeys.contains(entry.key)
                || !measuredWindowKeys.contains(where: { entry.key.hasPrefix($0 + "|") })
        }
        for anomaly in anomalies {
            let key = Self.runawayKey(anomaly.providerKey, anomaly.windowId) + "|" + anomaly.kind.rawValue
            if anomalyOccurrences[key] == nil { anomalyOccurrences[key] = anomaly.observedAt ?? now }
        }
        if before != anomalyOccurrences,
           let data = try? JSONEncoder().encode(anomalyOccurrences) {
            defaults.set(data, forKey: Self.anomalyOccurrencesKey)
        }
        let previousPayloads = anomalyOccurrencePayloads
        anomalyOccurrencePayloads = anomalyOccurrencePayloads.filter { anomalyOccurrences[$0.key] != nil }
        anomalyLocalEligibility = anomalyLocalEligibility.filter { anomalyOccurrences[$0.key] != nil }
        let formatter = ISO8601DateFormatter()
        for anomaly in anomalies {
            let key = Self.runawayKey(anomaly.providerKey, anomaly.windowId) + "|" + anomaly.kind.rawValue
            guard anomalyOccurrencePayloads[key] == nil else { continue }
            anomalyLocalEligibility[key] = alarmManager.preferences[anomaly.kind == .vsPeak ? .runaway : .anomaly].enabled
            let occurredAt = anomalyOccurrences[key] ?? anomaly.observedAt ?? now
            let kind = anomaly.kind == .vsPeak ? "runaway" : "anomaly"
            anomalyOccurrencePayloads[key] = LocalQuotaSnapshot.AlertPayload(
                id: "\(kind)|\(anomaly.providerKey)|\(anomaly.windowId)|\(occurredAt.timeIntervalSince1970)",
                kind: kind, providerKey: anomaly.providerKey,
                providerTitle: displaySections.first { $0.id == anomaly.providerKey }?.title ?? anomaly.providerKey,
                windowLabel: AnomalyDetector.windowLabel(windowId: anomaly.windowId),
                summary: anomaly.summary, occurredAt: formatter.string(from: occurredAt))
        }
        if previousPayloads != anomalyOccurrencePayloads,
           let data = try? JSONEncoder().encode(anomalyOccurrencePayloads) {
            defaults.set(data, forKey: Self.anomalyPayloadsKey)
            defaults.set(anomalyLocalEligibility, forKey: "anomalyLocalEligibility")
        }
    }

    /// Whether this platform or pool currently has an active runaway usage anomaly.
    func hasActiveRunawayAnomaly(for row: DisplaySection) -> Bool {
        guard !activeRunawayAnomalies.isEmpty else { return false }
        let rowCanonical = quotaProviderKey(row.providerKey, providerKey: row.providerKey)
        struct WindowKey: Hashable { let provider: String; let id: String }
        var windowsByKey: [WindowKey: QuotaWindow] = [:]
        func index(_ window: QuotaWindow) {
            let key = WindowKey(provider: window.canonicalProviderKey, id: window.id)
            if windowsByKey[key] == nil { windowsByKey[key] = window }
        }
        for window in localWindows { index(window) }
        for section in sections {
            for snapshot in section.windows { index(snapshot.window) }
        }
        func isSharedPoolWindow(_ window: QuotaWindow) -> Bool {
            !window.isSubModelLimit && UnifiedSubscriptionPool.isPoolWindow(window)
        }
        func anomalyWindow(_ anomaly: AnomalyDetector.Anomaly) -> QuotaWindow? {
            windowsByKey[WindowKey(
                provider: quotaProviderKey(anomaly.providerKey, providerKey: anomaly.providerKey),
                id: anomaly.windowId)]
        }
        func isSameSharedAllowance(_ lhs: QuotaWindow, _ rhs: QuotaWindow) -> Bool {
            isSharedPoolWindow(lhs) && isSharedPoolWindow(rhs)
                && lhs.resetDate == rhs.resetDate
                && (lhs.accountKey == nil || rhs.accountKey == nil || lhs.accountKey == rhs.accountKey)
        }
        return activeRunawayAnomalies.contains { anomaly in
            let canonicalAnomaly = quotaProviderKey(anomaly.providerKey, providerKey: anomaly.providerKey)
            if anomaly.providerKey == row.providerKey
                || anomaly.providerKey == row.id
                || canonicalAnomaly == rowCanonical {
                if row.isPool {
                    // Same account/reset gate as the non-pool path below:
                    // an id-only match would flame this pool row for a
                    // different account's or period's fast reading.  When
                    // the anomaly's own window cannot be resolved here,
                    // keep the legacy id match rather than guess.
                    guard let sourceWindow = anomalyWindow(anomaly),
                          isSharedPoolWindow(sourceWindow) else {
                        return row.section.windows.contains { $0.window.id == anomaly.windowId }
                    }
                    return row.section.windows.contains {
                        $0.window.id == anomaly.windowId && isSameSharedAllowance($0.window, sourceWindow)
                    }
                }
                // Preserve the platform-level signal for ordinary provider
                // windows.  Shared-pool anomalies must be backed by that same
                // pool reading on this row, so an xAI API-only row stays clear.
                guard let sourceWindow = anomalyWindow(anomaly),
                      isSharedPoolWindow(sourceWindow) else {
                    return true
                }
                return row.section.windows.contains {
                    $0.window.id == anomaly.windowId && isSameSharedAllowance($0.window, sourceWindow)
                }
            }

            // The unified subscription pool has four provider rows.  A fast
            // reading in any one participant is the same reading shown by
            // every other participant, so carry its flame across those rows.
            // Keep this exact to the pool's canonical window IDs: an API
            // meter or other independent provider window must not fan out.
            guard UnifiedSubscriptionPool.participantKeys.contains(canonicalAnomaly),
                  let sourceWindow = anomalyWindow(anomaly),
                  isSharedPoolWindow(sourceWindow) else {
                return false
            }
            return row.section.windows.contains { isSameSharedAllowance($0.window, sourceWindow) }
        }
    }

    /// Whether this platform or pool is in the plan-change recalibration state
    /// (automatic discontinuity detection or the owner's Settings-text signal).
    func hasActivePlanChange(for row: DisplaySection) -> Bool {
        let rowCanonical = quotaProviderKey(row.providerKey, providerKey: row.providerKey)
        return activePlanChanges.contains { change in
            let canonicalChange = quotaProviderKey(change.providerKey, providerKey: change.providerKey)
            guard change.providerKey == row.providerKey
                || change.providerKey == row.id
                || canonicalChange == rowCanonical else {
                return false
            }
            if row.isPool {
                return row.section.windows.contains { $0.window.id == change.windowId }
            }
            return true
        }
    }

    /// The active plan changes for this platform or pool, if any.
    func planChanges(for row: DisplaySection) -> [AnomalyDetector.PlanChange] {
        let rowCanonical = quotaProviderKey(row.providerKey, providerKey: row.providerKey)
        return activePlanChanges.filter { change in
            let canonicalChange = quotaProviderKey(change.providerKey, providerKey: change.providerKey)
            guard change.providerKey == row.providerKey
                || change.providerKey == row.id
                || canonicalChange == rowCanonical else {
                return false
            }
            if row.isPool {
                return row.section.windows.contains { $0.window.id == change.windowId }
            }
            return true
        }
    }

    var menuBarDetail: String {
        let targets = menuBarTargetSnapshots
        guard !targets.isEmpty else { return "No current quota report" }
        if targets.count >= 2 {
            let first = targets[0]
            let second = targets[1]
            let title = displayRow(for: first.window)?.title
                ?? sections.first { $0.providerKey == first.window.canonicalProviderKey }?.providerLabel
                ?? first.window.provider
            let p1 = first.remainingPercent.map { "\(Int($0.rounded()))%" } ?? "—"
            let p2 = second.remainingPercent.map { "\(Int($0.rounded()))%" } ?? "—"
            return "\(title), \(windowCadenceName(first.window)) (\(p1)) & \(windowCadenceName(second.window)) (\(p2))"
        }
        let target = targets[0]
        let title = displayRow(for: target.window)?.title
            ?? sections.first { $0.providerKey == target.window.canonicalProviderKey }?.providerLabel
            ?? target.window.provider
        let pct = target.remainingPercent.map { "\(Int($0.rounded()))%" } ?? "—"
        return "\(title), \(windowCadenceName(target.window)): \(pct)"
    }

    /// Clear user-facing explanation for each menu-bar preset.
    func menuBarQuotaDescription(for selection: String) -> String {
        switch selection {
        case Self.menuBarRotationPreset:
            return "Cycles through the selected quotas in the order you add them, skipping unavailable readings."
        case "smart_pair":
            return "Automatically monitors the most urgent platform across all sources.  If that platform reports both short and weekly quotas, displays both side by side (e.g. 0% / 65%)."
        case "auto_lowest_active":
            return "Automatically monitors whichever quota has the lowest remaining percentage above 0% across all platforms."
        case "auto_lowest":
            return "Automatically monitors the single lowest remaining quota percentage across all platforms and windows."
        case "most_urgent_5h":
            return "Automatically monitors the single lowest remaining 5-hour quota across all platforms."
        case "most_urgent_weekly":
            return "Automatically monitors the single lowest remaining weekly quota across all platforms."
        default:
            if selection.hasPrefix("platform_pair:") {
                let rowID = String(selection.dropFirst("platform_pair:".count))
                let title = displaySections.first(where: { $0.id == rowID })?.title ?? rowID
                return "Permanently pins to \(title) and displays both its short and weekly quota percentages side by side in the menu bar."
            }
            if selection.hasPrefix("platform:") {
                let rowID = String(selection.dropFirst("platform:".count))
                let title = displaySections.first(where: { $0.id == rowID })?.title ?? rowID
                return "Permanently pins to \(title), showing the lowest remaining percentage among its quotas."
            }
            if let window = freshWindows.first(where: { $0.window.id == selection }) {
                let title = displayRow(for: window.window)?.title ?? window.window.provider
                let label = AntigravityDisplay.windowLabel(window.window.label)
                return "Permanently pins to the specific \(title) \(label) quota window."
            }
            return "Monitors the selected quota."
        }
    }

    // MARK: - Reset Alarms

    /// All: every provider's reset alarm is on.  Bound to the Glance header's
    /// bell and to Settings → Alerts & Alarms.
    var alarmsAll: Bool {
        get { alarmManager.allProvidersEnabled }
        set { alarmManager.allProvidersEnabled = newValue }
    }

    var soundOnReset: Bool {
        get { alarmManager.alarmSound.isAudible }
        set { alarmManager.alarmSound = newValue ? .systemDefault : .silent }
    }

    /// The picked sound for the reset alarm.  Backed by the same
    /// underlying `ResetAlarmSound` value the iOS companion reads from
    /// the App Group defaults, so a sound set on Mac carries over to
    /// the iOS device for the same owner.  See
    /// `Sources/QuotaCore/ResetAlarmSound.swift` for the catalogue.
    var alarmSound: ResetAlarmSound {
        get { alarmManager.alarmSound }
        set { alarmManager.alarmSound = newValue }
    }

    /// Previews the picked sound.  Wraps the underlying manager method
    /// so a `Settings → Notifications → Sound → Preview` button can call
    /// without exposing the manager.
    func previewResetSound() { alarmManager.previewChosenSound() }

    /// Whether `rowId`'s reset alarm will ring: under All, always.
    func isAlarmEnabled(for rowId: String) -> Bool {
        alarmManager.isAlarmEnabled(for: rowId)
    }

    /// The owner's own pick for `rowId`, which the per-row bell shows.
    func isProviderAlarmSelected(_ rowId: String) -> Bool {
        alarmManager.isProviderSelected(rowId)
    }

    func toggleAlarm(for rowId: String) {
        alarmManager.toggleProviderAlarm(for: rowId)
    }

    func setProviderAlarm(_ enabled: Bool, for rowId: String) {
        alarmManager.setProviderAlarm(enabled, for: rowId)
    }

    /// Every reading the reset alarm watches: this Mac's rows, and each fleet
    /// machine's rows in a scope of their own.  Keyed by row, so a provider's
    /// bell covers it in both views.
    func resetAlarmObservationsForCurrentReadings() -> [ResetAlarmObservation] {
        // Unfiltered rows:  a platform hidden from the dashboard keeps its
        // reset bell, because hiding is display-only.
        var observations = unfilteredDisplaySections.flatMap { resetAlarmObservations(for: $0, scope: "local") }
        for group in fleetGroups {
            observations += group.rows.flatMap { resetAlarmObservations(for: $0, scope: "fleet:\(group.id)") }
        }
        return observations
    }

    func autoStartObservationsForCurrentReadings() -> [AutoStartWindowObservation] {
        guard localEnabled, hasCurrentLocalRead else { return [] }
        return unfilteredDisplaySections.flatMap { row -> [AutoStartWindowObservation] in
            guard originByProvider[row.providerKey] != .fleet,
                  rowIssue(for: row.providerKey) == nil else { return [] }
            return row.section.windows.compactMap { snapshot -> AutoStartWindowObservation? in
                // Awaiting-refresh snapshots are exactly the expired-reset
                // windows wait-to-start detection exists for: their reset
                // has passed, so freshness is .awaitingRefresh, not .fresh.
                guard snapshot.isFresh || snapshot.isAwaitingRefresh,
                      !snapshot.window.isSupplementaryVideoQuota,
                      !row.isMasked(snapshot),
                      !disabledSources.contains(snapshot.window.source ?? ""),
                      let period = quotaWindowPeriodSeconds(snapshot) else { return nil }
                let cadence: AutoStartCadence?
                if abs(period - AutoStartCadence.fiveHour.periodSeconds) <= ResetAlarmPolicy.resetDriftTolerance {
                    cadence = .fiveHour
                } else if abs(period - AutoStartCadence.sevenDay.periodSeconds) <= ResetAlarmPolicy.resetDriftTolerance {
                    cadence = .sevenDay
                } else {
                    cadence = nil
                }
                guard let cadence else { return nil }
                return AutoStartWindowObservation(
                    platformKey: row.id,
                    platformTitle: row.title,
                    windowId: snapshot.window.id,
                    cadence: cadence,
                    remainingPercent: snapshot.remainingPercent,
                    resetAt: snapshot.resetAt,
                    observedAt: snapshot.observedAt)
            }
        }
    }

    func start() {
        // Termination is terminal for this process, even after a drain timeout.
        // A future cancelled-quit feature must define recovery without letting
        // old filesystem writes race newer snapshots. Do not reopen admission.
        guard !snapshotWritesClosedForTermination else { return }
        hasStarted = true
        restartMenuBarRotation()
        refresh()
        scheduleSourceTimers()
        clockTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.now = Date()
                // A window with an alarm on whose reset time has come since the
                // last refresh: read again now, so the alarm rings on time
                // rather than up to five minutes late.
                let lastChecked = self.lastChecked ?? .distantPast
                // Unfiltered rows:  a platform hidden from the dashboard
                // still refreshes on time when its reset comes due.
                let pendingReset = self.unfilteredDisplaySections.contains { row in
                    self.isAlarmEnabled(for: row.id) && row.section.windows.contains { snapshot in
                        guard let reset = snapshot.resetAt else { return false }
                        return reset <= self.now && reset > lastChecked
                    }
                }
                if pendingReset {
                    self.refresh()
                }
            }
        }
    }

    func stop() {
        planMetadataExportTask?.cancel()
        hasStarted = false
        restartMenuBarRotation()
        revision += 1
        request?.cancel()
        request = nil
        invalidateSessionFileRefresh()
        cancelPendingPush()
        isRefreshing = false
        refreshTimer?.invalidate()
        sessionFileTimer?.invalidate()
        clockTimer?.invalidate()
    }

    /// Suspend instead of blocking the main actor, which queued completions need.
    /// The caller may terminate after the deadline even if filesystem I/O is stuck.
    func flushSnapshotWrites(timeout: Duration = .seconds(2)) async -> Bool {
        snapshotWritesClosedForTermination = true
        let chain = snapshotWriteChain
        return await SnapshotWriteDrain.wait(for: chain, timeout: timeout)
    }

    /// Fires only while something is at risk, so the forecast keeps measuring a
    /// rate from fresh samples instead of a stale gap.
    ///
    /// Owner 2026-10-10: "maybe we should double or increase the frequency of
    /// that one check until quota is hit".  A second timer rather than a faster
    /// base cadence, because the base cadence is the owner's own setting and
    /// changing it would slow everything back down afterwards.
    private var exhaustionBoostTimer: Timer?
    /// The floor.  One minute is the shortest useful window for a rate: faster
    /// than this and consecutive samples are too close to time a real drop, so
    /// it would burn requests to produce a noisier forecast.
    static let exhaustionBoostInterval: TimeInterval = 60

    /// Start or stop the boost to match the current risk state.  Cheap and
    /// idempotent, so it can be called on every read.
    private func updateExhaustionBoostTimer() {
        let wanted = exhaustionAlertsEnabled
            && exhaustionWarnings.values.contains(where: { $0.warrantsWarning })
        if wanted, exhaustionBoostTimer == nil {
            exhaustionBoostTimer = Timer.scheduledTimer(
                withTimeInterval: Self.exhaustionBoostInterval, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.hasStarted else { return }
                        // Re-checked every tick: the window may have recovered,
                        // and a boost that outlives its reason is exactly the
                        // busy loop this is meant to avoid.
                        guard self.exhaustionAlertsEnabled,
                              self.exhaustionWarnings.values.contains(where: { $0.warrantsWarning })
                        else {
                            self.updateExhaustionBoostTimer()
                            return
                        }
                        self.refreshProviderChecks()
                    }
                }
        } else if !wanted, exhaustionBoostTimer != nil {
            exhaustionBoostTimer?.invalidate()
            exhaustionBoostTimer = nil
        }
    }

    private func scheduleSourceTimers() {
        refreshTimer?.invalidate()
        sessionFileTimer?.invalidate()
        guard hasStarted else { return }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: providerCheckCadence.seconds, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.providerChecksEnabled || self.serverEnabled else { return }
                self.refreshProviderChecks()
            }
        }
        sessionFileTimer = Timer.scheduledTimer(withTimeInterval: sessionFileCadence.seconds, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshSessionFiles() }
        }
    }

    func movePlatformUp(providerKey: String) {
        var current = platformOrder.isEmpty ? sections.map(\.providerKey) : platformOrder
        guard let idx = current.firstIndex(of: providerKey), idx > 0 else { return }
        current.swapAt(idx, idx - 1)
        platformOrder = current
    }

    func movePlatformDown(providerKey: String) {
        var current = platformOrder.isEmpty ? sections.map(\.providerKey) : platformOrder
        guard let idx = current.firstIndex(of: providerKey), idx < current.count - 1 else { return }
        current.swapAt(idx, idx + 1)
        platformOrder = current
    }

    func resetPlatformOrder() {
        platformOrder = []
    }

    func orderedPipDisplaySections() -> [DisplaySection] {
        let all = displaySections
        guard !pipRowOrder.isEmpty else { return all }
        let known = pipRowOrder.compactMap { id in all.first { $0.id == id } }
        let remaining = all.filter { !pipRowOrder.contains($0.id) }
        return known + remaining
    }

    func movePipRow(fromId: String, toId: String) {
        var current = orderedPipDisplaySections().map(\.id)
        guard let fromIndex = current.firstIndex(of: fromId),
              let toIndex = current.firstIndex(of: toId),
              fromIndex != toIndex else { return }
        let item = current.remove(at: fromIndex)
        current.insert(item, at: toIndex)
        pipRowOrder = current
    }

    func movePipRow(from offsets: IndexSet, to offset: Int) {
        var current = orderedPipDisplaySections().map(\.id)
        current.move(fromOffsets: offsets, toOffset: offset)
        pipRowOrder = current
    }

    func evaluatePipLowQuota() {
        let shouldOpen = PipLowQuota.evaluate(
            rows: displaySections,
            thresholdPercent: pipLowThresholdPercent,
            enabled: pipOpenWhenLow,
            // The rows' own issues:  a pool participant the shared reading
            // serves (e.g. Cursor's unified placeholder) must still count.
            issues: rowIssues,
            disabledSources: disabledSources,
            session: &pipLowQuotaSession
        )
        let auto = pipLowQuotaSession.autoAddedRowIds
        if auto != pipAutoAddedRowIds {
            pipAutoAddedRowIds = auto
        }
        if shouldOpen && pipOpenWhenLow {
            isPipEnabled = true
        }
    }

    func setCustomInfo(for providerKey: String, info: PlatformCustomInfo) {
        // Passive visits must not bump the edit revision or schedule an
        // export: only a real content change may win conflict resolution
        // against remote edits (Sentry on #277).
        if let existing = platformCustomInfo[providerKey],
           existing.customSubtitle == info.customSubtitle,
           existing.planName == info.planName,
           existing.costUsd == info.costUsd,
           existing.renewalDateText == info.renewalDateText,
           existing.showCostAndRenewal == info.showCostAndRenewal {
            return
        }
        var revisedInfo = info
        let previous = platformCustomInfo[providerKey]?.updatedAt?.timeIntervalSince1970 ?? 0
        revisedInfo.updatedAt = Date(timeIntervalSince1970: max(Date().timeIntervalSince1970, previous + 0.001))
        platformCustomInfo[providerKey] = revisedInfo
        planMetadataExportTask?.cancel()
        planMetadataExportTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            self?.refreshPlanMetadataExports()
        }
    }

    /// Adds explicit settings only to this Mac's windows; fleet metadata keeps its provenance.
    func exportedWindows(_ windows: [QuotaWindow], locallyProduced: Bool = true) -> [QuotaWindow] {
        var result = windows.map { window in
            var copy = window
            let isLocal = locallyProduced || localWindows.contains {
                $0.id == window.id && $0.canonicalProviderKey == window.canonicalProviderKey
                    && $0.occurredAt == window.occurredAt && $0.accountKey == window.accountKey
                    && $0.producerInstanceId == window.producerInstanceId && $0.machine == window.machine
            }

            if isLocal {
                let metadata = PlanMetadata(detectedPlanName: window.planName,
                                            customInfo: platformCustomInfo[window.canonicalProviderKey],
                                            providerKey: window.canonicalProviderKey)
                copy.planMetadata = metadata.detectedPlanName != nil || metadata.userPlanName != nil
                    || metadata.userCostUsd != nil || metadata.userRenewalDateText != nil
                    || metadata.userSubtitle != nil || metadata.userUpdatedAt != nil ? metadata : nil
            }
            return copy
        }
        if localEnabled && providerChecksEnabled {
            let existing = Set(result.map(\.canonicalProviderKey))
            for key in platformCustomInfo.keys.sorted() where !existing.contains(key) && expectedQuotaProviderKeys.contains(key) {
                guard let info = platformCustomInfo[key],
                      info.updatedAt != nil || [info.planName, info.costUsd, info.renewalDateText, info.customSubtitle].contains(where: {
                          !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                      }), !disabledSources.contains("CodeCaps Settings") else { continue }
                result.append(QuotaWindow(id: "local-mac:\(key):plan-metadata", provider: key,
                                          providerKey: key, label: "Plan Details", planMetadata:
                                            PlanMetadata(detectedPlanName: nil, customInfo: info, providerKey: key),
                                          remainingUnknown: true, occurredAt: ISO8601DateFormatter().string(from: now),
                                          source: "CodeCaps Settings"))
            }
        }
        return result
    }

    private func refreshPlanMetadataExports() {
        guard localEnabled else { return }
        let windows = exportedWindows(localWindows)
        if let writeForTesting = handoffWriteForTesting { writeForTesting(windows) }
        else if !skipsSnapshotIOForTesting { enqueueHandoffWrite(windows: windows) }
        // Same candidate set as the refresh paths, so a Settings edit never drops the fleet rows.
        // `publishWidgetSnapshot` holds the rule that drops the stale fleet copy
        // of a provider this Mac reads itself, so this path publishes the same
        // set as the others.
        publishWidgetSnapshot(candidates: response.windows + fleetWindowGroups.flatMap(\.windows))
        if syncEnabled && !windows.isEmpty {
            Task { [weak self] in _ = await self?.pushQuotasIfEnabled(windows: windows) }
        }
    }

    // MARK: - Mark Style

    /// The mark style for a provider.  Unknown keys return `.template`, which
    /// matches the pre-picker default of every shipped mark.
    /// The mark style for the menu bar status item.  Template (monochrome)
    /// by default so the icon inverts cleanly against light and dark menu bar
    /// surfaces.  Owners who want brand colour can override per-provider in
    /// Settings → Logo Style.
    func markStyle(for providerKey: String) -> MarkStyle {
        let key = providerKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Pool-qualified keys ("google-antigravity:gemini") fall back to the
        // platform key, so a style the owner set for "Antigravity" before the
        // pools were listed separately still applies to both pools instead of
        // silently reverting them to the default.
        let platform = key.split(separator: ":", maxSplits: 1).first.map(String.init) ?? key
        if let style = markStyles[key] ?? markStyles[platform] { return style }
        if PlatformLogoImage.hasCustomMark(providerKey: key) || PlatformLogoImage.hasCustomMark(providerKey: platform) {
            return .custom
        }
        return .template
    }

    /// The mark style for the glance popover.  `standard` (colour) by
    /// default — the popover sits on the system surface, not the menu bar,
    /// so the brand colours read better than a monochrome silhouette.
    func glanceMarkStyle(for providerKey: String) -> MarkStyle {
        let key = providerKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let platform = key.split(separator: ":", maxSplits: 1).first.map(String.init) ?? key
        let resolved: MarkStyle
        if let style = markStyles[key] ?? markStyles[platform] {
            resolved = style
        } else if PlatformLogoImage.hasCustomMark(providerKey: key) || PlatformLogoImage.hasCustomMark(providerKey: platform) {
            resolved = .custom
        } else {
            // Owner's explicit per-provider choice beats the "recolour the logos
            // with the accent" switch when they set one above; otherwise accent
            // on logos means template for every provider that allows it.
            resolved = glanceLogosFollowAccent ? .template : .standard
        }
        return PlatformLogoImage.requiresBrandColorMark(platform) ? .standard : resolved
    }

    /// The PiP HUD's own background.  Independent of `appearance` on purpose:
    /// the HUD floats over whatever the owner is working in, so "follow the app
    /// theme" would give a light HUD on a dark desktop and vice versa (owner
    /// request, 2026-10-10).
    @Published var pipBackground: PipBackground {
        didSet { defaults.set(pipBackground.rawValue, forKey: "pipBackground") }
    }

    /// Whether the PiP HUD prints the platform name beside its logo.
    ///
    /// Off by default, and deliberately so.  The name is up to 150 points wide
    /// and the meters need that room more; the owner would rather have the
    /// meters and never the name (owner, 2026-10-28).  A per-user setting, like
    /// the PiP background: it is a display preference, not an app-level knob.
    @Published var pipShowProviderNames: Bool {
        didSet {
            defaults.set(pipShowProviderNames, forKey: "pipShowProviderNames")
            if presentsPipWindows { PipWidgetController.shared.update(model: self) }
        }
    }

    /// Which artwork the PiP HUD draws beside each provider.  Automatic — the
    /// shipped default — keeps silhouettes on a dark HUD and brand-colour
    /// marks on a white one; the explicit choices override that because the
    /// owner asked to choose which logo the PiP uses (2026-11-27).  A per-user
    /// display preference, like the PiP background.
    @Published var pipLogoStyle: PipLogoStyle {
        didSet {
            defaults.set(pipLogoStyle.rawValue, forKey: "pipLogoStyle")
            if presentsPipWindows { PipWidgetController.shared.update(model: self) }
        }
    }

    /// Whether the Glance popover's provider logos wear the chosen accent.
    ///
    /// Off by default, and deliberately so.  A logo in the accent stops looking
    /// like the provider it stands for -- the owner called recolouring every
    /// logo "a bit extreme", and a screenshot showed Muse Assist turning cyan
    /// beside MiniMax still pink, which reads as an inconsistency rather than a
    /// theme.  Offered as a switch because some people do want the popover to
    /// read as one piece.
    @Published var glanceLogosFollowAccent: Bool {
        didSet {
            defaults.set(glanceLogosFollowAccent, forKey: "glanceLogosFollowAccent")
            invalidateProviderMarkCaches()
        }
    }

    private func invalidateProviderMarkCaches() {
        PlatformLogoImage.invalidateCaches()
    }

    func setMarkStyle(_ style: MarkStyle, for providerKey: String) {
        let key = providerKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard markStyles[key] != style else { return }
        markStyles[key] = style
        invalidateProviderMarkCaches()
    }

    func customMarkMode(for providerKey: String) -> CustomMarkMode {
        let key = providerKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return customMarkModes[key] ?? .color
    }

    func setCustomMarkMode(_ mode: CustomMarkMode, for providerKey: String) {
        let key = providerKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        customMarkModes[key] = mode
        PlatformLogoImage.setCustomMarkMode(mode, for: key)
        objectWillChange.send()
    }

    func customMarkURL(for providerKey: String, isDarkMode: Bool = false) -> URL? {
        let key = providerKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let stored = isDarkMode ? customMarkDarkPaths[key] : customMarkPaths[key]
        if let stored {
            switch PlatformLogoImage.storedCustomMarkPresence(atPath: stored) {
            case .present, .unknown:
                return URL(fileURLWithPath: stored)
            case .absent:
                break
            }
        }
        // The Logo Style rows run on the main thread.  A disk-backed lookup
        // would list the marks directory during body evaluation.  The
        // memory-only snapshot answers nil until the background listing
        // lands, and `marksDidResolve` redraws this model when it does.
        if isDarkMode {
            return PlatformLogoImage.cachedCustomDarkMarkURL(providerKey: key)
        }
        return PlatformLogoImage.cachedCustomPrimaryMarkURL(providerKey: key)
    }

    /// Persist a custom mark for `providerKey`.  Reads the file out of the
    /// picker URL into `~/Library/Application Support/CodeCaps/CustomMarks/`
    /// via `PlatformLogoImage.importCustomMark`, then records the path so the
    /// Settings UI can show "Open in Finder" and "Remove".
    @discardableResult
    func setCustomMark(at source: URL, for providerKey: String, isDarkMode: Bool = false) -> URL? {
        guard let stored = PlatformLogoImage.importCustomMark(from: source, providerKey: providerKey, isDarkMode: isDarkMode) else {
            return nil
        }
        let key = providerKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if isDarkMode {
            customMarkDarkPaths[key] = stored.path
        } else {
            customMarkPaths[key] = stored.path
            markStyles[key] = .custom
        }
        objectWillChange.send()
        return stored
    }

    func clearCustomMark(for providerKey: String, isDarkMode: Bool? = nil) {
        let key = providerKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        PlatformLogoImage.removeCustomMark(providerKey: key, isDarkMode: isDarkMode)
        if let isDarkMode {
            if isDarkMode {
                customMarkDarkPaths.removeValue(forKey: key)
            } else {
                customMarkPaths.removeValue(forKey: key)
                if markStyles[key] == .custom { markStyles[key] = .template }
            }
        } else {
            customMarkPaths.removeValue(forKey: key)
            customMarkDarkPaths.removeValue(forKey: key)
            customMarkModes.removeValue(forKey: key)
            // Falling back to the bundled asset is the safer choice: an owner who
            // removes a custom mark presumably still wants *some* icon.
            if markStyles[key] == .custom { markStyles[key] = .template }
        }
        objectWillChange.send()
    }

    /// Serializes all currently installed custom marks so they can be exported to
    /// local/shared snapshots and automatically synced to the iOS Companion app.
    func exportedCustomMarks() -> [String: CustomMarkPayload] {
        var result: [String: CustomMarkPayload] = [:]
        let dir = PlatformLogoImage.customMarksDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return result
        }
        for file in files {
            let name = file.deletingPathExtension().lastPathComponent
            let ext = file.pathExtension.lowercased()
            guard !name.hasSuffix("-dark"), ["png", "svg", "jpg", "jpeg"].contains(ext) else { continue }
            guard let data = try? Data(contentsOf: file) else { continue }
            let base64 = data.base64EncodedString()
            let mode = customMarkMode(for: name).rawValue
            var darkBase64: String? = nil
            if let darkUrl = PlatformLogoImage.customDarkMarkURL(providerKey: name),
               let darkData = try? Data(contentsOf: darkUrl) {
                darkBase64 = darkData.base64EncodedString()
            }
            result[name] = CustomMarkPayload(data: base64, darkData: darkBase64, mode: mode, ext: ext)
        }
        return result
    }

    /// Live binding for the local-readers toggle.  Writing the default and
    /// refreshing in one call is what lets the Dashboard toggle apply on the spot
    /// instead of waiting for a save.
    func setLocalEnabled(_ value: Bool) {
        guard value != localEnabled else { return }
        museCodeReadGeneration &+= 1
        museCodeRequest?.cancel()
        museCodeRequest = nil
        invalidateRefresh()
        invalidateSessionFileRefresh()
        localEnabled = value
        defaults.set(value, forKey: "localEnabled")
        if !value {
            hasCurrentLocalRead = false
            providerResult = nil
            sessionFileResult = nil
            currentCodexAccountID = nil
            localWindows = []
            updateActiveAnomalies([])
            activePlanChanges = []
            if !skipsSnapshotIOForTesting { enqueueHandoffWrite(windows: nil) }
            rebuildLocalState(recordSamples: false)
        }
        refresh()
    }

    func setProviderChecksEnabled(_ value: Bool) {
        guard value != providerChecksEnabled else { return }
        invalidateRefresh()
        providerChecksEnabled = value
        defaults.set(value, forKey: SourceRefreshPreference.providerEnabled)
        if !value { providerResult = nil }
        rebuildLocalState(recordSamples: false)
        if value || serverEnabled { refreshProviderChecks() }
    }

    func setSessionFileChecksEnabled(_ value: Bool) {
        guard value != sessionFileChecksEnabled else { return }
        invalidateRefresh()
        invalidateSessionFileRefresh()
        sessionFileChecksEnabled = value
        defaults.set(value, forKey: SourceRefreshPreference.sessionEnabled)
        if value {
            refreshSessionFiles()
        } else {
            sessionFileResult = nil
            rebuildLocalState(recordSamples: false)
        }
        if providerChecksEnabled || serverEnabled { refreshProviderChecks() }
    }

    /// Turns push sharing off without needing a valid endpoint.  Turning it on
    /// always goes through `saveSyncSettings`, which validates the endpoint.
    func disableSync() {
        guard syncEnabled else { return }
        cancelPendingPush()
        syncEnabled = false
        defaults.set(false, forKey: "syncEnabled")
    }

    /// Turns fleet pull off without needing a valid endpoint.  Turning it on
    /// always goes through `saveConnection`, which validates the endpoint.
    func disableServerPull() {
        guard serverEnabled else { return }
        invalidateRefresh()
        serverEnabled = false
        defaults.set(false, forKey: "serverEnabled")
        serverWindows = []
        fleetWindowGroups = []
        serverError = nil
        rebuildLocalState(recordSamples: false)
        refresh()
    }

    /// The distinct origin labels carried by fleet windows, sorted.
    var fleetSourceLabels: [String] { fleetWindowGroups.map(\.title) }

    var fleetWindowCount: Int { fleetWindowGroups.reduce(0) { $0 + $1.windows.count } }

    /// Every pulled window, rendered.  The rows are grouped by the origin the
    /// payload carries, and a group's rows are built exactly like local ones —
    /// including the Antigravity pool split.
    var fleetGroups: [FleetGroup] {
        fleetWindowGroups.map { group in
            let sections = QuotaResponse(generatedAt: "", windows: group.windows)
                .platformSections(now: now)
                .filter { !$0.windows.isEmpty }
            return FleetGroup(id: group.id,
                              title: group.title,
                              windowCount: group.windows.count,
                              rows: sections.flatMap { DisplaySection.rows(for: $0, now: now) })
        }
    }

    // MARK: - Saved Token Availability

    /// Records what this build can see of both saved tokens.  The answers come
    /// from `TokenStore`'s cache, which asks the Keychain at most once per
    /// token per launch, so opening Settings makes no Keychain request for a
    /// token this launch already holds or already failed to read.  Nothing
    /// here prompts: the interactive read lives behind the Re-Authorize Saved
    /// Token button and is never reached from here.
    func refreshSavedTokenStates() async {
        let readOK = hasSavedToken && !endpoint.isEmpty
            ? await TokenStore.read(server: endpoint, service: TokenStore.readService) != nil
            : false
        let syncOK = hasSavedSyncToken && !syncEndpoint.isEmpty
            ? await TokenStore.read(server: syncEndpoint, service: TokenStore.syncService) != nil
            : false
        readTokenState = SavedTokenState.resolve(hasSavedFlag: hasSavedToken, silentReadSucceeded: readOK)
        syncTokenState = SavedTokenState.resolve(hasSavedFlag: hasSavedSyncToken, silentReadSucceeded: syncOK)
    }

    /// One interactive read, so macOS can show its own panel and the owner can
    /// press Always Allow.  On success the pull is refreshed immediately.
    func reauthorizeReadToken() async -> (success: Bool, message: String) {
        let token = await TokenStore.readAllowingInteraction(server: endpoint, service: TokenStore.readService)
        let ok = !(token.map(sanitizedToken(_:)) ?? "").isEmpty
        readTokenState = SavedTokenState.resolve(hasSavedFlag: hasSavedToken, silentReadSucceeded: ok)
        if ok {
            serverError = nil
            refresh()
            return (true, "The saved token is readable again.")
        }
        return (false, "The saved token is still unavailable." + sentenceGap + "Paste the token again.")
    }

    func reauthorizeSyncToken() async -> (success: Bool, message: String) {
        let token = await TokenStore.readAllowingInteraction(server: syncEndpoint, service: TokenStore.syncService)
        let ok = !(token.map(sanitizedToken(_:)) ?? "").isEmpty
        syncTokenState = SavedTokenState.resolve(hasSavedFlag: hasSavedSyncToken, silentReadSucceeded: ok)
        if ok {
            lastSyncError = nil
            return (true, "The saved token is readable again.")
        }
        return (false, "The saved token is still unavailable." + sentenceGap + "Paste the token again.")
    }

    // MARK: - Claude Code Consent

    /// One interactive read of Claude Code's own saved login, through the same
    /// `security` tool the refresh loop reads with, so macOS can show its panel
    /// and an Always Allow applies to the identity the loop actually uses.
    /// Reached only from Allow Access To Claude Code; the refresh loop never
    /// gets here, and nothing on this path writes to or deletes Claude Code's
    /// item.
    func allowClaudeCodeAccess() async -> (success: Bool, message: String) {
        let granted = await ClaudeCredentialSource.readAllowingInteraction()
        if granted {
            consentNeeded.remove("anthropic")
            refresh()
            return (true, "Claude Code's saved login is readable now.")
        }
        return (false, "Access was not granted." + sentenceGap
                + "Try again and choose Always Allow when macOS asks.")
    }

    // MARK: - Server Pull Settings

    func testPullConnection(endpoint input: String, token inputToken: String) async -> (success: Bool, message: String) {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value), QuotaClient.isAllowedEndpoint(url) else {
            return (false, "That address is not allowed." + sentenceGap + "Use https, or http for this Mac only.")
        }
        let cleanToken = sanitizedToken(inputToken)
        let resolvedToken = !cleanToken.isEmpty ? cleanToken : await TokenStore.read(server: value, service: TokenStore.readService).map(sanitizedToken(_:))
        guard let token = resolvedToken, !token.isEmpty else {
            return (false, "Please provide a valid Read Token.")
        }
        do {
            let client = try QuotaClient(endpoint: url, token: token)
            let res = try await client.fetch()
            let count = res.windows.count
            return (true, "Connected! Received \(count) quota window\(count == 1 ? "" : "s").")
        } catch {
            let desc = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return (false, desc)
        }
    }

    func saveConnection(local: Bool, server: Bool, endpoint input: String, token: String) async throws {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value), QuotaClient.isAllowedEndpoint(url) else { throw QuotaClientError.invalidEndpoint }
        let cleanToken = sanitizedToken(token)
        invalidateRefresh()
        invalidateSessionFileRefresh()
        if !cleanToken.isEmpty {
            guard !cleanToken.contains("\n"), !cleanToken.contains("\r") else { throw QuotaClientError.invalidToken }
            try await TokenStore.save(cleanToken, server: value, service: TokenStore.readService)
        }
        let savedToken: String?
        if !cleanToken.isEmpty {
            savedToken = cleanToken
        } else if server, let readTokenReadForTesting {
            savedToken = await readTokenReadForTesting().map(sanitizedToken(_:))
        } else if server {
            savedToken = await TokenStore.read(server: value, service: TokenStore.readService)
                .map(sanitizedToken(_:))
        } else {
            savedToken = nil
        }
        if server && (savedToken?.isEmpty ?? true) { throw QuotaClientError.invalidToken }
        // Validate every local precondition before changing shared settings.
        if let settingsWriteForTesting {
            try await settingsWriteForTesting(value, InfisicalSettings.Keys.pullEndpoint)
        } else {
            try await InfisicalSettings.shared.writeThrough(value, for: InfisicalSettings.Keys.pullEndpoint)
        }
        let saved = savedToken != nil || (value == endpoint && hasSavedToken)
        // A timer refresh can start while the token read above is suspended.
        // Invalidate it again before installing the new read modes.
        invalidateRefresh()
        invalidateSessionFileRefresh()
        localEnabled = local
        serverEnabled = server
        endpoint = value
        hasSavedToken = saved
        readTokenState = SavedTokenState.resolve(hasSavedFlag: saved, silentReadSucceeded: savedToken != nil)
        defaults.set(saved, forKey: "hasSavedToken")
        defaults.set(local, forKey: "localEnabled")
        defaults.set(server, forKey: "serverEnabled")
        defaults.set(value, forKey: "endpoint")
        localWindows = []
        providerResult = nil
        sessionFileResult = nil
        currentCodexAccountID = nil
        hasCurrentLocalRead = false
        updateActiveAnomalies([])
        activePlanChanges = []
        serverWindows = []
        response = QuotaResponse(generatedAt: "")
        issues = [:]
        serverError = nil
        lastChecked = nil
        refresh()
    }

    func forgetServer() async throws {
        try await TokenStore.delete(server: endpoint, service: TokenStore.readService)
        hasSavedToken = false
        readTokenState = .none
        defaults.set(false, forKey: "hasSavedToken")
        try await saveConnection(local: localEnabled, server: false, endpoint: endpoint, token: "")
    }

    // MARK: - Server Push Sync Settings

    func saveSyncSettings(enabled: Bool, endpoint input: String, token: String, format: QuotaSyncFormat) async throws {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value), QuotaClient.isAllowedEndpoint(url) else {
            throw QuotaPublisherError.invalidEndpoint
        }
        cancelPendingPush()
        let cleanToken = sanitizedToken(token)
        if !cleanToken.isEmpty {
            try await TokenStore.save(cleanToken, server: value, service: TokenStore.syncService)
        }
        // Infisical is the source of truth for the push endpoint: the write
        // lands there before any local state moves, and a failed write fails
        // the save — the cache and Infisical never diverge silently.  See
        // INFISICAL.md.  A no-op until the owner provisions an identity under
        // Settings → Infisical Sync.  Placed after the token save so a
        // Keychain failure cannot leave Infisical ahead of the local cache.
        try await InfisicalSettings.shared.writeThrough(value, for: InfisicalSettings.Keys.pushEndpoint)
        let savedToken: String?
        if !cleanToken.isEmpty {
            savedToken = cleanToken
        } else if enabled, let syncTokenReadForTesting {
            savedToken = await syncTokenReadForTesting().map(sanitizedToken(_:))
        } else if enabled {
            savedToken = await TokenStore.read(server: value, service: TokenStore.syncService)
                .map(sanitizedToken(_:))
        } else {
            savedToken = nil
        }
        let saved = savedToken != nil || (value == syncEndpoint && hasSavedSyncToken)

        syncEnabled = enabled
        syncEndpoint = value
        syncFormat = format
        hasSavedSyncToken = saved
        syncTokenState = SavedTokenState.resolve(hasSavedFlag: saved, silentReadSucceeded: savedToken != nil)

        defaults.set(enabled, forKey: "syncEnabled")
        defaults.set(value, forKey: "syncEndpoint")
        defaults.set(format.rawValue, forKey: "syncFormat")
        defaults.set(saved, forKey: "hasSavedSyncToken")

        // A refresh may have entered the old push path while token persistence
        // above suspended.  Invalidate again after the new settings are live.
        cancelPendingPush()

    }

    func forgetSyncServer() async throws {
        try await TokenStore.delete(server: syncEndpoint, service: TokenStore.syncService)
        hasSavedSyncToken = false
        syncTokenState = .none
        defaults.set(false, forKey: "hasSavedSyncToken")
        try await saveSyncSettings(enabled: false, endpoint: syncEndpoint, token: "", format: syncFormat)
    }

    // MARK: - Infisical Source of Truth

    /// Adopts the Infisical-provided endpoints for keys the owner never set
    /// locally, so a fresh install picks up the fleet defaults without the
    /// owner typing them.  Called after every successful Infisical load and
    /// refresh.  A deliberately cleared field (stored as "") is never
    /// overridden — clearing is the owner's explicit "nowhere", and
    /// `SettingsMigrationTests` pins that behaviour.
    func adoptInfisicalEndpointsIfUnset() {
        let settings = InfisicalSettings.shared
        guard settings.isProvisioned else { return }
        if defaults.string(forKey: "endpoint") == nil,
           let remote = settings.value(for: InfisicalSettings.Keys.pullEndpoint) {
            endpoint = remote
            defaults.set(remote, forKey: "endpoint")
        }
        if defaults.string(forKey: "syncEndpoint") == nil,
           let remote = settings.value(for: InfisicalSettings.Keys.pushEndpoint) {
            syncEndpoint = remote
            defaults.set(remote, forKey: "syncEndpoint")
        }
    }

    func testAndPushSync(endpoint input: String = "", token inputToken: String = "", format inputFormat: QuotaSyncFormat? = nil) async -> (success: Bool, message: String) {
        guard localEnabled, syncEnabled else {
            return (false, "Turn on readings from this Mac and sharing before sending.")
        }
        let endpointValue = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetEndpoint = !endpointValue.isEmpty ? endpointValue : syncEndpoint
        guard let url = URL(string: targetEndpoint), QuotaClient.isAllowedEndpoint(url) else {
            return (false, "That address is not allowed." + sentenceGap + "Use https, or http for this Mac only.")
        }
        guard targetEndpoint == syncEndpoint else {
            return (false, "Save the Push Endpoint before sending.")
        }
        let generation = pushRevision
        let targetFormat = inputFormat ?? syncFormat
        let windowsToPush: [QuotaWindow]
        if !localWindows.isEmpty {
            windowsToPush = localWindows
        } else if let localReadForTesting {
            windowsToPush = AntigravityQuotaGroups.normalize((await localReadForTesting())?.windows ?? [])
        } else if let localResultForTesting {
            windowsToPush = AntigravityQuotaGroups.normalize(localResultForTesting.windows)
        } else {
            let readerPreferences = optionalQuotaReaderPreferences
            windowsToPush = AntigravityQuotaGroups.normalize(
                await Self.readLocalSources(preferences: readerPreferences).windows)
        }
        guard isCurrentPushSettings(generation, endpoint: targetEndpoint, format: targetFormat) else {
            return (false, "Push cancelled because sharing was disabled or its settings changed.")
        }
        guard !exportedWindows(windowsToPush).isEmpty else {
            return (false, "No local agent quotas available to push.")
        }
        let cleanToken = sanitizedToken(inputToken)
        let resolvedToken: String?
        if !cleanToken.isEmpty {
            resolvedToken = cleanToken
        } else if let syncTokenReadForTesting {
            resolvedToken = await syncTokenReadForTesting().map(sanitizedToken(_:))
        } else {
            resolvedToken = await TokenStore.read(server: targetEndpoint, service: TokenStore.syncService)
                .map(sanitizedToken(_:))
        }
        guard isCurrentPushSettings(generation, endpoint: targetEndpoint, format: targetFormat) else {
            return (false, "Push cancelled because sharing was disabled or its settings changed.")
        }
        guard let token = resolvedToken, !token.isEmpty else {
            return (false, "Please provide a valid Push Token.")
        }
        switch await pushQuotasIfEnabled(windows: windowsToPush,
                                         endpointOverride: targetEndpoint,
                                         tokenOverride: token,
                                         formatOverride: targetFormat) {
        case let .success(result):
            return (true, result.message)
        case let .failure(message):
            return (false, message)
        case .noPublishableWindows:
            return (false, "No quota windows with a known remaining percentage to publish.")
        case .cancelled:
            return (false, "Push cancelled because sharing was disabled or its settings changed.")
        }
    }

    private func isCurrentPushSettings(_ generation: Int, endpoint: String, format: QuotaSyncFormat) -> Bool {
        pushRevision == generation && localEnabled && syncEnabled
            && syncEndpoint == endpoint && syncFormat == format
    }

    private func pushQuotasIfEnabled(windows: [QuotaWindow], endpointOverride: String? = nil,
                                     tokenOverride: String? = nil,
                                     formatOverride: QuotaSyncFormat? = nil) async -> PushOutcome {
        let targetEndpoint = endpointOverride ?? syncEndpoint
        let windows = exportedWindows(windows)
        let targetFormat = formatOverride ?? syncFormat
        guard localEnabled, syncEnabled, targetEndpoint == syncEndpoint, targetFormat == syncFormat,
              let url = URL(string: targetEndpoint), QuotaClient.isAllowedEndpoint(url), !windows.isEmpty else {
            return .cancelled
        }
        cancelPendingPush()
        let generation = pushRevision
        isSyncing = true
        let task = Task<PushOutcome, Never> { [weak self] in
            guard let self else { return .cancelled }
            defer {
                if self.pushRevision == generation {
                    self.isSyncing = false
                    self.pushTask = nil
                }
            }
            let tokenValue: String?
            if let tokenOverride {
                tokenValue = tokenOverride
            } else if let readForTesting = self.syncTokenReadForTesting {
                tokenValue = await readForTesting()
            } else {
                tokenValue = await TokenStore.read(server: targetEndpoint, service: TokenStore.syncService)
                    .map(sanitizedToken(_:))
            }
            guard !Task.isCancelled,
                  self.isCurrentPushSettings(generation, endpoint: targetEndpoint, format: targetFormat) else {
                return .cancelled
            }
            // Served from the token cache after the first read of the launch.  A
            // read that failed or timed out stays failed until the owner saves or
            // re-authorizes the token, so say so where the button is.
            let token = tokenValue.map(sanitizedToken(_:))
            self.syncTokenState = SavedTokenState.resolve(hasSavedFlag: self.hasSavedSyncToken,
                                                          silentReadSucceeded: !(token ?? "").isEmpty)
            do {
                let result: QuotaPublishResult
                if let pushForTesting = self.pushForTesting {
                    result = try await pushForTesting(windows, url, token, targetFormat)
                } else {
                    result = try await self.publisher.publish(windows: windows, to: url, token: token, format: targetFormat)
                }
                guard !Task.isCancelled,
                      self.isCurrentPushSettings(generation, endpoint: targetEndpoint, format: targetFormat) else {
                    return .cancelled
                }
                self.lastSyncTime = Date()
                self.lastSyncStatus = result.message
                self.lastSyncError = nil
                if self.remoteAlertRelayEnabled, targetFormat == .usageMonitorV2,
                   self.pushForTesting == nil, !self.skipsSnapshotIOForTesting,
                   let token, !token.isEmpty {
                    let alerts = self.exportedAlerts(now: self.now)
                    do {
                        try await self.usageAlertPublisher.publish(alerts, quotaEndpoint: url, token: token)
                        guard !Task.isCancelled, self.isCurrentPushSettings(generation, endpoint: targetEndpoint, format: targetFormat) else { return .cancelled }
                        self.remoteAlertRelayError = nil
                    } catch {
                        guard !Task.isCancelled, self.isCurrentPushSettings(generation, endpoint: targetEndpoint, format: targetFormat) else { return .cancelled }
                        self.remoteAlertRelayError = "iPhone alert relay failed." + sentenceGap + "Check the server's CodeCaps push setup."
                    }
                }
                return .success(result)
            } catch {
                guard !Task.isCancelled,
                      self.isCurrentPushSettings(generation, endpoint: targetEndpoint, format: targetFormat) else {
                    return .cancelled
                }
                // Unknown/credits-only readings are a valid local state, not
                // a failed sync.  The publisher rejects this batch before any
                // request; preserve prior status and never claim an ACK.
                if let publishError = error as? QuotaPublisherError,
                   publishError == .noPublishableWindows {
                    return .noPublishableWindows
                }
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                self.lastSyncStatus = "Error: \(message)"
                self.lastSyncError = message
                return .failure(message)
            }
        }
        pushTask = task
        return await task.value
    }

    private func invalidateRefresh() {
        revision += 1
        request?.cancel()
        request = nil
        cancelPendingPush()
        isRefreshing = false
    }

    private func invalidateSessionFileRefresh() {
        sessionFileRevision += 1
        sessionFileRequest?.cancel()
        sessionFileRequest = nil
    }

    private func cancelPendingPush() {
        pushRevision += 1
        pushTask?.cancel()
        pushTask = nil
        isSyncing = false
    }

    // MARK: - Refresh Loop

    func refresh() {
        if providerChecksEnabled || serverEnabled { refreshProviderChecks() }
        refreshSessionFiles()
    }

    func refreshProviderChecks() {
        guard !isRefreshing else { return }
        isRefreshing = true
        let generation = revision
        let useLocal = localEnabled && providerChecksEnabled
        let useServer = serverEnabled
        let currentEndpoint = endpoint
        let readerPreferences = optionalQuotaReaderPreferences
        request = Task { [weak self] in
            let resultForTesting = self?.localResultForTesting
            let localReadForTesting = self?.localReadForTesting
            let serverFetchForTesting = self?.serverFetchForTesting
            async let localRead: LocalQuotaResult? = {
                guard useLocal else { return nil }
                if let localReadForTesting { return await localReadForTesting() }
                return await Self.readLocalResult(useLocal: useLocal, testingResult: resultForTesting,
                                                  preferences: readerPreferences)
            }()
            var newServer: QuotaResponse?
            var failure: String?
            // The pull's own read doubles as the availability check, so the
            // caption below the group header costs no extra Keychain traffic.
            // After the first read of the launch it is served from memory, and
            // a failed read is not retried here (see `TokenCache`).
            var savedTokenReadable = false
            // A 502/503/504 is eligible to stay quiet, but only once this
            // refresh has published its fleet rows.  Deciding from the previous
            // refresh's groups hid the outage for one cycle when those rows
            // aged into dead copies before the split below.
            var suppressTransientPullFailure = false
            if useServer {
                if let serverFetchForTesting {
                    do { newServer = try await serverFetchForTesting() }
                    catch is CancellationError { return }
                    catch {
                        suppressTransientPullFailure = IdempotentGETRetryFilter.preservesLastGoodFleetOnPullFailure(error)
                        failure = error.localizedDescription
                    }
                } else {
                    let token = await TokenStore.read(server: currentEndpoint, service: TokenStore.readService)
                        .map(sanitizedToken(_:))
                    savedTokenReadable = !(token ?? "").isEmpty
                    do {
                        guard let url = URL(string: currentEndpoint) else { throw QuotaClientError.invalidEndpoint }
                        guard let token else { throw TokenStore.Failure.read }
                        let client = try QuotaClient(endpoint: url, token: token)
                        newServer = try await client.fetch()
                    } catch is CancellationError { return }
                    catch {
                        suppressTransientPullFailure = IdempotentGETRetryFilter.preservesLastGoodFleetOnPullFailure(error)
                        failure = (error as? LocalizedError)?.errorDescription
                            ?? ("Unable to reach the server." + sentenceGap + "Check the Quota Endpoint and the Read Token.")
                    }
                }
            }
            let providerRead = await localRead
            let currentAccount: String?
            if useLocal { currentAccount = await self?.codexAccountID() }
            else { currentAccount = nil }
            guard !Task.isCancelled, let self, self.revision == generation else { return }
            if useServer {
                self.readTokenState = SavedTokenState.resolve(hasSavedFlag: self.hasSavedToken,
                                                              silentReadSucceeded: savedTokenReadable)
            }
            self.now = self.nowForTesting?() ?? Date()
            self.lastChecked = self.now
            if useLocal { self.currentCodexAccountID = currentAccount }
            self.providerResult = providerRead
            let local = self.currentLocalResult()
            if let local {
                self.issues = local.issues
                self.consentNeeded = local.consentNeeded
                self.localWindows = AntigravityQuotaGroups.normalize(local.windows)
                self.hasCurrentLocalRead = true
                // One sample per window per refresh.  This is what the runaway
                // detector compares against, so it has to be recorded whether
                // or not the alert is on — turning the alert on after a week of
                // running should not mean a week of nothing to compare to.
            } else {
                self.issues = [:]
                self.consentNeeded = []
                self.localWindows = []
                self.hasCurrentLocalRead = false
                self.updateActiveAnomalies([])
                self.activePlanChanges = []
            }

            // Publish local snapshot to BotFleet on disk.
            // `issues` is still the local read's own map here — the server
            // failure below is merged in afterwards and must never reach a
            // file that promises local-only readings.  `enqueueHandoffWrite`
            // captures it now, before that merge.
            if let writeForTesting = self.handoffWriteForTesting {
                writeForTesting(self.exportedWindows(self.localWindows))
                self.handoffError = nil
            } else if self.skipsSnapshotIOForTesting {
                self.handoffError = nil
            } else {
                self.enqueueHandoffWrite(windows: self.localEnabled && local != nil
                    ? self.exportedWindows(self.localWindows) : nil)
            }

            guard !Task.isCancelled, self.revision == generation else { return }

            if let newServer {
                // The raw windows, deliberately: running them through
                // `platformSections` first pools every Antigravity model report
                // into four windows and keeps only one observation's origin, so
                // a second producer's readings vanished before they could be
                // grouped.  Each origin group is sectioned on its own below.
                self.serverWindows = newServer.windows.isEmpty
                    ? newServer.providerGroups.flatMap(\.windows)
                    : newServer.windows
            }
            if !useServer { self.serverWindows = [] }
            if newServer != nil, useServer, !self.skipsSnapshotIOForTesting {
                // Use raw observations, not pooled or relabeled display rows.
                BurnRateMonitor.recordFleetChart(self.serverWindows, now: self.now, historyURL: self.fleetChartHistoryURL)
            }
            // A local window that carries no reading (a plan-details window,
            // or any window whose percentage is unknown) does not mean this Mac
            // reads that provider, and it must not hold the fleet's live
            // reading out of the row.  Counting it as one left the xAI row
            // with no reading at all, while the fleet carried this Mac's own
            // live SuperGrok Heavy reading for it (owner, 2026-10-23).
            let localProviders = QuotaLocalScope.providers(withReadings: self.localWindows)

            // A pulled window is either this Mac's own push coming back, or
            // somebody else's reading.  Every window of the second kind is
            // rendered under FLEET, grouped by its origin — the previous
            // "supplemental" filter dropped all of them on a Mac that reads
            // every provider locally, so a working pull showed nothing at all.
            //
            // The split is where another machine's window enters this Mac's
            // data, so it is where the shared dead-copy rule is asked:  a copy
            // of a period that ended before the last refresh is not a reading,
            // and it is dropped here rather than in a section builder, so this
            // Mac's own expired reading survives and greys out.
            let split = FleetOrigin.split(self.serverWindows, localWindows: self.localWindows, now: self.now)
            let ownPush = split.ownPush
            self.fleetWindowGroups = split.groups.map {
                FleetWindowGroup(id: $0.id, title: $0.title, windows: $0.windows)
            }
            // The split and the banner share this refresh's clock.  A gateway
            // failure stays quiet only while a fleet row is actually published;
            // a window that died during this refresh leaves the glance empty,
            // and the empty state has to show the outage instead of "no device
            // has reported".
            if suppressTransientPullFailure, !self.fleetWindowGroups.isEmpty {
                failure = nil
            }
            self.serverError = failure

            // This Mac's own push fills in only a provider no local reader
            // produced — with local readers off, that is every provider.
            let adopted = QuotaLocalScope.adoptedOwnPush(ownPush, localWindows: self.localWindows)
            // A window that carries no reading does not claim its provider.
            // This Mac's plan details are its own push coming back, and they
            // named the Antigravity key, so the fleet's live reading for
            // Antigravity was held out of the row and the row read
            // "unavailable" while the fleet carried a fresh reading for it.
            // A provider this Mac can never read locally still deserves its
            // server reading in the local list instead of "no report": the
            // Muse Assist collector runs on the VM, so its windows are never
            // this Mac's own push.  Limited to expected providers so unknown
            // fleet-only keys don't sprout local rows.
            //
            // The fleet's copy wins whenever it was reported after this Mac's
            // own push for the same provider, and this Mac's older copy of
            // that period is dropped with it:  the Antigravity local reader
            // needs a running language server, and without one the row read
            // "unavailable" while the fleet carried a fresh reading from this
            // same Mac, Argon included.
            let (fleetFallback, supersededPush) = QuotaLocalScope.fleetFallback(
                fleet: split.groups.flatMap(\.windows),
                adopted: adopted,
                localProviders: localProviders)
            let adoptedKept = adopted.filter { !supersededPush.contains($0) }
            let merged = QuotaLocalScope.localWindowsForMerge(self.localWindows, adopted: adoptedKept) + adoptedKept + fleetFallback
            // Every participant gets the pool's reading, including one whose
            // local read failed outright and left no window behind: Cursor and
            // Grok Bot share xAI's quota, so a fresh xAI reading stands in for
            // them instead of the row sitting at "unavailable" (CC-210).
            let unifiedMerged = self.shareDashboardWindows(merged)
            updatePoolServedKeys(from: unifiedMerged)
            var origins: [String: QuotaOrigin] = [:]
            for key in Set(unifiedMerged.map(\.canonicalProviderKey)) { origins[key] = .local }
            self.originByProvider = origins
            if newServer != nil { self.lastPullTime = self.now }
            self.response = QuotaResponse(generatedAt: ISO8601DateFormatter().string(from: self.now), windows: unifiedMerged)
            // The widget publishes what the app's own rows publish.  The fleet
            // groups carry a second copy of every provider, and for a provider
            // this Mac reads itself that copy is the stale one:  it is days old
            // and reads zero, so the widget showed a fleet reading beside the
            // app's live one and read every provider as spent (owner,
            // Oct-22-2026).
            //
            // `publishWidgetSnapshot` holds the rule that drops it, so all
            // three call sites publish the same set.
            //
            // The rows the widget and the alerts read are the unified ones,
            // the same rows the app publishes.  The pre-unification list read
            // "stale" on a provider another provider had just filled in, so
            // the widget and the exhaustion alerts contradicted the app's own
            // rows.
            let widgetCandidates = unifiedMerged + split.groups.flatMap(\.windows)
            self.publishWidgetSnapshot(candidates: widgetCandidates)
            self.refreshRunawayUsageState(recordSamples: local != nil)
            self.refreshMuseCodePlugin()
            self.refreshExhaustionWarnings(windows: widgetCandidates, now: self.now)
            self.alarmManager.evaluate(observations: self.resetAlarmObservationsForCurrentReadings(), now: self.now)
            if !self.skipsSnapshotIOForTesting {
                self.autoStartNudges.evaluate(observations: self.autoStartObservationsForCurrentReadings(), now: self.now)
            }
            self.evaluatePipLowQuota()
            // Publish after evaluating this reading so remote alerts include its new events.
            if useLocal && self.syncEnabled && !self.exportedWindows(self.localWindows).isEmpty {
                _ = await self.pushQuotasIfEnabled(windows: self.localWindows)
            }
            guard !Task.isCancelled, self.revision == generation else { return }
            self.isRefreshing = false
            self.request = nil
        }
    }

    func refreshSessionFiles() {
        guard localEnabled, sessionFileChecksEnabled, sessionFileRequest == nil else { return }
        // An injected model read must not silently start a real auth/session
        // file scan from the parallel timer in an offline test.
        if sessionFileReadForTesting == nil,
           skipsSnapshotIOForTesting || localReadForTesting != nil || localResultForTesting != nil
                || serverFetchForTesting != nil { return }
        let generation = sessionFileRevision
        let reader = sessionFileReader
        let readForTesting = sessionFileReadForTesting
        sessionFileRequest = Task { [weak self] in
            let result = if let readForTesting {
                await readForTesting()
            } else {
                await reader.read()
            }
            let currentAccount = await self?.codexAccountID()
            guard !Task.isCancelled, let self, self.sessionFileRevision == generation,
                  self.localEnabled, self.sessionFileChecksEnabled else { return }
            self.sessionFileRequest = nil
            let accountChanged = self.currentCodexAccountID != currentAccount
            self.currentCodexAccountID = currentAccount
            guard accountChanged || result != self.sessionFileResult else { return }
            self.sessionFileResult = result
            self.rebuildLocalState(recordSamples: true)
        }
    }

    private func codexAccountID() async -> String? {
        if let sessionAccountIDForTesting { return await sessionAccountIDForTesting() }
        if skipsSnapshotIOForTesting || localReadForTesting != nil || localResultForTesting != nil
            || sessionFileReadForTesting != nil || serverFetchForTesting != nil { return nil }
        return await sessionFileReader.currentAccountID()
    }

    private func currentLocalResult() -> LocalQuotaResult? {
        guard localEnabled else { return nil }
        let provider = providerChecksEnabled ? providerResult : nil
        let file = sessionFileChecksEnabled ? sessionFileResult : nil
        guard provider != nil || file != nil else { return nil }
        let providerWindows = (provider?.windows ?? []).filter {
            $0.canonicalProviderKey != "openai" || (currentCodexAccountID != nil && $0.accountKey == currentCodexAccountID)
        }
        let fileWindows = (file?.windows ?? []).filter {
            $0.canonicalProviderKey != "openai" || (currentCodexAccountID != nil && $0.accountKey == currentCodexAccountID)
        }
        let windows = Self.reconcileLocalWindows(provider: providerWindows, session: fileWindows)
        var issues = provider?.issues ?? [:]
        for (key, message) in file?.issues ?? [:] where issues[key] == nil {
            issues[key] = message
        }
        if !windows.filter({ $0.canonicalProviderKey == "openai" && $0.boundedRemainingPercent != nil }).isEmpty {
            issues["openai"] = nil
        }
        if currentCodexAccountID == nil {
            issues["openai"] = "Codex is not signed in locally."
        }
        return LocalQuotaResult(windows: windows, issues: issues,
                                consentNeeded: provider?.consentNeeded ?? [])
            .droppingSupersededPlaceholders()
    }

    static func reconcileLocalWindows(provider: [QuotaWindow], session: [QuotaWindow]) -> [QuotaWindow] {
        let liveProviderCodex = provider.filter {
            $0.canonicalProviderKey == "openai" && $0.boundedRemainingPercent != nil
        }
        let providerAccount = liveProviderCodex.first?.accountKey
        var resolved = provider
        for fileWindow in session {
            guard fileWindow.canonicalProviderKey == "openai" else { continue }
            // A provider reading with unknown or different account identity
            // cannot be replaced by a session event from another login.
            if !liveProviderCodex.isEmpty && (providerAccount == nil || fileWindow.accountKey != providerAccount) {
                continue
            }
            if let index = resolved.firstIndex(where: { $0.id == fileWindow.id }) {
                let current = resolved[index]
                guard current.boundedRemainingPercent == nil
                        || (fileWindow.occurredDate ?? .distantPast) > (current.occurredDate ?? .distantPast)
                else { continue }
                var replacement = fileWindow
                // A session event updates quota observations, not the provider's
                // account metadata.  Never carry details across account switches.
                if let account = current.accountKey, account == fileWindow.accountKey {
                    replacement.planName = current.planName ?? fileWindow.planName
                    replacement.usageDetails = current.usageDetails ?? fileWindow.usageDetails
                }
                resolved[index] = replacement
            } else {
                resolved.append(fileWindow)
            }
        }
        return resolved
    }

    /// The pool participants whose rows currently carry a fresh, bounded
    /// reading — the row the pool served, whether it filled a placeholder in
    /// place or injected one for an absent participant.  `issues` keeps the
    /// raw local read's map, because the Settings reader diagnostics and the
    /// BotFleet handoff both read it and must keep seeing the real failure;
    /// the quota rows ask `rowIssue(for:)`, which drops a participant's
    /// issue while the shared reading stands (CC-210).
    @Published private(set) var poolServedKeys: Set<String> = []

    /// Re-derives `poolServedKeys` from the merged windows.  The test is the
    /// pool's own donor test — a pool window with a bounded percentage that
    /// is fresh — so an absolute-only balance or a lapsed reading never
    /// counts as served.
    func updatePoolServedKeys(from windows: [QuotaWindow]) {
        var served: Set<String> = []
        for window in windows where UnifiedSubscriptionPool.participantKeys.contains(window.canonicalProviderKey) {
            // The standing-in window has to be one the rows would actually
            // draw:  a masked or disabled-source reading fills no meter, so
            // it must not suppress the row's issue either, or the row would
            // show neither data nor its error.
            guard window.boundedRemainingPercent != nil,
                  QuotaWindowSnapshot(window: window, now: now).isFresh,
                  !maskedWindowIds.contains(window.id),
                  !disabledSources.contains(window.source ?? "") else { continue }
            served.insert(window.canonicalProviderKey)
        }
        poolServedKeys = served
    }

    /// The issue a quota row shows:  the raw local read's issue, unless the
    /// shared pool stands in a fresh reading for that participant.
    func rowIssue(for providerKey: String) -> String? {
        guard poolServedKeys.contains(providerKey) else { return issues[providerKey] }
        return nil
    }

    /// `issues` as the quota rows see them:  `rowIssue(for:)` for every key.
    var rowIssues: [String: String] {
        issues.filter { !poolServedKeys.contains($0.key) }
    }

    /// File checks publish only changed local readings.  Fleet pull and push
    /// stay on the provider/manual path, so a one-minute file poll is passive.
    private func rebuildLocalState(recordSamples: Bool) {
        let local = currentLocalResult()
        if recordSamples {
            // Only a real read advances the check clock.  Preference toggles
            // rebuild state with no I/O; stamping lastChecked there made
            // ConsoleState.reconcile treat the toggle as a completed read and
            // abandon the saved-platform wait.  (`now` itself is still kept
            // fresh by the 30-second clock timer.)
            now = Date()
            lastChecked = now
        }
        issues = local?.issues ?? [:]
        consentNeeded = local?.consentNeeded ?? []
        localWindows = AntigravityQuotaGroups.normalize(local?.windows ?? [])
        hasCurrentLocalRead = local != nil
        // A local window that carries no reading (a plan-details window, or
        // any window whose percentage is unknown) does not mean this Mac reads
        // that provider, so it must not hold the fleet's live reading out of
        // the row here either.  The file poll runs every minute and overwrites
        // the response the server refresh merged, so counting the plan details
        // as a local reading here put the xAI row back to no reading at all
        // within a minute of the refresh fixing it (owner, 2026-10-23).
        let localProviders = QuotaLocalScope.providers(withReadings: localWindows)
        let split = FleetOrigin.split(serverWindows, localWindows: localWindows, now: now)
        let ownPush = split.ownPush
        let adopted = QuotaLocalScope.adoptedOwnPush(ownPush, localWindows: localWindows)
        // A window that carries no reading does not claim its provider, the
        // same rule the refresh path uses:  the file poll overwrites the
        // merged response, so a plan-details window that held the fleet's
        // live reading out of the row here would empty it a minute after the
        // refresh filled it.
        // Same fleet fallback as the refresh path: providers this Mac can
        // never read locally (e.g. Muse Assist, collected on the VM) show
        // their server reading instead of "no report", and a fleet reading
        // newer than this Mac's own push replaces the older copy of it.
        let (fleetFallback, supersededPush) = QuotaLocalScope.fleetFallback(
            fleet: split.groups.flatMap(\.windows),
            adopted: adopted,
            localProviders: localProviders)
        let adoptedKept = adopted.filter { !supersededPush.contains($0) }
        let merged = QuotaLocalScope.localWindowsForMerge(localWindows, adopted: adoptedKept) + adoptedKept + fleetFallback
        // Same pool rule as the refresh path: an absent participant still
        // receives the shared reading (CC-210).
        let unifiedMerged = shareDashboardWindows(merged)
        updatePoolServedKeys(from: unifiedMerged)
        originByProvider = Dictionary(uniqueKeysWithValues: Set(unifiedMerged.map(\.canonicalProviderKey)).map { ($0, .local) })
        response = QuotaResponse(generatedAt: ISO8601DateFormatter().string(from: now), windows: unifiedMerged)
        if let writeForTesting = handoffWriteForTesting {
            writeForTesting(exportedWindows(localWindows))
            handoffError = nil
        } else if !skipsSnapshotIOForTesting {
            enqueueHandoffWrite(windows: localEnabled ? exportedWindows(localWindows) : nil)
        }
        // The widget publishes what the app's own rows publish: local rows
        // plus the fleet rows.  `publishWidgetSnapshot` holds the rule that
        // drops the stale fleet copy of a provider this Mac reads itself, so
        // this path publishes the same set as the others.
        //
        // The rows are the unified ones, the same rows the app publishes, so
        // the widget and the exhaustion alerts cannot contradict the app's
        // own rows.
        let widgetCandidates = unifiedMerged + split.groups.flatMap(\.windows)
        publishWidgetSnapshot(candidates: widgetCandidates)
        refreshRunawayUsageState(recordSamples: recordSamples)
        refreshMuseCodePlugin()
        refreshExhaustionWarnings(windows: widgetCandidates, now: now)
        alarmManager.evaluate(observations: resetAlarmObservationsForCurrentReadings(), now: now)
        if !skipsSnapshotIOForTesting {
            autoStartNudges.evaluate(observations: autoStartObservationsForCurrentReadings(), now: now)
        }
        evaluatePipLowQuota()
    }

    /// Re-measure every window's headroom from the recorded history and announce
    /// the ones heading for their cap.
    ///
    /// Runs on every read, after the runaway state, so the alert compares against
    /// the samples this read itself appended.  Announcing is separate from
    /// measuring: `exhaustionWarnings` is always current so the rows can style
    /// themselves, while a delivery is only fired when the cooldown has passed,
    /// because a window draining over an hour would otherwise re-announce on
    /// every refresh and become the alert its owner learns to dismiss.
    /// Test seam: the same evaluation the read path runs, without a read.
    func refreshExhaustionWarningsForTesting(windows: [QuotaWindow], now: Date) {
        refreshExhaustionWarnings(windows: windows, now: now)
    }

    private func refreshExhaustionWarnings(windows: [QuotaWindow], now: Date) {
        refreshActualExhaustion(windows: windows, now: now)
        guard exhaustionAlertsEnabled else {
            if !exhaustionWarnings.isEmpty { exhaustionWarnings = [:] }
            return
        }
        let forecasts = exhaustionHistoryURLForTesting.map {
            QuotaExhaustionForecast.measureAll(samples: windows, now: now, historyURL: $0)
        } ?? QuotaExhaustionForecast.measureAll(samples: windows, now: now)
        exhaustionWarnings = forecasts

        let horizon = exhaustionWarningMinutes * 60
        for (key, forecast) in forecasts {
            guard forecast.unavailable == nil,
                  let minutes = forecast.minutesRemaining,
                  minutes > 0, minutes <= horizon else { continue }

            let last = exhaustionNotifiedAt[key] ?? 0
            guard now.timeIntervalSince1970 - last >= Self.exhaustionCooldown else { continue }
            exhaustionNotifiedAt[key] = now.timeIntervalSince1970

            let headroom = forecast.humanizedHeadroom ?? "very soon"
            let label = exhaustionWarningLabel(for: key, in: windows)
            if let exhaustionNotificationForTesting {
                exhaustionNotificationForTesting(label, headroom)
            } else if exhaustionPushEnabled {
                alarmManager.deliverExhaustionWarning(
                    platformLabel: label,
                    headroom: headroom,
                    sound: alarmManager.alarmSound)
            }
            if exhaustionPopupEnabled {
                exhaustionPopup = ExhaustionPopup(
                    windowKey: key,
                    platformLabel: label,
                    headroom: headroom,
                    shownAt: now)
            }
        }
    }

    private var activeExhaustionAlerts: [String: LocalQuotaSnapshot.AlertPayload] = [:]

    /// A missing or stale reading cannot rearm an exhausted window.
    func refreshActualExhaustion(windows: [QuotaWindow], now: Date) {
        var changed = false
        defer {
            if changed { persistExhaustionObservations() }
        }
        let formatter = ISO8601DateFormatter()
        let masked = AntigravityQuotaGroups.maskedWindowIds(in: windows, now: now)
        for window in windows {
            let snapshot = QuotaWindowSnapshot(window: window, now: now)
            guard snapshot.isFresh, let remaining = snapshot.remainingPercent, let observedAt = snapshot.observedAt,
                  !window.isSupplementaryVideoQuota, !masked.contains(window.id),
                  !window.remainingUnknown,
                  rowIssue(for: window.canonicalProviderKey) == nil,
                  !disabledSources.contains(window.source ?? "") else { continue }
            let key = window.canonicalProviderKey + "|" + window.id + "|" + (window.accountKey ?? "")
            let previous = exhaustionObservationState[key]
            guard previous == nil || observedAt > previous!.observedAt else { continue }
            changed = true
            //  The shared cap rule decides, so the Mac's exhausted alert fires
            //  at the same threshold as the "At cap" line and as the phone's:
            //  a reading at or below the threshold is a spent allowance, and a
            //  reading above it is headroom (Kody review 2026-10-21).
            if !QuotaCapRule.isAtCap(remainingPercent: remaining) {
                exhaustionObservationState[key] = ExhaustionObservationState(observedAt: observedAt, alert: nil)
                activeExhaustionAlerts.removeValue(forKey: key)
                continue
            }
            if let previousAlert = previous?.alert {
                exhaustionObservationState[key] = ExhaustionObservationState(observedAt: observedAt, alert: previousAlert)
                continue
            }
            let title = "Quota Exhausted: " + window.provider
            let body = window.label + " has reached its limit."
            let payload = LocalQuotaSnapshot.AlertPayload(
                id: "quotaExhaustion|" + key + "|" + String(observedAt.timeIntervalSince1970),
                kind: "quotaExhaustion", providerKey: window.canonicalProviderKey,
                providerTitle: window.provider, windowLabel: window.label, summary: body,
                occurredAt: formatter.string(from: observedAt))
            activeExhaustionAlerts[key] = payload
            exhaustionObservationState[key] = ExhaustionObservationState(observedAt: observedAt, alert: payload)
            alarmManager.deliverUsageAlert(kind: .quotaExhaustion, title: title, body: body,
                                          identifier: payload.id,
                                          navigation: AlertNavigation(providerKey: window.canonicalProviderKey,
                                                                      windowId: window.id, timestamp: now))
        }
    }

    private func persistExhaustionObservations() {
        // Bound healthy identity noise without evicting unresolved exhaustion.
        if exhaustionObservationState.count > 1_024 {
            let exhausted = Set(exhaustionObservationState.filter { $0.value.alert != nil }.keys)
            let healthy = exhaustionObservationState.filter { $0.value.alert == nil }
                .sorted { $0.value.observedAt > $1.value.observedAt }.prefix(1_024).map(\.key)
            let retained = exhausted.union(healthy)
            exhaustionObservationState = exhaustionObservationState.filter { retained.contains($0.key) }
            activeExhaustionAlerts = activeExhaustionAlerts.filter { retained.contains($0.key) }
        }
        if let data = try? JSONEncoder().encode(exhaustionObservationState) {
            defaults.set(data, forKey: Self.exhaustionObservationKey)
        }
    }

    /// The human name for the window a warning key refers to.
    private func exhaustionWarningLabel(for key: String, in windows: [QuotaWindow]) -> String {
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return parts.first ?? key }
        let (providerKey, windowId) = (parts[0], parts[1])
        if let section = displaySections.first(where: { $0.id == providerKey }) {
            return section.title
        }
        return windows.first { $0.canonicalProviderKey == providerKey && $0.id == windowId }?
            .label ?? providerKey
    }

    /// Whether a window is this Mac's own reading rather than a copy of
    /// another machine's.
    ///
    /// The fleet's copies of this Mac's readings carry the same identity, so
    /// the only way to tell them apart is to ask the two questions the model
    /// already knows:  is this one of the windows this Mac read, and is it
    /// this Mac's own push coming back from the server?
    private func isOwnDeviceWindow(_ window: QuotaWindow) -> Bool {
        if self.localWindows.contains(window) { return true }
        return FleetOrigin.isOwnPush(window, localWindows: self.localWindows)
    }

    private func publishWidgetSnapshot(candidates: [QuotaWindow]) {
        // The snapshot publishes what the app's own rows publish.  Every fleet
        // group carries a second copy of the providers, and for a provider this
        // Mac reads itself that copy is the stale one:  it is days old and
        // reads zero, so the widget showed a fleet reading beside the app's
        // live one and read every provider as spent (owner, Oct-22-2026).
        //
        // The rule lives here rather than at the call sites, so a caller that
        // forgets it cannot publish the stale copy again.
        // A settings-only Plan Details row is not a reading. Match the dashboard
        // so it cannot hide a real fleet allowance for the same provider.
        let localProviders = QuotaLocalScope.providers(withReadings: self.localWindows)
        let host = QuotaPublisher.producerInstanceId
        let authoritative = FleetOrigin.authoritativeOwnCadenceKeys(in: candidates, host: host)
        let publishable = candidates.filter { candidate in
            // A legacy collector's copy of a meter the current collector also
            // reports is a superseded duplicate:  the install-id copy is the
            // row's reading, and the legacy copy must not publish beside it
            // (CC-217).
            if FleetOrigin.isLegacyNameProducer(candidate, host: host),
               authoritative.contains(FleetOrigin.cadenceIdentityKey(of: candidate)) {
                return false
            }
            // A copy of another machine's reading whose period ended before the
            // last refresh is not a reading, so the widget's cache does not
            // carry it.  The rule is the shared one, so the widget, the phone
            // and the Mac drop the same copies.  This Mac's own windows stay:
            // an expired own reading greys out in the row instead of vanishing.
            if !self.isOwnDeviceWindow(candidate),
               QuotaFreshnessRule.isDeadCopy(observedAt: candidate.occurredDate,
                                             resetAt: candidate.resetDate,
                                             now: now) {
                return false
            }
            guard localProviders.contains(candidate.canonicalProviderKey) else { return true }
            // This Mac reads the provider, so only its own window may be
            // published:  never somebody else's copy of the same provider.
            return self.localWindows.contains(candidate)
                || FleetOrigin.isOwnPush(candidate, localWindows: self.localWindows)
        }
        // Fleet-fallback windows already sit in `merged`, and the caller also
        // appends every fleet group.  The widget cache stores this array
        // verbatim, so an equal window is published once.
        struct SharedPoolWidgetIdentity: Hashable {
            let providerKey: String
            let accountKey: String?
            let resetDate: Date?
        }
        var poolReadings = Set<SharedPoolWidgetIdentity>()
        var readingsByKey: [String: [QuotaWindow]] = [:]
        let unique = publishable.filter { window in
            if !window.isSubModelLimit && UnifiedSubscriptionPool.isPoolWindow(window) {
                let identity = SharedPoolWidgetIdentity(
                    providerKey: window.canonicalProviderKey,
                    accountKey: window.accountKey,
                    resetDate: window.resetDate)
                return poolReadings.insert(identity).inserted
            }
            // The pool annotates a participant before the raw fleet copy is
            // appended.  For other windows, that annotation does not create
            // another reading: merge otherwise-identical copies while
            // retaining the first window with its provenance intact.
            var readingIdentity = window
            readingIdentity.sharedPoolOrigin = nil
            let key = window.id + "\u{1F}" + window.provider + "\u{1F}" + window.label
            if readingsByKey[key]?.contains(readingIdentity) == true { return false }
            readingsByKey[key, default: []].append(readingIdentity)
            return true
        }
        let visibleProviderKeys = Set(QuotaResponse(generatedAt: "", windows: unique)
            .platformSections(now: now).map(\.providerKey))
        let windows = exportedWindows(unique, locallyProduced: false).filter {
            visibleProviderKeys.contains($0.canonicalProviderKey)
                && !disabledSources.contains($0.source ?? "")
                && !$0.isSupplementaryVideoQuota
        }
        if let writeForTesting = widgetWriteForTesting {
            writeForTesting(windows)
            widgetSharingError = nil
            return
        }
        guard !skipsSnapshotIOForTesting else { return }
        let marks = exportedCustomMarks()
        let stamp = now
        enqueueSnapshotWrite({
            try LocalQuotaSnapshot.writeWidgetSnapshot(windows: windows, customMarks: marks, now: stamp)
        }, completion: { [weak self] succeeded in
            guard let self else { return }
            if succeeded {
                self.widgetSharingError = nil
                UserDefaults(suiteName: LocalQuotaSnapshot.appGroupId)?.set(self.platformOrder, forKey: "platformOrder")
                #if canImport(WidgetKit)
                WidgetCenter.shared.reloadAllTimelines()
                #endif
            } else {
                self.widgetSharingError = "Widgets cannot access the shared quota cache." + sentenceGap
                    + "Install a build with native widget sharing enabled."
            }
        })
    }

    /// Order-preserving de-duplication in roughly linear time.  `QuotaWindow`
    /// is only `Equatable`, so the old `unique.contains` loop was quadratic in
    /// the size of a fleet pull.  Equal windows always share `id`, `provider`
    /// and `label`, so only windows in the same bucket are compared.
    static func uniqueWindows(_ candidates: [QuotaWindow]) -> [QuotaWindow] {
        var unique: [QuotaWindow] = []
        unique.reserveCapacity(candidates.count)
        var buckets: [String: [Int]] = [:]
        for window in candidates {
            let key = window.id + "\u{1F}" + window.provider + "\u{1F}" + window.label
            if let indices = buckets[key], indices.contains(where: { unique[$0] == window }) { continue }
            buckets[key, default: []].append(unique.count)
            unique.append(window)
        }
        return unique
    }

    /// Writes (or, with `nil`, removes) the local-only BotFleet handoff file
    /// off the main actor.  Inputs are captured now so later state changes
    /// cannot leak into this snapshot.
    private func enqueueHandoffWrite(windows: [QuotaWindow]?) {
        let issues = self.issues
        let marks = windows == nil ? nil : exportedCustomMarks()
        let alerts = windows == nil ? nil : exportedAlerts(now: now)
        let stamp = now
        enqueueSnapshotWrite({
            if let windows {
                try LocalQuotaSnapshot.write(windows: windows, issues: issues,
                                             customMarks: marks, alerts: alerts, now: stamp,
                                             stampInstallationProvenance: true)
            } else {
                try LocalQuotaSnapshot.remove()
            }
        }, completion: { [weak self] succeeded in
            self?.handoffError = succeeded ? nil : "BotFleet quota sharing is unavailable."
        })
    }

    /// How long one snapshot write waits for its predecessor before giving
    /// up.  The write itself is a bounded file replace; only a stuck disk
    /// can hold a link this long.
    static let snapshotWritePredecessorTimeout: Duration = .seconds(10)

    /// Runs `work` on a background executor after every previously enqueued
    /// write, then reports success back on the main actor.
    func enqueueSnapshotWrite(_ work: @escaping @Sendable () throws -> Void,
                                      completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard !snapshotWritesClosedForTermination else { return }
        let previous = snapshotWriteChain
        snapshotWriteChain = Task.detached(priority: .utility) {
            // A predecessor stuck on a disk write must not stall every later
            // handoff and widget write indefinitely while the stale file
            // still looks current.  Wait with a deadline: on timeout this
            // link reports failure (which surfaces as the handoff/widget
            // error) and completes, so the chain behind it moves again.  The
            // skipped write is superseded by the next refresh's snapshot.
            let predecessorFinished = await SnapshotWriteDrain.wait(
                for: previous, timeout: Self.snapshotWritePredecessorTimeout)
            guard predecessorFinished else {
                await completion(false)
                return
            }
            let succeeded: Bool
            do { try work(); succeeded = true } catch { succeeded = false }
            await completion(succeeded)
        }
    }

    private func refreshRunawayUsageState(recordSamples: Bool) {
        guard localEnabled, hasCurrentLocalRead else {
            updateActiveAnomalies([])
            activePlanChanges = []
            return
        }
        if recordSamples {
            BurnRateMonitor.record(localWindows, now: now, historyURL: burnRateHistoryURL)
        }
        let masked = maskedWindowIds
        let currentKeys = Set(localWindows.compactMap { window -> String? in
            let snapshot = QuotaWindowSnapshot(window: window, now: now)
            guard snapshot.isFresh, window.hasReading,
                  !window.isSupplementaryVideoQuota, !masked.contains(window.id),
                  issues[window.canonicalProviderKey] == nil,
                  !disabledSources.contains(window.source ?? "") else { return nil }
            return Self.runawayKey(window.canonicalProviderKey, window.id)
        })
        guard !currentKeys.isEmpty else {
            updateActiveAnomalies([])
            activePlanChanges = []
            return
        }
        // One read feeds both the runaway check and plan-change detection.
        // The menu-bar refresh runs on the main actor.
        let samples = BurnRateMonitor.loadSamples(historyURL: burnRateHistoryURL)
        // Settings text is a provider-level signal.  It has to join the skip
        // set before anomalies are published, or the red card and the
        // notification still fire beside the teal plan-change card.
        let manualProviders = Set(platformCustomInfo.compactMap { key, info in
            info.mentionsPlanChange ? key : nil
        })
        let anomalies = BurnRateMonitor.evaluate(baseline: anomalyBaselineMultiplier,
                                                  peak: anomalyPeakMultiplier,
                                                  now: now,
                                                  samples: samples)
            .filter { currentKeys.contains(Self.runawayKey($0.providerKey, $0.windowId)) }
            .filter { !manualProviders.contains($0.providerKey) }
        updateActiveAnomalies(anomalies, measuredWindowKeys: currentKeys)
        // Plan changes: automatic discontinuity detection plus the owner's
        // explicit Settings-text signal.  Either one puts the window in the
        // informational plan-change state instead of a runaway alert.
        var planChanges = BurnRateMonitor.evaluatePlanChanges(now: now, samples: samples)
            .filter { $0.isActive(now: now) }
            .filter { currentKeys.contains(Self.runawayKey($0.providerKey, $0.windowId)) }
        for window in localWindows {
            let providerKey = window.canonicalProviderKey
            guard manualProviders.contains(providerKey),
                  currentKeys.contains(Self.runawayKey(providerKey, window.id)),
                  !planChanges.contains(where: { $0.providerKey == providerKey && $0.windowId == window.id })
            else { continue }
            planChanges.append(AnomalyDetector.PlanChange(providerKey: providerKey,
                                                          windowId: window.id,
                                                          changedAt: nil,
                                                          isManual: true))
        }
        activePlanChanges = planChanges
        guard !anomalies.isEmpty else { return }

        var groups: [String: [AnomalyDetector.Anomaly]] = [:]
        var order: [String] = []
        for anomaly in anomalies {
            let key = Self.runawayKey(anomaly.providerKey, anomaly.windowId) + "|" + anomaly.kind.rawValue
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(anomaly)
        }
        for key in order {
            guard let group = groups[key] else { continue }
            let kind: UsageAlertKind = group[0].kind == .vsPeak ? .runaway : .anomaly
            guard alarmManager.preferences[kind].enabled else { continue }
            guard anomalyLocalEligibility[key] != false else { continue }
            let lastSent = lastRunawayAlertAt[key] ?? -.infinity
            guard now.timeIntervalSince1970 - lastSent >= BurnRateMonitor.alertCooldown else { continue }
            let matchingDisplayRow = self.displaySections.first { row in
                row.section.windows.contains { $0.window.id == group[0].windowId }
            }
            let matchingSnapshot = self.displaySections.flatMap { $0.section.windows }
                .first { $0.window.id == group[0].windowId }
                ?? self.sections.flatMap(\.windows).first { $0.window.id == group[0].windowId }

            let provLabel: String
            if let matchingDisplayRow, matchingDisplayRow.isPool {
                provLabel = matchingDisplayRow.title
            } else {
                provLabel = self.sections.first { $0.providerKey == group[0].providerKey }?.providerLabel
                    ?? group[0].providerKey.capitalized
            }

            let winLabel: String?
            if let matchingSnapshot {
                let rawLabel = matchingSnapshot.window.label.trimmingCharacters(in: .whitespacesAndNewlines)
                if !rawLabel.isEmpty {
                    winLabel = rawLabel
                } else {
                    let caption = glanceMeterCaption(matchingSnapshot)
                    winLabel = caption != "Quota" ? "\(caption) window" : "Quota window"
                }
            } else {
                winLabel = self.sections.flatMap(\.windows)
                    .first { $0.window.id == group[0].windowId }?.window.label
            }

            let notification = BurnRateNotification(
                anomalies: group,
                sound: alarmManager.preferences[group[0].kind == .vsPeak ? .runaway : .anomaly].sound,
                providerLabel: provLabel,
                windowLabel: winLabel
            )
            if alarmManager.preferences[kind].enabled {
                if let runawayNotificationForTesting {
                    runawayNotificationForTesting(notification)
                } else {
                    alarmManager.deliverRunawayUsageAlert(notification)
                }
            }
            lastRunawayAlertAt[key] = now.timeIntervalSince1970

            let comp = group[0].kind == .vsPeak ? "measured peak" : "available-history average"
            let mult = group[0].multiplier.formatted(.number.precision(.fractionLength(1)))
            let record = RunawayAlertRecord(
                timestamp: group[0].observedAt ?? now,
                providerKey: group[0].providerKey,
                providerLabel: provLabel,
                windowId: group[0].windowId,
                windowLabel: winLabel ?? group[0].windowId,
                multiplier: group[0].multiplier,
                comparison: comp,
                summary: "\(provLabel)\(winLabel.map { " (\($0))" } ?? "") is burning at \(mult)× your \(comp).",
                ratePercentPerHour: group[0].ratePercentPerHour,
                comparisonRatePercentPerHour: group[0].comparisonRatePercentPerHour,
                historyCoverageHours: group[0].historyCoverageHours
            )
            appendRunawayAlert(record)
        }
        lastRunawayAlertAt = lastRunawayAlertAt.filter { now.timeIntervalSince1970 - $0.value <= 30 * 86_400 }
        defaults.set(lastRunawayAlertAt, forKey: "runawayAlertLastSent")
    }

    // MARK: - Muse Plugin Evaluation

    /// Reads the Muse session store alongside the quota refresh paths and
    /// applies the result.  Mirrors the session-file reader's test guard: an
    /// injected quota read must not silently start a real file scan in an
    /// offline test.
    func refreshMuseCodePlugin() {
        guard localEnabled else {
            museCodeReport = nil
            museCodeIssue = nil
            museCodeBurnAlert = nil
            museCodeStandardSessionAlert = nil
            return
        }
        if museCodeReadForTesting == nil,
           skipsSnapshotIOForTesting || localReadForTesting != nil || localResultForTesting != nil
                || sessionFileReadForTesting != nil || sessionAccountIDForTesting != nil
                || serverFetchForTesting != nil { return }
        guard museCodeRequest == nil else { return }
        let generation = museCodeReadGeneration
        let readForTesting = museCodeReadForTesting
        museCodeRequest = Task { [weak self] in
            let result: MuseCodeSessionResult?
            if let readForTesting {
                result = await readForTesting()
            } else {
                result = await Task.detached(priority: .utility) {
                    MuseCodeSessionReader().read()
                }.value
            }
            guard let self else { return }
            guard generation == self.museCodeReadGeneration else { return }
            self.museCodeRequest = nil
            guard !Task.isCancelled, self.localEnabled else { return }
            if let result { self.applyMuseCodeResult(result) }
        }
    }

    /// Applies one session-store reading: page state first, then the alert
    /// events, then the optional Usage Monitor bridge.
    func applyMuseCodeResult(_ result: MuseCodeSessionResult) {
        museCodeReport = result.report
        museCodeIssue = result.issue
        guard let report = result.report else {
            museCodeBurnAlert = nil
            museCodeStandardSessionAlert = nil
            return
        }
        evaluateMuseCodeAlerts(report: report)
        if museCodeUsageBridgeEnabled { enqueueMuseCodeBridge(report: report) }
    }

    private func evaluateMuseCodeAlerts(report: MuseCodeSessionReport) {
        guard museCodeBurnAlertsEnabled else {
            museCodeBurnAlert = nil
            museCodeStandardSessionAlert = nil
            return
        }
        let burn = MuseCodeBurnMonitor.evaluateBurn(report: report,
                                                     thresholdTokens: museCodeBurnThresholdTokens)
        museCodeBurnAlert = burn
        if let burn,
           now.timeIntervalSince1970 - lastMuseCodeBurnAlertAt >= MuseCodeBurnMonitor.alertCooldown {
            let candidateSentAt = now.timeIntervalSince1970
            if saveMuseCodeAlertState(candidateSentAt, key: "museCodeBurnLastSent") {
                lastMuseCodeBurnAlertAt = candidateSentAt
                alertDispatcher.emit(CodeCapsAlertEvent(
                    kind: .museCodeBurn, title: burn.title, body: burn.body,
                    identifier: "codecaps.musecode.burn." + UUID().uuidString, occurredAt: report.generatedAt))
            }
        }
        // The contributor finding is its own alert kind, independent of the
        // burn threshold, and it is an event, not a share: the detector
        // fires once when a session starts on a standard model or switches
        // to one, and re-arms per session when it returns to a contributor
        // model, so a channel that subscribes to the finding itself (the
        // planned SMS channel is the expected one) never has to piggyback
        // on the burn alert.  Each event carries its own notification
        // identifier, so two sessions' events never replace each other.
        var candidateDetector = museCodeStandardSessionDetector
        let events = candidateDetector.observe(report.currentModelObservations)
        guard let data = try? JSONEncoder().encode(candidateDetector),
              saveMuseCodeAlertState(data, key: Self.museCodeDetectorKey) else { return }
        museCodeStandardSessionDetector = candidateDetector
        if let latest = events.last {
            museCodeStandardSessionAlert = latest
        }
        for event in events {
            alertDispatcher.emit(CodeCapsAlertEvent(
                kind: .museCodeStandardSession, title: event.title, body: event.body,
                identifier: "codecaps.musecode.standard-session.\(event.sessionId)." + UUID().uuidString,
                occurredAt: event.observedAt))
        }
    }

    /// Failed persistence leaves both the live detector/throttle and the cached
    /// defaults at their previous state, so a later poll can attempt the event.
    private func saveMuseCodeAlertState(_ value: Any, key: String) -> Bool {
        let previous = defaults.object(forKey: key)
        defaults.set(value, forKey: key)
        let saved = museCodeAlertSynchronizeForTesting?(key) ?? defaults.synchronize()
        guard saved else {
            if let previous { defaults.set(previous, forKey: key) }
            else { defaults.removeObject(forKey: key) }
            return false
        }
        return true
    }

    /// One worker plans, posts, and commits baselines in order.
    private func enqueueMuseCodeBridge(report: MuseCodeSessionReport) {
        guard museCodeUsageBridgeEnabled else { return }
        if museCodePendingBridgeReport == nil || report.generatedAt >= museCodePendingBridgeReport!.generatedAt {
            museCodePendingBridgeReport = report
        }
        guard museCodeBridgeTask == nil, !museCodeIngestTokenBusy else { return }
        let workerGeneration = museCodeBridgeGeneration
        museCodeBridgeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.museCodeBridgeTask = nil
                if self.museCodeUsageBridgeEnabled, !self.museCodeIngestTokenBusy,
                   let pending = self.museCodePendingBridgeReport {
                    self.enqueueMuseCodeBridge(report: pending)
                }
            }
            while workerGeneration == self.museCodeBridgeGeneration,
                  self.museCodeUsageBridgeEnabled, !self.museCodeIngestTokenBusy,
                  let next = self.museCodePendingBridgeReport {
                self.museCodePendingBridgeReport = nil
                let completed = await self.postMuseCodeBridge(report: next, generation: workerGeneration)
                // A credential or enablement change invalidates this worker.  Its defer
                // starts a fresh main-actor worker for any newer pending report.
                guard workerGeneration == self.museCodeBridgeGeneration else { break }
                // Failure waits for a later refresh; it never retries immediately.
                if !completed { break }
            }
        }
    }

    private func canPostMuseCodeBridge(generation: UInt64) -> Bool {
        museCodeUsageBridgeEnabled && !museCodeIngestTokenBusy && generation == museCodeBridgeGeneration
    }

    /// The pending plan is saved before I/O and replayed with its exact event IDs.
    /// A newer snapshot cannot change the quantity of an uncertain earlier post.
    private func postMuseCodeBridge(report: MuseCodeSessionReport, generation: UInt64,
                                    showNoNewStatus: Bool = true) async -> Bool {
        guard canPostMuseCodeBridge(generation: generation) else { return true }
        do {
            var checkpoint = try loadMuseCodeBridgeCheckpoint()
            let replayingPending = checkpoint.pending != nil
            if checkpoint.pending == nil {
                let plan = MuseCodeDeltaPlanner.plan(observations: report.latestObservations,
                                                     previous: checkpoint.observations)
                guard !plan.events.isEmpty else {
                    checkpoint.observations = plan.updated
                    try saveMuseCodeBridgeCheckpoint(checkpoint)
                    if showNoNewStatus {
                        museCodeBridgeStatus = report.latestObservations.isEmpty
                            ? "No Muse sessions to post." : "No new Muse tokens to post."
                    }
                    return true
                }
                checkpoint.pending = MuseCodeBridgeCheckpoint.Pending(events: plan.events, updated: plan.updated)
                try saveMuseCodeBridgeCheckpoint(checkpoint)
            }
            guard let pending = checkpoint.pending else { return false }
            let token: String?
            if let museCodeTokenReadForTesting { token = await museCodeTokenReadForTesting() }
            else {
                token = await TokenStore.read(server: MuseCodeSessionIngest.endpoint.absoluteString,
                                               service: TokenStore.museCodeIngestService)
            }
            guard canPostMuseCodeBridge(generation: generation) else { return true }
            guard let token = token.map(sanitizedToken(_:)), !token.isEmpty else {
                museCodeBridgeStatus = "Save the Muse ingest token in the bridge setup."
                return false
            }
            let events = pending.events.map { MuseCodeSessionIngest.event(observation: $0.observation, delta: $0.delta) }
            let summary: MuseCodeIngestSummary
            if let museCodePublishForTesting {
                summary = try await museCodePublishForTesting(events, MuseCodeSessionIngest.endpoint, token)
            } else {
                summary = try await museCodePoster.publish(events: events, to: MuseCodeSessionIngest.endpoint, token: token,
                    shouldContinue: { [weak self] in
                        await self?.canPostMuseCodeBridge(generation: generation) == true
                    })
            }
            guard summary.sent == events.count, summary.rejected == 0 else {
                if canPostMuseCodeBridge(generation: generation) {
                    museCodeBridgeStatus = "Usage Monitor rejected token events.\u{00A0} Pending events were retained."
                }
                return false
            }
            // Baselines belong to the immutable receiver and producer, not its token.
            // Acknowledged old-token work must not be counted again after rotation.
            checkpoint.observations = pending.updated
            checkpoint.pending = nil
            try saveMuseCodeBridgeCheckpoint(checkpoint)
            guard canPostMuseCodeBridge(generation: generation) else { return true }
            museCodeBridgeStatus = "Posted \(summary.sent) token events: \(summary.persisted) persisted, \(summary.duplicates) duplicates, \(summary.rejected) rejected."
            if replayingPending {
                return await postMuseCodeBridge(report: report, generation: generation, showNoNewStatus: false)
            }
            return true
        } catch {
            guard canPostMuseCodeBridge(generation: generation) else { return true }
            museCodeBridgeStatus = "Bridge submission could not be confirmed.\u{00A0} The saved pending events will be checked on the next refresh."
            return false
        }
    }

    private func loadMuseCodeBridgeCheckpoint() throws -> MuseCodeBridgeCheckpoint {
        if let data = defaults.data(forKey: "museCodeIngestCheckpoint") {
            guard data.count <= 8_388_608 else { throw MuseCodeBridgeCheckpoint.Failure.invalid }
            let checkpoint = try JSONDecoder().decode(MuseCodeBridgeCheckpoint.self, from: data)
            guard checkpoint.hasExpectedScope else { throw MuseCodeBridgeCheckpoint.Failure.invalid }
            return checkpoint
        }
        var checkpoint = MuseCodeBridgeCheckpoint()
        if let data = defaults.data(forKey: "museCodeIngestObservations") {
            checkpoint.observations = try JSONDecoder().decode([String: MuseCodeSessionObservation].self, from: data)
        }
        guard checkpoint.hasExpectedScope else { throw MuseCodeBridgeCheckpoint.Failure.invalid }
        return checkpoint
    }

    private func saveMuseCodeBridgeCheckpoint(_ checkpoint: MuseCodeBridgeCheckpoint) throws {
        defaults.set(try JSONEncoder().encode(checkpoint), forKey: "museCodeIngestCheckpoint")
        guard defaults.synchronize() else { throw MuseCodeBridgeCheckpoint.Failure.persistence }
    }

    @discardableResult
    func saveMuseCodeIngestToken(_ raw: String) async -> Bool {
        guard !museCodeIngestTokenBusy else { return false }
        let token = sanitizedToken(raw)
        guard !token.isEmpty else { museCodeIngestTokenStatus = "Enter the Muse ingest token."; return false }
        museCodeIngestTokenBusy = true
        museCodeBridgeGeneration &+= 1
        defer { finishMuseCodeTokenChange() }
        do {
            if let museCodeTokenSaveForTesting { try await museCodeTokenSaveForTesting(token) }
            else {
                try await TokenStore.save(token, server: MuseCodeSessionIngest.endpoint.absoluteString,
                                           service: TokenStore.museCodeIngestService)
            }
            museCodeHasSavedIngestToken = true
            defaults.set(true, forKey: "museCodeHasSavedIngestToken")
            museCodeIngestTokenStatus = "Muse ingest token saved."
            return true
        } catch { museCodeIngestTokenStatus = "Keychain could not save the Muse ingest token."; return false }
    }

    func reauthorizeMuseCodeIngestToken() async {
        guard !museCodeIngestTokenBusy else { return }
        museCodeIngestTokenBusy = true
        museCodeBridgeGeneration &+= 1
        defer { finishMuseCodeTokenChange() }
        let token: String?
        if let museCodeTokenReauthorizeForTesting { token = await museCodeTokenReauthorizeForTesting() }
        else {
            token = await TokenStore.readAllowingInteraction(server: MuseCodeSessionIngest.endpoint.absoluteString,
                                                             service: TokenStore.museCodeIngestService)
        }
        guard let token, !sanitizedToken(token).isEmpty else {
            museCodeIngestTokenStatus = "The saved Muse ingest token is unavailable in Keychain."
            return
        }
        museCodeHasSavedIngestToken = true
        defaults.set(true, forKey: "museCodeHasSavedIngestToken")
        museCodeIngestTokenStatus = "Saved Muse ingest token authorized."
    }

    func forgetMuseCodeIngestToken() async {
        guard !museCodeIngestTokenBusy else { return }
        museCodeIngestTokenBusy = true
        museCodeBridgeGeneration &+= 1
        defer { finishMuseCodeTokenChange() }
        do {
            if let museCodeTokenDeleteForTesting { try await museCodeTokenDeleteForTesting() }
            else {
                try await TokenStore.delete(server: MuseCodeSessionIngest.endpoint.absoluteString,
                                             service: TokenStore.museCodeIngestService)
            }
            museCodeHasSavedIngestToken = false
            defaults.removeObject(forKey: "museCodeHasSavedIngestToken")
            museCodeUsageBridgeEnabled = false
            museCodeIngestTokenStatus = "Muse ingest token forgotten."
        } catch { museCodeIngestTokenStatus = "Keychain could not forget the Muse ingest token." }
    }

    private func finishMuseCodeTokenChange() {
        museCodeIngestTokenBusy = false
        if museCodeUsageBridgeEnabled, let museCodeReport { enqueueMuseCodeBridge(report: museCodeReport) }
    }

    private func appendRunawayAlert(_ record: RunawayAlertRecord) {
        var list = runawayAlertHistory
        list.insert(record, at: 0)
        if list.count > 50 { list = Array(list.prefix(50)) }
        runawayAlertHistory = list
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: "runawayAlertHistory")
        }
    }

    func clearRunawayAlertHistory() {
        runawayAlertHistory = []
        defaults.removeObject(forKey: "runawayAlertHistory")
    }

    public func clearResetAlertHistory() {
        alarmManager.clearAlertHistory()
    }

    private static func runawayKey(_ providerKey: String, _ windowId: String) -> String {
        "\(providerKey)\u{1f}\(windowId)"
    }

    private nonisolated static func readLocalSources(
        preferences: QuotaReaderPreferences = .init()
    ) async -> LocalQuotaResult {
        let registry = LocalQuotaReaderRegistry.configured(zCodeCredentialProvider: {
            await ZAIQuotaCredentialStore.shared.load()
        }, mimoCredentialProvider: {
            await MiMoQuotaCredentialStore.shared.load()
        })
        async let registered = registry.read(preferences: preferences)
        async let antigravity = AntigravitySummaryReader().read()
        var result = await registered
        let summary = await antigravity
        var windows = result.windows
        var issues = result.issues
        if summary.windows.contains(where: { $0.boundedRemainingPercent != nil }) {
            windows.removeAll { $0.canonicalProviderKey == "google-antigravity" }
            windows += summary.windows
            issues["google-antigravity"] = nil
        } else if issues["google-antigravity"] == nil,
                  let summaryIssue = summary.issues["google-antigravity"],
                  AntigravitySummaryReader.wantsSignIn {
            // The grouped reader is the only one that reads the weekly pool,
            // and it asked for a sign-in only the owner can finish.  Nothing
            // else brings that reading back, so its words are the useful ones
            // -- but only when the per-model reader has nothing to say.
            issues["google-antigravity"] = summaryIssue
        }
        result = LocalQuotaResult(windows: windows, issues: issues,
                                  consentNeeded: result.consentNeeded)
        // One reader's "could not read" placeholder says nothing when another
        // reader of the same provider has a reading (Grok Bot's gbu and
        // DashboardService), and used to be drawn as an empty second bar.
        return result.droppingSupersededPlaceholders()
    }

    private nonisolated static func readLocalResult(useLocal: Bool,
                                                    testingResult: LocalQuotaResult?,
                                                    preferences: QuotaReaderPreferences) async -> LocalQuotaResult? {
        guard useLocal else { return nil }
        if let testingResult { return testingResult }
        return await readLocalSources(preferences: preferences)
    }
}

func resetCountdown(_ reset: Date?, now: Date) -> String {
    guard let reset else { return "Reset time unavailable" }
    let seconds = reset.timeIntervalSince(now)
    guard seconds > 0 else { return "Reset passed · awaiting refresh" }
    let minutes = max(1, Int(ceil(seconds / 60)))
    if minutes >= 1440 { return "Resets in \(minutes / 1440)d \((minutes % 1440) / 60)h" }
    if minutes >= 60 { return "Resets in \(minutes / 60)h \(minutes % 60)m" }
    return "Resets in \(minutes)m"
}

// MARK: - Alert export for the iOS companion

extension MonitorModel {
    /// The alerts the companion should raise, in the same shape it reads.
    ///
    /// Owner request 2026-10-08: "iOS should have info about heavy anomalies in
    /// usage or runaway usage like the mac."  The decision is made **here** and
    /// shipped as data, rather than recomputed on the phone, for two reasons.
    ///
    /// The rules need this Mac's burn-rate history — a per-machine file of
    /// measured hourly intervals built from local readings.  The companion has
    /// no access to it and could not reproduce the comparison, so a phone-side
    /// implementation would either alert on much weaker evidence or not at all.
    ///
    /// And the identity matters more than the text: if each surface evaluated
    /// its own thresholds they could disagree about whether something was
    /// anomalous, which is worse than one surface being silent.  One decision,
    /// two notifications.
    ///
    /// `id` is stable for a given anomaly so the companion can raise it once
    /// rather than once per poll — this payload is rewritten on every refresh.
    func exportedAlerts(now: Date = Date()) -> [LocalQuotaSnapshot.AlertPayload] {
        var out: [LocalQuotaSnapshot.AlertPayload] = []
        let formatter = ISO8601DateFormatter()

        // Runaway usage currently burning far faster than the owner's own
        // pattern.  Only the live set, so a resolved anomaly stops being
        // re-offered on the next poll.
        for anomaly in detectedUsageAnomalies {
            let key = Self.runawayKey(anomaly.providerKey, anomaly.windowId) + "|" + anomaly.kind.rawValue
            if let payload = anomalyOccurrencePayloads[key] { out.append(payload) }
        }
        out.append(contentsOf: activeExhaustionAlerts.values)
        for record in alarmManager.detectedResetHistory where now.timeIntervalSince(record.timestamp) < 24 * 3_600 {
            out.append(LocalQuotaSnapshot.AlertPayload(
                id: record.id, kind: record.isVendorReset ? "vendorReset" : "quotaReset",
                providerKey: record.providerKey, providerTitle: record.providerTitle,
                windowLabel: record.windowLabel, summary: record.body,
                occurredAt: formatter.string(from: record.timestamp)))
        }
        return out.map { alert in
            LocalQuotaSnapshot.AlertPayload(
                id: QuotaPublisher.producerInstanceId + "|" + SHA256.hash(data: Data(alert.id.utf8))
                    .map { String(format: "%02x", $0) }.joined(),
                kind: alert.kind, providerKey: alert.providerKey, providerTitle: alert.providerTitle,
                windowLabel: alert.windowLabel, summary: alert.summary, occurredAt: alert.occurredAt)
        }
    }
}
