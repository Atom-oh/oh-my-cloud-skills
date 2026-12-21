// The internet relay (Relay v1) without any real server or account: the CryptoKit vector, the
// pure rules, and the Mac's RelayHost against a mock relay on 127.0.0.1 with fake phones that
// pair from the QR code. The phone page is the relay's (https://remote.example.test/ here, never
// fetched). Run by scripts/check.sh: relay-check [screenshot folder]
import AppKit
import CryptoKit
import Network

var failures = 0
var passed = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if ok { passed += 1 } else { failures += 1 }
}
typealias R = RelayProtocol

// MARK: Vector and pure rules

func vector() {
    let key = SymmetricKey(data: R.data(base64url: "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8")!)
    let aad = "remarp1|AAAAAAAAAAAAAAAAAAAAAA|AQEBAQEBAQEBAQEBAQEBAQ|p2m|1"
    let plaintext = Data(#"{"type":"command","command":"next"}"#.utf8)
    let expected = "AAECAwQFBgcICQoLPCCiYrWA4CGvIvjm3IgWCaH6pVefFjIdVgPHvz8HZcp1MtM_v-SH16-06B4pIYhOkwTI"
    check(R.aad(sid: "AAAAAAAAAAAAAAAAAAAAAA", device: "AQEBAQEBAQEBAQEBAQEBAQ", direction: .phoneToMac, seq: 1) == Data(aad.utf8),
          "vector: the AAD is remarp1|sid|device|direction|seq")
    let box = R.seal(plaintext, key: key, aad: Data(aad.utf8), nonce: Data(0..<12))
    check(box == expected, "vector: AES-256-GCM with nonce 0…11 gives the contract's box exactly")
    check(R.open(expected, key: key, aad: Data(aad.utf8)) == plaintext, "vector: the contract's box opens to its plaintext")
    check(R.open(expected, key: key, aad: Data(aad.replacingOccurrences(of: "p2m", with: "m2p").utf8)) == nil,
          "vector: the same box under the other direction's AAD is refused")
    var flipped = Array(R.data(base64url: expected)!); flipped[20] ^= 1
    check(R.open(R.base64url(Data(flipped)), key: key, aad: Data(aad.utf8)) == nil, "vector: a changed ciphertext byte is refused")
    let fresh = R.seal(plaintext, key: key, aad: Data(aad.utf8))!
    check(fresh != expected && R.open(fresh, key: key, aad: Data(aad.utf8)) == plaintext, "real boxes use a random nonce")
}

func pure() {
    check(R.base64url(Data([0xfb, 0xff])) == "-_8" && R.data(base64url: "-_8") == Data([0xfb, 0xff]), "base64url without padding")
    check(R.data(base64url: "-_8=") == nil && R.data(base64url: "+/8") == nil && R.data(base64url: "") == nil
          && R.data(base64url: "a b") == nil, "padding, +, / and spaces are refused")
    let id = R.base64url(R.random(16))
    check(id.count == 22 && R.isID(id, bytes: 16) && !R.isID(id, bytes: 32) && !R.isID(nil, bytes: 16), "ids are 16 random bytes")
    check(R.inviteHash("abc") == R.base64url(Data(SHA256.hash(data: Data("abc".utf8)))), "the invite hash is SHA-256 of its UTF-8")

    var state = RemoteState()
    state.notes = String(repeating: "발표 노트 ", count: 4000); state.title = "제목"
    let text = R.stateText(state)
    let decoded = R.object(text)
    check(text.utf8.count <= R.stateLimit && (decoded?["notes"] as? String)?.hasSuffix("…") == true
          && decoded?["title"] as? String == "제목" && decoded?["type"] as? String == "state",
          "a long note is cut so the state stays under 22000 bytes (\(text.utf8.count))")
    var short = RemoteState(); short.notes = "짧은 노트"
    check(R.stateText(short) == short.message(), "a short state is sent as it is")

    let jpeg = R.random(R.thumbnailLimit)
    let parts = R.thumbnailParts(index: 4, jpeg: jpeg, id: id) ?? []
    let objects = parts.compactMap(R.object)
    check(parts.count == 8 && objects.dropLast().allSatisfy { ($0["data"] as? String)?.count == R.chunkChars }
          && objects.enumerated().allSatisfy { $0.element["part"] as? Int == $0.offset && $0.element["total"] as? Int == 8
            && $0.element["index"] as? Int == 4 && $0.element["id"] as? String == id && $0.element["type"] as? String == "thumb" },
          "96000 JPEG bytes are eight numbered chunks of 16000 characters")
    check(R.data(base64url: objects.compactMap { $0["data"] as? String }.joined()) == jpeg, "the chunks join back to the JPEG")
    check(R.thumbnailParts(index: 4, jpeg: R.random(R.thumbnailLimit + 1)) == nil && R.thumbnailParts(index: 1, jpeg: Data()) == nil,
          "a JPEG over 96000 bytes is not sent")

    let key = SymmetricKey(size: .bits256), sid = R.base64url(R.random(16)), device = R.base64url(R.random(16))
    func box(_ seq: UInt64, _ text: String, direction: R.Direction = .phoneToMac, device d: String? = nil, sid s: String? = nil) -> String {
        R.seal(Data(text.utf8), key: key, aad: R.aad(sid: s ?? sid, device: d ?? device, direction: direction, seq: seq))!
    }
    var inbox = R.Inbox()
    check(inbox.open(seq: 1, box: box(1, "a"), key: key, sid: sid, device: device) == .accept(Data("a".utf8)), "seq 1 is accepted")
    check(inbox.open(seq: 1, box: box(1, "a"), key: key, sid: sid, device: device) == .drop(.seq), "the same seq again is refused")
    check(inbox.open(seq: 3, box: box(2, "b"), key: key, sid: sid, device: device) == .drop(.box), "a box sealed for another seq is refused")
    check(inbox.open(seq: 3, box: box(3, "b", direction: .macToPhone), key: key, sid: sid, device: device) == .drop(.box),
          "a box sealed for the other direction is refused")
    check(inbox.open(seq: 3, box: box(3, "b", device: id), key: key, sid: sid, device: device) == .drop(.box),
          "a box sealed for another device is refused")
    check(inbox.open(seq: 3, box: box(3, "b", sid: id), key: key, sid: sid, device: device) == .drop(.box),
          "a box sealed for another session is refused")
    check(inbox.last == 1, "refused boxes do not move the counter")
    check(inbox.open(seq: 3, box: box(3, "c"), key: key, sid: sid, device: device) == .accept(Data("c".utf8)), "a later seq is accepted")
    check(inbox.open(seq: 2, box: box(2, "x"), key: key, sid: sid, device: device) == .drop(.seq), "an older seq is refused")
    check(inbox.firstTime(id) && !inbox.firstTime(id), "a command id runs once")

    let command = Data(#"{"type":"command","command":"next","id":"\#(id)","seq":5}"#.utf8)
    check(R.message(command, seq: 5) == .command(.next, id: id), "a command carries its id and the envelope's seq")
    check(R.message(command, seq: 6) == nil, "a command whose inner seq differs from the envelope is refused")
    check(R.message(Data(#"{"type":"command","command":"rm","id":"\#(id)","seq":5}"#.utf8), seq: 5) == nil
          && R.message(Data(#"{"type":"command","command":"next","id":"x","seq":5}"#.utf8), seq: 5) == nil,
          "an unknown command or a malformed id is refused")
    check(R.message(Data(#"{"type":"hello","agent":"iPhone"}"#.utf8), seq: 1) == .hello(agent: "iPhone"), "hello names the phone")
    check(R.sequence(true) == nil && R.sequence(1.5) == nil && R.sequence(0) == nil && R.sequence("2") == nil && R.sequence(7) == 7,
          "seq is a positive integer")

    func session(_ fields: [String: Any]) -> R.Session? {
        var body: [String: Any] = ["sid": sid, "hostToken": "t", "wsUrl": "wss://relay.example.test/remote/v1/host",
                                   "phoneUrl": "https://remote.example.test/", "expiresAt": 2_000_000_000]
        fields.forEach { body[$0.key] = $0.value }
        return R.session(Data(R.json(body).utf8))
    }
    check(session([:])?.wsURL.absoluteString == "wss://relay.example.test/remote/v1/host", "a session with wss and https is accepted")
    check(session(["wsUrl": "ws://relay.example.test/x"]) == nil && session(["phoneUrl": "http://remote.example.test/"]) == nil
          && session(["phoneUrl": "https://remote.example.test/#k=1"]) == nil && session(["sid": "a&key=b"]) == nil,
          "plain ws or http, a fragment in the page, or a sid that could break the fragment is refused")
    check(session(["wsUrl": "ws://127.0.0.1:9/x"]) != nil && !R.secureAPI(URL(string: "http://relay.example.test")!),
          "ws and http are allowed to loopback only (the mock relay)")
    let invite = R.inviteURL(URL(string: "https://remote.example.test/")!, sid: sid, device: device, invite: "i", key: "k")
    check(invite?.absoluteString == "https://remote.example.test/#sid=\(sid)&device=\(device)&invite=i&key=k",
          "the QR code puts the secrets in the fragment")
}

// MARK: Mock relay

/// A Relay v1 gateway on 127.0.0.1 for the checks, built on the phone remote's own HTTP and
/// WebSocket codec. Its phone side is its own (pair / resume); the contract fixes only the host side.
@MainActor final class MockRelay {
    final class Link: @unchecked Sendable {
        let connection: NWConnection
        var buffer: [UInt8] = []
        var assembler = RemoteProtocol.Assembler()
        var upgraded = false
        var role = ""
        var device: String?
        init(_ connection: NWConnection) { self.connection = connection }
    }

    let listener: NWListener
    var port: UInt16 = 0
    let sid = R.base64url(R.random(16))
    let hostToken = R.base64url(R.random(32))
    var tokens: Set<String> = ["id-token-fresh"]
    var clock = Date()
    var expires = Date().addingTimeInterval(4 * 3600)
    var host: Link?
    var phones: [String: Link] = [:]
    var invites: [String: (hash: String, made: Date, used: Bool)] = [:]
    var paired: [String] = []
    var fromHost: [[String: Any]] = []
    var hostText: [String] = []
    var requests: [String] = []
    var deletes: [String] = []
    var badDigest = 0
    var hostOps = 0
    /// When each Mac→phone data frame arrived, for the pacing check.
    var hostData: [TimeInterval] = []
    /// Answers to the next invites instead of invited, as (code, reason), used up in order.
    var inviteErrors: [(String, String)] = []
    /// Answers to the next host logins instead of ready, used up in order; "silent" sends nothing.
    var hostErrors: [(String, String)] = []
    /// Errors without request and reason, as an older relay sent them.
    var legacy = false

    /// `{op:"error",code,request,reason,device?,seq?}` (#58's error frame).
    func fail(_ link: Link, _ code: String, _ request: String, _ reason: String, device: String? = nil, seq: Any? = nil) {
        var frame: [String: Any] = ["op": "error", "code": code]
        if !legacy {
            frame["request"] = request; frame["reason"] = reason
            if let device = device { frame["device"] = device }
            if let seq = seq { frame["seq"] = seq }
        }
        send(link, frame)
    }
    /// Acks the relay has not sent yet: a late or lost ack makes the phone resend.
    var withholdAcks = false
    var heldAcks: [(Link, [String: Any])] = []
    func releaseAcks() { for (link, ack) in heldAcks { send(link, ack) }; heldAcks = [] }
    /// Phones whose data frames the relay admits but delivers only on releaseData: the race in
    /// server #58 where a revoke or end completes between admitting a frame and sending it.
    var holdData: Set<String> = []
    var heldData: [(host: Link?, phone: Link, frame: [String: Any])] = []
    /// Deliver the held frames to the host socket they were admitted for, then their acks.
    /// `before` goes out first in the same turn, so both sit in the Mac's socket together.
    func releaseData(before: [[String: Any]] = []) {
        let held = heldData
        heldData = []
        for frame in before { toHost(frame) }
        for (hostLink, _, frame) in held { if let hostLink = hostLink { send(hostLink, frame) } }
        for (_, phone, frame) in held { send(phone, ["op": "ack", "seq": frame["seq"] ?? 0]) }
    }
    private var links: [ObjectIdentifier: Link] = [:]

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 0)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { if case .ready = state { self?.port = self?.listener.port?.rawValue ?? 0 } }
        }
        listener.start(queue: .main)
    }

    var base: URL { URL(string: "http://127.0.0.1:\(port)")! }
    func ops(_ op: String) -> [[String: Any]] { fromHost.filter { $0["op"] as? String == op } }

    private func accept(_ connection: NWConnection) {
        let link = Link(connection)
        links[ObjectIdentifier(link)] = link
        connection.start(queue: .main)
        receive(link)
    }

    private func receive(_ link: Link) {
        link.connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, done, error in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                if let data = data { link.buffer += data }
                self.process(link)
                if done || error != nil { self.gone(link) } else { self.receive(link) }
            }
        }
    }

    private func write(_ link: Link, _ bytes: [UInt8]) { link.connection.send(content: Data(bytes), completion: .contentProcessed { _ in }) }
    func send(_ link: Link, _ object: [String: Any]) { write(link, RemoteProtocol.encode(.text, Array(R.json(object).utf8))) }
    func toHost(_ object: [String: Any]) { if let host = host { send(host, object) } }

    private func respond(_ link: Link, _ status: String, _ body: String = "") {
        write(link, Array("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8))
        link.connection.send(content: nil, isComplete: true, completion: .contentProcessed { _ in link.connection.cancel() })
    }

    private func process(_ link: Link) {
        if !link.upgraded {
            guard let (request, used) = try? RemoteProtocol.parseRequest(link.buffer) else { return }
            let length = Int(request.header("content-length") ?? "0") ?? 0
            guard link.buffer.count >= used + length else { return }
            let body = Data(link.buffer[used..<used + length])
            link.buffer.removeFirst(used + length)
            http(request, body, link)
            return
        }
        while true {
            let frame: RemoteProtocol.Frame?
            do { frame = try RemoteProtocol.decode(&link.buffer, requireMask: true) } catch { print("mock: bad frame \(error)"); link.connection.cancel(); return }
            guard let frame = frame else { return }
            let output: RemoteProtocol.Assembler.Output?
            do { output = try link.assembler.add(frame) } catch { print("mock: bad message \(error)"); link.connection.cancel(); return }
            guard let output = output else { continue }
            switch output {
            case .text(let text): message(text, link)
            case .ping(let payload): write(link, RemoteProtocol.encode(.pong, payload))
            case .close: link.connection.cancel()
            default: break
            }
        }
    }

    private func http(_ request: RemoteProtocol.Request, _ body: Data, _ link: Link) {
        requests.append("\(request.method) \(request.path)")
        let digest = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        if request.method != "GET" && request.header("x-amz-content-sha256") != digest { badDigest += 1 }
        let authorized = tokens.contains(request.header("x-remarp-token") ?? "")
        switch (request.method, request.path) {
        case ("POST", "/api/v1/remote/sessions"):
            guard authorized else { respond(link, "401 Unauthorized", "{}"); return }
            respond(link, "201 Created", R.json(["sid": sid, "hostToken": hostToken, "wsUrl": "ws://127.0.0.1:\(port)/remote/v1/host",
                                                 "phoneUrl": "https://remote.example.test/", "expiresAt": expires.timeIntervalSince1970]))
        case ("DELETE", "/api/v1/remote/sessions/\(sid)"):
            guard authorized else { respond(link, "401 Unauthorized", "{}"); return }
            deletes.append(sid)
            respond(link, "204 No Content")
        case ("GET", "/remote/v1/host"), ("GET", "/remote/v1/phone"):
            guard let accept = RemoteProtocol.handshake(request) else { respond(link, "400 Bad Request"); return }
            write(link, accept)
            link.upgraded = true
            link.role = request.path.hasSuffix("host") ? "host" : "phone"
            process(link)
        default:
            respond(link, "404 Not Found")
        }
    }

    private func message(_ text: String, _ link: Link) {
        guard let object = R.object(text), let op = object["op"] as? String else { return }
        if link.role == "host" { fromHostSocket(op, object, text, link) } else { fromPhone(op, object, link) }
    }

    private func fromHostSocket(_ op: String, _ object: [String: Any], _ text: String, _ link: Link) {
        fromHost.append(object); hostText.append(text)
        let device = object["device"] as? String
        if op == "host" {
            hostOps += 1
            guard object["sid"] as? String == sid, object["token"] as? String == hostToken else {
                fail(link, "denied", "host", "auth"); return
            }
            if !hostErrors.isEmpty {
                let (code, reason) = hostErrors.removeFirst()
                if code != "silent" { fail(link, code, "host", reason) }
                return
            }
            if let old = host, old !== link { send(old, ["op": "replaced"]) }
            host = link
            send(link, ["op": "ready", "devices": paired])
            return
        }
        guard link === host else { fail(link, "denied", op, "auth"); return }
        switch op {
        case "invite":
            guard let device = device, let hash = object["hash"] as? String, R.isID(device, bytes: 16) else {
                fail(link, "invalid", "invite", "invalid", device: device); return
            }
            if !inviteErrors.isEmpty {
                let (code, reason) = inviteErrors.removeFirst()
                fail(link, code, "invite", reason, device: device); return
            }
            guard paired.count < R.maxDevices else { fail(link, "limit", "invite", "capacity", device: device); return }
            invites[device] = (hash, clock, false)
            send(link, ["op": "invited", "device": device])
        case "data":
            hostData.append(ProcessInfo.processInfo.systemUptime)
            guard let device = device, let phone = phones[device] else {
                fail(link, "offline", "data", "offline", device: device, seq: object["seq"]); return
            }
            send(phone, ["op": "data", "device": device, "seq": object["seq"] ?? 0, "box": object["box"] ?? ""])
        case "revoke":
            guard let device = device else { return }
            paired.removeAll { $0 == device }
            if let phone = phones.removeValue(forKey: device) {
                phone.device = nil
                let bytes = RemoteProtocol.encode(.text, Array(R.json(["op": "revoked"]).utf8))
                phone.connection.send(content: Data(bytes), completion: .contentProcessed { _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { phone.connection.cancel() }
                })
            }
            send(link, ["op": "revoked", "device": device])
        case "end":
            for phone in phones.values { send(phone, ["op": "ended"]) }
            phones.removeAll()
            send(link, ["op": "ended"])
        case "ping":
            send(link, ["op": "pong"])
        case "pong":
            break
        default:
            fail(link, "invalid", op, "invalid")
        }
    }

    private func fromPhone(_ op: String, _ object: [String: Any], _ link: Link) {
        switch op {
        case "pair", "resume":
            guard object["sid"] as? String == sid, let device = object["device"] as? String else {
                fail(link, "denied", op, "auth"); return
            }
            if op == "pair" {
                guard let invite = invites[device], !invite.used, clock.timeIntervalSince(invite.made) <= R.inviteLife,
                      R.inviteHash(object["invite"] as? String ?? "") == invite.hash else {
                    fail(link, "denied", op, "auth", device: device); return
                }
                guard paired.count < R.maxDevices else { fail(link, "limit", op, "capacity", device: device); return }
                invites[device]?.used = true
                paired.append(device)
            } else {
                guard paired.contains(device) else { fail(link, "denied", op, "auth", device: device); return }
            }
            if let old = phones[device], old !== link { send(old, ["op": "replaced"]) }
            link.device = device
            phones[device] = link
            send(link, ["op": "paired"])
            toHost(["op": "joined", "device": device])
        case "data":
            // The relay names the device from the socket; a phone cannot speak for another.
            guard let device = link.device, phones[device] === link else { return }
            if holdData.contains(device) {
                heldData.append((host, link, ["op": "data", "device": device, "seq": object["seq"] ?? 0, "box": object["box"] ?? ""]))
                return
            }
            toHost(["op": "data", "device": device, "seq": object["seq"] ?? 0, "box": object["box"] ?? ""])
            // Since server PR #58 (3c60c784): the phone learns that the relay passed its frame on.
            let ack: [String: Any] = ["op": "ack", "seq": object["seq"] ?? 0]
            if withholdAcks { heldAcks.append((link, ack)) } else { send(link, ack) }
        case "ping":
            send(link, ["op": "pong"])
        default:
            break
        }
    }

    private func gone(_ link: Link) {
        links[ObjectIdentifier(link)] = nil
        if link === host { host = nil }
        if let device = link.device, phones[device] === link {
            phones[device] = nil
            toHost(["op": "left", "device": device])
        }
    }

    /// The gateway restarts: the host's socket drops without a word.
    func dropHost() { host?.connection.cancel(); host = nil }
}

/// Keep the main thread busy so frames pile up in the Mac's socket instead of being handled.
func busyMain(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

// MARK: Fake phone

/// What the relay's phone page does, with CryptoKit in place of WebCrypto.
@MainActor final class Phone {
    let task: URLSessionWebSocketTask
    let sid: String, device: String, invite: String
    let key: SymmetricKey
    var sent: UInt64 = 0
    var received: UInt64 = 0
    var inbox: [[String: Any]] = []
    var plain: [[String: Any]] = []
    var badSeq = 0, badBox = 0
    var closed = false
    var acks: [UInt64] = []
    /// Commands the relay has not acked yet, by seq, as the page keeps them for a resend.
    var unacked: [UInt64: (id: String, box: String, body: [String: Any])] = [:]

    /// The same phone on a new socket (a reload or a lost connection), keeping its counters.
    convenience init?(resuming old: Phone, url: URL?, port: UInt16) {
        self.init(url, port: port, resume: true)
        sent = old.sent; received = old.received; unacked = old.unacked
    }

    init?(_ url: URL?, port: UInt16, agent: String = "iPhone", resume: Bool = false, invite override: String? = nil) {
        guard let fragment = url?.fragment else { return nil }
        var fields: [String: String] = [:]
        for pair in fragment.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { fields[parts[0]] = parts[1] }
        }
        guard let sid = fields["sid"], let device = fields["device"], let invite = fields["invite"],
              let raw = fields["key"].flatMap(R.data(base64url:)), raw.count == 32 else { return nil }
        self.sid = sid; self.device = device; self.invite = override ?? invite; key = SymmetricKey(data: raw)
        task = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/remote/v1/phone")!)
        task.resume()
        if resume { op(["op": "resume", "sid": sid, "device": device]) } else { op(["op": "pair", "sid": sid, "device": device, "invite": self.invite]) }
        Task { await self.loop() }
    }

    func op(_ object: [String: Any]) { task.send(.string(R.json(object))) { _ in } }

    static func fields(_ url: URL?) -> [String: String] {
        var fields: [String: String] = [:]
        for pair in (url?.fragment ?? "").split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { fields[parts[0]] = parts[1] }
        }
        return fields
    }

    private func loop() async {
        while true {
            guard let message = try? await task.receive(), case .string(let text) = message, let object = R.object(text) else {
                closed = true; return
            }
            if object["op"] as? String == "data", let seq = R.sequence(object["seq"]), let box = object["box"] as? String {
                guard seq > received else { badSeq += 1; continue }
                guard let data = R.open(box, key: key, aad: R.aad(sid: sid, device: device, direction: .macToPhone, seq: seq)),
                      let inner = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { badBox += 1; continue }
                received = seq
                plain.append(inner)
            } else if object["op"] as? String == "ack", let seq = R.sequence(object["seq"]) {
                acks.append(seq)
                unacked[seq] = nil
            } else {
                inbox.append(object)
            }
        }
    }

    /// Seal and send; returns the seq used.
    @discardableResult func say(_ object: [String: Any], seq: UInt64? = nil) -> (UInt64, String) {
        let seq = seq ?? sent + 1
        sent = max(sent, seq)
        var body = object
        if body["type"] as? String == "command" && body["seq"] == nil { body["seq"] = seq }
        let box = R.seal(Data(R.json(body).utf8), key: key, aad: R.aad(sid: sid, device: device, direction: .phoneToMac, seq: seq))!
        op(["op": "data", "seq": seq, "box": box])
        if let id = body["id"] as? String { unacked[seq] = (id, box, body) }
        return (seq, box)
    }

    func hello(_ agent: String = "iPhone") { say(["type": "hello", "agent": agent]) }
    @discardableResult func command(_ name: String, id: String = R.base64url(R.random(16))) -> String {
        say(["type": "command", "command": name, "id": id]); return id
    }
    /// Resend every unacked command: the same box again, or the same command id under a new seq.
    func resend(sameBox: Bool) {
        for (seq, entry) in unacked.sorted(by: { $0.key < $1.key }) {
            if sameBox {
                op(["op": "data", "seq": seq, "box": entry.box])
            } else {
                unacked[seq] = nil
                var body = entry.body; body["seq"] = nil
                say(body)
            }
        }
    }
    func states() -> [[String: Any]] { plain.filter { $0["type"] as? String == "state" } }
    func thumbs() -> [[String: Any]] { plain.filter { $0["type"] as? String == "thumb" } }
    func got(_ op: String) -> Bool { inbox.contains { $0["op"] as? String == op } }
    func close() { task.cancel(with: .goingAway, reason: nil) }
}

func until(_ condition: @MainActor () -> Bool, _ timeout: TimeInterval = 3) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if await MainActor.run(body: condition) { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return await MainActor.run(body: condition)
}

func pause(_ seconds: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

// MARK: End to end

@MainActor func relay(_ shots: URL?) async {
    guard let mock = try? MockRelay(), await until({ mock.port != 0 }) else { check(false, "the mock relay listens"); return }
    var clock = Date()
    var tokenCalls: [Bool] = []
    var config = RelayHost.Config(base: mock.base, token: { fresh in
        await MainActor.run { tokenCalls.append(fresh) }
        return fresh ? "id-token-fresh" : "id-token-stale"
    }, send: { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, response as! HTTPURLResponse)
    })
    config.now = { clock }
    config.ping = 0.4
    config.tick = 0.05
    config.silence = 5
    config.retry = { _ in 0.2 }
    let host = RelayHost(config)
    var commands: [RemoteProtocol.Command] = []
    var problems: [String?] = []
    host.onCommand = { commands.append($0) }
    host.onFail = { problems.append($0) }
    check(!host.running && host.inviteURL == nil, "the relay is off until it is chosen")
    host.start()

    // Session and pairing.
    check(await until({ host.inviteURL != nil }), "the Mac makes a session, connects out and shows a QR code")
    check(mock.requests.first == "POST /api/v1/remote/sessions" && tokenCalls == [false, true] && mock.badDigest == 0,
          "a 401 asks the account for a fresh token once; requests carry the body digest (\(tokenCalls), \(mock.requests), \(mock.badDigest))")
    check(mock.hostOps == 1 && mock.ops("host").first?["token"] as? String == mock.hostToken, "the socket opens with the host token")
    let first = host.inviteURL
    let invite = mock.ops("invite").last
    let fields = Dictionary(uniqueKeysWithValues: (first?.fragment ?? "").split(separator: "&").map {
        let p = $0.split(separator: "=", maxSplits: 1).map(String.init); return (p[0], p.count > 1 ? p[1] : "")
    })
    check(first?.absoluteString.hasPrefix("https://remote.example.test/#sid=\(mock.sid)&device=") == true
          && R.isID(fields["device"], bytes: 16) && R.isID(fields["invite"], bytes: 32) && R.isID(fields["key"], bytes: 32),
          "the QR code is the relay's https page with a 16-byte device id, a 32-byte invite and a 32-byte key")
    check(invite?["device"] as? String == fields["device"] && invite?["hash"] as? String == R.inviteHash(fields["invite"] ?? ""),
          "the relay gets the device id and the invite's hash")
    let secretsSeen = mock.hostText.contains { $0.contains(fields["key"] ?? "?") || $0.contains(fields["invite"] ?? "?") }
    check(!secretsSeen, "neither the key nor the invite itself ever reaches the relay")

    var deck = RemoteState()
    deck.deck = "중계 점검"; deck.index = 2; deck.total = 9; deck.title = "둘째 장"
    deck.notes = "비밀 노트: 중계 서버는 이 문장을 볼 수 없습니다"; deck.nextIndex = 3; deck.nextTitle = "셋째 장"
    host.broadcast(.waiting)

    guard var phone = Phone(first, port: mock.port) else { check(false, "the fake phone reads the QR code"); return }
    check(await until({ host.listedDevices.count == 1 }), "the relay's joined adds the paired device")
    check(host.connectedDevices.isEmpty, "a joined device without a sealed hello is not listed as connected")
    check(await until({ host.inviteURL != nil && host.inviteURL != first }), "pairing one phone shows a new QR code for the next")
    phone.hello()
    check(await until({ host.connectedDevices.count == 1 && !phone.states().isEmpty }), "the sealed hello connects the phone")
    check(host.connectedDevices.first?.name == "iPhone" && host.connectedDevices.first?.address == "인터넷", "the panel names it")
    check(phone.states().allSatisfy { $0["total"] as? Int == 0 && $0["notes"] as? String == "" &&
          $0["deck"] as? String == "" && $0["nextThumb"] == nil }, "the waiting card has no presentation content")
    host.broadcast(deck)
    check(await until({ phone.states().last?["total"] as? Int == 9 }), "Play delivers the deck to the same paired phone")
    let card = phone.states().last
    check(card?["notes"] as? String == deck.notes && card?["title"] as? String == "둘째 장" && card?["total"] as? Int == 9,
          "the phone decrypts the state card, notes included")
    let relayed = mock.hostText.filter { $0.contains("\"op\":\"data\"") }
    check(!relayed.isEmpty && !relayed.contains { $0.contains("비밀") || $0.contains("notes") || $0.contains("둘째") },
          "the relay forwards only ciphertext (\(relayed.count) data frames)")

    // Invite rules.
    let reuse = Phone(first, port: mock.port)
    check(await until({ reuse?.inbox.contains { $0["code"] as? String == "denied" } == true }), "a used invite cannot pair a second phone")
    let second = host.inviteURL
    mock.clock = mock.clock.addingTimeInterval(R.inviteLife + 10)
    let late = Phone(second, port: mock.port)
    check(await until({ late?.inbox.contains { $0["code"] as? String == "denied" } == true }), "an invite older than 120 s is refused")
    mock.clock = Date()
    clock = clock.addingTimeInterval(111)
    check(await until({ host.inviteURL != nil && host.inviteURL != second }), "the Mac replaces its invite before the 120 s run out")
    let secondDevice = Phone.fields(second)["device"]
    check(mock.ops("revoke").contains { $0["device"] as? String == secondDevice },
          "and withdraws the old invite first, which the relay counts toward the four devices")
    let renewed = host.inviteURL

    // Commands, duplicates and replays.
    let id = phone.command("next")
    check(await until({ commands == [.next] }), "a command runs through the same path as the keyboard")
    phone.command("next", id: id)
    check(await until({ host.dropped["duplicate"] == 1 }) && commands == [.next], "a resend with the same id (new seq) runs once")
    let (seq, box) = phone.say(["type": "command", "command": "prev", "id": R.base64url(R.random(16))])
    check(await until({ commands == [.next, .prev] }), "a second command runs")
    mock.toHost(["op": "data", "device": phone.device, "seq": seq, "box": box])
    check(await until({ host.dropped["seq"] == 1 }) && commands.count == 2, "a replayed box (same seq) is refused")
    mock.toHost(["op": "data", "device": phone.device, "seq": seq + 5, "box": box])
    check(await until({ host.dropped["box"] == 1 }) && commands.count == 2, "a box moved to another seq fails its AAD and is refused")
    var bytes = Array(R.data(base64url: box)!); bytes[bytes.count - 1] ^= 0x40
    mock.toHost(["op": "data", "device": phone.device, "seq": seq + 6, "box": R.base64url(Data(bytes))])
    check(await until({ host.dropped["box"] == 2 }), "a tampered box is refused")
    phone.say(["type": "command", "command": "next", "id": R.base64url(R.random(16)), "seq": 1])
    check(await until({ host.dropped["json"] == 1 }) && commands.count == 2, "a command whose inner seq differs is refused")
    let earlier = phone.sent
    phone.say(["type": "command", "command": "next", "id": R.base64url(R.random(16))], seq: earlier - 1)
    check(await until({ host.dropped["seq"] == 2 }) && commands.count == 2, "a lower seq is refused")
    phone.command("blackout")
    check(await until({ commands.last == .blackout }), "after refusals the phone's next command still runs (seq \(phone.sent))")

    // The picture, after the state that names it.
    let jpeg = R.random(40_000)
    host.thumbnail = (3, jpeg)
    var withThumb = deck; withThumb.nextThumb = 3
    let before = phone.plain.count
    host.broadcast(withThumb)
    check(await until({ phone.thumbs().count == 4 }), "a 40000-byte preview arrives as four chunks (\(phone.thumbs().count))")
    let arrived = Array(phone.plain[before...])
    check(arrived.first?["type"] as? String == "state" && arrived.first?["nextThumb"] as? Int == 3
          && arrived.dropFirst().allSatisfy { $0["type"] as? String == "thumb" }, "the state comes first, then the chunks")
    let chunks = phone.thumbs().sorted { ($0["part"] as? Int ?? 0) < ($1["part"] as? Int ?? 0) }
    check(R.data(base64url: chunks.compactMap { $0["data"] as? String }.joined()) == jpeg
          && Set(chunks.compactMap { $0["id"] as? String }).count == 1, "the chunks join to the same JPEG under one id")
    check(phone.badSeq == 0 && phone.badBox == 0, "every Mac→phone box opened, each with its own increasing seq")
    host.broadcast(withThumb)
    withThumb.elapsed = 99
    host.broadcast(withThumb)
    await pause(0.3)
    check(phone.thumbs().count == 4 && phone.states().count == 3, "an unchanged card and picture are not sent again")

    // Ping and pong.
    let pings = mock.ops("ping").count
    await pause(1)
    check(mock.ops("ping").count >= pings + 2, "the Mac pings the relay on its interval")
    mock.toHost(["op": "ping"])
    check(await until({ mock.ops("pong").count == 1 }), "the Mac answers the relay's ping with pong")

    // Four devices at most.
    var others: [Phone] = []
    for agent in ["iPad", "Android", "Windows"] {
        // The next QR code shows once the relay has acknowledged its invite.
        _ = await until({ host.inviteURL != nil })
        guard let url = host.inviteURL, let next = Phone(url, port: mock.port) else { check(false, "QR code for \(agent)"); return }
        check(await until({ host.listedDevices.count == others.count + 2 }), "\(agent) pairs")
        next.hello(agent)
        others.append(next)
    }
    _ = renewed
    check(await until({ host.connectedDevices.count == 4 }), "four phones are connected")
    check(host.inviteURL == nil && host.pending == nil, "with four devices there is no QR code")
    mock.toHost(["op": "error", "code": "limit", "request": "data", "reason": "rate"])
    check(await until({ host.errors["limit"] == 1 }) && host.dropped["busy"] == 1 && problems.last??.contains("4대") != true
          && host.running && host.connectedDevices.count == 4, "limit/data/rate is a busy second: recorded, nothing else changes")

    // Pacing: a full preview for four phones stays under the relay's 40 frames a second.
    let big = R.random(R.thumbnailLimit)
    host.thumbnail = (5, big)
    var four = deck; four.nextIndex = 5; four.nextThumb = 5; four.title = "넷째 장"
    let start = mock.hostData.count
    host.broadcast(four)
    let everyone = [phone] + others
    check(await until({ everyone.allSatisfy { p in p.thumbs().filter { $0["index"] as? Int == 5 }.count == 8 } }, 6),
          "four phones each get all eight chunks of a 96000-byte preview")
    let times = Array(mock.hostData[start...])
    let busiest = times.indices.map { i in times[i...].prefix { $0 - times[i] < 1 }.count }.max() ?? 0
    check(times.count == 36 && busiest <= 24, "36 frames arrive at the relay, at most \(busiest) in any second (paced at 16; relay limit 40)")

    // Revoke.
    let gone = others[0]
    host.disconnect(key: gone.device)
    check(await until({ mock.ops("revoke").last?["device"] as? String == gone.device && gone.got("revoked") }),
          "disconnecting sends revoke and the relay tells that phone")
    check(await until({ host.inviteURL != nil }) && host.listedDevices.count == 3, "a slot is free again, with a new QR code")
    gone.say(["type": "command", "command": "next", "id": R.base64url(R.random(16))])
    mock.toHost(["op": "data", "device": gone.device, "seq": 99, "box": "AAAA"])
    check(await until({ host.dropped["unknown", default: 0] >= 1 }) && commands.last == .blackout, "a revoked device's data is refused")
    mock.toHost(["op": "joined", "device": R.base64url(R.random(16))])
    check(await until({ mock.ops("revoke").count == 2 }), "a device the Mac never made a key for is revoked")

    // Left, offline, invalid.
    others[1].close()
    check(await until({ host.connectedDevices.count == 2 }), "a phone that leaves is no longer connected but stays listed")
    check(host.listedDevices.contains { $0.address == "인터넷 · 오프라인" }, "the panel shows it as disconnected")
    mock.toHost(["op": "error", "code": "offline", "request": "data", "reason": "offline", "device": others[2].device, "seq": 9])
    check(await until({ host.connectedDevices.count == 1 }), "offline/data/offline marks that device offline")

    // Errors by kind: none of these may end the session, rotate the QR code or resend anything.
    let qrBefore = host.inviteURL, liveBefore = host.connectedDevices.map(\.key), ranBefore0 = commands.count
    func unchanged() -> Bool {
        host.running && host.phase == .ready && host.inviteURL == qrBefore && host.connectedDevices.map(\.key) == liveBefore
    }
    check(qrBefore != nil, "a QR code is waiting for the next phone")
    mock.toHost(["op": "error", "code": "offline", "request": "data", "reason": "offline", "device": gone.device, "seq": 12])
    mock.toHost(["op": "error", "code": "denied", "request": "data", "reason": "device", "device": gone.device, "seq": 13])
    await pause(0.3)
    check(unchanged(), "late data for a revoked phone answered offline or denied: other phones and the QR code stay")
    mock.toHost(["op": "error", "code": "denied", "request": "invite", "reason": "collision", "device": gone.device])
    await pause(0.3)
    check(unchanged() && host.dropped["stale"] == 1, "a collision for another device id is ignored")
    mock.toHost(["op": "error", "code": "limit", "request": "invite", "reason": "capacity", "device": gone.device])
    await pause(0.3)
    check(unchanged() && host.dropped["stale"] == 2, "a capacity answer about another invite is ignored")
    let connectsReady = host.connects, revokesReady = mock.ops("revoke").count, listedReady = host.listedDevices.map(\.key)
    mock.toHost(["op": "error", "code": "limit", "request": "host", "reason": "rate"])
    await pause(0.4)
    check(unchanged() && host.connects == connectsReady, "a late limit/host while ready keeps the working socket")
    mock.toHost(["op": "ready"])
    await pause(0.4)
    check(host.listedDevices.map(\.key) == listedReady && host.connectedDevices.map(\.key) == liveBefore
          && mock.ops("revoke").count == revokesReady && host.dropped["ready without devices"] == 1,
          "a ready without a device list forgets and revokes nothing")
    mock.toHost(["op": "error", "code": "invalid", "request": "data", "reason": "invalid", "device": phone.device, "seq": 3])
    await pause(0.3)
    check(unchanged() && host.dropped["invalid"] == 1, "invalid is recorded only")
    for code in ["denied", "limit", "offline", "invalid"] { mock.toHost(["op": "error", "code": code]) }
    await pause(0.4)
    check(unchanged() && commands.count == ranBefore0 && host.dropped["ambiguous"] == 4,
          "an older relay's errors without request or reason: recorded, no resend, no new invite, the session stays")
    let pendingDevice = host.pending?.device
    mock.toHost(["op": "error", "code": "denied", "request": "invite", "reason": "collision", "device": pendingDevice ?? ""])
    check(await until({ host.inviteURL != nil && host.inviteURL != qrBefore && host.pending?.device != pendingDevice }),
          "a collision for the waiting invite's own device makes a new QR code")
    check(host.running && host.connectedDevices.map(\.key) == liveBefore, "and leaves the connected phones alone")
    mock.toHost(["op": "nonsense"])
    check(await until({ host.dropped["invalid"] == 2 }), "an unknown op is ignored")

    // A revoke the relay made on its own: the Mac forgets that phone and shows a new QR code.
    let listedBefore = host.listedDevices.count, qrBeforeRevoke = host.inviteURL
    check(host.listedDevices.contains { $0.key == others[2].device }, "the offline phone is still listed")
    mock.toHost(["op": "revoked", "device": others[2].device])
    check(await until({ !host.listedDevices.contains { $0.key == others[2].device } }) && host.listedDevices.count == listedBefore - 1
          && host.inviteURL != qrBeforeRevoke && host.connectedDevices.count == 1,
          "a relay-initiated revoke removes that phone, changes the QR code and keeps the others")

    // Reconnect.
    let sentBefore = phone.received, statesBefore = phone.states().count
    mock.dropHost()
    check(await until({ problems.last??.contains("다시 연결") == true }), "a dropped socket says it is reconnecting")
    check(await until({ host.phase == .ready && mock.hostOps == 2 }, 5), "the Mac reconnects with the same host token")
    check(mock.ops("host").last?["token"] as? String == mock.hostToken && host.connects == 2 && problems.last! == nil,
          "the second host op reuses the session and clears the warning")
    phone.hello()
    check(await until({ phone.received > sentBefore && phone.states().count == statesBefore + 1 }), "after the phone's hello it gets the card again")
    check(phone.badSeq == 0 && phone.badBox == 0, "Mac→phone seq kept increasing across the reconnect")
    phone.command("pause")
    check(await until({ commands.last == .pause }), "phone→Mac seq continues across the reconnect too")

    // The relay's ack (server PR #58): taps, late or lost acks, and a phone that reconnects.
    let ran = commands.count, ranBefore = host.commandsRun
    let taps: [String] = ["next", "next", "prev", "next", "blackout"]
    var tapIDs: [String] = []
    for name in taps { tapIDs.append(phone.command(name)) }
    check(await until({ commands.count == ran + 5 }), "five quick taps run five commands")
    check(Array(commands.suffix(5)) == [.next, .next, .prev, .next, .blackout] && host.commandsRun == ranBefore + 5,
          "in the order they were tapped, each once")
    check(await until({ phone.unacked.isEmpty }) && Set(phone.acks.suffix(5)).count == 5,
          "the relay acks each of the five frames (\(phone.acks.suffix(5)))")

    mock.withholdAcks = true
    let dupBefore = host.dropped["duplicate", default: 0], seqBefore = host.dropped["seq", default: 0]
    phone.command("prev")
    check(await until({ commands.count == ran + 6 }), "with acks withheld the command still runs")
    await pause(0.3)
    check(phone.unacked.count == 1, "no ack arrived, so the phone still holds the command")
    phone.resend(sameBox: true)
    check(await until({ host.dropped["seq", default: 0] == seqBefore + 1 }) && commands.count == ran + 6,
          "resending the same frame does not run it again (refused as an old seq)")
    phone.resend(sameBox: false)
    check(await until({ host.dropped["duplicate", default: 0] == dupBefore + 1 }) && commands.count == ran + 6,
          "resending the command under a new seq does not run it again (same id)")
    mock.releaseAcks()
    check(await until({ phone.unacked.isEmpty }), "late acks clear the phone's resend queue")
    mock.withholdAcks = false

    // The phone's own socket drops before an ack: it reconnects and resends.
    mock.withholdAcks = true
    let lostID = phone.command("next")
    check(await until({ commands.count == ran + 7 }), "a command sent just before the phone's socket drops runs")
    mock.withholdAcks = false; mock.heldAcks = []
    phone.close()
    let seqAtDrop = phone.sent
    guard let back = Phone(resuming: phone, url: first, port: mock.port) else { check(false, "the phone reconnects"); return }
    check(await until({ back.got("paired") }), "the phone resumes on a new socket")
    check(!host.connectedDevices.contains { $0.key == back.device }, "it counts as connected only once a sealed message opens")
    back.hello()
    check(await until({ back.received > phone.received }), "after its hello it gets the card on the new socket")
    back.resend(sameBox: false)
    check(await until({ host.dropped["duplicate", default: 0] == dupBefore + 2 }) && commands.count == ran + 7,
          "the unacked command resent after reconnecting runs once (id \(lostID.prefix(6))…)")
    back.command("prev")
    check(await until({ commands.count == ran + 8 && commands.last == .prev }) && back.sent > seqAtDrop + 1,
          "seq continues after the reconnect and a new command runs (seq \(back.sent))")
    back.say(["type": "command", "command": "next", "id": tapIDs[0]], seq: back.sent + 1)
    check(await until({ host.dropped["duplicate", default: 0] == dupBefore + 3 }) && commands.count == ran + 8,
          "an id from before the reconnect is still refused")
    phone = back

    if let shots = shots {
        let panel = RemotePanel()
        panel.relay = true
        panel.show(url: host.inviteURL, problem: nil, shown: host.session?.phoneURL.absoluteString)
        panel.show(devices: host.listedDevices)
        check(panel.address.stringValue == "https://remote.example.test/" && panel.qr.image != nil
              && panel.title.contains("인터넷"), "the panel shows the QR code but not the key in its address field")
        panel.qr.image = nil // Export only the public address and device status.
        panel.orderFront(nil)
        await pause(0.3)
        if let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            let file = shots.appendingPathComponent("phone-relay-panel.png")
            check((try? rep.representation(using: .png, properties: [:])?.write(to: file)) != nil, "screenshot phone-relay-panel.png")
        }
        panel.close()
    }

    // Late commands (server #58 00ec147c): the relay admits a phone's frame, a revoke or end
    // completes, and the frame and its ack go out afterwards. None of them may run.
    for key in host.listedDevices.map(\.key) where key != phone.device { host.disconnect(key: key) }
    check(await until({ host.listedDevices.count == 1 && host.inviteURL != nil }), "only the first phone is left")
    var racers: [Phone] = []
    for agent in ["Race A", "Race B", "Race C"] {
        _ = await until({ host.inviteURL != nil })
        guard let url = host.inviteURL, let next = Phone(url, port: mock.port) else {
            check(false, "QR code for \(agent) (listed \(host.listedDevices.count))"); return
        }
        check(await until({ host.listedDevices.contains { $0.key == next.device } }), "\(agent) pairs")
        next.hello(agent)
        racers.append(next)
    }
    guard racers.count == 3 else { return }
    let (raceA, raceB, raceC) = (racers[0], racers[1], racers[2])
    check(await until({ host.connectedDevices.count == 4 }), "four phones connected")
    let runRace = host.commandsRun, cmdRace = commands.count, unknownRace = host.dropped["unknown", default: 0]

    mock.holdData = [raceA.device]
    raceA.command("next")
    check(await until({ mock.heldData.count == 1 }), "the relay admits A's command and holds it")
    host.disconnect(key: raceA.device)
    check(await until({ mock.ops("revoke").last?["device"] as? String == raceA.device && raceA.got("revoked") }),
          "the Mac revokes A and the relay answers revoked")
    mock.releaseData()
    check(await until({ host.dropped["unknown", default: 0] == unknownRace + 1 }) && host.commandsRun == runRace
          && commands.count == cmdRace, "A's valid frame delivered after revoked: refused, nothing runs")

    mock.holdData = [raceB.device]
    raceB.command("prev")
    check(await until({ mock.heldData.count == 1 }), "the relay holds B's command")
    mock.releaseData(before: [["op": "revoked", "device": raceB.device]])
    check(await until({ host.dropped["unknown", default: 0] == unknownRace + 2 }) && host.commandsRun == runRace
          && !host.listedDevices.contains { $0.key == raceB.device },
          "revoked and B's frame queued together: B is forgotten first and its frame runs nothing")

    mock.holdData = [raceC.device]
    raceC.command("next")
    check(await until({ mock.heldData.count == 1 }), "the relay holds C's command")
    mock.releaseData()
    busyMain(0.3)  // C's frame waits in the Mac's socket; the main thread is busy.
    host.disconnect(key: raceC.device)
    check(await until({ host.dropped["unknown", default: 0] == unknownRace + 3 }) && host.commandsRun == runRace,
          "C revoked here while its frame was already on the way: nothing runs")
    mock.holdData = []

    phone.command("next")
    check(await until({ host.commandsRun == runRace + 1 && commands.last == .next }),
          "the phone that was never revoked still runs its command, once")

    // A socket the Mac abandons: what it had buffered changes nothing.
    let oldRun = host.commandsRun, oldDrops = host.dropped["old socket", default: 0], connectsBefore = host.connects
    mock.holdData = [phone.device]
    phone.command("prev")
    check(await until({ mock.heldData.count == 1 }), "the relay holds a command for the old socket")
    mock.releaseData(before: [["op": "ended"]])
    busyMain(0.3)
    host.reconnect()
    check(await until({ host.phase == .ready && host.connects == connectsBefore + 1 }, 5), "the Mac opens a new socket")
    await pause(0.3)
    check(host.running && host.commandsRun == oldRun, "ended and a command buffered on the old socket do nothing")
    check(host.dropped["old socket", default: 0] > oldDrops,
          "the old socket's buffered frame reached the Mac and was refused (\(host.dropped["old socket", default: 0] - oldDrops))")
    mock.holdData = []
    phone.hello()
    phone.command("next")
    check(await until({ host.commandsRun == oldRun + 1 }), "on the new socket the phone's next command runs once, seq continuing")

    // End.
    mock.holdData = [phone.device]
    phone.command("prev")
    check(await until({ mock.heldData.count == 1 }), "the relay holds a command admitted just before the end")
    let endRun = host.commandsRun, endCmds = commands.count, afterEnd = host.dropped["after end", default: 0]
    host.stop()
    // Released in the same turn, so it reaches the Mac before the relay's ended: the frame is read
    // with the remote already off (one count), then ended (a second count) closes the socket.
    mock.releaseData()
    check(await until({ mock.ops("end").count == 1 && phone.got("ended") }), "turning it off sends end; phones get ended")
    check(await until({ host.dropped["after end", default: 0] == afterEnd + 2 }) && host.commandsRun == endRun && commands.count == endCmds,
          "a command arriving after the remote was turned off is read and refused, then ended closes the socket; nothing runs")
    mock.holdData = []
    check(await until({ mock.deletes == [mock.sid] }), "and deletes the relay session")
    check(!host.running && host.session == nil && host.listedDevices.isEmpty && host.inviteURL == nil, "keys and devices are forgotten")
    let total = commands.count
    phone.command("next")
    await pause(0.3)
    check(commands.count == total, "nothing runs after the end")

    // Denied, ended by the relay, and expiry, each on a fresh session.
    let hooks: [(String, (MockRelay) -> Void)] = [("denied/host/auth", { (m: MockRelay) in
                             m.toHost(["op": "error", "code": "denied", "request": "host", "reason": "auth"]) }),
                         ("ended", { (m: MockRelay) in m.toHost(["op": "ended"]) }),
                         ("replaced", { (m: MockRelay) in m.toHost(["op": "replaced"]) })]
    for (name, hook) in hooks {
        let again = RelayHost(config)
        var said: String?
        again.onFail = { said = $0 }
        again.start()
        guard await until({ again.inviteURL != nil }) else { check(false, "\(name): a new session"); continue }
        hook(mock)
        check(await until({ !again.running }) && said?.isEmpty == false && again.inviteURL == nil,
              "\(name) from the relay ends the remote and says why")
    }
    // Login answers.
    func fresh(_ tweak: (inout RelayHost.Config) -> Void = { _ in }) -> (RelayHost, () -> String?) {
        var c = config
        tweak(&c)
        let made = RelayHost(c)
        var said: String?
        made.onFail = { said = $0 }
        made.start()
        return (made, { said })
    }
    var logins = mock.hostOps
    mock.hostErrors = [("denied", "auth")]
    let (refusedLogin, refusedSaid) = fresh()
    check(await until({ !refusedLogin.running }) && refusedSaid()?.contains("로그인을 거부") == true, "denied/host/auth says the login was refused")
    await pause(1)
    check(mock.hostOps == logins + 1, "and does not try again (\(mock.hostOps - logins) login)")

    logins = mock.hostOps
    mock.hostErrors = [("limit", "rate"), ("limit", "contention"), ("limit", "service")]
    let started = Date()
    let (busy, _) = fresh()
    check(await until({ busy.inviteURL != nil }, 5), "limit/host rate, contention and service: new sockets with backoff, then ready")
    check(mock.hostOps == logins + 4 && busy.connects == 4 && Date().timeIntervalSince(started) < 4,
          "four logins in \(String(format: "%.1f", Date().timeIntervalSince(started))) s, no long silence")
    busy.stop()

    logins = mock.hostOps
    mock.hostErrors = Array(repeating: ("limit", "service"), count: 10)
    let (givesUp, givesUpSaid) = fresh { $0.maxAttempts = 3 }
    check(await until({ !givesUp.running }, 5) && givesUpSaid()?.contains("연결하지 못했습니다") == true,
          "a relay that stays busy: the Mac stops after its attempt limit and says so")
    check(mock.hostOps == logins + 4, "one login and three retries (\(mock.hostOps - logins))")
    mock.hostErrors = []

    logins = mock.hostOps
    mock.hostErrors = [("silent", "")]
    let quiet = Date()
    let (timed, _) = fresh { $0.answerTimeout = 0.5 }
    check(await until({ timed.inviteURL != nil }, 4) && mock.hostOps == logins + 2 && Date().timeIntervalSince(quiet) < 3,
          "no answer to the login: a new socket after the answer timeout (\(String(format: "%.1f", Date().timeIntervalSince(quiet))) s)")
    timed.stop()

    for (code, reason) in [("limit", "contention"), ("limit", "service")] { mock.inviteErrors.append((code, reason)) }
    let (slow, _) = fresh { $0.answerTimeout = 0.5 }
    check(await until({ slow.inviteURL != nil }, 6) && slow.running, "a busy answer to an invite: the same invite again after a backoff")
    slow.stop()
    mock.inviteErrors = [("limit", "capacity")]
    let (full, fullSaid) = fresh()
    check(await until({ fullSaid()?.contains("4대") == true }) && full.running && full.inviteURL == nil,
          "limit/invite/capacity says all four places are taken and keeps the relay on")
    full.stop()
    mock.inviteErrors = [("denied", "collision")]
    let (collided, _) = fresh()
    check(await until({ collided.inviteURL != nil }) && mock.ops("invite").suffix(2).compactMap { $0["device"] as? String }.count == 2
          && Set(mock.ops("invite").suffix(2).compactMap { $0["device"] as? String }).count == 2,
          "a collision on a new session's first invite: a new device id and QR code")
    collided.stop()
    mock.inviteErrors = []
    let expiring = RelayHost(config)
    var expired: String?
    expiring.onFail = { expired = $0 }
    expiring.start()
    check(await until({ expiring.inviteURL != nil }), "expiry: a new session")
    clock = clock.addingTimeInterval(5 * 3600)
    check(await until({ !expiring.running }) && expired?.contains("만료") == true, "the session ends when it expires")
    mock.tokens = []
    let refused = RelayHost(config)
    var why: String?
    refused.onFail = { why = $0 }
    refused.start()
    check(await until({ !refused.running }) && why?.contains("만들지 못했습니다") == true, "a refused sign-in leaves the relay off")
    var insecure = config
    insecure.base = URL(string: "http://relay.example.test")!
    let plain = RelayHost(insecure)
    let posts = mock.requests.count
    plain.start()
    await pause(0.3)
    check(!plain.running && mock.requests.count == posts, "a non-https platform address is never contacted")
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let shots = CommandLine.arguments.count > 1 ? URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true) : nil
    if let shots = shots { try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true) }
    vector()
    pure()
    Task { @MainActor in
        await relay(shots)
        print(failures == 0 ? "PASS \(passed)" : "FAILED \(failures) of \(passed + failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 120) { print("FAIL timeout"); exit(1) }
    NSApplication.shared.run()
}
