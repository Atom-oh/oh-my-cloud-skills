// The phone remote's protocol and server, without the app: the WebSocket handshake and frames,
// tokens, the address policy, commands, the state broadcast, reconnecting with a device key and
// disconnecting a device. The server binds to loopback; the clients are URLSession's own
// WebSocket and HTTP clients. Run by scripts/check.sh: remote-protocol-check loopback
import AppKit

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}
typealias P = RemoteProtocol

// MARK: Pure parts

func pure() {
    check(P.acceptKey("dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", "the RFC 6455 accept key")
    let a = P.token(), b = P.token()
    check(a.count == 22 && a != b && P.looksLikeToken(a), "tokens are 22 random base64url characters")
    check(P.same(a, a) && !P.same(a, b) && !P.same("", "") && !P.same(String(a.dropLast()), a), "tokens compare exactly")
    check(!P.looksLikeToken("../x") && !P.looksLikeToken(""), "a path that is not a token is refused")

    for local in ["127.0.0.1", "10.1.2.3", "172.16.0.1", "172.31.255.1", "192.168.0.10", "169.254.3.3", "::1",
                  "fe80::1%en0", "fd12:3456::1", "::ffff:192.168.1.4", "[::1]"] {
        check(P.isLocal(local), "\(local) is local")
    }
    for remote in ["8.8.8.8", "172.32.0.1", "11.0.0.1", "2001:4860:4860::8888", "::ffff:8.8.8.8", "example.com", ""] {
        check(!P.isLocal(remote), "\(remote) is refused")
    }
    check(P.acceptableHost("192.168.0.5:5000") && P.acceptableHost("127.0.0.1:1") && P.acceptableHost("localhost:9")
          && P.acceptableHost("[::1]:80"), "hosts that are local address literals are accepted")
    check(!P.acceptableHost("127.0.0.1:x;y") && !P.acceptableHost("[::1]:80; z") && !P.acceptableHost("127.0.0.1:"),
          "a Host port that is not digits is refused")
    check(!P.acceptableHost("evil.example:5000") && !P.acceptableHost("8.8.8.8:80") && !P.acceptableHost(nil),
          "a domain or public Host header is refused (DNS rebinding)")
    check(P.sameOrigin(nil, host: "1.2.3.4:5") && P.sameOrigin("http://1.2.3.4:5", host: "1.2.3.4:5")
          && !P.sameOrigin("http://evil.example", host: "1.2.3.4:5"), "a socket from another page's origin is refused")

    check(P.route("/r/\(a)") == .page(a) && P.route("/ws/\(a)?x=1") == .socket(a) && P.route("/next/\(a).jpg?i=3") == .thumbnail(a)
          && P.route("/ping/\(a)") == .ping(a), "routes carry the token")
    check(P.route("/") == .other && P.route("/r/") == .other && P.route("/r/\(a)/x") == .other && P.route("/etc/passwd") == .other,
          "other paths are not routes")

    let headText = "GET /ws/abc HTTP/1.1\r\nHost: 127.0.0.1:9\r\nUpgrade: websocket\r\nConnection: keep-alive, Upgrade\r\n" +
        "Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\nrest"
    let head = Array(headText.utf8)
    if let (request, used) = try? P.parseRequest(head) {
        check(request.method == "GET" && request.path == "/ws/abc" && request.isUpgrade && used == head.count - 4,
              "a request head parses and leaves what follows")
        let answer = P.handshake(request).map { String(decoding: $0, as: UTF8.self) } ?? ""
        check(answer.hasPrefix("HTTP/1.1 101") && answer.contains("Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo="),
              "the handshake answers 101 with the accept key")
    } else { check(false, "a request head parses") }
    do { check(try P.parseRequest(Array("GET / HTTP/1.1\r\nHost: x".utf8)) == nil, "an incomplete head waits for more") }
    catch { check(false, "an incomplete head waits for more") }
    do { _ = try P.parseRequest([UInt8](repeating: 65, count: 9000)); check(false, "an endless head is refused") }
    catch { check(error as? P.HeadError == .tooLarge, "an endless head is refused") }

    // Frames
    let mask: [UInt8] = [1, 2, 3, 4]
    for size in [0, 5, 125, 126, 300, 70_000] {
        let payload = (0..<size).map { UInt8($0 % 251) }
        var buffer = P.encode(.binary, payload, mask: mask)
        let frame = try? P.decode(&buffer, limit: 100_000)
        check(frame?.payload == payload && frame?.opcode == 2 && buffer.isEmpty, "a masked \(size)-byte frame round-trips")
    }
    var partial = Array(P.encode(.text, Array("hello".utf8), mask: mask).prefix(4))
    check((try? P.decode(&partial)) == .some(nil) && partial.count == 4, "a partial frame waits for more")
    var unmasked = P.encode(.text, Array("x".utf8))
    do { _ = try P.decode(&unmasked); check(false, "an unmasked client frame is refused") }
    catch { check(error as? P.FrameError == .unmasked, "an unmasked client frame is refused") }
    var big = P.encode(.text, [UInt8](repeating: 0, count: 70_000), mask: mask)
    do { _ = try P.decode(&big); check(false, "a frame over the limit is refused") }
    catch { check(error as? P.FrameError == .tooLarge, "a frame over the limit is refused") }
    var longPing = P.encode(.ping, [UInt8](repeating: 0, count: 126), mask: mask)
    check((try? P.decode(&longPing)) == nil, "a control frame over 125 bytes is refused")

    var assembler = P.Assembler()
    let first = P.Frame(fin: false, opcode: 1, payload: Array("{\"type\":".utf8))
    let ping = P.Frame(fin: true, opcode: 9, payload: [7])
    let last = P.Frame(fin: true, opcode: 0, payload: Array("\"command\",\"command\":\"next\"}".utf8))
    let out1 = try? assembler.add(first), out2 = try? assembler.add(ping), out3 = try? assembler.add(last)
    check(out1 == .some(nil) && out2 == .ping([7]), "a ping between fragments passes through")
    if case .text(let text)?? = out3 { check(P.command(from: text) == .next, "fragments join into one command") }
    else { check(false, "fragments join into one command") }

    for command in P.Command.allCases {
        check(P.command(from: "{\"type\":\"command\",\"command\":\"\(command.rawValue)\"}") == command, "command \(command.rawValue) decodes")
    }
    check(P.command(from: "{\"type\":\"command\",\"command\":\"rm\"}") == nil && P.command(from: "next") == nil
          && P.command(from: "{\"command\":\"next\"}") == nil, "anything else is not a command")
    check(P.deviceName("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)") == "iPhone" &&
          P.deviceName("Mozilla/5.0 (Linux; Android 14)") == "Android" && P.deviceName(nil) == "브라우저", "device names")
    var state = RemoteState(); state.index = 2; state.notes = "<b>x</b>\n↓"
    let message = state.message()
    let decoded = (try? JSONSerialization.jsonObject(with: Data(message.utf8))) as? [String: Any]
    check(decoded?["type"] as? String == "state" && decoded?["index"] as? Int == 2 && decoded?["notes"] as? String == "<b>x</b>\n↓",
          "the state message carries the card as JSON text")
    check(decoded?["hasCard"] == nil, "a state without a keyword card says nothing about one, as older Macs sent it")
    state.hasCard = true; state.notes = "핵심"
    let keyed = (try? JSONSerialization.jsonObject(with: Data(state.message().utf8))) as? [String: Any]
    check(keyed?["hasCard"] as? Bool == true && keyed?["notes"] as? String == "핵심", "a keyword card is flagged so the phone shows it in place of the notes")
    let policy = P.pagePolicy(host: "192.168.0.5:5000")
    check(policy.contains("connect-src 'self' ws://192.168.0.5:5000;") && !policy.contains("ws:;"), "the page may open a socket only to its own server")
    check(P.response(401, "Unauthorized").starts(with: Array("HTTP/1.1 401 Unauthorized\r\n".utf8)) &&
          String(decoding: P.response(200, "OK"), as: UTF8.self).contains("Cache-Control: no-store"), "responses are not cached")
}

// MARK: The server on loopback

/// One long-lived receive loop per socket feeds an inbox: a receive() abandoned on a timeout
/// would otherwise swallow the next message.
@MainActor final class Client {
    let task: URLSessionWebSocketTask
    var welcome: String?
    private var inbox: [[String: Any]] = []
    private var done = false
    init(_ url: URL, origin: String? = nil) {
        var request = URLRequest(url: url)
        if let origin = origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        task = URLSession.shared.webSocketTask(with: request)
        task.resume()
        let task = self.task
        Task { @MainActor [weak self] in
            while let message = try? await task.receive() {
                guard case .string(let text) = message,
                      let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { continue }
                self?.inbox.append(object)
            }
            self?.done = true
        }
    }
    /// The next JSON message whose type is `type`, or nil on close or after `timeout`.
    func next(_ type: String, timeout: Double = 3, where ok: ([String: Any]) -> Bool = { _ in true }) async -> [String: Any]? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            while !inbox.isEmpty {
                let object = inbox.removeFirst()
                if object["type"] as? String == "welcome" { welcome = object["key"] as? String }
                if object["type"] as? String == type && ok(object) { return object }
            }
            if done { return nil }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return nil
    }
    func send(_ command: String) async {
        try? await task.send(.string("{\"type\":\"command\",\"command\":\"\(command)\"}"))
    }
}

