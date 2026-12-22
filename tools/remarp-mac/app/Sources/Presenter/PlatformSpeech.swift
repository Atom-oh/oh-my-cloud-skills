import Foundation

/// A WebSocket to speech recognition.
@MainActor protocol SpeechSocket: AnyObject {
    /// Whether the connection was made, which is not yet success: recognition refuses afterwards.
    var opened: Bool { get }
    func send(_ message: Data)
    func receive() async throws -> Data
    func close()
}

/// Live translation through the platform: it reserves a session and signs an address, the sound
/// then goes from this Mac straight to Amazon Transcribe, and each finished sentence comes back to
/// the platform for translation. The address is a secret; neither it, the sound nor the text is
/// written to disk or to a log here.
@MainActor final class PlatformSpeech: SpeechService {
    struct Account {
        let base: URL
        let token: (_ fresh: Bool) async throws -> String
        let send: (URLRequest) async throws -> (Data, HTTPURLResponse)
    }
    struct Reservation { let id: String, url: URL, seconds: Double }
    /// Seconds.
    struct Timing {
        /// The next session starts this long before the longest one ends.
        var lead = 20.0
        /// Recognition answers several times a second, also in silence. After this long without an
        /// answer the connection is dead.
        var dead = 8.0
        /// How long the last results of a session may take.
        var tail = 2.0
    }

    var timing = Timing()
    /// Nil while signed out.
    private let account: () -> Account?
    private let connect: (URL) -> SpeechSocket
    /// The sessions in use here; the newest one translates.
    private var live: [String] = []
    /// The longest text of one request; the platform tells it in `check`.
    private var longest = 1000
    private var translating = 0

    init(connect: @escaping (URL) -> SpeechSocket, account: @escaping () -> Account?) {
        self.connect = connect
        self.account = account
    }

    // MARK: Requests

    private func request(_ method: String, _ path: String = "", _ body: [String: Any]? = nil, timeout: TimeInterval = 15) async throws -> (Data, Int) {
        guard let account = account() else { throw TranslationProblem.signInRequired }
        let data = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        var request = URLRequest(url: account.base.appendingPathComponent("api/v1/translation" + path))
        request.httpMethod = method
        request.httpBody = data
        request.timeoutInterval = timeout
        if let data {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(sha256Hex(data), forHTTPHeaderField: "x-amz-content-sha256")
        }
        do {
            for fresh in [false, true] {
                request.setValue(try await account.token(fresh), forHTTPHeaderField: "X-Remarp-Token")
                let (reply, response) = try await account.send(request)
                if response.statusCode != 401 || fresh { return (reply, response.statusCode) }
            }
        } catch { throw self.account() == nil ? TranslationProblem.signInRequired : .network }
        throw TranslationProblem.signInRequired
    }

    func check(_ languages: TranslationLanguages) async throws {
        await cleanUp()
        let (reply, status) = try await request("GET")
        guard status == 200 else { throw SpeechAPI.problem(status, reply) }
        if let problem = SpeechAPI.problem(in: reply, for: languages) { throw problem }
        longest = SpeechAPI.longestText(in: reply) ?? longest
    }

    func open(_ languages: TranslationLanguages) async throws -> SpeechSession {
        await cleanUp()
        try Task.checkCancellation()
        return PlatformSpeechSession(self, languages, try await reserve(languages))
    }

    /// Not cancelled with the caller: a session whose id never arrives would stay reserved.
    func reserve(_ languages: TranslationLanguages) async throws -> Reservation {
        let task = Task { () throws -> Reservation in
            let ends = languages.twoWay ? ["source": "auto", "target": "auto"] : ["source": languages.source, "target": languages.target]
            let (reply, status) = try await self.request("POST", "/sessions", ends)
            guard status == 201 else { throw SpeechAPI.problem(status, reply) }
            guard let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any], let id = object["id"] as? String else { throw TranslationProblem.network }
            // Counted from here, so this Mac's clock need not be right.
            let seconds = (object["maxSeconds"] as? NSNumber)?.doubleValue ?? 0
            Settings.translationSessions[id] = Date().timeIntervalSince1970 + max(seconds, 60)
            guard let url = (object["url"] as? String).flatMap(URL.init(string:)), url.scheme == "wss", seconds > 0 else {
                self.release(id)
                throw TranslationProblem.network
            }
            self.live.append(id)
            return Reservation(id: id, url: url, seconds: seconds)
        }
        return try await task.value
    }

    func socket(_ url: URL) -> SpeechSocket { connect(url) }

    // MARK: Ending sessions

    func release(_ id: String) {
        live.removeAll { $0 == id }
        Task { await delete(id) }
    }
    private func delete(_ id: String) async {
        if let (_, status) = try? await request("DELETE", "/sessions/\(id)"), status == 204 { Settings.translationSessions[id] = nil }
    }
    /// A session left behind holds one of the user's two places until its longest time is over.
    func cleanUp() async {
        let now = Date().timeIntervalSince1970
        for (id, end) in Settings.translationSessions where !live.contains(id) {
            if end < now { Settings.translationSessions[id] = nil } else { await delete(id) }
        }
    }

    // MARK: Translation

    func translate(_ text: String, from: String, to: String, previous: [String]) async throws -> String {
        // The platform takes three requests at a time.
        while translating >= 3 { try await Task.sleep(nanoseconds: 50_000_000) }
        translating += 1
        defer { translating -= 1 }
        var out: [String] = []
        for piece in SpeechAPI.pieces(text, longest: longest) { out.append(try await translate(piece, from, to, previous)) }
        return out.joined(separator: " ")
    }

    private func translate(_ text: String, _ from: String, _ to: String, _ previous: [String]) async throws -> String {
        var body: [String: Any] = ["text": text, "source": from, "target": to]
        let context = previous.suffix(2).filter { $0.unicodeScalars.count <= 300 }
        if !context.isEmpty { body["previous"] = context }
        var problem = TranslationProblem.network
        for _ in 0..<2 {
            guard let id = live.last else { throw problem }
            let (reply, status) = try await request("POST", "/sessions/\(id)/translate", body, timeout: 7)
            if status == 200, let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any],
               let translated = object["text"] as? String, !translated.isEmpty { return translated }
            problem = SpeechAPI.problem(status, reply)
            // Once more when it is busy, or when the next session has replaced this one meanwhile.
            guard problem == .busy || (status == 409 && live.last != id) else { throw problem }
        }
        throw problem
    }
}

