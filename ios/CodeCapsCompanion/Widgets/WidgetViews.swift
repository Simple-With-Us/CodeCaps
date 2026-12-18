import SwiftUI
import WidgetKit
import AppIntents

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Cross-Platform Color Helpers

private var prefersPhoneOverviewRows: Bool {
    #if os(iOS)
    true
    #else
    false
    #endif
}

private struct WidgetMarkStyleKey: EnvironmentKey {
    static let defaultValue: WidgetMarkStyle = .brand
}

private struct WidgetShowsLogoKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var codeCapsWidgetMarkStyle: WidgetMarkStyle {
        get { self[WidgetMarkStyleKey.self] }
        set { self[WidgetMarkStyleKey.self] = newValue }
    }
    var codeCapsWidgetShowsLogo: Bool {
        get { self[WidgetShowsLogoKey.self] }
        set { self[WidgetShowsLogoKey.self] = newValue }
    }
}

struct WidgetAppearance: ViewModifier {
    let entry: CodeCapsWidgetEntry
    @Environment(\.colorScheme) private var systemScheme

    func body(content: Content) -> some View {
        let scheme: ColorScheme = switch entry.markStyle {
        case .monochromeLight: .light
        case .monochromeDark: .dark
        default: systemScheme
        }
        content
            .environment(\.codeCapsWidgetMarkStyle, entry.markStyle)
            .environment(\.codeCapsWidgetShowsLogo, entry.showsLogo)
            .environment(\.colorScheme, scheme)
    }

    static func background(for style: WidgetMarkStyle) -> Color {
        switch style {
        case .monochromeLight: return Color(white: 0.97)
        case .monochromeDark: return Color(white: 0.11)
        default: return WidgetColors.background
        }
    }
}

enum WidgetColors {
    static var background: Color {
        #if canImport(UIKit)
        return Color(uiColor: .systemBackground)
        #elseif canImport(AppKit)
        return Color(nsColor: .windowBackgroundColor)
        #else
        return Color.black
        #endif
    }

    static var secondaryBackground: Color {
        #if canImport(UIKit)
        return Color(uiColor: .secondarySystemBackground)
        #elseif canImport(AppKit)
        return Color(nsColor: .controlBackgroundColor)
        #else
        return Color.gray.opacity(0.15)
        #endif
    }

    static var tertiaryBackground: Color {
        #if canImport(UIKit)
        return Color(uiColor: .tertiarySystemBackground)
        #elseif canImport(AppKit)
        return Color(nsColor: .underPageBackgroundColor)
        #else
        return Color.gray.opacity(0.08)
        #endif
    }

    static let teal = Color(red: 0.15, green: 0.72, blue: 0.68)

    static func meterRemaining(light: Color, scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.40, green: 0.89, blue: 0.84) : light
    }

    static func meterUsed(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 1.0, green: 0.52, blue: 0.52)
                        : Color(red: 0.65, green: 0.12, blue: 0.20)
    }

    static func meterCaption(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.86, green: 0.90, blue: 0.93)
                        : Color(red: 0.16, green: 0.21, blue: 0.26)
    }
}

// MARK: - Provider Mark / Icon View

struct ProviderMarkView: View {
    let providerKey: String
    /// The row's own id, which names the Antigravity pool: `antigravity-gemini`
    /// wears the colour Gemini star, `antigravity-third-party` the one-colour
    /// star (a template asset, so it follows Light and Dark).
    var itemId: String? = nil
    let size: CGFloat
    @Environment(\.codeCapsWidgetMarkStyle) private var markStyle

    init(providerKey: String, itemId: String? = nil, size: CGFloat) {
        self.providerKey = providerKey
        self.itemId = itemId
        self.size = size
    }

    static func usesTemplate(for asset: String, style: WidgetMarkStyle) -> Bool {
        style != .brand || asset == "provider-openai" || asset == "provider-zai"
    }

    var body: some View {
        if let custom = customMarkImage() {
            custom
                .renderingMode(markStyle == .brand ? .original : .template)
                .resizable()
                .foregroundStyle(.primary)
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        } else if let asset = assetName(for: providerKey), let image = bundledImage(named: asset) {
            image
                .renderingMode(Self.usesTemplate(for: asset, style: markStyle) ? .template : .original)
                .resizable()
                .scaledToFit()
                .foregroundStyle(.primary)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        } else {
            fallbackBadge
        }
    }

