import Charts
import QuotaCore
import SwiftUI

private enum HistorySpan: String, CaseIterable, Identifiable {
    case day = "24h"
    case week = "7d"

    var id: String { rawValue }
    var interval: TimeInterval { self == .day ? 86_400 : 7 * 86_400 }
}

private struct HistoryPoint: Identifiable {
    let id: String
    let series: String
    let windowLabel: String
    let observedAt: Date
    let remainingPercent: Double
    let reset: Bool
    let isVendorReset: Bool
    /// A mid-cycle rise that did not reach the level a vendor reset has to
    /// reach, so a change of plan is the likelier reason.
    let isPlanChange: Bool
}

/// Chart actual observations from the selected quota source. A reset,
/// account switch, or observation gap starts a new line.
struct UsageHistoryView: View {
    @ObservedObject var model: MonitorModel
    @ObservedObject var state: ConsoleState
    let row: DisplaySection
    @State private var span: HistorySpan = .day
    @State private var samples: [AnomalyDetector.Sample] = []

    init(model: MonitorModel, state: ConsoleState, row: DisplaySection) {
        self.model = model
        self.state = state
        self.row = row
    }

    private var now: Date { model.now }
    private var start: Date { now.addingTimeInterval(-span.interval) }
    private var primaryWindows: [QuotaWindowSnapshot] {
        row.section.windows.filter { !$0.window.isSupplementaryVideoQuota }
    }
    private var windowIds: Set<String> { Set(primaryWindows.map { $0.window.id }) }
    private var focusedWindowId: String? {
        guard let id = state.selectedWindowId, windowIds.contains(id) else { return nil }
        return id
    }
    private var inspectedSnapshot: QuotaWindowSnapshot? {
        if let focusedWindowId {
            return primaryWindows.first { $0.window.id == focusedWindowId }
        }
        return row.driving
    }
    private var relevantSamples: [AnomalyDetector.Sample] {
        return samples.filter { $0.providerKey == row.providerKey && windowIds.contains($0.windowId)
            && $0.observedAt >= start && $0.observedAt <= now
            && (focusedWindowId == nil || $0.windowId == focusedWindowId) }
    }
    private var points: [HistoryPoint] {
        let labelCounts = Dictionary(grouping: primaryWindows, by: { $0.window.label })
            .mapValues(\.count)
        let labels = primaryWindows.enumerated().reduce(into: [String: String]()) { labels, item in
            let (index, snapshot) = item
            let label = snapshot.window.label
            labels[snapshot.window.id] = (labelCounts[label] ?? 0) > 1
                ? "\(label) · \(snapshot.window.source ?? "window") \(index + 1)" : label
        }
        let byWindow = Dictionary(grouping: relevantSamples, by: \.windowId)
        return byWindow.keys.sorted().flatMap { windowId in
            let segments = AnomalyDetector.historySegments(samples: byWindow[windowId] ?? [], now: now,
                                                           maxGap: 45 * 60)
            return segments.enumerated().flatMap { segmentIndex, segment in
                let sorted = segment.sorted { $0.observedAt < $1.observedAt }
                let earlier = segmentIndex == 0 ? nil : segments[segmentIndex - 1].last
                return sorted.enumerated().compactMap { index, sample -> HistoryPoint? in
                    guard let percent = sample.remainingPercent else { return nil }
                    let prevSample = index > 0 ? sorted[index - 1] : earlier
                    let reset = index == 0 && (earlier.map { previous in
                        (previous.resetAt.map { $0 > previous.observedAt && $0 <= sample.observedAt } ?? false)
                            || (previous.periodStart != nil && sample.periodStart != nil && previous.periodStart != sample.periodStart)
                    } ?? false)
                    let lastPercent = prevSample?.remainingPercent ?? 100.0
                    let midWindow = sample.resetAt.map { sample.observedAt < $0.addingTimeInterval(-60) } ?? true
                    let jumpedToFull = percent >= 99.5 && lastPercent < 98.0
                    let surgedMidWindow = lastPercent < 80.0 && percent >= 95.0
                    let quotaHandedBack = percent >= lastPercent + 30.0
                    let resetDateJumpedEarly = prevSample?.resetAt.map { oldReset in
                        sample.resetAt.map { newReset in
                            newReset > oldReset && sample.observedAt < oldReset.addingTimeInterval(-60)
                        } ?? false
                    } ?? false
                    let quotaIncreased = percent >= lastPercent + 5.0
                    let roseMidWindow = midWindow && (percent >= lastPercent + 15.0 || jumpedToFull || surgedMidWindow || quotaHandedBack)
                    let rose = (midWindow && (jumpedToFull || surgedMidWindow || quotaHandedBack))
                        || (resetDateJumpedEarly && quotaIncreased)
                        || roseMidWindow
                    // The same rule the alarm uses, so the chart and the
                    // notification never disagree: a mid-cycle rise is a vendor
                    // reset only when the quota actually came back to near
                    // full.  Owner ruling 2026-10-20.  Below that floor the
                    // likelier reason is that the plan changed, and the point
                    // is marked as that rather than as a reset.
                    let isVendorReset = rose && percent >= ResetAlarmPolicy.vendorRestoreLevel
                    let isPlanChange = rose && percent < ResetAlarmPolicy.vendorRestoreLevel
                    return HistoryPoint(id: "\(windowId):\(segmentIndex):\(index)",
                                        series: "\(windowId):\(segmentIndex)",
                                        windowLabel: labels[windowId] ?? "Quota window",
                                        observedAt: sample.observedAt,
                                        remainingPercent: percent,
                                        reset: reset,
                                        isVendorReset: isVendorReset,
                                        isPlanChange: isPlanChange)
                }
            }
        }
    }
    private var alerts: [RunawayAlertRecord] {
        let rowCanonical = quotaProviderKey(row.providerKey, providerKey: row.providerKey)
        let localIDs = model.localHistoryWindowIDs(for: row)
        return model.runawayAlertHistory.filter { alert in
            guard localIDs.contains(alert.windowId) else { return false }
            let alertCanonical = quotaProviderKey(alert.providerKey, providerKey: alert.providerKey)
            let matchesProvider = alert.providerKey == row.providerKey || alertCanonical == rowCanonical
            return matchesProvider
                && windowIds.contains(alert.windowId)
                && (focusedWindowId == nil || alert.windowId == focusedWindowId)
                && alert.timestamp >= start && alert.timestamp <= now
        }
    }
    private var resetAlerts: [ResetAlertRecord] {
        let rowCanonical = quotaProviderKey(row.providerKey, providerKey: row.providerKey)
        let localIDs = model.localHistoryWindowIDs(for: row)
        return model.resetAlertHistory.filter { alert in
            guard alert.windowId.map({ localIDs.contains($0) }) ?? !localIDs.isEmpty else { return false }
            let alertCanonical = quotaProviderKey(alert.providerKey, providerKey: alert.providerKey)
            let matchesProvider = alert.providerKey == row.providerKey || alertCanonical == rowCanonical
            let matchesWindow = alert.windowId.map { windowIds.contains($0) } ?? true
            let matchesFocus = focusedWindowId == nil || alert.windowId == nil || alert.windowId == focusedWindowId
            return matchesProvider && matchesWindow && matchesFocus
                && alert.timestamp >= start && alert.timestamp <= now
        }
    }

