import AppKit
import QuotaCore
import SwiftUI

/// The accent colours the owner can choose from, each with a light and a dark
/// value chosen for contrast against `Theme.background` rather than converted
/// from one another.
///
/// These are stored as raw values and read through `Theme.accent`, so changing
/// the choice is a re-render rather than a re-layout.  Every one of these
/// pairs clears 4.5:1 for its percentage text on its own background, because
/// that number is the one the owner reads at a glance.
enum AccentChoice: String, CaseIterable, Identifiable {
    case teal, blue, royalBlue, violet, orange, green, magenta
    // Genuinely light accents, added at the owner's request (2026-10-06):
    // "we should add some light colors as options for theme too since it is
    // just for a few accents."  These are light enough that anything drawn *on*
    // them needs dark ink rather than the white the dark-leaning seven suit.
    // `onAccent` below is the token for that; nothing should hardcode a
    // foreground to pair with an accent fill.
    case rose, lemon, sky, lime

    var id: String { rawValue }

    var title: String {
        switch self {
        case .teal: return "Teal"
        case .blue: return "Blue"
        case .royalBlue: return "Cobalt"
        case .violet: return "Violet"
        case .orange: return "Orange"
        case .green: return "Green"
        case .magenta: return "Magenta"
        case .rose: return "Rose"
        case .lemon: return "Lemon"
        case .sky: return "Sky"
        case .lime: return "Lime"
        }
    }

    /// Whether this accent is light enough to need dark ink on top of it.
    ///
    /// This is deliberately **not** a property of the enum case.  The Dark
    /// appearance values are deliberately bright so they read against a
    /// near-black surface — teal is `#4FD1C5`, orange is `#f0b45a` — and white
    /// text on either is about 1.9:1, which is unreadable.  A static flag set
    /// per case would say "dark, use white" for exactly the values that need
    /// the opposite.  `Theme.onAccent` therefore measures the colour actually
    /// in use rather than trusting this flag; it exists for the four light
    /// cases, whose *light-appearance* value is light in both appearances.
    var isLight: Bool {
        switch self {
        case .rose, .lemon, .sky, .lime: return true
        case .teal, .blue, .royalBlue, .violet, .orange, .green, .magenta: return false
        }
    }

    /// The accent value in force for an appearance.
    func hex(isDark: Bool) -> UInt32 { isDark ? darkHex : lightHex }

    /// Light / dark values, as 0xRRGGBB.
    var lightHex: UInt32 {
        switch self {
        case .teal: return 0x087370
        case .blue: return 0x1F5FBF
        // The owner's own blue, taken from the app icon: it is the one that
        // has to sit next to the teal without reading as the same colour.
        case .royalBlue: return 0x0B4FA8
        case .violet: return 0x5B3FBF
        case .orange: return 0xA85C05
        case .green: return 0x2E6B2E
        case .magenta: return 0xA3225E
        // The light four are light options by design, carrying dark text
        // via Theme.onAccent.
        case .rose: return 0xFBB6CE
        case .lemon: return 0xF6E05E
        case .sky: return 0x90CDF4
        case .lime: return 0xB7EB8F
        }
    }

    var darkHex: UInt32 {
        switch self {
        case .teal: return 0x4FD1C5
        case .blue: return 0x74AEF7
        case .royalBlue: return 0x6FA8F5
        case .violet: return 0xB49BF5
        case .orange: return 0xF0B45A
        case .green: return 0x7FD07F
        case .magenta: return 0xF07AAF
        case .rose: return 0xF687B3
        case .lemon: return 0xF6E05E
        case .sky: return 0x76E4F7
        case .lime: return 0x9AE6B4
        }
    }

    /// The stored choice, defaulting to the teal the app shipped with.
    static var current: AccentChoice {
        get {
            AccentChoice(rawValue: UserDefaults.standard.string(forKey: "accentChoice") ?? "") ?? .teal
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "accentChoice") }
    }
}

/// The whole colour vocabulary, in one place, with a dark value for every
/// token.  A dynamic `NSColor` resolves per appearance, so the SPM target needs
/// no asset catalog and nothing has to be re-rendered when the theme changes.
/// What the PiP HUD's own surface is painted with.
///
/// Owner request 2026-10-10: "the background of PiP window should be able to be
/// white if wanted or black with the text white and appropriate logos chosen if
/// in dark mode.  It can also have color tint like it has though that should be
/// custom like accent color."
///
/// The three live here rather than at each call site because the HUD needs all
/// three in step: the fill, the ink drawn on it, and which *variant* of each
/// provider mark reads against it.  A mark chosen for a light fill on a dark one
/// is the same class of mistake as white text on a light accent.
enum PipBackground: String, CaseIterable, Identifiable {
    case white, black, accent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .white: return "White"
        case .black: return "Black"
        case .accent: return "Accent"
        }
    }

    var detail: String {
        switch self {
        case .white: return "Light HUD with dark text and brand-colour marks."
        case .black: return "Dark HUD with light text and silhouette marks."
        case .accent: return "Tinted toward your accent, with light text."
        }
    }

    /// Whether the HUD's content is drawn light-on-dark.  Decides the ink and
    /// the mark variant together so they cannot disagree.
    var isDark: Bool { self != .white }

    /// The panel fill.  `accent` tints toward the chosen accent while staying
    /// dark enough that light ink still clears 4.5:1 -- a full-strength accent
    /// would not, which is the same failure the accent-fill ink had.
    var fill: Color {
        switch self {
        case .white: return Color(white: 0.98)
        case .black: return Color(white: 0.07)
        case .accent: return Theme.accent.opacity(0.22)
        }
    }

    /// Ink for text and for CodeCaps' own mark.
    var ink: Color {
        isDark ? Color(white: 0.96) : Color(white: 0.10)
    }

    /// Secondary ink: de-emphasised labels that still clear 4.5:1 on the fill.
    var secondaryInk: Color {
        isDark ? Color(white: 0.82) : Color(white: 0.28)
    }

    /// Reset countdowns and time-remaining values use full-contrast ink.
    var countdownInk: Color { ink }

    /// The mark style this background needs.  A dark fill takes a light
    /// silhouette, a light fill takes the brand-colour mark -- never the
    /// reverse.
    func markStyle(for providerStyle: MarkStyle) -> MarkStyle {
        guard providerStyle != .custom else { return providerStyle }
        return isDark ? .template : .standard
    }
}

/// Which artwork the PiP HUD draws beside each provider.  Automatic keeps the
/// shipped behaviour — the logo follows the background (silhouette on a dark
/// HUD, brand-colour mark on a white one) and stays monochrome either way.
/// The two explicit choices exist because the owner asked to be able to pick
/// which logo the PiP uses (2026-11-27).
enum PipLogoStyle: String, CaseIterable, Identifiable {
    case automatic
    case brandColor
    case lightDark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .brandColor: return "Brand Color"
        case .lightDark: return "Light/Dark"
        }
    }

    var detail: String {
        switch self {
        case .automatic: return "Follows the PiP background: silhouettes on a dark HUD, brand-colour marks on a white one."
        case .brandColor: return "Always the full-colour mark, whatever the background."
        case .lightDark: return "Always the light/dark silhouette, adapting to the background."
        }
    }

    /// The mark style and monochrome forcing this choice asks for on the
    /// given background.  A provider whose owner picked a custom mark keeps
    /// it in every style; only the monochrome forcing changes, so a custom
    /// logo can still be asked to read as a silhouette.  The shipped HUD is
    /// monochrome everywhere but Brand Color, and Automatic is that shipped
    /// behaviour — so every choice but Brand Color forces monochrome
    /// (Kody/Seer findings, 2026-11-27).
    func presentation(on background: PipBackground, ownerStyle: MarkStyle) -> (style: MarkStyle, forceMonochrome: Bool) {
        if ownerStyle == .custom {
            return (.custom, self != .brandColor)
        }
        switch self {
        case .automatic: return (background.markStyle(for: ownerStyle), true)
        case .brandColor: return (.standard, false)
        case .lightDark: return (.template, true)
        }
    }
}