    private var fallbackBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .fill(Color.secondary.opacity(0.15))
            Image(systemName: "questionmark.square.dashed")
                .font(.system(size: size * 0.55, weight: .medium))
                .foregroundColor(.secondary)
        }
        .frame(width: size, height: size)
    }

    private func customMarkImage() -> Image? {
        let fm = FileManager.default
        guard let groupURL = fm.containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshotStore.appGroupId) else {
            return nil
        }
        let cleanKey = providerKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let candidates = [
            groupURL.appendingPathComponent("CustomMarks", isDirectory: true),
            groupURL.appendingPathComponent("CodeCaps/CustomMarks", isDirectory: true)
        ]
        for dir in candidates {
            for ext in ["png", "svg", "jpg", "jpeg"] {
                let fileURL = dir.appendingPathComponent("\(cleanKey).\(ext)")
                if fm.fileExists(atPath: fileURL.path) {
                    #if canImport(UIKit)
                    if let uiImg = UIImage(contentsOfFile: fileURL.path) {
                        return Image(uiImage: uiImg)
                    }
                    #elseif canImport(AppKit)
                    if let nsImg = NSImage(contentsOf: fileURL) {
                        return Image(nsImage: nsImg)
                    }
                    #endif
                }
            }
        }
        return nil
    }

    private func bundledImage(named name: String) -> Image? {
        #if canImport(UIKit)
        if let img = UIImage(named: name) {
            return Image(uiImage: img)
        }
        #elseif canImport(AppKit)
        if let img = NSImage(named: NSImage.Name(name)) {
            return Image(nsImage: img)
        }
        #endif
        return nil
    }

    private func assetName(for key: String) -> String? {
        CompanionProviderMarkAssets.catalogAssetName(providerKey: key, itemId: itemId)
    }
}

// MARK: - Mini Progress Bar

struct MiniProgressBar: View {
    let fraction: Double
    var color: Color = Color(red: 0.10, green: 0.70, blue: 0.45)
    var elapsedFraction: Double? = nil
    /// Missing and masked readings are neutral, never a numeric zero.
    var hasReading: Bool = true
    var height: CGFloat = 4

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.codeCapsWidgetMarkStyle) private var markStyle

    var body: some View {
        GeometryReader { proxy in
            let totalW = proxy.size.width
            let safeFrac = min(1.0, max(0.0, fraction))
            let remW = CGFloat(safeFrac) * totalW
            let usedW = totalW - remW

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                    .frame(height: height)

                if hasReading, fraction.isFinite, totalW > 0 {
                    HStack(spacing: 0) {
                        if usedW > 0 {
                            Rectangle()
                                .fill(markStyle == .brand ? WidgetColors.meterUsed(colorScheme) : Color.primary.opacity(0.38))
                                .frame(width: usedW)
                        }
                        if remW > 0 {
                            Rectangle()
                                .fill(markStyle == .brand ? WidgetColors.meterRemaining(light: color, scheme: colorScheme) : Color.primary.opacity(0.86))
                                .frame(width: remW)
                        }
                    }
                    .clipShape(Capsule())
                    .frame(height: height)
                }

                if hasReading, let elapsed = elapsedFraction, elapsed.isFinite, elapsed >= 0, elapsed <= 1.0, totalW > 0 {
                    let markerX = CGFloat(elapsed) * totalW
                    let markerHeight = max(height + 6, 11)
                    let markerWidth: CGFloat = 2.5

                    // High-contrast halo so the line is unmistakably visible over red and green segments
                    Capsule()
                        .fill(colorScheme == .dark ? Color.black.opacity(0.75) : Color.white.opacity(0.85))
                        .frame(width: markerWidth + 2.0, height: markerHeight + 2.0)
                        .position(x: markerX, y: proxy.size.height / 2)

                    // Prominent pacing marker line crossing the bar
                    Capsule()
                        .fill(colorScheme == .dark ? Color.white : Color.black)
                        .frame(width: markerWidth, height: markerHeight)
                        .position(x: markerX, y: proxy.size.height / 2)
                }
            }
        }
        .frame(height: height)
    }
}

