import AppKit
import QuotaCore
import SwiftUI

/// The status-item popover.  Read-only, one row per platform, plus three
/// affordances in the footer.  Glance never renders a `PlatformCard`; the
/// Console never renders a `GlanceRow`.
///
/// The header is one line on one centre line: the name, then the From Mac /
/// From Fleet switch, and on the right the All reset-alarm bell, the count, the
/// time and the refresh button — "All • 6 of 7 • 4:27 PM".  `GlanceHeaderBar`
/// lays it out.
struct GlancePopover: View {
    @ObservedObject var model: MonitorModel
    /// Set by AppDelegate while the console window is elevated above the
    /// popover.  The popover is fully covered then, so the runaway marquee is
    /// stopped rather than left animating for a window nobody can see.
    @ObservedObject var occlusion: GlanceOcclusionState
    var openConsole: (ConsolePage) -> Void
    var openAlert: (String, String?, Date?) -> Void
    /// The Dashboard has its own entry point rather than a fixed page, so the gear
    /// and `⌘,` land in the same place: the Dashboard page last used.
    var openSettings: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    /// Rows the owner has expanded inline.  Lives in the popover so it survives
    /// re-renders while the popover is open, and is cleared when the popover
    /// dismisses — persisting across launches would imply the popover remembers
    /// state about platforms that may not even be installed tomorrow.
    @State private var expandedIds: Set<String>

    /// `initiallyExpanded` exists for the PNG render test, which has no pointer
    /// to click a row with.
    init(model: MonitorModel,
         openConsole: @escaping (ConsolePage) -> Void,
         openSettings: @escaping () -> Void,
         openAlert: @escaping (String, String?, Date?) -> Void = { _, _, _ in },
         initiallyExpanded: Set<String> = [],
         occlusion: GlanceOcclusionState = GlanceOcclusionState()) {
        self.model = model
        self.occlusion = occlusion
        self.openConsole = openConsole
        self.openSettings = openSettings
        self.openAlert = openAlert
        _expandedIds = State(initialValue: initiallyExpanded)
    }

    private var localSections: [DisplaySection] { model.displaySections }
    private var fleetGroups: [FleetGroup] { model.fleetGroups }
    private var showsFleetSetup: Bool { !model.syncEnabled && !model.serverEnabled }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView { content.padding(.vertical, Metrics.glanceListPadding) }
                .background(Theme.background)
            Divider()
            footer
        }
        .frame(width: Metrics.glanceWidth)
        .foregroundStyle(Theme.ink)
        // `model.accent`, not `Theme.accent`: this popover is a window that is
        // often already open when the owner picks a colour, and `Theme.accent`
        // is a computed `UserDefaults` read with nothing to observe it.  The
        // body was never re-evaluated, so From Mac / From Fleet, the bell and
        // Dashboard kept the colour resolved when the window was built
        // (owner report 2026-10-09).
        .tint(model.accentColor)
        // The popover's own material is a vibrancy blur; the header and footer
        // need an opaque surface or they read as grey bars.
        .background(Theme.surface)
    }

    // MARK: - Header

    private var header: some View {
        GlanceHeaderBar(view: $model.glanceView,
                        alarmsAll: $model.alarmsAll,
                        model: model,
                        count: headerParts.first,
                        time: headerParts.count > 1 ? headerParts[1] : nil,
                        isRefreshing: model.isRefreshing,
                        refresh: { model.refresh() },
                        openSettings: openSettings)
    }

    /// "6 of 7" and "4:27 PM", live: the count and the time of the last read.
    private var headerParts: [String] {
        glanceHeaderParts(view: model.glanceView,
                          reporting: model.reportingCount,
                          total: model.sections.count,
                          sources: fleetGroups.count,
                          checked: headerChecked)
    }

    private var headerChecked: Date? {
        model.glanceView == .fromFleet ? (model.lastPullTime ?? model.lastChecked) : model.lastChecked
    }

    private func toggleExpanded(_ id: String) {
        if expandedIds.contains(id) {
            expandedIds.remove(id)
        } else {
            expandedIds.insert(id)
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch model.glanceView {
        case .fromMac: fromMacContent
        case .fromFleet: fleetContent
        }
    }

    @ViewBuilder
    private var fromMacContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if localSections.isEmpty && !model.localEnabled {
                GlanceEmptyState(
                    symbol: "laptopcomputer",
                    title: "Local Readers Are Off",
                    message: "This Mac is not reading any AI plan right now." + sentenceGap
                        + "Turn on readings from this Mac in the Dashboard.",
                    actionTitle: "Open Dashboard") { openConsole(.settingsSourcesFleet) }
            } else {
                ForEach(Array(localSections.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        rowDivider
                    }
                    glanceRow(row, issue: model.rowIssue(for: row.providerKey), origin: .local)
                }
            }
            if !model.visiblePlanChanges.isEmpty {
                Spacer().frame(height: 8)
                planChangeSection
            }
            if !consentMessages.isEmpty {
                Spacer().frame(height: 10)
                VStack(alignment: .leading, spacing: 6) {
                    // Audit fix #7: surface every provider that needs consent,
                    // not just the first one.  Today only Anthropic hits this,
                    // but a future provider that gains a one-time step should
                    // not have to claw its way past the alphabetically first.
                    ForEach(consentMessages, id: \.self) { message in
                        ConsentRow(message: message) { openConsole(.settingsSourcesFleet) }
                            .padding(.horizontal, Metrics.glanceGutter)
                    }
                }
            }
            if showsFleetSetup {
                Spacer().frame(height: Metrics.glanceSetupGap)
                FleetSetupRow { openConsole(.settingsSourcesFleet) }
                    .padding(.horizontal, Metrics.glanceGutter)
            }
        }
    }

    /// Informational plan-change notices, shown instead of runaway alerts
    /// while the baseline recalibrates.  Placed below quotas with dismiss button.
    private var planChangeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(model.visiblePlanChanges, id: \.planChangeId) { change in
                PlanChangeGlanceCard(
                    change: change,
                    providerLabel: model.sections.first { $0.providerKey == change.providerKey }?.providerLabel
                        ?? change.providerKey,
                    windowLabel: model.displaySections.flatMap { $0.section.windows }
                        .first { $0.window.id == change.windowId }
                        .map { glanceMeterCaption($0) },
                    accentColor: model.accentColor,
                    onDismiss: { model.dismissPlanChange(change.planChangeId) }
                )
            }
        }
        .padding(.horizontal, Metrics.glanceGutter)
    }

    @ViewBuilder
    private var fleetContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if fleetGroups.isEmpty {
                if model.serverEnabled {
                    GlanceEmptyState(
                        symbol: "arrow.down.circle",
                        title: "No Readings From Other Devices",
                        message: model.serverError
                            ?? ("Your other devices have not reported yet." + sentenceGap
                                + "Readings appear here after the next check."),
                        actionTitle: "Open Dashboard") { openConsole(.settingsSourcesFleet) }
                } else {
                    GlanceEmptyState(
                        symbol: "arrow.up.arrow.down.circle",
                        title: "Other Devices Are Not Connected",
                        message: "All Sources shows this Mac plus plans shared from your other devices."
                            + sentenceGap + "Add the share address and its read token in the Dashboard.",
                        actionTitle: "Connect Other Devices") { openConsole(.settingsSourcesFleet) }
                }
            } else {
                // One heading band per reporting source, so a row always says
                // who reported it without a per-row badge.  The toggle already
                // says these are fleet rows, so "FLEET" is never repeated.
                ForEach(Array(fleetGroups.enumerated()), id: \.element.id) { groupIndex, group in
                    if groupIndex > 0 {
                        Spacer().frame(height: Metrics.glanceGroupGap)
                    }
                    groupHeader(group)
                    ForEach(Array(group.rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 {
                            rowDivider
                        }
                        glanceRow(row, issue: nil, origin: .fleet, expansionKey: "\(group.id)|\(row.id)")
                    }
                }
            }
        }
    }

    private func glanceRow(_ row: DisplaySection, issue: String?, origin: QuotaOrigin,
                           expansionKey: String? = nil) -> some View {
        let key = expansionKey ?? row.id
        let hasAnomaly = model.hasActiveRunawayAnomaly(for: row)
        return GlanceRow(row: row,
                         now: model.now,
                         issue: issue,
                         origin: origin,
                         markStyle: model.glanceMarkStyle(for: row.id),
                         showsAlarmToggle: !model.alarmsAll,
                         isAlarmEnabled: model.isProviderAlarmSelected(row.id),
                         showsExtraMeters: glanceRowShowsExtraMeters(row, origin: origin),
                         isExpanded: expandedIds.contains(key),
                         hasAnomaly: hasAnomaly,
                         pacingHighlights: model.pacingColorHighlights,
                         isAtRisk: model.platformIsAtRisk(row.providerKey),
                         customInfo: model.platformCustomInfo[row.providerKey],
                         historyModel: model,
                         onTap: { toggleExpanded(key) },
                         onToggleAlarm: { model.toggleAlarm(for: row.id) })
    }

    /// "REPORTED 9:12 AM", or "REPORTED OCT 18, 9:12 AM" once the reading is
    /// no longer from today: the source's latest reading, on the right of its
    /// heading band.  The stamp lives here rather than under every row, where
    /// it truncated.
    private func fleetGroupReported(_ group: FleetGroup) -> String? {
        let latest = group.rows.flatMap(\.section.windows).compactMap(\.observedAt).max()
        return latest.map { "REPORTED \(glanceReportedStamp($0, now: model.now).uppercased())" }
    }

    /// The short issue text for every reader whose saved login is on this Mac
    /// but unreadable until the owner allows this build once.  Glance is the
    /// surface that actually gets opened, so it has to say so - for each
    /// provider that needs the one-time step, not just the first one.
    private var consentMessages: [String] {
        model.consentNeeded.sorted().compactMap { model.issues[$0] }
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(height: Metrics.glanceDividerHeight)
            .padding(.horizontal, Metrics.glanceGutter)
    }

    /// A source's heading: its name in small caps on a band darker than the
    /// list, full width, with the time of its latest reading on the right.
    private func groupHeader(_ group: FleetGroup) -> some View {
        HStack(spacing: 8) {
            Text(glanceFleetGroupHeading(glanceFleetSourceLabel(group.title)))
                .font(.caption2.weight(.bold))
                .tracking(0.8)
                .foregroundStyle(Theme.groupBandLabel)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let reported = fleetGroupReported(group) {
                // Italic, per the owner: the reported time is provenance for
                // the band above it, not a second heading.  Italic separates
                // it from the source name at a glance without dropping the
                // semibold weight it needs to stay legible at 9pt on a band.
                Text(reported)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .italic()
                    .tracking(0.6)
                    .foregroundStyle(Theme.groupBandLabel)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, Metrics.glanceGutter)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Metrics.glanceGroupHeaderHeight)
        .background(Theme.groupBand)
    }

    // MARK: - Footer

    private var hasRunawayNotice: Bool {
        !model.activeRunawayAnomalies.isEmpty
            || (model.runawayAlertHistory.first.map { $0.timestamp.timeIntervalSinceNow > -86_400 } ?? false)
    }

    private func openRunawayFooterAction() {
        if let anomaly = model.activeRunawayAnomalies.first {
            openAlert(anomaly.providerKey, anomaly.windowId, anomaly.observedAt)
        } else if let recent = model.runawayAlertHistory.first {
            openAlert(recent.providerKey, recent.windowId, recent.timestamp)
        } else {
            openConsole(.runawayAlerts)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if hasRunawayNotice {
                Button {
                    openRunawayFooterAction()
                } label: {
                    Image(systemName: model.activeRunawayAnomalies.isEmpty ? "clock.arrow.circlepath" : "flame.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.warning)
                        .frame(width: 24, height: 28)
                }
                .buttonStyle(.plain)
                .help("Runaway Usage Notice: click to inspect")
                .accessibilityLabel("Runaway Usage Notice")

                Button {
                    openRunawayFooterAction()
                } label: {
                    MarqueeText(
                        text: runawayCombinedMarqueeText,
                        font: .system(size: 16, weight: .heavy, design: .rounded),
                        color: Theme.warning,
                        isPaused: occlusion.isOccluded
                    )
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, maxHeight: 28)
                    .background(Theme.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.warning.opacity(0.35), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(runawayFooterAccessibilityLabel)
                .help("Runaway Usage Notice: click to inspect")
            } else if model.isShareFeedStale {
                Button {
                    openConsole(.settingsSourcesFleet)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "antenna.radiowaves.left.and.right.slash")
                            .font(.system(size: 13, weight: .bold))
                        Text("Sharing Stale")
                            .font(.system(.subheadline, design: .rounded).weight(.heavy))
                    }
                    .foregroundStyle(Theme.warning)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Theme.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.warning.opacity(0.35), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help(model.shareFeedStaleHelp)
                .accessibilityLabel("iPhone sharing stale: click for Sync settings")
            } else {
                Spacer()
            }

            openCodeCapsButton
        }
        .padding(.leading, Metrics.glanceGutter)
        .padding(.trailing, 6)
        .frame(height: Metrics.glanceFooterHeight)
    }

    private var openCodeCapsButton: some View {
        Button {
            openConsole(model.displaySections.first.map { .platform($0.id) } ?? .settingsSourcesFleet)
        } label: {
            HStack(spacing: 5) {
                Text("Open CodeCaps")
                Text("⌘1")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Theme.onAccent.opacity(0.75))
            }
        }
        .buttonStyle(GlanceFooterProminentButtonStyle(model: model))
        .help("Open CodeCaps")
        .accessibilityLabel("Open CodeCaps")
    }

    private var runawayFooterItems: [String] {
        if !model.activeRunawayAnomalies.isEmpty {
            // Flattened once for all anomalies, not once per anomaly.
            let displayedWindows = model.displaySections.flatMap { $0.section.windows }
            return model.activeRunawayAnomalies.map { anomaly in
                let matchingSnapshot = displayedWindows
                    .first { $0.window.id == anomaly.windowId }
                    ?? model.sections.flatMap(\.windows).first { $0.window.id == anomaly.windowId }
                let windowLabel = matchingSnapshot.map { glanceMeterCaption($0) }
                let nameWithWindow = runawayNormalizedTitle(
                    providerKey: anomaly.providerKey,
                    windowId: anomaly.windowId,
                    windowLabel: windowLabel
                )
                // Owner wording 2026-10-08: "12.5× vs avg", not "12.5*avg".
                let comp = anomaly.kind == .vsPeak ? "peak" : "avg"
                var parts = ["\(nameWithWindow): \(anomaly.multiplier.formatted(.number.precision(.fractionLength(1))))× vs \(comp)"]
                // One event, one line.  When the rate clears both bars the
                // stronger comparison is the headline and the other is worth a
                // clause rather than a second alert (owner report 2026-10-09:
                // "8.0x the 5hr average" then "8.6x the 7d average", back to
                // back, for one event).
                if anomaly.baselineRatio != nil, anomaly.peakRatio != nil {
                    parts.append("clears both bars")
                }
                // The plain rate needs no prior week to be read, which is the
                // owner's point for it (2026-10-09): one number saying how fast
                // quota is going, averaged over the interval since the last
                // check.
                if let rate = anomaly.ratePercentPerHour {
                    parts.append("\(rate.formatted(.number.precision(.fractionLength(1)))) %/hr")
                }
                return parts.joined(separator: " · ")
            }
        }
        if let recent = model.runawayAlertHistory.first, recent.timestamp.timeIntervalSinceNow > -86_400 {
            let matchingSnapshot = model.displaySections.flatMap { $0.section.windows }
                .first { $0.window.id == recent.windowId }
                ?? model.sections.flatMap(\.windows).first { $0.window.id == recent.windowId }
            let windowLabel = matchingSnapshot.map { glanceMeterCaption($0) }
            let nameWithWindow = runawayNormalizedTitle(
                providerKey: recent.providerKey,
                windowId: recent.windowId,
                windowLabel: windowLabel
            )
            let comp = recent.comparison
            var parts = ["\(nameWithWindow): \(recent.multiplier.formatted(.number.precision(.fractionLength(1))))× vs \(comp) (\(recent.timestamp.formatted(date: .omitted, time: .shortened)))"]
            if let rate = recent.ratePercentPerHour {
                parts.append("\(rate.formatted(.number.precision(.fractionLength(1)))) %/hr")
            }
            return [parts.joined(separator: " · ")]
        }
        return []
    }

    private var runawayCombinedMarqueeText: String {
        let items = runawayFooterItems
        if items.isEmpty { return "" }
        // Owner wording 2026-10-08: "↑USAGE", not "RUNAWAY" — see the note on
        // BurnRateMonitor's notification title.
        let prefix = model.activeRunawayAnomalies.isEmpty ? "RECENT ↑USAGE: " : "↑USAGE: "
        return prefix + items.joined(separator: ", ")
    }

    private var runawayAnomalyFooterDetail: String? {
        if let anomaly = model.activeRunawayAnomalies.first {
            let provider = model.sections.first { $0.providerKey == anomaly.providerKey }?.providerLabel
                ?? anomaly.providerKey
            let comparison = anomaly.kind == .vsPeak ? "measured peak" : "measured average"
            return "\(provider) · \(anomaly.multiplier.formatted(.number.precision(.fractionLength(1))))× \(comparison)"
        }
        if let recent = model.runawayAlertHistory.first, recent.timestamp.timeIntervalSinceNow > -86_400 {
            return "\(recent.providerLabel) · \(recent.multiplier.formatted(.number.precision(.fractionLength(1))))× ↑USAGE (\(recent.timestamp.formatted(date: .omitted, time: .shortened)))"
        }
        return nil
    }

    private var runawayFooterAccessibilityLabel: String {
        let summaries = model.activeRunawayAnomalies.map(\.summary)
        if !summaries.isEmpty {
            return "Runaway Usage Alerts: " + summaries.joined(separator: sentenceGap)
        }
        if let recent = model.runawayAlertHistory.first, recent.timestamp.timeIntervalSinceNow > -86_400 {
            return "Recent Runaway Alert: \(recent.providerLabel) \(recent.multiplier.formatted(.number.precision(.fractionLength(1))))×"
        }
        return "Runaway Usage Alerts"
    }
}

