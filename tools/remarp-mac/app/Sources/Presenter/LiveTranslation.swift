import Foundation

/// Where the sound comes from. SpeechCapture is the real one.
@MainActor protocol SpeechSource: AnyObject {
    /// Asks for the permissions that are missing.
    func authorize() async throws
    /// Pieces of 16-bit mono sound at 16 kHz, until `stop`. `onFailure` when it cannot go on.
    func start(onAudio: @escaping @MainActor (Data) -> Void, onFailure: @escaping @MainActor () -> Void) async throws
    func stop()
}

/// One connection to speech recognition.
@MainActor protocol SpeechSession: AnyObject {
    /// Nil is an answer without words: recognition works, also while nobody speaks.
    var segments: AsyncThrowingStream<SpeechSegment?, Error> { get }
    func send(_ audio: Data)
    func close()
}

/// Recognition and translation on the platform, with the account that is signed in.
@MainActor protocol SpeechService: AnyObject {
    /// Whether it can start now, without starting it.
    func check(_ languages: TranslationLanguages) async throws
    func open(_ languages: TranslationLanguages) async throws -> SpeechSession
    /// `previous`: up to two sentences said before it in the same language, oldest first.
    func translate(_ text: String, from: String, to: String, previous: [String]) async throws -> String
    /// Ends the sessions that could not be ended when they were over.
    func cleanUp() async
}

/// Live translation of what is said, as captions on the slide (CaptionView). Rarely used, so it is
/// off until someone turns it on, that is never remembered, and while it is off nothing listens
/// and nothing is sent. Remarp writes neither the sound nor the text to disk or to a log.
@MainActor final class LiveTranslation {
    static let changed = Notification.Name("remarp.translation.changed")

    enum State: Equatable {
        case off, starting, on, reconnecting
        case failed(TranslationProblem)
    }
    /// Seconds. The checks shorten them.
    struct Timing {
        /// Pauses before connecting again after each failure in a row; then it gives up.
        var retries = [1.0, 2, 5]
        /// The shortest pause when the server is busy.
        var busy = 10.0
        var tick = 0.4
        /// Without speech for this long it turns itself off, as listening costs money.
        var silence = 600.0
        /// Without a piece of sound for this long the capture is opened again.
        var stall = 5.0
    }

