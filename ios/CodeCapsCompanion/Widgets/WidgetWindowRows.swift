import SwiftUI
import WidgetKit
import AppIntents

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - CodeCaps Mark

/// The app mark, drawn top-left on every widget.
///
/// The owner asked for the black-on-transparent CC mark to replace the bullet
/// plus the word "CodeCaps".  The asset is a template image, so it renders as
/// black in Light and white in Dark without a second copy.
///
/// The word "CodeCaps" used to sit in this corner at 11pt bold, which wrapped
/// to "CodeCa" on the small size: there was only room for five glyphs once the
/// countdown was on the same line.  The mark has no text, so it cannot wrap.
///
/// If the asset is not in the bundle the view renders nothing rather than a
/// reserved gap, so a missing mark never indents the content below it.
struct CodeCapsMarkView: View {
    var size: CGFloat = 14
    @Environment(\.codeCapsWidgetShowsLogo) private var showsLogo

    private static let assetName = "codecaps-mark"

    var body: some View {
        Group {
            if showsLogo, let image = bundledImage() {
                image
                    .renderingMode(.template)
                    .resizable()
                    .foregroundStyle(.primary)
                    .scaledToFit()
                    .frame(width: size, height: size)
            }
        }
    }

    private func bundledImage() -> Image? {
        #if canImport(UIKit)
        if let img = UIImage(named: CodeCapsMarkView.assetName) {
            return Image(uiImage: img)
        }
        #elseif canImport(AppKit)
        if let img = NSImage(named: NSImage.Name(CodeCapsMarkView.assetName)) {
            return Image(nsImage: img)
        }
        #endif
        return nil
    }
}

// MARK: - Window Caption Row

/// The line under a quota bar: the cadence token on the left, the reset
/// countdown on the right.
///
/// This is the row that makes a window identifiable.  A bar on its own says
/// "74%"; a bar with `5h` beside it says "74% of the 5-hour window, resetting in
/// 3h 12m".  Both halves are optional — a window with no reset shows the token
/// alone, and one with an unknown cadence shows the reset alone.
struct WindowCaptionRow: View {
    /// What the caption says.
    ///
    /// It is a value and not three arguments,  because the qualifier used to be an
    /// argument with a default:  a surface that rendered a window's caption could
    /// leave it out,  and the omission showed up only in a review.  A caption now
    /// carries its qualifier,  and one built from a window carries that window's.
    let caption: QuotaWindowCaption
    var font: CGFloat = 9

