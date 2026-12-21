import CryptoKit
import Foundation

/// The Mac side of the internet relay (Relay v1). Off unless the presenter chooses it, and only
/// with a platform sign-in. The Mac makes one outgoing WSS connection; it opens no port, so the
/// local listener stays local. Everything a phone sees or sends is sealed end to end
/// (`RelayProtocol`); the relay forwards boxes it cannot read.
///
/// Pairing: each QR code carries a fresh device id, a one-time invite and a key. The Mac gives
/// the relay only the invite's hash; the phone presents the invite itself once to pair, so the
/// relay can admit one phone within 120 seconds, but it never sees the key. A device counts as
/// connected only after its sealed hello opens, which proves the phone
/// holds the key: the relay alone cannot add a device to the list.
@MainActor final class RelayHost: RemoteLink {
    struct Config {
        /// The platform API (`Settings.platformBaseURL`): https, or loopback http in checks.
        var base: URL
        /// The platform ID token; `true` asks for a refreshed one after a 401.
        var token: @MainActor (_ fresh: Bool) async throws -> String
        var send: (URLRequest) async throws -> (Data, HTTPURLResponse)
        var socket: (URL) -> URLSessionWebSocketTask = RelayHost.sockets()
        var now: () -> Date = { Date() }
        /// Keepalive, as the contract asks: every 45 seconds both ways.
        var ping: TimeInterval = 45
        /// Seconds without any frame before the socket counts as gone and is reopened.
        var silence: TimeInterval = 100
        /// A new invite (and QR code) shortly before the relay's 120 seconds run out.
        var inviteRenew: TimeInterval = 110
        var tick: TimeInterval = 1
        /// Mac→phone data frames per second. The relay allows 40 frames a second per session,
        /// phones' frames included; a preview for four phones is paced instead of refused.
        var rate = 16
        /// Exponential backoff with jitter (half to all of the step), capped at 30 seconds.
        var retry: (Int) -> TimeInterval = { attempt in
            min(30, pow(2, Double(max(0, attempt - 1)))) * Double.random(in: 0.5...1)
        }
        /// Retries after the first login, in a row without `ready`, before the relay gives up and says so.
        var maxAttempts = 10
        /// Seconds to wait for `ready` after the host op, and for `invited` after an invite.
        var answerTimeout: TimeInterval = 10

        init(base: URL, token: @escaping @MainActor (_ fresh: Bool) async throws -> String,
             send: @escaping (URLRequest) async throws -> (Data, HTTPURLResponse)) {
            self.base = base; self.token = token; self.send = send
        }
    }

    enum Phase: Equatable { case off, creating, connecting, ready, ended }

    final class Peer {
        let device: String
        let key: SymmetricKey
        var name = "휴대폰"
        let since: Date
        var online = false
        /// A sealed hello opened: the phone holds the key.
        var verified = false
        var sent: UInt64 = 0
        var inbox = RelayProtocol.Inbox()
        var thumbSent = -1
        var live: Bool { online && verified }
        init(device: String, key: SymmetricKey, since: Date) { self.device = device; self.key = key; self.since = since }
    }

    struct Invite {
        let device: String
        let invite: String
        let key: String
        let made: Date
        var acknowledged = false
    }