enum Theme {
    /// Pure black on light, pure white on dark, when high contrast is on.
    private static var highContrastInk: Color {
        highContrast ? dyn(NSColor.black, NSColor.white) : dyn(hex(0x1F2B3A), hex(0xE8ECF1))
    }
    /// The owner's high-contrast choice, read on every resolve so a change
    /// takes effect without relaunching.  The system Increase Contrast
    /// setting counts too: turning it on in System Settings must strengthen
    /// the same tokens instead of being ignored (Slice 4, CONTRAST-01).
    static var highContrast: Bool {
        UserDefaults.standard.bool(forKey: "highContrast")
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    /// High contrast drops the soft navy-grey for pure black/white, so text is
    /// as far from the surface as it can be and not merely darker than the
    /// default.  The owner had high contrast on and said there was not enough.
    static var ink: Color { highContrastInk }
    /// The accent the owner picked.  A computed property rather than a `let`
    /// because it is a preference, and the dynamic `NSColor` it returns still
    /// resolves per appearance, so both the accent and the theme stay live.
    static var accent: Color { accentColor }

    static let warning = dyn(hex(0xA85C05), hex(0xF0B45A))
    static let danger = dyn(hex(0xBF3339), hex(0xFF6B6B))
    /// A fixed, readable green for success marks.  It must not follow the
    /// owner's accent choice: a pale accent (lemon, sky, lime) as small text or
    /// a checkmark on a light surface fails contrast.
    static let success = dyn(hex(0x1E7B3A), hex(0x6EE7A0))
    // Computed, not `let`: a `let` freezes the high-contrast branch at
    // first access, so toggling High Contrast (in-app or system) after
    // launch changed `ink` but left surfaces and hairlines stale until
    // relaunch (Slice 4, FIX-THEME).  Every token that branches on
    // `highContrast` is therefore a `var`.
    static var background: Color { highContrastBackground }
    static var surface: Color { highContrastSurface }
    static var hairline: Color { highContrast
        // AG's #112 raised the default hairline from 6%/10% to 12%/18%, which
        // is the better default and is kept.  High contrast is pushed further
        // on top of it: the owner had high contrast on and said there was
        // still not enough, and at 45%/55% it was still a grey.
        ? dyn(NSColor.black.withAlphaComponent(0.72), NSColor.white.withAlphaComponent(0.85))
        : dyn(NSColor.black.withAlphaComponent(0.12), NSColor.white.withAlphaComponent(0.18))
    }
    /// The elapsed-time marker on a quota bar.  Black on the light surface and
    /// white on the dark one, so it reads against both the red and green segments.
    static let pacingMarker = dyn(NSColor.black, NSColor.white)
    /// A thin outline around the marker in the opposite tone, so a black marker
    /// stays visible on the dark teal segment and a white one on the red.
    static let pacingMarkerHalo = dyn(NSColor.white.withAlphaComponent(0.7),
                                      NSColor.black.withAlphaComponent(0.7))
    /// The share of a quota window already used: the left segment of the bar.
    static let barUsed = danger
    /// The share still available: the right segment of the bar.  Healthy capacity
    /// uses teal (or green if chosen), keeping the bar distinguishable from the red
    /// `barUsed` segment even if the user picks a warm or danger-like UI accent (e.g. magenta, orange).
    static var barRemaining: Color {
        switch AccentChoice.current {
        case .green:
            return dyn(hex(AccentChoice.green.lightHex), hex(AccentChoice.green.darkHex))
        default:
            return dyn(hex(AccentChoice.teal.lightHex), hex(AccentChoice.teal.darkHex))
        }
    }
    static let fleet = dyn(hex(0x4B4FA8), hex(0x8A8EE0))

    /// Unfilled portion of any progress bar.  A black 6% track disappears on a
    /// dark surface, so this is a token rather than a literal at each call site.
    static var track: Color { highContrast
        ? dyn(NSColor.black.withAlphaComponent(0.55), NSColor.white.withAlphaComponent(0.62))
        : dyn(NSColor.black.withAlphaComponent(0.08), NSColor.white.withAlphaComponent(0.14))
    }

    /// Fill behind a selected or highlighted row.
    ///
    /// Derived from the owner's accent rather than pinned to the teal the app
    /// shipped with: this is the fill *behind* the row's accent border, so a
    /// hardcoded value left a violet border sitting on a teal wash the moment
    /// any other accent was picked.  Same alphas as before, so the fill keeps
    /// the contrast it had against the surface.
    static var selection: Color {
        let choice = AccentChoice.current
        return dyn(hex(choice.lightHex).withAlphaComponent(0.12),
                   hex(choice.darkHex).withAlphaComponent(0.18))
    }

    /// The outline of a small header control: the From Mac / From Fleet switch.
    static var controlBorder: Color { highContrast
        ? dyn(NSColor.black.withAlphaComponent(0.92), NSColor.white.withAlphaComponent(0.95))
        : dyn(NSColor.black.withAlphaComponent(0.16), NSColor.white.withAlphaComponent(0.22))
    }

    /// The filled track a segmented control sits on, so an unselected segment
    /// reads as "not chosen" rather than as an outlined box.  Owner 2026-10-10.
    static var controlTrack: Color { highContrast
        ? dyn(NSColor.black.withAlphaComponent(0.10), NSColor.white.withAlphaComponent(0.16))
        : dyn(NSColor.black.withAlphaComponent(0.06), NSColor.white.withAlphaComponent(0.10))
    }

    /// A control that is present but off, such as an unchecked row bell:
    /// visible enough to find, quiet enough not to read as a setting.
    static var faint: Color { highContrast
        ? dyn(NSColor.black.withAlphaComponent(0.88), NSColor.white.withAlphaComponent(0.92))
        : dyn(NSColor.black.withAlphaComponent(0.26), NSColor.white.withAlphaComponent(0.30))
    }

    /// The band behind a source's heading in From Fleet: darker than the list
    /// background in both appearances, so each source reads as a section.
    static let groupBand = dyn(hex(0xE1E6E7), hex(0x111214))

    /// A band that is slightly lighter than `groupBand`, for a header that has
    /// to read as sitting above it rather than as an unrelated surface.  The PiP
    /// HUD is the caller: it used the near-white/near-black `surface` token
    /// there, which on the dark HUD became a second, unrelated band instead of
    /// a header.
    static let raisedBand = dyn(hex(0xEFF3F3), hex(0x1E2124))

    /// Text on that band: the source's name and its "reported" time.  The
    /// system secondary and tertiary greys are tuned for the list background
    /// and fall under 3:1 on the darker band, so the band carries its own
    /// label colour (at least 4.5:1 in both appearances; a test measures it).
    static let groupBandLabel = dyn(hex(0x4A5663), hex(0xB7BEC7))

    /// A one-colour brand mark that has to read as solid, not as body text:
    /// pure black on Light and pure white on Dark, never the ink's grey.
    static let solidMark = dyn(NSColor.black, NSColor.white)

    /// The ink to draw **on** the accent, rather than a hardcoded white.
    ///
    /// Owner request 2026-10-06: "if real light then make the text dark over it
    /// if button or something."  Two families of accent need this:
    ///
    ///  - The four light accents (Rose, Lemon, Sky, Lime), which are light in
    ///    both appearances because that is what they are for.
    ///  - The Dark-appearance value of *every* accent, including the original
    ///    seven.  Those are deliberately bright so they read against a
    ///    near-black surface, and white on teal `#4FD1C5` is 1.87:1 —
    ///    unreadable.  So this cannot be a per-case flag; it measures the
    ///    colour actually in force.
    ///
    /// Anything filled with `Theme.accent` and labelled should colour its text
    /// with this instead of `.white`.
    static var onAccent: Color {
        let choice = AccentChoice.current
        // `isDark` is resolved the same way `accentColor` resolves its hex, so
        // the ink always matches the fill it is paired with.
        let isDark = NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return Self.readableInk(on: choice.hex(isDark: isDark))
    }

    /// Black or white, whichever reads better on `hex`.  The decision is made by
    /// measured contrast rather than by guessing which family the colour is,
    /// because the Dark appearance turns every accent into a bright value.
    static func readableInk(on hex: UInt32) -> Color {
        func channel(_ shift: UInt32) -> Double {
            let c = Double((hex >> shift) & 0xFF) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        // Contrast against white and against near-black; take the better one.
        let onWhite = 1.05 / (luminance + 0.05)
        let onBlack = (luminance + 0.05) / 0.05
        return onBlack > onWhite ? Color(white: 0.078) : Color.white
    }

    /// The track a `Slider` draws on: the unfilled rail behind the thumb.
    ///
    /// The runaway-usage sliders were reported as barely visible, and able to
    /// render as a black bar on a dark surface (owner, 2026-10-06).  macOS
    /// derives the default track from the control tint with no lower bound, so a
    /// dark accent on the dark rows surface produced a rail that disappeared.
    /// This is a token with a floor rather than a computed alpha, because the
    /// failure was the floor being zero.
    static var sliderTrack: Color { highContrast
        ? dyn(NSColor.black.withAlphaComponent(0.45), NSColor.white.withAlphaComponent(0.55))
        : dyn(NSColor.black.withAlphaComponent(0.20), NSColor.white.withAlphaComponent(0.28))
    }

    /// The accent the owner chose, resolved against the current appearance.
    private static var accentColor: Color {
        let choice = AccentChoice.current
        return dyn(hex(choice.lightHex), hex(choice.darkHex))
    }

    /// High contrast pushes the surfaces apart and flattens the greys.  The
    /// default palette already carries its own contrast; this is the escape
    /// hatch for a display where the soft greys of the popover band, the
    /// hairlines and the secondary text all fall together.
    private static var highContrastBackground: Color {
        highContrast ? dyn(NSColor.white, hex(0x000000)) : dyn(hex(0xF5F7F7), hex(0x1C1E20))
    }

    private static var highContrastSurface: Color {
        highContrast ? dyn(NSColor.white, hex(0x000000)) : dyn(hex(0xFFFFFF), hex(0x26292C))
    }

    private static func dyn(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) {
            $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    private static func hex(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255,
                alpha: 1)
    }
}

/// Every surface dimension the design fixes, declared once so the AppKit call
/// site and the SwiftUI root cannot disagree the way the old 580x510 window and
/// its 620x560 content did.
enum Metrics {
    /// 570pt carries TWO quota meters per row — the short 4-5hr window and the
    /// long weekly/monthly window — beside the platform name, with the
    /// per-provider alarm bell in front of the logo and real gaps between the
    /// percentage, its countdown and the second meter.
    ///
    /// It went 400 → 560 → 624 → 570.  The 624pt version answered the owner
    /// calling the row "a bit too cramped" (2026-09-30) by doubling the gap
    /// between the two meters to 48pt; he then read the result as too wide
    /// (2026-09-30 evening).  Most of that 48pt was buying slack the row did
    /// not need: a countdown is left-aligned in its frame, so a 48pt column
    /// showing "1h 7m" was really a 72pt gap.  Narrowing the countdown column
    /// to its measured widest value and setting the group gap to 28pt gives
    /// the same separation between the two windows for 20pt less width.
    ///
    /// See `glanceRowIntrinsicWidth` for the arithmetic this width has to
    /// satisfy, which the tests pin, together with the measured widths of the
    /// longest realistic values.
    static let glanceWidth: CGFloat = 570
    static let glanceMinHeight: CGFloat = 200
    static let glanceGutter: CGFloat = 12
    /// Tall enough that the 22pt controls have 9pt of air above and below.
    static let glanceHeaderHeight: CGFloat = 40
    /// Height of every control on the header's one line: the From Mac / From
    /// Fleet switch, the All bell and the refresh button.  They share one
    /// height so they share one centre line.
    static let glanceHeaderControlHeight: CGFloat = 22
    /// The space between "CodeCaps" and the From Mac / From Fleet switch.  It
    /// was the 10pt every header gap used, which read as cramped (owner delta,
    /// 2026-09-30); twice that sets the title apart from the controls.
    static let glanceHeaderTitleGap: CGFloat = 20

    /// The owner's mark at the top-left of the Glance header, 2026-10-10.
    /// Deliberately small: the popover is 570pt wide and the header already
    /// carries the title, the scope switch, the bell and the two buttons.
    static let glanceBrandMarkSize: CGFloat = 15
    static let glanceBrandMarkGap: CGFloat = 4
    /// The least space between the switch and the right-hand cluster.  The
    /// popover is wide, so the two only get this close if the cluster grows.
    static let glanceHeaderClusterGap: CGFloat = 16
    /// The space between neighbours inside the right-hand cluster: the All
    /// bell, a dot, the count, a dot, the time, and the refresh button.
    static let glanceHeaderItemGap: CGFloat = 10
    /// The side padding inside one segment of the switch.
    static let glanceHeaderSegmentPadding: CGFloat = 11
    /// The dots between the cluster's phrases.
    static let glanceHeaderDotSize: CGFloat = 3
    static let glanceFooterHeight: CGFloat = 40
    /// A source's heading band in From Fleet.
    static let glanceGroupHeaderHeight: CGFloat = 22
    /// The list's own padding above the first row and below the last.
    static let glanceListPadding: CGFloat = 8
    /// The hairline between two rows, and the `Divider` under the header and
    /// above the footer.
    static let glanceDividerHeight: CGFloat = 1
    /// The gap above the Set Up Fleet Sync card (and the gap between two
    /// sources' groups in From Fleet).
    static let glanceSetupGap: CGFloat = 12
    static let glanceGroupGap: CGFloat = 6
    /// Every row, From Mac or From Fleet: a fleet row's "reported at"
    /// moved to its source's heading, so it no longer needs a taller row.
    static let glanceLocalRowHeight: CGFloat = 42
    static let glanceCTARowHeight: CGFloat = 52
    /// One extra line of meters under an expanded row: the windows the row's
    /// own two meters leave out, in the same columns.
    static let glanceExpandedLineHeight: CGFloat = 28
    /// What an empty list's explanation needs: icon, title, two lines, button.
    static let glanceEmptyStateHeight: CGFloat = 170

    // Per-row column widths.  The two-meter row used to be laid out from
    // whatever space was left over, which is how a percentage ends up
    // truncated after a long platform name; these are fixed instead.
    /// The per-provider reset-alarm bell at the very left, shown while All is off.
    static let glanceAlarmBellWidth: CGFloat = 16
    static let glanceLogoWidth: CGFloat = 16
    /// Fits the longest platform name with ample room to spare: "Antigravity"
    /// and "Claude Code" fit cleanly without truncation.
    static let glanceRowTitleWidth: CGFloat = 90
    /// Fits "Plan" and "24h" at 11pt medium; "Quota" fits at its 0.8 scale.
    static let glanceMeterCaptionWidth: CGFloat = 26
    /// The gap between the parts inside one meter: caption, bar, percentage
    /// and countdown.
    static let glanceMeterGap: CGFloat = 4
    static let glanceMeterBarWidth: CGFloat = 50
    /// The bar's thickness: 1.5x the 4pt it was before the 2026-09-30 delta.
    static let glanceMeterBarHeight: CGFloat = 6
    /// The elapsed marker's full height, twice the 8pt it was, so the black
    /// tick reads at a glance against the thicker bar.  Same 2pt width.
    static let glanceMeterMarkerHeight: CGFloat = 20
    /// "100%" is 32.2pt at 11pt medium with monospaced digits.  The rest of
    /// the column is the gap before the countdown, so the two never touch.
    static let glanceMeterPercentWidth: CGFloat = 44
    /// A countdown carries at most its two largest units ("17d 4h", "2h 42m"),
    /// so the widest realistic value is "31d 23h" or "29d 59m", measured at
    /// 49pt by `testTheLongestCountdownsFitTheirColumn`.  The full value lives
    /// in the countdown's tooltip.
    static let glanceMeterCountdownWidth: CGFloat = 50
    static let glanceChevronWidth: CGFloat = 10
    /// The fixed gap between the row's columns, used by every spacer so one
    /// change re-tunes the whole row.
    static let glanceColumnGap: CGFloat = 8
    /// The gap between the two meters: from the end of the first countdown to
    /// the second meter's caption.  Shrunk by ~30% from 28pt to 20pt per user preference,
    /// while remaining well above twice the column gap (16pt).
    static let glanceMeterGroupGap: CGFloat = 20
    /// The gap right after the logo, which is tighter than the rest.
    static let glanceLogoGap: CGFloat = 6

    /// How wide one meter is: caption, gap, bar, gap, percent, gap, countdown.
    static let glanceMeterWidth: CGFloat = glanceMeterCaptionWidth + glanceMeterGap + glanceMeterBarWidth
        + glanceMeterGap + glanceMeterPercentWidth + glanceMeterGap + glanceMeterCountdownWidth

    /// Both meters and the gap between them, which is the width a row's meter
    /// area occupies whether it holds two meters, one meter (in the first
    /// column, never centred), or none.  Reserving it unconditionally is what
    /// stops a row with a single reading from shifting in the popover.
    static let glanceMetersWidth: CGFloat = glanceMeterWidth * 2 + glanceMeterGroupGap

    /// Where a meter's bar starts, measured from the start of its column.  A
    /// row with no reading puts its status text here, so "not signed in" sits
    /// exactly where the first bar of every row, single-meter rows included
    /// (Cursor's), begins.
    static let glanceMeterBarInset: CGFloat = glanceMeterCaptionWidth + glanceMeterGap

    /// The width a two-meter row actually occupies: the alarm bell, logo,
    /// title, two meters, the chevron, their gaps, and the popover's own
    /// horizontal gutter on both sides.
    ///
    /// This is the contract `glanceWidth` has to honour.  It is computed rather
    /// than restated so a column change cannot silently overflow the popover —
    /// a wider row inside a fixed frame is what truncated "Dashboard ⌘1"
    /// in the footer once already.
    static let glanceRowIntrinsicWidth: CGFloat = glanceAlarmBellWidth + glanceLogoGap
        + glanceLogoWidth + glanceLogoGap
        + glanceRowTitleWidth + glanceColumnGap
        + glanceMeterWidth + glanceMeterGroupGap
        + glanceMeterWidth + glanceColumnGap
        + glanceChevronWidth
        + glanceGutter * 2

    static let consoleDefault = NSSize(width: 960, height: 640)
    static let consoleMin = NSSize(width: 880, height: 600)
    /// Default sidebar width, 40pt wider than the old fixed 200pt column.
    /// Was raised because the user found the original column too narrow
    /// for "Antigravity · Third-Party" rows with their subtitle pool line,
    /// and a trailing percent that had no breathing room.  See F-01 of
    /// `docs/design/2026-09-22-app-audit.md` for the audit this came from.
    static let sidebarWidthDefault: CGFloat = 240
    static let sidebarWidthMin: CGFloat = 200
    static let sidebarWidthMax: CGFloat = 400
    /// Kept for callers that want the previously-fixed value (none today,
    /// but the symbol documents the migration to a resizable column).
    static let sidebarWidth: CGFloat = sidebarWidthDefault
    static let toolbarHeight: CGFloat = 52
    static let pagePadding: CGFloat = 20

    /// The screen is the one the status item was clicked on, not `NSScreen.main`
    /// — that is the key window's screen, and nil when no window is key.
    static func glanceMaxHeight(on screen: NSScreen?) -> CGFloat {
        ((screen ?? NSScreen.main)?.visibleFrame.height ?? 720) - 24
    }
}

// MARK: - Shared status rules

/// The 20% threshold lives here and nowhere else.
func quotaStatusColor(for snapshot: QuotaWindowSnapshot, sourceFailed: Bool) -> Color {
    // Owner 2026-10-16: a stale reading keeps the bright status colour - his
    // Muse rows read as a dull grey-green when stale, indistinguishable from a
    // source problem.  Only a failed source or a missing reading greys out.
    if sourceFailed || snapshot.remainingPercent == nil { return .secondary }
    if snapshot.status == .exhausted { return Theme.danger }
    if (snapshot.remainingPercent ?? 100) <= 20 { return Theme.warning }
    return Theme.accent
}

/// Whether a bar should be drawn dimmed.  Only a failed source dims it:
/// owner 2026-10-16 - a last-reported (stale) bar keeps the same bright green
/// as a fresh one; the staleness is said in words (the "Updated h:mm" caption),
/// not by washing the bar out.
func quotaBarIsDimmed(for snapshot: QuotaWindowSnapshot, sourceFailed: Bool) -> Bool {
    sourceFailed
}

/// Dynamic pacing tint behind the percentage pill.
/// Returns a background color (with appropriate opacity) when `isEnabled` is true:
/// - Greener when under cap pace (surplus quota relative to elapsed period).
/// - Redder when over cap pace (burning quota faster than elapsed period).
func pacingPillBackgroundColor(
    remainingPercent: Double?,
    elapsedFraction: Double?,
    isEnabled: Bool
) -> Color {
    guard isEnabled, let remaining = remainingPercent else { return Color.clear }

    if let elapsed = elapsedFraction, elapsed > 0, elapsed < 1.0 {
        let expectedRemaining = (1.0 - elapsed) * 100.0
        let delta = remaining - expectedRemaining
        if delta >= 15.0 {
            let intensity = min(1.0, (delta - 15.0) / 40.0)
            return Color.green.opacity(0.18 + 0.12 * intensity)
        } else if delta >= 0.0 {
            return Color.green.opacity(0.12)
        } else if delta <= -20.0 {
            let intensity = min(1.0, (-delta - 20.0) / 40.0)
            return Color.red.opacity(0.20 + 0.15 * intensity)
        } else {
            return Color.orange.opacity(0.18)
        }
    } else {
        if remaining >= 50.0 {
            return Color.green.opacity(0.12)
        } else if remaining >= 20.0 {
            return Color.orange.opacity(0.16)
        } else {
            return Color.red.opacity(0.22)
        }
    }
}

/// The one quota bar every surface draws: a full-width track that starts with a
/// red segment for the share used and ends with a green segment for the share
/// left, so 0% remaining is all red and 100% is all green.  A black marker sits
/// at the fraction of the period that has elapsed; red reaching past it means
/// the window is being burned faster than time passes.
///
/// An unknown reading keeps the neutral empty track and no segments.
struct QuotaUsageBar: View {
    let metrics: QuotaBarMetrics
    var height: CGFloat = 4
    var dimmed = false
    /// When set, the bar is its own accessibility element and speaks both shares
    /// and the elapsed fraction.  Left nil where the parent already speaks for
    /// the bar, so it is not read twice.
    var accessibilityLabel: String? = nil
    /// Extra words spoken after the metrics, such as the pace verdict.
    var accessibilitySuffix: String? = nil

    /// The marker's full height, when a surface wants it taller than the
    /// bar plus `markerOverhang` above and below.  Glance's thicker bar sets
    /// it; the Console keeps the default.
    var markerHeight: CGFloat? = nil

    /// How far the marker stands proud of the bar above and below.
    static let markerOverhang: CGFloat = 2
    static let markerWidth: CGFloat = 3
    /// How far the pale halo stands proud of the marker on each side.
    static let haloPadding: CGFloat = 1

    var body: some View {
        GeometryReader { geometry in
            let width = Double(geometry.size.width)
            let layout = metrics.markerLayout(in: width, barHeight: Double(geometry.size.height),
                                              markerWidth: Double(Self.markerWidth),
                                              haloPadding: Double(Self.haloPadding))
            bar(width: width)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .overlay {
                    ZStack {
                        if let layout {
                            let markerHeight = self.markerHeight ?? geometry.size.height + Self.markerOverhang * 2
                            Rectangle().fill(Theme.pacingMarkerHalo)
                                .frame(width: CGFloat(layout.haloWidth), height: markerHeight + Self.haloPadding * 2)
                                .position(x: CGFloat(layout.haloCenter), y: geometry.size.height / 2)
                            Rectangle().fill(Theme.pacingMarker)
                                .frame(width: Self.markerWidth, height: markerHeight)
                                .position(x: CGFloat(layout.center), y: geometry.size.height / 2)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
        }
        .frame(height: height)
        .modifier(QuotaUsageBarAccessibility(
            label: accessibilityLabel,
            value: ([metrics.spokenSummary] + [accessibilitySuffix].compactMap { $0 }).joined(separator: ", ")))
    }
}

extension QuotaUsageBar {
    /// The bar itself: red for the share used and green for the share left, or
    /// the neutral track when there is no reading.  A share that is not drawn
    /// (0% used, 0% left) is not in the view at all.
    @ViewBuilder
    fileprivate func bar(width: Double) -> some View {
        if let widths = metrics.segmentWidths(in: width) {
            HStack(spacing: 0) {
                if widths.used > 0 {
                    Rectangle().fill(Theme.barUsed).frame(width: CGFloat(widths.used))
                }
                if widths.remaining > 0 {
                    Rectangle().fill(Theme.barRemaining).frame(width: CGFloat(widths.remaining))
                }
            }
            .clipShape(Capsule())
            .opacity(dimmed ? 0.45 : 1)
        } else {
            Capsule().fill(Theme.track)
        }
    }
}

private struct QuotaUsageBarAccessibility: ViewModifier {
    let label: String?
    let value: String

    func body(content: Content) -> some View {
        if let label {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityValue(value)
        } else {
            content.accessibilityHidden(true)
        }
    }
}

func compactWindowName(_ label: String) -> String {
    let display = AntigravityDisplay.windowLabel(label)
    // An Antigravity window says which pool it belongs to.  A compact row
    // shortens the cadence and keeps the pool, because "5h" alone is what made
    // two different pools look like one number.
    if let pool = AntigravityDisplay.poolName(in: display), let separator = display.range(of: " · ") {
        let cadence = String(display[separator.upperBound...])
        let shortCadence = cadence.lowercased().contains("5") ? "5h" : cadence
        return "\(pool) · \(shortCadence)"
    }
    let lower = display.lowercased()
    // A month is "1m" on every compact surface, Glance's captions included.
    if lower.contains("month") || lower.contains("billing") || lower == "included plan" { return "1m" }
    if lower.contains("5-hour") || lower.contains("5 hour") { return "5h" }
    if lower.contains("7-day") || lower.contains("7 day") { return "7d" }
    if lower.contains("weekly") { return "Weekly" }
    if lower.contains("daily") { return "Daily" }
    if lower.contains("fast request") { return "Fast" }
    if lower.contains("slow request") { return "Slow" }
    if lower.contains("session") { return "Session" }
    if lower.contains("claude 3.5") || lower.contains("sonnet") { return "Sonnet" }
    if lower.contains("gemini pro") || lower.contains("pro") { return "Pro" }
    if lower.contains("flash") { return "Flash" }
    if lower.contains("opus") { return "Opus" }
    return display.components(separatedBy: " ").first ?? display
}

func compactResetCountdown(_ reset: Date?, now: Date) -> String {
    guard let reset else { return "" }
    let seconds = reset.timeIntervalSince(now)
    guard seconds > 0 else { return "⟳" }
    let minutes = max(1, Int(ceil(seconds / 60)))
    if minutes >= 1440 { return "\(minutes / 1440)d" }
    if minutes >= 60 { return "\(minutes / 60)h" }
    return "\(minutes)m"
}

/// The one badge slot: `LIVE`, `LAST REPORT` or `FLEET`.  A pulled window is by
/// definition somebody else's observation, so it never claims to be live.
struct StatusBadge: View {
    enum Kind { case live, lastReport, fleet }
    let kind: Kind

    private var text: String {
        switch kind {
        case .live: return "LIVE"
        case .lastReport: return "LAST REPORT"
        case .fleet: return "FLEET"
        }
    }

    private var color: Color {
        switch kind {
        case .live: return Theme.accent
        case .lastReport: return Theme.warning
        case .fleet: return Theme.fleet
        }
    }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .tracking(0.6)
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)
    }
}

/// The group eyebrow: `QUOTAS`, `THIS MAC`, `SHARE THIS MAC`, `DISPLAY`.
struct Eyebrow: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .tracking(0.8)
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

struct ProviderDetailRow: Identifiable, Equatable {
    let label: String
    let value: String
    var id: String { label }
}

struct ProviderDetailsView: View {
    let rows: [ProviderDetailRow]
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(rows) { row in
                HStack(alignment: .firstTextBaseline) {
                    Text(row.label).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(row.value).textSelection(.enabled)
                }
                .font(.caption)
            }
        }
    }
}

extension QuotaPlatformSection {
    /// Short Mac headings are presentation only; telemetry and reader names stay intact.
    var macDisplayTitle: String {
        switch providerKey {
        case "alibaba-token-plan": return "Alibaba"
        case "github-copilot": return "Copilot"
        default: return providerLabel
        }
    }

