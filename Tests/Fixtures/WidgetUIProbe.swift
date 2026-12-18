import SwiftUI
import AppKit
import WidgetKit
import AppIntents
@main struct Gallery {
 @MainActor static func checkSemantics() async throws {
  let stamp = ISO8601DateFormatter().string(from: Date())
  let reset = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
  func wire(_ id: String, _ provider: String, _ token: String?, _ percent: Double?,
            _ label: String = "Quota", model: String? = nil, source: String? = nil) -> [String: Any] {
   var value: [String: Any] = ["id":id, "provider":provider, "providerKey":provider,
       "label":label, "occurredAt":stamp, "reportedAt":stamp, "resetAt":reset]
   value["window"] = token; value["remainingPercent"] = percent
   value["modelId"] = model; value["source"] = source
   return value
  }
  let payload = [
   wire("claude:plan-metadata", "anthropic", nil, nil, "Plan Details"),
   wire("claude:5h", "anthropic", "5h", 80), wire("claude:7d", "anthropic", "7d", 0),
   wire("claude:7d:missing", "anthropic", "7d", nil),
   wire("claude:fable", "anthropic", "7d", 0, model:"Fable"),
   wire("plan", "minimax", nil, nil, "Plan"), wire("minimax:5h", "minimax", "5h", 92),
   wire("minimax:7d", "minimax", "7d", 74),
   wire("raw:gemini:5h", "google-antigravity", "5h", 7, "Gemini 5-hour"),
   wire("antigravity:gemini:5h", "google-antigravity", "5h", 63, "Gemini Models · 5-hour"),
   wire("antigravity:gemini:weekly", "google-antigravity", "7d", 1, "Gemini Models · Weekly"),
   wire("gemini:argon", "google-antigravity", "5h", 0, "Gemini Argon", model:"Argon"),
   wire("mirror:github-copilot", "github-copilot", "1m", 0),
   wire("local-mac:github-copilot", "github-copilot", "1m", 100, source:"CodeCaps")
  ]
  let parsed = WidgetPresentation.parseSnapshot(data: try JSONSerialization.data(withJSONObject:["windows":payload]))
  let claude = parsed.first { $0.providerKey == "anthropic" }!
  // The producer's "no reading yet" copy of the weekly allowance keeps its
  // own row (a distinct wire series), the "Plan Details" caption row is
  // dropped, and the Fable detail sits beside the plan windows.
  precondition(claude.primaryWindows.count == 3 && claude.detailWindows.map(\.label) == ["Fable limit"])
  precondition(claude.dualWindows()?.window2.id == "claude:7d")
  precondition(claude.atCapWindow()?.id == "claude:7d")
  let minimax = parsed.first { $0.providerKey == "minimax" }!
  precondition(minimax.windows.count == 2 && !minimax.hasModelDetails && minimax.remainingPercent == 74)
  // The supplementary video daily never takes a bar from the plan's own
  // windows:  the pair stays the 5-hour and weekly coding windows (owner
  // 2026-11-06: "Widget says 1d instead of 7d").
  precondition(minimax.dualWindows()?.window1.id == "minimax:5h")
  precondition(minimax.dualWindows()?.window2.id == "minimax:7d")
  let gemini = parsed.first { $0.id == "antigravity-gemini" }!
  // The exported pool rows are authoritative beside raw model observations
  // (WidgetPlatformDisplay.selectedPoolIndices): the canonical
  // antigravity:gemini:5h copy (63) wins the five-hour slot and the raw 7%
  // copy never reaches a bar.
  precondition(gemini.primaryWindows.map(\.remainingPercent) == [63, 1])
  precondition(gemini.remainingPercent == 1 && gemini.detailWindows.map(\.label) == ["Argon limit"])
  precondition(gemini.atCapWindow() == nil)
  let copilot = parsed.first { $0.providerKey == "github-copilot" }!
  precondition(copilot.title == "GitHub Copilot")
  // The headline answers the shared cap rule over all windows, so the
  // mirror copy reading zero spends it even while this Mac's own copy
  // reports 100; the own copy is carried as a primary window beside it.
  precondition(copilot.remainingPercent == 0)
  // This Mac's own copy and the mirror copy are distinct wire series; the
  // own copy is present and the platform carries no detail rows.
  precondition(copilot.primaryWindows.contains { $0.id == "local-mac:github-copilot" }
               && !copilot.hasModelDetails)
  let week = CompanionWindowItem(id:"weekly", label:"7-day", cadence:"7d", remainingPercent:57,
       resetAt:Date().addingTimeInterval(3600), reportedAt:Date())
  let plan = CompanionWindowItem(id:"plan", label:"Plan", cadence:"Plan", remainingPercent:nil, resetAt:nil)
  let fable = CompanionWindowItem(id:"fable", label:"Fable limit", cadence:"7d", remainingPercent:0,
       resetAt:Date().addingTimeInterval(3600), isSubModelLimit:true, reportedAt:Date())
  let phone = CompanionQuotaItem(id:"anthropic", providerKey:"anthropic", title:"Claude Code", subtitle:nil,
       remainingPercent:0, resetAt:nil, isExhausted:false, isAlarmEnabled:false, windows:[plan,week,fable])
  precondition(phone.cardShortWindow(scope:.allSources)?.window.id == "weekly")
  precondition(phone.cardLongWindow(scope:.allSources) == nil && phone.cardRemainingPercent(scope:.allSources) == 57)
  precondition(phone.isExpandable && phone.cardDetailWindows(scope:.allSources).map(\.label) == ["Fable limit"])
  let weeklyHealthy = WidgetWindowItem(id:"weekly", label:"Weekly", cadence:"7d", remainingPercent:47, resetAt:nil)
  let positiveExtra = WidgetWindowItem(id:"extra", label:"Additional tokens", cadence:"Other limit", remainingPercent:81,
       resetAt:nil, isExtraAllowance:true)
  let healthyMuse = WidgetPlatformItem(id:"muse-assist", providerKey:"muse-assist", title:"Muse Assist", subtitle:"",
       remainingPercent:47, resetAt:nil, windows:[weeklyHealthy,positiveExtra])
  precondition(healthyMuse.controllingWindow()?.id == "weekly")
  precondition(WidgetPresentation.displayPercent(percent:.nan,isMasked:false) == "—")
  print("PASS: sanitized parser and companion selection preserve primary quotas, Fable, Argon and Mac precedence")
  let missing=WidgetWindowItem(id:"missing",label:"Other limit",cadence:"Other limit",remainingPercent:nil,resetAt:nil)
  let zero=WidgetWindowItem(id:"zero",label:"7-day",cadence:"7d",remainingPercent:0,resetAt:nil)
  let extra=WidgetWindowItem(id:"extra",label:"Other limit",cadence:"Other limit",remainingPercent:83,resetAt:nil,isExtraAllowance:true)
  precondition(missing.displayPercent == "—")
  precondition(zero.displayPercent == "0%")
  precondition(extra.displayPercent == "83%")
  precondition(missing.cadenceToken == "Limit")
  precondition(extra.cadenceToken == "Extra")
  let countedExtra = WidgetWindowItem(id:"count-extra",label:"Other limit",cadence:"Other limit",remainingPercent:nil,resetAt:nil,isExtraAllowance:true,absoluteRemaining:42)
  let counted = WidgetPlatformItem(id:"counted",providerKey:"muse-assist",title:"Muse Assist",subtitle:"",remainingPercent:0,resetAt:nil,windows:[zero,countedExtra])
  precondition(countedExtra.displayPercent == "42 left")
  precondition(countedExtra.isCountOnly)
  precondition(counted.controllingWindow(.mostHeadroom)?.id == zero.id)
  precondition(counted.usableMuseExtra?.absoluteRemaining == 42)
  precondition(counted.windows.last?.absoluteRemaining == 42)
  // A count-only extra (no percent, no reset) displays its "N left" caption
  // but never fills a meter-pair slot:  the shared rule seats only windows
  // with a percentage or a reset (QuotaWindowPairing.meterPair, PR #360).
  precondition(counted.dualWindows() == nil)
  precondition(!ShowWidgetPlanDetailIntent.openAppWhenRun)
  let defaults=UserDefaults(suiteName:WidgetSnapshotStore.appGroupId)!
  let scope="native-regression-"+UUID().uuidString
  defer { defaults.removeObject(forKey:"widgetDetail:"+scope) }
  _ = try await ShowWidgetPlanDetailIntent(planID:"extra",overviewKey:scope).perform()
  precondition(defaults.string(forKey:"widgetDetail:"+scope) == "extra")
  _ = try await ShowWidgetPlanDetailIntent(planID:"",overviewKey:scope).perform()
  precondition(defaults.string(forKey:"widgetDetail:"+scope) == nil)
  print("PASS: missing/zero/extra captions and intent select/back persistence")
 }
 @MainActor static func renderPhoneRows() throws {
  let now = Date()
  func window(_ id: String, _ cadence: String, _ percent: Double, _ hours: Double) -> CompanionWindowItem {
   CompanionWindowItem(id: id, label: cadence, cadence: cadence, remainingPercent: percent,
     resetAt: now.addingTimeInterval(hours * 3600), reportedAt: now, rawWindowToken: cadence)
  }
  func plan(_ key: String, _ title: String, _ readings: [CompanionWindowItem], subtitle: String? = nil,
            id: String? = nil) -> CompanionQuotaItem {
   CompanionQuotaItem(id: id ?? key, providerKey: key, title: title, subtitle: subtitle,
     remainingPercent: readings.compactMap(\.remainingPercent).min(), resetAt: readings.first?.resetAt,
     isExhausted: false, isAlarmEnabled: false, windows: readings)
  }
  let mini = plan("minimax", "MiniMax", [window("minimax:5h", "5h", 99, 4.5), window("minimax:7d", "7d", 5, 42)])
  let rows = [mini,
   plan("anthropic", "Claude", [window("claude:5h", "5h", 68, 4), window("claude:7d", "7d", 0, 88)]),
   plan("openai", "Codex", [window("codex:7d", "7d", 98, 163)]),
   plan("muse-code", "Muse Code", [window("muse:5h", "5h", 97, 2.25), window("muse:7d", "7d", 57, 42)]),
   plan("muse-assist", "Muse Assist", [window("muse-assist:7d", "7d", 90, 115)]),
   plan("google-antigravity", "Antigravity", [], subtitle: "Gemini", id: "antigravity-gemini"),
   plan("google-antigravity", "Antigravity", [], subtitle: "Third-Party", id: "antigravity-third-party"),
   plan("cursor", "Cursor", [window("cursor:subscription", "7d", 56, 118)]),
   plan("grok-bot", "Grok Bot", [window("grok-bot:subscription", "7d", 56, 118)]),
   plan("xai", "xAI", [window("xai:subscription", "7d", 56, 118)]),
   plan("grok", "Grok", [window("grok:subscription", "7d", 56, 118)]),
   plan("github-copilot", "GitHub Copilot", [window("copilot:1m", "1m", 0, 234)]),
   plan("kimi", "Kimi", []),
   plan("zai", "ZCode", [window("zcode:5h", "5h", 100, 4.5), window("zcode:7d", "7d", 90, 142)])
  ]
  precondition(rows.count == 14)
  for width: CGFloat in [375, 393] {
   let content = VStack(spacing: 0) {
    ForEach(rows) { item in
     CompanionQuotaRow(item: item, showSubtitle: item.title == "Antigravity")
    }
   }.padding(.horizontal, 12).frame(width: width).environment(\.colorScheme, .light)
   let measure = ImageRenderer(content: content); measure.scale = 1
   guard let allRows = measure.cgImage else { fatalError("phone rows did not render") }
   precondition(allRows.height <= 710, "14 compact rows must fit within 710 points at default type")
   let phone = VStack(spacing: 0) {
    HStack {
     Text("CodeCaps").font(.headline)
     Spacer()
     Text("14 Quotas").font(.caption).foregroundStyle(.secondary)
     Image(systemName: "gearshape").padding(.leading, 8)
    }.padding(.horizontal, 16).frame(height: 44)
    Divider()
    content.fixedSize(horizontal: false, vertical: true)
     .frame(height: (width == 375 ? 667 : 852) - 45, alignment: .top).clipped()
   }.frame(width: width, height: width == 375 ? 667 : 852)
    .background(Color.white).environment(\.colorScheme, .light)
   let renderer = ImageRenderer(content: phone); renderer.scale = 2
   guard let image = renderer.cgImage else { fatalError("phone viewport did not render") }
   let file = URL(fileURLWithPath: "\(ProcessInfo.processInfo.environment["CODECAPS_WIDGET_RENDER_DIR"] ?? NSTemporaryDirectory())/companion-\(Int(width))-light.png")
   try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: file)
   print("PASS: 14 actual companion rows at \(Int(width))pt use \(allRows.height)pt, viewport \(width == 375 ? 667 : 852)pt")
  }
  let cappedExtra = plan("muse-assist", "Muse Assist", [window("muse-assist:7d", "7d", 0, 42),
   CompanionWindowItem(id: "muse-assist:extra", label: "Additional tokens", cadence: "Other limit",
    remainingPercent: 81, resetAt: nil, reportedAt: now)])
  let accessible = VStack(spacing: 8) {
   CompanionQuotaRow(item: mini)
   CompanionQuotaRow(item: cappedExtra)
  }.padding(12).frame(width: 375)
   .environment(\.dynamicTypeSize, .accessibility3).environment(\.colorScheme, .light).background(Color.white)
  let renderer = ImageRenderer(content: accessible); renderer.scale = 2
  guard let image = renderer.cgImage else { fatalError("accessible row did not render") }
  try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to:
   URL(fileURLWithPath: "\(ProcessInfo.processInfo.environment["CODECAPS_WIDGET_RENDER_DIR"] ?? NSTemporaryDirectory())/companion-accessibility.png"))
 }
 @MainActor static func renderMacLayouts() throws {
  let macStandard = SelectQuotaIntent()
  macStandard.headerStyle = .trackedCount
  let macCompact = SelectQuotaIntent()
  macCompact.macLayout = .compact
  macCompact.markStyle = .monochromeDark
  macCompact.showsLogo = false
  macCompact.headerStyle = .none
  let now = Date()
  func quota(_ id: String, _ cadence: String, _ value: Double, _ interval: TimeInterval) -> WidgetWindowItem {
   .init(id: id, label: cadence, cadence: cadence, remainingPercent: value,
         resetAt: now.addingTimeInterval(interval), isExhausted: value == 0, observedAt: now)
  }
  func plan(_ id: String, _ title: String, _ windows: [WidgetWindowItem]) -> WidgetPlatformItem {
   .init(id: id, providerKey: id, title: title, subtitle: "", remainingPercent: windows.first?.remainingPercent,
         resetAt: windows.first?.resetAt, windows: windows)
  }
  let macPlatforms = [
   plan("minimax", "MiniMax", [quota("mm-5h", "5h", 99, 14_400), quota("mm-7d", "7d", 84, 435_000)]),
   plan("muse-code", "Muse Code", [quota("mc-7d", "7d", 81, 86_000)]),
   plan("codex", "Codex", [quota("codex-7d", "7d", 0, 36_780)]),
   plan("muse-assist", "Muse Assist", [quota("ma-7d", "7d", 30, 54_000),
    WidgetWindowItem(id: "ma-extra", label: "Extra allowance", cadence: "", remainingPercent: 82, resetAt: nil,
                     observedAt: now, isExtraAllowance: true)])
  ]
  let macStandardEntry = CodeCapsWidgetEntry(date: now, platforms: macPlatforms, lastUpdated: now, configuration: macStandard)
  let macCompactEntry = CodeCapsWidgetEntry(date: now, platforms: macPlatforms, lastUpdated: now, configuration: macCompact)
  let futureEntry = CodeCapsWidgetEntry(date: now, platforms: macPlatforms, lastUpdated: now.addingTimeInterval(60))
  precondition(futureEntry.headerCaption(default: .updatedTime, shown: 3) == nil)
  precondition(macStandardEntry.headerCaption(default: .none, shown: 0) == "0 of \(macPlatforms.count) Tracked")
  precondition(macCompactEntry.headerCaption(default: .updatedTime, shown: 3) == nil)
  for width: CGFloat in [292, 338] {
   let standard = OverviewMediumView(entry: macStandardEntry, usesPhoneRows: false).frame(width: width, height: 158)
   precondition(ImageRenderer(content: standard).cgImage != nil)
  }
  let macGallery = HStack(alignment: .top, spacing: 12) {
   OverviewMediumView(entry: macStandardEntry, usesPhoneRows: false).frame(width: 338, height: 158)
    .background(WidgetAppearance.background(for: macStandardEntry.markStyle))
   OverviewLargeView(entry: macCompactEntry, usesPhoneRows: false).frame(width: 338, height: 354)
    .modifier(WidgetAppearance(entry: macCompactEntry))
    .background(WidgetAppearance.background(for: macCompactEntry.markStyle))
  }
  let macRenderer = ImageRenderer(content: macGallery)
  guard let macImage = macRenderer.cgImage else { fatalError("Mac layouts render unavailable") }
  try NSBitmapImageRep(cgImage: macImage).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath:
    "\(ProcessInfo.processInfo.environment["CODECAPS_WIDGET_RENDER_DIR"] ?? NSTemporaryDirectory())/widget-gallery-mac-layouts.png"))

  print("PASS: Mac standard and compact widget layouts; header and future timestamp policy")
 }
 @MainActor static func renderDenseMacLayouts() throws {
  let now = Date()
  let compact = SelectQuotaIntent(); compact.macLayout = .compact; compact.headerStyle = .none
  let standard = SelectQuotaIntent(); standard.macLayout = .standard; standard.headerStyle = .none
  let providerKeys = ["minimax", "anthropic", "openai", "muse-code", "muse-assist",
     "google-antigravity", "zai", "github-copilot", "cursor", "grok-bot", "xai", "grok",
     "kimi", "alibaba-token-plan", "azure-openai"]
  let platforms = providerKeys.enumerated().map { index, key -> WidgetPlatformItem in
   func window(_ cadence: String, _ pct: Double) -> WidgetWindowItem {
    WidgetWindowItem(id: "\(key):\(cadence)", label: cadence, cadence: cadence,
     remainingPercent: pct, resetAt: now.addingTimeInterval(cadence == "5h" ? 5_400 : 53_760),
     isExhausted: pct == 0, observedAt: now)
   }
   let weekly = window("7d", index == 7 ? 0 : Double(80 - index))
   let windows = [0, 1, 5, 6].contains(index) ? [window("5h", 90), weekly] : [weekly]
   return WidgetPlatformItem(id: key, providerKey: key, title: key, subtitle: "", remainingPercent: weekly.remainingPercent,
    resetAt: weekly.resetAt, windows: windows)
  }
  precondition(platforms.count == 15)
  precondition(platforms[6].dualWindows() != nil, "row 7 must exercise a pair")
  precondition(platforms[7].atCapWindow(now: now) != nil, "row 8 must exercise cap text")
  precondition(platforms[8].dualWindows() == nil && platforms[8].atCapWindow(now: now) == nil,
               "row 9 must exercise the aligned single meter")
  struct Pixels {
   let image: CGImage
   let rgba: [UInt8]
   var width: Int { image.width }
   var height: Int { image.height }
   init(_ image: CGImage) {
    self.image = image
    let row = image.width * 4
    var bytes = [UInt8](repeating: 0, count: row * image.height)
    bytes.withUnsafeMutableBytes { raw in
     let context = CGContext(data: raw.baseAddress, width: image.width, height: image.height,
      bitsPerComponent: 8, bytesPerRow: row, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
     context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    rgba = bytes
   }
   func delta(from other: Pixels) -> (count: Int, minY: Int, maxY: Int) {
    precondition(width == other.width && height == other.height)
    var count = 0, minY = height, maxY = -1
    for offset in stride(from: 0, to: rgba.count, by: 4) where
     rgba[offset] != other.rgba[offset] || rgba[offset + 1] != other.rgba[offset + 1]
     || rgba[offset + 2] != other.rgba[offset + 2] || rgba[offset + 3] != other.rgba[offset + 3] {
     let y = offset / (width * 4)
     count += 1; minY = min(minY, y); maxY = max(maxY, y)
    }
    return (count, minY, maxY)
   }
  }
  func render(_ count: Int, _ configuration: SelectQuotaIntent, columns: Int, width: Int, height: Int) -> Pixels {
   let entry = CodeCapsWidgetEntry(date: now, platforms: Array(platforms.prefix(count)), configuration: configuration)
   let widget = OverviewLargeView(entry: entry, columns: columns, usesPhoneRows: false)
    .frame(width: CGFloat(width), height: CGFloat(height), alignment: .top)
    .clipped().background(Color.white).environment(\.colorScheme, .light)
   let renderer = ImageRenderer(content: widget)
   renderer.scale = 1
   guard let image = renderer.cgImage else { fatalError("dense Mac widget did not render") }
   precondition(image.width == width && image.height == height)
   return Pixels(image)
  }
  let height = 354
  for width in [292, 338] {
   func verify(_ configuration: SelectQuotaIntent, columns: Int, cap: Int, mustSee: [Int], layout: String) throws {
    let full = render(15, configuration, columns: columns, width: width, height: height)
    let capped = render(cap, configuration, columns: columns, width: width, height: height)
    precondition(full.delta(from: capped).count == 0, "\(layout) should show exactly \(cap) of 15 rows")
    for row in mustSee {
     let atSize = render(row, configuration, columns: columns, width: width, height: height)
      .delta(from: render(row - 1, configuration, columns: columns, width: width, height: height))
     let tall = render(row, configuration, columns: columns, width: width, height: height + 80)
      .delta(from: render(row - 1, configuration, columns: columns, width: width, height: height + 80))
     precondition(atSize.count > 30 && atSize.minY >= 3 && atSize.maxY < height - 3,
                  "\(layout) row \(row) must paint inside the visible \(width)x\(height) canvas")
     precondition(atSize.count == tall.count && atSize.maxY - atSize.minY == tall.maxY - tall.minY,
                  "\(layout) row \(row) at \(width)x\(height) is clipped or compressed versus the taller canvas (\(atSize), \(tall))")
     print("PASS: \(layout) \(width)x\(height), row \(row) changes \(atSize.count) pixels in y=\(atSize.minY)...\(atSize.maxY), equal to taller canvas")
    }
    let directory = ProcessInfo.processInfo.environment["CODECAPS_WIDGET_RENDER_DIR"] ?? NSTemporaryDirectory()
    try NSBitmapImageRep(cgImage: full.image).representation(using: .png, properties: [:])!
     .write(to: URL(fileURLWithPath: "\(directory)/widget-mac-dense-\(layout)-\(width).png"))
   }
   try verify(compact, columns: 1, cap: 9, mustSee: [7, 8, 9], layout: "compact")
   try verify(standard, columns: 1, cap: 6, mustSee: [6], layout: "standard")
   try verify(standard, columns: 2, cap: 12, mustSee: [12], layout: "two-column")
  }
 }
 @MainActor static func renderPhoneWidgetNames() throws {
  let now = Date()
  let named = SelectQuotaIntent()
  named.showsPlatformNames = true
  let compact = SelectQuotaIntent()
  precondition(!compact.showsPlatformNames)
  precondition(!CodeCapsWidgetEntry(date: now, platforms: []).showsPlatformNames)
  precondition(ProviderMarkView.usesTemplate(for: "provider-openai", style: .brand))
  precondition(ProviderMarkView.usesTemplate(for: "provider-zai", style: .brand))
  precondition(!ProviderMarkView.usesTemplate(for: "provider-minimax", style: .brand))
  let windows = [
   WidgetWindowItem(id: "5h", label: "5h", cadence: "5h", remainingPercent: 90,
                    resetAt: now.addingTimeInterval(7200), observedAt: now),
   WidgetWindowItem(id: "7d", label: "7d", cadence: "7d", remainingPercent: 90,
                    resetAt: now.addingTimeInterval(216000), observedAt: now)
  ]
  let platform = WidgetPlatformItem(id: "minimax", providerKey: "minimax", title: "MiniMax",
   subtitle: "", remainingPercent: 90, resetAt: nil, windows: windows)
  let directory = ProcessInfo.processInfo.environment["CODECAPS_WIDGET_RENDER_DIR"] ?? NSTemporaryDirectory()
  for (label, intent) in [("named", named), ("logos", compact)] {
   let entry = CodeCapsWidgetEntry(date: now, platforms: [platform], configuration: intent)
   precondition(entry.showsPlatformNames == (label == "named"))
   for width in [292, 338] {
    let content = OverviewMediumView(entry: entry, usesPhoneRows: true)
     .frame(width: CGFloat(width), height: 158).background(.white).environment(\.colorScheme, .light)
    let renderer = ImageRenderer(content: content)
    guard let image = renderer.cgImage else { fatalError("iPhone widget name mode did not render") }
    precondition(image.width == width && image.height == 158)
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
     .write(to: URL(fileURLWithPath: "\(directory)/widget-phone-\(label)-\(width).png"))
   }
  }
  for columns in [1, 2] {
   for mode in [WidgetQuotasPerProvider.oneQuota, .twoIfAvailable] {
    let entry = CodeCapsWidgetEntry(date: now, platforms: [platform])
    for (appearance, scheme, background) in [
     ("light", ColorScheme.light, Color.white), ("dark", ColorScheme.dark, Color(white: 0.18))
    ] {
     let content = OverviewMediumView(entry: entry, columns: columns, quotasPerProvider: mode, usesPhoneRows: true)
      .frame(width: 338, height: 158).background(background).environment(\.colorScheme, scheme)
     guard let image = ImageRenderer(content: content).cgImage else { fatalError("iPhone quota layout did not render") }
     try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
      .write(to: URL(fileURLWithPath: "\(directory)/widget-phone-quotas-\(columns)-\(mode.rawValue)-\(appearance).png"))
    }
   }
  }
  print("PASS: iPhone widget defaults to logos-only and preserves explicit names and quota choices")
 }
 @MainActor static func renderAutomaticWidgetHeader() throws {
  let date = Date(timeIntervalSince1970: 1_790_013_600)
  let observed = date.addingTimeInterval(-165)
  let reset = date.addingTimeInterval(9_180)
  let window = WidgetWindowItem(id: "weekly", label: "7d", cadence: "7d", remainingPercent: 0,
                                resetAt: reset, isExhausted: true, observedAt: observed)
  let platform = WidgetPlatformItem(id: "openai", providerKey: "openai", title: "Codex", subtitle: "",
                                    remainingPercent: 0, resetAt: reset, windows: [window])
  let update = SelectQuotaIntent()
  update.headerStyle = .updatedTime
  let defaultEntry = CodeCapsWidgetEntry(date: date, platforms: [platform], lastUpdated: observed)
  let explicitEntry = CodeCapsWidgetEntry(date: date, platforms: [platform], lastUpdated: observed, configuration: update)
  let automatic = OverviewMediumView.automaticHeader(usesPhoneRows: false)
  let phoneAutomatic = OverviewMediumView.automaticHeader(usesPhoneRows: true)
  precondition(defaultEntry.headerCaption(default: phoneAutomatic, shown: 1) == nil)
  precondition(defaultEntry.headerCaption(default: automatic, shown: 1) == "1 Tracked Plan")
  let label = DateFormatter.localizedString(from: observed, dateStyle: .none, timeStyle: .short)
  precondition(explicitEntry.headerCaption(default: automatic, shown: 1) == "Updated \(label)")
  precondition(explicitEntry.headerCaption(default: phoneAutomatic, shown: 1) == "Updated \(label)")
  let noBrand = SelectQuotaIntent()
  noBrand.showsLogo = false
  let noHeader = CodeCapsWidgetEntry(date: date, platforms: [platform], configuration: noBrand)
  precondition(!noHeader.showsLogo && noHeader.headerCaption(default: phoneAutomatic, shown: 1) == nil)
  precondition(label != DateFormatter.localizedString(from: reset, dateStyle: .none, timeStyle: .short))
  let directory = ProcessInfo.processInfo.environment["CODECAPS_WIDGET_RENDER_DIR"] ?? NSTemporaryDirectory()
  for phone in [false, true] {
   for (kind, entry) in [("default", defaultEntry), ("updated", explicitEntry)] {
    let contents = OverviewMediumView(entry: entry, usesPhoneRows: phone)
     .frame(width: 338, height: 158).background(.white).environment(\.colorScheme, .light)
    guard let image = ImageRenderer(content: contents).cgImage else { fatalError("medium header did not render") }
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
     .write(to: URL(fileURLWithPath: "\(directory)/header-\(phone ? "iphone" : "mac")-\(kind).png"))
   }
  }
  print("PASS: default iPhone headers omit tracking count; Mac and explicit update time are preserved")
 }
 @MainActor static func main() async throws {
  precondition(NSImage(named: NSImage.Name("provider-openai")) != nil, "provider marks must resolve in native fixtures")
  if ProcessInfo.processInfo.environment["CODECAPS_WIDGET_OVERVIEW_ONLY"] == "1" {
   try renderMacLayouts()
   try renderDenseMacLayouts()
   try renderPhoneWidgetNames()
   try renderAutomaticWidgetHeader()
   return
  }
  try renderMacLayouts()
  try renderDenseMacLayouts()
  try renderPhoneWidgetNames()
  try renderAutomaticWidgetHeader()
  try await checkSemantics()
  try renderPhoneRows()
  let now=Date()
  var platforms = [WidgetPlatformItem(id:"claude",providerKey:"anthropic",title:"Claude",subtitle:"",remainingPercent:85,resetAt:now.addingTimeInterval(12000),windows:[
   WidgetWindowItem(id:"claude-5h",label:"5-hour",cadence:"5h",remainingPercent:85,resetAt:now.addingTimeInterval(12000)),
   WidgetWindowItem(id:"claude-7d",label:"7-day",cadence:"7d",remainingPercent:nil,resetAt:now.addingTimeInterval(400000))
  ]), WidgetPlatformItem(id:"muse-assist",providerKey:"muse-assist",title:"Muse Assist",subtitle:"",remainingPercent:0,resetAt:now.addingTimeInterval(364000),windows:[
   WidgetWindowItem(id:"weekly",label:"Weekly",cadence:"7d",remainingPercent:0,resetAt:now.addingTimeInterval(364000)),
   WidgetWindowItem(id:"extra",label:"Extra balance",cadence:"Other limit",remainingPercent:nil,resetAt:nil,isExtraAllowance:true,absoluteRemaining:42)
  ])]
  // Selection check only - NOT appended to the gallery array, so the rendered
  // gallery input stays identical to main (placeholders already include a
  // MiniMax row; appending this one rendered a duplicate).  The supplementary
  // video daily never takes a bar from the plan's own windows:  the pair
  // stays the 5-hour and weekly coding windows (owner 2026-11-06: "Widget
  // says 1d instead of 7d").  The video row here carries the rewritten
  // display label the widget actually receives ("1d window" - the rewrite
  // drops the video tokens), so only the carried identity flag keeps it off
  // a bar (Kody review, PR #367).
  let minimaxVideo = WidgetPlatformItem(id:"minimax-video-check",providerKey:"minimax",title:"MiniMax",subtitle:"",remainingPercent:5,resetAt:now.addingTimeInterval(300000),windows:[
   WidgetWindowItem(id:"minimax-5h",label:"5-hour window",cadence:"5h",remainingPercent:81,resetAt:now.addingTimeInterval(7000)),
   WidgetWindowItem(id:"minimax-video",label:"1d window",cadence:"1d",remainingPercent:100,resetAt:now.addingTimeInterval(70000),isSupplementaryVideoQuota:true),
   WidgetWindowItem(id:"minimax-7d",label:"weekly window",cadence:"7d",remainingPercent:5,resetAt:now.addingTimeInterval(300000))
  ])
  precondition(minimaxVideo.dualWindows()?.window1.id == "minimax-5h")
  precondition(minimaxVideo.dualWindows()?.window2.id == "minimax-7d")

  // Wire-level checks through the real parse path:  the payload shape the Mac
  // actually publishes, so construction-time behavior is pinned, not just the
  // post-construction selection above.
  // The exact wire capture QA saved from the real feed at 07:49 (committed
  // verbatim at Tests/Fixtures/qa3-wire-regression-fixture.json):  the
  // identities and readings that broke two dedupe designs - the codecaps 5h
  // and the collector weekly share series "general", the collector's 5h is
  // series "minimax:coding-plan", and the video windows share series "video"
  // across cadences.  The parse runs at a fixed "now" just after the capture
  // so freshness and resets stay deterministic.  The contract asserted here:
  // one allowance merges across producers, one model's cadences stay
  // separate, video never folds into plan, Copilot's buckets keep rows.
  let fxNow = ISO8601DateFormatter().date(from: "2026-11-06T07:50:00Z")!
  let fxPath = ProcessInfo.processInfo.environment["WIRE_FIXTURE"] ?? "Tests/Fixtures/qa3-wire-regression-fixture.json"
  guard let fxData = try? Data(contentsOf: URL(fileURLWithPath: fxPath)) else {
   fatalError("wire fixture missing at \(fxPath)")
  }
  let fx = WidgetPresentation.parseSnapshot(data: fxData, now: fxNow)
  let fxm = fx.first { $0.providerKey.contains("minimax") || $0.id.contains("minimax") }
  let fxIds = fxm?.windows.map { $0.id } ?? []
  let phone5h = "[\"producer\",\"4f938669-72f9-4386-8808-6408a031ab4d\",\"general\"]"
  let macWeekly = "[\"producer\",\"Mac.Jays.Services\",\"general\"]"
  let phoneVideo = "[\"producer\",\"4f938669-72f9-4386-8808-6408a031ab4d\",\"video\"]"
  let macVideo = "[\"producer\",\"Mac.Jays.Services\",\"video\"]"
  precondition(fxm?.windows.count == 4, "fixture MiniMax should parse to 4 rows (5h plan, 7d plan, 1d video, 7d video): \(fxIds)")
  precondition(fxIds.contains(phone5h), "the fresher codecaps copy should win the merged 5h plan row: \(fxIds)")
  precondition(fxm?.windows.first { $0.id == macWeekly }?.remainingPercent == 5, "the 5% plan weekly must survive")
  precondition(fxIds.contains(phoneVideo) && fxIds.contains(macVideo), "both video cadences keep rows: \(fxIds)")
  precondition(fxm?.windows.filter { $0.isSupplementaryVideoQuota }.count == 2, "both video rows flagged")
  precondition(fxm?.windows.filter { !$0.isSupplementaryVideoQuota }.count == 2, "exactly the two plan rows unflagged")
  precondition(fxm?.dualWindows()?.window1.id == phone5h, "the pair must open on the plan 5h")
  precondition(fxm?.dualWindows()?.window2.id == macWeekly, "the pair must hold the plan weekly, never a video row")
  // The plan's cap state must ignore the supplementary video rows:  with
  // the plan's own windows holding headroom, no video reading may report
  // the plan capped (Sentry review, PR #369).
  precondition(fxm?.atCapWindow(now: fxNow) == nil, "video rows must never cap the plan")
  // Cap-state exclusion, exercised at platform level with constructed items
  // (not wire shapes):  an exhausted video pool never caps a live plan;  an
  // exhausted plan window caps the plan even beside live video;  a
  // video-only platform keeps its own cap state through the all-window
  // fallback (Sentry review, PR #369).
  let capNow = Date()
  let planLive = WidgetWindowItem(id:"plan-5h",label:"5-hour window",cadence:"5h",remainingPercent:81,resetAt:capNow.addingTimeInterval(7000))
  let planSpent = WidgetWindowItem(id:"plan-5h",label:"5-hour window",cadence:"5h",remainingPercent:0,resetAt:capNow.addingTimeInterval(7000))
  let videoLive = WidgetWindowItem(id:"video-1d",label:"1d window",cadence:"1d",remainingPercent:100,resetAt:capNow.addingTimeInterval(70000),isSupplementaryVideoQuota:true)
  let videoSpent = WidgetWindowItem(id:"video-1d",label:"1d window",cadence:"1d",remainingPercent:0,resetAt:capNow.addingTimeInterval(70000),isSupplementaryVideoQuota:true)
  func capPlatform(_ id:String, _ ws:[WidgetWindowItem]) -> WidgetPlatformItem {
   WidgetPlatformItem(id:id,providerKey:"minimax",title:"MiniMax",subtitle:"",remainingPercent:nil,resetAt:nil,windows:ws)
  }
  precondition(capPlatform("spent-video-live-plan",[planLive,videoSpent]).atCapWindow(now:capNow) == nil, "an exhausted video pool must not cap a live plan")
  precondition(capPlatform("live-video-spent-plan",[planSpent,videoLive]).atCapWindow(now:capNow)?.id == "plan-5h", "an exhausted plan window caps the plan beside live video")
  precondition(capPlatform("video-only",[videoSpent]).atCapWindow(now:capNow)?.id == "video-1d", "a video-only platform keeps its own cap state via the fallback")
  // The gauge/caption path:  the picked window follows the same exclusion -
  // a spent video pool never wins .mostUrgent beside plan windows, and a
  // video-only platform still picks its video window (QA focus-small pixel:
  // gauge headlined video 0% beside a plan at 5%).
  precondition(capPlatform("spent-video-live-plan",[planLive,videoSpent]).controllingWindow(.mostUrgent)?.id == "plan-5h", "a spent video pool must never win the gauge pick beside plan windows")
  precondition(capPlatform("video-only",[videoSpent]).controllingWindow(.mostUrgent)?.id == "video-1d", "a video-only platform still picks its video window")
  print("PASS: cap-state video exclusion - video never caps plan, plan caps itself, video-only falls back")
  let fxc = fx.first { $0.providerKey.contains("copilot") || $0.id.contains("copilot") }
  precondition(fxc?.windows.count == 3, "copilot buckets collapsed: \(fxc?.windows.count ?? -1)")
  precondition(fxc?.windows.contains { $0.remainingPercent == 0 } == true, "the exhausted Premium row must stay visible")
  print("PASS: real wire fixture - MiniMax 4 rows, pair 5h+weekly plan, video separate, Copilot 3")
  // The qa4 wire capture (2026-11-06 09:24, committed verbatim at
  // Tests/Fixtures/qa4-xai-wire-counterexample.json):  xAI's single
  // subscription credit pool seen by two producers - the phone's codecaps
  // reader (series "grok:subscription" from id local-mac:grok:subscription)
  // and the collector (bucketId "xai:subscription").  Same canonical
  // providerKey, canonical cadence 7d, same reset second, same 79% reading;
  // the app's UnifiedSubscriptionPool already unifies the vocabularies.
  // Two identical 7d 79% bars on the qa4-01/10/11 home was the duplicate;
  // the merged row keeps the fresher phone copy.
  let xaiNow = ISO8601DateFormatter().date(from: "2026-11-06T09:25:00Z")!
  let xaiPath = ProcessInfo.processInfo.environment["XAI_WIRE_FIXTURE"] ?? "Tests/Fixtures/qa4-xai-wire-counterexample.json"
  guard let xaiData = try? Data(contentsOf: URL(fileURLWithPath: xaiPath)) else {
   fatalError("xai wire fixture missing at \(xaiPath)")
  }
  let xaifx = WidgetPresentation.parseSnapshot(data: xaiData, now: xaiNow)
  let xaip = xaifx.first { $0.providerKey == "xai" }
  let xaiIds = xaip?.windows.map { $0.id } ?? []
  precondition(xaip?.windows.count == 1, "the two producer copies of the one xAI subscription pool must merge: \(xaiIds)")
  precondition(xaiIds.first == "[\"producer\",\"4f938669-72f9-4386-8808-6408a031ab4d\",\"grok:subscription\"]", "the fresher phone copy should win the merged xAI row: \(xaiIds)")
  precondition(xaip?.windows.first?.remainingPercent == 79, "the merged xAI row keeps the 79% reading")
  print("PASS: xai wire fixture - one subscription pool, one 7d row, fresher copy wins")
  // The qa6 wire captures (committed verbatim under qa6-harness/):  the
  // video cap-state exclusion exercised end-to-end through the real
  // parseSnapshot path on actual wire payloads - the discriminating cases
  // QA ran red on the pre-fix head and green after.
  let q6Now = ISO8601DateFormatter().date(from: "2026-11-06T10:30:00Z")!
  let q6Dir = ProcessInfo.processInfo.environment["QA6_FIXTURE_DIR"] ?? "qa6-harness"
  func q6load(_ name:String) -> [WidgetPlatformItem] {
   guard let d = try? Data(contentsOf: URL(fileURLWithPath: q6Dir + "/" + name)) else {
    fatalError("qa6 fixture missing at \(q6Dir)/\(name)")
   }
   return WidgetPresentation.parseSnapshot(data: d, now: q6Now)
  }
  // A: spent video (0%) beside live plan windows (78% 5h, 5% 7d) - the video
  // pool must not cap the plan, the headline reads the plan (5), the pair
  // opens on the plan 5h, and the gauge pick stays on the plan.
  let q6a = q6load("qa6-a-spent-video-live-plan.json").first { $0.providerKey == "minimax" }!
  precondition(q6a.windows.count == 4, "qa6 A: expected 4 rows, got \(q6a.windows.map { $0.id })")
  precondition(q6a.windows.filter { $0.isSupplementaryVideoQuota }.count == 2, "qa6 A: both video rows flagged")
  precondition(q6a.atCapWindow(now: q6Now) == nil, "qa6 A: spent video must not cap a live plan via the wire path")
  precondition(q6a.remainingPercent == 5, "qa6 A: headline derives from plan windows (5), not the spent video (0): \(String(describing: q6a.remainingPercent))")
  precondition(q6a.isExhausted == false, "qa6 A: platform must not read exhausted")
  precondition(q6a.dualWindows()?.window1.id == phone5h, "qa6 A: pair opens on plan 5h")
  precondition(q6a.controllingWindow(.mostUrgent)?.id == macWeekly, "qa6 A: most urgent is the plan weekly at 5%, never the spent video: \(String(describing: q6a.controllingWindow(.mostUrgent)?.id))")
  precondition(q6a.controllingWindow(.mostHeadroom)?.id == phone5h, "qa6 A: most headroom is the plan 5h at 78%")
  // B: spent plan 5h (0%) beside live video (100%) - the plan caps itself.
  let q6b = q6load("qa6-b-spent-plan-live-video.json").first { $0.providerKey == "minimax" }!
  precondition(q6b.windows.count == 4, "qa6 B: expected 4 rows, got \(q6b.windows.map { $0.id })")
  precondition(q6b.atCapWindow(now: q6Now)?.id == phone5h, "qa6 B: the spent plan 5h caps the platform: \(String(describing: q6b.atCapWindow(now: q6Now)?.id))")
  precondition(q6b.isExhausted == true, "qa6 B: platform reads exhausted")
  precondition(q6b.controllingWindow(.mostUrgent)?.id == phone5h, "qa6 B: gauge pick is the spent plan 5h at 0%")
  // C: video-only platform, its one video spent - the all-window fallback
  // keeps the video cap and the gauge picks it.
  let q6c = q6load("qa6-c-video-only-spent.json").first { $0.providerKey == "minimax" }!
  precondition(q6c.windows.count == 1, "qa6 C: expected 1 row, got \(q6c.windows.map { $0.id })")
  precondition(q6c.windows.first?.isSupplementaryVideoQuota == true, "qa6 C: the row is flagged video")
  precondition(q6c.atCapWindow(now: q6Now)?.id == phoneVideo, "qa6 C: video-only fallback binds the video window: \(String(describing: q6c.atCapWindow(now: q6Now)?.id))")
  precondition(q6c.isExhausted == true, "qa6 C: platform reads exhausted")
  precondition(q6c.controllingWindow(.mostUrgent)?.id == phoneVideo, "qa6 C: video-only gauge pick is the video window")
  print("PASS: qa6 wire fixtures - spent video never caps/picks over a live plan, spent plan caps itself, video-only falls back")
  let edgePlatforms = platforms
  platforms += WidgetPresentation.placeholders
  platforms.append(WidgetPlatformItem(id:"overflow",providerKey:"codex",title:"Overflow plan",subtitle:"",remainingPercent:50,resetAt:nil,windows:[]))
  precondition(edgePlatforms[1].usableMuseExtra?.absoluteRemaining == 42)
  precondition(edgePlatforms[1].atCapWindow()?.remainingPercent == 0)
  precondition(platforms[1].usableMuseExtra?.absoluteRemaining == 42)
  precondition(platforms[1].atCapWindow()?.remainingPercent == 0)
  let entry=CodeCapsWidgetEntry(date:Date(),platforms:platforms,lastUpdated:Date())
  // Render the antigravity pool through the real wire parse, so the gallery
  // shows the pool row and its single Argon detail exactly as the widget
  // draws them:  one "Argon limit" row beside the pool meters, and the pool
  // headline read from the pool's own windows, never the spent detail.
  let antiStamp = ISO8601DateFormatter().string(from: Date())
  let antiReset = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
  func antiWire(_ id: String, _ token: String?, _ percent: Double?, _ label: String, model: String? = nil) -> [String: Any] {
   var value: [String: Any] = ["id":id, "provider":"google-antigravity", "providerKey":"google-antigravity",
       "label":label, "occurredAt":antiStamp, "reportedAt":antiStamp, "resetAt":antiReset]
   value["window"] = token; value["remainingPercent"] = percent
   value["modelId"] = model
   return value
  }
  let antiPayload = [
   antiWire("raw:gemini:5h", "5h", 7, "Gemini 5-hour"),
   antiWire("antigravity:gemini:5h", "5h", 63, "Gemini Models 5-hour"),
   antiWire("antigravity:gemini:weekly", "7d", 1, "Gemini Models Weekly"),
   antiWire("gemini:argon", "5h", 0, "Gemini Argon", model:"Argon")
  ]
  let antiParsed = WidgetPresentation.parseSnapshot(data: try JSONSerialization.data(withJSONObject:["windows":antiPayload]))
  let geminiPlatform = antiParsed.first { $0.id == "antigravity-gemini" }!
  let antiEntry = CodeCapsWidgetEntry(date:Date(), platforms:[geminiPlatform], lastUpdated:Date())
  // One capped weekly allowance plus a confirmed count-only Extra balance.
  let extraProbeTime = Date()
  let cappedWeek = WidgetWindowItem(id: "muse-assist:7d", label: "Weekly", cadence: "7d",
    remainingPercent: 0, resetAt: extraProbeTime.addingTimeInterval(3600),
    isExhausted: true, observedAt: extraProbeTime)
  func cappedMuse(observedAt: Date) -> WidgetPlatformItem {
    let count = WidgetWindowItem(id: "muse-assist:extra", label: "Additional tokens",
      cadence: "Other limit", remainingPercent: nil, resetAt: nil,
      observedAt: observedAt, isExtraAllowance: true, absoluteRemaining: 42)
    return WidgetPlatformItem(id: "muse-assist", providerKey: "muse-assist", title: "Muse Assist",
      subtitle: "", remainingPercent: 0, resetAt: cappedWeek.resetAt, windows: [cappedWeek, count])
  }
  let atCapFresh = cappedMuse(observedAt: extraProbeTime)
  let atCapStale = cappedMuse(observedAt: extraProbeTime.addingTimeInterval(-7200))
  precondition(atCapFresh.atCapWindow(now: extraProbeTime)?.id == cappedWeek.id)
  precondition(PhoneWidgetPlanRow(platform: atCapFresh, pick: .mostUrgent, quotasPerProvider: .twoIfAvailable,
                                  detailScope: nil, now: extraProbeTime).confirmedExtra?.displayPercent == "42 left")
  precondition(PhoneWidgetPlanRow(platform: atCapStale, pick: .mostUrgent, quotasPerProvider: .twoIfAvailable,
                                  detailScope: nil, now: extraProbeTime).confirmedExtra == nil)
  let capEntry = CodeCapsWidgetEntry(date: extraProbeTime, platforms: [atCapFresh], lastUpdated: extraProbeTime)
  let staleCapEntry = CodeCapsWidgetEntry(date: extraProbeTime, platforms: [atCapStale], lastUpdated: extraProbeTime)
  let capGallery = HStack(alignment: .top) {
    OverviewMediumView(entry: capEntry, usesPhoneRows: true).frame(width: 338, height: 158)
    OverviewLargeView(entry: staleCapEntry, usesPhoneRows: true).frame(width: 338, height: 354)
  }
  let capRenderer = ImageRenderer(content: capGallery)
  guard let capImage = capRenderer.cgImage else { fatalError("Count-only Extra render unavailable") }
  let capBitmap = NSBitmapImageRep(cgImage: capImage)
  try capBitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath:
    "\(ProcessInfo.processInfo.environment["CODECAPS_WIDGET_RENDER_DIR"] ?? NSTemporaryDirectory())/widget-gallery-muse-extra.png"))

  // The untimed Extra and timed weekly track have the same pixel center.
  let alignedBars = HStack(spacing: 0) {
   CompanionUsageBar(remainingPercent: 100, elapsedFraction: 0.5, height: 10).frame(width: 100)
   CompanionUsageBar(remainingPercent: 100, height: 10).frame(width: 100)
  }.background(.white).environment(\.colorScheme, .light)
  let alignmentRenderer = ImageRenderer(content: alignedBars)
  alignmentRenderer.scale = 2
  guard let alignmentImage = alignmentRenderer.cgImage else { fatalError("Meter alignment render unavailable") }
  let alignmentBitmap = NSBitmapImageRep(cgImage: alignmentImage)
  func barRows(at x: Int) -> [Int] {
   (0..<alignmentBitmap.pixelsHigh).filter { y in
    guard let color = alignmentBitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
    return color.greenComponent - color.redComponent > 0.10
   }
  }
  let timedRows = barRows(at: 50)
  precondition(!timedRows.isEmpty && timedRows == barRows(at: 250),
               "Pace marker changed the vertical position of the usage track")
  for (name,scheme) in [("light",ColorScheme.light),("dark",ColorScheme.dark)] {
   let view=HStack(alignment:.top,spacing:20) {
    VStack {
     Text("Large overview").font(.caption)
     OverviewLargeView(entry:entry, usesPhoneRows:true).frame(width:338,height:354)
    }
    VStack {
     Text("In-widget plan details").font(.caption)
     WidgetPlanDetailView(platform:platforms[0],entry:entry).padding(14).frame(width:338,height:354)
    }
   }.padding(16).background(scheme == .dark ? Color.black : Color.white).environment(\.colorScheme,scheme)
   let renderer=ImageRenderer(content:view);renderer.scale=2
   guard let img=renderer.cgImage else {fatalError("render unavailable")}
   let rep=NSBitmapImageRep(cgImage:img)
   try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"\(ProcessInfo.processInfo.environment["CODECAPS_WIDGET_RENDER_DIR"] ?? NSTemporaryDirectory())/widget-gallery-"+name+".png"))
   let antiView=HStack(alignment:.top,spacing:20) {
    VStack {
     Text("Large overview (antigravity pool)").font(.caption)
     OverviewLargeView(entry:antiEntry, usesPhoneRows:true).frame(width:338,height:354)
    }
    VStack {
     Text("In-widget plan details (antigravity pool)").font(.caption)
     WidgetPlanDetailView(platform:geminiPlatform,entry:antiEntry).padding(14).frame(width:338,height:354)
    }
   }.padding(16).background(scheme == .dark ? Color.black : Color.white).environment(\.colorScheme,scheme)
   let antiRenderer=ImageRenderer(content:antiView);antiRenderer.scale=2
   guard let antiImg=antiRenderer.cgImage else {fatalError("render unavailable")}
   let antiRep=NSBitmapImageRep(cgImage:antiImg)
   try antiRep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"\(ProcessInfo.processInfo.environment["CODECAPS_WIDGET_RENDER_DIR"] ?? NSTemporaryDirectory())/widget-gallery-antigravity-"+name+".png"))
  }
 }
}

