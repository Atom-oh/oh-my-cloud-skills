import Foundation

/// Asks the platform for a place at Whisper, keeps the connection, and gives it up. It only
/// improves Korean captions: whatever goes wrong here, Transcribe captions the talk, and nobody is
/// told. SpeechJoin decides which of the two is shown.
@MainActor final class WhisperHelper {
    private enum End { case english, idle, full, unauthorized, refused, failed }

    /// Connected and recognizing, but nothing was sent to it yet.
    private(set) var isReady = false
    /// It hears the talk.
    private(set) var isActive = false
    var isConnected: Bool { socket != nil }
    /// A finished sentence, timed on the clock of the captions.
    var onSentence: ((SpeechSegment) -> Void)?
    /// It gave the captions and stopped by itself.
    var onFailure: (() -> Void)?

    private let speech: PlatformSpeech, account: PlatformSpeech.Account?, twoWay: Bool
    private let session: () -> String?
    private var socket: SpeechSocket?
    private var end: End?
    private var task: Task<Void, Never>?
    private var stopped = false
    /// Sentences in a row that were Korean.
    private var korean = 0
    private var began = 0.0, tokenSent = 0.0, tokenAsked: TimeInterval?, speechSince: TimeInterval?
    /// The clock at the first sound of this connection, and at the last.
    private var base = 0.0, clock = 0.0
    /// Captions of an earlier connection are still known, so no two sentences may share an ID.
    private let name = UUID().uuidString
    private var sentences = 0
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    /// Every pause and limit here, shortened in the checks.
    private func scaled(_ seconds: Double) -> Double { seconds * speech.timing.whisper }

    /// `session`: the platform session that is open now.
    init(_ speech: PlatformSpeech, _ languages: TranslationLanguages, session: @escaping () -> String?) {
        self.speech = speech
        self.session = session
        account = speech.currentAccount
        twoWay = languages.twoWay
        guard twoWay || languages.source == "ko" else { return }
        task = Task { [weak self] in await self?.run() }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        task?.cancel()
        finish(.idle)
    }

    /// A sentence of Transcribe that is long enough to tell its language.
    func heard(korean isKorean: Bool) { korean = isKorean ? korean + 1 : 0 }

    /// From here on it hears the talk, first the sound since `cut`.
    func start(_ sound: Data, from cut: Double) {
        guard isReady, !isActive else { return }
        isActive = true
        base = cut
        clock = cut
        speechSince = nil
        send(sound)
    }

    func send(_ sound: Data) {
        guard isActive, let socket else { return }
        clock += SpeechMixer.seconds(sound)
        if speechSince == nil && SpeechMixer.isLoud(sound) { speechSince = now }
        var rest = sound[...]
        while !rest.isEmpty {
            socket.send(Data(rest.prefix(SpeechMixer.chunk * 2)))
            rest = rest.dropFirst(SpeechMixer.chunk * 2)
        }
    }

    func leaveForEnglish() { finish(.english) }

    // MARK: One place after another

    private func run() async {
        guard await isOffered() else { return }
        var needed = twoWay ? 1 : 0, earliest = 0.0, turns = 0, failures = 0, fresh = false, refusals = 0
        while !stopped {
            guard korean >= needed && now >= earliest else { await pause(0.5); continue }
            guard let url = await place() else { return }
            await connect(url, fresh: fresh)
            guard !stopped, let end else { return }
            fresh = false
            switch end {
            case .english, .idle:
                earliest = now + scaled([15, 30, 60, 120, 300][min(turns, 4)])
                turns += 1
                needed = 2
                korean = 0
            case .full: earliest = now + scaled(60)
            case .unauthorized:
                refusals += 1
                fresh = refusals == 1
                earliest = fresh ? now : now + scaled(300)
            case .refused: return // a mistake here; trying again does not help
            case .failed:
                earliest = now + scaled([30, 60, 120, 300][min(failures, 3)])
                failures += 1
            }
        }
    }