    var makeSource: () -> SpeechSource
    /// Nil until the app has an account to ask with.
    var service: SpeechService?
    var timing = Timing()
    var systemSupported = ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 14, minorVersion: 2, patchVersion: 0))
    /// A problem with no presentation to show it in.
    var onProblem: ((TranslationProblem) -> Void)?

    /// The next presentation starts with translation: the box checked before it starts.
    private(set) var included = false
    private(set) var presenting = false
    private(set) var state = State.off
    private(set) var captions: [String] = []
    private(set) var languages = Settings.translationLanguages
    var isOn: Bool { presenting ? worker != nil : included }
    var isChecking: Bool { checking != nil }

    private lazy var source = makeSource()
    private var checking: Task<Void, Never>?, worker: Task<Void, Never>?, ticker: Task<Void, Never>?
    private var session: SpeechSession?
    /// Counts the runs, so that an answer that comes too late is dropped.
    private var run = 0
    private var capturing = false
    /// Finished sentences, oldest first; the text is empty until it has been translated.
    private var lines: [CaptionLine] = []
    private var track = CaptionTrack()
    /// The last finished sentences as they were said, for the context of the next one.
    private var said: [(text: String, language: String)] = []
    private var untranslated = 0
    private var heard: TimeInterval = 0, sounded: TimeInterval = 0
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(source: @escaping () -> SpeechSource) { makeSource = source }

    // MARK: What the controls do

    /// Before a presentation, check or clear the box. During one, start or stop.
    func toggle() {
        if presenting {
            if worker == nil { start() } else { stop() }
            return
        }
        included.toggle()
        checking?.cancel(); checking = nil
        if included { check() }
        announce()
    }

    func choose(source: String) { var new = languages; new.choose(source: source); choose(new) }
    func choose(target: String) { var new = languages; new.choose(target: target); choose(new) }
    private func choose(_ new: TranslationLanguages) {
        guard new != languages else { return }
        languages = new
        Settings.translationLanguages = new
        announce()
        // Recognition keeps the languages it started with, so it starts again.
        if presenting && worker != nil { start() }
    }

    func presentationStarted() {
        checking?.cancel(); checking = nil
        presenting = true
        if included { start() } else { stop() }
    }

    /// The next presentation starts with the box clear.
    func presentationEnded() {
        presenting = false
        included = false
        stop()
    }

    func sleep() { if worker != nil { end(.sleep) } }

    /// The account it runs with signed out or changed.
    func accountEnded() { if worker != nil { end(.signInRequired) } }

    /// After sleep and at launch.
    func cleanUp() { Task { await service?.cleanUp() } }

    // MARK: Before the presentation

    /// Asks for permissions and the account while there is still time to fix what is missing: a
    /// question during the presentation could hide behind the slide.
    private func check() {
        let chosen = languages
        checking = Task { [weak self] in
            var problem: TranslationProblem?
            do { try await self?.prepare(chosen, connecting: false) } catch { problem = error as? TranslationProblem ?? .network }
            guard !Task.isCancelled, let self else { return }
            self.checking = nil
            if let problem {
                self.included = false
                self.announce()
                self.onProblem?(problem)
            } else { self.announce() }
        }
    }

    @discardableResult
    private func prepare(_ chosen: TranslationLanguages, connecting: Bool) async throws -> SpeechService {
        guard systemSupported else { throw TranslationProblem.systemTooOld }
        guard let service else { throw TranslationProblem.unavailable }
        if !connecting { try await service.check(chosen) }
        try Task.checkCancellation()
        try await source.authorize()
        return service
    }

    // MARK: Listening

    private func start() {
        halt()
        run += 1
        let mine = run, chosen = languages
        worker = Task { [weak self] in
            do { try await self?.listen(chosen, mine) } catch {
                guard let self, self.run == mine, !Task.isCancelled else { return }
                self.end(error as? TranslationProblem ?? .network)
            }
        }
        set(.starting)
        announce()
    }

    private func stop() {
        halt()
        set(.off)
        announce()
    }

    private func end(_ problem: TranslationProblem) {
        halt()
        set(.failed(problem))
        announce()
    }

    /// Nothing listens and nothing is connected after this.
    private func halt() {
        run += 1
        worker?.cancel(); worker = nil
        ticker?.cancel(); ticker = nil
        session?.close(); session = nil
        if capturing { source.stop() }
        capturing = false
        lines = []
        said = []
        track = CaptionTrack()
        untranslated = 0
        show([])
    }

    private func listen(_ chosen: TranslationLanguages, _ mine: Int) async throws {
        let service = try await prepare(chosen, connecting: true)
        var failures = 0, worked = false
        while run == mine {
            var problem = TranslationProblem.network
            do {
                let session = try await service.open(chosen)
                guard run == mine else { session.close(); return }
                self.session = session
                if !capturing {
                    heard = now
                    try await capture()
                }
                for try await segment in session.segments {
                    guard run == mine else { return }
                    set(.on)
                    worked = true
                    guard let segment else { continue }
                    failures = 0
                    hear(segment, chosen, service, mine)
                }
            } catch {
                problem = error as? TranslationProblem ?? .network
                // A network that let recognition through before is only interrupted.
                guard problem.temporary || (problem == .blocked && worked) else { throw problem }
            }
            guard run == mine else { return }
            // Recognition ends a long session, or the network went away: connect again.
            session?.close(); session = nil
            guard failures < timing.retries.count else { throw problem }
            set(.reconnecting)
            let pause = problem == .busy ? max(timing.retries[failures], timing.busy) : timing.retries[failures]
            try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            failures += 1
        }
    }

    private func capture() async throws {
        capturing = true
        sounded = now
        if ticker == nil { tick() }
        try await source.start(onAudio: { [weak self] piece in
            guard let self, self.capturing else { return }
            self.sounded = self.now
            self.session?.send(piece)
        }, onFailure: { [weak self] in
            guard let self, self.capturing else { return }
            self.end(.noAudio)
        })
        sounded = now
    }

    private func tick() {
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                try? await Task.sleep(nanoseconds: UInt64(self.timing.tick * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self.refresh()
                if self.now - self.heard > self.timing.silence { self.end(.silence) }
                else if self.now - self.sounded > self.timing.stall { self.reopen() }
            }
        }
    }

    private func reopen() {
        let mine = run
        source.stop()
        sounded = now
        Task { [weak self] in
            // It may have been turned off since.
            guard let self, self.run == mine, self.capturing else { return }
            do { try await self.capture() } catch {
                guard self.run == mine else { return }
                self.end(error as? TranslationProblem ?? .noAudio)
            }
        }
    }

    // MARK: Captions

    /// Only a finished sentence is translated, so a caption never changes while it is read.
    private func hear(_ segment: SpeechSegment, _ chosen: TranslationLanguages, _ service: SpeechService, _ mine: Int) {
        let text = segment.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { return }
        heard = now
        guard segment.isFinal, !segment.isFiller, !lines.contains(where: { $0.id == segment.id }) else { return }
        let spoken = chosen.spoken(text, recognized: segment.language), wanted = chosen.caption(for: spoken)
        lines.append(CaptionLine(id: segment.id, text: spoken == wanted ? text : ""))
        lines = Array(lines.suffix(8))
        let previous = said.filter { $0.language == spoken }.suffix(2).map(\.text)
        said = Array((said + [(text, spoken)]).suffix(8))
        guard spoken != wanted else { refresh(); return }
        Task { [weak self] in
            do {
                let translated = try await service.translate(text, from: spoken, to: wanted, previous: previous)
                guard let self, self.run == mine else { return }
                self.untranslated = 0
                self.caption(segment.id, translated)
            } catch {
                guard let self, self.run == mine else { return }
                self.untranslated += 1
                if let problem = error as? TranslationProblem, !problem.temporary { self.end(problem) }
                else if self.untranslated >= 10 { self.end(.translation) }
                else { self.caption(segment.id, text) } // what was said is better than a gap
            }
        }
    }

    private func caption(_ id: String, _ text: String) {
        if let index = lines.firstIndex(where: { $0.id == id }) { lines[index].text = text }
        refresh()
    }

    private func refresh() { show(track.update(lines.filter { !$0.text.isEmpty }, now: now)) }

    private func set(_ new: State) {
        guard new != state else { return }
        state = new
        announce()
    }
    private func show(_ lines: [String]) {
        guard lines != captions else { return }
        captions = lines
        announce()
    }
    private func announce() { NotificationCenter.default.post(name: Self.changed, object: self) }
}