    var automaticPlanName: String? {
        windows.compactMap(\.window.planName).first { !$0.isEmpty }
    }

    /// Details are textual so a credit balance cannot become a quota meter.
    var providerDetailRows: [ProviderDetailRow] {
        var rows: [ProviderDetailRow] = []
        if let plan = automaticPlanName { rows.append(.init(label: "Detected Plan", value: plan)) }
        guard let details = windows.compactMap(\.window.usageDetails).first else { return rows }
        if let email = details.accountEmail { rows.append(.init(label: "Account", value: email)) }
        if let balance = details.creditBalance {
            rows.append(.init(label: "Credits", value: "\(balance.formatted(.number.precision(.fractionLength(0...2)))) left"))
        }
        if let enabled = details.extraUsageEnabled {
            rows.append(.init(label: "Extra Usage", value: enabled ? "enabled" : "disabled"))
        }
        return rows
    }

    /// The single subtitle rule, replacing three near-identical copies that
    /// disagreed about the Antigravity fallback.
    func displaySubtitle(customInfo: PlatformCustomInfo?) -> String? {
        if let custom = customInfo, !custom.customSubtitle.isEmpty {
            return custom.customSubtitle
        }
        if let detail = planCostRenewalDetail(customInfo: customInfo) {
            return detail
        }
        if via == "antigravity" { return "Antigravity subscription" }
        // "Token Plan" in full, in the same subtitle style as "Gemini"
        // under Antigravity:  the plan's long name ("Alibaba Token Plan")
        // in this slot only truncated (owner 2026-12-01).
        if providerKey == "alibaba-token-plan" { return "Token Plan" }
        if let plan = automaticPlanName { return plan }
        return nil
    }

