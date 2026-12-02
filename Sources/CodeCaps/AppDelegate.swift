import AppKit
import Combine
import Carbon
import QuotaCore
import SwiftUI
import UserNotifications

@main
enum CodeCapsMain {
    @MainActor
    static func main() {
        // Single-instance guard keyed on this build's own bundle identifier, so a
        // development build with a different identifier can run beside the installed app.
        if let bundleID = Bundle.main.bundleIdentifier,
           let existing = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }) {
            existing.activate(options: [.activateAllWindows])
            return
        }
        let app = NSApplication.shared
        app.disableRelaunchOnLogin()
        NSWindow.allowsAutomaticWindowTabbing = false
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else {
            completionHandler()
            return
        }
        let destination = AlertNavigation(userInfo: response.notification.request.content.userInfo)
        Task { @MainActor [weak self] in
            if let destination {
                self?.showAlert(providerKey: destination.providerKey,
                                windowId: destination.windowId,
                                at: destination.timestamp)
            }
            completionHandler()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation, NSPopoverDelegate {
    let model = MonitorModel()
    let consoleState = ConsoleState()
    private var statusItem: NSStatusItem?
    private var keepsMenuBarAccessAfterBackgroundChoice = false
    private var userConfirmedQuit = false
    private var planWarningCycle = PlanWarningCycle()
    private var navigatingPlanWarning = false
    private var planWarningCheckPending = false

    /// CodeCaps' own mark, from the owner's cropped black-on-transparent
    /// artwork.  It is a template image so macOS tints it to the menu bar's
    /// own colour, which is what makes one asset correct in light and dark.
    private static let appMarkImage: NSImage? = {
        guard let url = ResourceBundle.resolved?.url(forResource: "CodeCapsMenuBarIcon", withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 18)
        return image
    }()
    private let popover = NSPopover()
    private var floatingGlance: NSWindow?
    private var outsideClickMonitor: Any?
    private var consoleWindow: NSWindow?
    /// Presents the "this platform is about to run out" window.  Nil until a
    /// warning actually fires, so the ordinary path pays nothing for it.
    private var exhaustionPopupController: ExhaustionPopupController?
    private var statusMenu: NSMenu?
    private var subscriptions = Set<AnyCancellable>()
    /// Tells the Glance popover when the elevated console covers it, so its
    /// runaway marquee stops animating; see `elevateConsole` / `lowerConsole`.
    private let glanceOcclusion = GlanceOcclusionState()

    /// `true` while the console window is layered above the Glance popover
    /// (`popUpMenuWindow + 1`) with the popover still shown.  Used to skip
    /// the popover's live height remeasure / resize, which would otherwise
    /// fire on every clock tick while the popover is fully occluded.  The
    /// marquee is paused separately through `glanceOcclusion`.
    private var isConsoleElevated: Bool {
        guard let consoleWindow, consoleWindow.isVisible, consoleWindow.level != .normal else { return false }
        return popover.isShown
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Start Sentry before anything else that can crash.  Missing DSN is a
        // no-op, so a local or CI build without secrets stays inert.
        SentryTelemetry.start()
        // Read before anything can open a window: the launch Sparkle performs
        // after installing an update stays in the background.
        let relaunchedForUpdate = UpdateRelaunchMarker().consume()
        // Warm bundled marks and the custom-mark index off the main thread.
        // A SwiftUI row only reads those caches.  The retry still covers a
        // bundle that arrives after this runs.
        DispatchQueue.global(qos: .utility).async {
            PlatformLogoImage.preloadBundledMarks()
        }
        UNUserNotificationCenter.current().delegate = self
        AppUpdater.shared.start()
        configureMenu()
        popover.behavior = .transient
        popover.delegate = self
        let glance = NSHostingController(rootView:
            GlancePopover(model: model,
                          openConsole: { [weak self] page in self?.showConsole(page: page) },
                          openSettings: { [weak self] in self?.showSettings() },
                          openAlert: { [weak self] provider, window, time in
                              self?.showAlert(providerKey: provider, windowId: window, at: time)
                          },
                          occlusion: glanceOcclusion))
        // SwiftUI must not publish a preferred content size: NSPopover prefers
        // it over `contentSize`, which would let Glance resize itself while it
        // is open and defeat the height ceiling the scroll view depends on.
        glance.sizingOptions = []
        popover.contentViewController = glance
        // Required so popoverDidClose can reset the console window's level
        // when the popover is dismissed for any reason that does not also
        // resign the console window's key status (right-click, Dock reopen,
        // notification tap, etc.).
        popover.delegate = self
        model.$glanceAttachedToMenuBar.removeDuplicates().sink { [weak self] attached in
            guard let self else { return }
            if attached {
                self.floatingGlance?.orderOut(nil)
                self.floatingGlance = nil
                self.applyActivationPolicy()
            } else {
                self.popover.performClose(nil)
                self.showFloatingGlance()
            }
        }.store(in: &subscriptions)
        model.$displayMode.removeDuplicates().sink { [weak self] mode in
            self?.apply(mode)
        }.store(in: &subscriptions)
        model.$appearance.removeDuplicates().sink { [weak self] appearance in
            let resolved: NSAppearance? = switch appearance {
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            case .system: nil
            }
            NSApp.appearance = resolved
            // The popover keeps its own appearance and does not follow NSApp,
            // so Dark has to be handed to it directly.
            self?.popover.appearance = resolved
            self?.floatingGlance?.appearance = resolved
        }.store(in: &subscriptions)
        // The owner asked (2026-10-02) for the console to dock and come to
        // the front like HogHunter's does, rather than carry a "Keep In
        // Front" pin.  Floating level was the old answer: it kept the window
        // above others but left the app an accessory with no Dock icon, so
        // the owner could not switch to CodeCaps at all.  Dock + activate is
        // what they actually wanted..store(in: &subscriptions)
        consoleState.$page.removeDuplicates().sink { [weak self] _ in
            self?.consoleWindow?.title = "CodeCaps Dashboard"
        }.store(in: &subscriptions)
        model.$glanceView.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.popover.isShown, let button = self.statusItem?.button else { return }
                // While the console window is elevated above the popover, the
                // popover is fully occluded: skip the layout work.  The
                // marquee is already stopped via `glanceOcclusion`.
                if self.isConsoleElevated { return }
                let screen = button.window?.screen ?? NSScreen.main
                let newHeight = QuotaGlanceMetrics.popoverHeight(for: self.model, on: screen)
                self.popover.contentSize = NSSize(width: Metrics.glanceWidth, height: newHeight)
            }
        }.store(in: &subscriptions)
        model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.updateStatus()
                self?.checkPlanMismatches()
                if let self, let window = self.floatingGlance, window.isVisible {
                    let size = NSSize(width: Metrics.glanceWidth, height: QuotaGlanceMetrics.popoverHeight(for: self.model, on: window.screen))
                    if abs(window.contentLayoutRect.height - size.height) > 1 { window.setContentSize(size) }
                }
                if let self, self.popover.isShown, let button = self.statusItem?.button {
                    // Once the console window owns the screen at the elevated
                    // level, every model tick (the 30s clock and the 300s
                    // refresh both publish) would otherwise remeasure
                    // QuotaGlanceMetrics.popoverHeight and reassign
                    // popover.contentSize for a window the user cannot see.
                    // Skip the resize until the console is no longer on top;
                    // the marquee is stopped separately via `glanceOcclusion`.
                    if self.isConsoleElevated { return }
                    let screen = button.window?.screen ?? NSScreen.main
                    let newHeight = QuotaGlanceMetrics.popoverHeight(for: self.model, on: screen)
                    if abs(self.popover.contentSize.height - newHeight) > 1 {
                        self.popover.contentSize = NSSize(width: Metrics.glanceWidth, height: newHeight)
                    }
                }
            }
        }.store(in: &subscriptions)
        exhaustionPopupController = ExhaustionPopupController(model: model)
        if model.displayMode != .menuBar && !relaunchedForUpdate { showConsole(page: nil) }
        beginPlanWarningOpen()
        model.start()
        startInfisicalSync()
        NotificationCenter.default.addObserver(
            forName: .infisicalIdentityChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.infisicalIdentityDidChange() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.popover.close()
                self?.lowerConsole()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refresh), name: NSWorkspace.didWakeNotification, object: nil)
    }

    // MARK: - Infisical source of truth

    private var infisicalRefreshTimer: Timer?

    /// Loads the app-level settings from Infisical (see INFISICAL.md) when the
    /// owner has provisioned an identity under Settings → Infisical Sync.
    /// The load runs off the main thread and never blocks launch: until it
    /// succeeds the app simply keeps its local values.
    private func startInfisicalSync() {
        // Install persisted configuration synchronously on the main actor.
        // A delayed startup task must never restore A after Dashboard saved B.
        let settings = InfisicalSettings.shared
        guard let configuration = InfisicalIdentityStore.loadSetup()?.configuration else {
            settings.clearConfiguration()
            return
        }
        settings.configure(configuration)
        refreshInfisicalSettings()
    }

    private func refreshInfisicalSettings() {
        let settings = InfisicalSettings.shared
        guard settings.isProvisioned else { return }
        let revision = settings.revision
        Task { [weak self] in
            guard settings.isCurrent(revision) else { return }
            await settings.refresh()
            guard settings.isCurrent(revision) else { return }
            self?.model.adoptInfisicalEndpointsIfUnset()
            self?.scheduleInfisicalRefresh()
        }
    }

    /// One-shot timer, rescheduled after every fire so a cadence change made
    /// in Infisical itself takes effect on the next cycle.  A failed refresh
    /// keeps serving the last-known-good cache — settings staleness is safer
    /// than an outage.
    private func scheduleInfisicalRefresh() {
        infisicalRefreshTimer?.invalidate()
        let settings = InfisicalSettings.shared
        guard settings.isProvisioned else {
            infisicalRefreshTimer = nil
            return
        }
        let revision = settings.revision
        infisicalRefreshTimer = Timer.scheduledTimer(
            withTimeInterval: settings.refreshInterval,
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard settings.isCurrent(revision) else { return }
                self?.refreshInfisicalSettings()
            }
        }
    }

    /// (Re)starts the whole sync cycle — used at launch and whenever the
    /// identity changes under Settings → Infisical Sync, so no relaunch is
    /// needed.  A forgotten identity stops the timer and leaves settings local.
    private func infisicalIdentityDidChange() {
        infisicalRefreshTimer?.invalidate()
        infisicalRefreshTimer = nil
        // Save/Forget commit runtime and persistence together. Do not reread
        // Keychain here: a failed/locked Keychain operation must not clear the
        // still-active last-known-good setup when its timer is restarted.
        refreshInfisicalSettings()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        beginPlanWarningOpen()
        refreshInfisicalSettings()
    }

    private func beginPlanWarningOpen() {
        guard !navigatingPlanWarning, !planWarningCycle.isPresenting else { return }
        planWarningCycle.beginOpen(customInfo: model.platformCustomInfo)
        planWarningCheckPending = true
        DispatchQueue.main.async { [weak self] in self?.checkPlanMismatches() }
    }

    private func checkPlanMismatches() {
        guard !navigatingPlanWarning,
              planWarningCheckPending || popover.isShown || consoleWindow?.isVisible == true || floatingGlance?.isVisible == true else { return }
        //  Accepted overrides are filtered inside warnings(), so an
        //  explicit choice never warns again no matter the caller.
        let warnings = planWarningCycle.warnings(windows: model.detectedPlanWindows,
                                                  customInfo: model.platformCustomInfo, now: Date())
        if model.lastChecked != nil { planWarningCheckPending = false }
        //  A model change can re-enter while the modal is up:  warnings()
        //  returns [] for a cycle already presenting, and finishing here
        //  would clear isPresenting under the visible alert and let a
        //  second modal stack.  Only finish a cycle this call did not open.
        guard !warnings.isEmpty else {
            if !planWarningCycle.isPresenting { planWarningCycle.finishPresentation() }
            return
        }
        // At most once an hour, no matter how often the app opens.
        if let last = PlanMismatchSuppression.lastPresentedAt,
           Date().timeIntervalSince(last) < 3600 {
            planWarningCycle.finishPresentation()
            return
        }
        // "Don't show this again" silences repeats, never first sightings: a
        // mismatch with a new provider or a changed detected plan still shows.
        if PlanMismatchSuppression.isSuppressed, PlanMismatchSuppression.isRepeat(warnings) {
            planWarningCycle.finishPresentation()
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        // The transparent colour mark, as on the About page, with CodeCaps
        // beside it — not the app icon.  NSAlert draws messageText bold to
        // the right of the icon, which is exactly the requested lockup.
        if let brandMark = BrandMarkImage.asset { alert.icon = brandMark }
        alert.messageText = "CodeCaps"
        let values = warnings.map {
            "\($0.providerLabel): entered “\($0.enteredPlan)”; provider reports “\($0.detectedPlan)”."
        }.joined(separator: "\n")
        alert.informativeText = "Plan Information Mismatch\n\n" + values + "\n\n"
            + "Your entered values have been kept." + sentenceGap
            + "Review the plan fields in Settings to resolve the difference."
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "Continue")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't show this again"
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if alert.suppressionButton?.state == .on { PlanMismatchSuppression.isSuppressed = true }
        //  The hourly throttle reads this stamp;  it only engages if the
        //  presentation actually writes it.
        PlanMismatchSuppression.lastPresentedAt = Date()
        PlanMismatchSuppression.record(warnings)
        navigatingPlanWarning = true
        planWarningCycle.finishPresentation()
        if response == .alertFirstButtonReturn { showSettings() }
        DispatchQueue.main.async { [weak self] in self?.navigatingPlanWarning = false }
    }

    private let snapshotTerminationDrain = SnapshotTerminationDrain()

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let systemTerminationReason = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: kAEQuitReason)?.typeCodeValue
        if !userConfirmedQuit && QuitConfirmationPolicy.shouldConfirm(
            systemTerminationReason: systemTerminationReason,
            automaticInstallInProgress: AppUpdater.shared.isAutomaticInstallInProgress) {
            switch confirmQuitChoice() {
            case .closeAndKeepRunning:
                closeWindowsAndKeepRunning()
                return .terminateCancel
            case .quit:
                userConfirmedQuit = true
            case .cancel:
                return .terminateCancel
            }
        }
        beginTerminationDrain(replyTo: sender)
        return .terminateLater
    }

    private func confirmQuitChoice() -> QuitConfirmationChoice {
        let alert = NSAlert()
        alert.messageText = "Quit CodeCaps?"
        alert.informativeText = "Close the windows and keep CodeCaps running in the menu bar so quota checks and alerts continue."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Close Window And Keep Running")
        alert.addButton(withTitle: "Quit CodeCaps")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.keyEquivalent = "\r"
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        return QuitConfirmationChoice(response: alert.runModal())
    }

    private func closeWindowsAndKeepRunning() {
        keepsMenuBarAccessAfterBackgroundChoice = true
        ensureStatusItem()
        updateStatus()
        popover.performClose(nil)
        lowerConsole()
        for window in QuitConfirmationPolicy.windowsToHide(managed: [consoleWindow, floatingGlance]) {
            window.orderOut(nil)
        }
        applyActivationPolicy()
    }

    private func beginTerminationDrain(replyTo sender: NSApplication) {
        snapshotTerminationDrain.request(
            stop: { model.stop() },
            flush: { [self] in await model.flushSnapshotWrites() },
            reply: { sender.reply(toApplicationShouldTerminate: true) })
    }

    func applicationWillTerminate(_ notification: Notification) { model.stop() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if model.glanceAttachedToMenuBar { showConsole(page: nil) }
        else { showFloatingGlance() }
        return true
    }

    private func apply(_ mode: DisplayMode) {
        // AppKit owns only activation and status-item lifetime; content remains SwiftUI.
        if QuitConfirmationPolicy.shouldShowStatusItem(displayMode: mode,
                                                       keepRunningOverride: keepsMenuBarAccessAfterBackgroundChoice) {
            ensureStatusItem()
        }
        NSApp.setActivationPolicy(mode == .menuBar ? .accessory : .regular)
        if mode == .menuBar { consoleWindow?.orderOut(nil) }
        if mode == .dock {
            popover.performClose(nil)
            if !keepsMenuBarAccessAfterBackgroundChoice {
                if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }
                statusItem = nil
            }
            showConsole(page: nil)
        }
        updateStatus()
    }

    private func ensureStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item
    }

    /// Keeps the warning window in step with the model.  Called on every
    /// publish; the controller is a no-op unless the popup is actually showing.
    private func updateExhaustionPopup() {
        exhaustionPopupController?.update(model.exhaustionPopup)
    }

    private func updateStatus() {
        guard let button = statusItem?.button else { return }
        let style = model.menuBarStyle
        let title = model.menuBarTitle
        let detail = model.menuBarDetail
        let target = model.menuBarTargetSnapshot

        // Configure image presence
        if style == .percentOnly {
            button.image = nil
            button.imagePosition = .noImage
        } else {
            let providerKey = target?.window.canonicalProviderKey ?? "auto"
            // The status item's mark can be forced independent of the popover's
            // per-provider Logo Style; `matchProvider` is today's behaviour.
            let markStyle = target != nil
                ? model.menuBarMarkStyle.resolved(model.markStyle(for: providerKey))
                : .template
            var iconImage: NSImage?
            if let target {
                // The row's key, so an Antigravity pool shows its own mark.
                let markKey = model.displayRow(for: target.window)?.id ?? providerKey
                let isDark = button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                iconImage = PlatformLogoImage.menuBarImage(providerKey: markKey, style: markStyle, isDarkMode: isDark)
                // Owner report 2026-10-06: changing the accent from green to
                // maroon retinted the settings button and nothing else — the
                // menu bar stayed grey.
                //
                // The cause is `isTemplate`.  A template image is recoloured by
                // macOS to whatever the menu bar's own tint is, so the asset's
                // pixels are discarded and no accent can ever reach it.  This
                // is also what makes the mark legible on both a light and a
                // dark menu bar, which is why it was a template in the first
                // place.
                //
                // So the two goals need splitting.  When the owner has pinned a
                // provider AND wants the brand-colour mark, the accent has to be
                // applied as an explicit tint instead of by the template
                // mechanism; when the mark is the CodeCaps silhouette or the
                // mark is genuinely one colour, template stays correct.  Only
                // `accentFollowsProvider` mode opts out.
                if markStyle != .template, model.glanceLogosFollowAccent, MenuBarAccent.isEnabled {
                    iconImage = PlatformLogoImage.menuBarImage(providerKey: markKey,
                                                                style: markStyle,
                                                                isDarkMode: isDark)
                    iconImage = MenuBarAccent.tinted(iconImage, isDark: isDark)
                }
            }
            if iconImage == nil {
                // With no single provider pinned to the menu bar, the item
                // wears CodeCaps' own mark rather than a generic gauge symbol.
                // `template` is what lets one asset read correctly on both a
                // light and a dark menu bar — the owner's cropped artwork is
                // black-on-transparent for exactly that reason, and macOS
                // recolours a template image to match the bar.
                iconImage = Self.appMarkImage ?? {
                    let symbolName = target != nil
                        ? PlatformLogoImage.fallbackSymbolName(for: providerKey)
                        : "gauge.with.dots.needle.50percent"
                    let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "CodeCaps")
                    image?.isTemplate = (markStyle == .template)
                    return image
                }()
            }
            button.image = iconImage
            button.imagePosition = style == .symbolOnly ? .imageOnly : .imageLeading
        }

        // Configure title
        if style == .symbolOnly {
            button.title = ""
        } else if model.menuBarPaceFont, !model.menuBarPercentageParts.isEmpty {
            let baseSize = button.font?.pointSize ?? NSFont.systemFontSize
            let regular = NSFont.monospacedDigitSystemFont(ofSize: baseSize, weight: .regular)
            let attributed = NSMutableAttributedString(string: " ", attributes: [.font: regular])
            for (index, part) in model.menuBarPercentageParts.enumerated() {
                if index > 0 {
                    attributed.append(NSAttributedString(string: " / ", attributes: [.font: regular]))
                }
                let weight: NSFont.Weight = part.pace == .usingFast ? .bold
                    : part.pace == .usingSlowly ? .light : .regular
                let font = NSFont.monospacedDigitSystemFont(ofSize: baseSize, weight: weight)
                attributed.append(NSAttributedString(string: part.text, attributes: [.font: font]))
            }
            button.attributedTitle = attributed
        } else {
            button.title = " \(title)"
        }

        button.toolTip = "CodeCaps · \(detail) — right-click for commands"
        button.setAccessibilityLabel("CodeCaps, \(detail)")
    }

    // MARK: - Status item

    /// Left-click toggles Glance; right-click and control-click open the command
    /// menu.  The menu is attached only for the length of that click, because a
    /// permanently assigned `statusItem.menu` would swallow the left-click path.
    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
            || (event?.modifierFlags.contains(.control) ?? false)
        if isRightClick { showStatusMenu() } else { togglePopover() }
    }

    private func showStatusMenu() {
        guard let item = statusItem else { return }
        popover.performClose(nil)
        let menu = NSMenu()
        menu.delegate = self
        func add(_ title: String, _ action: Selector, _ key: String = "", modifiers: NSEvent.ModifierFlags = .command) {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
            entry.keyEquivalentModifierMask = modifiers
            entry.target = self
            menu.addItem(entry)
        }
        add("Refresh Quotas", #selector(refresh), "r")
        add("Open CodeCaps", #selector(showMonitor), "1")
        add("Dashboard…", #selector(showSettings), ",")
        menu.addItem(.separator())
        add("About CodeCaps", #selector(showAbout))
        add("Check For Updates…", #selector(checkForUpdates))
        add("Quit CodeCaps", #selector(quit), "q")
        statusMenu = menu
        item.menu = menu
        item.button?.performClick(nil)
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        statusItem?.menu = nil
        statusMenu = nil
    }

    @objc private func togglePopover() {
        guard model.glanceAttachedToMenuBar else { showFloatingGlance(); return }
        guard let button = statusItem?.button else { showConsole(page: nil); return }
        if popover.isShown { popover.performClose(nil) }
        else {
            beginPlanWarningOpen()
            // Sized immediately before every show, from the expected provider
            // count, so the popover cannot resize while it is open.
            // The ceiling comes from the screen the status item is on, not
            // from the key window's screen, or a short second display clamps to
            // a tall main display and pushes the footer off-screen.
            let screen = button.window?.screen ?? NSScreen.main
            popover.contentSize = NSSize(width: Metrics.glanceWidth,
                                         height: QuotaGlanceMetrics.popoverHeight(for: model, on: screen))
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func showFloatingGlance() {
        beginPlanWarningOpen()
        if floatingGlance == nil {
            let size = NSSize(width: Metrics.glanceWidth,
                              height: QuotaGlanceMetrics.popoverHeight(for: model, on: NSScreen.main))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .closable, .miniaturizable],
                                 backing: .buffered, defer: false)
            window.title = "CodeCaps"
            window.delegate = self
            window.isReleasedWhenClosed = false
            window.isMovableByWindowBackground = true
            switch model.appearance {
            case .light: window.appearance = NSAppearance(named: .aqua)
            case .dark: window.appearance = NSAppearance(named: .darkAqua)
            case .system: window.appearance = nil
            }
            window.center()
            window.setFrameAutosaveName("CodeCapsFloatingGlance")
            let controller = NSHostingController(rootView: GlancePopover(
                model: model,
                openConsole: { [weak self] page in self?.showConsole(page: page) },
                openSettings: { [weak self] in self?.showSettings() },
                openAlert: { [weak self] provider, quota, time in
                    self?.showAlert(providerKey: provider, windowId: quota, at: time)
                },
                occlusion: glanceOcclusion))
            controller.sizingOptions = []
            window.contentViewController = controller
            floatingGlance = window
        }
        if floatingGlance?.isMiniaturized == true { floatingGlance?.deminiaturize(nil) }
        floatingGlance?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        applyActivationPolicy()
    }

    // MARK: - Popover outside-click dismissal

    private func startOutsideClickMonitor() {
        stopOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.popover.isShown else { return }
                self.popover.performClose(nil)
            }
        }
    }

    private func stopOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    func popoverWillShow(_ notification: Notification) {
        startOutsideClickMonitor()
    }


    // MARK: - Console

    /// The single window.  `page` nil means "leave the selection alone", which
    /// is what a reopen or a Dock-mode switch wants.
    func showConsole(page: ConsolePage?) {
        beginPlanWarningOpen()
        let shouldElevate = popover.isShown
        if let page {
            consoleState.clearHistoryFocus()
            consoleState.page = page
        }
        consoleState.reconcile(available: model.displaySections,
                               readCompleted: model.lastChecked != nil)
        if consoleWindow == nil {
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: Metrics.consoleDefault),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.contentMinSize = Metrics.consoleMin
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.delegate = self
            // A hosting CONTROLLER, not a bare hosting view: the controller
            // respects the titlebar's safe area, so scrolled content does not
            // smear through the translucent title bar.
            let console = NSHostingController(rootView: ConsoleView(model: model, state: consoleState))
            // A non-zero preferred content size on a window's content view
            // controller resizes the window to it, which would override both the
            // default content rect and any frame restored below.
            console.sizingOptions = []
            window.contentViewController = console
            // Restore first, centre only when there is nothing to restore:
            // `center()` after the autosave name discarded the saved origin on
            // every launch.
            if !window.setFrameUsingName("CodeCapsConsoleWindow") { window.center() }
            window.setFrameAutosaveName("CodeCapsConsoleWindow")
            consoleWindow = window
        }
        // The window is the Dashboard: it holds every platform alongside the
        // settings pages, so the title never depends on the selected page.
        consoleWindow?.title = "CodeCaps Dashboard"
        // Derive the level unconditionally on every call.  The old branch
        // only ever raised and left a stale popUpMenuWindow + 1 in place when
        // the popover had been dismissed by a path that does not also resign
        // the console window's key status (right-click menu, Dock reopen,
        // notification tap, etc.).
        if shouldElevate { elevateConsole() } else { lowerConsole() }
        consoleWindow?.makeKeyAndOrderFront(nil)
        consoleWindow?.orderFrontRegardless()
        // Re-opening from the menu bar should raise the window that is already
        // open, not a second copy of it, and it has to come forward even if it
        // is behind whatever the owner was using.
        consoleWindow?.makeKey()
        NSApp.activate(ignoringOtherApps: true)
        applyActivationPolicy()
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Kept so existing selectors and call sites keep working.
    @objc func showMonitor() {
        guard model.glanceAttachedToMenuBar else { showFloatingGlance(); return }
        if case .platform(let key) = consoleState.page,
           model.displaySections.contains(where: { $0.id == key }) {
            consoleState.clearHistoryFocus()
        } else if let first = model.displaySections.first {
            consoleState.select(providerKey: first.id, windowId: nil, at: nil,
                                in: model.displaySections)
        } else {
            consoleState.page = .settingsSourcesFleet
        }
        showConsole(page: nil)
    }

    func showAlert(providerKey: String, windowId: String?, at timestamp: Date?) {
        consoleState.select(providerKey: providerKey, windowId: windowId,
                            at: timestamp, in: model.displaySections,
                            readCompleted: model.lastChecked != nil)
        showConsole(page: nil)
    }

    /// `⌘,` always lands on a Dashboard page, the last one used.
    @objc func showSettings() { showConsole(page: consoleState.lastSettingsPage) }

    @objc private func showAbout() { showConsole(page: .settingsAbout) }
    @objc private func checkForUpdates() { AppUpdater.shared.checkForUpdates() }

    /// "Check For Updates…" is greyed out while Sparkle is busy, and on a build
    /// that cannot update itself (Dashboard ▸ About says why).
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(checkForUpdates) { return AppUpdater.shared.canCheckForUpdates }
        return true
    }
    @objc private func refresh() { model.refresh() }
    @objc private func quit() { NSApp.terminate(nil) }
    /// `.accessory` while nothing but the status item is up, `.regular` as
    /// soon as the console is on screen — which is what puts a Dock icon in
    /// and takes it out again.  HogHunter's `AppActivationManager` does the
    /// same thing; the difference here is that a menu bar app has one window
    /// rather than a window registry.
    ///
    /// The display mode wins over the window.  A menu-bar-only app must never
    /// While the Dashboard or Console is open, the Dock icon is visible so the
    /// window can be switched to normally.  When closed in Menu Bar mode,
    /// the app reverts to .accessory so no stray Dock icon remains.
    private func applyActivationPolicy() {
        let docked = model.displayMode != .menuBar
        let hasWindow = (consoleWindow?.isVisible ?? false) || (floatingGlance?.isVisible ?? false)
        NSApp.setActivationPolicy((docked || hasWindow) ? .regular : .accessory)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === consoleWindow else { return }
        // A click inside Glance hands key to the popover's own window
        // (togglePopover explicitly calls `makeKey()` on it).  Dismissing the
        // popover there would destroy the popover this change keeps on screen
        // and is a regression against `.transient`'s old behaviour, where a
        // click inside the popover did not dismiss it.  Leave the levels alone
        // too: the popover sits at `popUpMenuWindow` (101), so dropping the
        // console to `.normal` here would composite the popover over it.
        // `popoverDidClose` lowers the console once the popover is gone.
        let popoverTookKey = NSApp.keyWindow === popover.contentViewController?.view.window
        if popoverTookKey { return }
        popover.close()
        lowerConsole()
    }

    /// Moving or resizing the elevated console changes whether it covers the
    /// PiP HUD, so the HUD's level is re-derived.
    func windowDidMove(_ notification: Notification) {
        guard (notification.object as? NSWindow) === consoleWindow else { return }
        PipWidgetController.shared.refreshLevel()
    }

    func windowDidResize(_ notification: Notification) {
        guard (notification.object as? NSWindow) === consoleWindow else { return }
        PipWidgetController.shared.refreshLevel()
    }

    /// Layers the console above the Glance popover (`popUpMenuWindow + 1`),
    /// pauses the popover's marquee, and lets the PiP HUD rise above the
    /// console if (and only while) the console would cover it.
    private func elevateConsole() {
        guard let consoleWindow else { return }
        consoleWindow.level = GlanceWindowLevels.consoleAboveGlance
        glanceOcclusion.isOccluded = true
        // The PiP HUD is documented to stay "visible on top of all windows at
        // all times".  The controller remembers the elevated console so a HUD
        // recreated from the Dashboard toggle comes back above it too.
        PipWidgetController.shared.raise(above: consoleWindow)
    }

    /// Restores the console to `.normal`, resumes the popover's marquee, and
    /// returns the PiP HUD to `.floating`.  Idempotent.
    private func lowerConsole() {
        consoleWindow?.level = .normal
        glanceOcclusion.isOccluded = false
        PipWidgetController.shared.demoteToFloating()
    }

    /// Closing the console is what takes the Dock icon away in menu bar mode.
    /// In Dock mode, the icon is kept.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === floatingGlance {
            floatingGlance = nil
            applyActivationPolicy()
            return
        }
        guard window === consoleWindow else { return }
        popover.close()
        lowerConsole()
        let docked = model.displayMode != .menuBar
        NSApp.setActivationPolicy((docked || (floatingGlance?.isVisible ?? false)) ? .regular : .accessory)
    }

    private func configureMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        func add(_ title: String, _ action: Selector, _ key: String = "", modifiers: NSEvent.ModifierFlags = .command) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = self
            appMenu.addItem(item)
        }
        add("Open CodeCaps", #selector(showMonitor), "1")
        add("Docked Bar", #selector(togglePopover), "2")
        add("Dashboard…", #selector(showSettings), ",")
        add("Refresh Quotas", #selector(refresh), "r")
        appMenu.addItem(.separator())
        add("About CodeCaps", #selector(showAbout))
        add("Check For Updates…", #selector(checkForUpdates))
        add("Quit CodeCaps", #selector(quit), "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        let editItem = NSMenuItem()
        editItem.title = "Edit"
        let editMenu = NSMenu(title: "Edit")
        for (title, action, key) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            editMenu.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        editItem.submenu = editMenu
        menu.addItem(editItem)
        // Window ▸ Close gives the Console `⌘W` through the responder chain.
        // `applicationShouldTerminateAfterLastWindowClosed` is false, so closing
        // the window leaves the app running in the menu bar.
        let windowItem = NSMenuItem()
        windowItem.title = "Window"
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.miniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        menu.addItem(windowItem)
        NSApp.mainMenu = menu
        NSApp.windowsMenu = windowMenu
    }
}

extension AppDelegate {
    /// Restores the console window's level and the PiP HUD's always-on-top
    /// contract when the popover is dismissed for any reason that does not
    /// also resign the console window's key status (NSPopover's `.transient`
    /// auto-dismiss, a right-click that opens the status menu, the Dock
    /// reopen, a notification tap, etc.).  Without this hook the elevated
    /// level would linger until the app deactivated.
    func popoverDidClose(_ notification: Notification) {
        // Two jobs meet here when the popover goes away, and merging main's
        // copy with #163's produced two functions of the same name rather than
        // one that does both.  Popover closing means: stop watching clicks, and
        // restore the console window's level and the PiP HUD's always-on-top
        // contract for any close that does not also resign the console window's
        // key status (NSPopover's `.transient` auto-dismiss, a right-click that
        // opens the status menu, a Dock reopen, a notification tap).  Without
        // the second half the elevated level lingers until the app deactivates.
        stopOutsideClickMonitor()
        if let window = notification.object as? NSPopover, window === popover {
            lowerConsole()
        }
    }
}
