import Foundation
import Security

/// What a Keychain read found. `unavailable` is never `missing`: the item is still there, but the
/// user denied access, the keychain is locked, or reading it needs a dialog that was not allowed.
enum KeychainRead: Equatable {
    case found(String)
    case missing
    case unavailable(OSStatus)
}

/// `interactive: false` never shows a Keychain dialog: an access that would need one fails instead.
protocol KeychainStoring {
    func load(host: String, interactive: Bool) -> KeychainRead
    func save(_ refreshToken: String, host: String, interactive: Bool) throws
    /// True when no item is left (deleted, or there was none).
    func delete(host: String, interactive: Bool) -> Bool
}

struct KeychainError: Error {
    let status: OSStatus
}

/// The refresh token is the only credential persisted; ID and access tokens stay in memory.
/// The item lives in the login (file-based) keychain, whose access list decides when macOS asks.
enum KeychainStore {
    static let service = "studio.reactive.presenter.platform"

    private struct Stored: Codable {
        let refreshToken: String
    }

    private static func identity(_ host: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: host]
    }

    /// Serializes every access, so a silent one never overlaps an interactive one.
    private static let lock = NSLock()

    /// The file-based keychain ignores kSecUseAuthenticationUI and kSecUseAuthenticationContext, so a
    /// silent access turns user interaction off around one synchronous call and then restores the
    /// previous, process-wide setting, on success and failure alike. Another Security call in the process
    /// during that one call would fail instead of asking; silent accesses are only the session's own.
    private static func withInteraction<T>(_ interactive: Bool, _ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        if interactive { return body() }
        var previous: DarwinBoolean = true
        _ = SecKeychainGetUserInteractionAllowed(&previous)
        _ = SecKeychainSetUserInteractionAllowed(false)
        defer { _ = SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        return body()
    }

    static func load(host: String, interactive: Bool) -> KeychainRead {
        var query = identity(host)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = withInteraction(interactive) { SecItemCopyMatching(query as CFDictionary, &result) }
        switch status {
        case errSecSuccess:
            // An unreadable payload cannot be refreshed; treat it as no session, as before.
            guard let data = result as? Data, let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return .missing }
            return .found(stored.refreshToken)
        case errSecItemNotFound:
            return .missing
        default:
            return .unavailable(status)
        }
    }

    static func save(_ refreshToken: String, host: String, interactive: Bool) throws {
        let data = try JSONEncoder().encode(Stored(refreshToken: refreshToken))
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = withInteraction(interactive) { () -> OSStatus in
            // Updating keeps the item and its access list; a new item is created only when there is none.
            let updated = SecItemUpdate(identity(host) as CFDictionary, attributes as CFDictionary)
            guard updated == errSecItemNotFound else { return updated }
            return SecItemAdd(identity(host).merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    static func delete(host: String, interactive: Bool) -> Bool {
        let status = withInteraction(interactive) { SecItemDelete(identity(host) as CFDictionary) }
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

struct SystemKeychain: KeychainStoring {
    func load(host: String, interactive: Bool) -> KeychainRead { KeychainStore.load(host: host, interactive: interactive) }
    func save(_ refreshToken: String, host: String, interactive: Bool) throws {
        try KeychainStore.save(refreshToken, host: host, interactive: interactive)
    }
    func delete(host: String, interactive: Bool) -> Bool { KeychainStore.delete(host: host, interactive: interactive) }
}