    /// The plan/cost/renewal detail line, independent of the custom subtitle.
    /// Unlike `displaySubtitle`, a set custom subtitle does not suppress this:
    /// the dropdown row shows both lines so plan info is never silently
    /// swallowed.
    func planCostRenewalDetail(customInfo: PlatformCustomInfo?) -> String? {
        guard let custom = customInfo, custom.showCostAndRenewal else { return nil }
        let renewal = custom.renewalDateText.isEmpty
            ? (BillingRenewal.text(for: windows.map(\.window)) ?? "")
            : custom.renewalDateText
        let plan = custom.planName.isEmpty ? (automaticPlanName ?? "") : custom.planName
        let shortPlan = providerKey == "alibaba-token-plan" && plan == "Alibaba Token Plan" ? "Token Plan" : plan
        let parts = [shortPlan,
                     custom.costUsd,
                     renewal.isEmpty ? "" : "Renews \(renewal)"]
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The window a one-line row speaks for: whichever is closest to its cap.
    var drivingWindow: QuotaWindowSnapshot? {
        // Scoped Codex pools sit beside the subscription and never cap it
        // (`atCapWindow`), so they cannot speak for the row either: the
        // headline and the cap verdict come from one window set.
        let eligible = windows.filter { !$0.window.isSupplementaryVideoQuota && !$0.window.isScopedPoolAllowance }
        let primary = eligible.filter { !$0.window.isSubModelLimit }
        let pool = primary.isEmpty ? eligible : primary
        return pool.filter { $0.remainingPercent != nil }
            .min { ($0.remainingPercent ?? 100) < ($1.remainingPercent ?? 100) }
            ?? pool.first
    }

    /// The lowest remaining percentage across the windows a sidebar row summarises.
    var minimumRemainingPercent: Double? {
        let fresh = windows.filter { $0.isFresh && !$0.window.isSupplementaryVideoQuota && !$0.window.isScopedPoolAllowance }
        let primary = fresh.filter { !$0.window.isSubModelLimit }
        let pool = primary.isEmpty ? fresh : primary
        return pool
            .compactMap(\.remainingPercent)
            .min()
    }
}

/// Glance's height is computed from the EXPECTED provider count rather than the
/// reporting count, so the popover cannot resize under the pointer when a
/// platform appears or disappears between refreshes.  It is the taller of the
/// two views, so flipping between From Mac and From Fleet while the
/// popover is open never resizes it either.
enum QuotaGlanceMetrics {
    /// The height of the From Mac list: its rows, the hairline between each
    /// pair, and the Set Up Fleet Sync card with its gap when it is shown.
    static func localListHeight(rows: Int, showsSetupCard: Bool, isEmpty: Bool) -> CGFloat {
        let body = isEmpty
            ? Metrics.glanceEmptyStateHeight
            : CGFloat(rows) * Metrics.glanceLocalRowHeight + CGFloat(max(0, rows - 1)) * Metrics.glanceDividerHeight
        let card = showsSetupCard ? Metrics.glanceSetupGap + Metrics.glanceCTARowHeight : 0
        return body + card
    }

