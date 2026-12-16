import Foundation
import Observation

nonisolated struct SyncServerLastChange: Equatable, Sendable {
    let deviceID: String
    let deviceName: String
    let client: String
    let acceptedAtMs: Int64
}

nonisolated struct SyncServerStatus: Equatable, Sendable {
    let generation: String
    let head: Int64
    let cursor: Int64
    let pendingRecords: Int
    let lastChange: SyncServerLastChange?
}

/// 云端同步概况（仅用于同步详情展示），由同步引擎刷新。
@MainActor
@Observable
final class SyncServerStatusStore {
    private(set) var status: SyncServerStatus?

    func update(_ value: SyncServerStatus) {
        status = value
    }

    func reset() {
        status = nil
    }
}
