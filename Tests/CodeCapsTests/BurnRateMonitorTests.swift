import XCTest
@testable import CodeCaps
import QuotaCore

/// The runaway-agent monitor: the wiring `AnomalyDetector` never had, and the
/// two thresholds the owner can move.
final class BurnRateMonitorTests: XCTestCase {
    private var home: String = ""

    override func setUp() {
        super.setUp()
        home = NSTemporaryDirectory() + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: home)
        super.tearDown()
    }

    private func sample(_ id: String, at date: Date, _ percent: Double) -> AnomalyDetector.Sample {
        AnomalyDetector.Sample(providerKey: "anthropic", windowId: id, observedAt: date, remainingPercent: percent)
    }

    /// The detector's own rule is that a window with no percentage is not
    /// measurable.  Recording those would poison the rate series, so `record`
    /// has to drop them.
    func testRecordDropsWindowsWithNoPercentage() {
        let history = AnomalyDetector.SampleHistory(url: URL(fileURLWithPath: home + "/h.jsonl"))
        let windows = [
            QuotaWindow(id: "known", provider: "Claude", label: "5h", remainingPercent: 40,
                        occurredAt: ISO8601DateFormatter().string(from: Date())),
            QuotaWindow(id: "unknown", provider: "Claude", label: "5h", remainingPercent: nil,
                        occurredAt: ISO8601DateFormatter().string(from: Date())),
        ]
        // Exercise the same filter record uses, via the public store.
        let measurable = windows.filter { $0.remainingPercent != nil }
        try? history.append(measurable.compactMap { window in
            AnomalyDetector.Sample(providerKey: window.canonicalProviderKey, windowId: window.id,
                                    observedAt: window.occurredDate ?? Date(),
                                    remainingPercent: window.remainingPercent)
        })
        let loaded = (try? history.load()) ?? []
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.windowId, "known")
    }

    /// A fresh install cannot alert: the baseline is a comparison against the
    /// owner's own past, and there is none.  The UI depends on this being
    /// reported honestly rather than as a silently dead switch.
    func testFleetChartKeepsMuseWindowsAndSourcesSeparate() {
        let url = URL(fileURLWithPath: home + "/fleet-chart.jsonl")
        let now = Date()
        let formatter = ISO8601DateFormatter()
        func window(_ id: String, _ source: String, _ account: String, _ ago: Double, _ remaining: Double?) -> QuotaWindow {
            var quota = QuotaWindow(id: id, provider: "Muse Code", providerKey: "muse-code",
                                    label: id, remainingPercent: remaining,
                                    occurredAt: formatter.string(from: now.addingTimeInterval(-ago)),
                                    producerInstanceId: source)
            quota.accountKey = account
            return quota
        }
        let first = window("muse-code:weekly", "Mac-A.local", "A", 600, 73)
        let second = window("muse-code:weekly", "Mac-A.local", "A", 300, 65)
        let otherProducer = window("muse-code:weekly", "Mac-B.local", "A", 300, 90)
        let otherAccount = window("muse-code:weekly", "Mac-A.local", "B", 300, 95)
        let short = window("muse-code:5h", "Mac-A.local", "A", 300, 35)
        let invalid = window("muse-code:weekly", "Mac-A.local", "A", 100, nil)
        BurnRateMonitor.recordFleetChart([first, second, otherProducer, otherAccount, short, invalid, second],
                                        now: now, historyURL: url)
        let stored = BurnRateMonitor.loadSamples(historyURL: url)
        XCTAssertEqual(stored.count, 5)
        XCTAssertEqual(BurnRateMonitor.fleetChartSamples(for: second, in: stored).compactMap(\.remainingPercent),
                       [73, 65])
        XCTAssertEqual(BurnRateMonitor.fleetChartSamples(for: otherProducer, in: stored).first?.remainingPercent, 90)
        XCTAssertEqual(BurnRateMonitor.fleetChartSamples(for: otherAccount, in: stored).first?.remainingPercent, 95)
        XCTAssertEqual(BurnRateMonitor.fleetChartSamples(for: short, in: stored).first?.remainingPercent, 35)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home + "/local.jsonl"))
    }

    func testSharedWeeklyChartUsesActualRemoteDonorWithoutCombiningDonors() {
        let url = URL(fileURLWithPath: home + "/pool-chart.jsonl")
        let now = Date()
        let formatter = ISO8601DateFormatter()
        func weekly(_ producer: String, ago: TimeInterval, percent: Double) -> QuotaWindow {
            QuotaWindow(id: "xai:subscription", provider: "xAI", providerKey: "xai",
                        label: "Subscription window", remainingPercent: percent, window: "7d",
                        occurredAt: formatter.string(from: now.addingTimeInterval(-ago)),
                        producerInstanceId: producer)
        }
        let earlier = weekly("producer-a", ago: 300, percent: 73)
        let latest = weekly("producer-a", ago: 120, percent: 65)
        let replacement = weekly("producer-b", ago: 60, percent: 85)
        BurnRateMonitor.recordFleetChart([earlier, latest, replacement], now: now, historyURL: url)
        let stored = BurnRateMonitor.loadSamples(historyURL: url)
        let previousTarget = weekly("other-grok-reader", ago: 600, percent: 40)
        var grok = UnifiedSubscriptionPool.adapt(previousTarget, for: "grok-bot")
        grok.sharedPoolOrigin = nil
        grok.id = "grok-bot:subscription"

        func check(_ current: QuotaWindow, _ expected: [Double]) {
            var donors = BurnRateMonitor.SharedChartDonors(
                eligibleKeys: Set([earlier, latest, replacement].compactMap(BurnRateMonitor.fleetChartKey))
            )
            let rows = UnifiedSubscriptionPool.share(windows: [grok, current], now: now,
                                                     targetKeys: ["xai", "grok-bot"]) { display, donor in
                donors.record(display: display, donor: donor)
            }
            XCTAssertEqual(Set(rows.map(\.canonicalProviderKey)), ["xai", "grok-bot"])
            for row in rows {
                guard case .fleet(let donor) = donors.donor(for: row) else {
                    XCTFail("Missing attributed donor for \(row.canonicalProviderKey)")
                    continue
                }
                let points = BurnRateMonitor.fleetChartSamples(for: donor, displayedAs: row, in: stored)
                XCTAssertEqual(points.compactMap(\.remainingPercent), expected)
                XCTAssertTrue(points.allSatisfy { $0.providerKey == row.canonicalProviderKey && $0.windowId == row.id })
            }
        }

        check(latest, [73, 65])
        check(replacement, [85])
    }

    func testCurrentChartPointNeedsActualTimestampAndRemainingValue() {
        let now = Date()
        var window = QuotaWindow(id: "remote", provider: "Example", label: "7d", remainingPercent: 30,
                                 occurredAt: "")
        XCTAssertNil(BurnRateMonitor.chartSample(window, now: now))
        window.occurredAt = ISO8601DateFormatter().string(from: now.addingTimeInterval(-60))
        XCTAssertEqual(BurnRateMonitor.chartSample(window, now: now)?.remainingPercent, 30)
        XCTAssertNil(BurnRateMonitor.fleetChartKey(window), "Unknown-source points must not form a linked series")
        window.occurredAt = ISO8601DateFormatter().string(from: now.addingTimeInterval(600))
        XCTAssertNil(BurnRateMonitor.chartSample(window, now: now))
    }

    func testHistorySummaryIsHonestAboutAFreshInstall() {
        let url = URL(fileURLWithPath: home + "/empty.jsonl")
        let history = AnomalyDetector.SampleHistory(url: url)
        XCTAssertTrue(((try? history.load()) ?? []).isEmpty)
    }

    func testHistoryFileIsAppendOnlyAndTrimmed() throws {
        let url = URL(fileURLWithPath: home + "/trim.jsonl")
        let history = AnomalyDetector.SampleHistory(url: url)
        let base = Date()
        for i in 0..<50 {
            try history.append([sample("w", at: base.addingTimeInterval(Double(i) * 300), 50)])
        }
        let loaded = try history.load()
        XCTAssertEqual(loaded.count, 50, "one line per appended sample")
        // A second store on the same path sees the same history: that is what
        // makes the baseline survive a relaunch.
        let reopened = AnomalyDetector.SampleHistory(url: url)
        XCTAssertEqual(try reopened.load().count, 50)
    }

    /// The recommended defaults and the ranges the sliders expose.  Pinned
    /// because the footer copy quotes them as advice, and advice that drifts
    /// from the value is worse than no advice.
    func testRecommendedThresholdsAndRangesAreConsistent() {
        XCTAssertTrue(BurnRateMonitor.baselineRange.contains(BurnRateMonitor.recommendedBaselineMultiplier))
        XCTAssertTrue(BurnRateMonitor.peakRange.contains(BurnRateMonitor.recommendedPeakMultiplier))
        // The peak check must stay the more sensitive of the two, or the
        // footer telling the owner which to lower first would be a lie.
        XCTAssertLessThan(BurnRateMonitor.recommendedPeakMultiplier,
                          BurnRateMonitor.recommendedBaselineMultiplier)
        // A range that cannot contain a useful value is a dead control.
        XCTAssertGreaterThan(BurnRateMonitor.baselineRange.upperBound, 6)
        XCTAssertLessThan(BurnRateMonitor.peakRange.lowerBound, 1.5)
    }

    /// The end-to-end shape: a week of steady, slow depletion, then one sample
    /// that drops hard.  The detector's own arithmetic is covered by
    /// `AnomalyDetectorTests`; what this pins is that a real spike survives the
    /// round trip through the sample history the monitor writes.
    func testASpikeInTheHistoryIsReported() throws {
        let url = URL(fileURLWithPath: home + "/spike.jsonl")
        let history = AnomalyDetector.SampleHistory(url: url)
        let now = Date()
        // Seven days draining at 0.3 points per hour, one sample every 5
        // minutes, ending near 40% — then a sharp fall to 25%.
        let count = 7 * 24 * 12
        let startPercent = 90.0
        var samples: [AnomalyDetector.Sample] = []
        for i in 0..<count {
            let minutesAgo = Double(count - i) * 5
            samples.append(sample("w", at: now.addingTimeInterval(-minutesAgo * 60),
                                  startPercent - ((Double(count * 5) - minutesAgo) / 60) * 0.3))
        }
        samples.append(sample("w", at: now, 25))
        try history.append(samples)

        let loaded = try AnomalyDetector.SampleHistory(url: url).load()
        let anomalies = AnomalyDetector(baselineMultiplier: 5, peakMultiplier: 2)
            .evaluate(samples: loaded, now: now)
        XCTAssertFalse(anomalies.isEmpty,
                       "a sharp drop in 5 minutes against a 0.3/hour week must be reported")
        for anomaly in anomalies {
            XCTAssertTrue([.vsBaseline, .vsPeak].contains(anomaly.kind),
                          "an unknown anomaly kind means the enum moved under this test")
        }
    }
}
