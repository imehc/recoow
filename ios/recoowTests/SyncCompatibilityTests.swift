import Foundation
import GRDB
import XCTest
@testable import recoow

@MainActor
final class SyncCompatibilityTests: XCTestCase {
    private nonisolated struct OutboxSnapshotRow: FetchableRecord, Decodable, Equatable, Sendable {
        let id: Int64
        let scope: String
        let mutationID: String
        let tableName: String
        let entityID: String
        let operation: String
        let payloadJSON: String
        let baseVersion: Int64
        let status: String

        enum CodingKeys: String, CodingKey {
            case id
            case scope
            case mutationID = "mutation_id"
            case tableName = "table_name"
            case entityID = "entity_id"
            case operation
            case payloadJSON = "payload_json"
            case baseVersion = "base_version"
            case status
        }
    }

    private func client(configured: Bool = true, mode: CompatibilityProtocol.Mode = .mismatch,
                        progress: SyncProgressStore? = nil) throws
        -> (RemoteSyncEngine, RecoowSyncConfig, AppDatabase, String) {
        let name = "compatibility-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let config = RecoowSyncConfig(defaults: defaults)
        let host = name + ".example"
        if configured {
            try config.installDeviceCredentials(endpoint: "https://" + host, accountID: "account",
                deviceID: "device", token: "test-token", enableSync: false)
        }
        config.isSyncEnabled = true
        CompatibilityProtocol.set(mode, host: host)
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [CompatibilityProtocol.self]
        let session = URLSession(configuration: sessionConfig)
        let database = try AppDatabase.makeInMemory()
        let engine = RemoteSyncEngine(database: database, config: config,
            api: RecoowAPIClient(config: config, session: session),
            scheduler: CompatibilityScheduler(), progress: progress ?? SyncProgressStore(), monitor: nil)
        addTeardownBlock {
            await engine.cancelScan()
            session.invalidateAndCancel()
            try config.reset()
            defaults.removePersistentDomain(forName: name)
        }
        return (engine, config, database, host)
    }

    func testUnconfiguredServerMakesNoRequestAndDoesNotPause() async throws {
        let (engine, config, _, host) = try client(configured: false)
        await engine.enqueueScan()
        XCTAssertEqual(CompatibilityProtocol.count(host), 0)
        XCTAssertTrue(config.isSyncEnabled)
        XCTAssertNotEqual(config.lastSyncState, "incompatible")
    }

    func testOfflineAndInvalidResponsesDoNotDisableSync() async throws {
        for mode in [CompatibilityProtocol.Mode.offline, .unavailable, .malformed] {
            let (engine, config, _, _) = try client(mode: mode)
            config.syncCursor = 42
            await engine.enqueueScan()
            await engine.cancelScan()
            XCTAssertTrue(config.isSyncEnabled)
            XCTAssertEqual(config.syncCursor, 42)
            XCTAssertNotEqual(config.lastSyncState, "incompatible")
        }
    }

    func testConfirmedMismatchPausesWithoutChangingLocalBillsOrQueue() async throws {
        let (engine, config, database, host) = try client()
        let changes = ChangeLogRepository(database: database)
        let repository = BillRepository(database: database, changeLogRepository: changes, deviceIdentifier: DeviceIdentifier())
        let bill = try repository.saveBill(.makeNew(title: "本地账单", originalAmountCents: 2000,
            discountAmountCents: 123, finalAmountCents: 1877, billType: .expense, categoryRawValue: "shopping",
            paymentMethod: .cash, note: nil, startLocation: nil, endLocation: nil, transportLines: nil,
            occurredAt: 1, imageData: nil, deviceID: "test"))
        let pending = try changes.fetchPending().map(\.payloadJSON)
        config.syncCursor = 42
        await engine.enqueueScan()
        XCTAssertFalse(config.isSyncEnabled)
        XCTAssertEqual(config.lastSyncState, "incompatible")
        XCTAssertEqual(config.syncCursor, 42)
        XCTAssertEqual(try repository.fetchRecentBills(), [bill])
        XCTAssertEqual(try changes.fetchPending().map(\.payloadJSON), pending)
        let count = CompatibilityProtocol.count(host)
        await engine.enqueueScan()
        XCTAssertEqual(CompatibilityProtocol.count(host), count)
        var edited = bill
        edited.note = "暂停同步时仍可编辑"
        XCTAssertEqual(try repository.saveBill(edited).finalAmountCents, 1877)
    }

    func testReenablingChecksCompatibilityAgainAndCanResume() async throws {
        let (engine, config, _, host) = try client()
        await engine.enqueueScan()
        XCTAssertFalse(config.isSyncEnabled)
        CompatibilityProtocol.set(.compatible, host: host)
        config.isSyncEnabled = true
        await engine.enqueueScan()
        XCTAssertTrue(config.isSyncEnabled)
        XCTAssertEqual(config.lastSyncState, "synced")
        XCTAssertNotNil(config.lastSyncedAt)
    }