    let config: Config
    private(set) var phase: Phase = .off
    private(set) var session: RelayProtocol.Session?
    private(set) var pending: Invite?
    private var peers: [String: Peer] = [:]
    private var order: [String] = []
    private var socket: URLSessionWebSocketTask?
    private var generation = 0
    private var attempts = 0
    private var loginSent: TimeInterval = 0, inviteSent: TimeInterval = 0
    /// Relay errors by code/request/reason, and old-format errors without request or reason.
    private(set) var errorLog: [String] = []
    private var timer: Timer?
    /// Keepalive runs on uptime, so a change of the wall clock cannot drop or stall the socket.
    private var lastHeard: TimeInterval = 0, lastPing: TimeInterval = 0
    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var lastState: RemoteState?, lastCompared: RemoteState?
    private enum Kind: Equatable { case state, thumb(Int) }
    private struct Outgoing { let device: String; let kind: Kind; let text: String }
    /// Sealed only when sent, so seqs go out in order however long a frame waits.
    private var outbox: [Outgoing] = []
    /// Write completions in the last second and writes not yet completed: the relay counts
    /// frames when they arrive, so a frame queued in URLSession still counts.
    private var sentTimes: [TimeInterval] = [], inFlight = 0, pumpScheduled = false
    /// Busy answers since the last `invited`. The first four delay the next resend with a backoff;
    /// later ones do not, and the 10 s resend in housekeep() goes on. Not reset on renewal.
    private var inviteBusy = 0
    private var thumbGeneration = 0
    /// Frames the Mac refused, by reason, and relay error codes: what the checks count.
    private(set) var dropped: [String: Int] = [:]
    private(set) var errors: [String: Int] = [:]
    private(set) var commandsRun = 0
    private(set) var connects = 0

    var onCommand: ((RemoteProtocol.Command) -> Void)?
    var onChange: (() -> Void)?
    var onFail: ((String?) -> Void)?
    var thumbnail: (index: Int, jpeg: Data)? { didSet { thumbGeneration += 1 } }
    var thumbnailLimit: Int? { RelayProtocol.thumbnailLimit }

    init(_ config: Config) { self.config = config }

    /// One ephemeral session for every relay socket: no cookies, no credential store.
    private nonisolated static let socketSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()

    nonisolated static func sockets() -> (URL) -> URLSessionWebSocketTask {
        { url in
            let task = socketSession.webSocketTask(with: url)
            task.maximumMessageSize = 1 << 20
            return task
        }
    }

    var running: Bool { phase != .off && phase != .ended }

    /// The QR code, once the relay has taken the current invite.
    var inviteURL: URL? {
        guard phase == .ready, let session = session, let invite = pending, invite.acknowledged else { return nil }
        return RelayProtocol.inviteURL(session.phoneURL, sid: session.sid, device: invite.device, invite: invite.invite, key: invite.key)
    }

    var listedDevices: [RemoteServer.Device] {
        order.compactMap { peers[$0] }.map { peer in
            let live = peer.online && peer.verified
            return RemoteServer.Device(key: peer.device, name: peer.name, address: live ? "인터넷" : "인터넷 · 오프라인",
                                       since: peer.since, connected: live)
        }
    }

    var connectedDevices: [RemoteServer.Device] { listedDevices.filter(\.connected) }

    // MARK: Session

    func start() {
        guard phase == .off else { return }
        guard RelayProtocol.secureAPI(config.base) else {
            phase = .ended; onFail?("플랫폼 주소가 https가 아니어서 인터넷 중계를 켤 수 없습니다."); return
        }
        phase = .creating
        Task { await create() }
    }

