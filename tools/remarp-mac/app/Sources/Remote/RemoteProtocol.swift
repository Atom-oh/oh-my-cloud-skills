import CryptoKit
import Darwin
import Foundation
import Security

/// The phone remote's wire format: a small HTTP/1.1 request reader, the RFC 6455 handshake and
/// frame codec, session tokens, the local-address policy, and the JSON messages. Pure code so the
/// checks can exercise it without a network.
enum RemoteProtocol {
    /// Requests larger than this before the blank line are refused.
    static let maxRequestHead = 8192
    /// A single WebSocket message from a phone is a short command; anything larger is refused.
    static let maxMessage = 64 * 1024

    // MARK: Tokens

    /// 128 random bits, base64url without padding (22 characters).
    static func token() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            bytes = bytes.map { _ in UInt8.random(in: 0...255, using: &rng) }
        }
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Compare a presented token with a secret in time that depends only on their lengths.
    static func same(_ given: String, _ secret: String) -> Bool {
        let a = Array(given.utf8), b = Array(secret.utf8)
        guard a.count == b.count, !b.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    /// Tokens are base64url; anything else in the path is not a token.
    static func looksLikeToken(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 64 && text.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 95
        }
    }

    // MARK: Addresses

    /// Whether a peer address belongs to this Mac or the local network: loopback, private IPv4
    /// (10/8, 172.16/12, 192.168/16), link-local (169.254/16, fe80::/10), IPv6 unique local
    /// (fc00::/7) and IPv4-mapped forms of these. Anything routable on the internet is refused.
    static func isLocal(_ address: String) -> Bool {
        var text = address
        if let zone = text.firstIndex(of: "%") { text = String(text[..<zone]) }
        if text.hasPrefix("[") && text.hasSuffix("]") { text = String(text.dropFirst().dropLast()) }
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 { return isLocalV4(UInt32(bigEndian: v4.s_addr)) }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, text, &v6) == 1 else { return false }
        let b = withUnsafeBytes(of: v6) { Array($0) }
        if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }               // ::1
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff {           // ::ffff:a.b.c.d
            return isLocalV4(UInt32(b[12]) << 24 | UInt32(b[13]) << 16 | UInt32(b[14]) << 8 | UInt32(b[15]))
        }
        if b[0] == 0xfe && (b[1] & 0xc0) == 0x80 { return true }                           // fe80::/10
        return (b[0] & 0xfe) == 0xfc                                                       // fc00::/7
    }

    private static func isLocalV4(_ a: UInt32) -> Bool {
        let first = a >> 24, second = (a >> 16) & 0xff
        return first == 127 || first == 10 || (first == 172 && (16...31).contains(second)) ||
            (first == 192 && second == 168) || (first == 169 && second == 254)
    }

    /// The Mac's own addresses a phone on the same network can reach: private IPv4 addresses on
    /// broadcast interfaces that are up, Wi-Fi/Ethernet (en*) first.
    static func lanAddresses() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var found: [(String, String)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            guard let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0,
                  flags & IFF_POINTOPOINT == 0 else { continue } // not a VPN tunnel
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            let ip = String(cString: host), name = String(cString: entry.pointee.ifa_name)
            if isLocal(ip) && !ip.hasPrefix("127.") && !ip.hasPrefix("169.254.") { found.append((name, ip)) }
        }
        return found.sorted { ($0.0.hasPrefix("en") ? 0 : 1, $0.0) < ($1.0.hasPrefix("en") ? 0 : 1, $1.0) }.map { $0.1 }
    }

    // MARK: HTTP

    struct Request: Equatable {
        var method: String
        var path: String
        var headers: [String: String]
        func header(_ name: String) -> String? { headers[name.lowercased()] }
        var isUpgrade: Bool {
            header("upgrade")?.lowercased() == "websocket" &&
                (header("connection")?.lowercased().split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == "upgrade" } ?? false)
        }
    }

    enum HeadError: Error { case tooLarge, malformed }

    /// The request head and how many bytes it used, or nil while the blank line has not arrived.
    static func parseRequest(_ bytes: [UInt8]) throws -> (Request, Int)? {
        let end: Int? = bytes.count < 4 ? nil : (0...(bytes.count - 4)).first {
            bytes[$0] == 13 && bytes[$0 + 1] == 10 && bytes[$0 + 2] == 13 && bytes[$0 + 3] == 10
        }
        guard let end = end else {
            if bytes.count > maxRequestHead { throw HeadError.tooLarge }
            return nil
        }
        guard end + 4 <= maxRequestHead, let text = String(bytes: bytes[0..<end], encoding: .utf8) else {
            throw end + 4 > maxRequestHead ? HeadError.tooLarge : HeadError.malformed
        }
        var lines = text.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard start.count == 3, start[2].hasPrefix("HTTP/1.") else { throw HeadError.malformed }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { throw HeadError.malformed }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return (Request(method: String(start[0]), path: String(start[1]), headers: headers), end + 4)
    }

    /// Where a request goes. Every route carries the token in its path.
    enum Route: Equatable {
        case page(String), socket(String), thumbnail(String), ping(String), other
    }

    /// The value of `name` in the path's query string.
    static func query(_ path: String, _ name: String) -> String? {
        URLComponents(string: path)?.queryItems?.first { $0.name == name }?.value
    }

    static func route(_ path: String) -> Route {
        let bare = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let parts = bare.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0].isEmpty else { return .other }
        let token = parts[2]
        switch parts[1] {
        case "r" where looksLikeToken(token): return .page(token)
        case "ws" where looksLikeToken(token): return .socket(token)
        case "ping" where looksLikeToken(token): return .ping(token)
        case "next" where token.hasSuffix(".jpg") && looksLikeToken(String(token.dropLast(4))):
            return .thumbnail(String(token.dropLast(4)))
        default: return .other
        }
    }

    /// The Host header must name an address literal or localhost, never a domain: a page on
    /// another site that rebinds its domain to this Mac is refused before the token is checked.
    static func acceptableHost(_ host: String?) -> Bool {
        guard var host = host, !host.isEmpty else { return false }
        // An optional port, digits only, so the header can be written back into the page policy.
        func port(_ rest: Substring) -> Bool {
            rest.isEmpty || (rest.first == ":" && rest.count >= 2 && rest.count <= 6 && rest.dropFirst().allSatisfy(\.isASCII) &&
                             rest.dropFirst().allSatisfy(\.isNumber))
        }
        if host.hasPrefix("[") {
            guard let close = host.firstIndex(of: "]") else { return false }
            return isLocal(String(host[...close])) && port(host[host.index(after: close)...])
        }
        if let colon = host.lastIndex(of: ":") {
            guard port(host[colon...]) else { return false }
            host = String(host[..<colon])
        }
        return host == "localhost" || isLocal(host)
    }

    /// A browser's Origin on the WebSocket upgrade must be this server's own page.
    static func sameOrigin(_ origin: String?, host: String?) -> Bool {
        // Non-browser clients send no Origin. The token is then the only guard, as it is for
        // every route; never weaken the token check on the strength of this one.
        guard let origin = origin else { return true }
        guard let host = host else { return false }
        return origin == "http://" + host
    }

    static func response(_ status: Int, _ reason: String, type: String = "text/plain; charset=utf-8",
                         body: [UInt8] = [], extra: [String] = []) -> [UInt8] {
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        let fixed = ["Content-Type: \(type)", "Content-Length: \(body.count)", "Cache-Control: no-store",
                     "Referrer-Policy: no-referrer", "X-Content-Type-Options: nosniff", "Connection: close"]
        for line in fixed + extra { head += line + "\r\n" }
        return Array((head + "\r\n").utf8) + body
    }

    /// Content-Security-Policy for the phone page: its own inline script and style, images and
    /// a socket back to this server, nothing else. `host` has passed `acceptableHost` (an address
    /// literal with its port), so it names the socket's origin exactly; older Safari does not let
    /// 'self' cover ws:.
    static func pagePolicy(host: String) -> String {
        "Content-Security-Policy: default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; " +
            "img-src 'self'; media-src data:; connect-src 'self' ws://\(host); base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    }

    // MARK: WebSocket

    static func acceptKey(_ key: String) -> String {
        Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
    }

    static func handshake(_ request: Request) -> [UInt8]? {
        guard request.method == "GET", request.isUpgrade, request.header("sec-websocket-version") == "13",
              let key = request.header("sec-websocket-key"), Data(base64Encoded: key)?.count == 16 else { return nil }
        let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" +
            "Sec-WebSocket-Accept: \(acceptKey(key))\r\n\r\n"
        return Array(head.utf8)
    }

    enum Opcode: UInt8 { case continuation = 0, text = 1, binary = 2, close = 8, ping = 9, pong = 10 }

    struct Frame: Equatable {
        var fin: Bool
        var opcode: UInt8
        var payload: [UInt8]
    }

    enum FrameError: Error, Equatable { case unmasked, tooLarge, reserved, badControl }

    /// One frame; a server sends unmasked frames, a client (and the checks) pass a mask.
    static func encode(_ opcode: Opcode, _ payload: [UInt8], fin: Bool = true, mask: [UInt8]? = nil) -> [UInt8] {
        var out: [UInt8] = [(fin ? 0x80 : 0) | opcode.rawValue]
        let flag: UInt8 = mask == nil ? 0 : 0x80
        if payload.count < 126 { out.append(flag | UInt8(payload.count)) }
        else if payload.count <= 0xffff { out += [flag | 126, UInt8(payload.count >> 8), UInt8(payload.count & 0xff)] }
        else { out.append(flag | 127); for shift in stride(from: 56, through: 0, by: -8) { out.append(UInt8((UInt64(payload.count) >> UInt64(shift)) & 0xff)) } }
        if let mask = mask {
            out += mask
            out += payload.enumerated().map { $0.element ^ mask[$0.offset % 4] }
        } else {
            out += payload
        }
        return out
    }

    static func close(_ code: UInt16, _ reason: String = "") -> [UInt8] {
        encode(.close, [UInt8(code >> 8), UInt8(code & 0xff)] + Array(reason.utf8.prefix(120)))
    }

    /// Take one complete frame from the front of `buffer`. Frames from a client must be masked.
    static func decode(_ buffer: inout [UInt8], requireMask: Bool = true, limit: Int = maxMessage) throws -> Frame? {
        guard buffer.count >= 2 else { return nil }
        let b0 = buffer[0], b1 = buffer[1]
        guard b0 & 0x70 == 0 else { throw FrameError.reserved }
        let opcode = b0 & 0x0f, masked = b1 & 0x80 != 0
        if requireMask && !masked { throw FrameError.unmasked }
        var length = UInt64(b1 & 0x7f), offset = 2
        if length == 126 {
            guard buffer.count >= 4 else { return nil }
            length = UInt64(buffer[2]) << 8 | UInt64(buffer[3]); offset = 4
        } else if length == 127 {
            guard buffer.count >= 10 else { return nil }
            length = buffer[2..<10].reduce(0) { $0 << 8 | UInt64($1) }; offset = 10
        }
        if opcode >= 8 && (length > 125 || b0 & 0x80 == 0) { throw FrameError.badControl }
        guard length <= UInt64(limit) else { throw FrameError.tooLarge }
        let maskBytes = masked ? 4 : 0
        guard buffer.count >= offset + maskBytes + Int(length) else { return nil }
        let mask = masked ? Array(buffer[offset..<offset + 4]) : []
        let start = offset + maskBytes
        var payload = Array(buffer[start..<start + Int(length)])
        if masked { for i in payload.indices { payload[i] ^= mask[i % 4] } }
        buffer.removeFirst(start + Int(length))
        return Frame(fin: b0 & 0x80 != 0, opcode: opcode, payload: payload)
    }

    /// Joins fragmented data frames; control frames pass through between fragments.
    struct Assembler {
        private var opcode: UInt8?
        private var parts: [UInt8] = []
        enum Output: Equatable { case text(String), binary([UInt8]), close(UInt16?), ping([UInt8]), pong }

        mutating func add(_ frame: Frame, limit: Int = maxMessage) throws -> Output? {
            switch frame.opcode {
            case Opcode.close.rawValue:
                let code = frame.payload.count >= 2 ? UInt16(frame.payload[0]) << 8 | UInt16(frame.payload[1]) : nil
                return .close(code)
            case Opcode.ping.rawValue: return .ping(frame.payload)
            case Opcode.pong.rawValue: return .pong
            case Opcode.text.rawValue, Opcode.binary.rawValue:
                guard opcode == nil else { throw FrameError.badControl }
                opcode = frame.opcode; parts = frame.payload
            case Opcode.continuation.rawValue:
                guard opcode != nil else { throw FrameError.badControl }
                parts += frame.payload
            default: throw FrameError.reserved
            }
            guard parts.count <= limit else { throw FrameError.tooLarge }
            guard frame.fin, let kind = opcode else { return nil }
            defer { opcode = nil; parts = [] }
            if kind == Opcode.binary.rawValue { return .binary(parts) }
            guard let text = String(bytes: parts, encoding: .utf8) else { throw FrameError.badControl }
            return .text(text)
        }
    }

    // MARK: Messages

    /// What a phone can ask for. Each maps to the same action as a key in the presenter window.
    enum Command: String, CaseIterable { case next, prev, first, blackout, pause }

    static func command(from text: String) -> Command? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["type"] as? String == "command", let name = object["command"] as? String else { return nil }
        return Command(rawValue: name)
    }

    /// A short name for the device list, from the browser's User-Agent.
    static func deviceName(_ agent: String?) -> String {
        let agent = agent ?? ""
        for (needle, name) in [("iPhone", "iPhone"), ("iPad", "iPad"), ("Android", "Android"), ("Macintosh", "Mac"), ("Windows", "Windows")]
            where agent.contains(needle) { return name }
        return "브라우저"
    }
}

/// The presenter card a phone shows; sent whenever something on it changes.
struct RemoteState: Codable, Equatable {
    /// The existing card format also works on the hosted relay page before Play.
    static let waiting = RemoteState(title: "연결됨 · Mac에서 발표 시작을 기다리는 중", paused: true)

    var deck = ""
    var index = 0
    var total = 0
    var title = ""
    var notes = ""
    var hasCard: Bool?
    /// ↓ presses so far on this slide and whether ↓ still has a step (nil when the deck does not say).
    var step: Int?
    var more: Bool?
    var cue = ""
    var nextIndex = -1
    var nextTitle = ""
    /// The slide whose thumbnail /next/<token>.jpg serves now, or nil.
    var nextThumb: Int?
    var elapsed = 0
    var paused = false
    var blackout = false

    func message() -> String {
        var object = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(self))) as? [String: Any] ?? [:]
        object["type"] = "state"
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