// MARK: - Honest Empty State View

struct WidgetEmptyStateView: View {
    let title: String
    let subtitle: String

    init(title: String = "No Readings Yet", subtitle: String = "Open CodeCaps to see your plans.") {
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "gauge.with.dots.needle.bottom.0percent")
                .font(.system(size: 20))
                .foregroundColor(WidgetColors.teal)
            Text(title)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundColor(.primary)
            Text(subtitle)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Widget Header

/// The app mark at top-left, with an optional trailing note on the right.
///
/// This replaces a teal dot plus the word "CodeCaps".  On the small size that
/// word could not fit next to a countdown and wrapped to "CodeCa", and the
/// countdown it crowded out belonged to whichever plan happened to sort first,
/// so a number on screen had nothing to say which plan it described.
struct WidgetHeaderView: View {
    var markSize: CGFloat = 14
    var trailing: String?
    var showsLogo = true

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            if showsLogo { CodeCapsMarkView(size: markSize) }
            Spacer(minLength: 0)
            if let trailing, !trailing.isEmpty {
                Text(trailing)
                    .font(.system(size: markSize - 2, weight: .regular))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

extension CodeCapsWidgetEntry {
    func headerCaption(default automatic: WidgetHeaderStyle, shown: Int) -> String? {
        let mode = headerStyle == .automatic ? automatic : headerStyle
        switch mode {
        case .updatedTime:
            guard let lastUpdated, lastUpdated <= date, lastUpdated <= Date() else { return nil }
            let time = DateFormatter.localizedString(from: lastUpdated, dateStyle: .none, timeStyle: .short)
            return "Updated \(time)"
        case .trackedCount:
            if shown < platforms.count { return "\(shown) of \(platforms.count) Tracked" }
            return platforms.count == 1 ? "1 Tracked Plan" : "\(platforms.count) Tracked Plans"
        case .automatic, .none:
            return nil
        }
    }
}

private struct OverviewHeader: View {
    let entry: CodeCapsWidgetEntry
    let automatic: WidgetHeaderStyle
    let shown: Int
    let size: CGFloat
    var divider = true

    var body: some View {
        let caption = entry.headerCaption(default: automatic, shown: shown)
        if entry.showsLogo || caption != nil {
            WidgetHeaderView(markSize: size, trailing: caption, showsLogo: entry.showsLogo)
            if divider { Divider().opacity(0.5) }
        }
    }
}

// MARK: - Overview Small View

struct OverviewSmallView: View {
    let entry: CodeCapsWidgetEntry
    var pick: WidgetWindowPick = .mostUrgent

    /// Three plans now that the app name, the plan count and the header
    /// countdown gave their rows back.  The caption line is what made the
    /// third row fit: it costs 9pt and says which window the number is.
    private var displayed: [WidgetPlatformItem] {
        Array(entry.platforms.prefix(3))
    }

    /// The compact detail level in the edit sheet turns the tap-through off,
    /// the same as on the larger widgets.
    @ViewBuilder
    private func smallRow(_ platform: WidgetPlatformItem) -> some View {
        let showsName = !prefersPhoneOverviewRows || entry.showsPlatformNames
        let bar = PlanBarRow(
            platform: platform,
            pick: pick,
            markSize: showsName ? 13 : 15,
            titleFont: 11.5,
            captionFont: 8.5,
            percentFont: 11.5,
            barHeight: 3.5,
            usesMeterLayout: true,
            showsCountdown: false,
            showsCadenceToken: false,
            showsPlatformName: showsName
        )
        if entry.detailLevel == .compact {
            bar
        } else {
            Button(intent: ShowWidgetPlanDetailIntent(planID: platform.id, overviewKey: entry.smallDetailScope)) {
                bar
            }
            .buttonStyle(.plain)
        }
    }

    var body: some View {
        if entry.platforms.isEmpty {
            WidgetEmptyStateView(
                title: "No Readings Yet",
                subtitle: "Open CodeCaps to see your plans."
            )
            .padding(8)
        } else if let selected = entry.selectedSmallDetail, entry.detailLevel != .compact {
            // Tapped row: the plan's own windows (5h, 7d) with the time
            // remaining beside each bar (owner 2026-11-09).
            WidgetPlanDetailView(platform: selected, entry: entry, windows: selected.planDetailWindows, compactLabels: true, clearScope: entry.smallDetailScope)
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
        } else {
            // No duration labels or countdowns on the rows; one tap reveals
            // the 5h/7d windows with the time remaining (owner 2026-11-09).
            VStack(alignment: .leading, spacing: 7) {
                OverviewHeader(entry: entry, automatic: .none, shown: displayed.count, size: 13, divider: false)

                Spacer(minLength: 0)

                VStack(spacing: 6) {
                    ForEach(displayed) { platform in
                        smallRow(platform)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
        }
    }
}

// MARK: - Overview Medium View

struct OverviewMediumView: View {
    static func automaticHeader(usesPhoneRows: Bool) -> WidgetHeaderStyle {
        usesPhoneRows ? .none : .trackedCount
    }

    let entry: CodeCapsWidgetEntry
    var pick: WidgetWindowPick = .mostUrgent
    var columns: Int = 1
    var quotasPerProvider: WidgetQuotasPerProvider = .twoIfAvailable
    var usesPhoneRows: Bool = prefersPhoneOverviewRows

    /// A row is now three lines tall (title, bar, caption), so one plan per row
    /// gets fewer rows than two per row does.  Both counts stay inside the
    /// medium widget's height with room to spare.
    private var compactMac: Bool { !usesPhoneRows && entry.macLayout == .compact }
    private var effectiveColumns: Int { compactMac ? 1 : columns }
    private var cap: Int { compactMac ? 4 : (effectiveColumns >= 2 ? 4 : 3) }

    private var displayed: [WidgetPlatformItem] {
        Array(entry.platforms.prefix(cap))
    }

    var body: some View {
        if entry.platforms.isEmpty {
            WidgetEmptyStateView(
                title: "No Readings Yet",
                subtitle: "Open CodeCaps to see your plans."
            )
            .padding(14)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                OverviewHeader(entry: entry, automatic: Self.automaticHeader(usesPhoneRows: usesPhoneRows), shown: displayed.count, size: 15)

                PlanGrid(
                    platforms: displayed,
                    columns: effectiveColumns,
                    pick: pick,
                    quotasPerProvider: quotasPerProvider,
                    markSize: 15,
                    titleFont: 12,
                    captionFont: 9,
                    percentFont: 12,
                    barHeight: 4,
                    spacing: 7,
                    horizontalSpacing: 12,
                    usesPhoneRows: usesPhoneRows,
                    showsPlatformNames: !usesPhoneRows || entry.showsPlatformNames,
                    usesMacOverview: !usesPhoneRows,
                    compactMac: compactMac,
                    now: entry.date
                )

                Spacer(minLength: 0)
            }
            .padding(14)
        }
    }
}

// MARK: - Overview Large View

struct OverviewLargeView: View {
    let entry: CodeCapsWidgetEntry
    var pick: WidgetWindowPick = .mostUrgent
    var columns: Int = 1
    var quotasPerProvider: WidgetQuotasPerProvider = .twoIfAvailable
    var usesPhoneRows: Bool = prefersPhoneOverviewRows

    /// Seven rows one per row, twelve two per row.  The header dropped the app
    /// name for the mark, which is what paid for the extra row.
    private var compactMac: Bool { !usesPhoneRows && entry.macLayout == .compact }
    private var effectiveColumns: Int { compactMac ? 1 : columns }
    private var cap: Int { compactMac ? 9 : (effectiveColumns >= 2 ? 12 : 6) }

    private var displayed: [WidgetPlatformItem] {
        Array(entry.platforms.prefix(cap))
    }

    var body: some View {
        if entry.platforms.isEmpty {
            WidgetEmptyStateView(
                title: "No Readings Yet",
                subtitle: "Open CodeCaps on your Mac or iPhone to see your plans."
            )
            .padding(14)
        } else if usesPhoneRows, let selected = entry.selectedDetail, entry.detailLevel != .compact {
            WidgetPlanDetailView(platform: selected, entry: entry)
                .padding(14)
        } else {
            VStack(alignment: .leading, spacing: 7) {
                OverviewHeader(entry: entry, automatic: OverviewMediumView.automaticHeader(usesPhoneRows: usesPhoneRows), shown: displayed.count, size: 16)

                PlanGrid(
                    platforms: displayed,
                    columns: effectiveColumns,
                    pick: pick,
                    quotasPerProvider: quotasPerProvider,
                    markSize: 16,
                    titleFont: 12.5,
                    captionFont: 9.5,
                    percentFont: 12.5,
                    barHeight: 4,
                    spacing: 6,
                    horizontalSpacing: 14,
                    detailScope: !usesPhoneRows || entry.detailLevel == .compact ? nil : entry.detailScope,
                    usesPhoneRows: usesPhoneRows,
                    showsPlatformNames: !usesPhoneRows || entry.showsPlatformNames,
                    usesMacOverview: !usesPhoneRows,
                    compactMac: compactMac,
                    now: entry.date
                )

                Spacer(minLength: 0)
            }
            .padding(14)
        }
    }
}

// MARK: - Single Provider Focus View

struct ProviderFocusView: View {
    let entry: CodeCapsWidgetEntry
    @Environment(\.widgetFamily) var family

    /// The configured plan when one is set, otherwise the plan nearest its cap.
    private var platform: WidgetPlatformItem? {
        entry.platforms.first ?? entry.primaryPlatform
    }

    private var pick: WidgetWindowPick { entry.windowPick }

    /// The window the gauge and caption describe, so the number on screen and
    /// the caption under it always name the same window.
    private var shownWindow: WidgetWindowItem? {
        platform?.controllingWindow(pick)
    }

    private var shownPercent: Double? {
        shownWindow?.remainingPercent ?? platform?.remainingPercent
    }

    private var shownMasked: Bool {
        shownWindow?.isMasked ?? platform?.isMasked ?? false
    }

    private var fraction: Double {
        guard let pct = shownPercent, !shownMasked else { return 0.0 }
        return max(0.0, min(1.0, pct / 100.0))
    }

    private var statusColor: Color {
        entry.markStyle == .brand ? WidgetPresentation.statusColor(percent: shownPercent, isMasked: shownMasked) : .primary
    }

    private var captionToken: String {
        if let window = shownWindow { return window.cadenceToken }
        guard let platform else { return "" }
        return WidgetPresentation.shortCadence(cadence: platform.subtitle, label: platform.title)
    }

    private var captionReset: String {
        if let window = shownWindow { return window.resetCaption() }
        return platform?.resetCaption() ?? ""
    }

    /// The bare countdown for the narrow fallback of a caption row.  Captions
    /// are built here without a qualifier,  so this is also where the compact
    /// form is named:  a reset line without its compact partner would leave
    /// the row's ViewThatFits with nothing to fall back to.
    private var captionCountdown: String {
        if let window = shownWindow { return window.countdown() }
        return platform?.countdown() ?? ""
    }

    var body: some View {
        if let platform {
            switch family {
            case .systemMedium:
                mediumFocusView(for: platform)
            default:
                smallFocusView(for: platform)
            }
        } else {
            WidgetEmptyStateView(
                title: "No Reading Yet",
                subtitle: "Open CodeCaps to see your plans."
            )
            .padding(10)
        }
    }

    private func smallFocusView(for platform: WidgetPlatformItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                CodeCapsMarkView(size: 12)
                ProviderMarkView(providerKey: platform.providerKey, itemId: platform.id, size: 13)
                Text(platform.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }

            Spacer(minLength: 0)

            // Owner 2026-10-11: a plan at its cap keeps its ring's words and
            // drops the ring.  A ring reads as a quantity, and "100%" beside a
            // plan nobody can use is the most misleading quantity there is.
            if let atCap = platform.atCapWindow() {
                VStack(spacing: 2) {
                    atCapGauge(window: atCap)
                        .frame(width: 70, height: platform.weeklyBesideCap(atCap) == nil ? 70 : 48)
                    if let weekly = platform.weeklyBesideCap(atCap) {
                        WidgetMeterRow(window: weekly, captionFont: 8, percentFont: 10, barHeight: 4)
                    }
                }
            } else {
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.12), lineWidth: 9)
                    Circle()
                        .trim(from: 0, to: CGFloat(fraction))
                        .stroke(
                            statusColor,
                            style: StrokeStyle(lineWidth: 9, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))

                    Text(WidgetPresentation.displayPercent(percent: shownPercent, isMasked: shownMasked))
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundColor(.primary)
                }
                .saturation((shownWindow?.isStale(now: entry.date) ?? false) ? 0.25 : 1)
                .opacity((shownWindow?.isStale(now: entry.date) ?? false) ? 0.78 : 1)
                .frame(width: 70, height: 70)
            }

            Spacer(minLength: 0)

            if let window = shownWindow {
                Text(WidgetPresentation.smallWidgetCaption(window: window))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
            } else {
                WindowCaptionRow(
                    caption: .withoutQualifier(token: captionToken, resetCaption: captionReset, compactResetCaption: captionCountdown),
                    font: 9
                )
            }
        }
        .padding(12)
    }

