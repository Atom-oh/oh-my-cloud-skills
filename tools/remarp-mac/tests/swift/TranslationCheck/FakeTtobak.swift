import Foundation

/// TTOBAK's side of the control socket, with the replies its protocol defines. It serves each
/// connection on its own thread, as a start may stay open while other requests arrive.
final class FakeTtobak {
    struct State {
        var features = ["interpret_quiet", "interpret_languages", "interpret_captions"]
        var signedIn: Bool? = true
        var recording = false
        var reasons: [String] = []
        var active = false
        var lines: [[String: Any]] = []
        var captions: [String: Any] = [:]
        /// What a start answers and the captions report.
        var session: String? = "one"
        /// Seconds `interpret` takes.
        var startDelay = 0.0
        /// Error codes returned instead of the usual replies.
        var startError: String?, stopErrors: [String] = [], captionsError: String?
        /// `interpret` is never answered.
        var silentStart = false
    }
    let path: String
    private var state = State()
    private var log: [[String: Any]] = []
    /// Stops that named no session, since the start: TTOBAK would end whatever is running.
    private(set) var unnamedStops = 0
    private let lock = NSLock()
    private var listener: Int32 = -1

    init(_ path: String) { self.path = path }

    func edit(_ change: (inout State) -> Void) { lock.lock(); change(&state); lock.unlock() }
    var now: State { lock.lock(); defer { lock.unlock() }; return state }
    var requests: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return log }
    func count(_ action: String) -> Int { requests.filter { $0["action"] as? String == action }.count }
    func reset() { lock.lock(); state = State(); log = []; lock.unlock() }

    func open() -> Bool {
        unlink(path)
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let name = Array(path.utf8)
        guard listener >= 0, name.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: name) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(listener, 16) == 0 else { return false }
        let fd = listener
        Thread.detachNewThread { [weak self] in
            while true {
                let peer = accept(fd, nil, nil)
                guard peer >= 0 else { return }
                Thread.detachNewThread { self?.serve(peer); close(peer) }
            }
        }
        return true
    }
    /// TTOBAK quits: the socket file stays behind and refuses connections.
    func quit() { shutdown(listener, 2); close(listener); listener = -1 }

    private func serve(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var line = Data(), byte: UInt8 = 0
        while recv(fd, &byte, 1, 0) == 1, byte != 0x0A { line.append(byte) }
        guard let request = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let action = request["action"] as? String, request["v"] as? Int == 1,
              let id = request["id"] as? String, let body = answer(action, request) else { return }
        var reply = body
        reply["v"] = 1; reply["id"] = id
        var data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data()
        data.append(0x0A)
        _ = data.withUnsafeBytes { send(fd, $0.baseAddress!, data.count, 0) }
    }

    private func failed(_ code: String) -> [String: Any] { ["ok": false, "error": ["code": code, "message": "The app said \(code)."]] }

    private func answer(_ action: String, _ request: [String: Any]) -> [String: Any]? {
        lock.lock(); log.append(request); let seen = state; lock.unlock()
        switch action {
        case "status":
            let signed: Any = seen.signedIn.map { $0 as Any } ?? NSNull()
            return ["ok": true, "data": [
                "app": ["version": "9.9.9"], "ready": seen.signedIn == true, "signedIn": signed,
                "native": ["recording": seen.recording, "elapsedMs": 0], "features": seen.features,
                "updateBusyReasons": seen.reasons + (seen.active ? ["interpreting"] : []),
                "interpretLanguages": ["source": ["auto", "ko", "en", "ja", "zh"], "target": ["ko", "en", "ja", "zh"]],
            ] as [String: Any]]
        case "interpret":
            if let code = seen.startError { return failed(code) }
            usleep(UInt32(seen.startDelay * 1_000_000))
            edit { $0.active = true }
            if seen.silentStart { usleep(3_000_000); return nil }
            var data: [String: Any] = ["phase": "running"]
            if let session = seen.session { data["session"] = session }
            return ["ok": true, "data": data]
        case "interpret_stop":
            guard let named = request["session"] as? String, !named.isEmpty else {
                lock.lock(); unnamedStops += 1; state.active = false; lock.unlock()
                return ["ok": true, "data": ["phase": "idle"]]
            }
            if let code = seen.stopErrors.first {
                edit { $0.stopErrors.removeFirst() }
                return failed(code)
            }
            guard seen.active, named == seen.session else { return failed("not_interpreting") }
            edit { $0.active = false }
            return ["ok": true, "data": ["phase": "idle", "session": named]]
        case "captions":
            if let code = seen.captionsError { return failed(code) }
            var data: [String: Any] = seen.active ? ["active": true, "seq": 1, "phase": "running", "lines": seen.lines]
                : ["active": false, "phase": "stopped", "lines": [] as [Any]]
            if let session = seen.session { data["session"] = session }
            data.merge(seen.captions) { $1 }
            return ["ok": true, "data": data]
        default: return failed("bad_request")
        }
    }
}
