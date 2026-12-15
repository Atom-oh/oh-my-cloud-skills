import CryptoKit
import Foundation

/// The pure half of the internet relay (Relay v1): encodings, the end-to-end box, the receive
/// checks and the size rules. No sockets here, so every rule has a direct test.
///
/// The relay only forwards `{op:"data",device,seq,box}`; it never holds a key. A box is
/// `nonce(12) || AES-256-GCM ciphertext || tag(16)`, sealed with the device's key, which only
/// the QR code fragment carries. The AAD binds every box to its session, device, direction and
/// sequence number, so the relay cannot read, forge, reorder or move one.
enum RelayProtocol {
    static let stateLimit = 22_000
    static let chunkChars = 16_000
    static let maxChunks = 8
    /// 8 chunks of 16000 base64url characters carry 96000 bytes.
    static let thumbnailLimit = 96_000
    static let maxDevices = 4
    static let inviteLife: TimeInterval = 120
    /// The largest box accepted from the relay: a command is tiny, 64 KB is plenty.
    static let boxLimit = 65_536

    enum Direction: String { case phoneToMac = "p2m", macToPhone = "m2p" }

    // MARK: Encodings

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Unpadded base64url only: padding, `+`, `/` or whitespace are rejected.
    static func data(base64url text: String) -> Data? {
        guard !text.isEmpty, text.utf8.allSatisfy({ isBase64url($0) }), text.count % 4 != 1 else { return nil }
        var plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        plain += String(repeating: "=", count: (4 - plain.count % 4) % 4)
        return Data(base64Encoded: plain)
    }

    private static func isBase64url(_ c: UInt8) -> Bool {
        (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 45 || c == 95
    }

    static func random(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            return Data((0..<count).map { _ in UInt8.random(in: 0...255) })
        }
        return Data(bytes)
    }

    /// A field the relay or the QR code carries: unpadded base64url of `bytes` bytes.
    static func isID(_ text: String?, bytes: Int) -> Bool {
        guard let text = text, let data = data(base64url: text) else { return false }
        return data.count == bytes && base64url(data) == text
    }

    /// The relay keeps only this, so a stolen relay database cannot pair a phone.
    static func inviteHash(_ invite: String) -> String {
        base64url(Data(SHA256.hash(data: Data(invite.utf8))))
    }

    // MARK: The box

    static func aad(sid: String, device: String, direction: Direction, seq: UInt64) -> Data {
        Data("remarp1|\(sid)|\(device)|\(direction.rawValue)|\(seq)".utf8)
    }