    /// The capped gauge: the same slot and the same words a percentage gets,
    /// with the cap named instead.  Sized in the ring's type so a 100% plan
    /// and a capped plan occupy the same space in the widget.
    private func atCapGauge(window: WidgetWindowItem) -> some View {
        VStack(spacing: 1) {
            Text(PlanAtCapRow.label)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundColor(WidgetPresentation.statusColor(percent: 0, isMasked: false))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text("Quota Spent")
                .font(.system(size: 8, weight: .medium))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("At cap. \(window.resetCaption())")
    }

    private func mediumFocusView(for platform: WidgetPlatformItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            OverviewHeader(entry: entry, automatic: .none, shown: 1, size: 15, divider: false)

            HStack(alignment: .top, spacing: 14) {
                // Left: Gauge, or the cap in the gauge's own slot.
                VStack(spacing: 6) {
                    if let atCap = platform.atCapWindow() {
                        atCapGauge(window: atCap)
                            .frame(width: 80, height: 80)
                    } else {
                    ZStack {
                        Circle()
                            .stroke(Color.primary.opacity(0.12), lineWidth: 10)
                        Circle()
                            .trim(from: 0, to: CGFloat(fraction))
                            .stroke(
                                statusColor,
                                style: StrokeStyle(lineWidth: 10, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))

                        VStack(spacing: 1) {
                            ProviderMarkView(providerKey: platform.providerKey, itemId: platform.id, size: 20)
                            Text(WidgetPresentation.displayPercent(percent: shownPercent, isMasked: shownMasked))
                                .font(.system(size: 16, weight: .bold, design: .rounded))
                        }
                    }
                    .frame(width: 80, height: 80)
                    }

                    Text(platform.title)
                        .font(.system(size: 12, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(width: 96)

                // Right: every window the plan reports, each with its own
                // caption.  The old header repeated a single subtitle here,
                // which for Cursor read "Monthly fast requests" — a phrase
                // that came from preview data and described nothing the owner
                // could act on.
                VStack(alignment: .leading, spacing: 7) {
                    let atCap = platform.atCapWindow()
                    let windowsToShow: [WidgetWindowItem] = {
                        if entry.quotasPerProvider == .oneQuota, let controlling = platform.controllingWindow(pick) {
                            return [controlling]
                        }
                        return platform.primaryWindows
                    }()

                    if let atCap, platform.usableMuseExtra == nil {
                        // The plan's own windows still get listed, but with the
                        // cap named once instead of a bar each: the 5-hour
                        // window's 100% is exactly the number that reads as
                        // "fine" on a plan nobody can use.
                        PlanAtCapRow(
                            platform: platform,
                            window: atCap,
                            showMark: false,
                            markSize: 12,
                            titleFont: 11,
                            captionFont: 9,
                            percentFont: 11
                        )
                    } else if windowsToShow.isEmpty {
                        WindowCaptionRow(
                            caption: .withoutQualifier(token: captionToken, resetCaption: captionReset, compactResetCaption: captionCountdown),
                            font: 9.5
                        )
                    } else {
                        ForEach(windowsToShow) { win in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(win.label)
                                        .font(.system(size: 11, weight: .medium))
                                        .lineLimit(1)
                                    Spacer(minLength: 2)
                                    Text(win.displayPercent)
                                        .font(.system(size: 11, weight: .bold, design: .rounded))
                                        .foregroundColor(win.statusColor)
                                }
                                MiniProgressBar(
                                    fraction: max(0.0, min(1.0, (win.remainingPercent ?? 0.0) / 100.0)),
                                    color: WidgetPresentation.quotaBarRemainingColor,
                                    elapsedFraction: win.elapsedFraction(),
                                    hasReading: !win.isMasked && win.remainingPercent?.isFinite == true,
                                    height: 3.5
                                )
                                WindowCaptionRow(
                                    caption: win.caption,
                                    font: 9
                                )
                            }
                        }
                    }

                    Spacer(minLength: 0)
                }
            }
        }
        .padding(14)
    }
}

// MARK: - Lock Screen & Accessory Views

struct AccessoryView: View {
    let entry: CodeCapsWidgetEntry
    @Environment(\.widgetFamily) var family

