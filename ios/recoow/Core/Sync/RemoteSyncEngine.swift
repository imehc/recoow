import Foundation
import GRDB
import Network
import OSLog

final class RemoteSyncEngine: SyncEngine, @unchecked Sendable {
    private let repository: FullSyncRepository
    private let media: SyncMediaTransfer
    private let notifications: SyncNotificationDelivery
    private let config: RecoowSyncConfig
    private let api: RecoowAPIClient
    private let progress: SyncProgressStore
    private let serverStatus: SyncServerStatusStore?
    private let monitor: NWPathMonitor?
    private let gate = RunGate()
    private let compatibilityGate = RunGate()
    private var compatibilityRevision = UUID()

    private actor RunGate {
        private var running = false
        private var requested = false
        private var retry: Task<Void, Never>?
        private var active: Task<Void, Never>?
        private var runID: UUID?

        func claim() -> Bool {
            if running { requested = true; return false }
            running = true
            retry?.cancel()
            retry = nil
            return true
        }

        func finish(id: UUID, repeatRequested: Bool) -> Bool {
            guard runID == id else { return false }
            if requested && repeatRequested { requested = false; return true }
            requested = false
            running = false
            active = nil
            runID = nil
            return false
        }

        func start(action: @escaping @Sendable () async -> TimeInterval?) async {
            guard claim() else { return }
            let id = UUID()
            runID = id
            let task = Task {
                var again = true
                while again && !Task.isCancelled {
                    let delay = await action()
                    again = self.finish(id: id, repeatRequested: delay == nil && !Task.isCancelled)
                    if let delay, !Task.isCancelled { self.schedule(after: delay) { await self.start(action: action) } }
                }
                if Task.isCancelled { _ = self.finish(id: id, repeatRequested: false) }
            }
            active = task
            await task.value
        }

        func cancel() async {
            requested = false
            retry?.cancel(); retry = nil
            let task = active
            task?.cancel()
            await task?.value
        }

        func schedule(after delay: TimeInterval, action: @escaping @Sendable () async -> Void) {
            retry?.cancel()
            retry = Task {
                do {
                    try await Task.sleep(for: .seconds(delay))
                    await action()
                } catch {}
            }
        }
    }