    /// `nonce` is for the test vector only; real boxes use a fresh random nonce.
    static func seal(_ plaintext: Data, key: SymmetricKey, aad: Data, nonce: Data? = nil) -> String? {
        guard let nonce = try? AES.GCM.Nonce(data: nonce ?? random(12)),
              let box = try? AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad),
              let combined = box.combined else { return nil }
        return base64url(combined)
    }

    /// nil when the box is malformed or was not sealed with this key and AAD.
    static func open(_ box: String, key: SymmetricKey, aad: Data) -> Data? {
        guard box.utf8.count <= boxLimit, let data = data(base64url: box), data.count >= 12 + 16,
              let sealed = try? AES.GCM.SealedBox(combined: data) else { return nil }
        return try? AES.GCM.open(sealed, using: key, authenticating: aad)
    }

    // MARK: Envelopes

    static func json(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    static func object(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// A positive integer from JSON, never a fraction, a string or a Bool.
    static func sequence(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double >= 1, double <= 9_007_199_254_740_991, double == double.rounded() else { return nil }
        return number.uint64Value
    }

    // MARK: What the Mac sends

    /// The state card as plaintext under the limit: notes are shortened, nothing else is.
    static func stateText(_ state: RemoteState, limit: Int = stateLimit) -> String {
        var text = state.message()
        guard text.utf8.count > limit else { return text }
        var trimmed = state
        let notes = Array(state.notes)
        var low = 0, high = notes.count
        // The longest prefix of the notes that fits.
        while low < high {
            let mid = (low + high + 1) / 2
            trimmed.notes = String(notes[0..<mid]) + "…"
            if trimmed.message().utf8.count <= limit { low = mid } else { high = mid - 1 }
        }
        trimmed.notes = low == 0 ? "" : String(notes[0..<low]) + "…"
        text = trimmed.message()
        if text.utf8.count > limit {
            trimmed.title = String(trimmed.title.prefix(200)); trimmed.nextTitle = String(trimmed.nextTitle.prefix(200))
            trimmed.deck = String(trimmed.deck.prefix(200)); trimmed.cue = String(trimmed.cue.prefix(200))
            text = trimmed.message()
        }
        return text
    }

    /// The next-slide picture as separate messages, sent after the state that names it.
    /// nil when the JPEG does not fit in eight chunks.
    static func thumbnailParts(index: Int, jpeg: Data, id: String = base64url(random(16))) -> [String]? {
        guard !jpeg.isEmpty, jpeg.count <= thumbnailLimit else { return nil }
        let text = Array(base64url(jpeg))
        let total = (text.count + chunkChars - 1) / chunkChars
        guard total <= maxChunks else { return nil }
        return (0..<total).map { part in
            let slice = String(text[(part * chunkChars)..<min(text.count, (part + 1) * chunkChars)])
            return json(["type": "thumb", "index": index, "id": id, "part": part, "total": total, "data": slice])
        }
    }

    // MARK: What the Mac receives

    /// One phone's receive state: the last sequence number accepted and recent command ids.
    struct Inbox {
        private(set) var last: UInt64 = 0
        private var seen: [String] = []
        private var seenSet: Set<String> = []
        static let remembered = 512

        enum Verdict: Equatable { case accept(Data), drop(Reason) }
        enum Reason: String, CaseIterable { case seq, box, json, duplicate }

        /// Accepts a box only once its seq is past the last one and it opens with the AAD for
        /// that seq. A failed box does not move the counter, so a forged box cannot burn seqs.
        mutating func open(seq: UInt64, box: String, key: SymmetricKey, sid: String, device: String) -> Verdict {
            guard seq > last else { return .drop(.seq) }
            guard let plain = RelayProtocol.open(box, key: key, aad: aad(sid: sid, device: device, direction: .phoneToMac, seq: seq))
            else { return .drop(.box) }
            last = seq
            return .accept(plain)
        }

        /// A command id runs once, whatever seq carried it: a resend is acknowledged by being ignored.
        mutating func firstTime(_ id: String) -> Bool {
            guard seenSet.insert(id).inserted else { return false }
            seen.append(id)
            if seen.count > Self.remembered { seenSet.remove(seen.removeFirst()) }
            return true
        }
    }

    enum Message: Equatable {
        case hello(agent: String)
        case command(RemoteProtocol.Command, id: String)
    }

    /// A decrypted phone message. A command's inner seq must equal its envelope's.
    static func message(_ plain: Data, seq: UInt64) -> Message? {
        guard let object = (try? JSONSerialization.jsonObject(with: plain)) as? [String: Any] else { return nil }
        switch object["type"] as? String {
        case "hello":
            return .hello(agent: String((object["agent"] as? String ?? "").prefix(200)))
        case "command":
            guard let name = object["command"] as? String, let command = RemoteProtocol.Command(rawValue: name),
                  let id = object["id"] as? String, isID(id, bytes: 16), sequence(object["seq"]) == seq else { return nil }
            return .command(command, id: id)
        default:
            return nil
        }
    }

    // MARK: Session

    struct Session: Equatable {
        let sid: String
        let hostToken: String
        let wsURL: URL
        let phoneURL: URL
        let expiresAt: Date
    }

    /// The `201` body of `POST /api/v1/remote/sessions`, checked before any of it is used: a
    /// secure socket, an https phone page, and ids that cannot break out of the QR fragment.
    static func session(_ body: Data) -> Session? {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let sid = object["sid"] as? String, sid.range(of: #"\A[A-Za-z0-9_-]{16,128}\z"#, options: .regularExpression) != nil,
              let token = object["hostToken"] as? String, !token.isEmpty, token.utf8.count <= 4096,
              let ws = (object["wsUrl"] as? String).flatMap(URL.init(string:)), secureSocket(ws),
              let phone = (object["phoneUrl"] as? String).flatMap(URL.init(string:)), phone.scheme == "https",
              phone.host?.isEmpty == false, phone.fragment == nil, phone.user == nil,
              let expires = (object["expiresAt"] as? NSNumber)?.doubleValue else { return nil }
        return Session(sid: sid, hostToken: token, wsURL: ws, phoneURL: phone, expiresAt: Date(timeIntervalSince1970: expires))
    }

    /// wss, or ws to this Mac's loopback only (the isolated mock relay in checks).
    static func secureSocket(_ url: URL) -> Bool {
        if url.scheme == "wss", url.host?.isEmpty == false { return true }
        return url.scheme == "ws" && ["127.0.0.1", "::1", "localhost"].contains(url.host ?? "")
    }

    /// The platform API: https, or http to loopback only.
    static func secureAPI(_ url: URL) -> Bool {
        if url.scheme == "https", url.host?.isEmpty == false { return true }
        return url.scheme == "http" && ["127.0.0.1", "::1", "localhost"].contains(url.host ?? "")
    }

    /// The QR code: the relay's phone page with the pairing secrets in the fragment, which a
    /// browser never sends to any server.
    static func inviteURL(_ phone: URL, sid: String, device: String, invite: String, key: String) -> URL? {
        var text = phone.absoluteString
        if let hash = text.firstIndex(of: "#") { text = String(text[..<hash]) }
        return URL(string: text + "#sid=\(sid)&device=\(device)&invite=\(invite)&key=\(key)")
    }
}
