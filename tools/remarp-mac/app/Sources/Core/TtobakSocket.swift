import Foundation

/// TTOBAK's local control socket: one request line per connection, one reply line back. Only this
/// macOS user can reach it. Requests and replies are never logged.
struct TtobakSocket {
    static let bundleID = "click.atomai.ttobak.mac"
    private static let replyLimit = 64 * 1024

    var path = NSHomeDirectory() + "/Library/Application Support/ttobak/control.sock"

    func send(_ request: Data, timeout: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(with: Result { try exchange(request, timeout: timeout) })
            }
        }
    }

    /// Blocks for the reply, at most `timeout`. The connection stays open until then: TTOBAK
    /// checks who is asking after it accepts, and drops a request whose sender has gone.
    func exchange(_ request: Data, timeout: TimeInterval) throws -> Data {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TranslationProblem.noAnswer }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        try connect(fd)

        var sent = 0
        while sent < request.count {
            try wait(fd, SO_SNDTIMEO, until: deadline)
            let count = request.withUnsafeBytes { Darwin.send(fd, $0.baseAddress! + sent, request.count - sent, 0) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw TranslationProblem.noAnswer }
            sent += count
        }
        var reply = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while !reply.contains(0x0A) {
            try wait(fd, SO_RCVTIMEO, until: deadline)
            let count = recv(fd, &buffer, buffer.count, 0)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0, reply.count + count <= Self.replyLimit else { throw TranslationProblem.noAnswer }
            if count == 0 { break }
            reply.append(contentsOf: buffer[..<count])
        }
        guard !reply.isEmpty else { throw TranslationProblem.noAnswer }
        return reply
    }

    private func connect(_ fd: Int32) throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let name = Array(path.utf8)
        // The address holds a short path and its terminating zero.
        guard name.count < MemoryLayout.size(ofValue: address.sun_path) else { throw TranslationProblem.notRunning }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: name) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        // No socket file, or one a closed TTOBAK left behind.
        guard result == 0 else { throw TranslationProblem.notRunning }
        var user = uid_t.max, group = gid_t.max
        guard getpeereid(fd, &user, &group) == 0, user == getuid() else { throw TranslationProblem.notRunning }
    }

    private func wait(_ fd: Int32, _ option: Int32, until deadline: TimeInterval) throws {
        let left = deadline - ProcessInfo.processInfo.systemUptime
        guard left > 0 else { throw TranslationProblem.noAnswer }
        // A zero timeout would mean no timeout.
        var time = timeval(tv_sec: Int(left), tv_usec: 0)
        time.tv_usec = .init(max((left - floor(left)) * 1_000_000, 1000))
        setsockopt(fd, SOL_SOCKET, option, &time, socklen_t(MemoryLayout<timeval>.size))
    }
}
