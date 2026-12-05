import Foundation
import QuotaCore

/// Drives `AnomalyDetector` — the runaway-agent alert the owner asked for.
///
/// The detector itself was already written and tested in QuotaCore, but nothing
/// in the app ever called it.  This is the missing half: it records a sample on
/// every refresh, evaluates the owner's two thresholds against the rolling
/// history, and reports what it finds.
///
/// **The history has to be earned.**  The baseline is a rolling comparison
/// against the owner's own past week, so on a fresh install there is nothing to
/// compare against and the alert cannot fire.  It needs roughly a week of
/// five-minute samples before the "vs. average" threshold means anything, and
/// a few hours before the "vs. worst hour" one does.  `hasEnoughHistory`
/// exists so the UI can say that rather than showing a silent switch.
enum BurnRateMonitor {

    /// Current hour's burn versus the rolling 7-day average hour.
    ///
    /// 5x is the shipped default and the owner-facing recommendation.  The
    /// reason to start there rather than lower: at 3x a long agent run looks
    /// exactly like a runaway, and an alert that cries wolf on a normal
    /// afternoon gets muted within a week.  At 5x the allowance is going to be
    /// gone before the window resets, which is the actual harm.  Sensible
    /// range 2-10; below 3 expect regular false alarms, above 8 a runaway
    /// that ends your quota may not trip it.
    static let recommendedBaselineMultiplier: Double = 5
    static let baselineRange: ClosedRange<Double> = 2...10

    /// Current hour's burn versus the owner's own worst hour in the last week.
    ///
    /// 2x is the default.  This one fires far more readily than the baseline —
    /// "faster than any hour you had last week" is a much lower bar than "5x
    /// your average" — which is deliberate: it is the check that catches a
    /// stuck loop, and a runaway is worth interrupting.  Range 1.1-4.  Below
    /// 1.5 it will fire on ordinary variation in your own work; above 3 it
    /// only catches the catastrophic.
    static let recommendedPeakMultiplier: Double = 2
    static let peakRange: ClosedRange<Double> = 1.1...4
    static let alertCooldown: TimeInterval = 60 * 60