func status(_ url: URL, headers: [String: String] = [:]) async -> Int {
    var request = URLRequest(url: url)
    for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
    let response = try? await URLSession.shared.data(for: request)
    return (response?.1 as? HTTPURLResponse)?.statusCode ?? -1
}

@MainActor func server() async {
    let server = RemoteServer()
    var commands: [P.Command] = []
    server.onCommand = { commands.append($0) }
    do { try server.start(.loopback) } catch { check(false, "the server starts (\(error))"); return }
    for _ in 0..<50 where server.port == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
    guard let port = server.port else { check(false, "the server listens"); return }
    let base = "http://127.0.0.1:\(port)"
    func ws(_ token: String) -> URL { URL(string: "ws://127.0.0.1:\(port)/ws/\(token)")! }
    let pairing = server.pairing

    check(await status(URL(string: "\(base)/r/\(pairing)")!) == 200, "the page opens with the pairing token")
    check(await status(URL(string: "\(base)/r/\(P.token())")!) == 401, "a wrong token gets 401")
    let root = await status(URL(string: "\(base)/")!), bare = await status(URL(string: "\(base)/r/")!)
    check(root == 404 && bare == 404, "no token, no page")
    check(await status(URL(string: "\(base)/ping/\(pairing)")!) == 204, "ping answers for a valid token")
    check(await status(URL(string: "\(base)/next/\(pairing).jpg")!) == 404, "no thumbnail yet")
    server.thumbnail = (2, Data([0xff, 0xd8, 0xff]))
    let right = await status(URL(string: "\(base)/next/\(pairing).jpg?i=2")!), wrong = await status(URL(string: "\(base)/next/\(pairing).jpg?i=1")!)
    check(right == 200 && wrong == 404, "a thumbnail is served only for the slide it shows")
    server.thumbnail = nil
    check(await status(URL(string: "\(base)/next/\(P.token()).jpg")!) == 401, "thumbnails need the token")
    check(await status(URL(string: "\(base)/r/\(pairing)")!, headers: ["Host": "evil.example"]) == 421, "a rebound Host is refused")

    // A wrong token never upgrades.
    let stranger = Client(ws(P.token()))
    check(await stranger.next("state", timeout: 1.5) == nil && stranger.welcome == nil, "a socket with a wrong token is refused")
    let crossSite = Client(ws(pairing), origin: "http://evil.example")
    check(await crossSite.next("welcome", timeout: 1.5) == nil, "a socket from another origin is refused")

    var state = RemoteState(); state.total = 3; state.title = "하나"; state.notes = "노트↓다음"
    server.broadcast(state)
    let phone = Client(ws(pairing))
    let hello = await phone.next("state")
    check(phone.welcome != nil && phone.welcome != pairing, "joining hands out a device key")
    check(hello?["title"] as? String == "하나" && hello?["notes"] as? String == "노트↓다음", "a new device gets the current card")
    check(server.connectedDevices.count == 1 && server.connectedDevices.first?.name == "iPhone", "the device is listed")

    await phone.send("next"); await phone.send("prev"); await phone.send("first"); await phone.send("blackout"); await phone.send("bogus")
    for _ in 0..<40 where commands.count < 4 { try? await Task.sleep(nanoseconds: 50_000_000) }
    check(commands == [.next, .prev, .first, .blackout], "commands arrive in order; unknown ones are ignored (\(commands))")

    let tablet = Client(ws(pairing))
    _ = await tablet.next("state")
    state.index = 1; state.title = "둘"
    server.broadcast(state)
    let a = await phone.next("state"), b = await tablet.next("state")
    check(a?["index"] as? Int == 1 && b?["index"] as? Int == 1, "a change reaches every device")
    server.broadcast(state)
    check(await phone.next("state", timeout: 1) == nil, "an unchanged card is not sent again")
    state.elapsed = 42; server.broadcast(state)
    check(await phone.next("state", timeout: 1) == nil, "the elapsed time alone is not a change")
    state.paused = true; server.broadcast(state)
    check(await phone.next("state")?["elapsed"] as? Int == 42, "pausing is, and carries the time")

    // Reconnect: a reload or a lost Wi-Fi moment comes back with the device key.
    guard let key = phone.welcome else { check(false, "device key"); return }
    let plain = await status(URL(string: "\(base)/ws/\(key)")!)
    check(plain == 400 && server.connectedDevices.count == 2, "a GET without an upgrade leaves the device's socket alone")
    state.title = "다시"; server.broadcast(state)
    check(await phone.next("state")?["title"] as? String == "다시", "and the device still gets the card")
    phone.task.cancel(with: .goingAway, reason: nil)
    for _ in 0..<40 where server.connectedDevices.count != 1 { try? await Task.sleep(nanoseconds: 50_000_000) }
    check(server.connectedDevices.count == 1, "a device that leaves drops off the list")
    let back = Client(ws(key))
    let again = await back.next("state")
    check(again?["index"] as? Int == 1 && back.welcome == key, "the device reconnects with its key and gets the card")
    check(server.devices.count == 2 && server.connectedDevices.count == 2, "reconnecting does not add a device")
    let twin = Client(ws(key))
    _ = await twin.next("state")
    _ = await back.next("none", timeout: 1.5)
    check(server.connectedDevices.count == 2 && back.task.closeCode.rawValue == Int(RemoteServer.replacedCode),
          "a second socket with the same key replaces the first, which is told so (\(back.task.closeCode.rawValue))")

    // Disconnect: the key stops working and the QR code changes; the other device stays.
    server.disconnect(key: key)
    _ = await twin.next("none", timeout: 1.5)
    check(twin.task.closeCode.rawValue == Int(RemoteServer.revokedCode), "the device hears it was disconnected (\(twin.task.closeCode.rawValue))")
    check(server.pairing != pairing, "the pairing token changes")
    let oldCode = await status(URL(string: "\(base)/r/\(pairing)")!), oldKey = await status(URL(string: "\(base)/ping/\(key)")!)
    check(oldCode == 401 && oldKey == 401, "the old QR code and the revoked key are refused")
    let revoked = Client(ws(key))
    check(await revoked.next("welcome", timeout: 1.5) == nil, "the revoked key cannot reconnect")
    state.index = 2; server.broadcast(state)
    check(await tablet.next("state", where: { $0["index"] as? Int == 2 }) != nil, "the other device keeps working")

    // A fifth device is refused while four are connected.
    let spare = Client(ws(server.pairing))
    _ = await spare.next("state")
    guard let spareKey = spare.welcome, let tabletKey = tablet.welcome else { check(false, "device keys"); return }
    spare.task.cancel(with: .goingAway, reason: nil)
    for _ in 0..<40 where server.connectedDevices.count != 1 { try? await Task.sleep(nanoseconds: 50_000_000) }
    server.maxDevices = 1
    let rejoin = Client(ws(spareKey))
    check(await rejoin.next("welcome", timeout: 1.5) == nil && server.connectedDevices.count == 1,
          "a device that left cannot rejoin while the others fill the limit")
    let rejoinPing = await status(URL(string: "\(base)/ping/\(spareKey)")!)
    check(rejoinPing == 503, "and its ping says the limit is reached (\(rejoinPing))")
    let tabletAgain = Client(ws(tabletKey))
    check(await tabletAgain.next("welcome", timeout: 1.5) != nil && server.connectedDevices.count == 1,
          "a connected device may still replace its own socket at the limit")
    let extra = Client(ws(server.pairing))
    check(await extra.next("welcome", timeout: 1.5) == nil, "more devices than allowed are refused")
    let busy = await status(URL(string: "\(base)/ping/\(server.pairing)")!)
    check(busy == 503, "ping tells a new device the limit is reached (\(busy))")

    server.stop()
    _ = await tabletAgain.next("none", timeout: 1.5)
    check(tabletAgain.task.closeCode.rawValue == Int(RemoteServer.endedCode), "stopping tells the device the session ended")
    check(await status(URL(string: "\(base)/ping/\(server.pairing)")!) == -1, "nothing listens after stop")

    // Turning only the remote off (리모컨 끄기, the panel closed) says so, not that the talk ended.
    let off = RemoteServer()
    do { try off.start(.loopback) } catch { check(false, "a second server starts (\(error))"); return }
    for _ in 0..<50 where off.port == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
    guard let offPort = off.port else { check(false, "the second server listens"); return }
    let offPhone = Client(URL(string: "ws://127.0.0.1:\(offPort)/ws/\(off.pairing)")!)
    check(await offPhone.next("welcome", timeout: 1.5) != nil, "a device joins the second server")
    off.stop(ended: false)
    _ = await offPhone.next("none", timeout: 1.5)
    check(offPhone.task.closeCode.rawValue == Int(RemoteServer.offCode), "turning the remote off tells the device the remote is off")
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    pure()
    Task { @MainActor in
        await server()
        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("FAIL timeout"); exit(1) }
    NSApplication.shared.run()
}
