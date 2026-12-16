import SwiftUI

struct HomeSyncConfiguration: Equatable {
    var configured = false
    var enabled = false
    var connectionID = ""
    var scope: String?
    var state = "waiting"
    var needsReset = false
    var lastSyncedAt: Date?

    init() {}

    init(_ config: RecoowSyncConfig) {
        configured = config.isConfigured
        enabled = config.isSyncEnabled
        connectionID = config.connectionID
        scope = config.activeScope
        state = config.lastSyncState
        needsReset = config.needsCloudResetConfirmation
        lastSyncedAt = config.lastSyncedAt
    }

    var observationID: String? { configured ? connectionID + ":" + (scope ?? "") : nil }

    func statusKey(running: Bool, summary: SyncQueueSummary?, failed: Bool = false, retrying: Bool = false) -> String {
        if running { return "正在同步" }
        if state == "authentication" { return "需要重新登录" }
        if state == "incompatible" || needsReset { return "同步已暂停" }
        if let summary, summary.conflicts > 0 { return "待处理冲突" }
        if !enabled { return "同步已关闭" }
        if failed { return "同步状态暂不可用" }
        if retrying || state == "offline" || (state == "waiting" && lastSyncedAt != nil) { return "等待重试" }
        if summary?.isCaughtUp == true, lastSyncedAt != nil, state == "synced" { return "已同步" }
        return "等待同步"
    }
}

/// 配置变化与数据库队列分别观察，避免上次成功状态掩盖刚保存的新修改。
struct HomeSyncStatusView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let configuration: HomeSyncConfiguration
    let summary: SyncQueueSummary?
    let failed: Bool
    @State private var showingDetails = false

    private var progress: SyncProgressStore { container.syncProgress }
    private var presentation: HomeSyncPresentation {
        HomeSyncPresentation(configuration: configuration, summary: summary, failed: failed,
            running: progress.isRunning, retrying: progress.phase == .failed)
    }
    private var status: String { text(presentation.statusKey) }
    private func text(_ key: String) -> String { AppLocalization.string(key, language: container.appPreferences.language) }

    var body: some View {
        Group {
            if configuration.configured {
                Button { showingDetails = true } label: {
                    if progress.isRunning && !reduceMotion { ProgressView().controlSize(.small) }
                    else {
                        Label(text("同步状态"), systemImage: progress.isRunning ? "arrow.triangle.2.circlepath" : presentation.symbol)
                            .labelStyle(.iconOnly)
                    }
                }
                .tint(presentation.needsAttention ? AppPalette.amber : configuration.enabled ? AppPalette.accent : AppPalette.secondaryInk)
                .accessibilityLabel(text("同步状态"))
                .accessibilityValue(status)
                .accessibilityIdentifier("home_sync_status")
                .appSheet(isPresented: $showingDetails) {
                    HomeSyncDetailsView(presentation: presentation) { showingDetails = false }
                }
            }
        }
    }
}

struct HomeSyncDetailsView: View {
    @Environment(AppContainer.self) private var container
    let presentation: HomeSyncPresentation
    let onClose: () -> Void
    private var configuration: HomeSyncConfiguration { presentation.configuration }
    private var summary: SyncQueueSummary? { presentation.summary }
    private var progress: SyncProgressStore { container.syncProgress }
    private func text(_ key: String) -> String { AppLocalization.string(key, language: container.appPreferences.language) }