    private var platform: WidgetPlatformItem? {
        entry.platforms.first ?? entry.primaryPlatform
    }

    var body: some View {
        if let platform {
            // Owner 2026-10-11: the Lock Screen has room for words and no room
            // for nuance, so a capped plan says "At Cap" and counts down rather
            // than showing a percentage for a plan nobody can use.
            if let atCap = platform.atCapWindow() {
                switch family {
                case .accessoryCircular:
                    ZStack {
                        AccessoryWidgetBackground()
                        VStack(spacing: 0) {
                            Text("At")
                                .font(.system(size: 9, weight: .semibold))
                            Text("Cap")
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                        }
                    }
                    .accessibilityLabel("\(platform.title): at cap")

                case .accessoryRectangular:
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            CodeCapsMarkView(size: 10)
                            Text(platform.title)
                                .font(.system(size: 12, weight: .bold))
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text(PlanAtCapRow.label)
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                        }
                        WindowCaptionRow(
                            caption: atCap.caption,
                            font: 9
                        )
                        if let weekly = platform.weeklyBesideCap(atCap) {
                            WidgetMeterRow(window: weekly, captionFont: 8, percentFont: 10, barHeight: 4,
                                           showsCountdown: false)
                        }
                    }

                case .accessoryInline:
                    let cd = atCap.countdown()
                    Text("\(platform.title): At Cap\(cd.isEmpty ? "" : " \(cd)")")

                default:
                    Text("CodeCaps")
                }
            } else {
                switch family {
                case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    Gauge(value: platform.progressFraction, in: 0...1) {
                        Text(platform.title.prefix(2).uppercased())
                    } currentValueLabel: {
                        Text(platform.displayPercent.replacingOccurrences(of: "%", with: ""))
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                    }
                    .gaugeStyle(.accessoryCircularCapacity)
                }

            case .accessoryRectangular:
                if entry.quotasPerProvider == .twoIfAvailable, let pair = platform.dualWindows() {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            CodeCapsMarkView(size: 10)
                            Text(platform.title)
                                .font(.system(size: 11, weight: .bold))
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text("\(pair.window1.displayPercent) · \(pair.window2.displayPercent)")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                        }
                        HStack(spacing: 4) {
                            MiniProgressBar(
                                fraction: max(0.0, min(1.0, (pair.window1.remainingPercent ?? 0.0) / 100.0)),
                                color: WidgetPresentation.quotaBarRemainingColor,
                                elapsedFraction: pair.window1.elapsedFraction(),
                                hasReading: !pair.window1.isMasked && pair.window1.remainingPercent?.isFinite == true,
                                height: 3.5
                            )
                            MiniProgressBar(
                                fraction: max(0.0, min(1.0, (pair.window2.remainingPercent ?? 0.0) / 100.0)),
                                color: WidgetPresentation.quotaBarRemainingColor,
                                elapsedFraction: pair.window2.elapsedFraction(),
                                hasReading: !pair.window2.isMasked && pair.window2.remainingPercent?.isFinite == true,
                                height: 3.5
                            )
                        }
                        HStack(spacing: 4) {
                            WindowCaptionRow(
                                caption: pair.window1.caption,
                                font: 8.5
                            )
                            .frame(maxWidth: .infinity)
                            WindowCaptionRow(
                                caption: pair.window2.caption,
                                font: 8.5
                            )
                            .frame(maxWidth: .infinity)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            CodeCapsMarkView(size: 10)
                            Text(platform.title)
                                .font(.system(size: 12, weight: .bold))
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text(platform.displayPercent)
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                        }
                        MiniProgressBar(
                            fraction: platform.progressFraction,
                            color: WidgetPresentation.quotaBarRemainingColor,
                            elapsedFraction: platform.elapsedFraction,
                            hasReading: !platform.isMasked && platform.remainingPercent?.isFinite == true,
                            height: 4
                        )
                        let cadence = WidgetPresentation.shortCadence(cadence: platform.subtitle, label: platform.title)
                        WindowCaptionRow(
                            caption: platform.controllingWindow(entry.windowPick)?.caption
                                ?? .withoutQualifier(
                                    token: cadence,
                                    resetCaption: platform.resetCaption(),
                                    compactResetCaption: platform.countdown()
                                ),
                            font: 9
                        )
                    }
                }