    /// Where the sample history lives, beside the snapshot BotFleet reads.
    static var historyURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Usage Monitor/burn-rate-samples.jsonl")
    }

    private static func history(at url: URL?) -> AnomalyDetector.SampleHistory {
        AnomalyDetector.SampleHistory(url: url ?? historyURL)
    }

    /// One sample per window, per refresh.  Takes windows rather than platform
    /// sections because a sample only needs the key, the id and the percentage.
    static func record(_ windows: [QuotaWindow], now: Date, historyURL: URL? = nil) {
        let samples = windows.compactMap { window -> AnomalyDetector.Sample? in
            guard let percent = window.remainingPercent else { return nil }
            return AnomalyDetector.Sample(
                providerKey: window.canonicalProviderKey,
                windowId: window.id,
                observedAt: window.occurredDate ?? now,
                remainingPercent: percent,
                absoluteRemaining: window.absoluteRemaining,
                accountKey: window.accountKey,
                resetAt: window.resetDate,
                periodStart: window.periodStartDate)
        }
        try? history(at: historyURL).append(samples)
    }

    // Display-only history: fleet samples must never feed this Mac's alarms.
    static func fleetChartKey(_ window: QuotaWindow) -> String? {
        guard window.sharedPoolOrigin == nil, !window.isSupplementaryVideoQuota else { return nil }
        let identities = [window.producerInstanceId, window.machine]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let producer = identities.first(where: { !$0.isEmpty }) else { return nil }
        let parts = [producer.lowercased(), window.via ?? "", window.source ?? "",
                     window.accountKey ?? "", window.id]
        return parts.map { "\($0.utf8.count):\($0)" }.joined()
    }

    /// Ephemeral chart attribution from the exact pool operation. Never infer
    /// the donor from a display row's collector or carry one across refreshes.
    struct SharedChartDonors {
        enum Source: Equatable {
            case local(QuotaWindow)
            case fleet(QuotaWindow)
        }

        private struct Reading: Hashable {
            let id: String
            let provider: String
            let origin: String?
            let date: Date?
            let percent: Double?

            init(_ window: QuotaWindow) {
                id = window.id
                provider = window.canonicalProviderKey
                origin = window.sharedPoolOrigin
                date = window.occurredDate
                percent = window.boundedRemainingPercent
            }
        }

        private let eligibleKeys: Set<String>
        private let localWindows: [QuotaWindow]
        private var donors: [Reading: Source] = [:]
        private var ambiguous: Set<Reading> = []

        init(eligibleKeys: Set<String> = [], localWindows: [QuotaWindow] = []) {
            self.eligibleKeys = eligibleKeys
            self.localWindows = localWindows
        }

        mutating func record(display: QuotaWindow, donor: QuotaWindow) {
            let reading = Reading(display)
            guard !ambiguous.contains(reading) else { return }
            let source: Source?
            if donor.sharedPoolOrigin == nil && localWindows.contains(donor) {
                source = .local(donor)
            } else if let key = BurnRateMonitor.fleetChartKey(donor), eligibleKeys.contains(key) {
                source = .fleet(donor)
            } else {
                source = nil
            }
            guard let source, donors[reading].map({ $0 == source }) ?? true else {
                ambiguous.insert(reading)
                donors.removeValue(forKey: reading)
                return
            }
            donors[reading] = source
        }

        func donor(for display: QuotaWindow) -> Source? { donors[Reading(display)] }
    }

    static func chartSample(_ window: QuotaWindow, now: Date,
                            windowId: String? = nil) -> AnomalyDetector.Sample? {
        guard !window.isSupplementaryVideoQuota,
              let observed = window.occurredDate, observed <= now,
              let remaining = window.remainingPercent,
              remaining.isFinite, (0...100).contains(remaining) else { return nil }
        return AnomalyDetector.Sample(providerKey: window.canonicalProviderKey,
                                      windowId: windowId ?? window.id,
                                      observedAt: observed, remainingPercent: remaining,
                                      absoluteRemaining: window.absoluteRemaining,
                                      accountKey: window.accountKey, resetAt: window.resetDate,
                                      periodStart: window.periodStartDate)
    }

    static func recordFleetChart(_ windows: [QuotaWindow], now: Date, historyURL: URL) {
        let samples = windows.compactMap { window -> AnomalyDetector.Sample? in
            guard let key = fleetChartKey(window) else { return nil }
            return chartSample(window, now: now, windowId: key)
        }
        try? history(at: historyURL).append(samples)
    }

    static func fleetChartSamples(for window: QuotaWindow, displayedAs display: QuotaWindow? = nil,
                                  in samples: [AnomalyDetector.Sample]) -> [AnomalyDetector.Sample] {
        guard let key = fleetChartKey(window) else { return [] }
        let target = display ?? window
        return samples.compactMap { sample in
            guard sample.providerKey == window.canonicalProviderKey, sample.windowId == key else { return nil }
            return chartSample(sample, displayedAs: target)
        }
    }

    static func localAliasChartSamples(for donor: QuotaWindow, displayedAs display: QuotaWindow,
                                       in samples: [AnomalyDetector.Sample]) -> [AnomalyDetector.Sample] {
        samples.compactMap { sample in
            guard sample.providerKey == donor.canonicalProviderKey, sample.windowId == donor.id,
                  sample.accountKey == donor.accountKey else { return nil }
            return chartSample(sample, displayedAs: display)
        }
    }

    private static func chartSample(_ sample: AnomalyDetector.Sample, displayedAs target: QuotaWindow)
        -> AnomalyDetector.Sample {
        AnomalyDetector.Sample(providerKey: target.canonicalProviderKey, windowId: target.id,
                               observedAt: sample.observedAt, remainingPercent: sample.remainingPercent,
                               absoluteRemaining: sample.absoluteRemaining, accountKey: sample.accountKey,
                               resetAt: sample.resetAt, periodStart: sample.periodStart)
    }

    static func loadSamples(historyURL: URL? = nil) -> [AnomalyDetector.Sample] {
        (try? history(at: historyURL).load()) ?? []
    }

    /// Evaluate the owner's current thresholds.  Pass `samples` when the caller
    /// already loaded the history, so a refresh does not parse the file twice.
    static func evaluate(baseline: Double, peak: Double, now: Date = Date(),
                         historyURL: URL? = nil,
                         samples: [AnomalyDetector.Sample]? = nil) -> [AnomalyDetector.Anomaly] {
        let loaded = resolvedSamples(samples, historyURL: historyURL)
        guard !loaded.isEmpty else { return [] }
        return AnomalyDetector(baselineMultiplier: baseline, peakMultiplier: peak)
            .evaluate(samples: loaded, now: now)
    }

    /// Plan/quota-size changes detected as step discontinuities.  The runaway
    /// detector already suppresses these windows; this exposes them so the UI
    /// can show the informational plan-change state instead of an alert.
    /// Pass `samples` when the caller already loaded the history.
    static func evaluatePlanChanges(now: Date = Date(),
                                    historyURL: URL? = nil,
                                    samples: [AnomalyDetector.Sample]? = nil) -> [AnomalyDetector.PlanChange] {
        let loaded = resolvedSamples(samples, historyURL: historyURL)
        guard !loaded.isEmpty else { return [] }
        return AnomalyDetector.detectPlanChanges(samples: loaded, now: now)
    }

    private static func resolvedSamples(_ samples: [AnomalyDetector.Sample]?,
                                        historyURL: URL?) -> [AnomalyDetector.Sample] {
        if let samples { return samples }
        return (try? history(at: historyURL).load()) ?? []
    }

    /// A descriptive count only.  Detector readiness is per provider, window,
    /// account, and quota period, so one old sample cannot make all sources ready.
    static func historySummary(now: Date = Date(),
                               historyURL: URL? = nil) -> (sampleCount: Int, days: Double) {
        let samples = loadSamples(historyURL: historyURL).filter {
            $0.observedAt >= now.addingTimeInterval(-7 * 86_400) && $0.observedAt <= now
        }
        guard let first = samples.map(\.observedAt).min() else { return (0, 0) }
        return (samples.count, max(0, now.timeIntervalSince(first) / 86_400))
    }
}

