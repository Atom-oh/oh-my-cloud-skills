import Foundation
import Network

/// The phone remote's server: plain HTTP for the page and a WebSocket for commands and state,
/// on one TCP port of this Mac. It only answers peers on this Mac or the local network, every
/// route needs a token, and nothing is relayed anywhere else.
///
/// Tokens: the pairing token in the QR code lets a new device join; joining hands it a device key
/// it uses to reconnect. Disconnecting a device revokes its key and replaces the pairing token,
/// so the old QR code no longer works; other devices keep their keys.
@MainActor final class RemoteServer {
    enum Bind { case lan, loopback }

    struct Device: Equatable {
        let key: String
        var name: String
        var address: String
        var since: Date
        var connected: Bool
    }

    /// Close codes the phone page understands: the session ended, this device was disconnected,
    /// or another tab came in with this device's key. The page stops reconnecting on each.
    static let endedCode: UInt16 = 4000, revokedCode: UInt16 = 4001, replacedCode: UInt16 = 4002, offCode: UInt16 = 4003

    private(set) var pairing = RemoteProtocol.token()
    private(set) var port: UInt16?
    private(set) var devices: [Device] = []
    var maxDevices = 4
    /// Seconds without any frame (pongs included) before a socket counts as gone.
    var idleLimit: TimeInterval = 25
    /// Seconds a connection may take to send its request head.
    var headLimit: TimeInterval = 10
    var page: String = RemotePage.html
    /// A command from a connected device.
    var onCommand: ((RemoteProtocol.Command) -> Void)?
    /// Devices, the pairing token or the listener changed.
    var onChange: (() -> Void)?
    /// The listener could not start or is waiting; the text says why. nil once it is ready.
    var onFail: ((String?) -> Void)?
    /// The JPEG `/next/<token>.jpg?i=<slide>` serves, and the slide it shows. A request for
    /// another slide (the Mac moved on meanwhile) gets 404, never a picture of the wrong slide.
    var thumbnail: (index: Int, jpeg: Data)?

    private var listener: NWListener?
    private var links: [ObjectIdentifier: Link] = [:]
    private var lastState: String?, lastCompared: RemoteState?
    private var pinger: Timer?
    private(set) var running = false

    /// Touched only on the main queue, where the listener and every connection run.
    final class Link: @unchecked Sendable {
        let connection: NWConnection
        let address: String
        var buffer: [UInt8] = []
        var assembler = RemoteProtocol.Assembler()
        var key: String?
        var upgraded = false
        var closing = false
        var lastSeen = Date()
        init(_ connection: NWConnection, address: String) { self.connection = connection; self.address = address }
    }

