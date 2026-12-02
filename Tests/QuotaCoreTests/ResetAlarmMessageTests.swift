import XCTest
@testable import QuotaCore

final class ResetAlarmMessageTests: XCTestCase {
    private func event(_ label: String, period: TimeInterval?, reason: ResetAlarmEvent.Reason) -> ResetAlarmEvent {
        ResetAlarmEvent(scope: "local", providerId: "anthropic", providerTitle: "Claude", windowId: label,
                        windowLabel: label, periodSeconds: period, endedPeriodResetAt: nil,
                        remainingPercent: 100, reason: reason)
    }

    func testTheLargestWindowAnnouncesTheNewPeriod() {
        let content = ResetAlarmMessage.content(for: [event("7d", period: 7 * 86_400, reason: .newPeriod)])
        XCTAssertEqual(content.title, "Scheduled Quota Reset: Claude")
        XCTAssertEqual(content.body, "The 7d quota window rolled over." + sentenceGap + "This is not a claimable limit reset.")
    }

    func testANearCapResetSaysHowCloseItGot() {
        let capped = ResetAlarmMessage.content(for: [event("5h", period: 5 * 3_600, reason: .nearCap(minimumRemaining: 0))])
        XCTAssertEqual(capped.body, "The 5h window reset after hitting its cap." + sentenceGap + "Ready to use again.")
        let close = ResetAlarmMessage.content(for: [event("5h", period: 5 * 3_600, reason: .nearCap(minimumRemaining: 12))])
        XCTAssertEqual(close.body, "The 5h window reset after reaching 12% remaining." + sentenceGap + "Ready to use again.")
    }

    func testTwoWindowsAreNamedTogetherWithTheLargestFirst() {
        let content = ResetAlarmMessage.content(for: [
            event("7d", period: 7 * 86_400, reason: .newPeriod),
            event("5h", period: 5 * 3_600, reason: .nearCap(minimumRemaining: 4)),
        ])
        XCTAssertEqual(content.windowLabels, ["7d", "5h"])
        XCTAssertEqual(content.body, "The 7d and 5h windows reset." + sentenceGap + "A new week of quota is available.")
    }

    func testAResetWithoutABoundaryUsesOnlyItsOwnSourceReading() {
        let signal = event("5h", period: 5 * 3_600, reason: .planChange)
        let readingTime = Date(timeIntervalSince1970: 123_456)
        var reading = ResetAlarmObservation(scope: signal.scope, providerId: signal.providerId,
            providerTitle: signal.providerTitle, windowId: signal.windowId, windowLabel: signal.windowLabel,
            periodSeconds: signal.periodSeconds, resetAt: nil, remainingPercent: 93, observedAt: readingTime)
        var unrelated = reading
        unrelated.scope = "fleet:other"
        unrelated.observedAt = readingTime.addingTimeInterval(100)
        XCTAssertFalse(ResetAlarmMessage.isScheduledClaudeRollover([signal]))
        XCTAssertNil(ResetAlarmMessage.observedOccurrence(for: signal, in: [unrelated]))
        XCTAssertEqual(ResetAlarmMessage.observedOccurrence(for: signal, in: [unrelated, reading]), readingTime)
        reading.observedAt = nil
        XCTAssertNil(ResetAlarmMessage.observedOccurrence(for: signal, in: [reading]))
    }

    func testAMonthlyWindowAnnouncesAMonth() {
        var monthly = event("1m", period: 30 * 86_400, reason: .newPeriod)
        monthly.providerId = "other"
        let content = ResetAlarmMessage.content(for: [monthly])
        XCTAssertTrue(content.body.hasSuffix("A new month of quota is available."))
    }

    func testAVendorResetAnnouncesMidCycleRestoration() {
        let vendorEvent = ResetAlarmEvent(scope: "local", providerId: "anthropic", providerTitle: "Claude", windowId: "5h",
                                          windowLabel: "5h", periodSeconds: 5 * 3_600, endedPeriodResetAt: nil,
                                          remainingPercent: 100, reason: .nearCap(minimumRemaining: 15), isVendorReset: true)
        let content = ResetAlarmMessage.content(for: [vendorEvent])
        XCTAssertEqual(content.title, "Vendor Reset: Claude")
        XCTAssertEqual(content.body, "The 5h window received a vendor reset." + sentenceGap + "Quota restored mid-cycle, ready to use again.")
    }
}