    func testPausedCompatibilityRecoveryOnlyReadsCapabilitiesAndKeepsLocalState() async throws {
        let progress = SyncProgressStore()
        let (engine, config, database, host) = try client(progress: progress)
        await engine.enqueueScan()
        XCTAssertEqual(progress.phase, .failed)
        config.syncCursor = 42
        config.activeScope = "existing"
        config.lastSyncedAt = Date(timeIntervalSince1970: 123)
        config.needsCloudResetConfirmation = true
        try await database.writer.write { db in
            try db.execute(sql: "INSERT INTO sync_targets(scope, connection_id, account_id, generation, bootstrap_watermark, applied_cursor) VALUES ('existing', 'connection', 'account', 'generation', 42, 42)")
            for status in ["pending", "conflict"] {
                try db.execute(sql: "INSERT INTO sync_outbox(scope, mutation_id, table_name, entity_id, operation, payload_json, base_version, status) VALUES ('existing', ?, 'diary_tags', ?, 'update', '{\"name\":\"local\"}', 0, ?)", arguments: [status, status, status])
            }
        }
        let before = try await database.writer.read {
            try OutboxSnapshotRow.fetchAll($0, sql: "SELECT id, scope, mutation_id, table_name, entity_id, operation, payload_json, base_version, status FROM sync_outbox ORDER BY id")
        }
        CompatibilityProtocol.set(.compatibleProfiles, host: host)
        let count = CompatibilityProtocol.count(host)
        await engine.refreshCompatibilityIfPaused()
        XCTAssertEqual(CompatibilityProtocol.count(host), count + 1)
        XCTAssertEqual(CompatibilityProtocol.paths(host), Array(repeating: "GET /api/sync/capabilities", count: count + 1))
        XCTAssertFalse(config.isSyncEnabled)
        XCTAssertEqual(config.lastSyncState, "waiting")
        XCTAssertEqual(config.lastSyncMessage, "")
        XCTAssertEqual(progress.phase, .idle)
        XCTAssertEqual(config.syncCursor, 42)
        XCTAssertEqual(config.activeScope, "existing")
        XCTAssertEqual(config.lastSyncedAt, Date(timeIntervalSince1970: 123))
        XCTAssertTrue(config.needsCloudResetConfirmation)
        let after = try await database.writer.read {
            try OutboxSnapshotRow.fetchAll($0, sql: "SELECT id, scope, mutation_id, table_name, entity_id, operation, payload_json, base_version, status FROM sync_outbox ORDER BY id")
        }
        let cursor = try await database.writer.read { try Int.fetchOne($0, sql: "SELECT applied_cursor FROM sync_targets WHERE scope = 'existing'") }
        XCTAssertEqual(after, before)
        XCTAssertEqual(cursor, 42)
        await engine.refreshCompatibilityIfPaused()
        await engine.enqueueScan()
        XCTAssertEqual(CompatibilityProtocol.count(host), count + 1)
    }

    func testFailedPausedRecheckKeepsWarningAndDoesNotCreateSyncTarget() async throws {
        let (engine, config, database, host) = try client()
        await engine.enqueueScan()
        let message = config.lastSyncMessage
        for mode in [CompatibilityProtocol.Mode.mismatch, .offline, .unavailable, .malformed, .wrongAccount] {
            CompatibilityProtocol.set(mode, host: host)
            await engine.refreshCompatibilityIfPaused()
            XCTAssertFalse(config.isSyncEnabled)
            XCTAssertEqual(config.lastSyncState, "incompatible")
            XCTAssertEqual(config.lastSyncMessage, message)
        }
        let targets = try await database.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM sync_targets") }
        XCTAssertEqual(targets, 0)
    }

    func testOrdinaryDisabledAndUnconfiguredConnectionsDoNotRecheck() async throws {
        for configured in [true, false] {
            let (engine, config, _, host) = try client(configured: configured, mode: .compatible)
            config.isSyncEnabled = false
            await engine.refreshCompatibilityIfPaused()
            XCTAssertEqual(CompatibilityProtocol.count(host), 0)
            XCTAssertFalse(config.isSyncEnabled)
        }
    }

    func testPausedRecheckIgnoresResponseAfterCredentialsChange() async throws {
        let (engine, config, _, host) = try client()
        await engine.enqueueScan()
        CompatibilityProtocol.set(.compatible, host: host)
        let started = expectation(description: "能力校验已发出")
        CompatibilityProtocol.hold(host, started: started)
        let check = Task { await engine.refreshCompatibilityIfPaused() }
        await fulfillment(of: [started], timeout: 5)
        try config.installDeviceCredentials(endpoint: config.baseURL, accountID: "account",
            deviceID: "replacement-device", token: "replacement-token", enableSync: false)
        config.lastSyncState = "incompatible"
        config.lastSyncMessage = "新连接的暂停原因"
        XCTAssertTrue(CompatibilityProtocol.resume(host))
        await check.value
        XCTAssertEqual(config.lastSyncState, "incompatible")
        XCTAssertEqual(config.lastSyncMessage, "新连接的暂停原因")
        XCTAssertFalse(config.isSyncEnabled)
    }

