import Foundation
import XCTest
@testable import QuotaCore

final class WidgetConfirmationSnapshotTests: XCTestCase {
    func testOnlyWidgetCarriesServerMuseConfirmationWithoutChangingReadingIdentity() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let local = directory.appendingPathComponent("local.json")
        let widget = directory.appendingPathComponent("widget.json")
        let observed = "2026-12-09T17:00:00Z"
        let current = "2026-12-09T18:00:00Z"
        let reset = "2026-12-09T19:00:00Z"
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: current))

        func window(_ id: String, provider: String = "muse", confirmation: Any,
                    occurred: String = observed, reported: String? = nil, resets: String = reset) -> [String: Any] {
            var row: [String: Any] = ["id": id, "provider": provider, "label": "7-day window",
                                      "window": "7d", "remainingPercent": 42, "occurredAt": occurred,
                                      "confirmedAt": confirmation, "resetAt": resets]
            row["reportedAt"] = reported
            return row
        }
        func response(_ rows: [[String: Any]]) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["generatedAt": current, "windows": rows])
        }
        func rows(_ data: Data) throws -> [[String: Any]] {
            let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try XCTUnwrap(payload["windows"] as? [[String: Any]])
        }

        let originalBody = try response([window("week", confirmation: "2026-12-09T17:50:00Z")])
        let laterBody = try response([window("week", confirmation: "2026-12-09T17:59:00Z")])
        let older = try QuotaClient.decodeResponse(originalBody)
        let newer = try QuotaClient.decodeResponse(laterBody)
        XCTAssertEqual(older, newer, "confirmation is not part of quota identity or observation time")
        XCTAssertEqual(newer.windows.first?.canonicalProviderKey, "muse-assist")
        XCTAssertEqual(newer.windows.first?.occurredAt, observed)
        XCTAssertNil(try rows(JSONEncoder().encode(newer)).first?["confirmedAt"])
        try LocalQuotaSnapshot.write(windows: newer.windows, now: now, to: local)
        XCTAssertNil(try rows(Data(contentsOf: local)).first?["confirmedAt"])

        let unstamped = try JSONDecoder().decode(QuotaResponse.self, from: originalBody)
        try LocalQuotaSnapshot.writeWidgetSnapshot(windows: unstamped.windows, now: now, to: widget)
        XCTAssertNil(try rows(Data(contentsOf: widget)).first?["confirmedAt"], "only server fetch opts in")

        try LocalQuotaSnapshot.writeWidgetSnapshot(windows: older.windows, now: now, to: widget)
        let olderRows = try rows(Data(contentsOf: widget))
        XCTAssertEqual(olderRows.first?["confirmedAt"] as? String, "2026-12-09T17:50:00.000Z")
        try LocalQuotaSnapshot.writeWidgetSnapshot(windows: newer.windows, now: now, to: widget)
        let newerRows = try rows(Data(contentsOf: widget))
        XCTAssertEqual(newerRows.first?["confirmedAt"] as? String, "2026-12-09T17:59:00.000Z")
        XCTAssertEqual(newerRows.first?["occurredAt"] as? String, observed)
        XCTAssertEqual(newerRows.first?["remainingPercent"] as? Double, 42)
        XCTAssertTrue(try JSONDecoder().decode(LocalQuotaSnapshot.Payload.self, from: Data(contentsOf: widget))
            .windows.first?.widgetConfirmation(now: now) == nil)
    }

    func testInvalidAndOtherProviderWidgetConfirmationsAreDroppedWithoutDroppingReadings() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let widget = directory.appendingPathComponent("widget.json")
        let observed = "2026-12-09T17:00:00Z"
        let current = "2026-12-09T18:00:00Z"
        let valid = "2026-12-09T17:50:00Z"
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: current))
        var rows: [[String: Any]] = []
        for (id, provider, confirmation, measurement, reset, reported) in [
            ("malformed", "muse-assist", 42 as Any, observed, "2026-12-09T19:00:00Z", observed),
            ("future", "muse-assist", "2026-12-09T18:01:00Z", observed, "2026-12-09T19:00:00Z", observed),
            ("older", "muse-assist", "2026-12-09T16:50:00Z", observed, "2026-12-09T19:00:00Z", observed),
            ("after-reset", "muse-assist", valid, observed, "2026-12-09T17:30:00Z", observed),
            ("missing-observation", "muse-assist", valid, "", "2026-12-09T19:00:00Z", ""),
            ("non-muse", "anthropic", valid, observed, "2026-12-09T19:00:00Z", observed),
            ("later-measurement", "muse-assist", valid, observed, "2026-12-09T19:00:00Z", "2026-12-09T17:55:00Z"),
        ] as [(String, String, Any, String, String, String)] {
            rows.append(["id": id, "provider": provider, "occurredAt": measurement, "reportedAt": reported,
                         "remainingPercent": 42, "resetAt": reset, "confirmedAt": confirmation])
        }
        let body = try JSONSerialization.data(withJSONObject: ["generatedAt": current, "windows": rows])
        let response = try QuotaClient.decodeResponse(body)
        try LocalQuotaSnapshot.writeWidgetSnapshot(windows: response.windows, now: now, to: widget)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: widget)) as? [String: Any])
        let windows = try XCTUnwrap(json["windows"] as? [[String: Any]])
        XCTAssertEqual(windows.count, rows.count)
        XCTAssertTrue(windows.allSatisfy { $0["confirmedAt"] == nil })
    }
}