    private func isOffered() async -> Bool {
        for _ in 0..<3 where !stopped {
            if let offered = await speech.offersWhisper() { return offered }
            await pause(60)
        }
        return false
    }

    /// Waits until a host has room.
    private func place() async -> URL? {
        var asking = true
        while !stopped {
            let answer = await speech.whisper(session(), start: asking)
            guard !stopped else { return nil }
            if let url = answer.url { return url }
            asking = !answer.starting
            await pause(max(answer.retryAfter ?? 60, 1))
        }
        return nil
    }

    // MARK: One connection

    private func connect(_ url: URL, fresh: Bool) async {
        end = nil
        guard let token = try? await account?.token(fresh), !stopped else { end = .failed; return }
        let socket = speech.socket(url)
        self.socket = socket
        began = now
        tokenAsked = nil
        socket.send(text: SpeechWire.json(["type": "start", "token": token, "sampleRate": Int(SpeechMixer.rate)]))
        let listener = Task { [weak self] in await self?.listen(socket) }
        while end == nil { await pause(0.5); check() }
        listener.cancel()
    }

    private func finish(_ reason: End) {
        guard let socket else { return }
        let wasActive = isActive
        self.socket = nil
        isReady = false
        isActive = false
        end = reason
        socket.send(text: SpeechWire.json(["type": "stop"]))
        socket.close()
        guard !stopped else { return } // the end of the session frees the place
        // After a failure the place is kept for the next try.
        if reason == .english || reason == .idle, let id = session() { Task { [speech] in await speech.leaveWhisper(id) } }
        if wasActive && reason != .english { onFailure?() }
    }

    private func listen(_ socket: SpeechSocket) async {
        while self.socket === socket {
            do {
                let message = try await socket.receive()
                guard self.socket === socket else { return }
                receive(SpeechWire.whisper(message))
            } catch {
                guard self.socket === socket else { return }
                switch socket.closeCode {
                case 4429: finish(.full)
                case 4401: finish(isReady ? .failed : .unauthorized)
                case 4400: finish(.refused)
                default: finish(.failed)
                }
            }
        }
    }

    private func receive(_ message: SpeechWire.Whisper?) {
        switch message {
        case .ready:
            isReady = true
            began = now
            tokenSent = now
        case .tokenAccepted: tokenAsked = nil
        case .draft: if isActive && speechSince == nil { speechSince = now }
        case .sentence(let text, let start, let end):
            guard isActive else { return }
            speechSince = nil
            // It falls behind: its captions would come later and later.
            guard clock - base - end <= 32 else { finish(.failed); return }
            sentences += 1
            onSentence?(SpeechSegment(id: "\(name)-\(sentences)", text: text, isFinal: true, language: "ko-KR",
                                      start: base + start, end: base + end))
        case .refused(let reason): finish(reason == "full" ? .full : reason == "unauthorized" ? .unauthorized : .refused)
        case .closed: finish(.failed)
        case .other: break
        case nil: finish(.failed)
        }
    }

    private func check() {
        guard let socket else { return }
        let lost = tokenAsked.map { now - $0 > scaled(10) } ?? false
        // The server ends a sentence after 20 seconds at the latest.
        let stuck = speechSince.map { now - $0 > scaled(26) } ?? false
        if lost || stuck || (!isReady && now - began > scaled(10)) || Double(socket.waiting) > 5 * SpeechMixer.rate * 2 { finish(.failed); return }
        if isReady && !isActive && now - began > scaled(60) { finish(.idle); return }
        guard isReady, tokenAsked == nil, now - tokenSent > scaled(20) else { return }
        // It keeps the place after the first token has run out, and shows that the connection lives.
        tokenAsked = now
        tokenSent = now
        Task { [weak self] in
            guard let self, let token = try? await self.account?.token(false), self.socket === socket else { return }
            socket.send(text: SpeechWire.json(["type": "token", "token": token]))
        }
    }

    private func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(scaled(seconds) * 1_000_000_000)) }
}