/// One run of recognition. A platform session has a longest time, so a longer talk moves to the
/// next one while the last results of the one before still arrive.
@MainActor private final class PlatformSpeechSession: SpeechSession {
    let segments: AsyncThrowingStream<SpeechSegment?, Error>
    private let feed: AsyncThrowingStream<SpeechSegment?, Error>.Continuation
    private let speech: PlatformSpeech, languages: TranslationLanguages
    @MainActor private final class Line {
        let id: String, socket: SpeechSocket
        var answered = ProcessInfo.processInfo.systemUptime
        init(_ id: String, _ socket: SpeechSocket) { self.id = id; self.socket = socket }
    }
    private var line: Line?, former: Line?
    private var closed = false
    private var tasks: [Task<Void, Never>] = []

    init(_ speech: PlatformSpeech, _ languages: TranslationLanguages, _ first: PlatformSpeech.Reservation) {
        self.speech = speech
        self.languages = languages
        var feed: AsyncThrowingStream<SpeechSegment?, Error>.Continuation!
        segments = AsyncThrowingStream { feed = $0 }
        self.feed = feed
        begin(first)
    }

    func send(_ audio: Data) { line?.socket.send(SpeechWire.audio(audio)) }

    func close() { finish(nil) }

    private func finish(_ problem: TranslationProblem?) {
        guard !closed else { return }
        closed = true
        for task in tasks { task.cancel() }
        for line in [former, line].compactMap({ $0 }) { drop(line) }
        former = nil
        line = nil
        feed.finish(throwing: problem)
    }

    private func drop(_ line: Line) {
        line.socket.close()
        speech.release(line.id)
    }

    private func begin(_ reservation: PlatformSpeech.Reservation) {
        let new = Line(reservation.id, speech.socket(reservation.url)), old = line
        line = new
        tasks.append(Task { [weak self] in await self?.listen(new) })
        tasks.append(Task { [weak self] in await self?.watch(new) })
        tasks.append(Task { [weak self] in await self?.replace(new, reservation.seconds) })
        guard let old else { return }
        former = old
        old.socket.send(SpeechWire.audio(Data())) // the end of its sound
        tasks.append(Task { [weak self] in
            guard let self else { return }
            await self.pause(self.speech.timing.tail)
            guard !self.closed, self.former === old else { return }
            self.former = nil
            self.drop(old)
        })
    }

    private func listen(_ line: Line) async {
        do {
            while !closed {
                let heard = try SpeechWire.segments(await line.socket.receive())
                guard !closed else { return }
                line.answered = ProcessInfo.processInfo.systemUptime
                feed.yield(nil)
                for segment in heard { feed.yield(segment) }
            }
        } catch {
            // The former line closes after its last results.
            guard !closed, line === self.line else { return }
            finish(error as? TranslationProblem ?? (line.socket.opened ? .network : .blocked))
        }
    }

    private func watch(_ line: Line) async {
        while !closed && self.line === line {
            await pause(speech.timing.dead / 4)
            guard !closed, self.line === line else { return }
            if ProcessInfo.processInfo.systemUptime - line.answered > speech.timing.dead {
                finish(line.socket.opened ? .network : .blocked)
            }
        }
    }

    /// Before the longest time is over, the next session takes over the sound. When there is none
    /// to be had, this one ends and the reason shows when the app connects again.
    private func replace(_ line: Line, _ seconds: Double) async {
        let lead = min(speech.timing.lead, seconds / 2)
        await pause(seconds - lead)
        guard !closed, self.line === line else { return }
        if let next = try? await speech.reserve(languages) {
            guard !closed, self.line === line else { speech.release(next.id); return }
            begin(next)
        } else {
            await pause(lead - min(2, lead / 2))
            if !closed && self.line === line { finish(nil) }
        }
    }

    private func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000)) }
}

/// The real socket, with a session of its own: no cookies, cache or stored credentials.
@MainActor final class WebSpeechSocket: NSObject, SpeechSocket, URLSessionWebSocketDelegate {
    private(set) var opened = false
    private var session: URLSession!, task: URLSessionWebSocketTask!

    init(_ url: URL) {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
        task = session.webSocketTask(with: url)
        task.maximumMessageSize = 1 << 20
        task.resume()
    }

    // The session holds its delegate until it is invalidated.
    func close() { task.cancel(with: .normalClosure, reason: nil); session.finishTasksAndInvalidate() }
    func send(_ message: Data) { task.send(.data(message)) { _ in } } // `receive` reports the failure
    func receive() async throws -> Data {
        switch try await task.receive() {
        case .data(let data): return data
        case .string(let text): return Data(text.utf8)
        @unknown default: return Data()
        }
    }
    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        MainActor.assumeIsolated { opened = true }
    }
}