    /// The height of the From Fleet list: a heading band per source, its rows and
    /// the hairlines between them, and a gap between one group and the next.
    static func fleetListHeight(rowsPerGroup: [Int]) -> CGFloat {
        guard !rowsPerGroup.isEmpty else { return Metrics.glanceEmptyStateHeight }
        let rows = rowsPerGroup.reduce(0, +)
        let hairlines = rowsPerGroup.reduce(0) { $0 + max(0, $1 - 1) }
        return CGFloat(rowsPerGroup.count) * Metrics.glanceGroupHeaderHeight
            + CGFloat(rowsPerGroup.count - 1) * Metrics.glanceGroupGap
            + CGFloat(rows) * Metrics.glanceLocalRowHeight
            + CGFloat(hairlines) * Metrics.glanceDividerHeight
    }

    /// The popover around a list: header, footer, the two dividers beside
    /// them, and the list's padding above and below.
    static func popoverHeight(forListHeight list: CGFloat) -> CGFloat {
        Metrics.glanceHeaderHeight + Metrics.glanceFooterHeight
            + 2 * Metrics.glanceDividerHeight
            + 2 * Metrics.glanceListPadding
            + list
    }

    @MainActor
    static func expectedLocalRows(for model: MonitorModel) -> Int {
        let reported = Set(model.sections.map(\.providerKey))
        let expectedKeys = Set(expectedQuotaProviderKeys).union(reported)
        // Antigravity draws one row per model pool, so it counts twice.
        return expectedKeys.count + (expectedKeys.contains(AntigravityDisplay.providerKey) ? 1 : 0)
    }

