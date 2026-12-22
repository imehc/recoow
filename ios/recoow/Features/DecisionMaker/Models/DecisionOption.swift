import Foundation
import GRDB

/// 随机选择集合中的一个候选项。
nonisolated struct DecisionOption: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord, SyncableRecord, ConflictComparableRecord, MutableStandardImageReferenceProviding {
    static let databaseTableName = "decision_options"

    var id: String
    var createdAt: Int64
    var updatedAt: Int64
    var deletedAt: Int64?
    var syncStatus: SyncStatus
    var deviceID: String
    var serverVersion: Int64?

    var collectionID: String
    var title: String
    var detail: String?
    var customInfo: String?
    var imageData: Data?
    var imageAssetID: String?
    var weight: Int
    var isEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
        case syncStatus = "sync_status"
        case deviceID = "device_id"
        case serverVersion = "server_version"
        case collectionID = "collection_id"
        case title
        case detail
        case customInfo = "custom_info"
        case imageData = "image_data"
        case imageAssetID = "image_asset_id"
        case weight
        case isEnabled = "is_enabled"
    }

    static func makeNew(
        collectionID: String,
        title: String,
        detail: String?,
        customInfo: String?,
        imageData: Data?,
        imageAssetID: String? = nil,
        weight: Int,
        isEnabled: Bool,
        deviceID: String
    ) -> DecisionOption {
        let now = SyncableTimestamp.nowMilliseconds()
        return DecisionOption(
            id: UUID().uuidString,
            createdAt: now,
            updatedAt: now,
            deletedAt: nil,
            syncStatus: .pending,
            deviceID: deviceID,
            serverVersion: nil,
            collectionID: collectionID,
            title: title,
            detail: detail,
            customInfo: customInfo,
            imageData: imageData,
            imageAssetID: imageAssetID,
            weight: max(1, weight),
            isEnabled: isEnabled
        )
    }
}