    private struct HistoryAlertItem: Identifiable {
        enum Kind {
            case runaway(RunawayAlertRecord)
            case reset(ResetAlertRecord)
            case vendorPoint(HistoryPoint)
            case planChangePoint(HistoryPoint)
        }
        let id: String
        let timestamp: Date
        let windowId: String?
        let label: String
        let kind: Kind
    }

    private func allRecentAlerts(points: [HistoryPoint]) -> [HistoryAlertItem] {
        let runawayItems: [HistoryAlertItem] = alerts.map { alert in
            HistoryAlertItem(
                id: "runaway:\(alert.id)",
                timestamp: alert.timestamp,
                windowId: alert.windowId,
                label: "\(alert.windowLabel) · \(alert.timestamp.formatted(date: .abbreviated, time: .shortened)) · \(alert.multiplier.formatted(.number.precision(.fractionLength(1))))× runaway",
                kind: .runaway(alert)
            )
        }
        let resetItems: [HistoryAlertItem] = resetAlerts.map { alert in
            let badge = alert.isPlanChange ? "Plan Change" : (alert.isVendorReset ? "Vendor Reset" : "Reset")
            return HistoryAlertItem(
                id: "reset:\(alert.id)",
                timestamp: alert.timestamp,
                windowId: alert.windowId,
                label: "\(alert.windowLabel) · \(alert.timestamp.formatted(date: .abbreviated, time: .shortened)) · \(badge) (\(alert.remainingPercent)%)",
                kind: .reset(alert)
            )
        }
        let vendorPointItems: [HistoryAlertItem] = points.filter(\.isVendorReset).compactMap { point in
            if resetItems.contains(where: { abs($0.timestamp.timeIntervalSince(point.observedAt)) < 300 }) {
                return nil
            }
            let windowId = point.series.components(separatedBy: ":").first
            return HistoryAlertItem(
                id: "vendorPoint:\(point.id)",
                timestamp: point.observedAt,
                windowId: windowId,
                label: "\(point.windowLabel) · \(point.observedAt.formatted(date: .abbreviated, time: .shortened)) · Vendor Reset (\(Int(point.remainingPercent.rounded()))%)",
                kind: .vendorPoint(point)
            )
        }
        // A mid-cycle rise that landed below the level a vendor reset has to
        // reach is shown under its own name, so the owner can see the
        // difference between a refill and a change of plan.
        let planChangePointItems: [HistoryAlertItem] = points.filter(\.isPlanChange).compactMap { point in
            if resetItems.contains(where: { abs($0.timestamp.timeIntervalSince(point.observedAt)) < 300 }) {
                return nil
            }
            let windowId = point.series.components(separatedBy: ":").first
            return HistoryAlertItem(
                id: "planChangePoint:\(point.id)",
                timestamp: point.observedAt,
                windowId: windowId,
                label: "\(point.windowLabel) · \(point.observedAt.formatted(date: .abbreviated, time: .shortened)) · Plan Change (\(Int(point.remainingPercent.rounded()))%)",
                kind: .planChangePoint(point)
            )
        }
        var combined = runawayItems + resetItems + vendorPointItems + planChangePointItems
        combined.sort { $0.timestamp > $1.timestamp }
        return combined
    }

