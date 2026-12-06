import AppKit
import QuotaCore
import SwiftUI
import UniformTypeIdentifiers

/// Shared chrome for a settings page.  Every page is a `Form` with no fixed
/// height, inside the Console's own `ScrollView`, so the 580x510-versus-620x560
/// clipping bug cannot recur anywhere.
private struct SettingsPage<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .padding(.vertical, 4)
    }
}

// MARK: - Menu Bar

struct SettingsMenuBarPage: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        SettingsPage {
            Section { LaunchAtLoginToggle() }
            Section {
                Picker("Show In", selection: $model.displayMode) {
                    ForEach(DisplayMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Both keeps the menu bar icon and a Dock icon." + sentenceGap
                     + "Dock hides the menu bar icon, so use the Dashboard to reach your quota.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Style", selection: $model.menuBarStyle) {
                    ForEach(MenuBarStyle.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)

                Picker("Displayed Quota", selection: $model.menuBarQuotaSelection) {
                    Section("Automatic (Fleet-Wide)") {
                        ForEach(model.menuBarAutomaticOptions, id: \.id) { item in
                            Text(item.label).tag(item.id)
                        }
                    }
                    if !model.menuBarPlatformPairOptions.isEmpty {
                        Section("Pin to Platform (Both Quotas)") {
                            ForEach(model.menuBarPlatformPairOptions, id: \.id) { item in
                                Text(item.label).tag(item.id)
                            }
                        }
                    }
                    Section("Pin to Platform (Lowest Quota)") {
                        ForEach(model.menuBarPlatformSingleOptions, id: \.id) { item in
                            Text(item.label).tag(item.id)
                        }
                    }
                    Section("Specific quota window") {
                        ForEach(model.menuBarIndividualWindowOptions, id: \.id) { item in
                            Text(item.label).tag(item.id)
                        }
                    }
                    if !model.menuBarAutomaticOptions.contains(where: { $0.id == model.menuBarQuotaSelection })
                        && !model.menuBarPlatformPairOptions.contains(where: { $0.id == model.menuBarQuotaSelection })
                        && !model.menuBarPlatformSingleOptions.contains(where: { $0.id == model.menuBarQuotaSelection })
                        && !model.menuBarIndividualWindowOptions.contains(where: { $0.id == model.menuBarQuotaSelection }) {
                        Text("Pinned quota unavailable").tag(model.menuBarQuotaSelection)
                    }
                }

                Text(model.menuBarQuotaDescription(for: model.menuBarQuotaSelection))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if model.menuBarQuotaSelection == MonitorModel.menuBarRotationPreset {
                    MenuBarRotationSettings(model: model)
                }

                Toggle("Style Percentages By Pace", isOn: $model.menuBarPaceFont)
                Text("Bold when usage is running fast for the quota window, lighter when it is running slow.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Menu Bar Mark", selection: $model.menuBarMarkStyle) {
                    ForEach(MenuBarMarkStyle.allCases) { Text($0.title).tag($0) }
                }
            } header: {
                Eyebrow("MENU BAR")
            } footer: {
                Text("Match Provider follows each platform's Logo Style." + sentenceGap
                     + "Light/Dark and Colour override it for the menu bar only, leaving the Docked Bar and sidebar on whatever you set on Logo Style.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent {
                    // Owner 2026-10-08: the preview showed only what the menu
                    // bar draws.  The sentence under it stayed in the control,
                    // where it read as part of the preview rather than as an
                    // explanation of what is about to appear above it.
                    HStack(spacing: 4) {
                        if model.menuBarStyle != .percentOnly {
                            let previewKey = model.menuBarTargetSnapshot?.window.canonicalProviderKey ?? "auto"
                            PlatformLogo(providerKey: previewKey,
                                         size: 14,
                                         style: model.markStyle(for: previewKey))
                        }
                        if model.menuBarStyle != .symbolOnly {
                            pacePreview
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Menu Bar Preview")
                } label: {
                    Text("Preview")
                }
                Text("This is what appears in your menu bar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Floating On-Screen PiP Widget", isOn: $model.isPipEnabled)
                    .help("Keep selected quotas in a compact floating HUD widget on top of all windows.")
                    .accessibilityLabel("Floating On-Screen PiP Widget")

                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Toggle("Open PiP when a quota runs low", isOn: $model.pipOpenWhenLow)
                        .help("When a quota drops to the threshold, add that platform to the PiP HUD and open it if it is closed.")
                        .accessibilityLabel("Open PiP when a quota runs low")
                    if model.pipOpenWhenLow {
                        Picker("Low quota threshold", selection: $model.pipLowThresholdPercent) {
                            ForEach(PipLowQuota.thresholdChoices, id: \.self) { value in
                                Text("\(value)%").tag(value)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 88)
                        .accessibilityLabel("Low quota threshold")
                    }
                }

                if model.isPipEnabled {
                    VStack(alignment: .leading, spacing: 6) {
                        // Owner 2026-10-10: the HUD should be able to be white,
                        // black, or tinted to the accent -- and each choice has to
                        // bring its own text ink and logo variants with it, which
                        // is why this is a background rather than a tint slider.
                        Picker("PiP Background", selection: $model.pipBackground) {
                            ForEach(PipBackground.allCases) { choice in
                                Text(choice.title).tag(choice)
                            }
                        }
                        .pickerStyle(.segmented)
                        .help(model.pipBackground.detail)
                        .accessibilityLabel("PiP background")

                        Text(model.pipBackground.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        // Owner 2026-11-27: choose which logo the PiP draws.
                        // Automatic keeps the shipped background-following
                        // behaviour; the other two pin it.
                        Picker("PiP Logos", selection: $model.pipLogoStyle) {
                            ForEach(PipLogoStyle.allCases) { choice in
                                Text(choice.title).tag(choice)
                            }
                        }
                        .pickerStyle(.segmented)
                        .help(model.pipLogoStyle.detail)
                        .accessibilityLabel("PiP logos")

                        Text(model.pipLogoStyle.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        // Owner 2026-10-28: the name is the first thing the
                        // width ladder drops, and the room it takes is worth
                        // more to the meters.  Off by default.
                        Toggle("Show Provider Names In PiP", isOn: $model.pipShowProviderNames)
                            .help("Print the platform name beside its logo in the PiP HUD." + sentenceGap + "Off keeps that room for the meters.")
                            .accessibilityLabel("Show Provider Names In PiP")

                        Text("Pinned Quotas (Default: Lowest 2 Remaining)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text("Drag to reorder options." + sentenceGap + "Pinned quotas appear in the PiP widget in this order.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        PipOptionsReorderList(model: model)
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Eyebrow("Picture-in-Picture (PiP)")
            } footer: {
                Text("A tiny on-screen HUD stays on top of all windows so you are aware of critical quotas in real time.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var pacePreview: some View {
        let parts = model.menuBarPercentageParts
        return HStack(spacing: 0) {
            if parts.isEmpty {
                Text("—")
            }
            ForEach(parts.indices, id: \.self) { index in
                if index > 0 { Text(" / ") }
                Text(parts[index].text)
                    .fontWeight(parts[index].pace == .usingFast ? .bold
                                : parts[index].pace == .usingSlowly ? .light : .regular)
            }
        }
        .font(.subheadline.monospacedDigit())
    }

}

private struct MenuBarRotationSettings: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        Stepper(value: $model.menuBarRotationInterval, in: MonitorModel.menuBarRotationRange) {
            LabeledContent("Time Per Quota", value: "\(model.menuBarRotationInterval) sec")
        }
        DisclosureGroup("Choose Quotas (\(model.menuBarRotationEntries.count) selected)") {
            let options = model.menuBarRotationOptions
            if options.isEmpty {
                Text("No current quota readings.")
                    .foregroundStyle(.secondary)
            }
            ForEach(options) { option in
                Toggle(option.label, isOn: Binding(
                    get: { model.menuBarRotationEntries.contains { $0.id == option.id } },
                    set: { model.setMenuBarRotationEntry(option, enabled: $0) }
                ))
            }
        }
    }
}


private struct PipRowDropDelegate: DropDelegate {
    let targetRow: DisplaySection
    @Binding var draggedRowId: String?
    let model: MonitorModel

    func dropEntered(info: DropInfo) {
        guard let dragged = draggedRowId, dragged != targetRow.id else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            model.movePipRow(fromId: dragged, toId: targetRow.id)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedRowId = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}

struct PipOptionsReorderList: View {
    @ObservedObject var model: MonitorModel
    @State private var draggedRowId: String?

    var body: some View {
        VStack(spacing: 3) {
            ForEach(model.orderedPipDisplaySections()) { row in
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .help("Drag to Reorder")
                        .accessibilityHidden(true)
                    PlatformLogo(providerKey: row.id, size: 14,
                                 style: model.glanceMarkStyle(for: row.id),
                                 iconHint: row.poolKey == nil ? row.section.iconHint : nil)
                    Toggle(row.title, isOn: Binding(
                        get: { model.pipPinnedRowIds.contains(row.id) },
                        set: { checked in
                            if checked {
                                model.pipPinnedRowIds.insert(row.id)
                            } else {
                                model.pipPinnedRowIds.remove(row.id)
                            }
                        }
                    ))
                    Spacer()
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(draggedRowId == row.id ? Theme.accent.opacity(0.12) : Color.clear)
                )
                .contentShape(Rectangle())
                .onDrag {
                    draggedRowId = row.id
                    return NSItemProvider(object: row.id as NSString)
                }
                .onDrop(of: [UTType.text], delegate: PipRowDropDelegate(
                    targetRow: row,
                    draggedRowId: $draggedRowId,
                    model: model
                ))
            }
        }
    }
}

// MARK: - Platforms & Sources

/// The merged Platforms + Sources & Fleet settings page (owner, 2026-11-27).
///
/// One provider roster carries order, dashboard visibility, per-provider
/// reading setup, and per-source ranking; machine-level plumbing, push, and
/// pull keep their own sections below.  The two old pages answered different
/// questions about the same provider and duplicated its controls with two
/// same-looking switches that meant different things; here the roster's one
/// switch always means dashboard visibility, and "stop reading" is a named
/// control inside the provider's own detail.
struct SettingsPlatformsAndSourcesPage: View {
    @ObservedObject var model: MonitorModel

    // Fleet draft state.  One struct owns all of it:  the dirty tracking and
    // the empty-endpoint deadlock guard read these together, and splitting
    // them across child views would break both.
    @State private var syncEndpoint = ""
    @State private var syncToken = ""
    @State private var syncFormat: QuotaSyncFormat = .usageMonitorV2
    @State private var pushing = false
    @State private var pushMessage: String?
    @State private var pushSucceeded = false

    @State private var pullEndpoint = ""
    @State private var pullToken = ""
    /// Draft on/off state for the two fleet groups.  Turning a group on only
    /// unlocks its fields; the setting itself is committed by the group's
    /// Save button, so an empty endpoint can never deadlock the toggle.
    @State private var pushEnabled = false
    @State private var pullEnabled = false
    @State private var pulling = false
    @State private var reauthorizingPush = false
    @State private var reauthorizingPull = false
    @State private var pullMessage: String?
    @State private var pullSucceeded = false
    @State private var confirmingForgetPush = false
    @State private var confirmingForgetRead = false
    @State private var allowingClaude = false
    @State private var claudeConsentMessage: String?
    @State private var claudeConsentSucceeded = false

    /// Providers whose detail is expanded.  A row that carries a blocking
    /// problem (consent, chiefly) starts expanded, so the fix shows without
    /// hunting; the old page kept that button always visible.
    @State private var expandedProviders: Set<String> = []
    @State private var draggedProviderKey: String?
    /// The row the hidden Option+Command arrow shortcuts act on.  A tap sets
    /// it; VoiceOver rows move themselves through custom actions, and the
    /// context menu covers pointer users who skipped the tap.
    @State private var selectedProviderKey: String?

    private var pushDirty: Bool {
        pushEnabled != model.syncEnabled || syncEndpoint != model.syncEndpoint || syncFormat != model.syncFormat || !syncToken.isEmpty
    }
    private var pullDirty: Bool {
        pullEnabled != model.serverEnabled || pullEndpoint != model.endpoint || !pullToken.isEmpty
    }

    private var dashboardURL: URL? {
        guard let url = URL(string: model.endpoint),
              let scheme = url.scheme, let host = url.host() else { return nil }
        return URL(string: "\(scheme)://\(host)")
    }

    var body: some View {
        SettingsPage {
            providersSection
            thisMacSection
            shareSection
            pullSection
            setupGuideSection
        }
        .onAppear {
            syncEndpoint = model.syncEndpoint
            syncFormat = model.syncFormat
            pullEndpoint = model.endpoint
            pushEnabled = model.syncEnabled
            pullEnabled = model.serverEnabled
            expandedProviders.formUnion(claudeConsentKeys)
        }
        // Consent can arrive after the page opens — `refreshSavedTokenStates`
        // answers on the async path — so a row that starts blocking later
        // opens with its fix showing, exactly as it would have on appear
        // (Kody finding, 2026-11-27).
        .onChange(of: model.consentNeeded) { _, _ in
            expandedProviders.formUnion(claudeConsentKeys)
        }
        .task { await model.refreshSavedTokenStates() }
        .onChange(of: model.syncEnabled) { _, newValue in pushEnabled = newValue }
        .onChange(of: model.serverEnabled) { _, newValue in pullEnabled = newValue }
        .background {
            // Keyboard equivalents for the drag, kept from the old Platforms
            // page and installed exactly once:  duplicating them per row
            // would fire each shortcut twice.
            VStack {
                Button("") { moveSelected(by: -1) }
                    .keyboardShortcut(.upArrow, modifiers: [.option, .command])
                Button("") { moveSelected(by: 1) }
                    .keyboardShortcut(.downArrow, modifiers: [.option, .command])
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    // MARK: Providers roster

    private var claudeConsentKeys: Set<String> {
        Set(model.consentNeeded.filter { $0 == "anthropic" || $0 == "claude" })
    }

    /// One canonical roster: every provider a reader knows about plus every
    /// platform a live section reports, in the owner's platform order, with
    /// never-ordered keys appended in reader order.  The old Platforms page
    /// listed live sections only — empty before the first read — and the old
    /// Sources list ordered by `ReaderStatus`, so a newly added provider
    /// could exist on one page and miss the other.
    private var rosterKeys: [String] {
        var keys: [String] = []
        var seen = Set<String>()
        for candidate in ReaderStatus.current.map(\.providerKey) where !seen.contains(candidate) {
            seen.insert(candidate)
            keys.append(candidate)
        }
        for key in model.sections.map(\.providerKey) where !seen.contains(key) {
            seen.insert(key)
            keys.append(key)
        }
        guard !model.platformOrder.isEmpty else { return keys }
        let ordered = model.platformOrder.filter(seen.contains)
        return ordered + keys.filter { !ordered.contains($0) }
    }

    private func rosterLabel(for providerKey: String) -> String {
        if let live = model.sections.first(where: { $0.providerKey == providerKey })?.providerLabel {
            return live
        }
        return ReaderStatus.current.first { $0.providerKey == providerKey }?.label ?? providerKey
    }

    private func reader(for providerKey: String) -> ReaderStatus? {
        ReaderStatus.current.first { $0.providerKey == providerKey }
    }

    private func needsConsent(_ providerKey: String) -> Bool {
        claudeConsentKeys.contains(providerKey)
    }

    /// Whether a row has anything to open.  Plain rows render no chevron and
    /// never expand, so the roster stays scannable; expansion is an offer,
    /// not a tab stop.
    private func hasDetail(_ providerKey: String) -> Bool {
        if needsConsent(providerKey) { return true }
        if let optionalReaderID = reader(for: providerKey)?.optionalReaderID { return true }
        return model.availableSources(for: providerKey).count > 1
    }

    private var providersSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rosterKeys.enumerated()), id: \.element) { index, providerKey in
                    rosterRow(providerKey, position: index + 1, total: rosterKeys.count)
                    if index < rosterKeys.count - 1 {
                        Divider()
                            .padding(.leading, 40)
                    }
                }
                HStack {
                    Spacer()
                    // The one visible secondary control: the drag handle is
                    // primary, and reset belongs out of the row flow.
                    Button("Reset Default Order") { model.resetPlatformOrder() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .help("Reset Default Order")
                        .accessibilityLabel("Reset Default Order")
                }
                .padding(.top, 4)
            }
        } header: {
            Eyebrow("PROVIDERS")
        } footer: {
            Text("Drag rows to set the order every surface uses — the Console cards, the Docked Bar, and the menu bar." + sentenceGap
                 + "A switch hides a platform from the dashboard without stopping its refreshes." + sentenceGap
                 + "Most plans read the sign-in already on this Mac; open a provider's detail for its reader switch, setup, and sources.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func rosterRow(_ providerKey: String, position: Int, total: Int) -> some View {
        let label = rosterLabel(for: providerKey)
        let visible = model.isProviderVisible(providerKey)
        let reader = reader(for: providerKey)
        let issue = model.issues[providerKey]
        let optionalEnabled = reader?.optionalReaderID.map(model.isOptionalQuotaReaderEnabled) ?? true
        let sectionHasWindows = !(model.sections.first { $0.providerKey == providerKey }?.windows.isEmpty ?? true)
        let healthy = optionalEnabled && issue == nil && sectionHasWindows
        let expanded = expandedProviders.contains(providerKey)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .help("Drag to Reorder")
                    .accessibilityHidden(true)
                PlatformLogo(providerKey: providerKey, size: 16,
                             style: model.markStyle(for: providerKey))
                VStack(alignment: .leading, spacing: 1) {
                    Text(label)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(visible ? Theme.ink : Color.secondary)
                        .lineLimit(1)
                    rowCaption(providerKey: providerKey, reader: reader,
                               issue: issue, optionalEnabled: optionalEnabled)
                }
                // The tap lives on the label area only, so a flip of the
                // visibility switch never also expands or collapses the
                // detail (Kody finding, 2026-11-27).
                .contentShape(Rectangle())
                .onTapGesture {
                    selectedProviderKey = providerKey
                    if hasDetail(providerKey) {
                        toggleDetail(providerKey, expanded: expanded)
                    }
                }
                if hasDetail(providerKey) {
                    Button {
                        toggleDetail(providerKey, expanded: expanded)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.borderless)
                    .help(expanded ? "Hide \(label) Detail" : "Show \(label) Detail")
                    .accessibilityLabel(expanded ? "Hide \(label) Detail" : "Show \(label) Detail")
                }
                Spacer(minLength: 8)
                // The glyph column is fixed so every switch on the page lands
                // at the same x.  Hidden and reader-off rows already say why;
                // the glyph would only repeat them.
                if visible && optionalEnabled {
                    Image(systemName: healthy ? "checkmark.circle" : "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(healthy ? Theme.success : Theme.warning)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                } else {
                    Color.clear.frame(width: 16, height: 12)
                }
                Toggle("", isOn: Binding(
                    get: { model.isProviderVisible(providerKey) },
                    set: { model.setProviderVisible($0, providerKey: providerKey) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .help(visible ? "Hide \(label) from the dashboard" : "Show \(label) in the dashboard")
                    .accessibilityLabel(visible ? "Hide \(label) from the dashboard" : "Show \(label) in the dashboard")
            }
            .padding(.vertical, 5)
            .onDrag {
                draggedProviderKey = providerKey
                return NSItemProvider(object: providerKey as NSString)
            }
            .onDrop(of: [UTType.text], delegate: ProviderRosterDropDelegate(
                targetKey: providerKey,
                draggedKey: $draggedProviderKey,
                onMove: { moveProvider($0, onto: $1) }))
            .contextMenu {
                Button("Move Up") { moveProviderUp(providerKey) }
                    .disabled(providerKey == rosterKeys.first)
                Button("Move Down") { moveProviderDown(providerKey) }
                    .disabled(providerKey == rosterKeys.last)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(label), position \(position) of \(total)")
            // The named actions are VoiceOver's equivalent of the drag and
            // the context menu — the old page's visible arrow buttons, kept
            // operable without a pointer.  The detail toggle only exists on
            // rows with something to open, so a plain row never offers a
            // no-op action (Kody finding, 2026-11-27).
            .accessibilityAction(named: Text("Move Up")) { moveProviderUp(providerKey) }
            .accessibilityAction(named: Text("Move Down")) { moveProviderDown(providerKey) }
            .modifier(DetailToggleAccessibilityAction(
                hasDetail: hasDetail(providerKey),
                title: expanded ? "Hide Detail" : "Show Detail",
                action: { toggleDetail(providerKey, expanded: expanded) }))
            if expanded, hasDetail(providerKey) {
                providerDetail(providerKey, reader: reader)
                    .padding(.leading, 40)
                    .padding(.bottom, 6)
            }
        }
    }

    private func toggleDetail(_ providerKey: String, expanded: Bool) {
        if expanded {
            expandedProviders.remove(providerKey)
        } else {
            expandedProviders.insert(providerKey)
        }
    }

    /// The caption under the provider name, in priority order: the problem
    /// first, the off state second, then what the provider reads from.  A
    /// multi-source provider gets a summary that also hints there is a
    /// detail to open — no badge, no chip, one line.
    @ViewBuilder
    private func rowCaption(providerKey: String, reader: ReaderStatus?,
                            issue: String?, optionalEnabled: Bool) -> some View {
        if let issue {
            Text(issue)
                .font(.caption)
                .foregroundStyle(Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if !optionalEnabled {
            Text("Quota reads are off for this provider.")
                .font(.caption)
                .foregroundStyle(Color.secondary)
        } else {
            let sources = model.availableSources(for: providerKey)
            let preferred = sources.first { !model.disabledSources.contains($0) }
            Group {
                if sources.count > 1, let preferred {
                    Text("\(sources.count) sources · prefers \(preferred)")
                } else if let reader {
                    Text(reader.source)
                        .help(reader.optionalReaderID == "alibaba-token-plan" ? AlibabaTokenPlanHelp.tooltip : "")
                } else {
                    Text("Local readings")
                }
            }
            .font(.caption)
            .foregroundStyle(Color.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
    }

    @ViewBuilder
    private func providerDetail(_ providerKey: String, reader: ReaderStatus?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if needsConsent(providerKey) { claudeConsentControls }
            if let optionalReaderID = reader?.optionalReaderID {
                // The reader switch lives here under its own name, because
                // the roster switch means visibility.  Two same-looking
                // switches with different consequences was the merge's
                // reason to exist.
                HStack {
                    Text("Quota Reads On This Mac")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { model.isOptionalQuotaReaderEnabled(optionalReaderID) },
                        set: { model.setOptionalQuotaReaderEnabled($0, readerID: optionalReaderID) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .help(model.isOptionalQuotaReaderEnabled(optionalReaderID)
                              ? "Turn Off \(reader?.label ?? providerKey) Quota Reads"
                              : "Turn On \(reader?.label ?? providerKey) Quota Reads")
                        .accessibilityLabel("Read \(reader?.label ?? providerKey) Quota")
                }
                if optionalReaderID == "zcode" { ZAIQuotaSettingsView(controller: model.zAIQuotaSetup) }
                if optionalReaderID == "alibaba-token-plan" { AlibabaTokenPlanHelpView() }
                if optionalReaderID == "mimo-token-plan" { MiMoQuotaSettings(model: model) }
            }
            sourceRankDetail(for: providerKey)
        }
    }

    /// The provider's per-source enable + rank, shown only when more than
    /// one source was observed — the Dashboard page should not tease a
    /// control that has no effect.
    @ViewBuilder
    private func sourceRankDetail(for providerKey: String) -> some View {
        let sources = model.availableSources(for: providerKey)
        if sources.count > 1 {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Sources · Preferred First")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(sources.count) sources")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                ForEach(Array(sources.enumerated()), id: \.element) { index, source in
                    sourceRow(source: source, index: index, total: sources.count,
                              providerKey: providerKey)
                }
            }
        }
    }

    @ViewBuilder
    private func sourceRow(source: String, index: Int, total: Int, providerKey: String) -> some View {
        let enabled = !model.disabledSources.contains(source)
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(
                get: { enabled },
                set: { model.setSourceEnabled($0, source, for: providerKey) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help(enabled ? "Hide windows from \(source)" : "Show windows from \(source)")
                .accessibilityLabel(enabled ? "Hide windows from \(source)" : "Show windows from \(source)")

            Text(source)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(enabled ? Theme.ink : Color.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text("#\(index + 1)")
                .font(.system(.caption, design: .monospaced).weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .trailing)

            Button {
                model.moveSource(source, by: -1, for: providerKey)
            } label: {
                Image(systemName: "arrow.up").font(.system(size: 10))
            }
            .buttonStyle(.borderless)
            .disabled(index == 0)
            .help("Move \(source) up")
            .accessibilityLabel("Move \(source) up")

            Button {
                model.moveSource(source, by: 1, for: providerKey)
            } label: {
                Image(systemName: "arrow.down").font(.system(size: 10))
            }
            .buttonStyle(.borderless)
            .disabled(index == total - 1)
            .help("Move \(source) down")
            .accessibilityLabel("Move \(source) down")
        }
        .padding(.leading, 4)
    }

    // Roster order helpers

    /// Move within the roster the page displays, not within `platformOrder`
    /// or the live sections:  the roster adds readers a live section has
    /// never reported, and the model helpers would silently no-op or swap a
    /// different list than the one on screen (Seer finding, 2026-11-27).
    /// Committing the whole roster keeps `platformOrder` a faithful record
    /// of what the owner arranged.
    private func moveProviderUp(_ providerKey: String) {
        var keys = rosterKeys
        guard let index = keys.firstIndex(of: providerKey), index > 0 else { return }
        keys.swapAt(index, index - 1)
        model.platformOrder = keys
    }

    private func moveProviderDown(_ providerKey: String) {
        var keys = rosterKeys
        guard let index = keys.firstIndex(of: providerKey), index < keys.count - 1 else { return }
        keys.swapAt(index, index + 1)
        model.platformOrder = keys
    }

    /// Live reorder for the drag: move `dragged` onto `target` in the
    /// roster and commit the whole order, so `platformOrder` always
    /// describes what the roster shows.  `toOffset` alone serves both
    /// directions:  the `move(fromOffsets:toOffset:)` contract measures the
    /// destination against the array after the removal, so a downward drag
    /// inserts at the target, not after it (Kody finding, 2026-11-27).
    private func moveProvider(_ dragged: String, onto target: String) {
        var keys = rosterKeys
        guard let from = keys.firstIndex(of: dragged),
              let to = keys.firstIndex(of: target), from != to else { return }
        keys.move(fromOffsets: IndexSet(integer: from), toOffset: to)
        model.platformOrder = keys
    }

    private func moveSelected(by delta: Int) {
        guard let selectedProviderKey else { return }
        if delta < 0 { moveProviderUp(selectedProviderKey) }
        else { moveProviderDown(selectedProviderKey) }
    }

    // MARK: This Mac

    private var thisMacSection: some View {
        Section {
            HStack(spacing: 8) {
                Image(systemName: "laptopcomputer")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Machine Identity: \(QuotaPublisher.machineName)")
                        .font(.callout.weight(.semibold))
                    Text("Host: \(ProcessInfo.processInfo.hostName)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("Identified")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.secondary)
            }
            .padding(.vertical, 2)

            Toggle("Read Quotas From This Mac",
                   isOn: Binding(get: { model.localEnabled }, set: { model.setLocalEnabled($0) }))
            Toggle("Provider Checks", isOn: Binding(
                get: { model.providerChecksEnabled }, set: { model.setProviderChecksEnabled($0) }))
                .disabled(!model.localEnabled)
            Picker("Provider Check Interval", selection: $model.providerCheckCadence) {
                ForEach(SourceRefreshCadence.allCases) { cadence in
                    Text(cadence.title).tag(cadence)
                }
            }
            .disabled(!model.localEnabled || !model.providerChecksEnabled)
            Toggle("Codex Session File Checks", isOn: Binding(
                get: { model.sessionFileChecksEnabled }, set: { model.setSessionFileChecksEnabled($0) }))
                .disabled(!model.localEnabled)
            Picker("Session File Check Interval", selection: $model.sessionFileCadence) {
                ForEach(SourceRefreshCadence.allCases) { cadence in
                    Text(cadence.title).tag(cadence)
                }
            }
            .disabled(!model.localEnabled || !model.sessionFileChecksEnabled)
        } header: {
            Eyebrow("THIS MAC")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Plan checks use the sign-in already on this Mac." + sentenceGap
                     + "Copilot uses your existing GitHub sign-in.")
                Text("Codex session checks read a file on this Mac." + sentenceGap
                     + "File checks do not upload or download on their own.")
                Text("Readings stay on this Mac so CodeCaps can share them with the apps you connect.")
                if let widgetSharingError = model.widgetSharingError {
                    Text(widgetSharingError).foregroundStyle(Theme.warning)
                }
                if let handoffError = model.handoffError {
                    Text(handoffError).foregroundStyle(Theme.warning)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The consent step, shown only when macOS explicitly refuses the
    /// `security` read the refresh loop makes.  The button runs that same
    /// `security` read without a short deadline, so the panel macOS shows,
    /// and the Always Allow answered in it, apply to the program the loop
    /// reads as.  Only Claude's detail carries it:  an interactive sign-in
    /// failure from any other reader (Antigravity, for one) also lands in
    /// consentNeeded, and its fix is signing in to that provider, not
    /// granting macOS permission to read Claude Code's saved login
    /// (owner, 2026-11-27).
    @ViewBuilder
    private var claudeConsentControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Button("Allow Access To Claude Code") {
                    allowingClaude = true
                    claudeConsentMessage = nil
                    Task {
                        defer { allowingClaude = false }
                        let (ok, message) = await model.allowClaudeCodeAccess()
                        claudeConsentSucceeded = ok
                        claudeConsentMessage = message
                    }
                }
                .disabled(allowingClaude)
                .help("Allow Access To Claude Code")
                .accessibilityLabel("Allow Access To Claude Code")
                .accessibilityHint("Asks macOS once for permission to read Claude Code's saved login.")
                if allowingClaude {
                    ProgressView().controlSize(.small)
                }
            }
            Text("macOS will ask once." + sentenceGap + "Choose Always Allow.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let claudeConsentMessage {
                Text(claudeConsentMessage)
                    .font(.caption)
                    .foregroundStyle(claudeConsentSucceeded ? Theme.success : Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 2)
    }

    // MARK: Share This Mac

    private var shareSection: some View {
        Section {
            Toggle("Push Quotas to a Server", isOn: Binding(
                get: { pushEnabled },
                set: { newValue in
                    pushEnabled = newValue
                    if !newValue { model.disableSync() }
                }))
            TextField("Push Endpoint", text: $syncEndpoint,
                      prompt: Text("https://usage.example.com/api/ingest/usage"))
                .disabled(!pushEnabled)
                .onSubmit(savePush)
            SecureField("Push Token", text: $syncToken,
                        prompt: Text(model.hasSavedSyncToken ? "Saved in Keychain" : "Push Token"))
                .disabled(!pushEnabled)
                .onSubmit(savePush)
            Picker("Payload Format", selection: $syncFormat) {
                ForEach(QuotaSyncFormat.allCases) { Text($0.title).tag($0) }
            }
            .disabled(!pushEnabled)

            if pushDirty {
                Text("Unsaved changes").font(.caption).foregroundStyle(Theme.warning)
            }
            HStack(spacing: 10) {
                if model.syncTokenState.needsReauthorization {
                    Button("Re-Authorize Saved Token") {
                        reauthorizingPush = true
                        pushMessage = nil
                        Task {
                            defer { reauthorizingPush = false }
                            let (ok, message) = await model.reauthorizeSyncToken()
                            pushSucceeded = ok
                            pushMessage = message
                        }
                    }
                    .disabled(reauthorizingPush)
                    .help("Re-Authorize Saved Token")
                    .accessibilityLabel("Re-Authorize Saved Token")
                }
                if model.hasSavedSyncToken {
                    Button("Forget Push Token", role: .destructive) {
                        confirmingForgetPush = true
                    }
                    .help("Forget Push Token")
                    .accessibilityLabel("Forget Push Token")
                    .confirmationDialog("Forget the saved push token?",
                                        isPresented: $confirmingForgetPush, titleVisibility: .visible) {
                        Button("Forget Push Token", role: .destructive) {
                            Task {
                                do {
                                    try await model.forgetSyncServer()
                                    syncToken = ""
                                    pushSucceeded = true
                                    pushMessage = "Push token removed."
                                } catch {
                                    pushSucceeded = false
                                    pushMessage = error.localizedDescription
                                }
                            }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("CodeCaps will stop pushing quotas until a new token is saved." + sentenceGap + "The token is removed from your Keychain.")
                    }
                }
                Spacer()
                if pushing { ProgressView().controlSize(.small) }
                CommitButton(title: "Save & Push Now", prominent: pushDirty, action: savePush)
                    .disabled(!pushEnabled || pushing)
            }
            if let pushMessage {
                Text(pushMessage)
                    .font(.caption)
                    .foregroundStyle(pushSucceeded ? Theme.success : Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Eyebrow("SHARE THIS MAC")
                    Spacer()
                    Text(model.lastSyncTime.map { "Pushed \($0.formatted(date: .omitted, time: .shortened))" } ?? "Never pushed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                }
                // The last push failure lives with the group that owns it, so a
                // token the server rejects is visible without pressing anything.
                if model.syncTokenState.needsReauthorization {
                    ReauthorizeCaption()
                }
                if let pushError = model.lastSyncError {
                    Text("Last push failed." + sentenceGap + pushError)
                        .font(.caption)
                        .foregroundStyle(Theme.danger)
                        .textCase(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } footer: {
            Text("The Push Token is stored in your Keychain, never in a preference file.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func savePush() {
        pushing = true
        pushMessage = nil
        Task {
            defer { pushing = false }
            do {
                try await model.saveSyncSettings(enabled: pushEnabled,
                                                 endpoint: syncEndpoint,
                                                 token: syncToken,
                                                 format: syncFormat)
                let (ok, message) = await model.testAndPushSync(endpoint: syncEndpoint,
                                                                token: syncToken,
                                                                format: syncFormat)
                syncToken = ""
                pushSucceeded = ok
                pushMessage = message
            } catch {
                pushSucceeded = false
                pushMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    // MARK: Other Devices

    private var pullSection: some View {
        Section {
            Toggle("Show Other Machines' Quotas", isOn: Binding(
                get: { pullEnabled },
                set: { newValue in
                    pullEnabled = newValue
                    if !newValue { model.disableServerPull() }
                }))
            TextField("Quota Endpoint", text: $pullEndpoint,
                      prompt: Text("https://usage.example.com/api/quota-windows"))
                .disabled(!pullEnabled)
                .onSubmit(savePull)
            SecureField("Read Token", text: $pullToken,
                        prompt: Text(model.hasSavedToken ? "Saved in Keychain" : "Read Token"))
                .disabled(!pullEnabled)
                .onSubmit(savePull)

            if pullDirty {
                Text("Unsaved changes").font(.caption).foregroundStyle(Theme.warning)
            }
            HStack(spacing: 10) {
                if model.readTokenState.needsReauthorization {
                    Button("Re-Authorize Saved Token") {
                        reauthorizingPull = true
                        pullMessage = nil
                        Task {
                            defer { reauthorizingPull = false }
                            let (ok, message) = await model.reauthorizeReadToken()
                            pullSucceeded = ok
                            pullMessage = message
                        }
                    }
                    .disabled(reauthorizingPull)
                    .help("Re-Authorize Saved Token")
                    .accessibilityLabel("Re-Authorize Saved Token")
                }
                if model.hasSavedToken {
                    Button("Forget Read Token", role: .destructive) {
                        confirmingForgetRead = true
                    }
                    .help("Forget Read Token")
                    .accessibilityLabel("Forget Read Token")
                    .confirmationDialog("Forget the saved read token?",
                                        isPresented: $confirmingForgetRead, titleVisibility: .visible) {
                        Button("Forget Read Token", role: .destructive) {
                            Task {
                                do {
                                    try await model.forgetServer()
                                    pullToken = ""
                                    pullSucceeded = true
                                    pullMessage = "Read token removed."
                                } catch {
                                    pullSucceeded = false
                                    pullMessage = error.localizedDescription
                                }
                            }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("CodeCaps will stop showing other devices until a new token is saved." + sentenceGap + "The token is removed from your Keychain.")
                    }
                }
                Spacer()
                if pulling { ProgressView().controlSize(.small) }
                CommitButton(title: "Save & Fetch Now", prominent: pullDirty, action: savePull)
                    .disabled(!pullEnabled || pulling)
            }
            if let pullMessage {
                Text(pullMessage)
                    .font(.caption)
                    .foregroundStyle(pullSucceeded ? Theme.success : Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Eyebrow("OTHER DEVICES")
                    Spacer()
                    if let dashboardURL {
                        Button {
                            NSWorkspace.shared.open(dashboardURL)
                        } label: {
                            Label("Open Web Dashboard", systemImage: "arrow.up.right.square")
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .textCase(nil)
                        .help("Open Web Dashboard")
                        .accessibilityLabel("Open Web Dashboard")
                    }
                    Text(model.lastPullTime.map { "Pulled \($0.formatted(date: .omitted, time: .shortened))" } ?? "Never pulled")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                }
                if model.readTokenState.needsReauthorization {
                    ReauthorizeCaption()
                }
                if let pullError = model.serverError {
                    Text("Last pull failed." + sentenceGap + pullError)
                        .font(.caption)
                        .foregroundStyle(Theme.danger)
                        .textCase(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } footer: {
            Text("Refreshes every 5 minutes while CodeCaps is running.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func savePull() {
        pulling = true
        pullMessage = nil
        Task {
            defer { pulling = false }
            do {
                try await model.saveConnection(local: model.localEnabled,
                                               server: pullEnabled,
                                               endpoint: pullEndpoint,
                                               token: pullToken)
                let (ok, message) = await model.testPullConnection(endpoint: pullEndpoint, token: pullToken)
                pullToken = ""
                pullSucceeded = ok
                pullMessage = message
            } catch {
                pullSucceeded = false
                pullMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    // MARK: Setup Guide

    /// Reference material, so it sits at the foot:  the page leads with its
    /// namesake content and owners who need the guide will find it either way.
    private var setupGuideSection: some View {
        Section {
            Link("Setup & Data Guide", destination: URL(string: "https://codecaps.simplewithus.com/setup.html")!)
            Text("Turn on this Mac, sharing, and other devices separately.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Eyebrow("SETUP & DATA GUIDE")
        }
    }
}

/// Shown under a group's header when a token is on file that this build cannot
/// read.  Plain words, because the alternative the owner actually met was a
/// pull that failed with nothing to act on.
private struct ReauthorizeCaption: View {
    var body: some View {
        Text("This build cannot read the saved token yet." + sentenceGap
             + "Re-authorize it, or paste the token again.")
            .font(.caption)
            .foregroundStyle(Theme.warning)
            .textCase(nil)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Live reflow for the roster drag, on the `PipOptionsReorderList` pattern:
/// onDrag/onDrop with a drop delegate, which works inside a grouped Form
/// where `List.onMove`'s drop indicator does not.
/// The detail toggle as a named VoiceOver action, offered only on rows that
/// have something to open — plain rows must not advertise a no-op.
private struct DetailToggleAccessibilityAction: ViewModifier {
    let hasDetail: Bool
    let title: String
    let action: () -> Void

    func body(content: Content) -> some View {
        Group {
            if hasDetail {
                content.accessibilityAction(named: Text(title)) { action() }
            } else {
                content
            }
        }
    }
}

/// Live reflow for the roster drag, on the `PipOptionsReorderList` pattern:
/// onDrag/onDrop with a drop delegate, which works inside a grouped Form
/// where `List.onMove`'s drop indicator does not.
private struct ProviderRosterDropDelegate: DropDelegate {
    let targetKey: String
    @Binding var draggedKey: String?
    let onMove: (String, String) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragged = draggedKey, dragged != targetKey else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            onMove(dragged, targetKey)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedKey = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}


/// Local quota readers, named by the credential they actually read.
struct ReaderStatus {
    let providerKey: String
    let label: String
    let source: String
    var optionalReaderID: String? = nil

    static let all: [ReaderStatus] = [
        ReaderStatus(providerKey: "anthropic", label: "Claude", source: "Claude Code credentials"),
        ReaderStatus(providerKey: "openai", label: "Codex", source: "Codex CLI credentials"),
        ReaderStatus(providerKey: "google-antigravity", label: "Antigravity", source: "Antigravity app or CLI"),
        ReaderStatus(providerKey: "cursor", label: "Cursor", source: "Cursor app session"),
        ReaderStatus(providerKey: "github-copilot", label: "Copilot", source: "GitHub CLI sign-in"),
        ReaderStatus(providerKey: "grok", label: "Grok", source: "Grok CLI credentials"),
        ReaderStatus(providerKey: "grok-bot", label: "Grok Bot", source: "Cursor app session"),
        ReaderStatus(providerKey: "minimax", label: "MiniMax", source: "MiniMax CLI credentials"),
        ReaderStatus(providerKey: "kimi", label: "Kimi", source: "Kimi Code credentials", optionalReaderID: "kimi"),
        ReaderStatus(providerKey: "zcode", label: "Z.ai / ZCode", source: "ZCode credentials", optionalReaderID: "zcode"),
        ReaderStatus(providerKey: "alibaba-token-plan", label: "Alibaba Token Plan", source: "Bailian CLI console sign-in", optionalReaderID: "alibaba-token-plan"),
        ReaderStatus(providerKey: "alibaba-coding-plan", label: "Alibaba Coding Plan (Qwen Code)", source: "Bailian CLI console sign-in", optionalReaderID: "alibaba-coding-plan"),
        ReaderStatus(providerKey: "mimo-token-plan", label: "Xiaomi MiMo Token Plan", source: "MiMo Token Plan key", optionalReaderID: "mimo-token-plan"),
        ReaderStatus(providerKey: "opencode-go", label: "OpenCode Go", source: "OpenCode CLI sign-in", optionalReaderID: "opencode-go"),
    ]

    /// Built-in rows plus one row per declarative endpoint plugin found in
    /// the Plugins folder, so a plugin subscription can be toggled in
    /// Settings without a CodeCaps update.
    static var current: [ReaderStatus] {
        all + EndpointPluginLoader.loadCached().map { descriptor in
            ReaderStatus(providerKey: descriptor.providerKey, label: descriptor.displayName,
                         source: "Endpoint plugin", optionalReaderID: descriptor.id)
        }
    }
}

// MARK: - Appearance

/// The accent swatches.  A swatch shows the colour rather than naming it,
/// because the choice is "which colour" and a list of six names is six rows of
/// something the owner has to read to find the one they want.
private struct AccentPicker: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        HStack(spacing: 8) {
            Text("Accent")
                .font(.callout)
            ForEach(AccentChoice.allCases) { choice in
                // A real Button: a tap gesture on a shape is invisible to
                // keyboard focus and VoiceOver control search (Slice 4).
                // The swatch stays 18pt; the hit area is 28pt.
                Button { model.accent = choice } label: {
                    Circle()
                        .fill(Color(nsColor: NSColor(name: nil) {
                            $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                                ? NSColor(srgbRed: CGFloat((choice.darkHex >> 16) & 0xFF) / 255,
                                          green: CGFloat((choice.darkHex >> 8) & 0xFF) / 255,
                                          blue: CGFloat(choice.darkHex & 0xFF) / 255, alpha: 1)
                                : NSColor(srgbRed: CGFloat((choice.lightHex >> 16) & 0xFF) / 255,
                                          green: CGFloat((choice.lightHex >> 8) & 0xFF) / 255,
                                          blue: CGFloat(choice.lightHex & 0xFF) / 255, alpha: 1)
                        }))
                        .frame(width: 18, height: 18)
                        .overlay(
                            Circle().strokeBorder(.primary.opacity(model.accent == choice ? 1 : 0),
                                                  lineWidth: model.accent == choice ? 2 : 0)
                        )
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(choice.title)
                .accessibilityLabel(choice.title)
                .accessibilityAddTraits(model.accent == choice ? [.isSelected, .isButton] : [.isButton])
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

struct SettingsAppearancePage: View {
    @ObservedObject var model: MonitorModel

    /// Assembled as a `String` before `Text`.  A chain of `+` inside the view
    /// builder has to consider both `String.+` and `Text.+`, and that search
    /// exceeds the type checker's time budget.
    private var footerCopy: String {
        let system: String = "System is the default."
        let theme: String = "Light and Dark ignore your Mac's setting."
        let logos: String = "Accent on Platform Logos is off by default, because a logo in your accent colour stops looking like the provider it stands for."
        let pacing: String = "Dynamic Pacing Highlights variably tints percentage pills greener when under cap pace and redder when burning quota faster than elapsed time."
        return [system, theme, logos, pacing].joined(separator: sentenceGap)
    }

    var body: some View {
        SettingsPage {
            Section {
                Picker("Theme", selection: $model.appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("Theme")
                .accessibilityLabel("Theme")

                AccentPicker(model: model)

                Toggle("Accent on Platform Logos", isOn: $model.glanceLogosFollowAccent)
                    .help("Draws the Glance popover's platform logos in your accent colour instead of their own brand colours.")
                    .accessibilityLabel("Accent on Platform Logos")

                Toggle("High Contrast", isOn: $model.highContrast)
                    .help("Stronger surfaces, borders and greys, for a display where the soft defaults fall together.")
                    .accessibilityLabel("High Contrast")

                Toggle("Dynamic Pacing Highlights", isOn: $model.pacingColorHighlights)
                    .help("Tints percentage pills greener when under cap pace and redder when burning quota faster than time elapsed.")
                    .accessibilityLabel("Dynamic Pacing Highlights")
            } footer: {
                Text(footerCopy)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Logo Style

struct SettingsLogoStylePage: View {
    @ObservedObject var model: MonitorModel

    private var orderedKeys: [String] {
        if model.displaySections.isEmpty {
            // Derive the pre-read fallback from the reader list so a new
            // provider cannot be silently missing from this page.
            return ReaderStatus.current.map(\.providerKey)
        }
        let live = Set(model.displaySections.map(\.id))
        let stored = model.platformOrder.filter(live.contains)
        let unsorted = live.filter { !stored.contains($0) }.sorted()
        let canonical = model.displaySections.map(\.id)
        let orderedUnsorted = unsorted.sorted {
            let left = canonical.firstIndex(of: $0) ?? 0
            let right = canonical.firstIndex(of: $1) ?? 0
            return left < right
        }
        return stored + orderedUnsorted
    }

    private func label(for rowId: String) -> String {
        if let match = model.displaySections.first(where: { $0.id == rowId }) {
            return match.title
        }
        // Built-in rows only here: this label is resolved per row, and the
        // plugin-inclusive list reads the Plugins folder from disk.
        if let reader = ReaderStatus.all.first(where: { $0.providerKey == rowId }) {
            return reader.label
        }
        switch rowId {
        case "claude", "anthropic": return "Claude Code"
        case "cursor": return "Cursor"
        case "codex", "openai": return "Codex"
        case "gemini": return "Gemini"
        case "antigravity", "google-antigravity": return "Antigravity"
        case "grok": return "Grok"
        case "xai", "x-ai": return "xAI"
        case "grok-bot": return "Grok Bot"
        case "minimax": return "MiniMax"
        default: return rowId.capitalized
        }
    }

    var body: some View {
        SettingsPage {
            Section {
                ForEach(orderedKeys, id: \.self) { providerKey in
                    row(for: providerKey)
                }
            } header: {
                Eyebrow("PROVIDER MARKS")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Standard keeps the brand colors." + sentenceGap
                         + "Light/Dark shows a single silhouette that picks up the surface color, which reads on any menu bar tint." + sentenceGap
                         + "Custom replaces the bundled mark with a file you choose.")
                    Text("For custom marks, choose Color Version to preserve full-color artwork or Light/Dark Version for adaptive monochrome." + sentenceGap
                         + "An optional dark appearance variant can also be supplied.")
                    Text("Custom files are stored in ~/Library/Application Support/CodeCaps/CustomMarks/.")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func row(for providerKey: String) -> some View {
        let style = model.markStyle(for: providerKey)
        let customURL = model.customMarkURL(for: providerKey, isDarkMode: false)
        let customDarkURL = model.customMarkURL(for: providerKey, isDarkMode: true)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                PlatformLogo(providerKey: providerKey, size: 18, style: style)
                Text(label(for: providerKey))
                    .font(.subheadline.weight(.medium))
                Spacer()
                Picker("", selection: Binding(
                    get: { model.markStyle(for: providerKey) },
                    set: { model.setMarkStyle($0, for: providerKey) })) {
                    ForEach(MarkStyle.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 130)
                .help("Logo Style for \(label(for: providerKey))")
                .accessibilityLabel("Logo Style for \(label(for: providerKey))")
            }
            // Say it rather than let it look broken.  Codex, Cursor, Grok, Grok
            // Bot and MiniMax ship as single-colour marks, and the app renders
            // them as templates in every style so they never draw black on a
            // dark surface.  Choosing Standard for one of them therefore
            // changes nothing visible, which reads as the setting being broken
            // rather than as the artwork having no colour to keep.
            if style != .custom, PlatformLogoImage.isMonochromeMark(providerKey) {
                Text("Single-colour mark." + sentenceGap
                     + "Standard and Light/Dark look the same here, because this artwork has no brand colour to preserve.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if style == .custom {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Custom Logo Mode", selection: Binding(
                        get: { model.customMarkMode(for: providerKey) },
                        set: { model.setCustomMarkMode($0, for: providerKey) })) {
                        ForEach(CustomMarkMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 260)

                    HStack(spacing: 8) {
                        Text(customDarkURL == nil ? "Image:" : "Light Appearance:")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 105, alignment: .leading)
                        Button(customURL == nil ? "Choose File…" : "Replace…") {
                            pickCustom(for: providerKey, isDarkMode: false)
                        }
                        .buttonStyle(.bordered)
                        if let customURL {
                            Text(customURL.lastPathComponent)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button("Show In Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([customURL])
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            Button("Remove", role: .destructive) {
                                model.clearCustomMark(for: providerKey, isDarkMode: false)
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                    }

                    HStack(spacing: 8) {
                        Text("Dark Appearance:")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 105, alignment: .leading)
                        Button(customDarkURL == nil ? "Choose File (Optional)…" : "Replace Dark…") {
                            pickCustom(for: providerKey, isDarkMode: true)
                        }
                        .buttonStyle(.bordered)
                        if let customDarkURL {
                            Text(customDarkURL.lastPathComponent)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button("Show In Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([customDarkURL])
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            Button("Remove", role: .destructive) {
                                model.clearCustomMark(for: providerKey, isDarkMode: true)
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                    }
                }
                .padding(.leading, 28)
                .padding(.vertical, 4)
            }
        }
        .padding(.vertical, 2)
    }

    private func pickCustom(for providerKey: String, isDarkMode: Bool = false) {
        let panel = NSOpenPanel()
        let appearanceName = isDarkMode ? " (Dark Appearance)" : ""
        panel.title = "Choose a Mark for \(label(for: providerKey))\(appearanceName)"
        panel.allowedContentTypes = [.svg, .png, .pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            _ = model.setCustomMark(at: url, for: providerKey, isDarkMode: isDarkMode)
        }
    }
}

// MARK: - About

struct SettingsAboutPage: View {
    @ObservedObject var model: MonitorModel
    @ObservedObject var state: ConsoleState
    @ObservedObject private var updater = AppUpdater.shared

    private static let projectPage = URL(string: "https://github.com/Simple-With-Us/codecaps")!

    /// The owner's mark, drawn once and tinted per appearance.
    private struct AboutBrandMark: View {
        let size: CGFloat
        @Environment(\.colorScheme) private var colorScheme

        /// The owner's mark in colour on a transparent background, resolved
        /// through the same bundle the menu bar and PiP use.  The menu bar
        /// keeps the owner's own black template icon; this is the version that
        /// belongs inside the app.  Owner 2026-10-20: "transparent background
        /// when it is shown on the app like on the About page or settings.  For
        /// those versions the time dots and hand are dark."  Dark appearance
        /// keeps the off-white ground, because the needle and the dots are
        /// dark and would otherwise disappear against the page.
        static let asset: NSImage? = BrandMarkImage.asset

        var body: some View {
            Group {
                if let image = AboutBrandMark.asset {
                    Image(nsImage: image)
                        .resizable()
                        .renderingMode(.original)
                        .interpolation(.high)
                        .padding(size * 0.06)
                        .background {
                            // The needle and the dots are dark, so dark
                            // appearance needs a light ground for them or the
                            // mark reads as two empty rings.
                            if colorScheme == .dark {
                                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                                    .fill(BrandMarkImage.lightGround)
                            }
                        }
                } else {
                    // A last resort only.  The owner's artwork is a required
                    // bundled resource, and `BrandAssetTests` fails CI when
                    // the bundle stops carrying it, so this only ever keeps a
                    // mark on screen rather than an empty gap.
                    Image(systemName: "gauge.with.dots.needle.50percent")
                        .font(.system(size: size))
                        .foregroundStyle(Theme.accent)
                }
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
        }
    }

    private var pushingDetail: String {
        guard model.syncEnabled else { return "Off" }
        guard let host = URL(string: model.syncEndpoint)?.host() else { return "On" }
        return "On · \(host)"
    }
    private var pullingDetail: String {
        guard model.serverEnabled else { return "Off" }
        guard let host = URL(string: model.endpoint)?.host() else { return "On" }
        return "On · \(host)"
    }

    var body: some View {
        SettingsPage {
            Section {
                VStack(spacing: 6) {
                    // The owner's own mark, the same asset the menu bar and the
                    // PiP header draw.  This was a hardcoded
                    // "gauge.with.dots.needle.50percent" SF Symbol tinted with
                    // the accent, which read as an older app's logo next to
                    // the real one in the Dock.
                    AboutBrandMark(size: 34)
                    Text("CodeCaps").font(.system(size: 16, weight: .semibold))
                    Text(CodeCapsVersion.display)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }

            Section {
                LabeledContent("Pushing quota") { Text(pushingDetail) }
                LabeledContent("Pulling quota") { Text(pullingDetail) }
                LabeledContent("Local readers") { Text(model.localEnabled ? "On" : "Off") }
            }

            Section {
                LabeledContent("Automatic updates") { Text(updater.availability.summary) }
                Button("Check For Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
                    .help("Check For Updates")
                    .accessibilityLabel("Check For Updates")
            } footer: {
                Text(updater.availability.isEnabled
                     ? "CodeCaps checks for a new signed release every hour and installs it in the background." + sentenceGap
                        + "If CodeCaps is in front when an update is ready, it waits until you switch away."
                     : "Development builds do not update themselves." + sentenceGap
                        + "Install a release from the project page to get automatic updates.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Button {
                    NSWorkspace.shared.open(Self.projectPage)
                } label: {
                    Label("Project Page", systemImage: "arrow.up.right.square")
                }
                .help("Project Page")
                .accessibilityLabel("Project Page")
            } footer: {
                Text("CodeCaps reads the AI plans already signed in on this Mac." + sentenceGap
                     + "It does not save a provider API key.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Notifications & Alarms

struct SettingsNotificationsPage: View {
    @ObservedObject var model: MonitorModel
    @ObservedObject var state: ConsoleState

    private func alertBinding<Value>(_ kind: UsageAlertKind,
                                     _ path: WritableKeyPath<UsageAlertOption, Value>) -> Binding<Value> {
        Binding(get: { model.alarmManager.preferences[kind][keyPath: path] },
                set: { value in
                    var option = model.alarmManager.preferences[kind]
                    option[keyPath: path] = value
                    model.alarmManager.preferences[kind] = option
                })
    }

    var body: some View {
        SettingsPage {
            Section {
                Toggle("Send Alerts To iPhone", isOn: $model.remoteAlertRelayEnabled)
                if let error = model.remoteAlertRelayError {
                    Text(error).foregroundStyle(.orange).font(.caption)
                }
            } footer: {
                Text("Requires quota push to Usage Monitor and remote push enrollment on your iPhone." + sentenceGap
                     + "The iPhone chooses its own alert categories and sounds.")
            }
            Section {
                ForEach(UsageAlertKind.allCases) { kind in
                    HStack {
                        Toggle(kind.title, isOn: alertBinding(kind, \.enabled))
                            .frame(width: 200, alignment: .leading)
                        Toggle("Notification", isOn: alertBinding(kind, \.notification))
                        Toggle("Popup", isOn: alertBinding(kind, \.popup))
                        SMSAlertKindToggle(controller: model.smsAlerts, kindID: kind.rawValue)
                        Picker("Sound", selection: Binding(
                            get: { model.alarmManager.preferences[kind].sound },
                            set: { model.alarmManager.setSound($0, for: kind) })) {
                            ForEach(ResetAlarmSound.defaultPickerOrder, id: \.self) { sound in
                                Text(sound.displayName).tag(sound)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 110)
                    }
                    .toggleStyle(.checkbox)
                }
            } header: {
                Eyebrow("ALERT DELIVERY")
            } footer: {
                Text("Anomalies compare usage with your average; runaway usage compares it with your peak." + sentenceGap
                     + "Quota Exhausted alerts when \(QuotaCapRule.spentThreshold.formatted(.number.precision(.fractionLength(0...1))))% or less remains." + sentenceGap
                     + "Provider bells choose which scheduled and vendor resets alert on this Mac.")
            }
            SMSSettingsView(controller: model.smsAlerts)
            if let row = model.displaySections.first(where: {
                $0.providerKey == model.runawayAlertHistory.first?.providerKey
            }) ?? model.displaySections.first {
                Section {
                    UsageHistoryView(model: model, state: state, row: row)
                } header: {
                    Eyebrow("RECENT USAGE HISTORY")
                }
            }
            // Owner 2026-10-10: "add the alert options next to each other or in
            // a table/matrix style, either way."  They were a vertical stack of
            // independent sections, which made it impossible to see at a glance
            // which alerts were on.  A grid puts every alert type on its own row
            // with its switch and its own options beside it.
            Section {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                    GridRow {
                        Text("")
                            .gridColumnAlignment(.leading)
                        Text("On")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 34)
                        Text("Options")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 300, alignment: .leading)
                    }

                    GridRow {
                        Text("Running Out")
                            .font(.caption.weight(.medium))
                            .help("Warn when a quota window is projected to run out before its next reset, so you can wind work up or leave handover notes.")
                            .frame(width: 130, alignment: .leading)
                        Toggle("", isOn: $model.exhaustionAlertsEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .accessibilityLabel("Warn when a quota window is about to run out")
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 10) {
                                Toggle("Popup Window", isOn: $model.exhaustionPopupEnabled)
                                    .labelsHidden()
                                    .toggleStyle(.checkbox)
                                    .help("Open a window naming the platform and roughly how long is left.")
                                    .accessibilityLabel("Exhaustion warning popup window")
                                Toggle("Push Notification", isOn: $model.exhaustionPushEnabled)
                                    .labelsHidden()
                                    .toggleStyle(.checkbox)
                                    .help("Send a notification naming the platform and roughly how long is left.")
                                    .accessibilityLabel("Exhaustion warning push notification")
                            }
                            Text(exhaustionDeliveryDetail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: 300, alignment: .leading)
                    }
                }
                .padding(.vertical, 2)
            } header: {
                Eyebrow("ALERTS")
            } footer: {
                Text("Every alert is independent: turn on the ones you want and leave the rest off." + sentenceGap
                     + "Running Out measures how fast a window is being spent right now and warns before it empties; Runaway Usage compares your current hour against your own recent pattern; Reset Alerts fire when a window resets.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Toggle("Plan Mismatch Warnings", isOn: Binding(
                    get: { !PlanMismatchSuppression.isSuppressed },
                    set: { PlanMismatchSuppression.isSuppressed = !$0 }))
                    .help("Warn when an entered plan name does not match what the provider reports.  Turning this back on resumes the popup for mismatches that were silenced with Don't show this again, at most once an hour.")
                    .accessibilityLabel("Plan mismatch warnings")
            } footer: {
                Text("An explicit Keep Mine choice on a platform's page stays silent regardless of this switch." + sentenceGap
                     + "A new plan name on either side always warns again.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Toggle("Reset Alarms For All Providers", isOn: $model.alarmsAll)
                    .help("The same switch as the All bell at the top of the Docked Bar.")
                    .accessibilityLabel("Reset Alarms For All Providers")
                if !model.alarmsAll {
                    if model.unfilteredDisplaySections.isEmpty {
                        Text("Platforms appear here after the first quota reading.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.unfilteredDisplaySections) { row in
                            Toggle(row.title, isOn: Binding(
                                get: { model.isProviderAlarmSelected(row.id) },
                                set: { model.setProviderAlarm($0, for: row.id) }))
                        }
                    }
                }
                Picker("Alert Sound", selection: $model.alarmSound) {
                    ForEach(ResetAlarmSound.defaultPickerOrder, id: \.self) { sound in
                        Text(sound.displayName).tag(sound)
                    }
                }
                .pickerStyle(.menu)
                .help("The sound played when a quota window resets." + sentenceGap
                      + "\"Silent\" mutes the alert sound entirely while keeping the notification banner.")
                .accessibilityLabel("Alert Sound")

                if model.alarmSound != .silent {
                    Label("\(model.alarmSound.pickerDetail)", systemImage: "speaker.wave.2")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 1)
                    Button("Preview Sound") {
                        model.previewResetSound()
                    }
                    .help("Preview the selected sound.")
                    .accessibilityLabel("Preview selected sound")
                }
            } header: {
                Eyebrow("RESET ALERTS")
            } footer: {
                Text("A provider's longest window, such as its weekly or monthly limit, alerts every time it resets, so you know a new week or month began." + sentenceGap
                     + "A shorter window, such as a 5-hour limit, alerts only if it reached its cap or came within 20% of it before resetting." + sentenceGap
                     + "Turn All off to choose providers one by one with the bell at the left of each row in the Docked Bar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                ForEach(AutoStartPreferences.supportedPlatforms, id: \.key) { platform in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 12) {
                            Text(platform.title)
                                .font(.callout.weight(.medium))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Toggle("5h", isOn: Binding(
                                get: { model.autoStartNudges.isEnabled(platformKey: platform.key, cadence: .fiveHour) },
                                set: { model.autoStartNudges.setEnabled($0, platformKey: platform.key, cadence: .fiveHour) }))
                            .toggleStyle(.checkbox)
                            Toggle("7d", isOn: Binding(
                                get: { model.autoStartNudges.isEnabled(platformKey: platform.key, cadence: .sevenDay) },
                                set: { model.autoStartNudges.setEnabled($0, platformKey: platform.key, cadence: .sevenDay) }))
                            .toggleStyle(.checkbox)
                        }
                        if let status = model.autoStartNudges.waitingStatus(for: platform.key) {
                            Text(status)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 1)
                }
            } header: {
                Eyebrow("AUTO-START RESET WINDOWS")
            } footer: {
                Text("Sends a tiny headless \"please reply with \\\"codecaps\\\" only\" prompt when a reset window is waiting for activity so its 5h or 7d timer starts sooner." + sentenceGap
                     + "Uses existing local CLI sign-ins only and skips if sign-in is required.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Text("Usage Alert Thresholds")
                    .font(.headline)

                if model.alarmManager.preferences[.anomaly].enabled || model.alarmManager.preferences[.runaway].enabled {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Versus Your Recent Average")
                            pipSlider(value: $model.anomalyBaselineMultiplier,
                                      in: BurnRateMonitor.baselineRange,
                                      step: 0.5)
                            Text(String(format: "%.1f×", model.anomalyBaselineMultiplier))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Theme.ink)
                                .frame(width: 38, alignment: .trailing)
                        }
                        .help("Alerts when the current hour is spending this many times faster than your measured average, using up to seven days of available readings. Recommended 5×.")
                        .accessibilityLabel("Alert threshold versus your recent average")

                        HStack {
                            Text("Versus Your Measured Peak")
                            pipSlider(value: $model.anomalyPeakMultiplier,
                                      in: BurnRateMonitor.peakRange,
                                      step: 0.1)
                            Text(String(format: "%.1f×", model.anomalyPeakMultiplier))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Theme.ink)
                                .frame(width: 38, alignment: .trailing)
                        }
                        .help("Alerts when the current hour is spending this many times faster than your fastest measured interval. Recommended 2×.")
                        .accessibilityLabel("Alert threshold versus your measured peak")

                        let history = BurnRateMonitor.historySummary()
                        Text("\(history.sampleCount) saved local readings in the past 7 days." + sentenceGap
                             + "Each quota window needs at least one hour of valid measured intervals before its comparison can alert.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        if !model.runawayAlertHistory.isEmpty {
                            Divider().padding(.vertical, 4)
                            Text("Recent Runaway Alerts")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                            ForEach(model.runawayAlertHistory.prefix(5)) { alert in
                                Button {
                                    state.select(providerKey: alert.providerKey,
                                                 windowId: alert.windowId,
                                                 at: alert.timestamp,
                                                 in: model.displaySections,
                                                 readCompleted: model.lastChecked != nil)
                                } label: {
                                    HStack(alignment: .top) {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text("\(alert.providerLabel) · \(alert.windowLabel)")
                                                .font(.caption.weight(.medium))
                                            Text(alert.summary)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text(alert.timestamp.formatted(date: .omitted, time: .shortened))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                                .help("Open \(alert.providerLabel) usage history")
                                .accessibilityLabel("Open \(alert.providerLabel), \(alert.windowLabel) usage history at \(alert.timestamp.formatted())")
                                .padding(.vertical, 1)
                            }
                            Button("View All in Runaway Alerts Console…") {
                                state.page = .runawayAlerts
                            }
                            .font(.caption)
                            .controlSize(.small)
                            .padding(.top, 4)
                        }
                    }
                    .padding(.top, 2)
                }
            } header: {
                Eyebrow("RUNAWAY USAGE")
            } footer: {
                Text("5× the measured average is the recommended starting point." + sentenceGap
                     + "The comparison uses only valid readings from the same quota period and account." + sentenceGap
                     + "The measured-peak check catches unusually fast depletion relative to your own past activity.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                HStack(spacing: 8) {
                    Button("Send Test Notification") {
                        Task { await model.alarmManager.sendTestNotification() }
                    }
                    .help("Send Test Notification")
                    .accessibilityLabel("Send Test Notification")

                    if model.alarmManager.notificationsDenied {
                        Button("Open Notification Settings") {
                            NSWorkspace.shared.open(ResetAlarmManager.notificationSettingsURL)
                        }
                        .help("CodeCaps notifications are turned off." + sentenceGap
                              + "Opens the Notifications pane in System Settings.")
                        .accessibilityLabel("Open Notification Settings")
                    }
                }

                if let outcome = model.alarmManager.testNotificationOutcome {
                    Label {
                        Text(outcome.message)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: outcome.isFailure ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    }
                    .font(.caption)
                    .foregroundStyle(outcome.isFailure ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
                    .padding(.top, 2)
                }
            } footer: {
                Text("Triggers a test notification and alert sound to confirm macOS Notification permissions." + sentenceGap
                     + "The result is reported here, so a refused send tells you why instead of doing nothing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            // Learn the real authorization state on open, so the "Open
            // Notification Settings" affordance is there before the owner has
            // discovered the problem by pressing a button that does nothing.
            await model.alarmManager.refreshNotificationAuthorization()
        }
    }
    /// The Runaway row's options cell, kept inside the grid so the alert types
    /// read as rows rather than as separate stacked sections.
    @ViewBuilder
    private var exhaustionThresholdCell: some View {
        if model.burnRateAlertsEnabled {
            HStack(spacing: 8) {
                Text(String(format: "%.0f×", model.anomalyBaselineMultiplier))
                    .font(.caption2.monospacedDigit())
                Text("vs avg")
                    .font(.caption2)
                Text(String(format: "%.0f×", model.anomalyPeakMultiplier))
                    .font(.caption2.monospacedDigit())
                Text("vs peak")
                    .font(.caption2)
                Button("Details…") { state.page = .runawayAlerts }
                    .font(.caption2)
                    .controlSize(.small)
                    .accessibilityLabel("Open Runaway Usage alert details")
            }
            .foregroundStyle(.secondary)
            .frame(width: 300, alignment: .leading)
        } else {
            Text("Off")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 300, alignment: .leading)
        }
    }

    /// Says plainly which channels are armed, so a master switch that is on
    /// with both channels off does not look like it is doing something.
    private var exhaustionDeliveryDetail: String {
        let minutes = Int(model.exhaustionWarningMinutes)
        switch (model.exhaustionPopupEnabled, model.exhaustionPushEnabled) {
        case (true, true):
            return "Warns \(minutes) minutes before a window empties, in a popup and a notification."
        case (true, false):
            return "Warns \(minutes) minutes before a window empties, in a popup window."
        case (false, true):
            return "Warns \(minutes) minutes before a window empties, as a notification."
        case (false, false):
            return "No delivery method is selected, so this will not warn."
        }
    }

}

/// A group's single commit-and-exercise button.  Prominent while the group is
/// dirty, plain when it is clean, so the instant-apply-versus-commit asymmetry
/// is visible rather than surprising.
struct CommitButton: View {
    let title: String
    let prominent: Bool
    let action: () -> Void

    var body: some View {
        Group {
            if prominent {
                Button(title, action: action).buttonStyle(.borderedProminent)
            } else {
                Button(title, action: action).buttonStyle(.bordered)
            }
        }
        .help(title)
        .accessibilityLabel(title)
    }
}

// MARK: - Infisical Sync

/// The admin surface for Infisical as the source of truth (see INFISICAL.md).
///
/// Optional, owner-configured Infisical access is kept in the app's own
/// build-scoped Keychain record, with independent read and write selections.
@MainActor
struct SettingsInfisicalPage: View {
    @ObservedObject var model: MonitorModel
    @State private var setup = InfisicalSetup()
    @State private var editingID: String?
    @State private var label = ""
    @State private var projectId = ""
    @State private var environment = "prod"
    @State private var folder = "/"
    @State private var site = "https://app.infisical.com"
    @State private var authentication: InfisicalBinding.Authentication = .serviceToken
    @State private var access: InfisicalBinding.Access = .read
    @State private var credential = ""
    @State private var clientId = ""
    @State private var readSelection = ""
    @State private var writeSelection = ""
    @State private var pullEndpoint = ""
    @State private var pushEndpoint = ""
    @State private var refreshSeconds = ""
    @State private var formRevision: InfisicalSettings.Revision?
    @State private var working = false
    @State private var operationID = UUID()
    @State private var message: String?
    private var settings: InfisicalSettings { .shared }

    private var draftRead: InfisicalBinding? { setup.bindings.first { $0.id == readSelection && $0.access == .read } }
    private var matchingWrites: [InfisicalBinding] {
        guard let draftRead else { return [] }
        return setup.bindings.filter { $0.access == .write && $0.matchesScope(of: draftRead) }
    }
    private var hasSavedCredential: Bool {
        setup.bindings.contains {
            $0.id == editingID && $0.authentication == authentication
                && (authentication == .serviceToken || $0.clientId == clientId.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    var body: some View {
        SettingsPage {
            Section {
                Text("Infisical is optional.")
                    .font(.headline)
                Text("Keep settings in your Infisical projects and folders." + sentenceGap
                     + "Quota monitoring continues locally when no read source is selected.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                ForEach(setup.bindings) { binding in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(binding.label).font(.headline)
                            Text(binding.access.title + " · " + binding.projectId + " · " + binding.environment + " · " + binding.secretPath)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Edit") { edit(binding) }
                        Button("Remove", role: .destructive) { remove(binding.id) }
                    }
                }
                Button("New Binding") { clearEditor() }
                Picker("Read Settings From", selection: $readSelection) {
                    Text("Local Settings Only").tag("")
                    ForEach(setup.bindings.filter { $0.access == .read }) { Text($0.label).tag($0.id) }
                }
                .onChange(of: readSelection) { _, _ in
                    if !matchingWrites.contains(where: { $0.id == writeSelection }) { writeSelection = "" }
                }
                Picker("Write Settings With", selection: $writeSelection) {
                    Text("No Write Access").tag("")
                    ForEach(matchingWrites) { Text($0.label).tag($0.id) }
                }
                Button("Save Selection") { saveSelection() }
            } header: { Eyebrow("SAVED BINDINGS") }
            footer: {
                Text("Read and write access are selected separately." + sentenceGap
                     + "A write binding must match the selected read source’s project, environment, folder, and Infisical site.")
            }
            .disabled(working)
            Section {
                TextField("Label", text: $label)
                Picker("Authentication", selection: $authentication) {
                    ForEach(InfisicalBinding.Authentication.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .onChange(of: authentication) { _, _ in credential = "" }
                Picker("Access", selection: $access) {
                    ForEach(InfisicalBinding.Access.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                TextField("Project ID", text: $projectId)
                TextField("Environment", text: $environment)
                TextField("Folder", text: $folder)
                TextField("Infisical Site", text: $site)
                if authentication == .machineIdentity { TextField("Client ID", text: $clientId) }
                SecureField(authentication == .serviceToken ? "Service Token" : "Client Secret", text: $credential,
                            prompt: Text(hasSavedCredential ? "Leave Blank To Keep Saved Credential" : "Credential"))
                HStack {
                    if working { ProgressView().controlSize(.small) }
                    Button(editingID == nil ? "Add Binding" : "Save Binding") { saveBinding() }
                        .disabled(label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: { Eyebrow(editingID == nil ? "NEW BINDING" : "EDIT BINDING") }
            footer: {
                Text("Use the complete service token, including its st. prefix." + sentenceGap
                     + "Credentials stay in the Keychain on this Mac; Infisical enforces their actual permissions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(working)
            Section {
                if let read = settings.activeReadBinding {
                    LabeledContent("Read Source", value: read.label)
                    LabeledContent("Environment", value: read.environment)
                    LabeledContent("Folder", value: read.secretPath)
                } else { Text("Local Settings Only") }
                if let loaded = settings.lastLoadedAt {
                    LabeledContent("Last Synced") { Text(loaded.formatted(date: .omitted, time: .shortened)) }
                }
                if let error = settings.lastError { Text(error).foregroundStyle(.orange) }
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                Button("Reload Now") { reloadNow() }.disabled(working || !settings.isProvisioned)
                Button("Forget All Bindings", role: .destructive) { forgetAll() }.disabled(working || setup.bindings.isEmpty)
            } header: { Eyebrow("SYNC STATUS") }
            Section {
                TextField("Pull Endpoint", text: $pullEndpoint)
                TextField("Push Endpoint", text: $pushEndpoint)
                TextField("Refresh Seconds", text: $refreshSeconds)
                Button("Save Keys") { saveKeys() }
                    .disabled(working || !settings.canWrite)
            } header: { Eyebrow("MANAGED KEYS") }
            footer: {
                Text(settings.canWrite ? "Changes are saved to Infisical before the local cache updates."
                     : "Choose a matching write binding to save changes to Infisical.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { reloadSetup() }
        .onReceive(NotificationCenter.default.publisher(for: .infisicalIdentityChanged)) { _ in
            if !working { reloadSetup() }
        }
    }

    private func reloadSetup() {
        setup = InfisicalIdentityStore.loadSetup() ?? InfisicalSetup()
        readSelection = setup.readBindingID ?? ""
        writeSelection = setup.writeBindingID ?? ""
        refreshKeys()
    }

    private func refreshKeys() {
        pullEndpoint = settings.value(for: InfisicalSettings.Keys.pullEndpoint) ?? ""
        pushEndpoint = settings.value(for: InfisicalSettings.Keys.pushEndpoint) ?? ""
        refreshSeconds = settings.value(for: InfisicalSettings.Keys.refreshSeconds) ?? ""
        formRevision = settings.revision
    }

    private func clearEditor() {
        editingID = nil; label = ""; projectId = ""; environment = "prod"; folder = "/"
        site = "https://app.infisical.com"; authentication = .serviceToken; access = .read
        credential = ""; clientId = ""
    }

    private func edit(_ binding: InfisicalBinding) {
        editingID = binding.id; label = binding.label; projectId = binding.projectId
        environment = binding.environment; folder = binding.secretPath; site = binding.siteURL.absoluteString
        authentication = binding.authentication; access = binding.access; clientId = binding.clientId; credential = ""
    }

    private func saveBinding() {
        guard let url = URL(string: site.trimmingCharacters(in: .whitespacesAndNewlines)) else { message = "Enter an HTTPS Infisical site."; return }
        let latest = InfisicalIdentityStore.loadSetup() ?? setup
        let existing = latest.bindings.first { $0.id == editingID && $0.authentication == authentication }
        let client = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let retained = authentication == .serviceToken ? existing?.serviceToken
            : (existing?.clientId == client ? existing?.clientSecret : nil)
        let selectedCredential = credential.isEmpty ? (retained ?? "") : credential.trimmingCharacters(in: .whitespacesAndNewlines)
        var binding = InfisicalBinding(id: editingID ?? UUID().uuidString,
            label: label.trimmingCharacters(in: .whitespacesAndNewlines), siteURL: url,
            projectId: projectId.trimmingCharacters(in: .whitespacesAndNewlines),
            environment: environment.trimmingCharacters(in: .whitespacesAndNewlines),
            secretPath: folder.trimmingCharacters(in: .whitespacesAndNewlines), authentication: authentication, access: access)
        if authentication == .serviceToken { binding.serviceToken = selectedCredential }
        else { binding.clientId = client; binding.clientSecret = selectedCredential }
        var candidate = latest
        candidate.bindings.removeAll { $0.id == binding.id }
        candidate.bindings.append(binding)
        reconcileSelections(&candidate)
        apply(candidate)
    }

    private func reconcileSelections(_ candidate: inout InfisicalSetup) {
        if !candidate.bindings.contains(where: { $0.id == candidate.readBindingID && $0.access == .read }) {
            candidate.readBindingID = nil; candidate.writeBindingID = nil
        }
        if let writeID = candidate.writeBindingID,
           let write = candidate.bindings.first(where: { $0.id == writeID }),
           let read = candidate.configuration?.readBinding, write.access == .write, write.matchesScope(of: read) { return }
        candidate.writeBindingID = nil
    }

    private func saveSelection() {
        var candidate = InfisicalIdentityStore.loadSetup() ?? setup
        candidate.readBindingID = readSelection.isEmpty ? nil : readSelection
        candidate.writeBindingID = writeSelection.isEmpty ? nil : writeSelection
        apply(candidate)
    }

    private func remove(_ id: String) {
        var candidate = InfisicalIdentityStore.loadSetup() ?? setup
        candidate.bindings.removeAll { $0.id == id }
        reconcileSelections(&candidate)
        apply(candidate)
    }

    private func apply(_ candidate: InfisicalSetup) {
        do { try candidate.validate() }
        catch { message = "Check the binding fields and matching read/write selections."; return }
        let operation = UUID(); operationID = operation; working = true; message = nil
        let revision = settings.beginSetupChange()
        Task {
            defer { if operationID == operation { working = false } }
            guard operationID == operation, settings.isCurrent(revision) else { return }
            do {
                let committed: InfisicalSettings.Revision
                if let configuration = candidate.configuration {
                    committed = try await settings.validateAndConfigure(configuration, revision: revision) {
                        try InfisicalIdentityStore.saveSetup(candidate)
                    }
                } else {
                    try settings.clearConfiguration(expectedRevision: revision) { try InfisicalIdentityStore.saveSetup(candidate) }
                    committed = settings.revision
                }
                guard operationID == operation, settings.isCurrent(committed) else { return }
                setup = candidate; readSelection = candidate.readBindingID ?? ""; writeSelection = candidate.writeBindingID ?? ""
                credential = ""; clearEditor(); refreshKeys(); model.adoptInfisicalEndpointsIfUnset()
                message = candidate.configuration == nil ? "Bindings saved; settings stay local." : "Bindings saved and selected read source checked."
                NotificationCenter.default.post(name: .infisicalIdentityChanged, object: nil)
            } catch {
                if let failure = error as? InfisicalSettings.SettingsError, case .superseded = failure { return }
                guard operationID == operation,
                      candidate.configuration == nil || settings.isCurrent(revision) else { return }
                message = (error as? InfisicalSettings.SettingsError)?.errorDescription ?? "Could not save the Infisical setup."
                NotificationCenter.default.post(name: .infisicalIdentityChanged, object: nil)
            }
        }
    }

    private func forgetAll() {
        do {
            try settings.clearConfiguration { try InfisicalIdentityStore.delete() }
            clearEditor(); reloadSetup(); message = "Infisical bindings forgotten."
            NotificationCenter.default.post(name: .infisicalIdentityChanged, object: nil)
        } catch {
            message = "Keychain could not forget the Infisical setup."
            NotificationCenter.default.post(name: .infisicalIdentityChanged, object: nil)
        }
    }

    private func reloadNow() {
        working = true
        let revision = settings.revision
        Task {
            defer { working = false }
            await settings.refresh()
            guard settings.isCurrent(revision) else { reloadSetup(); return }
            refreshKeys(); model.adoptInfisicalEndpointsIfUnset()
        }
    }

    private func saveKeys() {
        guard let revision = formRevision, settings.isCurrent(revision) else {
            message = "The selected source changed; reload its settings before saving."; refreshKeys(); return
        }
        let values = [(InfisicalSettings.Keys.pullEndpoint, pullEndpoint), (InfisicalSettings.Keys.pushEndpoint, pushEndpoint),
                      (InfisicalSettings.Keys.refreshSeconds, refreshSeconds)]
        working = true
        Task {
            defer { working = false }
            do {
                for (key, value) in values where value != (settings.value(for: key) ?? "") {
                    try await settings.set(value.trimmingCharacters(in: .whitespacesAndNewlines), for: key, expectedRevision: revision)
                }
                guard settings.isCurrent(revision) else { return }
                refreshKeys(); model.adoptInfisicalEndpointsIfUnset(); message = "Keys saved to Infisical."
            } catch {
                guard settings.isCurrent(revision) else { return }
                refreshKeys(); message = (error as? InfisicalSettings.SettingsError)?.errorDescription ?? "Could not save the settings."
            }
        }
    }
}

/// A `Slider` whose rail is always visible.
///
/// Owner report 2026-10-06: the runaway-usage sliders were "barely visible" and
/// the track could come up black.  macOS derives the default rail from the
/// control tint with no lower bound on contrast, so on the dark rows surface a
/// dark accent produced a track that vanished — which is why it looked like a
/// missing control rather than a dark one.
///
/// The thumb is drawn with `Theme.onAccent` as a ring rather than a fill, so it
/// stays legible whether the accent behind it is one of the dark seven or one of
/// the new light four.
private func pipSlider(value: Binding<Double>,
                       in range: ClosedRange<Double>,
                       step: Double) -> some View {
    Slider(value: value, in: range, step: step) {
        EmptyView()
    }
    .tint(Theme.accent)
    .background(Theme.sliderTrack, in: Capsule())
}
