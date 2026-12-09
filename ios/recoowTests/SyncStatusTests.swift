import Foundation
import GRDB
import SwiftUI
import XCTest
@testable import recoow

@MainActor
final class SyncStatusTests: XCTestCase {
    func testHomeAndDetailsRenderWithConfiguredSync() async throws {
        let container = AppContainer.preview
        let config = container.cloudSyncConfig
        try config.reset()
        try config.installDeviceCredentials(endpoint: "https://sync-preview.invalid", accountID: "preview",
            deviceID: "preview-device", token: "preview", enableSync: false)
        defer { try? config.reset() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previousWindow?.makeKeyAndVisible() }
        let variants: [(String, ColorScheme, DynamicTypeSize)] = [
            ("light", .light, .large), ("dark", .dark, .large), ("large", .dark, .accessibility2)
        ]
        for (name, scheme, size) in variants {
            let home = UIHostingController(rootView: NavigationStack { HomeView(openSettings: {}) }
                .environment(container).environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size))
            window.rootViewController = home
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(500))
            capture(window, name: "home-sync-\(name)")
            container.syncProgress.beginUpload(total: 12)
            container.syncProgress.addUploaded(4)
            if name == "light" {
                try await Task.sleep(for: .milliseconds(500))
                capture(window, name: "home-sync-running")
            }
            var configuration = HomeSyncConfiguration(config)
            configuration.enabled = true
            let presentation = HomeSyncPresentation(configuration: configuration,
                summary: SyncQueueSummary(pending: 8, media: 2), failed: false, running: true, retrying: false)
            let details = UIHostingController(rootView: HomeSyncDetailsView(presentation: presentation, onClose: {})
                .environment(container).environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size))
            window.rootViewController = details
            try await Task.sleep(for: .milliseconds(500))
            capture(window, name: "home-sync-details-\(name)")
            container.syncProgress.reset()
        }
    }

    private func capture(_ window: UIWindow, name: String) {
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testLastSuccessDoesNotHideNewWorkOrUnfinishedBootstrap() {
        var configuration = HomeSyncConfiguration()
        configuration.configured = true
        configuration.enabled = true
        configuration.state = "synced"
        configuration.lastSyncedAt = Date()
        let complete = SyncQueueSummary(bootstrapComplete: true)
        XCTAssertEqual(configuration.statusKey(running: false, summary: complete), "已同步")
        for summary in [SyncQueueSummary(pending: 1, bootstrapComplete: true),
                        SyncQueueSummary(media: 1, bootstrapComplete: true),
                        SyncQueueSummary(waiting: 1, bootstrapComplete: true),
                        SyncQueueSummary(notifications: 1, bootstrapComplete: true), SyncQueueSummary()] {
            XCTAssertNotEqual(configuration.statusKey(running: false, summary: summary), "已同步")
        }
        XCTAssertNotEqual(configuration.statusKey(running: false, summary: nil), "已同步")
        XCTAssertEqual(configuration.statusKey(running: true, summary: complete), "正在同步")
        XCTAssertEqual(configuration.statusKey(running: false, summary: SyncQueueSummary(conflicts: 1)), "待处理冲突")
        configuration.enabled = false
        configuration.state = "incompatible"
        XCTAssertEqual(configuration.statusKey(running: false, summary: complete), "同步已暂停")
        configuration.state = "synced"
        XCTAssertEqual(configuration.statusKey(running: false, summary: complete), "同步已关闭")
    }

    func testQueueSummaryDeduplicatesRecordsAndKeepsAccountScopesSeparate() throws {
        let database = try AppDatabase.makeInMemory()
        try database.writer.write { db in
            for scope in ["current", "other"] {
                try db.execute(sql: "INSERT INTO sync_targets(scope, connection_id, account_id, generation, bootstrap_watermark, bootstrap_complete) VALUES (?, ?, 'test', 'generation', 0, 1)", arguments: [scope, scope])
            }
            for (scope, id, status) in [("current", "one", "pending"), ("current", "one", "pending"),
                                        ("current", "two", "conflict"), ("current", "done", "applied"), ("other", "three", "pending")] {
                try db.execute(sql: "INSERT INTO sync_outbox(scope, mutation_id, table_name, entity_id, operation, payload_json, base_version, status) VALUES (?, ?, 'diary_entries', ?, 'update', '{}', 0, ?)",
                    arguments: [scope, UUID().uuidString, id, status])
            }
            let summary = try SyncQueueSummary.fetch(db, scope: "current")
            XCTAssertEqual(summary.pending, 1)
            XCTAssertEqual(summary.conflicts, 1)
            XCTAssertTrue(summary.bootstrapComplete)
            XCTAssertFalse(summary.isCaughtUp)
            try db.execute(sql: "UPDATE sync_outbox SET status = 'applied' WHERE scope = 'current'")
            XCTAssertTrue(try SyncQueueSummary.fetch(db, scope: "current").isCaughtUp)
        }
    }
}
