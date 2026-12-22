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
        /// How long the next connection waits for a pause in the speech before it takes over anyway.
        var patience = 10.0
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

    func line(_ reservation: Reservation) -> SpeechLine { TranscribeLine(reservation.id, connect(reservation.url)) }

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

/// One connection to a recognizer, whichever it is: what the hand-over needs to know of it.
@MainActor protocol SpeechLine: AnyObject {
    /// The platform session it belongs to.
    var id: String { get }
    /// Whether the connection was made; a refusal can still follow.
    var opened: Bool { get }
    func send(_ audio: Data)
    /// No more sound comes: finish the last sentence.
    func finish()
    /// The next answer, often without words. Throws at the end.
    func receive() async throws -> [SpeechSegment]
    func close()
}

@MainActor final class TranscribeLine: SpeechLine {
    let id: String
    private let socket: SpeechSocket
    init(_ id: String, _ socket: SpeechSocket) { self.id = id; self.socket = socket }
    var opened: Bool { socket.opened }
    func send(_ audio: Data) { socket.send(SpeechWire.audio(audio)) }
    func finish() { socket.send(SpeechWire.audio(Data())) }
    func receive() async throws -> [SpeechSegment] { try SpeechWire.segments(await socket.receive()) }
    func close() { socket.close() }
}

/// One run of recognition, over one connection after another. The next connection is made while the
/// current one still listens, and hears silence until it answers. Then it takes over at a pause:
/// each sentence goes to one of the two, so none is lost or captioned twice, and what the new one
/// hears waits for the last words of the old one.
@MainActor private final class PlatformSpeechSession: SpeechSession {
    let segments: AsyncThrowingStream<SpeechSegment?, Error>
    private let feed: AsyncThrowingStream<SpeechSegment?, Error>.Continuation
    private let speech: PlatformSpeech, languages: TranslationLanguages
    @MainActor private final class Leg {
        let line: SpeechLine
        var answers = 0, answered = ProcessInfo.processInfo.systemUptime
        init(_ line: SpeechLine) { self.line = line }
    }
    /// The one that hears the speech, the one that waits to, and the one whose last words are due.
    private var current: Leg?, next: Leg?, former: Leg?
    /// What `current` heard while `former` was not done.
    private var held: [SpeechSegment] = []
    private var pauses = SpeechPauses()
    /// `next` takes over at this time even without a pause.
    private var latest = TimeInterval.infinity
    private var closed = false
    private var tasks: [Task<Void, Never>] = []
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(_ speech: PlatformSpeech, _ languages: TranslationLanguages, _ first: PlatformSpeech.Reservation) {
        self.speech = speech
        self.languages = languages
        var feed: AsyncThrowingStream<SpeechSegment?, Error>.Continuation!
        segments = AsyncThrowingStream { feed = $0 }
        self.feed = feed
        begin(first)
    }

    func send(_ audio: Data) {
        let pause = pauses.add(audio)
        current?.line.send(audio)
        guard let next else { return }
        if next.answers > 0 && former == nil && (pause || now >= latest) { handOver(to: next) }
        else { next.line.send(Data(count: audio.count)) }
    }

    func close() { end(nil) }

    private func end(_ problem: TranslationProblem?) {
        guard !closed else { return }
        closed = true
        for task in tasks { task.cancel() }
        for leg in [former, current, next].compactMap({ $0 }) { drop(leg) }
        former = nil
        current = nil
        next = nil
        for segment in held { feed.yield(segment) }
        held = []
        feed.finish(throwing: problem)
    }

    private func drop(_ leg: Leg) {
        leg.line.close()
        speech.release(leg.line.id)
    }

    private func begin(_ reservation: PlatformSpeech.Reservation) {
        let leg = Leg(speech.line(reservation))
        if current == nil { current = leg } else {
            next = leg
            latest = now + speech.timing.patience
        }
        tasks.append(Task { [weak self] in await self?.listen(leg) })
        tasks.append(Task { [weak self] in await self?.watch(leg) })
        tasks.append(Task { [weak self] in await self?.replace(leg, reservation.seconds) })
    }

    private func handOver(to leg: Leg) {
        guard let old = current else { return }
        former = old
        current = leg
        next = nil
        old.line.finish()
        tasks.append(Task { [weak self] in
            guard let self else { return }
            await self.pause(self.speech.timing.tail)
            self.retire(old)
        })
    }

    /// The old one has said its last words, or has had its time for them.
    private func retire(_ leg: Leg) {
        guard !closed, former === leg else { return }
        former = nil
        drop(leg)
        for segment in held { feed.yield(segment) }
        held = []
    }

    private func listen(_ leg: Leg) async {
        do {
            while !closed {
                let heard = try await leg.line.receive()
                guard !closed, leg === current || leg === next || leg === former else { return }
                leg.answers += 1
                leg.answered = now
                if leg === next { continue } // it heard only silence
                feed.yield(nil)
                if leg === current && former != nil { held += heard } else { for segment in heard { feed.yield(segment) } }
            }
        } catch { lost(leg, error as? TranslationProblem ?? (leg.line.opened ? .network : .blocked)) }
    }

    private func lost(_ leg: Leg, _ problem: TranslationProblem) {
        guard !closed else { return }
        if leg === former { retire(leg) } else if leg === next {
            next = nil // the current one goes on
            drop(leg)
        } else if leg === current {
            // One that already answers takes over at once.
            if let next, next.answers > 0 && former == nil { handOver(to: next) } else { end(problem) }
        }
    }

    private func watch(_ leg: Leg) async {
        while !closed && (leg === current || leg === next) {
            await pause(speech.timing.dead / 4)
            guard !closed, leg === current || leg === next else { return }
            if now - leg.answered > speech.timing.dead { lost(leg, leg.line.opened ? .network : .blocked) }
        }
    }

    /// Before the longest time of a session is over, another one takes over. When there is none to
    /// be had, this one ends and the reason shows when the app connects again.
    private func replace(_ leg: Leg, _ seconds: Double) async {
        let lead = min(speech.timing.lead, seconds / 2)
        await pause(seconds - lead)
        guard !closed, leg === current else { return }
        if next == nil, let reservation = try? await speech.reserve(languages) {
            guard !closed, leg === current else { speech.release(reservation.id); return }
            begin(reservation)
        }
        await pause(lead - min(2, lead / 2))
        if !closed && leg === current { end(nil) }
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
