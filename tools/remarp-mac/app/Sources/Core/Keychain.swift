import Foundation
import Security

protocol KeychainStoring {
    func load(host: String) -> String?
    func save(_ refreshToken: String, host: String) throws
    func delete(host: String)
}

struct KeychainError: Error {
    let status: OSStatus
}

/// The refresh token is the only credential persisted; ID and access tokens stay in memory.
enum KeychainStore {
    static let service = "studio.reactive.presenter.platform"

    private struct Stored: Codable {
        let refreshToken: String
    }

    private static func identity(_ host: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: host]
    }

    static func load(host: String) -> String? {
        var query = identity(host)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
        return stored.refreshToken
    }

    static func save(_ refreshToken: String, host: String) throws {
        let data = try JSONEncoder().encode(Stored(refreshToken: refreshToken))
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(identity(host) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(identity(host).merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    static func delete(host: String) {
        SecItemDelete(identity(host) as CFDictionary)
    }
}

struct SystemKeychain: KeychainStoring {
    func load(host: String) -> String? { KeychainStore.load(host: host) }
    func save(_ refreshToken: String, host: String) throws { try KeychainStore.save(refreshToken, host: host) }
    func delete(host: String) { KeychainStore.delete(host: host) }
}
