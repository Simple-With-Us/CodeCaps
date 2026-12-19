import Foundation
import XCTest
@testable import QuotaCore

/// Producer liveness freshness: the server reports, per window, when the
/// window's producer was last seen alive (`producerLastSeenAt`) and what
/// that sighting found (`producerStatus`).  A producer that polls and finds
/// nothing new must keep its row current without the reading ever looking
/// newly measured, and a producer that reports the current window has not
/// started (`no_usage`) must read as current with no activity instead of
/// stale.  The incident shape is Dec 18, 2026: the Mac Muse
/// producer's last real readings are from 07:56:58Z, and it polled every
/// fifteen minutes for the rest of the day while CodeCaps marked the
/// readings due and stale.
final class ProducerLivenessFreshnessTests: XCTestCase {
    private let readAt = "2026-12-18T07:56:58Z"
    private var evening: Date { instant("2026-12-18T18:45:00Z") }

    /// The production parser is private to QuotaCore, so tests parse with
    /// the same two-formatter shape it uses (fractional first).
    private func instant(_ string: String) -> Date {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) { return date }
        return ISO8601DateFormatter().date(from: string)!
    }

    private func museCodeWindow(
        resetAt: String? = "2026-12-18T08:04:00Z",
        producerLastSeenAt: String? = nil,
        producerStatus: String? = nil
    ) -> QuotaWindow {
        QuotaWindow(
            id: "muse-code-five-hour",
            provider: "muse-code",
            label: "5h window",
            remainingPercent: 41,
            resetAt: resetAt,
            window: "5h",
            occurredAt: readAt,
            producerInstanceId: "Mac.Jays.Services",
            producerLastSeenAt: producerLastSeenAt,
            producerStatus: producerStatus
        )
    }

    private func museWindow(
        producerLastSeenAt: String? = nil,
        producerStatus: String? = nil,
        confirmedAt: String? = nil
    ) -> QuotaWindow {
        QuotaWindow(
            id: "muse-weekly",
            provider: "muse",
            label: "Weekly limit",
            remainingPercent: 81,
            resetAt: "2026-12-24T01:19:00Z",
            window: "7d",
            occurredAt: "2026-12-18T16:40:50Z",
            producerInstanceId: "htch-runtime",
            confirmedAt: confirmedAt,
            producerLastSeenAt: producerLastSeenAt,
            producerStatus: producerStatus
        )
    }

    func testNoUsageSightingKeepsTheRowCurrentWithNoActivity() {
        let snapshot = QuotaWindowSnapshot(
            window: museCodeWindow(
                producerLastSeenAt: "2026-12-18T18:36:00Z",
                producerStatus: "no_usage"),
            now: evening)
        XCTAssertTrue(snapshot.producerReportsNoUsage)
        XCTAssertTrue(snapshot.isFresh)
        XCTAssertFalse(snapshot.isStale)
        XCTAssertFalse(snapshot.isAwaitingRefresh)
        // The reading stays a reading of its own time.
        XCTAssertEqual(snapshot.observedAt, instant(readAt))
        XCTAssertEqual(snapshot.remainingPercent, 41)
    }

    func testNoUsageSightingThatAgesOutReturnsToTheOrdinaryRules() {
        let snapshot = QuotaWindowSnapshot(
            window: museCodeWindow(
                producerLastSeenAt: "2026-12-18T17:00:00Z",
                producerStatus: "no_usage"),
            now: evening)
        XCTAssertFalse(snapshot.producerReportsNoUsage)
        // The last reading's period rolled over at 08:04 and nothing has
        // vouched for the producer since: the row waits for a refresh.
        XCTAssertTrue(snapshot.isAwaitingRefresh)
    }

    func testNoChangeSightingAdvancesTheFreshnessBasisNotTheReading() {
        let snapshot = QuotaWindowSnapshot(
            window: museWindow(
                producerLastSeenAt: "2026-12-18T18:40:00Z",
                producerStatus: "no_change"),
            now: evening)
        XCTAssertTrue(snapshot.isFresh)
        XCTAssertEqual(snapshot.freshnessObservedAt, instant("2026-12-18T18:40:00Z"))
        XCTAssertEqual(snapshot.observedAt, instant("2026-12-18T16:40:50Z"))
    }

    func testUnavailableSightingDoesNotVouchForTheReading() {
        let snapshot = QuotaWindowSnapshot(
            window: museWindow(
                producerLastSeenAt: "2026-12-18T18:40:00Z",
                producerStatus: "unavailable"),
            now: evening)
        XCTAssertTrue(snapshot.isStale)
        XCTAssertEqual(snapshot.freshnessObservedAt, instant("2026-12-18T16:40:50Z"))
    }

    func testServerConfirmationAdvancesTheFreshnessBasis() {
        let snapshot = QuotaWindowSnapshot(
            window: museWindow(confirmedAt: "2026-12-18T18:40:00Z"),
            now: evening)
        XCTAssertTrue(snapshot.isFresh)
        XCTAssertEqual(snapshot.freshnessObservedAt, instant("2026-12-18T18:40:00Z"))
        XCTAssertEqual(snapshot.observedAt, instant("2026-12-18T16:40:50Z"))
    }

    func testLivenessFromBeforeTheReadingIsIgnored() {
        let snapshot = QuotaWindowSnapshot(
            window: museWindow(
                producerLastSeenAt: "2026-12-18T16:00:00Z",
                producerStatus: "ok"),
            now: evening)
        XCTAssertEqual(snapshot.freshnessObservedAt, instant("2026-12-18T16:40:50Z"))
        XCTAssertTrue(snapshot.isStale)
    }

    func testWireDecodesProducerLivenessFields() throws {
        let data = #"{"generatedAt":"2026-12-18T18:45:00Z","windows":[{"id":"a","provider":"muse-code","label":"5h window","remainingPercent":41,"remainingUnknown":false,"isExhausted":false,"resetAt":"2026-12-18T08:04:00Z","window":"5h","status":"available","skip":false,"skipReason":null,"occurredAt":"2026-12-18T07:56:58Z","source":"api.meta.ai","producerInstanceId":"Mac.Jays.Services","confirmedAt":null,"producerLastSeenAt":"2026-12-18T18:36:00Z","producerStatus":"no_usage"}],"skipModelTypes":[]}"#.data(using: .utf8)!

        let response = try JSONDecoder().decode(QuotaResponse.self, from: data)
        let window = try XCTUnwrap(response.windows.first)
        XCTAssertEqual(window.producerLastSeenAt, "2026-12-18T18:36:00Z")
        XCTAssertEqual(window.producerStatus, "no_usage")
        XCTAssertNil(window.confirmedAt)
    }
}