/// Whether the Glance popover is currently covered by the elevated console
/// window.  Owned by AppDelegate and observed by `GlancePopover`; only ever
/// written from the main thread.
final class GlanceOcclusionState: ObservableObject {
    @Published var isOccluded = false
}

struct MarqueeText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let text: String
    var font: Font = .system(size: 13, weight: .bold, design: .rounded)
    var color: Color = Theme.warning
    /// When true the scroll animation is torn down and the text rests at its
    /// leading edge; flipping back to false restarts it.
    var isPaused: Bool = false
    var speed: Double = 30.0
    var gap: CGFloat = 40.0

    @State private var textWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    @State private var isAnimating: Bool = false
    @State private var animationToken: UUID = UUID()

    var body: some View {
        GeometryReader { geo in
            let available = geo.size.width
            let needsScroll = textWidth > (available - 6) && textWidth > 0 && available > 0

            ZStack(alignment: .leading) {
                Text(text)
                    .font(font)
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .fixedSize()
                    .offset(x: needsScroll && !effectivePaused ? offset : 0)

                if needsScroll && !effectivePaused {
                    Text(text)
                        .font(font)
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .fixedSize()
                        .offset(x: offset + textWidth + gap)
                }
            }
            .background(
                Text(text)
                    .font(font)
                    .lineLimit(1)
                    .fixedSize()
                    .hidden()
                    .background(
                        GeometryReader { textGeo in
                            Color.clear.preference(key: MarqueeTextWidthKey.self, value: textGeo.size.width)
                        }
                    )
            )
            .frame(width: available, height: geo.size.height, alignment: .leading)
            .clipped()
            .onPreferenceChange(MarqueeTextWidthKey.self) { measured in
                guard measured > 0, measured != textWidth else { return }
                textWidth = measured
                restartAnimation(needsScroll: measured > (available - 6), width: measured)
            }
            .onChange(of: available) { _, newAvailable in
                restartAnimation(needsScroll: textWidth > (newAvailable - 6), width: textWidth)
            }
            .onChange(of: isPaused) { _, _ in
                restartAnimation(needsScroll: textWidth > (available - 6), width: textWidth)
            }
            .onChange(of: reduceMotion) { _, _ in
                restartAnimation(needsScroll: textWidth > (available - 6), width: textWidth)
            }
        }
    }

    /// Reduce Motion stills the scroll: the text rests at its leading
    /// edge, truncated, instead of sliding forever (Slice 4, MOTION-01).
    private var effectivePaused: Bool { isPaused || reduceMotion }

    private func restartAnimation(needsScroll: Bool, width: CGFloat) {
        // A fresh token invalidates any start still pending in the 1.2 s
        // delay below, and the animation-free transaction replaces the
        // repeat-forever animation on `offset` instead of letting it run on.
        let token = UUID()
        animationToken = token
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) { offset = 0 }
        isAnimating = false
        guard needsScroll && width > 0 && !effectivePaused else { return }

        let cycleDistance = width + gap
        let duration = Double(cycleDistance) / speed

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            guard animationToken == token, !effectivePaused else { return }
            isAnimating = true
            withAnimation(.linear(duration: duration).repeatForever(autoreverses: false)) {
                offset = -cycleDistance
            }
        }
    }
}

private struct MarqueeTextWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

// MARK: - Runaway Anomaly Cards

func runawayNormalizedTitle(providerKey: String, windowId: String, windowLabel: String?) -> String {
    let lowKey = providerKey.lowercased()
    let lowWin = (windowId + " " + (windowLabel ?? "")).lowercased()
    let cadence: String
    if lowWin.contains("5h") || lowWin.contains("5-hour") || lowWin.contains("interval") {
        cadence = "5-hour"
    } else if lowWin.contains("7d") || lowWin.contains("1w") || lowWin.contains("weekly") {
        cadence = "weekly"
    } else if let windowLabel, !windowLabel.isEmpty {
        cadence = windowLabel
    } else {
        cadence = "window"
    }

    if lowKey.contains("antigravity") || lowKey.contains("google") {
        if lowWin.contains("gemini") {
            return "Gemini (\(cadence))"
        } else {
            return "Antigravity Third-Party (\(cadence))"
        }
    } else if lowKey.contains("gemini") {
        return "Gemini (\(cadence))"
    } else if lowKey.contains("minimax") {
        return "MiniMax (\(cadence))"
    } else if lowKey.contains("anthropic") || lowKey.contains("claude") {
        return "Claude Code (\(cadence))"
    } else if lowKey.contains("cursor") {
        return "Cursor (\(cadence))"
    } else if lowKey.contains("openai") || lowKey.contains("codex") {
        return "Codex (\(cadence))"
    } else if lowKey.contains("grok-bot") {
        return "Grok Bot (\(cadence))"
    } else if lowKey.contains("grok") || lowKey.contains("xai") {
        return "Grok (\(cadence))"
    } else {
        return "\(providerKey.capitalized) (\(cadence))"
    }
}

struct RunawayAnomalyGlanceCard: View {
    let anomaly: AnomalyDetector.Anomaly
    let model: MonitorModel
    var onInspect: () -> Void
    var onOpenAllAlerts: () -> Void

    private var normalizedTitle: String {
        let matchingSnapshot = model.displaySections.flatMap { $0.section.windows }
            .first { $0.window.id == anomaly.windowId }
            ?? model.sections.flatMap(\.windows).first { $0.window.id == anomaly.windowId }
        let windowLabel = matchingSnapshot.map { glanceMeterCaption($0) }
        return runawayNormalizedTitle(
            providerKey: anomaly.providerKey,
            windowId: anomaly.windowId,
            windowLabel: windowLabel
        )
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "flame.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.warning)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text("↑USAGE:")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Theme.warning)
                    Text(normalizedTitle)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    let comp = anomaly.kind == .vsPeak ? "peak" : "avg"
                    Text("\(anomaly.multiplier.formatted(.number.precision(.fractionLength(1))))× vs \(comp)")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    if let rate = anomaly.ratePercentPerHour {
                        Text("\(rate.formatted(.number.precision(.fractionLength(1)))) %/hr")
                            .font(.system(.caption, design: .rounded).weight(.bold))
                            .foregroundStyle(Theme.warning)
                    }
                }
            }

            Spacer(minLength: 4)

            Button(action: onInspect) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.warning)
            }
            .buttonStyle(.plain)
            .help("Inspect runaway anomaly in Console")
            .accessibilityLabel("Inspect runaway anomaly")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.warning.opacity(0.35), lineWidth: 1))
    }
}

/// The plan-change notice: shown instead of a runaway alert when the
/// plan/quota size changed.  Informational teal, never the runaway
/// red/orange — the burn stats are less valid, not alarming.
struct PlanChangeGlanceCard: View {
    let change: AnomalyDetector.PlanChange
    let providerLabel: String
    let windowLabel: String?
    var accentColor: Color = Theme.accent
    var onDismiss: () -> Void = {}

    private var detailText: String {
        if let changedAt = change.changedAt, let recalibratedAt = change.recalibratedAt {
            let fmt = DateFormatter()
            fmt.setLocalizedDateFormatFromTemplate("MMMd")
            return "Plan Changed on \(fmt.string(from: changedAt)),"
                + sentenceGap
                + "Stats Less Valid Until \(fmt.string(from: recalibratedAt))"
        }
        return "Plan change noted in the Dashboard,"
            + sentenceGap
            + "stats less valid while the baseline recalibrates"
    }

    var body: some View {
        HStack(spacing: 8) {
            Text("Δ")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(accentColor)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text("Plan Change:")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(accentColor)
                    Text(windowLabel.map { "\(providerLabel) (\($0))" } ?? providerLabel)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                Text(detailText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Hide this notice")
            .accessibilityLabel("Hide notice")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(accentColor.opacity(0.30), lineWidth: 1))
    }
}

struct RunawayRecentAlertGlanceCard: View {
    let alert: RunawayAlertRecord
    var onInspect: () -> Void
    var onOpenAllAlerts: () -> Void

    private var normalizedTitle: String {
        runawayNormalizedTitle(
            providerKey: alert.providerKey,
            windowId: alert.windowId,
            windowLabel: alert.windowLabel
        )
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "flame")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.warning)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text("Recent Alert:")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Theme.warning)
                    Text(normalizedTitle)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text("\(alert.multiplier.formatted(.number.precision(.fractionLength(1))))× ↑USAGE")
                        .font(.system(.caption, design: .rounded).weight(.bold))
                        .foregroundStyle(Theme.warning)
                    Text("· \(alert.timestamp.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 4)

            Button(action: onInspect) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.warning)
            }
            .buttonStyle(.plain)
            .help("Inspect runaway alert in Console")
            .accessibilityLabel("Inspect runaway alert")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.warning.opacity(0.25), lineWidth: 1))
    }
}

