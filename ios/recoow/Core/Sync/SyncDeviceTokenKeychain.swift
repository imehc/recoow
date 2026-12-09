import Foundation
import Security

nonisolated enum SyncDeviceTokenKeychain {
    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { AppLocalization.string("无法访问本机设备凭据，请解锁设备后重试") }
    }

    static func read(account: String) throws -> String? {
        var query = item(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecItemNotFound:
            return nil
        case errSecSuccess:
            guard let data = result as? Data, let token = String(data: data, encoding: .utf8), !token.isEmpty else {
                throw Failure(status: errSecDecode)
            }
            return token
        default:
            throw Failure(status: status)
        }
    }

    static func write(_ token: String, account: String) throws {
        var query = item(account: account)
        let data = Data(token.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            query[kSecValueData as String] = data
            let added = SecItemAdd(query as CFDictionary, nil)
            guard added == errSecSuccess else { throw Failure(status: added) }
        } else if status != errSecSuccess {
            throw Failure(status: status)
        }
    }

    static func remove(account: String) throws {
        let status = SecItemDelete(item(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }

    private static func item(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "imehc.recoow.sync",
            kSecAttrAccount as String: account,
        ]
    }
}