    var body: some View {
        let serverStatus = container.syncServerStatus.status
        let conflicts = summary?.conflicts ?? 0
        let localUnsynced = (summary?.pending ?? 0) > 0 || (summary?.media ?? 0) > 0 ||
            (summary?.waiting ?? 0) > 0 || (summary?.notifications ?? 0) > 0
        let serverUnsynced = (serverStatus?.pendingRecords ?? 0) > 0
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: AppDesign.metadataGroupSpacing) {
                        Label(text(presentation.statusKey), systemImage: presentation.symbol)
                            .foregroundStyle(presentation.needsAttention ? AppPalette.amber : AppPalette.ink)
                        if progress.isRunning {
                            if let fraction = progress.fraction { ProgressView(value: fraction) }
                            Text(progress.headline).font(AppDesign.rowSubtitleFont)
                        }
                        Text(text(configuration.enabled ? "可以继续记录和编辑，新修改会加入同步队列。" : "同步已关闭，本机资料可继续使用。"))
                            .font(AppDesign.rowSubtitleFont).foregroundStyle(AppPalette.secondaryInk)
                    }
                    .padding(.vertical, AppDesign.metadataItemSpacing)
                }
                Section {
                    if localUnsynced || serverUnsynced {
                        if let summary {
                            LabeledContent(text("本机待上传"), value: summary.pending.formatted())
                            if summary.media > 0 { LabeledContent(text("待同步附件"), value: summary.media.formatted()) }
                            if summary.waiting > 0 { LabeledContent(text("等待关联数据"), value: summary.waiting.formatted()) }
                        }
                        if let serverStatus {
                            LabeledContent(text("服务端待拉取"), value: serverStatus.pendingRecords.formatted())
                        }
                    } else if let summary, summary.isCaughtUp, conflicts == 0,
                              configuration.enabled, (serverStatus?.pendingRecords ?? 0) == 0 {
                        LabeledContent(text("同步状态"), value: text("已是最新"))
                        LabeledContent(text("最近更新"), value: lastChangeText(serverStatus?.lastChange))
                    }
                    if let date = configuration.lastSyncedAt {
                        LabeledContent(text("上次同步"), value: date.formatted(date: .abbreviated, time: .shortened))
                    } else { LabeledContent(text("上次同步"), value: text("尚未同步")) }
                }
                if presentation.needsAttention || configuration.state == "waiting" && configuration.lastSyncedAt != nil {
                    Section { Text(text(presentation.problemKey)).font(AppDesign.rowSubtitleFont).foregroundStyle(AppPalette.secondaryInk) }
                }
                Section {
                    if (summary?.conflicts ?? 0) > 0 {
                        NavigationLink { SyncConflictsView() } label: {
                            LabeledContent(text("处理同步冲突"), value: (summary?.conflicts ?? 0).formatted())
                        }
                        .accessibilityIdentifier("home_sync_conflicts")
                    }
                    Button(text("立即同步")) { Task { await container.syncEngine.enqueueScan() } }
                        .disabled(!configuration.enabled || progress.isRunning)
                        .accessibilityIdentifier("home_sync_now")
                    NavigationLink(text("账号与云同步")) { CloudAccountSecurityView() }
                        .accessibilityIdentifier("home_sync_account")
                }
            }
            .appGroupedListStyle()
            .navigationTitle(text("同步详情"))
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(text("完成")) { onClose() } } }
        }
        .presentationDetents([.medium, .large])
        .task { await container.syncEngine.refreshServerStatus() }
    }

    private func lastChangeText(_ change: SyncServerLastChange?) -> String {
        guard let change else { return text("暂无更新记录") }
        let currentID = container.cloudSyncConfig.deviceID ?? ""
        let device: String
        if !change.deviceID.isEmpty, change.deviceID == currentID { device = text("本机") }
        else if !change.deviceName.isEmpty { device = change.deviceName }
        else { device = text("其他设备") }
        guard change.acceptedAtMs > 0 else { return device }
        let date = Date(timeIntervalSince1970: Double(change.acceptedAtMs) / 1000)
        return device + " · " + date.formatted(date: .abbreviated, time: .shortened)
    }
}

struct HomeSyncPresentation {
    let configuration: HomeSyncConfiguration
    let summary: SyncQueueSummary?
    let failed: Bool
    let running: Bool
    let retrying: Bool

    var statusKey: String { configuration.statusKey(running: running, summary: summary, failed: failed, retrying: retrying) }
    var needsAttention: Bool {
        failed || retrying || (summary?.conflicts ?? 0) > 0 || configuration.needsReset ||
        ["authentication", "incompatible", "offline"].contains(configuration.state)
    }
    var symbol: String {
        switch statusKey {
        case "正在同步": return "arrow.triangle.2.circlepath"
        case "已同步": return "checkmark.icloud"
        case "同步已关闭": return "icloud.slash"
        case "同步已暂停": return "pause.circle"
        case "需要重新登录": return "lock.icloud"
        case "待处理冲突", "同步状态暂不可用": return "exclamationmark.icloud"
        case "等待重试": return "clock.arrow.circlepath"
        default: return "icloud.and.arrow.up"
        }
    }

    var problemKey: String {
        if failed { return "暂时无法读取同步状态，请稍后重试。" }
        if configuration.state == "authentication" { return "请前往账号与云同步重新登录，本机资料已保留。" }
        if configuration.state == "incompatible" { return "客户端与服务器不兼容，同步已暂停。本机资料已保留，请更新后重新开启同步。" }
        if configuration.needsReset { return "云端备份已清空或重建，已暂停同步。重新启用会将本机数据上传至云端。" }
        if (summary?.conflicts ?? 0) > 0 { return "有记录需要确认保留的内容，其他记录可继续同步。" }
        return "同步尚未完成，本机资料已保留，稍后会自动重试。"
    }
}