    var body: some View {
        HStack(spacing: 4) {
            if !caption.token.isEmpty || !caption.qualifier.isEmpty {
                HStack(spacing: 3) {
                    if !caption.token.isEmpty {
                        Text(caption.token)
                            .font(.system(size: font, weight: .semibold, design: .rounded))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    if !caption.qualifier.isEmpty {
                        Text(caption.qualifier)
                            .font(.system(size: font, weight: .medium))
                            .foregroundColor(.secondary.opacity(0.8))
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
            Spacer(minLength: 0)
            if !caption.resetCaption.isEmpty {
                // A narrow row keeps the countdown and drops the words:
                // "Resets in 24d 15h" truncating to "Resets in..." loses the
                // only part the owner can act on, so the bare countdown is the
                // fallback form.
                ViewThatFits(in: .horizontal) {
                    Text(caption.resetCaption)
                    if !caption.compactResetCaption.isEmpty {
                        Text(caption.compactResetCaption)
                    }
                }
                .font(.system(size: font, weight: .medium, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .truncationMode(.tail)
            }
        }
    }
}

// MARK: - Single Bar For A Plan

/// What a plan at its cap shows instead of a bar.
///
/// Owner 2026-10-11: the same plan could show "100%" on its 5-hour window
/// while its weekly allowance was spent, which reads as healthy on a plan that
/// cannot be used.  So a capped row draws no bar and no percentage: it names
/// the cap and counts down to the reset that lifts it.
///
/// The cadence token and the reset caption keep their usual places, so the
/// caption line still says *which* window ran out and when it returns.
struct PlanAtCapRow: View {
    let platform: WidgetPlatformItem
    let window: WidgetWindowItem
    var showMark: Bool = true
    var markSize: CGFloat = 14
    var titleFont: CGFloat = 12
    var captionFont: CGFloat = 9
    var percentFont: CGFloat = 12
    var showsPlatformName = true

    private var captionToken: String {
        window.cadenceToken.isEmpty ? window.label : window.cadenceToken
    }

    /// The words, in Title Case like every other owner-facing string here.
    static let label = "At Cap"

    var body: some View {
        if let weekly = platform.weeklyBesideCap(window) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if showMark {
                        ProviderMarkView(providerKey: platform.providerKey, itemId: platform.id, size: markSize)
                    }
                    if showsPlatformName {
                        Text(platform.title).font(.system(size: titleFont, weight: .semibold)).lineLimit(1)
                    }
                    Text(WidgetPresentation.capCountdownText(window: window, now: Date()))
                        .font(.system(size: captionFont, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                WidgetMeterRow(window: weekly, captionFont: captionFont, percentFont: percentFont, barHeight: 4)
            }
            .accessibilityElement(children: .combine)
        } else if !showsPlatformName {
            HStack(spacing: 5) {
                ProviderMarkView(providerKey: platform.providerKey, itemId: platform.id, size: markSize)
                Text(WidgetPresentation.capCountdownText(window: window, now: Date()))
                    .font(.system(size: captionFont, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(platform.title): at cap. \(window.resetCaption())")
        } else {
        #if os(macOS)
        HStack(spacing: 5) {
            if showMark {
                ProviderMarkView(providerKey: platform.providerKey, itemId: platform.id, size: markSize)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(platform.title).font(.system(size: titleFont, weight: .semibold)).lineLimit(1)
                Text(WidgetPresentation.capCountdownText(window: window, now: Date()))
                    .font(.system(size: captionFont, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        #else
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                if showMark {
                    ProviderMarkView(
                        providerKey: platform.providerKey,
                        itemId: platform.id,
                        size: markSize
                    )
                }
                Text(platform.title)
                    .font(.system(size: titleFont, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(Self.label)
                    .font(.system(size: percentFont, weight: .bold, design: .rounded))
                    .foregroundColor(WidgetPresentation.statusColor(percent: 0, isMasked: false))
                    // No wrap:  without a line limit the label wrapped one
                    // letter per line when a long title squeezed the row
                    // (QA focus-small pixel 2026-11-06).  The title, which
                    // already truncates, yields instead.
                    .lineLimit(1)
                    .fixedSize()
            }

            WindowCaptionRow(
                caption: window.caption,
                font: captionFont
            )
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(platform.title): at cap. \(window.resetCaption())")
        #endif
        }
    }
}

/// One meter in the Mac grammar: cadence token, flexible bar, and the
/// percent and reset countdown trailing on the right — the same order the
/// menu-bar dropdown and the PiP rows draw.  The metrics used to sit on a
/// text line above a full-width bar, so the number was nowhere near the bar
/// it belonged to (CC-213, owner 2026-11-07).
struct WidgetMeterRow: View {
    let window: WidgetWindowItem?
    var fallbackPercent: Double? = nil
    var fallbackCountdown: String = ""
    var isMasked: Bool = false
    let captionFont: CGFloat
    let percentFont: CGFloat
    let barHeight: CGFloat
    var percentSlotWidth: CGFloat = 30
    var countdownSlotWidth: CGFloat = 36
    /// The small widget hides the days-and-hours countdown until the row is
    /// tapped (owner 2026-11-09); every other surface keeps it on the row.
    var showsCountdown: Bool = true
    /// The small widget also hides the duration token (5h, 7d); it names the
    /// windows in the tapped detail instead (owner 2026-11-09).
    var showsCadenceToken: Bool = true
    var alignMacColumns = false
    var timestamp = Date()

    private var percent: Double? { window?.remainingPercent ?? fallbackPercent }

    private var statusColor: Color {
        window?.statusColor ?? WidgetPresentation.statusColor(percent: percent, isMasked: isMasked)
    }

    private var fraction: Double {
        guard let pct = percent, !(window?.isMasked ?? isMasked) else { return 0.0 }
        return max(0.0, min(1.0, pct / 100.0))
    }

    private var countdown: String {
        if window?.isExtraAllowance == true {
            return alignMacColumns && window?.isFresh(now: timestamp) == false ? "stale" : "extra"
        }
        if alignMacColumns && !isFresh { return "stale" }
        let text = window?.countdown(now: timestamp) ?? fallbackCountdown
        return alignMacColumns ? text.replacingOccurrences(of: " ", with: "\u{202F}") : text
    }

    private var isFresh: Bool { !alignMacColumns || window?.isFresh(now: timestamp) != false }
    @Environment(\.codeCapsWidgetMarkStyle) private var markStyle

    var body: some View {
        HStack(spacing: 5) {
            if showsCadenceToken {
                Text(window?.isExtraAllowance == true ? "+" : (window?.cadenceToken ?? ""))
                    .font(.system(size: captionFont, weight: .semibold))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .frame(width: alignMacColumns ? 20 : nil, alignment: .leading)
                    .minimumScaleFactor(0.8)
            }
            if window?.isCountOnly != true {
                MiniProgressBar(
                    fraction: fraction,
                    color: WidgetPresentation.quotaBarRemainingColor,
                    elapsedFraction: window?.elapsedFraction(now: timestamp),
                    hasReading: isFresh && !(window?.isMasked ?? isMasked) && percent?.isFinite == true,
                    height: barHeight
                )
                .frame(maxWidth: .infinity)
            } else {
                Color.clear.frame(height: barHeight)
            }
            Text(window?.displayPercent ?? WidgetPresentation.displayPercent(percent: percent, isMasked: isMasked))
                .font(.system(size: percentFont, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundColor(isFresh ? (markStyle == .brand ? statusColor : .primary) : .secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: alignMacColumns ? percentSlotWidth : nil, alignment: .trailing)
                .frame(minWidth: alignMacColumns ? nil : percentSlotWidth, alignment: .trailing)
            if showsCountdown {
                Text(countdown)
                    .font(.system(size: max(6, captionFont - 0.5), weight: .medium,
                                  design: alignMacColumns ? .default : .monospaced).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: alignMacColumns ? countdownSlotWidth : nil, alignment: .leading)
                    .frame(minWidth: alignMacColumns || countdown.isEmpty ? nil : countdownSlotWidth, alignment: .trailing)
            }
        }
    }
}

/// One quota bar for a plan, with the caption row that names it.
///
/// When `platform.windows` holds two entries and the row is only wide enough
/// for one bar, the bar shown is `platform.controllingWindow(pick)` — most
/// urgent by default, and the owner can change that in the widget's edit
/// sheet.  A plan with one window always shows that window.
struct PlanBarRow: View {
    let platform: WidgetPlatformItem
    var pick: WidgetWindowPick = .mostUrgent
    var quotasPerProvider: WidgetQuotasPerProvider = .oneQuota
    var showMark: Bool = true
    var markSize: CGFloat = 14
    var titleFont: CGFloat = 12
    var captionFont: CGFloat = 9
    var percentFont: CGFloat = 12
    var barHeight: CGFloat = 3.5
    /// The Mac meter grammar (token, bar, percent, countdown on one line).
    /// The small widget opted into the meter grammar too (owner 2026-11-08):
    /// rendered at the smallest system-small width (141pt) with long labels,
    /// three-digit percents and long countdowns, nothing truncates.
    var usesMeterLayout: Bool = true
    /// Forwarded to WidgetMeterRow; the small widget sets both false.
    var showsCountdown: Bool = true
    var showsCadenceToken: Bool = true
    var showsPlatformName = true

    /// The bar's own source, so the caption names the window it came from
    /// rather than the plan's aggregate.
    private var shown: (percent: Double?, window: WidgetWindowItem?) {
        if let picked = platform.controllingWindow(pick) {
            return (picked.remainingPercent, picked)
        }
        return (platform.remainingPercent, nil)
    }

    private var percent: Double? { shown.percent }

    private var captionToken: String {
        if let window = shown.window { return window.cadenceToken }
        return WidgetPresentation.shortCadence(cadence: platform.subtitle, label: platform.title)
    }

    private var captionReset: String {
        if let window = shown.window { return window.resetCaption() }
        return platform.resetCaption()
    }

    private var statusColor: Color {
        shown.window?.statusColor ?? WidgetPresentation.statusColor(percent: percent, isMasked: platform.isMasked)
    }

    private var fraction: Double {
        guard let pct = percent else { return 0.0 }
        return max(0.0, min(1.0, pct / 100.0))
    }

    var body: some View {
        if let atCap = platform.atCapWindow(), platform.usableMuseExtra == nil {
            // Owner 2026-10-11: a plan at its cap showed a bar labelled 100%
            // beside a plan that could not be used.  The words go where the bar
            // was, and the bar does not get drawn at all.
            PlanAtCapRow(
                platform: platform,
                window: atCap,
                showMark: showMark,
                markSize: markSize,
                titleFont: titleFont,
                captionFont: captionFont,
                percentFont: percentFont,
                showsPlatformName: showsPlatformName
            )
        } else if quotasPerProvider == .twoIfAvailable, let pair = platform.dualWindows() {
            PlanDualBarRow(
                platform: platform,
                window1: pair.window1,
                window2: pair.window2,
                showMark: showMark,
                markSize: markSize,
                titleFont: titleFont,
                captionFont: captionFont,
                percentFont: percentFont,
                barHeight: barHeight
            )
        } else if usesMeterLayout && !showsPlatformName {
            HStack(spacing: 5) {
                ProviderMarkView(providerKey: platform.providerKey, itemId: platform.id, size: markSize)
                WidgetMeterRow(
                    window: shown.window, fallbackPercent: percent,
                    fallbackCountdown: platform.countdown(), isMasked: platform.isMasked,
                    captionFont: captionFont, percentFont: percentFont, barHeight: barHeight + 1,
                    showsCountdown: showsCountdown, showsCadenceToken: showsCadenceToken
                )
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(platform.title): \(captionToken) \(shown.window?.displayPercent ?? WidgetPresentation.displayPercent(percent: percent, isMasked: platform.isMasked)), resets in \(captionReset)")
        } else if usesMeterLayout {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if showMark {
                        ProviderMarkView(
                            providerKey: platform.providerKey,
                            itemId: platform.id,
                            size: markSize
                        )
                    }
                    Text(platform.title)
                        .font(.system(size: titleFont, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                WidgetMeterRow(
                    window: shown.window,
                    fallbackPercent: percent,
                    fallbackCountdown: platform.countdown(),
                    isMasked: platform.isMasked,
                    captionFont: captionFont,
                    percentFont: percentFont,
                    barHeight: barHeight,
                    showsCountdown: showsCountdown,
                    showsCadenceToken: showsCadenceToken
                )
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(platform.title): \(captionToken) \(shown.window?.displayPercent ?? WidgetPresentation.displayPercent(percent: percent, isMasked: platform.isMasked)), resets in \(captionReset)")
        } else {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if showMark {
                        ProviderMarkView(
                            providerKey: platform.providerKey,
                            itemId: platform.id,
                            size: markSize
                        )
                    }
                    Text(platform.title)
                        .font(.system(size: titleFont, weight: .semibold))
                        .lineLimit(1)
                }
                HStack(spacing: 8) {
                    Text(captionToken).font(.system(size: captionFont, weight: .semibold))
                    Text(shown.window?.displayPercent ?? WidgetPresentation.displayPercent(percent: percent, isMasked: platform.isMasked))
                        .font(.system(size: percentFont, weight: .bold, design: .rounded))
                        .foregroundColor(statusColor)
                    Text({ let countdown = shown.window?.countdown() ?? platform.countdown(); return countdown.isEmpty ? "—" : countdown }())
                        .font(.system(size: captionFont - 0.5)).foregroundStyle(.secondary)
                }.lineLimit(1).minimumScaleFactor(0.8)

                if shown.window?.isCountOnly != true {
                MiniProgressBar(
                    fraction: fraction,
                    color: WidgetPresentation.quotaBarRemainingColor,
                    elapsedFraction: shown.window?.elapsedFraction(),
                    hasReading: !(shown.window?.isMasked ?? platform.isMasked) && percent?.isFinite == true,
                    height: barHeight
                )
                }

            }
        }
    }
}

// MARK: - Dual Quota Bars For A Plan

/// Two quota bars side by side for a plan that reports multiple windows,
/// giving each window its own bar, percent, and reset caption in the row.
struct PlanDualBarRow: View {
    let platform: WidgetPlatformItem
    let window1: WidgetWindowItem
    let window2: WidgetWindowItem
    var showMark: Bool = true
    var markSize: CGFloat = 14
    var titleFont: CGFloat = 12
    var captionFont: CGFloat = 9
    var percentFont: CGFloat = 12
    var barHeight: CGFloat = 3.5
    var columnSpacing: CGFloat = 10

    private var fraction1: Double {
        guard let pct = window1.remainingPercent, !window1.isMasked else { return 0.0 }
        return max(0.0, min(1.0, pct / 100.0))
    }

    private var fraction2: Double {
        guard let pct = window2.remainingPercent, !window2.isMasked else { return 0.0 }
        return max(0.0, min(1.0, pct / 100.0))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                if showMark {
                    ProviderMarkView(providerKey: platform.providerKey, itemId: platform.id, size: markSize)
                }
                Text(platform.title).font(.system(size: titleFont, weight: .semibold)).lineLimit(1)
            }
            HStack(spacing: columnSpacing) {
                allowance(window1, fraction: fraction1)
                allowance(window2, fraction: fraction2)
            }
        }
    }

    private func allowance(_ window: WidgetWindowItem, fraction: Double) -> some View {
        WidgetMeterRow(
            window: window,
            isMasked: window.isMasked,
            captionFont: captionFont,
            percentFont: percentFont,
            barHeight: barHeight,
            percentSlotWidth: 28,
            countdownSlotWidth: 32
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - iPhone Overview

/// The phone app's row grammar on Home Screen: identity at leading, one or
/// two quotas alongside, a percentage pill, and the reset below its bar.
struct PhoneWidgetPlanRow: View {
    let platform: WidgetPlatformItem
    let pick: WidgetWindowPick
    let quotasPerProvider: WidgetQuotasPerProvider
    let detailScope: String?
    let now: Date
    var showsPlatformName = true

    private var title: String {
        switch platform.providerKey {
        case "github-copilot": return "Copilot"
        case "alibaba-token-plan": return "Alibaba"
        default: return platform.title
        }
    }

    private var subtitle: String? {
        if platform.providerKey == "alibaba-token-plan" { return "Token Plan" }
        if platform.providerKey == "google-antigravity", !platform.subtitle.isEmpty { return platform.subtitle }
        return nil
    }

    /// A fresh usable Extra allowance can coexist with a capped weekly
    /// allowance. A count-only balance has no percentage but still belongs
    /// beside the reset; a stale balance must not make a capped plan usable.
    var confirmedExtra: WidgetWindowItem? {
        guard quotasPerProvider == .twoIfAvailable,
              let extra = platform.usableMuseExtra, extra.isFresh(now: now) else { return nil }
        return extra
    }

    private func capStatus(_ cap: WidgetWindowItem) -> some View {
        return VStack(spacing: 1) {
            Text(WidgetPresentation.capCountdownText(window: cap, now: now))
                .font(.system(size: 10, weight: .semibold))
            if let reset = cap.resetAt {
                Text(reset, format: .dateTime.weekday(.abbreviated).hour().minute())
                    .font(.system(size: 8)).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.75)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    var compactColumns = false

    private var logoSize: CGFloat { showsPlatformName ? 14 : (compactColumns ? 16 : 18) }

    private var identity: some View {
        HStack(spacing: 4) {
            ProviderMarkView(providerKey: platform.providerKey, itemId: platform.id, size: logoSize)
            if showsPlatformName {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 11, weight: .semibold))
                    if let subtitle {
                        Text(subtitle).font(.system(size: 8)).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.76)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(subtitle.map { "\(title), \($0)" } ?? title)
    }

    @ViewBuilder
    private var meters: some View {
        if let cap = platform.atCapWindow(now: now) {
            HStack(alignment: .top, spacing: 5) {
                capStatus(cap)
                if let companion = confirmedExtra ?? platform.weeklyBesideCap(cap, now: now) {
                    PhoneWidgetMeter(window: companion, now: now, usesLargerBar: !showsPlatformName,
                                     compact: compactColumns)
                }
            }
        } else {
            let windows = platform.phoneOverviewWindows(quotasPerProvider, pick: pick, now: now)
            if windows.isEmpty {
                Text("Unavailable").font(.system(size: 10)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            } else {
                HStack(alignment: .top, spacing: compactColumns ? 4 : 6) {
                    ForEach(windows.indices, id: \.self) { index in
                        let window = windows[index]
                        PhoneWidgetMeter(window: window, now: now, usesLargerBar: !showsPlatformName,
                                         compact: compactColumns)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var detailsButton: some View {
        if let detailScope, platform.hasModelDetails {
            Button(intent: ShowWidgetPlanDetailIntent(planID: platform.id, overviewKey: detailScope)) {
                Image(systemName: "info.circle").font(.system(size: 10))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Details for \(title)")
        }
    }

    var body: some View {
        if compactColumns {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    identity
                    Spacer(minLength: 0)
                    detailsButton
                }
                meters.frame(maxWidth: .infinity)
            }
        } else {
            HStack(spacing: 7) {
                identity.frame(width: showsPlatformName ? 90 : logoSize, alignment: .leading)
                meters.frame(maxWidth: .infinity)
                detailsButton
            }
            .frame(minHeight: 25)
        }
    }
}

private struct PhoneWidgetMeter: View {
    let window: WidgetWindowItem
    let now: Date
    var usesLargerBar = false
    var compact = false
    private let cadenceWidth: CGFloat = 18
    private let valueWidth: CGFloat = 34
    @Environment(\.codeCapsWidgetMarkStyle) private var markStyle
    @Environment(\.colorScheme) private var colorScheme

    private var fraction: Double? {
        guard !window.isMasked, let percent = window.remainingPercent, percent.isFinite else { return nil }
        return min(1, max(0, percent / 100))
    }

    private var captionInk: Color {
        markStyle == .brand ? WidgetColors.meterCaption(colorScheme) : Color.primary.opacity(0.9)
    }

    private var isCurrent: Bool { window.isFresh(now: now) }
    private var caption: String { window.isExtraAllowance ? "+" : window.cadenceToken }
    private var footer: String {
        if !isCurrent { return window.isExtraAllowance ? "extra · stale" : "stale" }
        if window.isExtraAllowance { return "extra" }
        let countdown = window.countdown(now: now)
        return countdown.isEmpty ? "—" : countdown
    }

    private var pill: Color {
        guard let fraction else { return .clear }
        if markStyle != .brand { return Color.primary.opacity(0.12) }
        if let elapsed = window.elapsedFraction(now: now), elapsed > 0, elapsed < 1 {
            let delta = fraction - (1 - elapsed)
            if delta >= 0 { return .green.opacity(0.18) }
            return delta <= -0.20 ? .red.opacity(0.22) : .orange.opacity(0.20)
        }
        if fraction >= 0.50 { return .green.opacity(0.14) }
        return fraction >= 0.20 ? .orange.opacity(0.18) : .red.opacity(0.22)
    }

    var body: some View {
        VStack(spacing: 1) {
            if compact {
                HStack(spacing: 1) {
                    Text(caption)
                    Spacer(minLength: 1)
                    Text(window.displayPercent).monospacedDigit()
                }
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(isCurrent ? Color.primary : captionInk)
                .lineLimit(1).minimumScaleFactor(0.72)
                if isCurrent, let fraction {
                    MiniProgressBar(fraction: fraction,
                                    color: WidgetPresentation.quotaBarRemainingColor,
                                    elapsedFraction: window.elapsedFraction(now: now),
                                    hasReading: true, height: usesLargerBar ? 6 : 5)
                } else {
                    Color.clear.frame(height: usesLargerBar ? 6 : 5)
                }
            } else {
                HStack(spacing: 3) {
                    Text(caption)
                        .font(.system(size: 9, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .frame(width: cadenceWidth, alignment: .leading)
                    if !isCurrent {
                        Color.clear
                            .frame(minWidth: 7, maxWidth: .infinity)
                            .overlay {
                                Text(window.displayPercent)
                                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                                    .foregroundStyle(captionInk)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        Color.clear.frame(width: valueWidth)
                    } else {
                        if let fraction {
                            MiniProgressBar(fraction: fraction,
                                            color: WidgetPresentation.quotaBarRemainingColor,
                                            elapsedFraction: window.elapsedFraction(now: now),
                                            hasReading: true,
                                            height: usesLargerBar ? 8 : 7)
                                .frame(minWidth: 7)
                        } else {
                            Color.clear.frame(minWidth: 7, maxWidth: .infinity)
                        }
                        Text(window.displayPercent)
                            .font(.system(size: 10, weight: .bold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .lineLimit(1).minimumScaleFactor(0.68)
                            .padding(.horizontal, 2)
                            .background(pill, in: RoundedRectangle(cornerRadius: 3))
                            .frame(width: valueWidth, alignment: .trailing)
                    }
                }
                .frame(height: 15)
            }
            Text(footer)
                .font(.system(size: 9, weight: .semibold).monospacedDigit())
                .foregroundStyle(captionInk)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.trailing, compact ? 0 : valueWidth - cadenceWidth)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(window.isExtraAllowance ? "Extra" : caption), \(isCurrent ? "" : "last reading ") \(window.displayPercent), \(footer)")
    }
}

// MARK: - Mac Overview

/// Both Mac layouts share the meter columns, so a single window occupies
/// the same left slot as a paired row.  A fully single-window widget uses
/// the whole width instead.
struct MacWidgetPlanRow: View {
    let platform: WidgetPlatformItem
    let pick: WidgetWindowPick
    let pair: (window1: WidgetWindowItem, window2: WidgetWindowItem)?
    let alignSingle: Bool
    let compact: Bool
    let markSize: CGFloat
    let horizontalSpacing: CGFloat
    let now: Date

    private var title: some View {
        HStack(spacing: 5) {
            ProviderMarkView(providerKey: platform.providerKey, itemId: platform.id, size: markSize)
            if !compact {
                Text(platform.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
            }
        }
        .accessibilityLabel(platform.title)
    }

    private var selected: WidgetWindowItem? {
        platform.controllingWindow(pick)
    }

    private func meter(_ window: WidgetWindowItem?) -> some View {
        WidgetMeterRow(
            window: window,
            fallbackPercent: platform.remainingPercent,
            fallbackCountdown: platform.countdown(now: now),
            isMasked: platform.isMasked,
            captionFont: 9,
            percentFont: 11,
            barHeight: 4,
            percentSlotWidth: 29,
            countdownSlotWidth: 39,
            alignMacColumns: true,
            timestamp: now
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var meters: some View {
        HStack(spacing: horizontalSpacing) {
            meter(pair?.window1 ?? selected)
            if let second = pair?.window2 {
                meter(second)
            } else if alignSingle {
                Color.clear.frame(height: 1).frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
            }
        }
    }

    var body: some View {
        let extra = pair?.window2
        if let cap = platform.atCapWindow(now: now) {
            HStack(spacing: 7) {
                title
                Text(WidgetPresentation.capCountdownText(window: cap, now: now))
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .center)
                if let extra, extra.isExtraAllowance && extra.isFresh(now: now) {
                    meter(extra)
                } else if let weekly = platform.weeklyBesideCap(cap, now: now) {
                    meter(weekly)
                }
            }
            .accessibilityElement(children: .combine)
        } else if compact {
            HStack(spacing: 7) {
                title
                meters
            }
            .accessibilityElement(children: .combine)
        } else {
            VStack(alignment: .leading, spacing: 3) {
                title
                meters
            }
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - Plan Grid

/// The plan list for a widget, honouring one or two plans per row, and
/// single or dual quota bars per provider.
///
/// One plan per row gives each plan the full width and lets its caption breathe.
/// When two quotas per provider is enabled, plans with multiple windows show
/// both bars side by side.  Two plans per row halves the width to fit more plans.
struct PlanGrid: View {
    let platforms: [WidgetPlatformItem]
    var columns: Int = 1
    var pick: WidgetWindowPick = .mostUrgent
    var quotasPerProvider: WidgetQuotasPerProvider = .twoIfAvailable
    var markSize: CGFloat = 16
    var titleFont: CGFloat = 12
    var captionFont: CGFloat = 9
    var percentFont: CGFloat = 12
    var barHeight: CGFloat = 4
    var spacing: CGFloat = 8
    var horizontalSpacing: CGFloat = 12
    var detailScope: String? = nil
    var usesPhoneRows = false
    var showsPlatformNames = true
    var usesMacOverview = false
    var compactMac = false
    var now = Date()

    private func macPair(_ platform: WidgetPlatformItem) -> (window1: WidgetWindowItem, window2: WidgetWindowItem)? {
        guard quotasPerProvider == .twoIfAvailable, columns <= 1 else { return nil }
        return platform.overviewPair(now: now)
    }

    private var hasMacPair: Bool {
        platforms.contains { platform in
            guard let pair = macPair(platform) else { return false }
            let cap = platform.atCapWindow(now: now)
            return cap == nil || cap.flatMap { platform.weeklyBesideCap($0, now: now) } != nil
                || (pair.window2.isExtraAllowance && pair.window2.isFresh(now: now))
        }
    }

    private func macRow(_ platform: WidgetPlatformItem) -> some View {
        MacWidgetPlanRow(platform: platform, pick: pick, pair: macPair(platform),
                         alignSingle: hasMacPair, compact: compactMac, markSize: markSize,
                         horizontalSpacing: horizontalSpacing, now: now)
    }

    var body: some View {
        if usesMacOverview && columns <= 1 {
            VStack(spacing: compactMac ? 4 : 4.5) {
                ForEach(platforms) { platform in
                    if !compactMac && platform.id != platforms.first?.id { Divider().opacity(0.5) }
                    macRow(platform)
                }
            }
        } else if usesMacOverview {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                      alignment: .leading, spacing: 4) {
                ForEach(Array(platforms.enumerated()), id: \.element.id) { index, platform in
                    VStack(spacing: 4) {
                        if index >= 2 { Divider().opacity(0.5) }
                        macRow(platform)
                    }
                }
            }
        } else if usesPhoneRows && columns <= 1 {
            VStack(spacing: 3) {
                ForEach(platforms) { platform in
                    if platform.id != platforms.first?.id { Divider().opacity(0.5) }
                    PhoneWidgetPlanRow(platform: platform, pick: pick, quotasPerProvider: quotasPerProvider,
                                       detailScope: detailScope, now: now, showsPlatformName: showsPlatformNames)
                }
            }
        } else if usesPhoneRows {
            LazyVGrid(columns: [
                GridItem(.flexible(), spacing: horizontalSpacing, alignment: .top),
                GridItem(.flexible(), alignment: .top)
            ], alignment: .leading, spacing: 4) {
                ForEach(platforms) { platform in
                    PhoneWidgetPlanRow(platform: platform, pick: pick, quotasPerProvider: quotasPerProvider,
                                       detailScope: detailScope, now: now, showsPlatformName: showsPlatformNames,
                                       compactColumns: true)
                }
            }
        } else if columns <= 1 {
            VStack(spacing: spacing) {
                ForEach(platforms) { platform in
                    HStack(alignment: .top, spacing: 4) {
                    Group {
                    // Checked here too, not only inside `PlanBarRow`: this
                    // branch builds `PlanDualBarRow` directly, so a capped plan
                    // would otherwise keep both of its bars.
                    if let atCap = platform.atCapWindow(), platform.usableMuseExtra == nil {
                        PlanAtCapRow(
                            platform: platform,
                            window: atCap,
                            showMark: true,
                            markSize: markSize,
                            titleFont: titleFont,
                            captionFont: captionFont,
                            percentFont: percentFont
                        )
                    } else if quotasPerProvider == .twoIfAvailable, let pair = platform.dualWindows() {
                        PlanDualBarRow(
                            platform: platform,
                            window1: pair.window1,
                            window2: pair.window2,
                            showMark: true,
                            markSize: markSize,
                            titleFont: titleFont,
                            captionFont: captionFont,
                            percentFont: percentFont,
                            barHeight: barHeight,
                            columnSpacing: horizontalSpacing
                        )
                    } else {
                        PlanBarRow(
                            platform: platform,
                            pick: pick,
                            quotasPerProvider: quotasPerProvider,
                            showMark: true,
                            markSize: markSize,
                            titleFont: titleFont,
                            captionFont: captionFont,
                            percentFont: percentFont,
                            barHeight: barHeight
                        )
                    }
                    }
                    if let detailScope, platform.hasModelDetails {
                        Button(intent: ShowWidgetPlanDetailIntent(planID: platform.id, overviewKey: detailScope)) {
                            Image(systemName: "info.circle").font(.system(size: 11))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Details for \(platform.title)")
                    }
                    }
                }
            }
        } else {
            let layout = [
                GridItem(.flexible(), spacing: horizontalSpacing, alignment: .top),
                GridItem(.flexible(), spacing: horizontalSpacing, alignment: .top)
            ]
            LazyVGrid(columns: layout, alignment: .leading, spacing: spacing) {
                ForEach(platforms) { platform in
                    PlanBarRow(
                        platform: platform,
                        pick: pick,
                        quotasPerProvider: .oneQuota,
                        showMark: true,
                        markSize: markSize,
                        titleFont: titleFont,
                        captionFont: captionFont,
                        percentFont: percentFont,
                        barHeight: barHeight,
                        showsPlatformName: showsPlatformNames
                    )
                }
            }
        }
    }
}