/// The count and time on the right of the header.  From Mac counts the
/// providers reporting; From Fleet counts the sources that reported them.
///
/// A source, not a machine: the fleet pull groups readings by the collector or
/// app that reported them (`FleetOrigin.identity`), and that is a machine only
/// some of the time.
///
/// The phrases are returned apart: the header sets a dot between them at a fixed
/// gap, and VoiceOver reads them with commas.  Either is left out when there is
/// nothing to say.
func glanceHeaderParts(view: GlanceViewMode, reporting: Int, total: Int, sources: Int, checked: Date?) -> [String] {
    let counted: String?
    switch view {
    case .fromMac:
        counted = "\(reporting) of \(total)"
    case .fromFleet:
        // With no source to count, the empty list below already says why.
        counted = sources == 0 ? nil : (sources == 1 ? "1 source" : "\(sources) sources")
    }
    let time = checked.map { $0.formatted(date: .omitted, time: .shortened) }
    return [counted, time].compactMap { $0 }
}

/// A source's heading in From Fleet: its name as reported, in capitals —
/// "CHATGPT.COM", "MAC MINI".  A source that names nothing (no `source`, no
/// `sourceApp`, or a name of only dashes and spaces) gets a plain label rather
/// than a blank band or a bare "FLEET", which the switch above already says.
func glanceFleetGroupHeading(_ title: String) -> String {
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.isEmpty || name.lowercased() == "fleet" { return "UNNAMED SOURCE" }
    // A source that names a host keeps the host's own casing.  `API.MINIMAX.IO`
    // reads as shouting and implies a formality the URL does not have; the
    // band is already visually distinct, so it does not need the capitals to
    // separate itself from the rows below.
    if name.contains(".") || name.contains(":") { return name }
    return name.uppercased()
}

/// When a source last reported, for the band above its rows.  A reading from
/// today is stamped with its time alone, but anything older carries its date as
/// well.  A bare time is not merely terse there, it is wrong to read: beside a
/// clock showing 3:40 AM, a fleet band stamped "4:49 AM" looks like a reading
/// that has not happened yet today when it is really yesterday's (owner report
/// 2026-10-18).  The year is only added when it is not the current one, so the
/// common case stays inside the band.
/// `locale` and `calendar` default to the reader's own, so the band is
/// localized for whoever is looking at it.  They are parameters rather than a
/// direct read of `.current` so a test can pin both and assert the same string
/// on any machine: `Locale.current` in a de-DE or ja-JP runner abbreviates the
/// month differently and renders a 24-hour clock, and `Calendar.current` on a
/// Buddhist-locale Mac is not the Gregorian calendar the fixtures are written in.
func glanceReportedStamp(
    _ observedAt: Date,
    now: Date,
    locale: Locale = .current,
    calendar: Calendar = .current
) -> String {
    func formatter(
        template: String? = nil,
        date dateStyle: DateFormatter.Style = .none,
        time timeStyle: DateFormatter.Style = .none
    ) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        // A localized template lets the reader's own locale order the parts,
        // which a hardcoded "MMM d" would not.
        if let template {
            formatter.setLocalizedDateFormatFromTemplate(template)
        } else {
            formatter.dateStyle = dateStyle
            formatter.timeStyle = timeStyle
        }
        return formatter
    }

    let time = formatter(time: .short).string(from: observedAt)
    guard !calendar.isDate(observedAt, inSameDayAs: now) else { return time }
    let sameYear = calendar.component(.year, from: observedAt) == calendar.component(.year, from: now)
    let date = sameYear
        ? formatter(template: "MMM d").string(from: observedAt)
        // FormatStyle's `.abbreviated` is DateFormatter's `.medium`: "Oct 18,
        // 2025".  `.short` here would silently become the numeric "10/18/25".
        : formatter(date: .medium).string(from: observedAt)
    return "\(date), \(time)"
}

/// A source's own name, in words a stranger can act on.  The reader labels
/// are internal, and `gbu` in particular named a command rather than a thing:
/// it is the local Grok Bot CLI on this Mac, not a remote machine reporting in.
func glanceFleetSourceLabel(_ source: String) -> String {
    switch source.lowercased() {
    case "gbu": return "Grok Bot CLI (gbu)"
    case "antigravity quota summary": return "Antigravity Summary (This Mac)"
    case "cursor dashboardservice": return "Cursor Dashboard (This Mac)"
    default: return source
    }
}

// MARK: - Header controls

/// The header's one line.
///
///     CodeCaps   [ From Mac | From Fleet ]  . . .  [bell] All • 6 of 7 • 4:27 PM  [reload]
///
/// Every control is `Metrics.glanceHeaderControlHeight` tall and centred on the
/// header's own centre line, so the title, the switch, the bell, the text and
/// the refresh button all sit on one line.  The horizontal rhythm is three
/// fixed gaps and one flexible one: `glanceHeaderTitleGap` between the title
/// and the switch, `glanceHeaderItemGap` between neighbours in the right-hand
/// cluster, and a spring between the two groups that is never narrower than
/// `glanceHeaderClusterGap`.  A wider count or time ("12 of 12", "12:59 PM",
/// "2 sources") only takes space from the spring.
struct GlanceHeaderBar: View {
    @Binding var view: GlanceViewMode
    @Binding var alarmsAll: Bool
    /// Observed so the From Mac / From Fleet switch and the bell follow the
    /// accent live; see `MonitorModel.accentColor` for why a plain
    /// `Theme.accent` read does not re-render an already-open window.
    @ObservedObject var model: MonitorModel
    var count: String? = nil
    var time: String? = nil
    let isRefreshing: Bool
    var refresh: () -> Void
    var openSettings: () -> Void = {}

    init(view: Binding<GlanceViewMode>,
         alarmsAll: Binding<Bool>,
         model: MonitorModel,
         count: String? = nil,
         time: String? = nil,
         isRefreshing: Bool,
         refresh: @escaping () -> Void,
         openSettings: @escaping () -> Void = {}) {
        self._view = view
        self._alarmsAll = alarmsAll
        self.model = model
        self.count = count
        self.time = time
        self.isRefreshing = isRefreshing
        self.refresh = refresh
        self.openSettings = openSettings
    }

    init(view: Binding<GlanceViewMode>,
         alarmsAll: Binding<Bool>,
         model: MonitorModel,
         parts: [String],
         isRefreshing: Bool,
         refresh: @escaping () -> Void,
         openSettings: @escaping () -> Void = {}) {
        self._view = view
        self._alarmsAll = alarmsAll
        self.model = model
        self.count = parts.first
        self.time = parts.count > 1 ? parts[1] : nil
        self.isRefreshing = isRefreshing
        self.refresh = refresh
        self.openSettings = openSettings
    }

    var body: some View {
        // Spacing stays ZERO: this row separates its groups with explicit
        // Spacers, and a non-zero spacing silently added itself to EVERY
        // implicit gap in a header with eight or more children — about 32pt of
        // a 570pt popover, which is what pushed the cluster into crowding.
        // The mark's own gap is on the mark instead.
        HStack(spacing: 0) {
            // Owner 2026-10-21: the upper left shows the transparent colour
            // codecaps logo, the same artwork as the About page.  This is the
            // Glance popover, not the PiP: the PiP header is gone by the
            // owner's own request (#193), and the provider logos identify the
            // HUD there.
            GlanceBrandMark()
                .padding(.trailing, Metrics.glanceBrandMarkGap)
            Text("CodeCaps")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .fixedSize()

            Spacer(minLength: 8)

            if let count, !count.isEmpty {
                Text(count)
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 8)
            }

            GlanceViewToggle(selection: $view, model: model)

            Spacer(minLength: 12)

            GlanceAlarmAllToggle(isOn: $alarmsAll, model: model)

            Spacer(minLength: 12)

            if let time, !time.isEmpty {
                Text(time)
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 8)
            }

            HStack(spacing: 6) {
                refreshButton
                settingsButton
            }
        }
        .padding(.horizontal, Metrics.glanceGutter)
        .frame(height: Metrics.glanceHeaderHeight)
    }

    private var refreshButton: some View {
        Button(action: refresh) {
            Group {
                if isRefreshing {
                    ProgressView().controlSize(.small).frame(width: 14, height: 14)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium))
                }
            }
            .frame(width: 22, height: Metrics.glanceHeaderControlHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .disabled(isRefreshing)
        .help("Refresh Quotas")
        .accessibilityLabel("Refresh Quotas")
    }

    private var settingsButton: some View {
        Menu {
            QuickSettingsCommands(model: model, openSettings: openSettings)
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 22, height: Metrics.glanceHeaderControlHeight)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(.secondary)
        .help("Dashboard")
        .accessibilityLabel("Dashboard")
    }
}

/// The owner's colour mark on a transparent ground, resolved through the
/// same bundle as the About page.  Owner 2026-10-21: this header and the
/// About page both show the transparent colour artwork, never the black
/// menu-bar template.  The template belongs only to the menu bar icon
/// itself.  Never re-cut, re-exported or substituted.
struct GlanceBrandMark: View {
    static let asset: NSImage? = BrandMarkImage.asset
    @Environment(\.colorScheme) private var colorScheme