    @MainActor
    static func popoverHeight(for model: MonitorModel, on screen: NSScreen? = nil) -> CGFloat {
        let total = uncappedPopoverHeight(for: model)
        return min(Metrics.glanceMaxHeight(on: screen), max(Metrics.glanceMinHeight, total))
    }

    /// The popover height before the screen cap and the minimum are applied.
    /// Layout tests measure against this: capping to a small screen is a
    /// separate, deliberate behavior (the list scrolls), so pinning the
    /// budget arithmetic must not depend on the host's display size.
    @MainActor
    static func uncappedPopoverHeight(for model: MonitorModel) -> CGFloat {
        let actualRows = model.displaySections.count
        let rows = actualRows > 0 ? actualRows : expectedLocalRows(for: model)
        let showsSetupCard = !model.syncEnabled && !model.serverEnabled
        let consentHeight: CGFloat = !model.consentNeeded.isEmpty ? 52 : 0
        let local = localListHeight(
            rows: rows,
            showsSetupCard: showsSetupCard,
            isEmpty: !(model.localEnabled || !model.displaySections.isEmpty)
        ) + consentHeight
        let fleet = fleetListHeight(rowsPerGroup: model.fleetGroups.map { $0.rows.count })
        // Size for the list actually on screen, not the taller of the two.
        //
        // `max(local, fleet)` left the popover as tall as From Fleet while
        // showing From Mac, so any Fleet list taller than the local one left a
        // block of empty space under the last row (owner, 2026-10-10).  It also
        // meant switching modes never shrank the window.
        //
        // Both lists are still measured, because a mode switch resizes through
        // the same path and must not have to wait for that view's rows to load.
        let active: CGFloat = model.glanceView == .fromFleet ? max(local, fleet) : local
        return popoverHeight(forListHeight: active)
    }
}

// MARK: - Console detail components

struct SummaryTile: View {
    let label: String
    let value: String
    let symbol: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(label, systemImage: symbol)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 18, weight: .semibold, design: .rounded).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline))
        .accessibilityElement(children: .combine)
    }
}

