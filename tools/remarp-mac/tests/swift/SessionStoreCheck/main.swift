import CryptoKit
import Foundation

func verifyStore() throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let store = LocalSessionStore(root: root)
    let host = "https://example.test"
    let session = SavedSession(token: UUID().uuidString, deadline: Date(timeIntervalSince1970: 2_000_000_000))
    precondition(store.load(host: host) == .missing)
    precondition(store.delete(host: host))
    guard SecureEnclave.isAvailable else {
        do {
            try store.save(session, host: host)
            fatalError("Session persisted without an enclave")
        } catch {
            precondition(store.load(host: host) == .missing)
            print("SessionStore PASS (no enclave, checked memory-only fallback)")
        }
        return
    }

    try store.save(session, host: host)
    let reopened = LocalSessionStore(root: root)
    precondition(reopened.load(host: host) == .found(session))
    let directory = root.appendingPathComponent("studio.reactive.presenter.sessions")
    let file = directory.appendingPathComponent(sha256Hex(host))
    let data = try Data(contentsOf: file)
    precondition(data.range(of: Data(session.token.utf8)) == nil)
    let other = "https://other.example.test"
    try data.write(to: directory.appendingPathComponent(sha256Hex(other)))
    precondition(reopened.load(host: other) == .unavailable)
    var record = try JSONDecoder().decode([String: Data].self, from: data)
    var ciphertext = record["ciphertext"]!
    ciphertext[0] ^= 1
    record["ciphertext"] = ciphertext
    try JSONEncoder().encode(record).write(to: file)
    precondition(reopened.load(host: host) == .unavailable)
    let manager = FileManager.default
    try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
    try reopened.save(session, host: host)
    let attributes = try manager.attributesOfItem(atPath: directory.path)
    precondition((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    precondition(store.load(host: host) == .found(session))
    precondition(store.delete(host: host))
    precondition(reopened.load(host: host) == .missing)
    print("SessionStore PASS (enclave round trip, host binding, tamper detection, deletion)")
}

try verifyStore()
