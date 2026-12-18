import CryptoKit
import Foundation

struct SavedSession: Codable, Equatable {
    let token: String
    let deadline: Date
}

enum SessionRead: Equatable {
    case found(SavedSession), missing, unavailable
}

protocol SessionStoring {
    func load(host: String) -> SessionRead
    func save(_ session: SavedSession, host: String) throws
    func delete(host: String) -> Bool
}

/// The refresh token and fixed deadline are sealed together. The enclave representation
/// is a device-wrapped key, independent of the app's code signature or Keychain ACL.
struct LocalSessionStore: SessionStoring {
    private struct Record: Codable {
        let wrappedKey: Data
        let peer: Data
        let ciphertext: Data
    }

    private let directory: URL
    init(root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) {
        directory = root.appendingPathComponent("studio.reactive.presenter.sessions", isDirectory: true)
    }

    private func file(_ host: String) -> URL {
        directory.appendingPathComponent(sha256Hex(host))
    }

    private func key(_ device: SecureEnclave.P256.KeyAgreement.PrivateKey,
                     _ peer: P256.KeyAgreement.PublicKey, host: String) throws -> SymmetricKey {
        let secret = try device.sharedSecretFromKeyAgreement(with: peer)
        return secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(host.utf8),
                                             sharedInfo: Data("remarp-session-v1".utf8), outputByteCount: 32)
    }

    func load(host: String) -> SessionRead {
        do {
            let data = try Data(contentsOf: file(host))
            let record = try JSONDecoder().decode(Record.self, from: data)
            let device = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: record.wrappedKey)
            let peer = try P256.KeyAgreement.PublicKey(x963Representation: record.peer)
            let box = try AES.GCM.SealedBox(combined: record.ciphertext)
            let plain = try AES.GCM.open(box, using: key(device, peer, host: host))
            let session = try JSONDecoder().decode(SavedSession.self, from: plain)
            guard !session.token.isEmpty else { return .unavailable }
            return .found(session)
        } catch CocoaError.fileReadNoSuchFile {
            return .missing
        } catch {
            return .unavailable
        }
    }

    func save(_ session: SavedSession, host: String) throws {
        guard SecureEnclave.isAvailable else { throw CocoaError(.featureUnsupported) }
        let device = try SecureEnclave.P256.KeyAgreement.PrivateKey()
        let peer = P256.KeyAgreement.PrivateKey().publicKey
        let box = try AES.GCM.seal(JSONEncoder().encode(session), using: key(device, peer, host: host))
        guard let ciphertext = box.combined else { throw CocoaError(.fileWriteUnknown) }
        let record = Record(wrappedKey: device.dataRepresentation, peer: peer.x963Representation,
                            ciphertext: ciphertext)
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try JSONEncoder().encode(record).write(to: file(host), options: .atomic)
    }

    func delete(host: String) -> Bool {
        do {
            try FileManager.default.removeItem(at: file(host))
            return true
        } catch CocoaError.fileNoSuchFile {
            return true
        } catch {
            return false
        }
    }
}
