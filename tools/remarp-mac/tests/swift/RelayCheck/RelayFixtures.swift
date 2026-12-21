import CryptoKit
import Foundation
import Network

typealias R = RelayProtocol

// MARK: Mock relay

/// A Relay v1 gateway on 127.0.0.1 for the checks, built on the phone remote's own HTTP and
/// WebSocket codec. A phone sends its invite once and keeps its resume token across sockets.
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
    var resumeHashes: [String: String] = [:]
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
            resumeHashes[device] = nil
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
        case "phone":
            guard object["sid"] as? String == sid, let device = object["device"] as? String,
                  let token = object["token"] as? String, R.isID(token, bytes: 32) else {
                fail(link, "denied", op, "auth"); return
            }
            if let digest = resumeHashes[device] {
                guard R.inviteHash(token) == digest else { fail(link, "denied", op, "auth"); return }
            } else {
                guard let invite = invites[device], !invite.used, clock.timeIntervalSince(invite.made) <= R.inviteLife,
                      R.inviteHash(object["invite"] as? String ?? "") == invite.hash else {
                    fail(link, "denied", op, "auth", device: device); return
                }
                guard paired.count < R.maxDevices else { fail(link, "limit", op, "capacity", device: device); return }
                invites[device]?.used = true
                paired.append(device)
                resumeHashes[device] = R.inviteHash(token)
            }
            if let old = phones[device], old !== link { send(old, ["op": "replaced"]) }
            link.device = device
            phones[device] = link
            send(link, ["op": "ready", "expiresAt": Int(expires.timeIntervalSince1970)])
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
    let sid: String, device: String, token: String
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
        self.init(url, port: port, resumeToken: old.token)
        sent = old.sent; received = old.received; unacked = old.unacked
    }

    init?(_ url: URL?, port: UInt16, resumeToken: String? = nil) {
        guard let fragment = url?.fragment else { return nil }
        var fields: [String: String] = [:]
        for pair in fragment.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { fields[parts[0]] = parts[1] }
        }
        guard let sid = fields["sid"], let device = fields["device"], let invite = fields["invite"],
              let raw = fields["key"].flatMap(R.data(base64url:)), raw.count == 32 else { return nil }
        self.sid = sid
        self.device = device
        token = resumeToken ?? R.base64url(R.random(32))
        key = SymmetricKey(data: raw)
        task = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/remote/v1/phone")!)
        task.resume()
        var login = ["op": "phone", "sid": sid, "device": device, "token": token]
        if resumeToken == nil { login["invite"] = invite }
        op(login)
        Task { await self.loop() }
    }

    func op(_ object: [String: Any]) {
        var frame = object
        if frame["op"] as? String == "data" { frame["device"] = device }
        task.send(.string(R.json(frame))) { _ in }
    }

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
