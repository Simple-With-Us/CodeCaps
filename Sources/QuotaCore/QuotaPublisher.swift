import Foundation
import CryptoKit

public enum QuotaSyncFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case usageMonitorV2 = "usage_monitor_v2"
    case genericWebhook = "generic_webhook"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .usageMonitorV2: return "Usage Monitor (v2 Ingest)"
        case .genericWebhook: return "Standard JSON Webhook"
        }
    }
}

public struct QuotaPublishResult: Sendable, Equatable {
    public let statusCode: Int
    public let count: Int
    public let message: String

    public init(statusCode: Int, count: Int, message: String) {
        self.statusCode = statusCode
        self.count = count
        self.message = message
    }
}

public enum QuotaPublisherError: Error, Equatable, Sendable, LocalizedError {
    case invalidEndpoint
    case emptyWindows
    case noPublishableWindows
    case unauthorized
    case httpStatus(Int, String?)
    case timedOut
    case transport(String)
    case serverError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "The sync endpoint URL is invalid or not allowed (must be HTTPS or localhost)."
        case .emptyWindows:
            return "No quota windows to publish."
        case .noPublishableWindows:
            return "No quota windows with a known remaining percentage to publish."
        case .unauthorized:
            return "Unauthorized (HTTP 401)." + sentenceGap + "Check your Push Token."
        case .httpStatus(503, _):
            return "The quota upload server is temporarily unavailable (HTTP 503)."
        case let .httpStatus(status, detail):
            if let detail, !detail.isEmpty {
                return "Server returned HTTP \(status): \(detail)"
            }
            return "Server returned HTTP \(status)."
        case .timedOut:
            return "The sync request timed out (10s)."
        case let .transport(msg):
            return "Network error: \(msg)"
        case let .serverError(msg):
            return "Server error: \(msg)"
        }
    }
}

