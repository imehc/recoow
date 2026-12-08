import Foundation
import GRDB

nonisolated struct SyncQueueSummary: Equatable, Sendable {
    var pending = 0
    var conflicts = 0
    var media = 0
    var waiting = 0
    var notifications = 0
    var bootstrapComplete = false

    var isCaughtUp: Bool {
        bootstrapComplete && pending == 0 && conflicts == 0 && media == 0 && waiting == 0 && notifications == 0
    }

    static func fetch(_ db: Database, scope: String?) throws -> Self {
        guard let scope else {
            let tables = SyncEntityCatalog.tables.sorted()
            let placeholders = Array(repeating: "?", count: tables.count).joined(separator: ",")
            let pending = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM (SELECT DISTINCT entity_table, entity_id FROM change_log
                WHERE synced_at_ms IS NULL AND entity_table IN (\(placeholders)))
                """, arguments: StatementArguments(tables)) ?? 0
            return Self(pending: pending)
        }
        // 首页展示记录数量，同一条记录的连续修改只计一次；不加载快照和媒体内容。
        func records(_ status: String) throws -> Int {
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM (SELECT DISTINCT table_name, entity_id FROM sync_outbox
                WHERE scope = ? AND status = ?)
                """, arguments: [scope, status]) ?? 0
        }
        return try Self(
            pending: records("pending"), conflicts: records("conflict"),
            media: Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_media_jobs WHERE scope = ? AND state = 'pending'", arguments: [scope]) ?? 0,
            waiting: Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_inbox WHERE scope = ? AND applied = 0", arguments: [scope]) ?? 0,
            notifications: Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_notification_jobs") ?? 0,
            bootstrapComplete: Bool.fetchOne(db, sql: "SELECT bootstrap_complete FROM sync_targets WHERE scope = ?", arguments: [scope]) ?? false
        )
    }
}

extension FullSyncRepository {
    func observeQueueSummary(scope: String?) -> AsyncValueObservation<SyncQueueSummary> {
        ValueObservation.tracking { db in try SyncQueueSummary.fetch(db, scope: scope) }
            .values(in: database.reader, scheduling: .immediate, bufferingPolicy: .bufferingNewest(1))
    }
}
