import Foundation

nonisolated struct CloudSyncLastChange: Decodable, Sendable {
    let deviceID: String
    let deviceName: String
    let client: String
    let acceptedAtMs: Int64

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case deviceName = "device_name"
        case client
        case acceptedAtMs = "accepted_at_ms"
    }
}

nonisolated struct CloudSyncStatus: Decodable, Sendable {
    let generation: String
    let head: Int64
    let cursor: Int64
    let pendingRecords: Int
    let lastChange: CloudSyncLastChange?

    enum CodingKeys: String, CodingKey {
        case generation, head, cursor
        case pendingRecords = "pending_records"
        case lastChange = "last_change"
    }
}

extension RecoowAPIClient {
    func syncStatus(generation: String, cursor: Int64) async throws -> CloudSyncStatus {
        let data = try await send(path: "/api/sync/status", method: "GET", body: nil, auth: true,
                                  query: [URLQueryItem(name: "generation", value: generation),
                                          URLQueryItem(name: "cursor", value: "\(cursor)")])
        return try JSONDecoder().decode(CloudSyncStatus.self, from: data)
    }
}

nonisolated struct CloudDataset: Decodable, Sendable {
    let generation: String
    let head: Int64
    let minCursor: Int64
}

nonisolated struct CloudCapabilities: Decodable, Sendable {
    let protocolVersion: Int
    let accountId: String
    let dataset: CloudDataset
    let contracts: [String: Int]
    let features: [String]

    func validate(accountID: String) throws {
        guard accountId == accountID, !dataset.generation.isEmpty,
              dataset.head >= dataset.minCursor, dataset.minCursor >= 0 else {
            throw CloudAPIError.syncRejected(AppLocalization.string("服务端协议或账号不匹配，请先升级后端"))
        }
        guard protocolVersion == 2 else {
            throw CloudAPIError.incompatible(AppLocalization.string("同步协议不兼容，请更新客户端或后端"))
        }
        for (table, version) in SyncEntityCatalog.contracts {
            guard contracts[table] == version else {
                throw CloudAPIError.incompatible(AppLocalization.format("%@ 数据契约不匹配，请更新客户端或后端", table))
            }
        }
        guard Set(contracts.keys) == SyncEntityCatalog.tables,
              Set(["revision", "receipts", "bootstrap", "media", "unknown_fields", "projections"]).isSubset(of: Set(features)) else {
            throw CloudAPIError.incompatible(AppLocalization.string("全量实体或协议能力不匹配，已停止同步以保护数据"))
        }
    }
}

extension RecoowAPIClient {
    func clearDataset(generation: String) async throws -> CloudDataset {
        let data = try await send(path: "/api/sync/dataset", method: "DELETE", body: nil, auth: true,
                                  query: [URLQueryItem(name: "generation", value: generation)])
        return try JSONDecoder().decode(CloudDataset.self, from: data)
    }

    func capabilities() async throws -> CloudCapabilities {
        let data = try await send(path: "/api/sync/capabilities", method: "GET", body: nil, auth: true)
        return try JSONDecoder().decode(CloudCapabilities.self, from: data)
    }

    func fetchSyncPage(target: SyncTarget) async throws -> Data {
        var query = [URLQueryItem(name: "generation", value: target.generation), URLQueryItem(name: "limit", value: "500")]
        if target.bootstrapComplete {
            query.append(URLQueryItem(name: "cursor", value: "\(target.receivedCursor)"))
        } else {
            query.append(URLQueryItem(name: "watermark", value: "\(target.bootstrapWatermark)"))
            query.append(URLQueryItem(name: "after", value: "\(target.bootstrapAfter)"))
        }
        return try await send(path: target.bootstrapComplete ? "/api/sync/changes" : "/api/sync/snapshots",
                              method: "GET", body: nil, auth: true, query: query)
    }

    func uploadMedia(_ data: Data, reference: SyncMediaReference) async throws {
        let response = try await send(path: "/api/media/objects/\(reference.key)", method: "PUT", body: data, auth: true,
                                      query: [URLQueryItem(name: "checksum", value: reference.checksum)], contentType: reference.contentType)
        guard let object = try JSONSerialization.jsonObject(with: response) as? [String: Any],
              object["checksum"] as? String == reference.checksum,
              object["size"] as? Int64 == reference.size else {
            throw CloudAPIError.invalidResponse(AppLocalization.string("媒体上传确认不匹配"))
        }
    }

    func mediaExists(reference: SyncMediaReference) async throws -> Bool {
        do {
            _ = try await send(path: "/api/media/objects/\(reference.key)", method: "HEAD", body: nil, auth: true,
                               validateResponse: { response in
                guard response.value(forHTTPHeaderField: "ETag") == "\"\(reference.checksum)\"",
                      response.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init) == reference.size else {
                    throw CloudAPIError.invalidResponse(AppLocalization.string("云端媒体身份不一致"))
                }
            })
            return true
        } catch CloudAPIError.badStatus(404, _) {
            return false
        }
    }

    func downloadMedia(reference: SyncMediaReference) async throws -> Data {
        try await send(path: "/api/media/objects/\(reference.key)", method: "GET", body: nil, auth: true)
    }
}