    func start(_ bind: Bind = .lan, port: UInt16 = 0) throws {
        guard listener == nil else { return }
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        parameters.allowLocalEndpointReuse = true
        let chosen = NWEndpoint.Port(rawValue: port) ?? .any
        if bind == .loopback {
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: chosen)
        } else {
            // Wi-Fi and Ethernet only: not a VPN tunnel (an "other" interface) or cellular.
            parameters.prohibitedInterfaceTypes = [.cellular, .other]
        }
        let listener = bind == .loopback ? try NWListener(using: parameters) : try NWListener(using: parameters, on: chosen)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.listenerChanged(state) }
        }
        running = true
        listener.start(queue: .main)
        let timer = Timer(timeInterval: 8, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.keepAlive() } }
        RunLoop.main.add(timer, forMode: .common)
        pinger = timer
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            port = listener?.port?.rawValue
            onFail?(nil) // a warning from a moment of .waiting no longer applies
            onChange?()
        case .waiting(let error), .failed(let error):
            onFail?(Self.explain(error))
            // The listener failed: only the remote stops, the presentation goes on.
            if case .failed = state { stop(ended: false) }
        default: break
        }
    }

    /// The listener's error in the presenter's words. A refusal by macOS usually means the
    /// Local Network permission or the firewall.
    static func explain(_ error: NWError) -> String {
        switch error {
        case .posix(let code) where code == .EPERM || code == .EACCES:
            return "macOS가 로컬 네트워크 연결을 막았습니다. 시스템 설정 ▸ 개인정보 보호 및 보안 ▸ 로컬 네트워크에서 Slidory를 허용하세요."
        case .posix(let code) where code == .EADDRINUSE:
            return "포트를 열지 못했습니다. 다시 시도하세요."
        default:
            return "리모컨 서버를 열지 못했습니다 (\(error.localizedDescription))."
        }
    }

    /// Close every socket with a reason the page shows, then the listener. `ended` false: only the
    /// remote was turned off (리모컨 끄기, the panel closed) and the presentation goes on.
    func stop(ended: Bool) {
        guard running else { return }
        running = false
        pinger?.invalidate(); pinger = nil
        for link in links.values {
            // A plain HTTP request still being read gets no WebSocket close frame, just the end of the connection.
            if link.upgraded { close(link, code: ended ? Self.endedCode : Self.offCode, reason: ended ? "ended" : "off") } else { link.connection.cancel() }
        }
        links = [:]
        listener?.cancel(); listener = nil
        port = nil
        devices = []
        lastState = nil
        lastCompared = nil
        thumbnail = nil
        onChange?()
    }

    var connectedDevices: [Device] { devices.filter(\.connected) }
    /// No room for another device to join.
    var full: Bool { connectedDevices.count >= maxDevices }

    /// Disconnect a device for good: its key stops working and the QR code changes.
    func disconnect(key: String) {
        guard let index = devices.firstIndex(where: { $0.key == key }) else { return }
        devices.remove(at: index)
        for link in links.values where link.key == key { close(link, code: Self.revokedCode, reason: "revoked") }
        pairing = RemoteProtocol.token()
        onChange?()
    }

    /// Send the card to every device whose card differs; a new device gets it on joining.
    /// The elapsed time alone is no change: the page counts it on, and pausing is a change.
    func broadcast(_ state: RemoteState) {
        var compared = state
        compared.elapsed = 0
        let message = state.message()
        lastState = message // a device that joins later gets the current time
        guard compared != lastCompared else { return }
        lastCompared = compared
        for link in links.values where link.upgraded && !link.closing { send(link, text: message) }
    }

    // MARK: Tokens

    enum Credential: Equatable { case pairing, device(String) }

    func credential(_ token: String) -> Credential? {
        var found: Credential?
        // Check every secret so the time taken does not say which one was close.
        if RemoteProtocol.same(token, pairing) { found = .pairing }
        for device in devices where RemoteProtocol.same(token, device.key) { found = .device(device.key) }
        return found
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        guard running, case .hostPort(let host, _) = connection.endpoint else { connection.cancel(); return }
        let address = Self.text(host)
        guard RemoteProtocol.isLocal(address), links.count < 32 else { connection.cancel(); return }
        let link = Link(connection, address: address)
        links[ObjectIdentifier(link)] = link
        connection.stateUpdateHandler = { [weak self, weak link] state in
            MainActor.assumeIsolated {
                guard let self = self, let link = link else { return }
                switch state {
                case .failed, .cancelled: self.drop(link)
                default: break
                }
            }
        }
        connection.start(queue: .main)
        receive(link)
    }

    static func text(_ host: NWEndpoint.Host) -> String {
        switch host {
        case .ipv4(let address): return "\(address)"
        case .ipv6(let address): return "\(address)"
        case .name(let name, _): return name
        @unknown default: return ""
        }
    }

    private func receive(_ link: Link) {
        link.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak link] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self = self, let link = link, !link.closing else { return }
                if let data = data, !data.isEmpty {
                    link.buffer += data
                    link.lastSeen = Date()
                    self.process(link)
                }
                if complete || error != nil { link.connection.cancel(); return }
                if !link.closing { self.receive(link) }
            }
        }
    }

    private func process(_ link: Link) {
        if !link.upgraded {
            do {
                guard let (request, used) = try RemoteProtocol.parseRequest(link.buffer) else { return }
                link.buffer.removeFirst(used)
                handle(request, on: link)
            } catch {
                respond(link, RemoteProtocol.response(400, "Bad Request"))
                return
            }
        }
        while link.upgraded && !link.closing {
            do {
                guard let frame = try RemoteProtocol.decode(&link.buffer) else { return }
                guard let message = try link.assembler.add(frame) else { continue }
                switch message {
                case .text(let text):
                    if let command = RemoteProtocol.command(from: text) { onCommand?(command) }
                case .ping(let payload): send(link, RemoteProtocol.encode(.pong, payload))
                case .close: close(link, code: 1000, reason: "")
                case .pong, .binary: break
                }
            } catch RemoteProtocol.FrameError.tooLarge {
                close(link, code: 1009, reason: "too large")
            } catch {
                close(link, code: 1002, reason: "protocol")
            }
        }
    }

    private func handle(_ request: RemoteProtocol.Request, on link: Link) {
        guard request.method == "GET" else { respond(link, RemoteProtocol.response(405, "Method Not Allowed")); return }
        guard RemoteProtocol.acceptableHost(request.header("host")) else {
            respond(link, RemoteProtocol.response(421, "Misdirected Request")); return
        }
        let refused = RemoteProtocol.response(401, "Unauthorized", body: Array("QR 코드를 다시 스캔하세요.".utf8))
        switch RemoteProtocol.route(request.path) {
        case .page(let token):
            guard credential(token) != nil else { respond(link, refused); return }
            respond(link, RemoteProtocol.response(200, "OK", type: "text/html; charset=utf-8", body: Array(page.utf8),
                                                  extra: [RemoteProtocol.pagePolicy(host: request.header("host") ?? "")]))
        case .ping(let token):
            // The page asks why its socket keeps failing: a new device may be over the limit.
            switch credential(token) {
            case nil: respond(link, refused)
            case .pairing? where full: respond(link, RemoteProtocol.response(503, "Service Unavailable"))
            case .device(let key)? where full && !devices.contains(where: { $0.key == key && $0.connected }):
                respond(link, RemoteProtocol.response(503, "Service Unavailable"))
            default: respond(link, RemoteProtocol.response(204, "No Content"))
            }
        case .thumbnail(let token):
            guard credential(token) != nil else { respond(link, refused); return }
            guard let thumbnail = thumbnail, RemoteProtocol.query(request.path, "i") == String(thumbnail.index) else {
                respond(link, RemoteProtocol.response(404, "Not Found")); return
            }
            respond(link, RemoteProtocol.response(200, "OK", type: "image/jpeg", body: Array(thumbnail.jpeg)))
        case .socket(let token):
            guard let credential = credential(token) else { respond(link, refused); return }
            guard RemoteProtocol.sameOrigin(request.header("origin"), host: request.header("host")) else {
                respond(link, RemoteProtocol.response(403, "Forbidden")); return
            }
            // A request that is not a valid upgrade changes nothing, not even the device's live socket.
            guard let answer = RemoteProtocol.handshake(request) else {
                respond(link, RemoteProtocol.response(400, "Bad Request")); return
            }
            let key: String
            switch credential {
            case .device(let existing):
                // Keys of devices that left stay valid, but rejoining counts toward the limit;
                // a device whose socket is live may replace it.
                guard !full || devices.contains(where: { $0.key == existing && $0.connected }) else {
                    respond(link, RemoteProtocol.response(503, "Service Unavailable", body: Array("연결할 수 있는 기기 수를 넘었습니다.".utf8)))
                    return
                }
                key = existing
                // The device came back (a reload, a lost Wi-Fi moment): its old socket is stale.
                // The new link holds the key first, so closing the old one does not flicker the device list.
                link.key = key
                for other in links.values where other !== link && other.key == key { close(other, code: Self.replacedCode, reason: "replaced") }
            case .pairing:
                guard !full else {
                    respond(link, RemoteProtocol.response(503, "Service Unavailable", body: Array("연결할 수 있는 기기 수를 넘었습니다.".utf8)))
                    return
                }
                // Keys of devices that left stay valid for a reconnect; the oldest go first.
                while devices.count >= maxDevices * 4, let gone = devices.firstIndex(where: { !$0.connected }) {
                    devices.remove(at: gone)
                }
                key = RemoteProtocol.token()
                devices.append(Device(key: key, name: RemoteProtocol.deviceName(request.header("user-agent")),
                                      address: link.address, since: Date(), connected: false))
            }
            send(link, answer)
            link.upgraded = true
            link.key = key
            if let i = devices.firstIndex(where: { $0.key == key }) {
                devices[i].connected = true; devices[i].address = link.address
            }
            send(link, text: Self.json(["type": "welcome", "key": key]))
            if let state = lastState { send(link, text: state) }
            onChange?()
        case .other:
            respond(link, RemoteProtocol.response(404, "Not Found"))
        }
    }

    static func json(_ object: [String: Any]) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
    }

    private func keepAlive() {
        let now = Date()
        // A connection that never finishes its request (an idle preconnect) holds a slot; drop it.
        for link in links.values where !link.upgraded && !link.closing && now.timeIntervalSince(link.lastSeen) > headLimit {
            link.closing = true
            link.connection.cancel()
        }
        for link in links.values where link.upgraded && !link.closing {
            if now.timeIntervalSince(link.lastSeen) > idleLimit { close(link, code: 1001, reason: "idle") }
            else {
                // A WebSocket ping keeps the Mac's view of the phone fresh (the browser answers it);
                // the text tick does the same for the page, whose script never sees pings.
                send(link, RemoteProtocol.encode(.ping, []))
                send(link, text: "{\"type\":\"tick\"}")
            }
        }
    }

    private func send(_ link: Link, text: String) { send(link, RemoteProtocol.encode(.text, Array(text.utf8))) }

    private func send(_ link: Link, _ bytes: [UInt8]) {
        link.connection.send(content: Data(bytes), completion: .contentProcessed { _ in })
    }

    /// An HTTP answer, then the connection closes.
    private func respond(_ link: Link, _ bytes: [UInt8]) {
        link.closing = true
        let connection = link.connection
        connection.send(content: Data(bytes), isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func close(_ link: Link, code: UInt16, reason: String) {
        guard !link.closing else { return }
        link.closing = true
        let connection = link.connection
        connection.send(content: Data(RemoteProtocol.close(code, reason)), isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
        markGone(link)
    }

    private func drop(_ link: Link) {
        links.removeValue(forKey: ObjectIdentifier(link))
        markGone(link)
    }

    private func markGone(_ link: Link) {
        guard let key = link.key else { return }
        link.key = nil
        guard !links.values.contains(where: { $0 !== link && $0.key == key && !$0.closing }),
              let i = devices.firstIndex(where: { $0.key == key }), devices[i].connected else { return }
        devices[i].connected = false
        onChange?()
    }
}
