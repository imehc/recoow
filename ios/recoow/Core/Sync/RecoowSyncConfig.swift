import Foundation
import CryptoKit

/// 云同步配置。设备令牌存入 Keychain，连接与同步状态存入 UserDefaults。
nonisolated final class RecoowSyncConfig: @unchecked Sendable {
    private static let credentialsLock = NSRecursiveLock()
    private let defaults: UserDefaults
    private let keyPrefix = "recoow.sync."
    private var keychainAccountKey: String { keyPrefix + "deviceTokenKeychainAccount" }
    private var legacyTokenKey: String { keyPrefix + "deviceToken" }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// 本轮参与双向同步的表（上传 + 回拉都能本地正确回写）。
    nonisolated static var enabledUploadTables: Set<String> { SyncEntityCatalog.tables }

    var connectionID: String {
        if let accountID, let owner = defaults.string(forKey: keyPrefix + "datasetConnectionID"),
           backupAccountScope == Self.backupScope(endpoint: baseURL, accountID: accountID) { return owner }
        return Self.connectionID(endpoint: baseURL, accountID: accountID ?? "")
    }

    private static func connectionID(endpoint: String, accountID: String) -> String {
        let address = endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var components = URLComponents(string: address)
        let scheme = components?.scheme?.lowercased()
        let host = components?.host?.lowercased()
        components?.scheme = scheme
        components?.host = host
        let value = (components?.string ?? address) + "\n" + accountID
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    var datasetConnectionID: String? {
        if let saved = defaults.string(forKey: keyPrefix + "datasetConnectionID") { return saved }
        guard isConfigured else { return nil }
        let owner = connectionID
        defaults.set(owner, forKey: keyPrefix + "datasetConnectionID")
        return owner
    }

    var backupAccountScope: String? {
        if let saved = defaults.string(forKey: keyPrefix + "backupAccountScope") {
            // 只有当已存的连接能确认服务器与账户时，才归一化早期的本地实现。
            let originalAccount = saved.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
            if let normalized = try? CloudAccountValidation.endpoint(baseURL),
               defaults.string(forKey: keyPrefix + "datasetConnectionID") == Self.connectionID(endpoint: baseURL, accountID: originalAccount) {
                let legacy = SHA256.hash(data: Data(normalized.utf8)).map { String(format: "%02x", $0) }.joined() + ":" + originalAccount
                if saved == legacy {
                    let canonical = Self.backupScope(endpoint: baseURL, accountID: originalAccount)
                    defaults.set(canonical, forKey: keyPrefix + "backupAccountScope")
                    return canonical
                }
            }
            return saved
        }
        guard isConfigured, let accountID else { return nil }
        let scope = Self.backupScope(endpoint: baseURL, accountID: accountID)
        defaults.set(scope, forKey: keyPrefix + "backupAccountScope")
        return scope
    }

    var hasDatasetOwner: Bool { datasetConnectionID != nil || backupAccountScope != nil }

    static func backupScope(endpoint: String, accountID: String) -> String {
        let normalized = (try? CloudAccountValidation.endpoint(endpoint)) ?? endpoint
        var url = URLComponents(string: normalized)
        if url?.scheme == "https" && url?.port == 443 || url?.scheme == "http" && url?.port == 80 { url?.port = nil }
        let canonical = (url?.string ?? normalized).trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/"
        let server = SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
        return server + ":" + accountID
    }

    static func validBackupScope(_ scope: String) -> Bool {
        scope.range(of: "^[a-f0-9]{64}:[A-Za-z0-9._-]{1,128}$", options: .regularExpression) != nil
    }

    func bindDataset(endpoint: String, accountID: String) throws {
        try Self.credentialsLock.withLock {
            saveDatasetBinding(try validatedDatasetBinding(endpoint: endpoint, accountID: accountID))
        }
    }

    private func validatedDatasetBinding(endpoint: String, accountID: String) throws -> (connection: String, backup: String) {
        let target = Self.connectionID(endpoint: endpoint, accountID: accountID)
        let targetBackup = Self.backupScope(endpoint: endpoint, accountID: accountID)
        let previous = datasetConnectionID
        if let previous, previous != target, backupAccountScope != targetBackup { throw CloudAccountMismatch() }
        if let owner = backupAccountScope, owner != targetBackup { throw CloudAccountMismatch() }
        return (previous ?? target, targetBackup)
    }

    private func saveDatasetBinding(_ binding: (connection: String, backup: String)) {
        defaults.set(binding.connection, forKey: keyPrefix + "datasetConnectionID")
        defaults.set(binding.backup, forKey: keyPrefix + "backupAccountScope")
    }

    func adoptBackupAccountScope(_ scope: String) throws {
        guard Self.validBackupScope(scope) else { throw AppDataTransferError.missingMetadata }
        if let owner = backupAccountScope, owner != scope { throw CloudAccountMismatch() }
        defaults.set(scope, forKey: keyPrefix + "backupAccountScope")
    }

    func discardUnconfirmedDatasetBinding() {
        guard syncCursor == 0, lastSyncedAt == nil, !isSyncEnabled else { return }
        defaults.removeObject(forKey: keyPrefix + "datasetConnectionID")
        defaults.removeObject(forKey: keyPrefix + "backupAccountScope")
    }

    func retainDatasetBinding() { _ = datasetConnectionID; _ = backupAccountScope }

    /// 设备凭据可以替换，数据集归属及其同步检查点不行。
    func installDeviceCredentials(endpoint: String, accountID: String, deviceID: String, token: String, enableSync: Bool) throws {
        try Self.credentialsLock.withLock {
            guard !token.isEmpty else { throw CloudAPIError.invalidResponse("missing device token") }
            let binding = try validatedDatasetBinding(endpoint: endpoint, accountID: accountID)
            try saveDeviceToken(token)
            isSyncEnabled = false
            saveDatasetBinding(binding)
            baseURL = endpoint
            self.accountID = accountID
            self.deviceID = deviceID
            lastSyncState = "waiting"
            isSyncEnabled = enableSync && !needsCloudResetConfirmation
        }
    }

    func disconnect() throws {
        try Self.credentialsLock.withLock {
            retainDatasetBinding()
            try removeDeviceToken()
            isSyncEnabled = false
            accountID = nil
            deviceID = nil
        }
    }

    func abandonUnconfirmedDevice() throws {
        try Self.credentialsLock.withLock {
            try disconnect()
            discardUnconfirmedDatasetBinding()
        }
    }

    func invalidateDeviceToken(endpoint: String, token: String) throws {
        try Self.credentialsLock.withLock {
            guard baseURL == endpoint, deviceToken == token else { return }
            retainDatasetBinding()
            lastSyncState = "authentication"
            lastSyncMessage = AppLocalization.string("设备凭据已失效，请重新登录。本机资料已保留。")
            isSyncEnabled = false
            try removeDeviceToken()
        }
    }

    var needsCloudResetConfirmation: Bool {
        get { defaults.bool(forKey: keyPrefix + "resetConfirmation." + connectionID) }
        set { defaults.set(newValue, forKey: keyPrefix + "resetConfirmation." + connectionID) }
    }

    var lastSyncState: String {
        get { defaults.string(forKey: keyPrefix + "status." + connectionID) ?? "waiting" }
        set { defaults.set(newValue, forKey: keyPrefix + "status." + connectionID) }
    }

    func confirmCloudReset() {
        activeScope = nil
        syncCursor = 0
        needsCloudResetConfirmation = false
        isSyncEnabled = true
    }

    var activeScope: String? {
        get { defaults.string(forKey: keyPrefix + "scope." + connectionID) }
        set { setOptional(newValue, key: keyPrefix + "scope." + connectionID) }
    }

    var isSyncEnabled: Bool {
        get { defaults.bool(forKey: keyPrefix + "fullSyncEnabled." + connectionID) }
        set { defaults.set(newValue, forKey: keyPrefix + "fullSyncEnabled." + connectionID) }
    }

    var baseURL: String {
        get { defaults.string(forKey: keyPrefix + "baseURL") ?? "" }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: keyPrefix + "baseURL") }
    }

    var deviceToken: String? { Self.credentialsLock.withLock { try? readDeviceToken() } }

    var deviceConnection: (endpoint: String, token: String?) {
        Self.credentialsLock.withLock { (baseURL, try? readDeviceToken()) }
    }

    private func readDeviceToken() throws -> String? {
        if let account = defaults.string(forKey: keychainAccountKey),
           let token = try SyncDeviceTokenKeychain.read(account: account) {
            if defaults.object(forKey: legacyTokenKey) != nil { defaults.removeObject(forKey: legacyTokenKey) }
            return token
        }
        guard let legacy = defaults.string(forKey: legacyTokenKey), !legacy.isEmpty else { return nil }
        // 钥匙串在首次解锁前可能不可用。写入成功后才删除旧值，下次读取可继续迁移。
        try saveDeviceToken(legacy)
        return legacy
    }

    private func saveDeviceToken(_ token: String) throws {
        let account = defaults.string(forKey: keychainAccountKey) ?? UUID().uuidString
        try SyncDeviceTokenKeychain.write(token, account: account)
        defaults.set(account, forKey: keychainAccountKey)
        defaults.removeObject(forKey: legacyTokenKey)
    }

    private func removeDeviceToken() throws {
        if let account = defaults.string(forKey: keychainAccountKey) {
            try SyncDeviceTokenKeychain.remove(account: account)
            defaults.removeObject(forKey: keychainAccountKey)
        }
        defaults.removeObject(forKey: legacyTokenKey)
    }

    var accountID: String? {
        get { defaults.string(forKey: keyPrefix + "accountID") }
        set { setOptional(newValue, key: keyPrefix + "accountID") }
    }

    /// 服务端为本设备签发的 device_id（用于识别当前设备是否为主设备）。
    var deviceID: String? {
        get { defaults.string(forKey: keyPrefix + "deviceID") }
        set { setOptional(newValue, key: keyPrefix + "deviceID") }
    }

    var syncCursor: Int64 {
        get { defaults.object(forKey: keyPrefix + "cursor") as? Int64 ?? 0 }
        set { defaults.set(newValue, forKey: keyPrefix + "cursor") }
    }

    var isConfigured: Bool {
        guard let accountID, !accountID.isEmpty, let token = deviceToken, token.isEmpty == false,
              baseURL.isEmpty == false else {
            return false
        }
        return true
    }

    /// 最近一次手动同步的结果文案（也用于在设置页展示）。
    var lastSyncMessage: String {
        get { defaults.string(forKey: keyPrefix + "lastMessage") ?? "" }
        set { defaults.set(newValue, forKey: keyPrefix + "lastMessage") }
    }

    var lastSyncedAt: Date? {
        get { defaults.object(forKey: keyPrefix + "lastSyncedAt") as? Date }
        set {
            if let newValue {
                defaults.set(newValue, forKey: keyPrefix + "lastSyncedAt")
            } else {
                defaults.removeObject(forKey: keyPrefix + "lastSyncedAt")
            }
        }
    }

    /// 仅随全部本机数据重置使用；断开连接须保留数据归属。
    func reset() throws {
        try Self.credentialsLock.withLock {
            try removeDeviceToken()
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(keyPrefix) {
                defaults.removeObject(forKey: key)
            }
        }
    }

    private func setOptional(_ value: String?, key: String) {
        if let value, value.isEmpty == false {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