            case .accessoryInline:
                let pct = platform.displayPercent
                let cd = platform.countdown()
                Text("\(platform.title): \(pct)\(cd.isEmpty ? "" : " " + cd)")

            default:
                Text("CodeCaps")
                }
            }
        } else {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "gauge.with.dots.needle.bottom.0percent")
                        .font(.system(size: 14))
                }
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 2) {
                    Text("CodeCaps")
                        .font(.system(size: 12, weight: .bold))
                    Text("No readings yet")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
            case .accessoryInline:
                Text("Open CodeCaps")
            default:
                Text("CodeCaps")
            }
        }
    }
}

/// Cached plan content in the large widget. No app launch or provider request
/// is needed to enter or leave this view. WidgetKit reloads after the intent.
struct WidgetPlanDetailView: View {
    let platform: WidgetPlatformItem
    let entry: CodeCapsWidgetEntry
    /// Defaults to the sub-model breakdown; the small widget passes the
    /// plan's own windows so its tap-through shows the 5h/7d countdowns.
    var windows: [WidgetWindowItem]? = nil
    /// Small width swaps the long window names for the compact tokens (5h, 7d)
    /// so the label never truncates (owner 2026-11-09).
    var compactLabels: Bool = false
    /// The small widget's selection lives under its own scope; Back clears it.
    var clearScope: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: compactLabels ? 8 : 10) {
            if compactLabels {
                // Small width: one header row keeps three window rows inside
                // the 141pt frame.
                HStack(spacing: 6) {
                    Button(intent: ShowWidgetPlanDetailIntent(planID: "", overviewKey: clearScope ?? entry.detailScope)) {
                        Image(systemName: "chevron.left")
                    }.buttonStyle(.plain).font(.caption)
                    Text(platform.title).font(.headline)
                    Spacer(minLength: 0)
                }
            } else {
                HStack {
                    Button(intent: ShowWidgetPlanDetailIntent(planID: "", overviewKey: entry.detailScope)) {
                        Label("All Plans", systemImage: "chevron.left")
                    }.buttonStyle(.plain).font(.caption)
                    Spacer()
                }
                Text(platform.title).font(.headline)
            }
            ForEach(windows ?? platform.detailWindows) { window in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(compactLabels && !window.cadenceToken.isEmpty ? window.cadenceToken : window.label).font(.caption.bold())
                        Text(window.displayPercent).font(.subheadline.bold()).foregroundStyle(window.statusColor)
                        Text(window.countdown().isEmpty ? "—" : window.countdown())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    MiniProgressBar(fraction: (window.remainingPercent ?? 0) / 100,
                        color: WidgetPresentation.quotaBarRemainingColor, elapsedFraction: window.elapsedFraction(),
                        hasReading: !window.isMasked && window.remainingPercent?.isFinite == true, height: 5)
                    if let cue = QuotaStalenessRule.cue(observedAt: window.freshnessObservation(now: entry.date),
                                                       resetAt: window.resetAt,
                                                       now: entry.date,
                                                       isAtCap: window.isExhausted) {
                        Text(cue).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }
}