    init(database: AppDatabase, config: RecoowSyncConfig, api: RecoowAPIClient,
         scheduler: any AppNotificationScheduling, progress: SyncProgressStore,
         serverStatus: SyncServerStatusStore? = nil, monitor: NWPathMonitor? = NWPathMonitor()) {
        repository = FullSyncRepository(database: database)
        media = SyncMediaTransfer(database: database)
        notifications = SyncNotificationDelivery(database: database, scheduler: scheduler)
        self.config = config
        self.api = api
        self.progress = progress
        self.serverStatus = serverStatus
        self.monitor = monitor
        monitor?.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied, let self else { return }
            Task {
                await self.refreshCompatibilityIfPaused()
                guard self.config.isSyncEnabled else { return }
                try? await self.repository.database.writer.write { db in
                    try db.execute(sql: "UPDATE sync_targets SET next_attempt_at = 0")
                }
                await self.enqueueScan()
            }
        }
        monitor?.start(queue: DispatchQueue(label: "recoow.sync.network"))
    }

    deinit { monitor?.cancel() }

    func enqueueScan() async {
        await gate.start { [weak self] in await self?.synchronize() }
    }

    func cancelScan() async {
        compatibilityRevision = UUID()
        await compatibilityGate.cancel()
        await gate.cancel()
    }

    func refreshCompatibilityIfPaused() async {
        await compatibilityGate.start { [weak self] in
            await self?.recheckCompatibility()
            return nil
        }
    }

    func refreshServerStatus() async {
        guard config.isConfigured, config.isSyncEnabled, let scope = config.activeScope else { return }
        let connectionID = config.connectionID
        let deviceToken = config.deviceToken
        let accessToken = repository.database.syncAccessToken
        let client = api.frozenSession()
        do {
            guard let target = try? repository.target(scope: scope) else { return }
            let value = try await client.syncStatus(generation: target.generation, cursor: target.receivedCursor)
            guard config.isConfigured, config.isSyncEnabled, config.connectionID == connectionID,
                  config.deviceToken == deviceToken, repository.database.syncAccessToken == accessToken,
                  config.activeScope == scope else { return }
            serverStatus?.update(SyncServerStatus(
                generation: value.generation, head: value.head, cursor: value.cursor,
                pendingRecords: value.pendingRecords,
                lastChange: value.lastChange.map {
                    SyncServerLastChange(deviceID: $0.deviceID, deviceName: $0.deviceName,
                                         client: $0.client, acceptedAtMs: $0.acceptedAtMs)
                }
            ))
        } catch {
            // 旧版服务端、离线或状态改变时保留上次展示，不影响同步流程。
        }
    }

    private func recheckCompatibility() async {
        guard config.isConfigured, !config.isSyncEnabled, config.lastSyncState == "incompatible",
              let accountID = config.accountID, let accessToken = repository.database.syncAccessToken else { return }
        let connectionID = config.connectionID
        let deviceToken = config.deviceToken
        let revision = compatibilityRevision
        let client = api.frozenSession()
        do {
            // 暂停期间只读能力接口，不注册设备、不建立同步目标，也不恢复自动同步。
            let capabilities = try await client.capabilities()
            try capabilities.validate(accountID: accountID)
            try Task.checkCancellation()
            guard config.isConfigured, !config.isSyncEnabled, config.lastSyncState == "incompatible",
                  config.connectionID == connectionID, config.deviceToken == deviceToken, compatibilityRevision == revision,
                  repository.database.syncAccessToken == accessToken else { return }
            config.lastSyncState = "waiting"
            config.lastSyncMessage = ""
            if !progress.isRunning { progress.reset() }
        } catch {
            // 离线、无效响应或仍不兼容都不能证明已恢复，保留原有暂停原因。
        }
    }

    private func synchronize() async -> TimeInterval? {
        guard config.isConfigured, config.isSyncEnabled, let accountID = config.accountID,
              let accessToken = repository.database.syncAccessToken else { return nil }
        compatibilityRevision = UUID()
        let database = repository.database
        let connectionID = config.connectionID
        let deviceToken = config.deviceToken
        let client = api.frozenSession()
        let isCurrent: @Sendable () -> Bool = { [config, database] in
            config.isConfigured && config.isSyncEnabled && config.connectionID == connectionID && config.deviceToken == deviceToken && database.syncAccessToken == accessToken
        }
        let repository = FullSyncRepository(database: database, isCurrent: isCurrent)
        var scope: String?
        progress.begin()
        do {
            let capabilities = try await client.capabilities()
            try capabilities.validate(accountID: accountID)
            try config.bindDataset(endpoint: config.baseURL, accountID: accountID)
            if capabilities.features.contains("device_profiles_v1") { try await client.registerDeviceProfile() }
            guard isCurrent() else { throw CloudAPIError.syncRejected(AppLocalization.string("连接或本地数据库已改变")) }
            if let oldScope = config.activeScope, oldScope.hasPrefix(connectionID + ":"),
               oldScope != connectionID + ":" + capabilities.dataset.generation {
                config.isSyncEnabled = false
                config.needsCloudResetConfirmation = true
                config.lastSyncMessage = AppLocalization.string("云端备份已清空或重建，已暂停同步。重新启用会将本机数据上传至云端。")
                progress.finish(success: false)
                return nil
            }
            var target = try repository.prepareTarget(connectionID: connectionID, capabilities: capabilities)
            scope = target.scope
            config.activeScope = target.scope
            let remainingDelay = Double(target.nextAttemptAt - SyncableTimestamp.nowMilliseconds()) / 1000
            if remainingDelay > 0 {
                progress.reset()
                return remainingDelay
            }
            var received = 0
            if !target.bootstrapComplete {
                progress.beginReceiving()
                received += try await receivePages(target: target, repository: repository, api: client, isCurrent: isCurrent,
                                                   useManifest: capabilities.features.contains("manifest_bootstrap_v1"))
            }
            var confirmed = 0
            var conflicts = 0
            var uploadFailure: Error?
            if let queued = try? repository.pendingCount(scope: target.scope), queued > 0 {
                progress.beginUpload(total: queued)
            }
            while isCurrent() {
                let pending = try repository.pending(scope: target.scope)
                if pending.isEmpty { break }
                do {
                    _ = try await media.transfer(scope: target.scope, direction: "upload", api: client, isCurrent: isCurrent) { [progress] done, total in
                        await progress.setMedia(done: done, total: total)
                    }
                    let response = try await client.push(items: pending.map(\.item), generation: target.generation)
                    guard isCurrent() else { throw CloudAPIError.syncRejected(AppLocalization.string("连接或本地数据库已改变，保留待确认修改")) }
                    conflicts += try repository.acknowledge(scope: target.scope, pending: pending, response: response)
                    let accepted = response.results.filter { [.applied, .duplicate, .conflict].contains($0.status) }.count
                    confirmed += accepted
                    progress.addUploaded(accepted)
                    if accepted < pending.count {
                        throw CloudAPIError.syncRejected(AppLocalization.format("部分变更未确认：%@", response.results.filter { ![.applied, .duplicate, .conflict].contains($0.status) }.map { $0.status.rawValue }.joined(separator: ", ")))
                    }
                } catch {
                    if case CloudAPIError.badStatus(400, let message) = error, message.contains("media_not_ready") {
                        let mediaScope = target.scope
                        try await repository.database.writer.write { db in
                            try repository.requireCurrent()
                            try db.execute(sql: "UPDATE sync_media_jobs SET state = 'pending' WHERE scope = ? AND direction = 'upload'", arguments: [mediaScope])
                        }
                    }
                    uploadFailure = error
                    break
                }
                try Task.checkCancellation()
            }
            guard isCurrent() else { throw CloudAPIError.syncRejected(AppLocalization.string("连接或本地数据库已改变")) }
            target = try repository.target(scope: target.scope)
            progress.beginReceiving(received: received)
            received += try await receivePages(target: target, repository: repository, api: client, isCurrent: isCurrent,
                                               useManifest: capabilities.features.contains("manifest_bootstrap_v1"))
            progress.beginMedia(direction: "download")
            let downloaded = try await media.transfer(scope: target.scope, direction: "download", api: client, isCurrent: isCurrent) { [progress] done, total in
                await progress.setMedia(done: done, total: total)
            }
            let blocked = try repository.unappliedCount(scope: target.scope)
            if blocked > 0 { throw CloudAPIError.syncRejected(AppLocalization.format("%d 条数据仍在 inbox 等待依赖，未推进应用游标", blocked)) }
            if let uploadFailure { throw uploadFailure }
            var notificationMessage = ""
            do { try await notifications.flush() } catch {
                notificationMessage = AppLocalization.format("；通知更新待重试：%@", error.localizedDescription)
            }
            try repository.markSuccess(scope: target.scope)
            let latest = try repository.target(scope: target.scope)
            config.syncCursor = latest.appliedCursor
            config.lastSyncedAt = Date()
            let unresolved = try repository.conflicts(scope: target.scope).count
            config.lastSyncState = unresolved > 0 ? "conflicts" : notificationMessage.isEmpty ? "synced" : "waiting"
            let summary = unresolved == 0
                ? AppLocalization.string("同步完成")
                : AppLocalization.string("同步结束，存在待处理冲突")
            config.lastSyncMessage = AppLocalization.format(
                "%@：确认 %d 条，接收 %d 条，媒体 %d 个；%d 条冲突保留本地内容，等待手动确认%@",
                summary, confirmed, received, downloaded, unresolved, notificationMessage
            )
            AppLogger.sync.info("全量同步完成，确认 \(confirmed, privacy: .public) 条，冲突 \(conflicts, privacy: .public) 条")
            await refreshServerStatus()
            progress.finish(success: true)
            return notificationMessage.isEmpty ? nil : 30
        } catch {
            guard isCurrent() else {
                progress.reset()
                return nil
            }
            // GRDB 7 异步读写会响应 Task 取消；主动取消扫描不应覆盖上次同步状态或记录失败重试。
            if error is CancellationError {
                progress.reset()
                return nil
            }
            if case CloudAPIError.incompatible = error {
                // 只有已成功获取能力响应并确认契约不兼容，才关闭同步；离线仍走普通重试。
                config.lastSyncState = "incompatible"
                config.lastSyncMessage = AppLocalization.format("同步已暂停：%@。本机数据保留，更新后请重新开启同步。", error.localizedDescription)
                config.isSyncEnabled = false
                progress.finish(success: false)
                return nil
            }
            config.lastSyncMessage = AppLocalization.format("同步未完成：%@；数据保留，将自动重试", error.localizedDescription)
            config.lastSyncState = error is URLError ? "offline" : "waiting"
            if case CloudAPIError.badStatus(401, _) = error {
                config.lastSyncState = "authentication"
                config.isSyncEnabled = false
                progress.finish(success: false)
                return nil
            }
            AppLogger.sync.error("同步失败: \(error.localizedDescription, privacy: .public)")
            progress.finish(success: false)
            if let scope {
                if case CloudAPIError.badStatus(409, let message) = error, message == "reset_required" {
                    try? await repository.database.writer.write { db in
                        try repository.requireCurrent()
                        try FullSyncRepository.reset(db: db, scope: scope, watermark: 0)
                    }
                }
                return (try? repository.markFailure(scope: scope, message: error.localizedDescription)) ?? 10
            }
            return 30
        }
    }

    private func receivePages(target: SyncTarget, repository: FullSyncRepository, api: RecoowAPIClient, isCurrent: @Sendable () -> Bool,
                              useManifest: Bool) async throws -> Int {
        var target = target
        var received = 0
        while true {
            guard isCurrent() else { throw CloudAPIError.syncRejected(AppLocalization.string("连接已改变")) }
            let data: Data
            var candidates: [Int64: SyncManifestCandidate] = [:]
            if useManifest && !target.bootstrapComplete {
                let manifest = try await api.fetchManifest(target: target)
                try repository.persistManifest(manifest, target: target)
                let entries = try RecoowAPIClient.manifestEntries(manifest, target: target)
                candidates = try repository.manifestCandidates(entries, scope: target.scope)
                data = try await api.hydrateManifest(manifest, target: target, candidates: candidates)
            } else {
                data = try await api.fetchSyncPage(target: target)
            }
            guard isCurrent() else { throw CloudAPIError.syncRejected(AppLocalization.string("连接已改变，未应用旧响应")) }
            let more = try repository.receive(data, target: target, matchedOutbox: candidates)
            let applied = try repository.applyInbox(scope: target.scope)
            received += applied
            progress.addReceived(applied)
            if !more { break }
            target = try repository.target(scope: target.scope)
        }
        return received
    }
}
