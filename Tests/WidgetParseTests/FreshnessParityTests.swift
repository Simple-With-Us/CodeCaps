import XCTest

/// Freshness parity across the three surfaces that render a quota row:
/// the Mac's `QuotaWindowSnapshot`, the widget's `WidgetWindowItem`, and
/// the phone's `CompanionWindowItem`.
///
/// Jet's seq 587 gap:  the Mac snapshot judged a row by its original
/// observation time while the widget and the phone judge by the validated
/// Muse Assist confirmation when one exists, so a reading observed two
/// days ago and confirmed five minutes ago read stale on the Mac and
/// fresh on the other two.  These fixtures run one row through all three
/// surfaces' own logic and require one verdict:  validated confirmation
/// time when a validated confirmation exists, observation time
/// otherwise.  The wire rows carry `reportedAt` equal to `occurredAt`,
/// as the server feed's rows do, so the three validation inputs agree.
///
/// The missing Extra series is a separate mechanism and is not exercised
/// here; these fixtures are about presentation age only — no surface's
/// reading identity, history, reset text, or alerts change hands.
final class FreshnessParityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let iso = ISO8601DateFormatter()

    private struct Surfaces {
        let snapshot: QuotaWindowSnapshot
        let widget: WidgetWindowItem
        let phone: CompanionWindowItem
    }

    /// One server row, evaluated by each surface's own freshness logic.
    private func evaluate(measured: Date, confirmed: Date?, reset: Date?) throws -> Surfaces {
        var row: [String: Any] = ["id": "fixture-weekly", "provider": "muse-assist",
                                  "providerKey": "muse-assist", "label": "7-day window",
                                  "window": "7d", "remainingPercent": 29,
                                  "occurredAt": iso.string(from: measured),
                                  "reportedAt": iso.string(from: measured)]
        if let reset { row["resetAt"] = iso.string(from: reset) }
        if let confirmed { row["confirmedAt"] = iso.string(from: confirmed) }
        let body = try JSONSerialization.data(
            withJSONObject: ["generatedAt": iso.string(from: now), "windows": [row]])

        let response = try QuotaClient.decodeResponse(body)
        let window = try XCTUnwrap(response.windows.first)
        let snapshot = QuotaWindowSnapshot(window: window, now: now)

        let parsed = WidgetPresentation.parseSnapshot(data: body, now: now)
        let widget = try XCTUnwrap(parsed.first { $0.id == "muse-assist" }?.windows.first)

        let phone = CompanionWindowItem(id: "fixture-weekly", label: "7-day window",
                                        cadence: "7d", remainingPercent: 29, resetAt: reset,
                                        reportedAt: measured, confirmedAt: confirmed)
        return Surfaces(snapshot: snapshot, widget: widget, phone: phone)
    }

    private func assertVerdict(_ surfaces: Surfaces, fresh expected: Bool,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(surfaces.snapshot.isFresh, expected, "Mac snapshot", file: file, line: line)
        XCTAssertEqual(surfaces.snapshot.isStale, !expected, "Mac snapshot", file: file, line: line)
        XCTAssertEqual(surfaces.widget.isFresh(now: now), expected, "widget", file: file, line: line)
        XCTAssertEqual(surfaces.widget.isStale(now: now), !expected, "widget", file: file, line: line)
        XCTAssertEqual(surfaces.phone.isFresh(now: now), expected, "phone", file: file, line: line)
        XCTAssertEqual(surfaces.phone.staleReadingCue(now: now) == nil, expected,
                       "phone cue", file: file, line: line)
    }

    /// The seq 587 example:  observed 48 hours ago, confirmed 5 minutes
    /// ago.  Current on every surface, with and without a reset ahead.
    func testConfirmedOldReadingIsFreshOnEverySurface() throws {
        let measured = now.addingTimeInterval(-48 * 3600)
        let confirmed = now.addingTimeInterval(-5 * 60)
        for reset in [now.addingTimeInterval(2 * 3600), nil] as [Date?] {
            let surfaces = try evaluate(measured: measured, confirmed: confirmed, reset: reset)
            assertVerdict(surfaces, fresh: true)
            XCTAssertEqual(surfaces.snapshot.freshnessObservedAt, confirmed)
            XCTAssertEqual(surfaces.snapshot.observedAt, measured,
                           "the confirmation moves the age basis, never the observation")
            XCTAssertEqual(surfaces.widget.observedAt, measured)
            XCTAssertEqual(surfaces.phone.reportedAt, measured)
        }
    }

    /// No confirmation:  the observation alone decides, and 48 hours is
    /// stale on every surface.
    func testUnconfirmedOldReadingIsStaleOnEverySurface() throws {
        let measured = now.addingTimeInterval(-48 * 3600)
        for reset in [now.addingTimeInterval(2 * 3600), nil] as [Date?] {
            let surfaces = try evaluate(measured: measured, confirmed: nil, reset: reset)
            assertVerdict(surfaces, fresh: false)
            XCTAssertEqual(surfaces.snapshot.freshnessObservedAt, measured)
        }
    }

    /// The 30-minute boundary, judged by the observation when there is no
    /// confirmation and by the confirmation when there is one:  exactly
    /// at the threshold is stale, one second inside it is fresh, on all
    /// three surfaces alike.
    func testBoundaryIsTheSameOnEverySurface() throws {
        let reset = now.addingTimeInterval(2 * 3600)
        let threshold = QuotaFreshnessRule.staleAfter
        for (age, expected) in [(threshold, false), (threshold - 1, true)] {
            let byObservation = try evaluate(measured: now.addingTimeInterval(-age),
                                             confirmed: nil, reset: reset)
            assertVerdict(byObservation, fresh: expected)
            let byConfirmation = try evaluate(measured: now.addingTimeInterval(-48 * 3600),
                                              confirmed: now.addingTimeInterval(-age), reset: reset)
            assertVerdict(byConfirmation, fresh: expected)
        }
    }

    /// A confirmation that fails validation — before the measurement, in
    /// the future, or at/after the reset — is no confirmation at all:
    /// every surface falls back to the observation and calls the row
    /// stale.
    func testInvalidConfirmationFallsBackToObservationOnEverySurface() throws {
        let measured = now.addingTimeInterval(-48 * 3600)
        let reset = now.addingTimeInterval(2 * 3600)
        for confirmed in [measured.addingTimeInterval(-60),
                          now.addingTimeInterval(60),
                          reset,
                          reset.addingTimeInterval(60)] {
            let surfaces = try evaluate(measured: measured, confirmed: confirmed, reset: reset)
            assertVerdict(surfaces, fresh: false)
            XCTAssertEqual(surfaces.snapshot.freshnessObservedAt, measured)
        }
    }

    /// A stale row carries the same abbreviated warning on every surface
    /// — the shared cue, worded from the same basis instant — and a
    /// confirmed-fresh row carries none.
    func testStaleCueIsIdenticalOnEverySurface() throws {
        let measured = now.addingTimeInterval(-48 * 3600)
        let reset = now.addingTimeInterval(2 * 3600)
        let stale = try evaluate(measured: measured, confirmed: nil, reset: reset)
        let macCue = QuotaStalenessRule.cue(observedAt: stale.snapshot.freshnessObservedAt,
                                            resetAt: stale.snapshot.resetAt, now: now)
        let widgetCue = QuotaStalenessRule.cue(observedAt: stale.widget.freshnessObservation(now: now),
                                               resetAt: stale.widget.resetAt, now: now)
        let phoneCue = stale.phone.staleReadingCue(now: now)
        XCTAssertNotNil(macCue)
        XCTAssertTrue(macCue?.hasPrefix("stale") == true, "abbreviated warning, not a silent old value")
        XCTAssertEqual(widgetCue, macCue)
        XCTAssertEqual(phoneCue, macCue)

        let fresh = try evaluate(measured: measured,
                                 confirmed: now.addingTimeInterval(-5 * 60), reset: reset)
        XCTAssertNil(QuotaStalenessRule.cue(observedAt: fresh.snapshot.freshnessObservedAt,
                                            resetAt: fresh.snapshot.resetAt, now: now))
        XCTAssertNil(QuotaStalenessRule.cue(observedAt: fresh.widget.freshnessObservation(now: now),
                                            resetAt: fresh.widget.resetAt, now: now))
        XCTAssertNil(fresh.phone.staleReadingCue(now: now))
    }
}
