import XCTest
@testable import CodeCaps
import QuotaCore

@MainActor
final class DataModeTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = "com.jays.codecaps.data-mode." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        defaults = nil
        super.tearDown()
    }

    func testLocalSharedQuotaAliasChartsTheDonorWithoutFleetOrLocalAlertAttribution() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.jsonl")
        let now = Date()
        let formatter = ISO8601DateFormatter()
        func reading(ago: TimeInterval, remaining: Double) -> QuotaWindow {
            QuotaWindow(id: "local-mac:xai:subscription", provider: "xAI", providerKey: "xai",
                        sourceApp: "local-mac", label: "Subscription window", remainingPercent: remaining,
                        window: "7d", occurredAt: formatter.string(from: now.addingTimeInterval(-ago)))
        }
        let earlier = reading(ago: 300, remaining: 73)
        let latest = reading(ago: 120, remaining: 65)
        BurnRateMonitor.record([earlier], now: now, historyURL: url)
        defaults.set(true, forKey: "localEnabled")
        defaults.set(false, forKey: "serverEnabled")
        let model = MonitorModel(defaults: defaults, burnRateHistoryURL: url, presentsPipWindows: false)
        model.skipsSnapshotIOForTesting = true
        model.nowForTesting = { now }
        model.localResultForTesting = LocalQuotaResult(windows: [latest])
        model.refresh()
        await model.refreshTaskForTesting?.value

        XCTAssertTrue(model.serverWindowsForTesting.isEmpty)
        let xai = try XCTUnwrap(model.unfilteredDisplaySections.first { $0.providerKey == "xai" })
        let grok = try XCTUnwrap(model.unfilteredDisplaySections.first { $0.providerKey == "grok-bot" })
        XCTAssertEqual(model.chartHistorySamples(for: xai).compactMap(\.remainingPercent), [73, 65])
        XCTAssertEqual(model.chartHistorySamples(for: grok).compactMap(\.remainingPercent), [73, 65])
        XCTAssertTrue(model.localHistoryWindowIDs(for: grok).isEmpty)
        XCTAssertFalse(model.historySamples().contains { $0.providerKey == "grok-bot" })
    }

    func testDisablingLocalReadInvalidatesPendingResult() async {
        let gate = AsyncGate()
        let model = MonitorModel(defaults: defaults)
        model.skipsSnapshotIOForTesting = true
        model.localReadForTesting = {
            await gate.pause()
            return LocalQuotaResult(windows: [self.window("local")])
        }

        model.refresh()
        await gate.waitUntilEntered()
        let oldRefresh = model.refreshTaskForTesting
        model.setLocalEnabled(false)
        await gate.open()
        await oldRefresh?.value
        let localRefreshFinished = await waitForRefreshToFinish(model)
        XCTAssertTrue(localRefreshFinished, "replacement local-off refresh should finish")

        XCTAssertFalse(model.localEnabled)
        XCTAssertTrue(model.response.windows.isEmpty)
    }

    func testDisablingFleetPullInvalidatesPendingRemoteResult() async {
        defaults.set(false, forKey: "localEnabled")
        defaults.set(true, forKey: "serverEnabled")
        defaults.set("https://quota.example.test/api/quota-windows", forKey: "endpoint")
        let gate = AsyncGate()
        let model = MonitorModel(defaults: defaults)
        model.skipsSnapshotIOForTesting = true
        model.serverFetchForTesting = {
            await gate.pause()
            return QuotaResponse(generatedAt: "test", windows: [self.window("remote", source: "fleet")])
        }

        model.refresh()
        await gate.waitUntilEntered()
        let oldRefresh = model.refreshTaskForTesting
        model.disableServerPull()
        await gate.open()
        await oldRefresh?.value
        let pullRefreshFinished = await waitForRefreshToFinish(model)
        XCTAssertTrue(pullRefreshFinished, "replacement pull-off refresh should finish")

        XCTAssertFalse(model.serverEnabled)
        XCTAssertTrue(model.response.windows.isEmpty)
        XCTAssertTrue(model.fleetWindowGroups.isEmpty)
    }

    func testDisablingPushDuringTokenReadPreventsPublication() async {
        let gate = AsyncGate()
        defaults.set(true, forKey: "syncEnabled")
        defaults.set("https://quota.example.test/api/ingest/usage", forKey: "syncEndpoint")
        defaults.set(true, forKey: "hasSavedSyncToken")
        let model = MonitorModel(defaults: defaults)
        model.skipsSnapshotIOForTesting = true
        model.localResultForTesting = LocalQuotaResult(windows: [window("local")])
        model.syncTokenReadForTesting = {
            await gate.pause()
            return "test-token"
        }
        var published = 0
        model.pushForTesting = { _, _, _, _ in
            published += 1
            return QuotaPublishResult(statusCode: 200, count: 1, message: "sent")
        }

        model.refresh()
        await gate.waitUntilEntered()
        model.disableSync()
        await gate.open()
        await waitForRefreshToFinish(model)

        XCTAssertFalse(model.syncEnabled)
        XCTAssertEqual(published, 0)
    }

    func testManualPushDoesNotProbeLocalSourcesWhenReadersAreDisabled() async {
        defaults.set(false, forKey: "localEnabled")
        defaults.set(true, forKey: "syncEnabled")
        defaults.set("https://quota.example.test/api/ingest/usage", forKey: "syncEndpoint")
        let model = MonitorModel(defaults: defaults)
        var localReads = 0
        var published = 0
        model.localReadForTesting = {
            localReads += 1
            return LocalQuotaResult(windows: [self.window("local")])
        }
        model.pushForTesting = { _, _, _, _ in
            published += 1
            return QuotaPublishResult(statusCode: 200, count: 1, message: "sent")
        }

        let outcome = await model.testAndPushSync(token: "test-token")

        XCTAssertFalse(outcome.success)
        XCTAssertEqual(localReads, 0)
        XCTAssertEqual(published, 0)
    }

    func testSaveAndPushPublishesExactlyOnce() async throws {
        let model = MonitorModel(defaults: defaults)
        model.localResultForTesting = LocalQuotaResult(windows: [window("local")])
        model.syncTokenReadForTesting = { "test-token" }
        var published = 0
        model.pushForTesting = { windows, _, _, _ in
            published += 1
            return QuotaPublishResult(statusCode: 200, count: windows.count, message: "sent")
        }
        let endpoint = "https://quota.example.test/api/ingest/usage"

        try await model.saveSyncSettings(enabled: true, endpoint: endpoint, token: "", format: .usageMonitorV2)
        XCTAssertEqual(published, 0, "saving settings must not publish before the explicit Save & Push action")
        let outcome = await model.testAndPushSync(endpoint: endpoint, token: "test-token")

        XCTAssertTrue(outcome.success)
        XCTAssertEqual(outcome.message, "sent")
        XCTAssertEqual(published, 1)
    }

    func testSavingChangedPushSettingsCancelsPendingPublication() async throws {
        let gate = AsyncGate()
        defaults.set(true, forKey: "syncEnabled")
        defaults.set("https://quota.example.test/api/ingest/usage", forKey: "syncEndpoint")
        defaults.set(true, forKey: "hasSavedSyncToken")
        let model = MonitorModel(defaults: defaults)
        model.skipsSnapshotIOForTesting = true
        model.localResultForTesting = LocalQuotaResult(windows: [window("local")])
        model.syncTokenReadForTesting = {
            await gate.pause()
            return "test-token"
        }
        var published = 0
        model.pushForTesting = { _, _, _, _ in
            published += 1
            return QuotaPublishResult(statusCode: 200, count: 1, message: "sent")
        }

        model.refresh()
        await gate.waitUntilEntered()
        try await model.saveSyncSettings(enabled: false,
                                         endpoint: "https://quota.example.test/api/ingest/usage",
                                         token: "",
                                         format: .usageMonitorV2)
        await gate.open()
        await waitForRefreshToFinish(model)

        XCTAssertFalse(model.syncEnabled)
        XCTAssertEqual(published, 0)
    }

    func testAutomaticPushWithNoPublishableWindowsIsNeutral() async {
        let model = noPublishableModel()
        var attempts = 0
        model.syncTokenReadForTesting = { UUID().uuidString }
        model.pushForTesting = { windows, _, _, _ in
            attempts += 1
            XCTAssertTrue(windows.allSatisfy { $0.remainingPercent == nil })
            throw QuotaPublisherError.noPublishableWindows
        }

        model.refresh()
        let finished = await waitForRefreshToFinish(model)

        XCTAssertTrue(finished)
        XCTAssertEqual(attempts, 1)
        XCTAssertNil(model.lastSyncTime)
        XCTAssertNil(model.lastSyncStatus)
        XCTAssertNil(model.lastSyncError)
        XCTAssertFalse(model.isSyncing)
    }

    func testManualPushWithNoPublishableWindowsReportsNeutralNoOp() async {
        let model = noPublishableModel()
        var attempts = 0
        model.pushForTesting = { windows, _, _, _ in
            attempts += 1
            XCTAssertTrue(windows.allSatisfy { $0.remainingPercent == nil })
            throw QuotaPublisherError.noPublishableWindows
        }

        let outcome = await model.testAndPushSync(token: UUID().uuidString)

        XCTAssertFalse(outcome.success, "A no-op must not claim a delivery receipt")
        XCTAssertEqual(outcome.message, "No quota windows with a known remaining percentage to publish.")
        XCTAssertEqual(attempts, 1)
        XCTAssertNil(model.lastSyncTime)
        XCTAssertNil(model.lastSyncStatus)
        XCTAssertNil(model.lastSyncError)
        XCTAssertFalse(model.isSyncing)
    }

    func testManualPushKeepsAcknowledgmentFailuresVisible() async {
        let model = noPublishableModel()
        model.pushForTesting = { _, _, _, _ in
            throw QuotaPublisherError.serverError("Invalid acknowledgment.")
        }

        let outcome = await model.testAndPushSync(token: UUID().uuidString)

        XCTAssertFalse(outcome.success)
        XCTAssertEqual(outcome.message, "Server error: Invalid acknowledgment.")
        XCTAssertEqual(model.lastSyncStatus, "Error: Server error: Invalid acknowledgment.")
        XCTAssertEqual(model.lastSyncError, "Server error: Invalid acknowledgment.")
        XCTAssertNil(model.lastSyncTime)
        XCTAssertFalse(model.isSyncing)
    }

    func testTransientFleetPullFailureKeepsLastGoodWithoutServerError() async {
        defaults.set(false, forKey: "localEnabled")
        defaults.set(true, forKey: "serverEnabled")
        defaults.set("https://usage.jays.services/api/quota-windows", forKey: "endpoint")
        defaults.set(true, forKey: "hasSavedToken")
        let model = MonitorModel(defaults: defaults)
        model.skipsSnapshotIOForTesting = true

        let remote = window("remote", source: "fleet")
        model.serverFetchForTesting = { QuotaResponse(generatedAt: "seed", windows: [remote]) }
        model.refresh()
        let seeded = await waitForRefreshToFinish(model)
        XCTAssertTrue(seeded)
        XCTAssertNil(model.serverError)
        XCTAssertFalse(model.fleetGroups.isEmpty)
        XCTAssertEqual(model.serverWindowsForTesting.count, 1)

        model.serverFetchForTesting = { throw QuotaClientError.httpStatus(503) }
        model.refresh()
        let afterGatewayFailure = await waitForRefreshToFinish(model)
        XCTAssertTrue(afterGatewayFailure)
        XCTAssertNil(model.serverError)
        XCTAssertEqual(model.serverWindowsForTesting.count, 1)

        model.serverFetchForTesting = { throw QuotaClientError.transport }
        model.refresh()
        let afterTransportFailure = await waitForRefreshToFinish(model)
        XCTAssertTrue(afterTransportFailure)
        XCTAssertNotNil(model.serverError)
        XCTAssertEqual(model.serverWindowsForTesting.count, 1)

        model.serverFetchForTesting = { throw QuotaClientError.unauthorized }
        model.refresh()
        let afterUnauthorized = await waitForRefreshToFinish(model)
        XCTAssertTrue(afterUnauthorized)
        XCTAssertNotNil(model.serverError)
        XCTAssertEqual(model.serverWindowsForTesting.count, 1)
    }

    func testExpiredFleetKeepsAGatewayPullFailureVisible() async {
        defaults.set(false, forKey: "localEnabled")
        defaults.set(true, forKey: "serverEnabled")
        defaults.set("https://usage.jays.services/api/quota-windows", forKey: "endpoint")
        defaults.set(true, forKey: "hasSavedToken")
        let model = MonitorModel(defaults: defaults)
        model.skipsSnapshotIOForTesting = true

        let formatter = ISO8601DateFormatter()
        let now = Date()
        var expired = window("expired", source: "fleet")
        expired.occurredAt = formatter.string(from: now.addingTimeInterval(-2 * 60 * 60))
        expired.resetAt = formatter.string(from: now.addingTimeInterval(-60 * 60))
        expired.producerInstanceId = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        model.serverFetchForTesting = { QuotaResponse(generatedAt: "seed", windows: [expired]) }
        model.refresh()
        let seeded = await waitForRefreshToFinish(model)
        XCTAssertTrue(seeded)
        XCTAssertEqual(model.serverWindowsForTesting.count, 1)
        XCTAssertTrue(model.fleetGroups.isEmpty)

        model.serverFetchForTesting = { throw QuotaClientError.httpStatus(503) }
        model.refresh()
        let afterGatewayFailure = await waitForRefreshToFinish(model)
        XCTAssertTrue(afterGatewayFailure)
        XCTAssertNotNil(model.serverError)
        XCTAssertEqual(model.serverWindowsForTesting.count, 1)
    }

    func testGatewayFailureSurfacesWhenThisRefreshPrunesTheLastFleetGroup() async {
        defaults.set(false, forKey: "localEnabled")
        defaults.set(true, forKey: "serverEnabled")
        defaults.set("https://usage.jays.services/api/quota-windows", forKey: "endpoint")
        defaults.set(true, forKey: "hasSavedToken")
        let model = MonitorModel(defaults: defaults)
        model.skipsSnapshotIOForTesting = true

        let formatter = ISO8601DateFormatter()
        let publishedAt = Date(timeIntervalSince1970: 1_763_000_000)
        var live = window("live", source: "fleet")
        live.occurredAt = formatter.string(from: publishedAt.addingTimeInterval(-60))
        live.resetAt = formatter.string(from: publishedAt.addingTimeInterval(10 * 60))
        live.producerInstanceId = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        model.nowForTesting = { publishedAt }
        model.serverFetchForTesting = { QuotaResponse(generatedAt: "seed", windows: [live]) }
        model.refresh()
        let seeded = await waitForRefreshToFinish(model)
        XCTAssertTrue(seeded)
        XCTAssertNil(model.serverError)
        XCTAssertFalse(model.fleetGroups.isEmpty)
        XCTAssertEqual(model.serverWindowsForTesting.count, 1)

        // Same stored window, later clock: the reset has passed and the
        // reading is older than the freshness window, so this refresh
        // publishes no fleet row.  The 503 has to stay on screen.
        let prunedAt = publishedAt.addingTimeInterval(QuotaFreshnessRule.staleAfter + 60)
        model.nowForTesting = { prunedAt }
        model.serverFetchForTesting = { throw QuotaClientError.httpStatus(503) }
        model.refresh()
        let afterGatewayFailure = await waitForRefreshToFinish(model)
        XCTAssertTrue(afterGatewayFailure)
        XCTAssertTrue(model.fleetWindowGroups.isEmpty)
        XCTAssertTrue(model.fleetGroups.isEmpty)
        XCTAssertNotNil(model.serverError)
        XCTAssertEqual(model.serverWindowsForTesting.count, 1)
    }

    private func noPublishableModel() -> MonitorModel {
        defaults.set(true, forKey: "localEnabled")
        defaults.set(false, forKey: "serverEnabled")
        defaults.set(true, forKey: "syncEnabled")
        defaults.set("https://quota.example.test/api/ingest/usage", forKey: "syncEndpoint")
        defaults.set(QuotaSyncFormat.usageMonitorV2.rawValue, forKey: "syncFormat")
        let model = MonitorModel(defaults: defaults)
        model.skipsSnapshotIOForTesting = true
        var unknown = window("credits-only")
        unknown.remainingPercent = nil
        unknown.remainingUnknown = true
        model.localResultForTesting = LocalQuotaResult(windows: [unknown])
        return model
    }

    private func waitForRefreshToFinish(_ model: MonitorModel) async -> Bool {
        for _ in 0..<10_000 where model.isRefreshing {
            try? await Task.sleep(nanoseconds: 100_000)
        }
        return !model.isRefreshing
    }

    private func window(_ id: String, source: String? = nil) -> QuotaWindow {
        QuotaWindow(id: id, provider: "anthropic", providerKey: "anthropic", label: "5h",
                    remainingPercent: 50, occurredAt: ISO8601DateFormatter().string(from: Date()),
                    source: source)
    }
}

private actor AsyncGate {
    private var entered = false
    private var openState = false
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private var openWaiters: [CheckedContinuation<Void, Never>] = []

    func pause() async {
        entered = true
        enteredWaiter?.resume()
        enteredWaiter = nil
        guard !openState else { return }
        await withCheckedContinuation { continuation in
            openWaiters.append(continuation)
        }
    }

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { continuation in
            enteredWaiter = continuation
        }
    }

    func open() {
        openState = true
        let waiters = openWaiters
        openWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}