public struct RunawayAlertRecord: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let timestamp: Date
    public let providerKey: String
    public let providerLabel: String
    public let windowId: String
    public let windowLabel: String
    public let multiplier: Double
    public let comparison: String
    public let summary: String
    public let ratePercentPerHour: Double?
    public let comparisonRatePercentPerHour: Double?
    public let historyCoverageHours: Double?

    public init(id: String = UUID().uuidString,
                timestamp: Date = Date(),
                providerKey: String,
                providerLabel: String,
                windowId: String,
                windowLabel: String,
                multiplier: Double,
                comparison: String,
                summary: String,
                ratePercentPerHour: Double? = nil,
                comparisonRatePercentPerHour: Double? = nil,
                historyCoverageHours: Double? = nil) {
        self.id = id
        self.timestamp = timestamp
        self.providerKey = providerKey
        self.providerLabel = providerLabel
        self.windowId = windowId
        self.windowLabel = windowLabel
        self.multiplier = multiplier
        self.comparison = comparison
        self.summary = summary
        self.ratePercentPerHour = ratePercentPerHour
        self.comparisonRatePercentPerHour = comparisonRatePercentPerHour
        self.historyCoverageHours = historyCoverageHours
    }
}

struct BurnRateNotification: Equatable, Sendable {
    let identifier: String
    let title: String
    let body: String
    let anomalies: [AnomalyDetector.Anomaly]
    let sound: ResetAlarmSound
    let providerLabel: String?
    let windowLabel: String?

    init(anomalies: [AnomalyDetector.Anomaly], sound: ResetAlarmSound, providerLabel: String? = nil, windowLabel: String? = nil) {
        self.anomalies = anomalies
        self.sound = sound
        self.providerLabel = providerLabel
        self.windowLabel = windowLabel
        let first = anomalies[0]
        identifier = "codecaps.runaway.\(first.providerKey).\(first.windowId)"
        let prov = providerLabel ?? first.providerKey.capitalized
        // Owner wording 2026-10-08: not "Runaway".  The alert is a factual
        // report that this window is burning faster than it normally does, and
        // "Runaway" overstates it; "Abnormal" was the other candidate and reads
        // too soft to be worth acting on.  This says the same thing without
        // either fault.
        let head = "\(prov)\(windowLabel.map { " (\($0))" } ?? "")"
        title = "↑USAGE: \(head)"
        let win = windowLabel.map { " (\($0))" } ?? ""
        body = anomalies.map { anomaly in
            let mult = anomaly.multiplier.formatted(.number.precision(.fractionLength(1)))
            // The menu bar is width-limited, so the comparison names the
            // window it was measured against in the owner's short form: "last
            // wk" for a weekly window measured against the rolling average,
            // "avg" otherwise.
            let comp = anomaly.kind == .vsPeak ? "peak" : "avg"
            if let rate = anomaly.ratePercentPerHour {
                return "\(prov)\(win) is spending \(rate.formatted(.number.precision(.fractionLength(1)))) percentage points per hour, \(mult)× your \(comp)."
            }
            return "\(prov)\(win) is burning at \(mult)× your \(comp)."
        }.joined(separator: sentenceGap)
    }
}