    private func request(_ method: String, _ path: String, token: String, body: Data?) -> URLRequest {
        var request = URLRequest(url: config.base.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.setValue(token, forHTTPHeaderField: "X-Remarp-Token")
        let digest = SHA256.hash(data: body ?? Data()).map { String(format: "%02x", $0) }.joined()
        request.setValue(digest, forHTTPHeaderField: "x-amz-content-sha256")
        return request
    }

    /// A platform request with the account's token, retried once with a fresh token after a 401.
    private func authorized(_ method: String, _ path: String, body: Data?) async throws -> (Data, HTTPURLResponse) {
        var result = try await config.send(request(method, path, token: try await config.token(false), body: body))
        if result.1.statusCode == 401 {
            result = try await config.send(request(method, path, token: try await config.token(true), body: body))
        }
        return result
    }

    private func create() async {
        do {
            let (data, response) = try await authorized("POST", "api/v1/remote/sessions", body: Data("{}".utf8))
            guard response.statusCode == 201, let made = RelayProtocol.session(data) else { throw URLError(.badServerResponse) }
            // Turned off while the request was out: the relay session must not outlive it.
            guard phase == .creating else { delete(made); return }
            session = made
            connect()
        } catch {
            guard phase == .creating else { return }
            phase = .ended
            onFail?("인터넷 중계 세션을 만들지 못했습니다. 로그인 상태와 네트워크를 확인하세요.")
            onChange?()
        }
    }

    private func connect() {
        guard let session = session, phase == .creating || phase == .connecting else { return }
        generation += 1
        let mine = generation
        let task = config.socket(session.wsURL)
        socket = task
        phase = .connecting
        connects += 1
        lastHeard = uptime; lastPing = uptime
        task.resume()
        loginSent = uptime
        send(["op": "host", "sid": session.sid, "token": session.hostToken])
        if timer == nil {
            // Common modes: keepalive and invite renewal go on while a menu or sheet is open.
            let timer = Timer(timeInterval: config.tick, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.housekeep() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        Task { await receive(task, mine) }
    }

    private func receive(_ task: URLSessionWebSocketTask, _ mine: Int) async {
        while mine == generation {
            do {
                let message = try await task.receive()
                // A frame an abandoned socket had buffered: the state it belongs to is gone.
                guard mine == generation else { count("old socket"); return }
                lastHeard = uptime
                if case .string(let text) = message { handle(text) } else { count("invalid") }
            } catch {
                guard mine == generation else { return }
                lost()
                return
            }
        }
    }

    /// The socket dropped: reopen it with the same host token. Device keys and sequence numbers
    /// carry on, so a phone sees one continuous session.
    private func lost() {
        guard phase == .connecting || phase == .ready else { return }
        generation += 1
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        phase = .connecting
        for peer in peers.values { peer.online = false; peer.verified = false }
        outbox.removeAll(); inFlight = 0
        attempts += 1
        guard attempts <= config.maxAttempts else {
            terminal("인터넷 중계에 연결하지 못했습니다. 네트워크를 확인하고 리모컨을 다시 켜세요."); return
        }
        onFail?("인터넷 중계에 다시 연결하는 중입니다…")
        onChange?()
        let mine = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + config.retry(attempts)) { [weak self] in
            guard let self = self, self.generation == mine, self.phase == .connecting else { return }
            self.connect()
        }
    }

    @discardableResult
    func expireIfNeeded() -> Bool {
        guard running, let session, config.now() >= session.expiresAt else { return false }
        terminal("인터넷 중계 세션이 만료되었습니다. 리모컨을 다시 켜세요.")
        return true
    }

    private func housekeep() {
        guard running, session != nil, !expireIfNeeded() else { return }
        let now = config.now()
        if socket != nil, uptime - lastHeard > config.silence { lost(); return }
        // No ready in time: a new socket, with backoff, rather than a long silence.
        if phase == .connecting, socket != nil, uptime - loginSent > config.answerTimeout { lost(); return }
        guard phase == .ready else { return }
        if let invite = pending, !invite.acknowledged, uptime - inviteSent > config.answerTimeout {
            inviteSent = uptime
            send(["op": "invite", "device": invite.device, "hash": RelayProtocol.inviteHash(invite.invite)])
        }
        if uptime - lastPing >= config.ping { lastPing = uptime; send(["op": "ping"]) }
        if let invite = pending, now.timeIntervalSince(invite.made) >= config.inviteRenew { makeInvite() }
    }

    /// Drop the socket and open a new one for the same session, as after a lost connection.
    /// Anything the old socket still delivers is ignored.
    func reconnect() { lost() }

    /// Turn the relay off: the relay is told to end, phones get `ended`, keys are forgotten.
    /// The relay protocol has one `end`, so turning only the remote off looks the same to a phone.
    func stop(ended: Bool) { stop() }

    func stop() {
        guard running else { return }
        let wasReady = phase == .ready
        phase = .ended
        timer?.invalidate(); timer = nil
        if wasReady {
            send(["op": "end"])
            let mine = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self = self, self.generation == mine else { return }
                self.closeSocket()
            }
        } else {
            closeSocket()
        }
        forget()
        onChange?()
    }

    private func terminal(_ text: String) {
        guard running else { return }
        phase = .ended
        timer?.invalidate(); timer = nil
        closeSocket()
        forget()
        onFail?(text)
        onChange?()
    }

    private func forget() {
        if let session { delete(session) }
        session = nil
        peers.removeAll(); order.removeAll(); pending = nil; outbox.removeAll()
        lastState = nil; lastCompared = nil
        thumbnail = nil
    }

    private func closeSocket() {
        generation += 1
        inFlight = 0
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
    }

    private func delete(_ session: RelayProtocol.Session) {
        Task { _ = try? await self.authorized("DELETE", "api/v1/remote/sessions/\(session.sid)", body: nil) }
    }

    // MARK: Relay frames

    private func send(_ object: [String: Any]) {
        socket?.send(.string(RelayProtocol.json(object))) { _ in }
    }

    private func count(_ reason: String) { dropped[reason, default: 0] += 1 }

    private func changed() { onChange?() }

    func handle(_ text: String) {
        guard !expireIfNeeded() else { return }
        guard let object = RelayProtocol.object(text), let op = object["op"] as? String else { count("invalid"); return }
        guard running else {
            // Turned off: frames still arriving before the socket closes (a command the relay
            // admitted before the end, its data delivered late) do nothing.
            switch op {
            case "ended": count("ended after stop"); closeSocket()
            case "data": count("data after stop")
            default: count("after end")
            }
            return
        }
        let device = object["device"] as? String
        switch op {
        case "ready":
            ready(object["devices"] as? [String])
        case "invited":
            if let device = device, pending?.device == device { pending?.acknowledged = true; inviteBusy = 0; changed() }
        case "joined":
            guard let device = device else { count("invalid"); return }
            if let peer = peers[device] {
                // Connected again once a sealed message from it opens (its hello follows its ready).
                peer.online = true
                peer.verified = false
            } else if pending?.device == device {
                promote()
            } else {
                // Not a device this Mac made a key for.
                count("unknown")
                send(["op": "revoke", "device": device])
            }
            changed()
        case "left":
            if let device = device, let peer = peers[device] { peer.online = false; peer.verified = false; changed() }
        case "data":
            data(object)
        case "revoked":
            // Our own revokes have already removed the peer. One the relay revoked on its own
            // is forgotten here too, key and queue, and the QR code changes as on a disconnect.
            if let device = object["device"] as? String, peers[device] != nil {
                peers[device] = nil
                order.removeAll { $0 == device }
                outbox.removeAll { $0.device == device }
                makeInvite()
            }
            changed()
        case "ended":
            terminal("중계 서버가 세션을 끝냈습니다. 리모컨을 다시 켜세요.")
        case "replaced":
            terminal("다른 연결이 이 중계 세션을 이어받았습니다. 리모컨을 다시 켜세요.")
        case "ping":
            send(["op": "pong"])
        case "pong":
            break
        case "error":
            failure(object)
        default:
            count("invalid")
        }
    }

    private func ready(_ listed: [String]?) {
        phase = .ready
        attempts = 0
        onFail?(nil)
        // The relay's list is the truth about pairings: a device it forgot is gone here too, and
        // one this Mac never made a key for is revoked. A ready without the list changes no pairing.
        if let listed = listed {
            for device in order where !listed.contains(device) { peers[device] = nil }
            order.removeAll { peers[$0] == nil }
            for device in listed where peers[device] == nil {
                if pending?.device == device { promote(renew: false) } else { send(["op": "revoke", "device": device]) }
            }
        } else {
            count("ready without devices")
        }
        if let invite = pending, config.now().timeIntervalSince(invite.made) < config.inviteRenew {
            pending?.acknowledged = false
            inviteSent = uptime
            send(["op": "invite", "device": invite.device, "hash": RelayProtocol.inviteHash(invite.invite)])
        } else {
            makeInvite()
        }
        changed()
    }

    /// The phone of the current QR code paired: it gets the key, the next phone a new QR code.
    private func promote(renew: Bool = true) {
        guard let invite = pending, let raw = RelayProtocol.data(base64url: invite.key) else { return }
        let peer = Peer(device: invite.device, key: SymmetricKey(data: raw), since: config.now())
        peer.online = true
        peers[invite.device] = peer
        order.append(invite.device)
        pending = nil
        if renew { makeInvite() }
    }

    private func makeInvite() {
        // The relay counts an unused invite toward the four devices until it expires: withdraw
        // it first, or renewing with three phones paired would be refused.
        if let old = pending { send(["op": "revoke", "device": old.device]) }
        pending = nil
        guard phase == .ready, peers.count < RelayProtocol.maxDevices else { changed(); return }
        let invite = Invite(device: RelayProtocol.base64url(RelayProtocol.random(16)),
                            invite: RelayProtocol.base64url(RelayProtocol.random(32)),
                            key: RelayProtocol.base64url(RelayProtocol.random(32)), made: config.now())
        pending = invite
        inviteSent = uptime
        send(["op": "invite", "device": invite.device, "hash": RelayProtocol.inviteHash(invite.invite)])
        changed()
    }

    /// `{op:"error",code,request,reason,device?,seq?}`: handled by what it answers. An error
    /// about another device, an old invite or a late frame never ends the session or changes
    /// the QR code; an error without request and reason (an older relay) reopens the socket while
    /// logging in and is only recorded once ready.
    private func failure(_ object: [String: Any]) {
        let code = object["code"] as? String ?? ""
        let request = object["request"] as? String, reason = object["reason"] as? String
        let device = object["device"] as? String
        errors[code, default: 0] += 1
        errorLog.append([code, request ?? "-", reason ?? "-"].joined(separator: "/"))
        guard let request = request, let reason = reason else {
            // An old relay's error cannot say what it refers to. While logging in it can only
            // be the login: try a new socket with backoff. Otherwise record it and go on.
            count("ambiguous")
            if phase == .connecting { lost() }
            return
        }
        switch (code, request, reason) {
        case ("offline", "data", _):
            // A frame for a phone that has gone (or was revoked meanwhile): drop its queue only.
            if let device = device {
                outbox.removeAll { $0.device == device }
                if let peer = peers[device] { peer.online = false; peer.verified = false; changed() }
            }
        case ("denied", "invite", "collision"):
            if let device = device, pending?.device == device { pending = nil; makeInvite() } else { count("stale") }
        case ("denied", "host", _):
            terminal("중계 서버가 로그인을 거부했습니다. 플랫폼에 다시 로그인한 뒤 리모컨을 켜세요.")
        case ("limit", "invite", "capacity"):
            if let device = device, pending?.device == device || device.isEmpty {
                pending = nil
                onFail?("휴대폰은 \(RelayProtocol.maxDevices)대까지 연결할 수 있습니다. 하나를 끊으면 새 QR 코드가 나옵니다.")
                changed()
            } else { count("stale") }
        case ("limit", "host", _):
            // Busy (rate, contention, service): a new socket after a jittered backoff. Once ready,
            // a late or repeated answer to the login leaves the working socket alone.
            count("busy")
            if phase == .connecting { lost() }
        case ("limit", "invite", _):
            // Busy while taking the invite: ask again after a growing backoff, a few times.
            count("busy")
            inviteBusy += 1
            if inviteBusy <= 4 { inviteSent = uptime - config.answerTimeout + config.retry(inviteBusy) }
        case ("limit", _, _):
            count("busy")
        default:
            // invalid, or denied for a frame about something gone: record it only.
            count(code == "invalid" ? "invalid" : "ignored")
        }
    }

    private func data(_ object: [String: Any]) {
        guard let device = object["device"] as? String, let peer = peers[device], let session = session else { count("unknown"); return }
        guard let seq = RelayProtocol.sequence(object["seq"]), let box = object["box"] as? String else { count("invalid"); return }
        switch peer.inbox.open(seq: seq, box: box, key: peer.key, sid: session.sid, device: device) {
        case .drop(let reason):
            count(reason.rawValue)
        case .accept(let plain):
            let message = RelayProtocol.message(plain, seq: seq)
            var hello = false
            if case .hello(let agent)? = message { hello = true; peer.name = RemoteProtocol.deviceName(agent) }
            // A box that opens proves the phone holds the key, whatever it says. A hello (sent
            // after each connect and when the Mac comes back) gets the card and picture again.
            if !peer.live || hello {
                peer.online = true
                peer.verified = true
                if hello { peer.thumbSent = -1 }
                deliver(to: peer)
                changed()
            }
            switch message {
            case .hello?:
                break
            case .command(let command, let id)?:
                guard peer.inbox.firstTime(id) else { count("duplicate"); return }
                // The card and onChange above call out; check again that the session is still on
                // and this phone still holds its place before the command reaches the presenter.
                guard running, peers[device] === peer else { count("unknown"); return }
                commandsRun += 1
                onCommand?(command)
            case nil:
                count("json")
            }
        }
    }

    // MARK: To the phones

    private func seal(_ text: String, to peer: Peer) {
        guard phase == .ready, let session = session else { return }
        let seq = peer.sent + 1
        peer.sent = seq
        guard let box = RelayProtocol.seal(Data(text.utf8), key: peer.key,
                                           aad: RelayProtocol.aad(sid: session.sid, device: peer.device, direction: .macToPhone, seq: seq))
        else { return }
        guard let socket = socket else { return }
        inFlight += 1
        let mine = generation
        socket.send(.string(RelayProtocol.json(["op": "data", "device": peer.device, "seq": seq, "box": box]))) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self, self.generation == mine else { return }
                self.inFlight -= 1
                self.sentTimes.append(ProcessInfo.processInfo.systemUptime)
                self.pump()
            }
        }
    }

    /// The state card first, then the picture it names, once per picture.
    private func deliver(to peer: Peer, state: Bool = true) {
        guard let current = lastState else { return }
        if state { enqueue(RelayProtocol.stateText(current), to: peer, kind: .state) }
        guard peer.thumbSent != thumbGeneration, let picture = thumbnail, current.nextThumb == picture.index,
              let parts = RelayProtocol.thumbnailParts(index: picture.index, jpeg: picture.jpeg) else { return }
        peer.thumbSent = thumbGeneration
        for part in parts { enqueue(part, to: peer, kind: .thumb(thumbGeneration)) }
    }

    private func enqueue(_ text: String, to peer: Peer, kind: Kind) {
        // A newer card replaces one still waiting; chunks of an older picture are dropped when sent.
        if kind == .state { outbox.removeAll { $0.device == peer.device && $0.kind == .state } }
        outbox.append(Outgoing(device: peer.device, kind: kind, text: text))
        pump()
    }

    /// At most `rate` frames in any second (a sliding window, so no burst at a window edge).
    private func pump() {
        guard phase == .ready, !expireIfNeeded() else { outbox.removeAll(); return }
        let now = uptime
        sentTimes.removeAll { now - $0 >= 1 }
        while !outbox.isEmpty && sentTimes.count + inFlight < config.rate {
            let next = outbox.removeFirst()
            guard let peer = peers[next.device], peer.live else { continue }
            if case .thumb(let made) = next.kind, made != thumbGeneration { continue }
            seal(next.text, to: peer)
        }
        // Waiting on completions: each one pumps again.
        guard !outbox.isEmpty, !pumpScheduled, inFlight == 0, let oldest = sentTimes.first else { return }
        pumpScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, oldest + 1 - now)) { [weak self] in
            self?.pumpScheduled = false
            self?.pump()
        }
    }

    func broadcast(_ state: RemoteState) {
        guard running, !expireIfNeeded() else { return }
        var compared = state
        compared.elapsed = 0
        // The phone runs the clock itself; a change of the elapsed seconds alone is not news.
        let news = compared != lastCompared
        lastCompared = compared
        lastState = state
        for device in order {
            guard let peer = peers[device], peer.live else { continue }
            deliver(to: peer, state: news)
        }
    }

    func disconnect(key: String) {
        guard peers[key] != nil else { return }
        peers[key] = nil
        order.removeAll { $0 == key }
        send(["op": "revoke", "device": key])
        // Like the local server: the QR code on screen changes too.
        makeInvite()
        changed()
    }
}