public actor QuotaPublisher {
    /// The app-level producer namespace.  Ownership of a pulled reading is
    /// determined by producerInstanceId, never by this shared app name alone.
    public static let producerId = QuotaWindowVocabulary.localProducerId

    /// Pre-rename producer labels remain readable as unidentified machines.
    public static let legacyProducerAliases: [String] = ["agent-bar"]

    /// The instance this Mac pushes under, so a pulled window can be recognised
    /// as its own even when a payload carries the instance rather than the
    /// producer.
    public static let producerInstanceId = persistentInstanceId(defaults: .standard)
    public static var machineName: String { Host.current().localizedName ?? "Mac" }

    /// An installation identity survives a computer rename and distinguishes
    /// machines with the same display name.  Tests use an isolated defaults suite.
    static func persistentInstanceId(defaults: UserDefaults) -> String {
        let key = "codecaps.producerInstanceId"
        if let stored = defaults.string(forKey: key), UUID(uuidString: stored) != nil { return stored }
        let value = UUID().uuidString.lowercased()
        defaults.set(value, forKey: key)
        return value
    }

    private let timeout: TimeInterval
    private let session: URLSession

    public init(timeout: TimeInterval = 10, urlProtocolClasses: [AnyClass]? = nil) {
        self.timeout = timeout
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        if let urlProtocolClasses { config.protocolClasses = urlProtocolClasses }
        self.session = URLSession(configuration: config)
    }

    deinit {
        session.invalidateAndCancel()
    }

    /// Publishes, retrying a transient gateway answer twice for the v2
    /// format.  V2 event ids are derived from the reading itself, so a
    /// retry is counted as a duplicate by the ingest, never as a second
    /// reading.  The generic webhook has no such guarantee and is sent once.
    public func publish(
        windows: [QuotaWindow],
        to endpoint: URL,
        token: String? = nil,
        format: QuotaSyncFormat = .usageMonitorV2,
        machineName: String? = nil
    ) async throws -> QuotaPublishResult {
        let maxAttempts = format == .usageMonitorV2 ? 3 : 1
        var attempt = 0
        while true {
            do {
                return try await publishOnce(
                    windows: windows, to: endpoint, token: token, format: format, machineName: machineName)
            } catch let error as QuotaPublisherError {
                attempt += 1
                let retryable: Bool
                switch error {
                case .httpStatus(let status, _): retryable = [502, 503, 504].contains(status)
                case .timedOut: retryable = true
                default: retryable = false
                }
                guard retryable, attempt < maxAttempts else { throw error }
                try await Task.sleep(nanoseconds: UInt64(attempt) * 500_000_000)
            }
        }
    }

    private func publishOnce(
        windows: [QuotaWindow],
        to endpoint: URL,
        token: String? = nil,
        format: QuotaSyncFormat = .usageMonitorV2,
        machineName: String? = nil
    ) async throws -> QuotaPublishResult {
        guard QuotaClient.isAllowedEndpoint(endpoint) else {
            throw QuotaPublisherError.invalidEndpoint
        }
        guard !windows.isEmpty else {
            throw QuotaPublisherError.emptyWindows
        }
        let windows = windows.map { $0.filledInstallationProvenance() }

        let bodyData: Data
        let eventCount: Int
        let now = Date()
        let occurredAtIso = ISO8601DateFormatter().string(from: now)

        switch format {
        case .usageMonitorV2:
            let payload = try makeUsageMonitorV2Payload(windows: windows, occurredAtIso: occurredAtIso, machineName: machineName)
            guard payload.eventCount > 0 else {
                throw QuotaPublisherError.noPublishableWindows
            }
            bodyData = payload.data
            eventCount = payload.eventCount
        case .genericWebhook:
            bodyData = try buildGenericWebhookPayload(windows: windows, occurredAtIso: occurredAtIso, machineName: machineName)
            eventCount = windows.count
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("2", forHTTPHeaderField: "x-usage-telemetry-version")
        request.setValue("codecaps/1.1.0", forHTTPHeaderField: "User-Agent")

        if let token = token.map(sanitizedToken(_:)), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(token, forHTTPHeaderField: "x-usage-ingest-token")
        }

        request.httpBody = bodyData

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw QuotaPublisherError.transport("Invalid response type")
            }

            if (200..<300).contains(http.statusCode) {
                if format == .usageMonitorV2 {
                    let acknowledgment = try validateUsageMonitorAcknowledgment(data, eventCount: eventCount)
                    let message = "Synced \(acknowledgment.received) quotas (\(acknowledgment.persisted) persisted, \(acknowledgment.duplicates) duplicates, \(acknowledgment.pruned) pruned)."
                    return QuotaPublishResult(statusCode: http.statusCode, count: eventCount, message: message)
                }
                var message = "Pushed \(windows.count) quota windows successfully."
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if let persisted = json["persisted"] as? Int, let received = json["received"] as? Int {
                        message = "Synced \(received) quotas (\(persisted) persisted)."
                    } else if let ok = json["ok"] as? Bool, ok {
                        message = "Synced \(windows.count) quotas (200 OK)."
                    }
                }
                return QuotaPublishResult(statusCode: http.statusCode, count: windows.count, message: message)
            } else if http.statusCode == 401 || http.statusCode == 403 {
                throw QuotaPublisherError.unauthorized
            } else {
                // Gateway/server error bodies may be entire HTML pages or
                // internal diagnostics. Neither belongs in sync status.
                let body = String(data: data.prefix(512), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let detail = http.statusCode >= 500 || http.mimeType == "text/html"
                    || body?.hasPrefix("<") == true ? nil : body
                throw QuotaPublisherError.httpStatus(http.statusCode, detail)
            }
        } catch let err as QuotaPublisherError {
            throw err
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlErr as URLError where urlErr.code == .timedOut {
            throw QuotaPublisherError.timedOut
        } catch {
            throw QuotaPublisherError.transport(error.localizedDescription)
        }
    }

    private struct UsageMonitorAcknowledgment: Decodable {
        let ok: Bool
        let schemaVersion: Int
        let received: Int
        let persisted: Int
        let duplicates: Int
        let pruned: Int
        let rejected: Int
    }

    private func validateUsageMonitorAcknowledgment(_ data: Data, eventCount: Int) throws -> UsageMonitorAcknowledgment {
        // Typed decoding rejects booleans, strings, fractions and out-of-range
        // counters instead of Foundation's permissive NSNumber bridging.
        guard let acknowledgment = try? JSONDecoder().decode(UsageMonitorAcknowledgment.self, from: data),
              acknowledgment.ok, acknowledgment.schemaVersion == 2 else {
            throw QuotaPublisherError.serverError("Usage Monitor returned an invalid v2 acknowledgment.")
        }
        let counts = [acknowledgment.persisted, acknowledgment.duplicates, acknowledgment.pruned, acknowledgment.rejected]
        guard acknowledgment.received >= 0, counts.allSatisfy({ $0 >= 0 }) else {
            throw QuotaPublisherError.serverError("Usage Monitor returned invalid acknowledgment counts.")
        }
        guard acknowledgment.received == eventCount else {
            throw QuotaPublisherError.serverError("Usage Monitor acknowledged \(acknowledgment.received) quota events; the request contained \(eventCount).")
        }
        // Subtract from the bounded sent count, so hostile counts cannot
        // overflow while checking the complete disposition of the batch.
        var unaccounted = acknowledgment.received
        for count in counts {
            guard count <= unaccounted else {
                throw QuotaPublisherError.serverError("Usage Monitor acknowledgment counts do not add up to the received total.")
            }
            unaccounted -= count
        }
        guard unaccounted == 0 else {
            throw QuotaPublisherError.serverError("Usage Monitor acknowledgment counts do not add up to the received total.")
        }
        guard acknowledgment.rejected == 0 else {
            // Include only validated counters, never raw server error details.
            throw QuotaPublisherError.serverError("Usage Monitor rejected \(acknowledgment.rejected) of \(acknowledgment.received) quota events (\(acknowledgment.persisted) persisted, \(acknowledgment.duplicates) duplicates, \(acknowledgment.pruned) pruned).")
        }
        return acknowledgment
    }

    public nonisolated func buildUsageMonitorV2Payload(windows: [QuotaWindow], occurredAtIso: String, machineName: String? = nil, producerInstanceId: String = QuotaPublisher.producerInstanceId) throws -> Data {
        try makeUsageMonitorV2Payload(windows: windows, occurredAtIso: occurredAtIso, machineName: machineName, producerInstanceId: producerInstanceId).data
    }

    private nonisolated func makeUsageMonitorV2Payload(windows: [QuotaWindow], occurredAtIso: String, machineName: String?, producerInstanceId: String = QuotaPublisher.producerInstanceId) throws -> (data: Data, eventCount: Int) {
        let machine = machineName ?? Self.machineName
        let events: [[String: Any]] = windows.compactMap { window in
            let remaining = window.boundedRemainingPercent
            guard window.hasReading || window.planMetadata != nil else { return nil }
            let seriesKey = window.resetAt ?? "\(occurredAtIso.prefix(13)):00"
            let bucketId = UsageMonitorPushMetadata.bucketId(for: window)
            let readingTime = window.occurredAt.isEmpty ? occurredAtIso : window.occurredAt
            // Include the instance in a length-prefixed key: two Macs can observe
            // the same bucket at the same instant, while retries stay idempotent.
            var eventId = "subq:" + [producerInstanceId, window.canonicalProviderKey, bucketId, seriesKey, readingTime]
                .map { "\($0.utf8.count):\($0)" }.joined()
            let planFields = window.planMetadata.map(Self.planTransportFields) ?? [:]
            if !planFields.isEmpty, let data = try? JSONSerialization.data(withJSONObject: planFields, options: [.sortedKeys]) {
                let identity = Data(eventId.utf8) + Data([0x1f]) + data
                eventId = "subq:plan:" + SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
            }
            let clampedRemaining = remaining.map { round($0 * 100.0) / 100.0 }

            var meta: [String: Any] = [
                "bucketId": bucketId,
                //  The shared cap rule decides, as it does on every surface:  a
                //  reading at or below the threshold is a spent allowance, and
                //  the provider's own exhausted word is the fallback for a
                //  window that reports no figure at all.  A local zero test
                //  here left the wire disagreeing with the at-cap line the
                //  owner reads (Kody review 2026-10-21).
                "isExhausted": QuotaCapRule.isExhausted(remainingPercent: clampedRemaining,
                                                         providerSaysExhausted: window.isExhausted),
                "remainingUnknown": clampedRemaining == nil,
                "scale": "percent_0_100",
                "source": Self.producerId,
                "machine": machine,
                "producerInstanceId": producerInstanceId
            ]
            if let resetAt = window.resetAt { meta["resetAt"] = resetAt }
            if let w = UsageMonitorPushMetadata.quotaWindow(for: window) ?? window.window {
                meta["quotaWindow"] = w
            }
            if let modelId = window.modelId { meta["modelId"] = modelId }
            if let plan = window.planName { meta["planType"] = plan }
            meta.merge(planFields) { _, new in new }
            if let remaining = clampedRemaining {
                meta["usedPercent"] = round(max(0, min(100, 100 - remaining)) * 100) / 100
            } else if let absoluteRemaining = window.absoluteRemaining {
                meta["absoluteRemaining"] = absoluteRemaining
                if let absoluteLimit = window.absoluteLimit { meta["absoluteLimit"] = absoluteLimit }
                if let quotaUnit = window.quotaUnit { meta["quotaUnit"] = quotaUnit }
                meta["remainingUnknown"] = false
                if let absoluteLimit = window.absoluteLimit, absoluteLimit > 0 {
                    let remainingPercent = absoluteRemaining / absoluteLimit * 100
                    meta["usedPercent"] = round(max(0, min(100, 100 - remainingPercent)) * 100) / 100
                }
            }

            var event: [String: Any] = [
                "eventId": eventId,
                "provider": window.canonicalProviderKey,
                "service": "codecaps",
                "label": window.label,
                "metricType": "quota",
                "billingMode": "actual",
                "confidence": "actual",
                "occurredAt": readingTime,
                "metadata": meta
            ]
            if let remaining = clampedRemaining {
                event["limit"] = 100
                event["credits"] = remaining
            } else if let absoluteRemaining = window.absoluteRemaining, let absoluteLimit = window.absoluteLimit {
                event["limit"] = absoluteLimit
                event["credits"] = absoluteRemaining
            }
            // Provenance lives in `metadata` only.  The v2 event schema is
            // strict and `additionalProperties: false`: putting `machine` or
            // `producerInstanceId` on the event itself is rejected as
            // "(root): Unrecognized key", and `machine` on the batch root is
            // rejected the same way.  Either one fails the whole POST with
            // HTTP 400 "Invalid usage telemetry v2 batch" before a single
            // event is looked at, which is why the push showed the same error
            // no matter which window it carried.
            if let plan = window.planName { event["tier"] = plan }
            return event
        }

        let root: [String: Any] = [
            "schemaVersion": 2,
            "producerId": Self.producerId,
            "producerInstanceId": producerInstanceId,
            "events": events
        ]
        return (try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]), events.count)
    }

    /// Usage Monitor permits scalar metadata values only.
    private nonisolated static func planTransportFields(_ plan: PlanMetadata) -> [String: Any] {
        var fields: [String: Any] = ["planHasMismatch": plan.hasMismatch]
        fields["planDetectedName"] = plan.detectedPlanName
        fields["planUserUpdatedAt"] = plan.userUpdatedAt
        fields["planUserName"] = plan.userPlanName
        fields["planUserCostUsd"] = plan.userCostUsd
        fields["planUserRenewalDateText"] = plan.userRenewalDateText
        fields["planUserSubtitle"] = plan.userSubtitle
        fields["planShowCostAndRenewal"] = plan.showCostAndRenewal
        return fields
    }

    public nonisolated func buildGenericWebhookPayload(windows: [QuotaWindow], occurredAtIso: String, machineName: String?, producerInstanceId: String = QuotaPublisher.producerInstanceId) throws -> Data {
        let machine = machineName ?? Self.machineName
        let windowPayloads: [[String: Any]] = try windows.map { w in
            var dict: [String: Any] = [
                "id": w.id,
                "provider": w.provider,
                "label": w.label,
                "status": w.status.rawValue,
                "isExhausted": w.isExhausted,
                "producerInstanceId": producerInstanceId,
                "machine": machine
            ]
            if let rem = w.remainingPercent { dict["remainingPercent"] = rem }
            if let reset = w.resetAt { dict["resetAt"] = reset }
            if let win = w.window { dict["window"] = win }
            if let plan = w.planName { dict["plan"] = plan }
            if let planMetadata = w.planMetadata {
                dict["planMetadata"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(planMetadata))
            }
            dict["occurredAt"] = w.occurredAt
            return dict
        }

        let root: [String: Any] = [
            "format": "codecaps-quotas",
            "version": 1,
            "generatedAt": occurredAtIso,
            "machine": machine,
            "producerInstanceId": producerInstanceId,
            "count": windows.count,
            "windows": windowPayloads
        ]
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }
}
