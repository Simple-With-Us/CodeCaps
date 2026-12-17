import Charts
import QuotaCore
import SwiftUI

enum GlanceHistoryRange: String, CaseIterable, Identifiable {
    case day = "24h"
    case week = "7d"

    var id: String { rawValue }
    var interval: TimeInterval { self == .day ? 86_400 : 7 * 86_400 }
}

struct GlanceHistoryPoint: Identifiable {
    let id: String
    let series: String
    let label: String
    let date: Date
    let percent: Double
    let isIsolated: Bool

    static func build(row: DisplaySection, samples: [AnomalyDetector.Sample],
                      now: Date, range: GlanceHistoryRange) -> [Self] {
        let windows = row.section.windows.map(\.window).filter { !$0.isSupplementaryVideoQuota }
        let byID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let repeatedLabels = Dictionary(grouping: byID.values, by: \.label).mapValues(\.count)
        let start = now.addingTimeInterval(-range.interval)
        let eligible = samples.filter {
            byID[$0.windowId]?.canonicalProviderKey == $0.providerKey
                && $0.observedAt >= start && $0.observedAt <= now
                && ($0.remainingPercent?.isFinite ?? false)
        }
        let byWindow = Dictionary(grouping: eligible, by: \.windowId)
        return byWindow.keys.sorted().enumerated().flatMap { position, id -> [Self] in
            guard let window = byID[id], let readings = byWindow[id] else { return [] }
            let label = window.label.isEmpty ? "Quota" : window.label
            let displayLabel = (repeatedLabels[window.label] ?? 0) > 1
                ? "\(label) · \(position + 1)" : label
            let gap = ResetAlarmCadence.chartGapLimit(token: window.window, label: window.label,
                                                       providerKey: row.providerKey)
            return AnomalyDetector.historySegments(samples: readings, now: now, maxGap: gap)
                .enumerated().flatMap { segmentIndex, segment -> [Self] in
                    let series = "\(id):\(segmentIndex)"
                    return segment.sorted { $0.observedAt < $1.observedAt }.enumerated()
                        .compactMap { pointIndex, sample -> Self? in
                            guard let percent = sample.remainingPercent else { return nil }
                            return Self(id: "\(series):\(pointIndex)", series: series, label: displayLabel,
                                        date: sample.observedAt, percent: min(100, max(0, percent)),
                                        isIsolated: segment.count == 1)
                        }
                }
        }
    }
}


struct GlanceEarlyReset: Identifiable {
    let windowID: String
    let label: String
    let date: Date

    var id: String { "\(windowID)|\(date.timeIntervalSinceReferenceDate)" }

    static func latest(row: DisplaySection, samples: [AnomalyDetector.Sample], now: Date) -> [Self] {
        let windows = row.section.windows.map(\.window).filter { !$0.isSupplementaryVideoQuota }
        let byWindow = Dictionary(grouping: samples, by: \.windowId)
        let uniqueWindows = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let events = uniqueWindows.values.flatMap { window -> [Self] in
            let samples = (byWindow[window.id] ?? []).filter { $0.providerKey == window.canonicalProviderKey }
            let gap = ResetAlarmCadence.chartGapLimit(token: window.window, label: window.label,
                                                       providerKey: row.providerKey)
            let readings = AnomalyDetector.historySegments(samples: samples, now: now, maxGap: gap)
                .flatMap { $0 }
            return zip(readings, readings.dropFirst()).compactMap { pair -> Self? in
                let (previous, current) = pair
                guard HistoryResetClassifier.displayEvent(previous: previous, current: current) == .earlyReset
                else { return nil }
                return Self(windowID: window.id, label: window.label.isEmpty ? "Quota" : window.label,
                            date: current.observedAt)
            }
        }
        return Array(events.sorted {
            $0.date == $1.date ? $0.windowID < $1.windowID : $0.date > $1.date
        }.prefix(2))
    }
}

/// Mounted only while its row is expanded. Uses the dashboard's source-scoped
/// readings and never goes to the network or invents a value for a missing sample.
struct GlanceUsageHistory: View {
    @ObservedObject var model: MonitorModel
    let row: DisplaySection
    @State private var range: GlanceHistoryRange = .week
    @State private var samples: [AnomalyDetector.Sample] = []

    init(model: MonitorModel, row: DisplaySection) {
        self.model = model
        self.row = row
    }

    var body: some View {
        let now = model.now
        let points = GlanceHistoryPoint.build(row: row, samples: samples, now: now, range: range)
        let earlyResets = GlanceEarlyReset.latest(row: row, samples: samples, now: now)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("Usage History").font(.caption.weight(.semibold))
                Text("% remaining").font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Picker("History range", selection: $range) {
                    ForEach(GlanceHistoryRange.allCases) { span in
                        Text(span.rawValue).tag(span)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 105)
            }
            if points.isEmpty {
                Text("No saved readings in this range")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                Chart(points) { point in
                    if point.isIsolated {
                        PointMark(x: .value("Time", point.date), y: .value("Remaining", point.percent))
                            .symbolSize(15)
                            .foregroundStyle(by: .value("Window", point.label))
                    } else {
                        LineMark(x: .value("Time", point.date), y: .value("Remaining", point.percent),
                                 series: .value("Segment", point.series))
                            .foregroundStyle(by: .value("Window", point.label))
                            .interpolationMethod(.linear)
                            .lineStyle(StrokeStyle(lineWidth: 1.5))
                    }
                }
                .chartXScale(domain: now.addingTimeInterval(-range.interval)...now)
                .chartYScale(domain: 0.0...100.0)
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
                .chartYAxis {
                    AxisMarks(values: [0, 50, 100]) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let percent = value.as(Int.self) { Text("\(percent)%") }
                        }
                    }
                }
                .chartLegend(position: .bottom, alignment: .leading)
                .frame(height: 91)
                .accessibilityLabel("\(row.title) quota history, \(range.rawValue)")
            }
            if !earlyResets.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Early Resets").font(.caption2.weight(.semibold))
                    ForEach(earlyResets) { reset in
                        Text("\(reset.label) · \(reset.date.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear(perform: reload)
        .onChange(of: model.lastChecked) { _, _ in reload() }
        .onChange(of: model.lastPullTime) { _, _ in reload() }
        .onChange(of: row.section.windows) { _, _ in reload() }
    }

    private func reload() {
        samples = model.chartHistorySamples(for: row)
    }
}