    /// The frame is applied to EACH branch, not to the Group around them.
    /// A `.resizable()` image proposes its natural size, and the brand
    /// artwork is large: under a `.fixedSize` header that leaked ~40pt
    /// of the 570pt popover's width into the small mark.  Clamping the Group from
    /// the outside is too late — the ideal width has already been spent.
    var body: some View {
        Group {
            if let image = Self.asset {
                Image(nsImage: image)
                    .resizable()
                    .renderingMode(.original)
                    .interpolation(.high)
                    .frame(width: Metrics.glanceBrandMarkSize, height: Metrics.glanceBrandMarkSize)
                    .background {
                        // The needle and the dots are dark, so dark
                        // appearance needs a light ground for them or the
                        // mark reads as two empty rings.
                        if colorScheme == .dark {
                            RoundedRectangle(cornerRadius: Metrics.glanceBrandMarkSize * 0.22, style: .continuous)
                                .fill(BrandMarkImage.lightGround)
                        }
                    }
            } else {
                // Only if the owner's artwork is ever missing from the bundle.
                Image(systemName: "gauge.with.dots.needle.50percent")
                    .font(.system(size: Metrics.glanceBrandMarkSize))
                    .foregroundStyle(Theme.accent)
                    .frame(width: Metrics.glanceBrandMarkSize, height: Metrics.glanceBrandMarkSize)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The two-box switch between From Mac and All Sources, in Title Case.  The two
/// boxes are the same width, so the switch does not change shape as it flips.
struct GlanceViewToggle: View {
    @Binding var selection: GlanceViewMode
    /// Observed so the selected box follows the accent live; see `accentColor`.
    @ObservedObject var model: MonitorModel

    /// The label that sets both boxes' width.
    private static let widest = GlanceViewMode.allCases.map(\.title).max { $0.count < $1.count } ?? ""

    var body: some View {
        // Owner 2026-10-10: "the from mac and from fleet should look more like
        // a toggle than just outline basic shapes and should match in style
        // more with the open codecaps in bottom right".
        //
        // It had a full-height 1pt rule between the boxes and an outline around
        // the whole pair, which reads as two adjacent rectangles rather than one
        // control.  It now reads as the footer's prominent button did: a solid
        // filled selected segment sitting on a track, with the hairline around
        // the whole thing instead of down the middle.  Same corner radius, same
        // accent fill, same on-accent ink — one control vocabulary in the window.
        HStack(spacing: 0) {
            ForEach(Array(GlanceViewMode.allCases.enumerated()), id: \.element) { _, mode in
                segment(mode)
            }
        }
        .background(Theme.controlTrack)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.controlBorder))
        .fixedSize()
    }

    private func segment(_ mode: GlanceViewMode) -> some View {
        let selected = selection == mode
        return Button { selection = mode } label: {
            ZStack {
                // Invisible, and not read by VoiceOver: it only holds the box
                // open to the width of the longer label.
                Text(Self.widest).hidden()
                Text(mode.title)
            }
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(selected ? Theme.onAccent : Theme.ink.opacity(0.7))
            .padding(.horizontal, Metrics.glanceHeaderSegmentPadding)
            .frame(height: Metrics.glanceHeaderControlHeight)
            .background(selected ? model.accentColor : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(mode.detail)
        .accessibilityLabel(mode.title)
        .accessibilityHint(mode.detail)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// The header's bell and "All": every provider's reset alarm on, or picked one
/// by one with the faint bell at the left of each row.  It sits inline with
/// the count and the time, so it is drawn as text rather than a boxed control.
///
/// "All" is Title Case, like the switch beside it; it used to be "ALL", which
/// shouted next to two Title Case labels.
struct GlanceAlarmAllToggle: View {
    @Binding var isOn: Bool
    /// Observed so the bell follows the accent live; see `GlancePopover`.
    @ObservedObject var model: MonitorModel

    private var helpText: String {
        if isOn {
            return "Reset alarms are on for every provider." + sentenceGap + "Click to choose providers one by one."
        }
        return "Reset alarms are chosen per provider." + sentenceGap + "Click to turn them on for every provider."
    }

    private var tint: AnyShapeStyle {
        isOn ? AnyShapeStyle(model.accentColor) : AnyShapeStyle(.secondary)
    }

    private var label: some View {
        HStack(spacing: 4) {
            Image(systemName: isOn ? "bell.fill" : "bell")
                .font(.system(size: 13, weight: .semibold))
            Text("All")
                .font(.subheadline.weight(.semibold))
        }
        // Owner 2026-10-10: "the All next to alarm should be black or normal
        // dark text not accent color".  Ink follows the appearance and the
        // high-contrast setting; the accent stays where it carries meaning.
        .foregroundStyle(Theme.ink)
        .frame(height: Metrics.glanceHeaderControlHeight)
        .contentShape(Rectangle())
        .fixedSize()
    }

    var body: some View {
        Button { isOn.toggle() } label: { label }
            .buttonStyle(.plain)
            .help(helpText)
            .accessibilityLabel("All Reset Alarms")
            .accessibilityValue(isOn ? "on" : "off")
            .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }
}

/// A short explanation and one button, in place of an empty list.
struct GlanceEmptyState: View {
    let symbol: String
    let title: String
    let message: String
    let actionTitle: String
    var action: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 380)
            Button(actionTitle, action: action)
                .controlSize(.small)
                .padding(.top, 2)
                .help(actionTitle)
                .accessibilityLabel(actionTitle)
        }
        .padding(.horizontal, Metrics.glanceGutter)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - The two meters a compact row carries

/// The pair of quota windows a one-line Glance row shows side by side: the
/// short cadence that reopens sooner, and the long cadence that caps the
/// subscription.  The owner reads both from the popover without expanding.
struct GlanceMeterPair: Equatable {
    var short: QuotaWindowSnapshot?
    var long: QuotaWindowSnapshot?
}

/// Which side of the pair a window belongs to.  Named after cadence length
/// rather than a provider, because every provider that publishes two meters
/// splits the same way: Claude's 5h/7d, Antigravity's 5h/weekly, MiniMax's
/// interval/weekly.
enum GlanceCadence: Equatable {
    case short
    case long
}

/// A spent subscription does not spend Muse Assist's separate extra balance.
func glanceUsableMuseExtra(_ windows: [QuotaWindowSnapshot]) -> QuotaWindowSnapshot? {
    windows.first { isMuseAssistExtra($0) && !$0.isAtCap &&
        (($0.remainingPercent ?? 0) > 0 || ($0.window.absoluteRemaining ?? 0) > 0) }
}

/// The two windows a one-line row meters, chosen the way the rest of the app
/// picks the window a row "speaks for": the one closest to its cap within its
/// own cadence.
///
/// The pairing is deliberately not "first and second window in the array".
/// Antigravity hands back a 5h and a weekly per pool, MiniMax hands back a
/// per-model interval and weekly pair, and a row scoped to one pool still has
/// to end up with one of each.
///
/// Windows Antigravity masks — a 5h percentage reported under an exhausted
/// weekly cap — are excluded, because the whole point of a second meter is
/// that you can trust it.  If that leaves nothing, the row's own driving
/// window is used so the row never renders blank.
func glanceMeterPair(for row: DisplaySection, now: Date) -> GlanceMeterPair {
    let drawable = row.section.windows.filter {
        !$0.window.isSupplementaryVideoQuota && !row.isMasked($0)
    }
    // A dollar balance is not a quota meter, so it never takes a slot beside a
    // real quota meter; a plan whose only reading is a dollar balance still
    // shows it, so the Mac, the phone and the widget never disagree about a
    // blank card (Sentry review, PR #439).
    let trustworthy = glanceDrawableWindows(drawable)
    let meters = QuotaCapRule.meterWindows(trustworthy) {
        QuotaCapRule.isMoneyMeter(
            cadenceToken: $0.window.window, quotaUnit: $0.window.quotaUnit,
            label: $0.window.label)
    }
    let candidates = meters.isEmpty
        ? [row.driving].compactMap { $0 }
        : meters
    guard let anchor = candidates.first else { return GlanceMeterPair() }

    if row.providerKey == "muse-assist" {
        let weekly = candidates.first { isMuseAssistWeekly($0) }
        let extra = candidates.first { isMuseAssistExtra($0) }
        if let weekly, let extra {
            return GlanceMeterPair(short: weekly, long: extra)
        } else if let weekly {
            return GlanceMeterPair(short: weekly, long: nil)
        } else if let extra {
            return GlanceMeterPair(short: extra, long: nil)
        }
    }

    let primary = candidates.filter { !$0.window.isSubModelLimit }
    let eligible = primary.isEmpty ? candidates : primary

    // The general path is the shared rule, so the Mac, the companion and the
    // widgets pick their two meters the same way.  The Mac keeps one
    // refinement on top of it:  a second source's report of the meter the
    // first slot already shows is not a second meter, so it never fills the
    // second slot.
    let meterCandidates = eligible.map { snapshot in
        QuotaWindowPairing.MeterCandidate(
            id: snapshot.window.id,
            remainingPercent: snapshot.remainingPercent,
            resetAt: snapshot.resetAt,
            isShort: glanceCadence(snapshot, now: now) == .short,
            // The same exclusion predicates the companion and the widgets
            // apply, so the phone can never show a meter this Mac hides and
            // one rule decides every surface's two meters.
            isExcluded: QuotaCapRule.isSupplementaryVideoQuota(
                providerKey: row.providerKey, label: snapshot.window.label)
                || QuotaCapRule.isScopedPoolAllowance(
                    providerKey: row.providerKey, id: snapshot.window.id, label: snapshot.window.label)
                || QuotaCapRule.isSubModelLimit(
                    providerKey: row.providerKey, id: snapshot.window.id, label: snapshot.window.label),
            // A reading of a period that has ended never takes a slot from a
            // live one.
            isLive: !QuotaFreshnessRule.isDeadCopy(
                observedAt: snapshot.observedAt, resetAt: snapshot.resetAt, now: now)
        )
    }
    let pair = QuotaWindowPairing.meterPair(meterCandidates) { candidate, other in
        guard let snapshot = eligible.first(where: { $0.window.id == candidate.id }),
              let held = eligible.first(where: { $0.window.id == other.id }) else { return false }
        return glanceIsCopy(snapshot, of: held)
    }
    func snapshot(_ candidate: QuotaWindowPairing.MeterCandidate?) -> QuotaWindowSnapshot? {
        guard let candidate else { return nil }
        return eligible.first { $0.window.id == candidate.id }
    }
    let short = snapshot(pair.short) ?? anchor
    let long = snapshot(pair.long)
    // Muse Code can still report its last 5h reading as due while its
    // weekly reading remains current. Pair the two known allowances rather
    // than moving the due 5h meter into the disclosure. The regular chooser
    // still wins whenever it finds a current short window.
    if row.providerKey == "muse-code", long == nil, reportsWeeklyCadence(short),
       short.remainingPercent != nil,
       let fiveHour = eligible.filter({
           glanceMeterCaption($0) == "5h" && $0.remainingPercent != nil
               && !$0.window.isSubModelLimit && glanceSameAccount($0, short)
       }).max(by: { ($0.observedAt ?? .distantPast) < ($1.observedAt ?? .distantPast) }) {
        return GlanceMeterPair(short: fiveHour, long: short)
    }
    return GlanceMeterPair(short: short, long: long)
}

/// Explain a missing weekly pool reading in the headline, never as an
/// empty extra meter. Both From Mac and All Sources can lack weekly data.
func antigravityWeeklyGap(for row: DisplaySection, now: Date) -> String? {
    guard row.providerKey == AntigravityDisplay.providerKey else { return nil }
    let pair = glanceMeterPair(for: row, now: now)
    guard let short = pair.short, !reportsWeeklyCadence(short), pair.long == nil else { return nil }
    let weekly = row.section.windows.filter { reportsWeeklyCadence($0) && !$0.window.isSubModelLimit }
    if weekly.isEmpty || weekly.allSatisfy({ isEmptyAntigravityPoolWeek($0, in: row) }) {
        return "no weekly reading reported"
    }
    if weekly.allSatisfy({ row.isMasked($0) }) { return AntigravityDisplay.maskedCaption }
    if weekly.allSatisfy({ $0.remainingPercent == nil }) { return "weekly reading was not measurable" }
    if weekly.allSatisfy({ !$0.isFresh }) { return "weekly reading is stale" }
    return "no weekly reading reported"
}

/// Normalization inserts an empty weekly bucket when a pool never sent one.
/// A reset-only reading, a cap signal, or a per-model limit isn't that bucket.
private func isEmptyAntigravityPoolWeek(_ snapshot: QuotaWindowSnapshot, in row: DisplaySection) -> Bool {
    guard row.providerKey == AntigravityDisplay.providerKey, let pool = row.poolKey else { return false }
    return snapshot.window.id == "antigravity:\(pool):weekly"
        && !snapshot.window.hasReading && snapshot.resetAt == nil && !snapshot.window.isExhausted
}

/// A weekly Antigravity cap, whether the reader set a cadence token the
/// grouper knows or only a caption the meter would have drawn as "7d".
private func reportsWeeklyCadence(_ snapshot: QuotaWindowSnapshot) -> Bool {
    AntigravityQuotaGroups.cadenceKey(for: snapshot.window) == "weekly"
        || glanceMeterCaption(snapshot) == "7d"
}

/// The meter a window is: what it measures and how often it resets, the same
/// for a window and for another source's report of it.
private func glanceMeterKey(_ snapshot: QuotaWindowSnapshot) -> String {
    // Line labels are cadence-only after the vocabulary stack, but meters still
    // differ by model: a Sonnet weekly with no reading must stay beside Overall.
    let model = (snapshot.window.modelId ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
    return glanceLineLabel(snapshot) + "|" + glanceMeterCaption(snapshot) + "|" + model
}

/// Whether `snapshot` is another source's report of the meter `other` already
/// shows.  Only a different source counts: two windows from one source that
/// share a label and a cadence are two windows.
///
/// And only a report of the same allowance counts (`glanceSameAllowance`): two
/// accounts of one provider read by two sources, both labelled "Grok Bot
/// weekly", are two meters.
///
/// Two reports of the unified subscription pool on one row are copies even
/// when they name the same source, or none, and even when their readings
/// have drifted apart:  the pool is one allowance by identity, and the
/// fleet hands the xAI row one copy per producer with no source on either,
/// which drew two 7d bars for the one SuperGrok pool (CC-236).  Different
/// account keys still keep two allowances apart; only the reset and
/// remaining-percent drift checks are skipped on the pool path.
private func glanceIsCopy(_ snapshot: QuotaWindowSnapshot, of other: QuotaWindowSnapshot) -> Bool {
    glanceMeterKey(snapshot) == glanceMeterKey(other)
        && ((snapshot.window.source ?? "") != (other.window.source ?? "")
            || glanceBothReportThePool(snapshot, other))
        && glanceSameAccount(snapshot, other)
        && (glanceBothReportThePool(snapshot, other)
            || glanceSameAllowance(snapshot, other))
}

/// Whether two readings that both name an account name the same one.
/// A fact one side leaves out cannot tell them apart, so it does not.
private func glanceSameAccount(_ lhs: QuotaWindowSnapshot, _ rhs: QuotaWindowSnapshot) -> Bool {
    if let left = lhs.window.accountKey, let right = rhs.window.accountKey, left != right { return false }
    return true
}

/// Whether both windows are one participant's reports of the unified
/// subscription pool (`UnifiedSubscriptionPool.isPoolWindow`).
private func glanceBothReportThePool(_ lhs: QuotaWindowSnapshot, _ rhs: QuotaWindowSnapshot) -> Bool {
    lhs.window.canonicalProviderKey == rhs.window.canonicalProviderKey
        && UnifiedSubscriptionPool.isPoolWindow(lhs.window)
        && UnifiedSubscriptionPool.isPoolWindow(rhs.window)
}

/// Whether two readings of one meter could be the same allowance read twice,
/// rather than two accounts' allowances.  Readers of one allowance agree on
/// when it resets, to within the seconds between their reads, and on how much
/// is left, to within a point of drift between them.  A fact one side leaves
/// out cannot tell them apart, so it does not.
private func glanceSameAllowance(_ lhs: QuotaWindowSnapshot, _ rhs: QuotaWindowSnapshot) -> Bool {
    if !glanceSameAccount(lhs, rhs) { return false }
    if let left = lhs.resetAt, let right = rhs.resetAt, abs(left.timeIntervalSince(right)) > 120 { return false }
    if let left = lhs.remainingPercent, let right = rhs.remainingPercent, abs(left - right) > 2 { return false }
    return true
}

/// The windows a row may draw as a bar.  A window with no reading is a bar with
/// nothing in it, so it is only drawn when it is the only word on its meter:
///
/// - it is dropped when another window of the same meter (what it measures and
///   its cadence: `glanceMeterKey`) has a reading, because the reading already
///   speaks for that meter; and
/// - when none has, one stands for them all, so an empty bar is never drawn
///   twice.
///
/// A provider-wide window (one that names no model) that also names no cadence
/// of its own ("Quota", "Plan") is dropped when any window has a reading.
/// Everything with a reading is kept, in order.
///
/// The meter is the model and cadence, not the cadence alone: a model that
/// returned no weekly reading stays visible beside another model's weekly one.
///
/// This is what removed Grok Bot's stray empty "7d" bar: its `gbu` reader
/// emits a no-reading "Grok Bot weekly" window whenever the CLI cannot read,
/// beside DashboardService's real reading of the same weekly allowance.
func glanceDrawableWindows(_ windows: [QuotaWindowSnapshot]) -> [QuotaWindowSnapshot] {
    let readingKeys = Set(windows.filter { $0.window.hasReading }.map(glanceMeterKey))
    var emptyKeys: Set<String> = []
    return windows.filter { snapshot in
        guard !snapshot.window.hasReading else { return true }
        let key = glanceMeterKey(snapshot)
        let caption = glanceMeterCaption(snapshot)
        let namesNoCadence = (caption == "Quota" || caption == "Plan")
            && (snapshot.window.modelId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if readingKeys.contains(key) || (namesNoCadence && !readingKeys.isEmpty) { return false }
        return emptyKeys.insert(key).inserted
    }
}

/// A window's cadence, from its own token where the reader set one, and from
/// how long until it resets otherwise.  A window with neither — an unknown
/// bucket, a plan meter with no end date — is `.long`: a subscription-wide
/// allowance is the long side of the pair far more often than the short one.
func glanceCadence(_ snapshot: QuotaWindowSnapshot, now: Date) -> GlanceCadence {
    QuotaMeterCadence.isShort(
        windowToken: snapshot.window.window,
        label: snapshot.window.label,
        cadence: QuotaWindowVocabulary.standardCadence(
            windowToken: snapshot.window.window,
            label: snapshot.window.label,
            resetAt: snapshot.resetAt,
            periodStart: snapshot.window.periodStartDate
        ),
        resetAt: snapshot.resetAt,
        now: now,
        isSupplementaryVideoQuota: snapshot.window.isSupplementaryVideoQuota
    ) ? .short : .long
}

/// The unit tag beside a meter: "5h", "7d", "1m".  Kept to five characters so
/// the caption column never has to truncate, and derived from the window's own
/// cadence token rather than its label alone, because a label is allowed to be
func isMuseAssistExtra(_ snapshot: QuotaWindowSnapshot) -> Bool {
    QuotaWindowVocabulary.isMuseAssistExtra(
        providerKey: snapshot.window.canonicalProviderKey,
        windowToken: snapshot.window.window,
        label: snapshot.window.label,
        resetAt: snapshot.window.resetDate,
        periodStart: snapshot.window.periodStartDate
    )
}

func isMuseAssistWeekly(_ snapshot: QuotaWindowSnapshot) -> Bool {
    QuotaWindowVocabulary.isMuseAssistWeekly(
        providerKey: snapshot.window.canonicalProviderKey,
        windowToken: snapshot.window.window,
        label: snapshot.window.label,
        resetAt: snapshot.window.resetDate,
        periodStart: snapshot.window.periodStartDate
    )
}

/// The unit tag beside a meter: "5h", "7d", "1m".  Kept to five characters so
/// the caption column never has to truncate, and derived from the window's own
/// cadence token rather than its label alone, because a label is allowed to be
/// "Third-Party · Weekly" while its caption has to be "7d".
///
/// Every monthly or billing-cycle window reads "1m" — Cursor's included plan
/// among them — so a month is spelled one way on every row (owner ruling
/// 2026-09-30, replacing "Plan" and "30d").
func glanceMeterCaption(_ snapshot: QuotaWindowSnapshot) -> String {
    if isMuseAssistExtra(snapshot) {
        return "+"
    }
    // The shared resolver, the same one the elapsed-time marker beside this
    // caption asks, so the two cannot read one window as two different periods.
    let period = glanceWindowPeriod(snapshot)
    switch period {
    case .fixed(let seconds): return glanceDurationTag(seconds)
    case .calendarMonths: return "1m"
    case nil: break
    }
    let named = ((snapshot.window.window ?? "") + " " + snapshot.window.label).lowercased()
    if named.contains("plan") || named.contains("quota") { return "Plan" }
    return "Quota"
}

/// The period one window covers, by the shared resolver.
///
/// The resolver lives in `ResetAlarmCadence`, which the Mac app, the iOS app
/// and the widget all compile, so the caption here, the marker beside it, the
/// phone and the widget all read the same window the same way.
func glanceWindowPeriod(_ snapshot: QuotaWindowSnapshot) -> ResetAlarmCadence.Period? {
    ResetAlarmCadence.resolve(
        token: snapshot.window.window,
        label: snapshot.window.label,
        providerKey: snapshot.window.canonicalProviderKey,
        isSupplementaryVideoQuota: snapshot.window.isSupplementaryVideoQuota
    )
}

/// Whether a window resets once a month: a monthly token or label, a billing
/// cycle, a 28-31 day duration, or Cursor's included plan, which resets with
/// Cursor's monthly billing cycle and carries no cadence of its own.
func glanceIsMonthly(_ snapshot: QuotaWindowSnapshot) -> Bool {
    switch glanceWindowPeriod(snapshot) {
    case .calendarMonths: return true
    case .fixed(let seconds): return (27 * 86_400...31 * 86_400).contains(seconds)
    case nil: return false
    }
}

/// Reads a duration token such as "5h", "300m", "168h" or "1w" into seconds.
/// Returns nil for anything that is not a number followed by a time unit, so
/// a free-text label falls through to the caption's other rules.
func glanceDurationSeconds(_ token: String) -> TimeInterval? {
    let digits = token.prefix { $0.isNumber || $0 == "." }
    guard !digits.isEmpty, let value = Double(digits), value > 0 else { return nil }
    let unit = String(token.dropFirst(digits.count))
        .trimmingCharacters(in: .whitespacesAndNewlines)
    switch unit {
    case "s", "sec", "secs", "second", "seconds": return value
    case "m", "min", "mins", "minute", "minutes": return value * 60
    case "h", "hr", "hrs", "hour", "hours": return value * 3_600
    case "d", "day", "days": return value * 86_400
    case "w", "week", "weeks": return value * 604_800
    default: return nil
    }
}

/// What VoiceOver says for one meter on a row: its caption, then both shares and
/// how far through the period we are, for example "5h 85 percent remaining, 15
/// percent used, 40 percent of period elapsed".
func glanceMeterSpeech(_ snapshot: QuotaWindowSnapshot, now: Date) -> String {
    "\(glanceMeterCaption(snapshot)) \(QuotaBarMetrics(snapshot: snapshot, now: now).spokenSummary)"
}

/// A line of meters, spoken whole: each meter's caption and reading, then how
/// long until it resets, with semicolons between the meters because each one
/// already carries commas of its own.  The row and every extra line under it
/// use this, so the captions ("1d", "7d") are never lost and a reset is said
/// once, at the precision the tooltip shows.
func glanceMetersSpeech(_ snapshots: [QuotaWindowSnapshot?], now: Date) -> String {
    snapshots.compactMap { $0 }.map { snapshot -> String in
        let reading = glanceMeterSpeech(snapshot, now: now)
        let reset = glanceResetFullCountdown(snapshot.resetAt, now: now)
        return reset.isEmpty ? reading : "\(reading), resets in \(reset)"
    }.joined(separator: "; ")
}

/// Rounds a duration to the largest whole unit that divides it, days first so
/// a weekly window reads "7d" rather than "1w" — the fleet copy already
/// shortens a 7-day window to "7d", and "1w" next to a "5h" was the
/// inconsistency worth avoiding.
private func glanceDurationTag(_ seconds: TimeInterval) -> String {
    let whole = max(1, Int(seconds.rounded()))
    if whole % 86_400 == 0 {
        let days = whole / 86_400
        return (28...31).contains(days) ? "1m" : "\(days)d"
    }
    if whole % 3_600 == 0 { return "\(whole / 3_600)h" }
    if whole % 60 == 0 { return "\(whole / 60)m" }
    return "\(whole)s"
}

/// Hyphenated cadence for an exhausted window: "5-hour", "7-day", "monthly", …
func glanceAtCapCadenceLabel(_ snapshot: QuotaWindowSnapshot) -> String {
    QuotaWindowVocabulary.standardCadence(
        windowToken: snapshot.window.window,
        label: snapshot.window.label,
        resetAt: snapshot.resetAt,
        periodStart: snapshot.window.periodStartDate,
        monthlyHint: glanceIsMonthly(snapshot)
    )
}

func glanceWeeklyBesideCap(
    _ cap: QuotaWindowSnapshot, windows: [QuotaWindowSnapshot]
) -> QuotaWindowSnapshot? {
    QuotaCapRule.weeklyCompanion(
        capCadence: glanceAtCapCadenceLabel(cap), windows: windows,
        cadence: glanceAtCapCadenceLabel, remaining: { $0.remainingPercent },
        isEligible: {
            $0.isFresh && !$0.window.isSupplementaryVideoQuota
                && !$0.window.isScopedPoolAllowance && !$0.window.isSubModelLimit
        }
    )
}

/// One-line cap summary: "7-day cap resets in 1d 13h".
///
/// The wording lives in `QuotaWindowVocabulary.atCapSummary` so the phone
/// companion says the same thing as the Mac.
func glanceAtCapSummary(_ snapshot: QuotaWindowSnapshot, now: Date) -> String {
    QuotaWindowVocabulary.atCapSummary(cadence: glanceAtCapCadenceLabel(snapshot),
                                       resetAt: snapshot.resetAt,
                                       now: now)
}

/// Short weekday + time for the reset, e.g. "Tue 4:15 PM".
func glanceResetExactTime(_ reset: Date?, now: Date) -> String {
    guard let reset, reset > now else { return "" }
    return reset.formatted(.dateTime.weekday(.abbreviated).hour().minute())
}

/// What a capped plan says instead of its bars.
///
/// Owner 2026-10-12: when any window is exhausted, every bar for that platform
/// hides and one line names the binding cap and when it lifts — e.g.
/// "7-day cap resets in 1d 13h", with the exact reset time on a second line.
struct GlanceAtCap: View {
    let snapshot: QuotaWindowSnapshot
    let now: Date
    /// When true, spans both meter columns in a Glance row.
    var spansFullMeterRow: Bool = false

    private var summary: String { glanceAtCapSummary(snapshot, now: now) }
    private var exactTime: String { glanceResetExactTime(snapshot.resetAt, now: now) }

    /// Legacy label kept for narrow surfaces that still say "At Cap" alone.
    static var label: String { "At Cap" }

    var body: some View {
        VStack(alignment: .center, spacing: 1) {
            Text(summary)
                .font(.system(size: spansFullMeterRow ? 12 : 11, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .help(glanceResetHelp(snapshot.resetAt, now: now) ?? "")
            if !exactTime.isEmpty {
                Text(exactTime)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Theme.ink.opacity(0.55))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(width: spansFullMeterRow ? Metrics.glanceMetersWidth : Metrics.glanceMeterWidth,
               alignment: .center)
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(glanceAtCapCadenceLabel(snapshot) + " cap")
        .accessibilityValue(spokenValue)
    }

    private var spokenValue: String { spokenDescription }

    /// What VoiceOver reads: the cap, then when it lifts.  Public so the row
    /// can speak the same words its own collapsed view shows.
    ///
    /// The countdown is the shared one, so the spoken value, the collapsed
    /// view and the phone companion quote the same figure.  The old helpers
    /// put a second and a third wording on one cap:  the spoken value carried
    /// every unit ("4d 2h 42m") while the view and the phone carried the two
    /// largest ("4d 2h"), and once the reset had passed the spoken value told
    /// the owner the cap "resets in due".  The full value is still one hover
    /// away, in the help text.
    var spokenDescription: String {
        let countdown = QuotaWindowVocabulary.resetCountdown(snapshot.resetAt, now: now)
        guard !countdown.isEmpty, countdown != "due" else {
            return "\(glanceAtCapCadenceLabel(snapshot)) cap, quota exhausted"
        }
        var parts = ["\(glanceAtCapCadenceLabel(snapshot)) cap, resets in \(countdown)"]
        if !exactTime.isEmpty { parts.append("on \(exactTime)") }
        return parts.joined(separator: ", ")
    }
}

/// Match the phone's last-known reading cue without changing cap or reset policy.
func glanceMeterFreshnessLabel(_ snapshot: QuotaWindowSnapshot) -> String? {
    guard snapshot.freshness == .stale, !snapshot.isAtCap, snapshot.remainingPercent != nil else { return nil }
    return snapshot.freshnessObservedAt == nil ? "unverified" : "stale"
}

/// One caption, one bar, one percentage, and one reset countdown.
struct GlanceMeter: View {
    let snapshot: QuotaWindowSnapshot
    let now: Date
    var pacingHighlights: Bool = false

    private var percent: Double? { snapshot.remainingPercent }
    private var freshnessLabel: String? { glanceMeterFreshnessLabel(snapshot) }
    /// The slot a reset countdown would occupy.
    ///
    /// Muse Assist's extra-token meter has no reset to count down to, and
    /// spelling "Extra Usage" there made the row wider than every other row and
    /// read as a broken column (owner, 2026-10-10).  The owner's word is a bold
    /// lowercase "extra", which is the same width as any other caption and says
    /// what the meter is; the full explanation stays in the tooltip and the
    /// spoken value, so nothing is actually lost.
    private var countdown: String {
        // The "extra" label is never displaced by a countdown.  The slot
        // displays the reset countdown rather than an "Updated h:mm" timestamp
        // which truncates and obscures the reset time (owner 2026-10-17).
        if let freshnessLabel { return freshnessLabel }
        if isMuseAssistExtra(snapshot) {
            return "extra"
        }
        return glanceResetCountdown(snapshot.resetAt, now: now)
    }

    /// The tooltip for a stale meter that has no reset to count down to.
    ///
    /// The countdown slot is empty then, so its own tooltip (which carries the
    /// "updated h:mm" staleness) has nothing to hang on; the bar carries it
    /// instead, and fresh meters keep an empty tooltip.  Muse Assist and Muse Code
    /// never display "Updated..." captions (owner 2026-10-17, 2026-10-18).
    private var staleBarHelp: String {
        guard countdown.isEmpty else { return "" }
        return glanceResetHelp(nil, now: now, observedAt: snapshot.freshnessObservedAt, isFresh: snapshot.isFresh) ?? ""
    }

    /// The extra meter is a bold lowercase word rather than a countdown, and it
    /// is a label rather than a time, so it takes the caption's ink rather than
    /// the dimmed countdown grey.
    private var isExtraLabel: Bool { freshnessLabel == nil && isMuseAssistExtra(snapshot) }
    private var metrics: QuotaBarMetrics { QuotaBarMetrics(snapshot: snapshot, now: now) }

    var body: some View {
        HStack(spacing: Metrics.glanceMeterGap) {
            Text(glanceMeterCaption(snapshot))
                .font(.caption.weight(.medium))
                // Ink, not `.primary` and not the status colour.  AG's #112
                // set this to `.primary`, which is very close; the owner asked
                // for the caption and the percentage to be black (white in
                // dark) specifically, so this is `Theme.ink` — which also
                // means it follows the high-contrast pure black/white.
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: Metrics.glanceMeterCaptionWidth, alignment: .trailing)
            // Red for the share used, green for the share left, and a black
            // marker for how far through the period we are.  This is the one
            // place the status colour appears.
            Group {
                if freshnessLabel == nil {
                    QuotaUsageBar(metrics: metrics, height: Metrics.glanceMeterBarHeight,
                                  dimmed: false,
                                  markerHeight: Metrics.glanceMeterMarkerHeight)
                } else {
                    // Keep the columns aligned without drawing a live bar for an old number.
                    Color.clear
                }
            }
            .frame(width: Metrics.glanceMeterBarWidth, height: Metrics.glanceMeterBarHeight)
            .help(staleBarHelp)
            Text(percent.map { "\(Int($0.rounded()))%" } ?? "—")
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(freshnessLabel == nil ? Theme.ink : Theme.ink.opacity(0.57))
                .padding(.horizontal, 3)
                .padding(.vertical, 1)
                .background(
                    pacingPillBackgroundColor(
                        remainingPercent: percent,
                        elapsedFraction: snapshot.elapsedFraction(now: now),
                        isEnabled: pacingHighlights && freshnessLabel == nil
                    ),
                    in: RoundedRectangle(cornerRadius: 3)
                )
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: Metrics.glanceMeterPercentWidth, alignment: .trailing)
            if !countdown.isEmpty {
                Text(countdown)
                    .font(isExtraLabel
                          ? .system(size: 10, weight: .bold)
                          : .system(size: 10, weight: .medium).monospacedDigit())
                    // "As dark as the %", which is `Theme.ink` at full strength.
                    // The countdown's 75% grey is right for a time that is
                    // secondary information and wrong for a label standing in
                    // for one (owner, 2026-10-10).
                    .foregroundStyle(isExtraLabel ? Theme.ink : Theme.ink.opacity(0.75))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    // Centred in its own column: the owner asked for the
                    // days/hours/minutes column to be centred, and a
                    // variable-width value cannot be centred in a trailing
                    // frame.
                    .frame(width: Metrics.glanceMeterCountdownWidth, alignment: .center)
                    .help(isExtraLabel ? "Extra token usage" : (glanceResetHelp(snapshot.resetAt, now: now, observedAt: snapshot.freshnessObservedAt, isFresh: snapshot.isFresh) ?? ""))
            } else {
                Color.clear
                    .frame(width: Metrics.glanceMeterCountdownWidth, height: 1)
            }
        }
        .frame(width: Metrics.glanceMeterWidth, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(glanceMeterCaption(snapshot))
        .accessibilityValue(spokenValue)
    }

    private var spokenValue: String {
        let reading = metrics.spokenSummary
        if isExtraLabel {
            return "\(reading), extra usage"
        }
        var parts: [String] = [reading]
        if freshnessLabel == nil, !countdown.isEmpty {
            parts.append("resets in \(glanceResetFullCountdown(snapshot.resetAt, now: now))")
        }
        // The same cue the phone and the widget show, so one reading says the
        // same thing on every surface.
        if let cue = QuotaStalenessRule.cue(observedAt: snapshot.freshnessObservedAt,
                                            resetAt: snapshot.resetAt,
                                            now: now,
                                            isAtCap: snapshot.isAtCap) {
            parts.append(cue)
        } else if let freshnessLabel {
            parts.append(freshnessLabel)
        }
        return parts.joined(separator: ", ")
    }
}

/// The two meter columns every Glance line shares: the row itself, and each
/// extra line under an expanded row.
///
/// Two columns, always.  A meter sits in the column its cadence names and is
/// never centred between them:
///
/// - A row with one meter puts it in the FIRST column, where a two-meter row's
///   first meter is, and leaves the second column empty.  (The row's single
///   meter is always its `short` slot; see `glanceMeterPair`.)  Owner ruling,
///   restated 2026-10-01: single bars start in the first column, the same x as
///   the "5h" bars of the rows above and below, so the bars, captions and
///   percentages form one grid down the whole popover.  PR #88 centred them
///   across the two columns; that is what this replaces.
/// - A line with only a long window, which an expanded row uses for a lone
///   weekly, keeps the first column reserved and puts the window under the
///   second, so it sits under the row's weekly meter.
struct GlanceMeterColumns: View {
    let short: QuotaWindowSnapshot?
    let long: QuotaWindowSnapshot?
    let now: Date
    /// Shown in the empty long column when a pool has no weekly meter.
    /// A nil gap leaves that column blank, which is what a one-meter provider
    /// (Grok Bot's weekly, in the first column) still wants.
    var longGap: String? = nil
    var pacingHighlights: Bool = false
    /// The exhausted window, when this line's plan is at its cap.  Owner
    /// 2026-10-11: at cap the line drops its bars and says so, because a bar
    /// labelled 100% next to an unusable plan reads as the opposite of the
    /// truth.
    var atCap: QuotaWindowSnapshot? = nil

    var body: some View {
        columns
            // The meter area is always the full two-meter width, whatever it
            // holds, so the columns land at the same x on every row.  Without
            // this the area competes with the row's own trailing spacer for the
            // leftover space and a column's position depends on how that
            // division happens to fall.
            .frame(width: Metrics.glanceMetersWidth, alignment: .leading)
    }

    @ViewBuilder
    private var columns: some View {
        if let atCap, let extra = glanceUsableMuseExtra([short, long].compactMap { $0 }) {
            HStack(spacing: Metrics.glanceMeterGroupGap) {
                VStack(spacing: 1) {
                    Text("Using extra balance")
                        .font(.caption.weight(.semibold))
                    Text(glanceAtCapSummary(atCap, now: now))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .frame(width: Metrics.glanceMeterWidth)
                column(extra)
            }
        } else if let atCap,
                  let weekly = glanceWeeklyBesideCap(atCap, windows: [short, long].compactMap { $0 }) {
            HStack(spacing: Metrics.glanceMeterGroupGap) {
                GlanceAtCap(snapshot: atCap, now: now)
                    .frame(width: Metrics.glanceMeterWidth)
                column(weekly)
            }
        } else if let atCap {
            GlanceAtCap(snapshot: atCap, now: now, spansFullMeterRow: true)
        } else if short != nil || long != nil {
            HStack(spacing: 0) {
                column(short)
                Spacer().frame(width: Metrics.glanceMeterGroupGap)
                column(long, gap: long == nil ? longGap : nil)
            }
        } else {
            // No window at all.  The width is still reserved so a row with no
            // reading does not re-centre itself in the popover.
            Color.clear.frame(height: 1)
        }
    }

    /// One column: a meter, or the same width left empty.  The fixed width is
    /// what puts a meter at exactly the same x on every line: without it the
    /// slot is as wide as its text, "1m" narrower than "31d 23h".
    @ViewBuilder
    private func column(_ snapshot: QuotaWindowSnapshot?, gap: String? = nil) -> some View {
        if let snapshot {
            GlanceMeter(snapshot: snapshot, now: now, pacingHighlights: pacingHighlights)
                .frame(width: Metrics.glanceMeterWidth, alignment: .leading)
        } else if let gap, !gap.isEmpty {
            // Centered in the empty column, not left-aligned inside the
            // right half (owner 2026-12-01).
            Text(gap)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .minimumScaleFactor(0.85)
                .frame(width: Metrics.glanceMeterWidth, alignment: .center)
                .accessibilityLabel(gap)
        } else {
            Spacer().frame(width: Metrics.glanceMeterWidth)
        }
    }
}

/// One extra line of meters under an expanded row: a model's or a pool's
/// windows that the row's own two meters leave out, in the same two columns.
struct GlanceMeterLine: Identifiable, Equatable {
    /// "Video", "Sonnet", "Overall": what these windows measure.
    let label: String
    let short: QuotaWindowSnapshot?
    let long: QuotaWindowSnapshot?

    var id: String {
        [label, short?.window.id ?? "-", long?.window.id ?? "-"].joined(separator: "|")
    }
}

/// The lines an expanded row shows: every window the row's own two meters do
/// not, and nothing the row already shows.  Windows are grouped by what they
/// measure (MiniMax's "video" model, Claude's Sonnet family), shortest cadence
/// first, two to a line.  A group with one window puts it in the column that
/// matches its cadence, so a lone weekly sits under the row's weekly meter, and
/// a group of three or more keeps each cadence in its own column
/// (`glanceMeterLines`).
///
/// A masked Antigravity window is left out: its number cannot mean anything,
/// and the row already skips it for the same reason.
func glanceExpandedLines(for row: DisplaySection, now: Date) -> [GlanceMeterLine] {
    let pair = glanceMeterPair(for: row, now: now)
    let shownWindows = [pair.short, pair.long].compactMap { $0 }
    let shown = Set(shownWindows.map(\.window.id))

    // The same reading from a second source (two readers both reporting a 5h
    // and a weekly window) is the row's own number again, not another window.
    // Only a different source is treated as a duplicate, and only when it
    // reads the same allowance: two windows from one source that share a label
    // and cadence are two windows, and so are two accounts'.
    var holders: [String: [QuotaWindowSnapshot]] = [:]
    func key(_ snapshot: QuotaWindowSnapshot) -> String { glanceMeterKey(snapshot) }
    func source(_ snapshot: QuotaWindowSnapshot) -> String { snapshot.window.source ?? "" }
    for snapshot in shownWindows { holders[key(snapshot), default: []].append(snapshot) }
    var rest: [QuotaWindowSnapshot] = []
    // An empty duplicate is no more an extra line than it is a second meter.
    let drawable = glanceDrawableWindows(row.section.windows.filter {
        !$0.window.isSupplementaryVideoQuota && !row.isMasked($0)
            && !QuotaCapRule.isMoneyMeter(
                cadenceToken: $0.window.window, quotaUnit: $0.window.quotaUnit)
    })
    for snapshot in drawable where !shown.contains(snapshot.window.id) {
        if isEmptyAntigravityPoolWeek(snapshot, in: row) { continue }
        if let known = holders[key(snapshot)],
           !known.contains(where: { source($0) == source(snapshot) }),
           known.contains(where: { glanceSameAllowance($0, snapshot) }) { continue }
        // A second report of the unified pool is the row's own number again,
        // whatever source it names (CC-236).
        if let known = holders[key(snapshot)],
           known.contains(where: { glanceIsCopy(snapshot, of: $0) }) { continue }
        holders[key(snapshot), default: []].append(snapshot)
        rest.append(snapshot)
    }

    var order: [String] = []
    var grouped: [String: [QuotaWindowSnapshot]] = [:]
    for snapshot in rest {
        let label = glanceLineLabel(snapshot)
        let key: String
        if snapshot.window.canonicalProviderKey == "openai", snapshot.window.isSubModelLimit {
            let parts = snapshot.window.id.components(separatedBy: ":")
            key = parts.last == "primary" || parts.last == "secondary"
                ? parts.dropLast().joined(separator: ":") : snapshot.window.id
        } else {
            key = label
        }
        if grouped[key] == nil { order.append(key) }
        grouped[key, default: []].append(snapshot)
    }

    return order.flatMap { label -> [GlanceMeterLine] in
        let windows = (grouped[label] ?? []).enumerated().sorted { lhs, rhs in
            let left = glanceWindowLength(lhs.element, now: now)
            let right = glanceWindowLength(rhs.element, now: now)
            return left == right ? lhs.offset < rhs.offset : left < right
        }.map(\.element)
        let displayLabel = windows.first.map(glanceLineLabel) ?? label
        // A Claude model's weekly meter belongs under the actual headline
        // weekly meter, which moves to the first column when displayed alone.
        if row.providerKey == "anthropic", windows.count == 1, let window = windows.first,
           window.window.isSubModelLimit, reportsWeeklyCadence(window),
           let first = pair.short, reportsWeeklyCadence(first) {
            return [GlanceMeterLine(label: displayLabel, short: window, long: nil)]
        }
        return glanceMeterLines(label: displayLabel, windows: windows, now: now)
    }
}

/// One group's windows, shortest first, as lines of two meters.
///
/// - One window sits in the column its cadence names, so a lone weekly is
///   under the row's weekly meter.
/// - Two windows share one line, the shorter first, whatever their cadence:
///   MiniMax's video 1d and 1w are both "long" by the row's rule and still
///   read as a pair.
/// - Three or more are split by cadence, short windows down the first column
///   and long ones down the second, so a third window is never put under the
///   wrong meter.  A group of a single cadence is paired in order, with a
///   lone leftover in the column its cadence names.
private func glanceMeterLines(label: String, windows: [QuotaWindowSnapshot], now: Date) -> [GlanceMeterLine] {
    func alone(_ snapshot: QuotaWindowSnapshot) -> GlanceMeterLine {
        glanceCadence(snapshot, now: now) == .short
            ? GlanceMeterLine(label: label, short: snapshot, long: nil)
            : GlanceMeterLine(label: label, short: nil, long: snapshot)
    }
    switch windows.count {
    case 0:
        return []
    case 1:
        return [alone(windows[0])]
    case 2:
        return [GlanceMeterLine(label: label, short: windows[0], long: windows[1])]
    default:
        let shorts = windows.filter { glanceCadence($0, now: now) == .short }
        let longs = windows.filter { glanceCadence($0, now: now) == .long }
        if !shorts.isEmpty && !longs.isEmpty {
            return (0..<max(shorts.count, longs.count)).map { index in
                GlanceMeterLine(label: label,
                                short: index < shorts.count ? shorts[index] : nil,
                                long: index < longs.count ? longs[index] : nil)
            }
        }
        return stride(from: 0, to: windows.count, by: 2).map { index in
            index + 1 < windows.count
                ? GlanceMeterLine(label: label, short: windows[index], long: windows[index + 1])
                : alone(windows[index])
        }
    }
}

/// What a window measures, for the label at the start of an extra line: its
/// model ("video" reads "Video"), the name in its label's parentheses
/// ("7d window (Sonnet)" reads "Sonnet"), or its pool.  A window that names
/// only its cadence covers the whole subscription, so it reads "Overall".
func glanceLineLabel(_ snapshot: QuotaWindowSnapshot) -> String {
    if snapshot.window.canonicalProviderKey == "openai", snapshot.window.isSubModelLimit {
        return snapshot.window.label.components(separatedBy: " · ").first ?? snapshot.window.label
    }
    let cadence = QuotaWindowVocabulary.standardCadence(
        windowToken: snapshot.window.window,
        label: snapshot.window.label,
        resetAt: snapshot.resetAt,
        periodStart: snapshot.window.periodStartDate,
        monthlyHint: glanceIsMonthly(snapshot)
    )
    if cadence == QuotaWindowVocabulary.otherLimit { return QuotaWindowVocabulary.otherLimit }
    return cadence
}

/// A model or family name as a person reads it: a single lower-case word
/// gains a capital ("video" reads "Video"), and anything else — "gpt-5-codex",
/// "Gemini 3 Pro" — is left exactly as the provider wrote it.
private func glanceModelName(_ name: String) -> String {
    guard !name.isEmpty, name.allSatisfy({ $0.isLetter && $0.isLowercase }) else { return name }
    return name.prefix(1).uppercased() + name.dropFirst()
}

/// How long a window's period is, for putting a group's shorter cadence in the
/// first column.  Unknown lengths sort last.
private func glanceWindowLength(_ snapshot: QuotaWindowSnapshot, now: Date) -> TimeInterval {
    switch glanceWindowPeriod(snapshot) {
    case .fixed(let seconds): return seconds
    case .calendarMonths: return 30 * 86_400
    case nil: break
    }
    if let reset = snapshot.resetAt, reset > now { return reset.timeIntervalSince(now) }
    return .greatestFiniteMagnitude
}

/// Fleet MiniMax opens for history, but still suppresses duplicate quota details.
func glanceRowShowsExtraMeters(_ row: DisplaySection, origin: QuotaOrigin) -> Bool {
    !(origin == .fleet && row.providerKey == "minimax")
}

/// The short status a row shows in place of its meters when it has no reading.
func glanceRowStatusText(issue: String?, hasWindows: Bool, providerKey: String? = nil) -> String {
    if let issue {
        if issue == ClaudeLoginState.idle.issue { return "login idle" }
        if issue == ClaudeLoginState.signedOut.issue { return "Claude Code sign-in needed" }
        if issue.localizedCaseInsensitiveContains("permission") { return "needs permission" }
        // The sign-in wording is spelled both ways:  the Antigravity reader
        // says "one-time sign-in" and other readers say "sign in".  A row that
        // needs a sign-in must say so, not "unavailable" (owner, 2026-11-30).
        let lower = issue.lowercased()
        let needsSignIn = lower.contains("sign in") || lower.contains("sign-in")
        if needsSignIn && providerKey == AntigravityDisplay.providerKey { return "local reader needs sign-in" }
        return needsSignIn ? "not signed in" : "unavailable"
    }
    return hasWindows ? "not signed in" : "no report"
}

/// Whether the row may draw the at-cap verdict instead of its status text.
///
/// A row with a problem never does:  when the local read failed, the row is
/// filled with a copy this Mac did not take, so a cap verdict drawn from it
/// states as fact something the row cannot vouch for.  The status text says
/// what is wrong instead (owner, 2026-11-30:  the Claude row read "7-day cap
/// resets in 1d 6h" while the account was at 87%).
func glanceRowShowsCapVerdict(issue: String?, percent: Double?, isAtCap: Bool) -> Bool {
    issue == nil && (percent != nil || isAtCap)
}

/// One platform, one line.  The only compact row type in the app.
struct GlanceRow: View {
    let row: DisplaySection
    let now: Date
    let issue: String?
    let origin: QuotaOrigin
    let markStyle: MarkStyle
    /// Whether the per-provider reset-alarm bell sits at the very left of the
    /// row.  Shown only while the header's All is off; with All on, every
    /// provider alarms and a per-row bell would have nothing to choose.
    var showsAlarmToggle: Bool = false
    /// This provider's own pick: a solid bell when on, a faint outline when off.
    var isAlarmEnabled: Bool = false
    var showsExtraMeters: Bool = true
    /// Whether the inline expansion is shown below this row.  Driven by the
    /// popover's `expandedIds` set, threaded down here so the chevron and the
    /// detail lines animate together.
    var isExpanded: Bool = false
    var hasAnomaly: Bool = false
    var pacingHighlights: Bool = false
    /// Owner 2026-10-10: when a window is projected to run out before its next
    /// reset, the platform name and its subtitle go italic and grey.  Passed in
    /// rather than looked up so the row stays a plain view.
    var isAtRisk: Bool = false

    /// The owner's per-provider Settings (plan name, cost, renewal, custom
    /// subtitle).  Lets the row show the plan/cost/renewal detail line even
    /// when a custom subtitle is set — the two never swallow each other here.
    var customInfo: PlatformCustomInfo? = nil
    var historyModel: MonitorModel? = nil
    /// Tap handler for the row's body — opening or closing the expansion.
    /// The bell is a sibling of the tappable body, so a tap on the bell never
    /// expands a row.
    var onTap: (() -> Void)? = nil
    var onToggleAlarm: (() -> Void)? = nil

    private var section: QuotaPlatformSection { row.section }

    /// The windows the row's own meters leave out, as extra lines of meters.
    /// A row showing an issue instead of meters has nothing to open.
    private var extraLines: [GlanceMeterLine] {
        guard showsExtraMeters, issue == nil, !row.isAtCap else { return [] }
        return glanceExpandedLines(for: row, now: now)
    }

    private var platformNameDimmed: Bool {
        // When Muse Assist (or any service) is at its subscription cap but is
        // actively using extra balance, it is working fine and should not be
        // greyed out or in italics (owner 2026-10-17).
        if row.isAtCap && glanceUsableMuseExtra(row.section.windows) != nil {
            return false
        }
        // A row that has a problem is not a capped row:  the cap verdict came
        // from a window this Mac did not read itself (a copy adopted into a
        // row whose own read failed), so greying the row as "capped" hides
        // the finding that explains it (owner, 2026-11-30:  the Claude row
        // read "7-day cap resets in 1d 6h" while the account was at 87%).
        if issue != nil { return isAtRisk }
        return isAtRisk || row.isAtCap
    }

    private var canExpand: Bool {
        historyModel != nil || !extraLines.isEmpty || (origin == .local && !section.providerDetailRows.isEmpty)
    }

    /// The window the row speaks for: the one closest to its cap, ignoring any
    /// window whose percentage cannot mean anything.
    private var driving: QuotaWindowSnapshot? { row.driving }

    private var percent: Double? {
        issue == nil ? row.remainingPercent : nil
    }

    private var isLive: Bool { issue == nil && section.hasFreshReport }

    /// The two meters this row shows.  Empty only when the row has no window
    /// at all, in which case the row shows its status where the meters go.
    private var meters: GlanceMeterPair {
        issue == nil ? glanceMeterPair(for: row, now: now) : GlanceMeterPair()
    }

    private var statusText: String {
        glanceRowStatusText(issue: issue, hasWindows: !section.windows.isEmpty, providerKey: row.providerKey)
    }

    /// The plan/cost/renewal detail line for this row, shown under the provider
    /// name whenever the owner enabled "Display Plan, Cost and Renewal" —
    /// regardless of any custom subtitle, which the card keeps showing.
    private var planDetail: String? {
        section.planCostRenewalDetail(customInfo: customInfo)
    }

    /// The long column's explanation when this pool has no weekly meter.
    private var weeklyGap: String? {
        antigravityWeeklyGap(for: row, now: now)
    }

    private var attribution: String? {
        guard origin == .fleet else { return nil }
        let source = driving?.window.source?.trimmingCharacters(in: .whitespacesAndNewlines)
        let observed = driving?.observedAt.map { "reported \($0.formatted(date: .omitted, time: .shortened))" }
        let parts = [source, observed].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                if showsAlarmToggle {
                    alarmToggle.padding(.leading, Metrics.glanceGutter)
                    Spacer().frame(width: Metrics.glanceLogoGap)
                }
                rowBody
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Metrics.glanceLocalRowHeight)
            if isExpanded && canExpand {
                expandedSection
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isExpanded)
    }

    /// The logo and the name.  The row's tooltip belongs here (and to the
    /// status text), not to the whole row: a countdown carries a tooltip of
    /// its own, and two nested tooltips leave it to AppKit which one shows.
    private var nameBlock: some View {
        HStack(spacing: 0) {
            // Keyed by the row, not the platform, so each Antigravity pool
            // wears its own mark: the colour Gemini star, or the solid
            // Third-Party star.
            PlatformLogo(providerKey: row.id, size: 16, style: markStyle,
                         iconHint: row.poolKey == nil ? row.section.iconHint : nil)
                .frame(width: Metrics.glanceLogoWidth, height: Metrics.glanceLogoWidth)
            Spacer().frame(width: Metrics.glanceLogoGap)
            VStack(alignment: .leading, spacing: 1) {
                // An Antigravity row names its pool, which does not fit beside
                // the platform in the title column, so the pool takes the second
                // line rather than being truncated away.
                HStack(spacing: 3) {
                    Text(row.poolTitle == nil ? row.title : row.platformTitle)
                        .font(.subheadline.weight(.medium))
                        // Italic and dimmed while the row is at risk or already
                        // capped, so the eye reads the cap line first.
                        .italic(platformNameDimmed)
                        .foregroundStyle(platformNameDimmed ? Theme.ink.opacity(0.45) : Theme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if hasAnomaly {
                        Image(systemName: "flame.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(Theme.warning)
                            .help("Active runaway usage anomaly detected")
                    }
                }
                if let subtitle = row.poolTitle ?? section.displaySubtitle(customInfo: customInfo) {
                    Text(subtitle)
                        .font(.caption2)
                        .italic(platformNameDimmed)
                        .foregroundStyle(platformNameDimmed ? Theme.ink.opacity(0.40) : .secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .truncationMode(.tail)
                }
            }
            .frame(width: Metrics.glanceRowTitleWidth, alignment: .leading)
        }
        .help(helpText)
    }

    /// The logo, the name, the two meters and the chevron: the part a tap
    /// expands, and the part VoiceOver reads as one element.  Expandable
    /// rows are real Buttons so Full Keyboard Access and VoiceOver can
    /// operate them; a bare tap gesture is invisible to both (Slice 4,
    /// FIX-A11Y-KEYBOARD).  Rows that cannot expand stay plain elements.
    @ViewBuilder
    private var rowBody: some View {
        if canExpand {
            Button { onTap?() } label: { rowContent }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(row.title)
                .accessibilityValue(spokenValue)
                .accessibilityHint(isExpanded ? "Double-tap to collapse." : "Double-tap to expand.")
        } else {
            rowContent
                .accessibilityElement(children: .combine)
                .accessibilityLabel(row.title)
                .accessibilityValue(spokenValue)
        }
    }

    private var rowContent: some View {
        HStack(spacing: 0) {
            nameBlock
            Spacer().frame(width: Metrics.glanceColumnGap)
            if glanceRowShowsCapVerdict(issue: issue, percent: percent, isAtCap: row.isAtCap) {
                // Both cadences, always.  The 4-5hr window and the
                // weekly/monthly window are the two numbers an owner
                // actually routes on, and hiding the second one behind a
                // click made the compact row say half the truth.
                //
                // A row with an issue never takes this branch:  its meters
                // are not this Mac's own readings, so a cap verdict drawn
                // from them would state as fact something the row itself
                // cannot vouch for.  The status text says what is wrong
                // instead (owner, 2026-11-30).
                GlanceMeterColumns(short: meters.short, long: meters.long, now: now,
                                   longGap: weeklyGap, pacingHighlights: pacingHighlights,
                                   atCap: row.atCapWindow)
            } else {
                // Where a single meter's bar would start (Cursor's, say),
                // left-aligned, so a row without a reading still lines up
                // with the bars in the rows above and below it.
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.leading, Metrics.glanceMeterBarInset)
                    .help(helpText)
            }
            Spacer(minLength: Metrics.glanceColumnGap)
            // Reserve the same trailing margin in static renders.
            if canExpand {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    // Darker than `.tertiary`, which at 9pt on a light surface
                    // is barely distinguishable from the row behind it.
                    .foregroundStyle(Theme.ink.opacity(0.55))
                    // Centred on the row's own axis, so the chevron sits the
                    // same distance from the right edge as the row is from its
                    // own top and bottom.  A frame with only a width pinned it
                    // to the leading edge of its slot and left it riding high.
                    .frame(width: Metrics.glanceChevronWidth, height: Metrics.glanceLocalRowHeight)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    .accessibilityHidden(true)
            } else {
                Spacer().frame(width: Metrics.glanceChevronWidth)
            }
        }
        .padding(.leading, showsAlarmToggle ? 0 : Metrics.glanceGutter)
        .padding(.trailing, Metrics.glanceGutter)
        .frame(maxWidth: .infinity, minHeight: Metrics.glanceLocalRowHeight, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// The row's tooltip: the issue when there is one, and for a fleet row
    /// the source and time it was reported, which the row itself leaves to
    /// the source's heading.
    private var helpText: String {
        if let issue { return issue }
        return [row.title, attribution, weeklyGap].compactMap { $0 }.joined(separator: " · ")
    }

    /// The per-provider reset-alarm switch: solid when this provider alarms,
    /// faint when it does not.
    private var alarmToggle: some View {
        Button { onToggleAlarm?() } label: {
            Image(systemName: isAlarmEnabled ? "bell.fill" : "bell")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isAlarmEnabled ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.faint))
                // 28pt hit area in the 16pt slot: the row's width budget
                // is pinned by Metrics.glanceRowIntrinsicWidth, so the
                // extra area is centred overlap, not layout (FIX-HIT-TARGET).
                .frame(width: 28, height: 28)
                .padding(.horizontal, (Metrics.glanceAlarmBellWidth - 28) / 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isAlarmEnabled
              ? "Reset alarm is on for \(row.title)." + sentenceGap + "Click to turn it off."
              : "Reset alarm is off for \(row.title)." + sentenceGap + "Click to turn it on.")
        .accessibilityLabel("Reset Alarm For \(row.title)")
        .accessibilityValue(isAlarmEnabled ? "on" : "off")
        .accessibilityAddTraits(isAlarmEnabled ? [.isSelected] : [])
    }

    /// Inline expansion: the windows the row's two meters leave out, as more
    /// lines of meters in exactly the row's format and columns — a label where
    /// the name sits, then caption, bar, percentage and countdown under each
    /// of the row's two meters.  Nothing the row already shows is repeated.
    @ViewBuilder
    private var expandedSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(extraLines) { line in
                HStack(spacing: 0) {
                    if showsAlarmToggle {
                        Spacer().frame(width: Metrics.glanceAlarmBellWidth + Metrics.glanceLogoGap)
                    }
                    Spacer().frame(width: Metrics.glanceLogoWidth + Metrics.glanceLogoGap)
                    Text(lineTitle(line))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: Metrics.glanceRowTitleWidth, alignment: .leading)
                        .help(lineHelp(line))
                    Spacer().frame(width: Metrics.glanceColumnGap)
                    GlanceMeterColumns(short: line.short, long: line.long, now: now,
                                       pacingHighlights: pacingHighlights,
                                       atCap: row.atCapWindow)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Metrics.glanceGutter)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Metrics.glanceExpandedLineHeight)
                // An explicit value, as the row has: a label alone replaces
                // the combined children's, which would drop the "1d" and "7d".
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(lineAccessibilityTitle(line))
                .accessibilityValue(glanceMetersSpeech([line.short, line.long], now: now))
            }
            if origin == .local && !section.providerDetailRows.isEmpty {
                ProviderDetailsView(rows: section.providerDetailRows)
                    .padding(.horizontal, Metrics.glanceGutter)
                    .padding(.vertical, 6)
            }
            if let historyModel {
                GlanceUsageHistory(model: historyModel, row: row)
                    .padding(.horizontal, Metrics.glanceGutter)
                    .padding(.vertical, 7)
            }
        }
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface.opacity(0.55))
    }

    private func lineTitle(_ line: GlanceMeterLine) -> String {
        let windows = [line.short, line.long].compactMap { $0 }
        if let subModel = windows.first(where: { $0.window.isSubModelLimit }) {
            if subModel.window.canonicalProviderKey == "openai" { return line.label }
            if subModel.window.canonicalProviderKey == "google-antigravity" {
                // "Argon", the way the Claude row names "Fable":  the model,
                // not the pool it belongs to.
                return "Argon"
            }
            if let model = subModel.window.modelId, !model.isEmpty {
                return model.capitalized
            }
            if subModel.window.label.localizedCaseInsensitiveContains("fable") {
                return "Fable"
            }
        }
        return line.label
    }

    private func lineHelp(_ line: GlanceMeterLine) -> String {
        let windows = [line.short, line.long].compactMap { $0 }
        if let first = windows.first {
            return first.window.label
        }
        return line.label
    }

    private func lineAccessibilityTitle(_ line: GlanceMeterLine) -> String {
        let title = lineTitle(line)
        return title == line.label ? line.label : "\(title), \(line.label)"
    }

    /// Speaks both cadences, not just the row's headline number, because that
    /// is what the row now shows on the line.  A screen reader user gets the
    /// same two numbers an owner reads at a glance.
    private var spokenValue: String {
        var parts: [String] = []
        // A capped row shows no meters, so speaking them would describe
        // something the row no longer displays.  Say the cap instead.
        if let atCap = percent == nil ? nil : row.atCapWindow {
            parts.append(GlanceAtCap(snapshot: atCap, now: now).spokenDescription)
            if let weekly = glanceWeeklyBesideCap(atCap, windows: [meters.short, meters.long].compactMap({ $0 })) {
                parts.append(glanceMetersSpeech([weekly], now: now))
            }
        } else {
            let meterSpeech = glanceMetersSpeech([meters.short, meters.long], now: now)
            if meterSpeech.isEmpty {
                parts.append(percent == nil
                             ? statusText
                             : QuotaBarMetrics(remainingPercent: percent, elapsedFraction: nil).spokenSummary)
            } else {
                // Each meter says its own reset, so the row does not say it again.
                parts.append(meterSpeech)
            }
        }
        switch origin {
        case .fleet: parts.append("from another device")
        case .local: parts.append(isLive ? "live" : "last report")
        }
        if let issue { parts.append(issue) }
        if let weeklyGap { parts.append(weeklyGap) }
        return parts.joined(separator: ", ")
    }
}

/// Shown below the platform list when a reader's saved login is present on
/// this Mac but unreadable until the owner allows this build once.  The button
/// deep-links to Platforms & Sources, where the one-time step lives.
struct ConsentRow: View {
    let message: String
    var action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.circle")
                .font(.system(size: 16))
                .foregroundStyle(Theme.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(message)
                    .font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Dashboard", action: action)
                    .controlSize(.small)
                    .help("Open Dashboard")
                    .accessibilityLabel("Open Dashboard")
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.warning.opacity(0.35)))
    }
}

/// Shown below the platform list whenever neither push nor pull is configured.
/// Glance is the surface that actually gets opened, so this is where fleet sync
/// has to announce itself.
struct FleetSetupRow: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.up.arrow.down.circle")
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.fleet)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Share With Other Devices")
                        .font(.subheadline.weight(.medium))
                    Text("Share this Mac's readings, or show your other devices here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: Metrics.glanceCTARowHeight)
            .frame(maxWidth: .infinity)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.fleet.opacity(0.4)))
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .help("Share With Other Devices")
        .accessibilityLabel("Share With Other Devices")
    }
}

/// A countdown's non-zero units, largest first, for a time left of one minute
/// or more: 4d 0h 59m is ["4d", "59m"].  Whole minutes left, so a countdown
/// never claims more time than there is.
private func glanceCountdownUnits(seconds: Int) -> [String] {
    let minutes = seconds / 60
    let days = minutes / 1_440
    let hours = (minutes % 1_440) / 60
    let mins = minutes % 60
    return [(days, "d"), (hours, "h"), (mins, "m")].filter { $0.0 > 0 }.map { "\($0.0)\($0.1)" }
}

/// Reset countdown without the "Resets in" prefix, in at most its two largest
/// non-zero units: "4d 2h", "17d 4h", "2h 42m", "45m", "<1m".  A unit that is
/// zero is skipped rather than shown, so a countdown never reads "1d 0h" or
/// "0h", and 4d 0h 59m reads "4d 59m".  The full value is
/// `glanceResetFullCountdown`, one hover away.
func glanceResetCountdown(_ reset: Date?, now: Date) -> String {
    guard let reset else { return "" }
    let seconds = Int(reset.timeIntervalSince(now).rounded())
    guard seconds > 0 else { return "due" }
    guard seconds >= 60 else { return "<1m" }
    return glanceCountdownUnits(seconds: seconds).prefix(2).joined(separator: " ")
}

/// Reset countdown in a single unit rounded up: "2h", "59m", "3d", "<1m", "due".
///
/// When the PiP HUD narrows to where two time units cannot fit, it degrades to
/// one unit rounded up rather than dropping the countdown entirely:
/// 1.2h (1h 12m) -> 2h, 59m -> 59m, 2d 2h -> 3d.
func glanceResetCompactCountdown(_ reset: Date?, now: Date) -> String {
    guard let reset else { return "" }
    let seconds = Int(reset.timeIntervalSince(now).rounded())
    guard seconds > 0 else { return "due" }
    guard seconds >= 60 else { return "<1m" }
    let minutes = seconds / 60
    if minutes < 60 {
        return "\(minutes)m"
    } else if minutes < 1_440 {
        let hours = (minutes + 59) / 60
        return "\(hours)h"
    } else {
        let days = (minutes + 1_439) / 1_440
        return "\(days)d"
    }
}

/// The whole countdown, down to the minute, with zero units skipped the same
/// way: "4d 2h 42m", "2h 42m", "2h", "45m".
func glanceResetFullCountdown(_ reset: Date?, now: Date) -> String {
    guard let reset else { return "" }
    let seconds = Int(reset.timeIntervalSince(now).rounded())
    guard seconds > 0 else { return "due" }
    guard seconds >= 60 else { return "less than a minute" }
    return glanceCountdownUnits(seconds: seconds).joined(separator: " ")
}

/// The countdown's tooltip: the full value, the reset's own date and time, and
/// optional staleness info when not fresh:
/// "Resets in 4d 2h 42m, on Fri, Oct 3, 7:09 PM · updated 6:15 PM".  Nil when there is no reset or update.
func glanceResetHelp(_ reset: Date?, now: Date, observedAt: Date? = nil, isFresh: Bool = true) -> String? {
    guard let reset else {
        if let observedAt, !isFresh {
            if let cue = QuotaStalenessRule.cue(observedAt: observedAt, resetAt: nil, now: now) {
                return cue
            }
            return "Updated \(observedAt.formatted(date: .omitted, time: .shortened))"
        }
        return nil
    }
    let when = reset.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
    let prefix = reset > now
        ? "Resets in \(glanceResetFullCountdown(reset, now: now)), on \(when)"
        : "Reset was due \(when)"
    if let observedAt, !isFresh {
        if let cue = QuotaStalenessRule.cue(observedAt: observedAt, resetAt: reset, now: now) {
            return "\(prefix) · \(cue)"
        }
        return "\(prefix) · updated \(observedAt.formatted(date: .omitted, time: .shortened))"
    }
    return prefix
}

/// Dedicated prominent button style matching the runaway notice banner in height (28pt)
/// and corner radius (6pt), while maintaining high contrast in both dark and light modes.
struct GlanceFooterProminentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    /// Observed so Dashboard follows the accent live; see `accentColor`.
    @ObservedObject var model: MonitorModel

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            // The ink follows the *accent*, not the appearance.
            //
            // This read `colorScheme`, which is only correct while every accent
            // is dark enough to carry white.  The four light accents (owner
            // request 2026-10-06) broke that assumption: in Light appearance a
            // light accent got white text on a light fill, about 1.8:1.  The
            // owner noticed one swatch reading as black text on the System
            // control and white text on Dashboard (2026-10-09) -- AppKit
            // derives a native control's label colour from its own fill, so only
            // the hand-drawn surfaces were wrong.
            .foregroundStyle(Theme.onAccent.opacity(colorScheme == .dark ? 0.92 : 1.0))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(model.accentColor.opacity(configuration.isPressed ? 0.82 : 1.0))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    // The hairline sits half on the fill and half off it, so its
                    // contrast has to move with the ink rather than being white
                    // outright and white-at-15%.
                    .strokeBorder(Theme.onAccent.opacity(colorScheme == .dark ? 0.25 : 0.15),
                                  lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .shadow(color: Color.black.opacity(configuration.isPressed ? 0.02 : 0.12), radius: 1, y: 1)
    }
}