    private var selectedAlert: RunawayAlertRecord? {
        guard let selected = state.selectedTimestamp else { return nil }
        let rowCanonical = quotaProviderKey(row.providerKey, providerKey: row.providerKey)
        let localIDs = model.localHistoryWindowIDs(for: row)
        return model.runawayAlertHistory.first { alert in
            guard localIDs.contains(alert.windowId) else { return false }
            let alertCanonical = quotaProviderKey(alert.providerKey, providerKey: alert.providerKey)
            let matchesProvider = alert.providerKey == row.providerKey || alertCanonical == rowCanonical
            return matchesProvider
                && (focusedWindowId == nil || alert.windowId == focusedWindowId)
                && abs(alert.timestamp.timeIntervalSince(selected)) < 2
        }
    }
    private var selectedResetAlert: ResetAlertRecord? {
        guard let selected = state.selectedTimestamp else { return nil }
        let rowCanonical = quotaProviderKey(row.providerKey, providerKey: row.providerKey)
        let localIDs = model.localHistoryWindowIDs(for: row)
        return model.resetAlertHistory.first { alert in
            guard alert.windowId.map({ localIDs.contains($0) }) ?? !localIDs.isEmpty else { return false }
            let alertCanonical = quotaProviderKey(alert.providerKey, providerKey: alert.providerKey)
            let matchesProvider = alert.providerKey == row.providerKey || alertCanonical == rowCanonical
            return matchesProvider
                && (focusedWindowId == nil || alert.windowId == nil || alert.windowId == focusedWindowId)
                && abs(alert.timestamp.timeIntervalSince(selected)) < 120
        }
    }
    private func selectedVendorResetPoint(points: [HistoryPoint]) -> HistoryPoint? {
        guard let selected = state.selectedTimestamp else { return nil }
        return points.first { point in
            point.isVendorReset && abs(point.observedAt.timeIntervalSince(selected)) < 120
        }
    }