/// A bordered container with a header and one or more `QuotaRow`s.  Cards exist
/// only in the Console detail pane; rows exist only in Glance and the sidebar.
struct PlatformCard: View {
    let row: DisplaySection
    let now: Date
    let issue: String?
    let compact: Bool
    var wide = false
    var origin: QuotaOrigin = .local
    var customInfo: PlatformCustomInfo? = nil
    var markStyle: MarkStyle = .template
    /// Whether this provider's reset alarm is on.  The bell shows only while
    /// alarms are picked per provider; under All there is nothing to pick.
    var isAlarmArmed: Bool = false
    var onToggleAlarm: (() -> Void)? = nil
    /// Set only when the issue is one the owner can actually fix in the Dashboard —
    /// today, the one-time Allow Access To Claude Code step.  The card then
    /// carries the same deep link the fleet banner uses.
    var onOpenSettings: (() -> Void)? = nil
    @State private var expanded = false
    @State private var videoExpanded = false

    private var section: QuotaPlatformSection { row.section }

    private var primaryWindows: [QuotaWindowSnapshot] {
        section.windows.filter { !$0.window.isSupplementaryVideoQuota && !$0.window.isSubModelLimit }
    }
    private var allNonVideoWindows: [QuotaWindowSnapshot] {
        section.windows.filter { !$0.window.isSupplementaryVideoQuota && !$0.window.isExtraneousWeeklyVideoQuota }
    }
    private var videoWindows: [QuotaWindowSnapshot] {
        section.windows.filter { $0.window.isSupplementaryVideoQuota && !$0.window.isExtraneousWeeklyVideoQuota }
    }
    private var displayedWindows: [QuotaWindowSnapshot] {
        expanded ? allNonVideoWindows : Array(primaryWindows.prefix(4))
    }
    private var subtitleText: String? {
        if origin == .fleet {
            return section.drivingWindow?.window.source
        }
        return section.displaySubtitle(customInfo: customInfo)
    }
    private var badge: StatusBadge.Kind {
        if origin == .fleet { return .fleet }
        return issue == nil && section.hasFreshReport ? .live : .lastReport
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 16) {
            header
            if section.windows.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Quota unavailable")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(issue ?? "no quota source connected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    openSettingsButton
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                windowsBody
                if origin == .local && !section.providerDetailRows.isEmpty {
                    ProviderDetailsView(rows: section.providerDetailRows)
                }
            }
        }
        .padding(compact ? 12 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline))
        .opacity(issue == nil ? 1 : 0.72)
    }

    private var header: some View {
        HStack(spacing: 10) {
            PlatformLogo(providerKey: row.id, size: compact ? 22 : 28, style: markStyle,
                         iconHint: row.poolKey == nil ? section.iconHint : nil)
                .frame(width: compact ? 24 : 30, height: compact ? 24 : 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(section.macDisplayTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let subtitleText {
                    Text(subtitleText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        // Subtitle strings like "Google AI Ultra (5x) · $100/mo
                        // · Renews on 5th, but ↓ $50/mo plan then (1x ..." run
                        // past 60+ chars; clipping at one line turns the price
                        // and renewal hint into "..." before the owner can read
                        // them.  Two lines plus tail truncation keeps the lead
                        // visible and shortens the tail cleanly.
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 6)
            if let onToggleAlarm {
                Button {
                    onToggleAlarm()
                } label: {
                    Image(systemName: isAlarmArmed ? "bell.fill" : "bell")
                        .font(.system(size: compact ? 12 : 14))
                        .foregroundStyle(isAlarmArmed ? Theme.accent : .secondary)
                }
                .buttonStyle(.plain)
                .help(isAlarmArmed
                      ? "Reset alarm is on for this provider." + sentenceGap + "Click to turn it off."
                      : "Reset alarm is off for this provider." + sentenceGap + "Click to turn it on.")
                .accessibilityLabel("Reset Alarm")
                .accessibilityValue(isAlarmArmed ? "on" : "off")
            }
            if !section.windows.isEmpty { StatusBadge(kind: badge) }
        }
    }

    @ViewBuilder
    private var windowsBody: some View {
        if let atCap = row.atCapWindow, row.isAtCap {
            if let extra = glanceUsableMuseExtra(row.section.windows) {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Using extra balance")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Theme.ink)
                        Text(glanceAtCapSummary(atCap, now: now))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    QuotaRow(snapshot: extra, now: now, sourceFailed: issue != nil, compact: compact,
                             masked: row.isMasked(extra))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if let weekly = glanceWeeklyBesideCap(atCap, windows: displayedWindows.filter({ !row.isMasked($0) })) {
                HStack(alignment: .top, spacing: 16) {
                    GlanceAtCap(snapshot: atCap, now: now)
                    QuotaRow(snapshot: weekly, now: now, sourceFailed: issue != nil,
                             compact: compact, masked: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                GlanceAtCap(snapshot: atCap, now: now, spansFullMeterRow: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if displayedWindows.count > 1 {
            HStack(alignment: .top, spacing: 16) {
                ForEach(displayedWindows, id: \.window.id) { snapshot in
                    QuotaRow(snapshot: snapshot, now: now, sourceFailed: issue != nil, compact: compact,
                             masked: row.isMasked(snapshot))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else {
            ForEach(displayedWindows, id: \.window.id) { snapshot in
                QuotaRow(snapshot: snapshot, now: now, sourceFailed: issue != nil, compact: compact,
                         masked: row.isMasked(snapshot))
            }
        }
        if allNonVideoWindows.count > primaryWindows.count || primaryWindows.count > 4 {
            Button(expanded ? "Show less" : "Show all \(allNonVideoWindows.count) windows") {
                expanded.toggle()
            }
            .buttonStyle(.plain)
            .font(.caption.weight(.medium))
            .foregroundStyle(Theme.accent)
        }
        if !videoWindows.isEmpty {
            Divider()
            if let video = videoWindows.first, videoWindows.count == 1 {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 6) {
                        Image(systemName: "video.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.accent)
                        Text("Video Allowance")
                            .font(.caption.weight(.semibold))
                        Spacer()
                        if let reset = video.resetAt {
                            HStack(spacing: 3) {
                                Image(systemName: "clock.arrow.circlepath").accessibilityHidden(true)
                                Text("resets in " + resetCountdown(reset, now: now))
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                    }
                    QuotaRow(snapshot: video, now: now, sourceFailed: issue != nil, compact: true)
                }
                .padding(.top, 4)
            } else {
                DisclosureGroup(isExpanded: $videoExpanded) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(videoWindows, id: \.window.id) { snapshot in
                            QuotaRow(snapshot: snapshot, now: now, sourceFailed: issue != nil, compact: true)
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    Label("Video quota (\(videoWindows.count) windows)", systemImage: "video")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        if let issue {
            Label(issue, systemImage: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(Theme.warning)
                .fixedSize(horizontal: false, vertical: true)
            openSettingsButton
        }
    }

    @ViewBuilder
    private var openSettingsButton: some View {
        if let onOpenSettings {
            Button("Open Dashboard", action: onOpenSettings)
                .controlSize(.small)
                .help("Open Dashboard")
                .accessibilityLabel("Open Dashboard")
                .padding(.top, 2)
        }
    }
}

/// Discrete indicator representing a countable number of items (e.g. 5 video generations),
/// not a continuous percentage bar.
struct DiscreteQuotaPips: View {
    let remaining: Int
    let total: Int
    let tint: Color

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<max(1, min(total, 20)), id: \.self) { index in
                RoundedRectangle(cornerRadius: 3)
                    .fill(index < remaining ? tint : Theme.ink.opacity(0.12))
                    .frame(height: 7)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(Theme.ink.opacity(0.12), lineWidth: 0.5)
                    )
            }
        }
        .frame(height: 7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(remaining) of \(total) left")
    }
}

struct QuotaRow: View {
    let snapshot: QuotaWindowSnapshot
    let now: Date
    let sourceFailed: Bool
    let compact: Bool
    /// True for a five-hour Antigravity window whose pool's weekly cap is spent.
    /// Its percentage is real and meaningless, so it is never shown as a number.
    var masked = false

    private var tint: Color {
        masked ? .secondary : quotaStatusColor(for: snapshot, sourceFailed: sourceFailed)
    }
    private var isDiscreteCount: Bool {
        snapshot.window.isSupplementaryVideoQuota
            || (snapshot.window.absoluteLimit != nil && (snapshot.window.absoluteLimit ?? 0) <= 20 && snapshot.window.quotaUnit != nil)
    }
    private var percentText: String {
        if masked { return AntigravityDisplay.maskedValue }
        if isDiscreteCount,
           let rem = snapshot.window.absoluteRemaining,
           let lim = snapshot.window.absoluteLimit {
            return "\(Int(rem.rounded()))/\(Int(lim.rounded()))"
        }
        return snapshot.remainingPercent.map { "\(Int($0.rounded()))% remaining" } ?? "—"
    }
    private var barMetrics: QuotaBarMetrics { QuotaBarMetrics(snapshot: snapshot, now: now) }
    private var barDimmed: Bool { quotaBarIsDimmed(for: snapshot, sourceFailed: sourceFailed) }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(compact ? compactWindowName(snapshot.window.label)
                             : AntigravityDisplay.windowLabel(snapshot.window.label))
                    .font(.caption.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 10)
                Text(percentText)
                    .font(.system(size: compact ? 18 : 22, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(tint)
            }

            if masked {
                Text(AntigravityDisplay.maskedCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if isDiscreteCount,
                      let rem = snapshot.window.absoluteRemaining,
                      let lim = snapshot.window.absoluteLimit, lim > 0, lim <= 20 {
                DiscreteQuotaPips(remaining: Int(rem.rounded()), total: Int(lim.rounded()), tint: tint)
            } else if let pacing = snapshot.pacing(now: now), !compact {
                pacingBar(pacing)
            } else if barMetrics.hasReading {
                QuotaUsageBar(metrics: barMetrics, height: 5, dimmed: barDimmed,
                              accessibilityLabel: "Quota Usage")
            }

            if !isDiscreteCount,
               let remaining = snapshot.window.absoluteRemaining,
               let limit = snapshot.window.absoluteLimit,
               remaining.isFinite, limit.isFinite, remaining >= 0, limit > 0,
               let unit = snapshot.window.quotaUnit {
                Text("\(remaining.formatted(.number.precision(.fractionLength(0...1)))) of \(limit.formatted(.number.precision(.fractionLength(0...1)))) \(unit) left")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 4) {
                Image(systemName: "clock.arrow.circlepath").accessibilityHidden(true)
                Text(resetCountdown(snapshot.resetAt, now: now))
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if let reset = snapshot.resetAt, !compact {
                Text(reset.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !compact {
                HStack(spacing: 6) {
                    Text(snapshot.observedAt.map { "Updated \($0.formatted(date: .omitted, time: .shortened))" }
                         ?? "update time unavailable")
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 6)
                    if snapshot.observedAt == nil { Text("not reported") }
                    else if snapshot.producerReportsNoUsage { Text("no activity in the current window") }
                    else if snapshot.isStale { Text("stale").foregroundStyle(Theme.warning) }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func pacingBar(_ pacing: WindowPacing) -> some View {
        let paceLabel = pacing.isUnderCapPace ? "Under Pace" : "Over Pace"
        return VStack(alignment: .leading, spacing: 12) {
            // The same red-used, green-remaining bar Glance draws, with the
            // marker at how far through the period we are.  The frame leaves
            // room for the marker to stand proud of the bar.
            QuotaUsageBar(metrics: barMetrics, height: 7, dimmed: barDimmed,
                          accessibilityLabel: "Quota Pacing",
                          accessibilitySuffix: paceLabel.lowercased(),
                          markerHeight: 18)
                .frame(height: 20)

            HStack(spacing: 6) {
                Text("time elapsed · \(pacing.timeElapsedLabel.lowercased())")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                HStack(spacing: 3) {
                    Image(systemName: pacing.isUnderCapPace ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                    Text(paceLabel)
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(pacing.isUnderCapPace ? Theme.accent : Theme.warning)
            }
        }
        .padding(.vertical, 2)
    }
}