    func testPausedRecheckCannotClearNewerIncompatibility() async throws {
        let (engine, config, _, host) = try client()
        await engine.enqueueScan()
        let started = expectation(description: "旧能力校验已发出")
        CompatibilityProtocol.hold(host, started: started)
        let check = Task { await engine.refreshCompatibilityIfPaused() }
        await fulfillment(of: [started], timeout: 5)
        config.isSyncEnabled = true
        await engine.enqueueScan()
        CompatibilityProtocol.set(.compatible, host: host)
        XCTAssertTrue(CompatibilityProtocol.resume(host))
        await check.value
        XCTAssertEqual(config.lastSyncState, "incompatible")
        XCTAssertFalse(config.isSyncEnabled)
    }

    func testCancelledPausedRecheckKeepsWarning() async throws {
        let (engine, config, _, host) = try client()
        await engine.enqueueScan()
        let started = expectation(description: "可取消的能力校验已发出")
        CompatibilityProtocol.hold(host, started: started)
        let check = Task { await engine.refreshCompatibilityIfPaused() }
        await fulfillment(of: [started], timeout: 5)
        await engine.cancelScan()
        await check.value
        XCTAssertEqual(config.lastSyncState, "incompatible")
        XCTAssertFalse(config.isSyncEnabled)
    }
}

private struct CompatibilityScheduler: AppNotificationScheduling {
    func schedule(_ request: AppNotificationRequest) async throws {}
    func cancel(identifiers: [String]) {}
    func clearBadge() async {}
}

private final class CompatibilityProtocol: URLProtocol, @unchecked Sendable {
    enum Mode: Sendable { case mismatch, compatible, compatibleProfiles, offline, unavailable, malformed, wrongAccount }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var modes: [String: Mode] = [:]
    nonisolated(unsafe) private static var counts: [String: Int] = [:]
    nonisolated(unsafe) private static var requests: [String: [String]] = [:]
    nonisolated(unsafe) private static var holds: [String: XCTestExpectation] = [:]
    nonisolated(unsafe) private static var pending: [String: CompatibilityProtocol] = [:]

    static func set(_ mode: Mode, host: String) { lock.withLock { modes[host] = mode } }
    static func count(_ host: String) -> Int { lock.withLock { counts[host] ?? 0 } }
    static func paths(_ host: String) -> [String] { lock.withLock { requests[host] ?? [] } }
    static func hold(_ host: String, started: XCTestExpectation) { lock.withLock { holds[host] = started } }
    static func resume(_ host: String) -> Bool {
        let request = lock.withLock { pending.removeValue(forKey: host) }
        request?.respond()
        return request != nil
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let host = request.url!.host!
        let held = Self.lock.withLock {
            Self.counts[host, default: 0] += 1
            Self.requests[host, default: []].append((request.httpMethod ?? "GET") + " " + request.url!.path)
            let held = Self.holds.removeValue(forKey: host)
            if held != nil { Self.pending[host] = self }
            return held
        }
        if let held { held.fulfill(); return }
        respond()
    }
    private func respond() {
        let mode = Self.lock.withLock { Self.modes[request.url!.host!] ?? .mismatch }
        if mode == .offline {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        do {
            let body: Data
            if mode == .malformed { body = Data("{}".utf8) }
            else if request.url!.path == "/api/sync/capabilities" {
                var contracts = SyncEntityCatalog.contracts
                if mode == .mismatch { contracts["bills"] = 3 }
                body = try JSONSerialization.data(withJSONObject: [
                    "protocolVersion": 2, "accountId": mode == .wrongAccount ? "other" : "account", "contracts": contracts,
                    "dataset": ["generation": "generation", "head": 0, "minCursor": 0],
                    "features": ["revision", "receipts", "bootstrap", "media", "unknown_fields", "projections"] + (mode == .compatibleProfiles ? ["device_profiles_v1"] : [])
                ])
            } else {
                XCTAssertTrue(["/api/sync/snapshots", "/api/sync/changes"].contains(request.url!.path))
                body = try JSONSerialization.data(withJSONObject: [
                    "generation": "generation", "watermark": 0, "cursor": 0, "more": false, "entries": []
                ])
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: mode == .unavailable ? 503 : 200,
                httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {
        Self.lock.withLock {
            let host = request.url!.host!
            if Self.pending[host] === self { Self.pending.removeValue(forKey: host) }
        }
    }
}