    private func selectedPlanChangePoint(points: [HistoryPoint]) -> HistoryPoint? {
        guard let selected = state.selectedTimestamp else { return nil }
        return points.first { point in
            point.isPlanChange && abs(point.observedAt.timeIntervalSince(selected)) < 120
        }
    }

    var body: some View {
        // The chart's points are the expensive part of this panel: the samples
        // are filtered, grouped by window and run through the anomaly detector
        // every time the property is read.  They are built once here and handed
        // to everything that needs them, so one body pass does that work once
        // instead of once per consumer.
        let points = self.points
        let recentAlerts = allRecentAlerts(points: points)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Usage History")
                        .font(.system(size: 16, weight: .semibold))
                    Text("\(row.title) · Quota remaining · local readings")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if primaryWindows.count > 1 {
                    Picker("Window", selection: Binding(
                        get: { focusedWindowId ?? "all" },
                        set: { (val: String) in
                            if val == "all" {
                                state.clearHistoryFocus()
                            } else {
                                state.selectWindow(val)
                            }
                        }
                    )) {
                        Text("All windows").tag("all")
                        ForEach(primaryWindows, id: \.window.id) { snapshot in
                            Text(snapshot.window.label).tag(snapshot.window.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .font(.system(size: 11))
                    .frame(maxWidth: 160)
                    .accessibilityLabel("Filter window")
                }
                Picker("History Range", selection: $span) {
                    ForEach(HistorySpan.allCases) { span in Text(span.rawValue).tag(span) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("History Range")
                .frame(width: 118)
            }
            if let focusedWindowId {
                HStack {
                    Text("Filtered to: \(primaryWindows.first { $0.window.id == focusedWindowId }?.window.label ?? focusedWindowId)")
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    Button("Show all windows") { state.clearHistoryFocus() }
                        .font(.system(size: 11))
                }
            }
            if points.isEmpty {
                ContentUnavailableView {
                    Label("No Usage History Yet", systemImage: "chart.xyaxis.line")
                } description: {
                    Text("CodeCaps hasn’t recorded a quota reading for this source in the selected range.")
                }
                .frame(minHeight: 190)
            } else {
                Chart {
                    ForEach(points) { point in
                        LineMark(x: .value("Time", point.observedAt),
                                 y: .value("Remaining", point.remainingPercent),
                                 series: .value("Segment", point.series))
                            .foregroundStyle(by: .value("Window", point.windowLabel))
                            .interpolationMethod(.linear)
                            .accessibilityLabel("\(point.windowLabel), \(Int(point.remainingPercent.rounded())) percent remaining at \(point.observedAt.formatted())")
                        if point.isVendorReset {
                            PointMark(x: .value("Time", point.observedAt),
                                      y: .value("Remaining", point.remainingPercent))
                                .symbol(.square)
                                .symbolSize(45)
                                .foregroundStyle(Color.green)
                                .accessibilityLabel("\(point.windowLabel) vendor reset to \(Int(point.remainingPercent.rounded())) percent at \(point.observedAt.formatted())")
                        } else if point.isPlanChange {
                            PointMark(x: .value("Time", point.observedAt),
                                      y: .value("Remaining", point.remainingPercent))
                                .symbol(.square)
                                .symbolSize(45)
                                .foregroundStyle(Theme.warning)
                                .accessibilityLabel("\(point.windowLabel) likely plan change to \(Int(point.remainingPercent.rounded())) percent at \(point.observedAt.formatted())")
                        } else {
                            PointMark(x: .value("Time", point.observedAt),
                                      y: .value("Remaining", point.remainingPercent))
                                .symbol(point.reset ? .diamond : .circle)
                                .symbolSize(point.reset ? 40 : 10)
                                .foregroundStyle(by: .value("Window", point.windowLabel))
                                .accessibilityLabel(point.reset
                                    ? "\(point.windowLabel) reset at \(point.observedAt.formatted())"
                                    : "\(point.windowLabel), \(Int(point.remainingPercent.rounded())) percent at \(point.observedAt.formatted())")
                        }
                    }
                    ForEach(alerts) { alert in
                        RuleMark(x: .value("Alert", alert.timestamp))
                            .foregroundStyle(Theme.warning)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .accessibilityLabel("Runaway usage alert for \(alert.windowLabel) at \(alert.timestamp.formatted())")
                    }
                }
                .chartYScale(domain: 0...100)
                .chartXScale(domain: start...now)
                .chartYAxis {
                    AxisMarks(values: [0, 25, 50, 75, 100]) { value in
                        AxisGridLine()
                        AxisValueLabel { if let percent = value.as(Int.self) { Text("\(percent)%") } }
                    }
                }
                .frame(height: 210)
                .accessibilityLabel("\(row.title) quota remaining over \(span.rawValue)")
                if points.count == 1 {
                    Text("Only one recorded reading in this range.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if let first = relevantSamples.map(\.observedAt).min(),
                   let last = relevantSamples.map(\.observedAt).max() {
                    Text("Recorded readings: \(first.formatted(date: .abbreviated, time: .shortened)) to \(last.formatted(date: .abbreviated, time: .shortened)).")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text("Each line is one quota window." + sentenceGap
                    + "Gaps separate unobserved time, account changes, and new quota periods." + sentenceGap
                    + "Diamonds mark scheduled resets; green squares mark mid-cycle vendor resets; amber squares mark likely plan changes; amber dashed lines mark runaway alerts.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Text("Burn stats are based on % of quota over time, unless absolute token data is available for the platform — in which case the detector prefers the absolute figures.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .multilineTextAlignment(.trailing)
            }
            if let inspectedSnapshot, !inspectedSnapshot.isFresh {
                Text(inspectedSnapshot.observedAt.map {
                    "This window last reported \($0.formatted(date: .abbreviated, time: .shortened))." + sentenceGap
                        + "The chart shows recorded history only."
                } ?? "This window's last report time is unavailable." + sentenceGap
                    + "The chart shows recorded history only.")
                    .font(.system(size: 11)).foregroundStyle(Theme.warning)
            }
            if let selected = state.selectedTimestamp {
                if let alert = selectedAlert {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Runaway Alert · \(alert.timestamp.formatted(date: .abbreviated, time: .shortened))")
                            .font(.system(size: 12, weight: .semibold))
                        Text(alert.summary).font(.system(size: 11))
                        if let rate = alert.ratePercentPerHour,
                           let comparison = alert.comparisonRatePercentPerHour {
                            Text("Measured \(rate.formatted(.number.precision(.fractionLength(1)))) percentage points/hour; \(alert.comparison): \(comparison.formatted(.number.precision(.fractionLength(1)))) points/hour.")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        if let coverage = alert.historyCoverageHours {
                            Text("Compared with \(coverage.formatted(.number.precision(.fractionLength(1)))) measured hours.")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.warning.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                } else if let resetAlert = selectedResetAlert {
                    // A plan change gets its own name and its own colour, so
                    // the owner can tell a refill from a change of plan at a
                    // glance.  Owner ruling 2026-10-20.
                    let accent: Color = resetAlert.isPlanChange ? Theme.warning : Color.green
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(resetAlert.isPlanChange
                                ? "Likely Plan Change · \(resetAlert.timestamp.formatted(date: .abbreviated, time: .shortened))"
                                : (resetAlert.isVendorReset
                                    ? "Vendor Reset · \(resetAlert.timestamp.formatted(date: .abbreviated, time: .shortened))"
                                    : "Quota Reset · \(resetAlert.timestamp.formatted(date: .abbreviated, time: .shortened))"))
                                .font(.system(size: 12, weight: .semibold))
                            if resetAlert.isVendorReset {
                                Text("Mid-cycle restore")
                                    .font(.system(size: 9, weight: .bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.2), in: Capsule())
                                    .foregroundStyle(Color.green)
                            } else if resetAlert.isPlanChange {
                                Text("Likely plan change")
                                    .font(.system(size: 9, weight: .bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Theme.warning.opacity(0.2), in: Capsule())
                                    .foregroundStyle(Theme.warning)
                            }
                        }
                        Text(resetAlert.title).font(.system(size: 11, weight: .medium))
                        Text(resetAlert.body).font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(resetAlert.isPlanChange
                            ? "\(resetAlert.planChangeWindowLabel ?? resetAlert.windowLabel) quota rose to \(resetAlert.planChangeRemainingPercent ?? resetAlert.remainingPercent)% remaining."
                            : "\(resetAlert.windowLabel) restored to \(resetAlert.remainingPercent)% quota remaining.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(accent.opacity(0.3), lineWidth: 1))
                } else if let point = selectedVendorResetPoint(points: points) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("Vendor Reset · \(point.observedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.system(size: 12, weight: .semibold))
                            Text("Mid-cycle restore")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.2), in: Capsule())
                                .foregroundStyle(Color.green)
                        }
                        Text("\(point.windowLabel) quota was restored mid-cycle before scheduled rollover.")
                            .font(.system(size: 11))
                        Text("Reset to \(Int(point.remainingPercent.rounded()))% quota available.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.green.opacity(0.3), lineWidth: 1))
                } else if let point = selectedPlanChangePoint(points: points) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("Likely Plan Change · \(point.observedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.system(size: 12, weight: .semibold))
                            Text("Likely plan change")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Theme.warning.opacity(0.2), in: Capsule())
                                .foregroundStyle(Theme.warning)
                        }
                        Text("\(point.windowLabel) quota rose mid-cycle before scheduled rollover, without reaching the level a vendor reset does.")
                            .font(.system(size: 11))
                        Text("Rose to \(Int(point.remainingPercent.rounded()))% quota available.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.warning.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.warning.opacity(0.3), lineWidth: 1))
                } else {
                    Text("Selected alert: \(selected.formatted(date: .abbreviated, time: .shortened)).  Its saved detail is unavailable.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if selected < now.addingTimeInterval(-7 * 86_400) {
                    Text("This alert is older than the available 7-day history range.")
                        .font(.system(size: 11)).foregroundStyle(Theme.warning)
                }
            }
            if !recentAlerts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Recent Alerts").font(.system(size: 11, weight: .semibold))
                    ForEach(recentAlerts.prefix(5)) { item in
                        Button(item.label) {
                            state.select(providerKey: row.id, windowId: item.windowId,
                                         at: item.timestamp, in: model.displaySections)
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                    }
                }
            }
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline))
        .onAppear(perform: reload)
        .onChange(of: model.lastChecked) { _, _ in reload() }
        .onChange(of: row.id) { _, _ in reload() }
        .onChange(of: row.section.windows) { _, _ in reload() }
        .onChange(of: state.selectedTimestamp) { _, time in
            if let time, now.timeIntervalSince(time) > 86_400 { span = .week }
        }
    }

    private func reload() {
        samples = model.chartHistorySamples(for: row)
        if let time = state.selectedTimestamp, now.timeIntervalSince(time) > 86_400 { span = .week }
    }
}
