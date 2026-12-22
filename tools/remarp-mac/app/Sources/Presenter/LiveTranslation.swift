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
    var segments: AsyncThrowingStream<SpeechSegment, Error> { get }
    func send(_ audio: Data)
    func close()
}

/// Recognition and translation on the platform, with the account that is signed in.
@MainActor protocol SpeechService: AnyObject {
    /// Whether it can start now, without starting it.
    func check(_ languages: TranslationLanguages) async throws
    func open(_ languages: TranslationLanguages) async throws -> SpeechSession
    func translate(_ text: String, from: String, to: String) async throws -> String
}

/// Live translation of what is said, as captions on the slide (CaptionView). Rarely used, so it is
/// off until someone turns it on, that is never remembered, and while it is off nothing listens
/// and nothing is sent. Neither the sound nor the text is stored or logged.
@MainActor final class LiveTranslation {
    static let changed = Notification.Name("remarp.translation.changed")

    enum State: Equatable {
        case off, starting, on, reconnecting
        case failed(TranslationProblem)
    }
    /// Seconds. The checks shorten them.
    struct Timing {
        /// Pauses before connecting again after each failure in a row; then it gives up.
        var retries = [0.5, 1, 2, 4, 8]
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
        track = CaptionTrack()
        untranslated = 0
        show([])
    }

    private func listen(_ chosen: TranslationLanguages, _ mine: Int) async throws {
        let service = try await prepare(chosen, connecting: true)
        var failures = 0
        while run == mine {
            do {
                let session = try await service.open(chosen)
                guard run == mine else { session.close(); return }
                self.session = session
                if !capturing { try await capture() }
                guard run == mine else { return }
                set(.on)
                for try await segment in session.segments {
                    guard run == mine else { return }
                    failures = 0
                    hear(segment, chosen, service, mine)
                }
            } catch let problem as TranslationProblem where !problem.temporary { throw problem } catch {}
            guard run == mine else { return }
            // Recognition ends a long session, or the network went away: connect again.
            session?.close(); session = nil
            guard failures < timing.retries.count else { throw TranslationProblem.network }
            set(.reconnecting)
            try await Task.sleep(nanoseconds: UInt64(timing.retries[failures] * 1_000_000_000))
            failures += 1
        }
    }

    private func capture() async throws {
        capturing = true
        heard = now; sounded = now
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
            do { try await self?.capture() } catch {
                guard let self, self.run == mine else { return }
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
        guard spoken != wanted else { refresh(); return }
        Task { [weak self] in
            do {
                let translated = try await service.translate(text, from: spoken, to: wanted)
                guard let self, self.run == mine else { return }
                self.untranslated = 0
                if let index = self.lines.firstIndex(where: { $0.id == segment.id }) { self.lines[index].text = translated }
                self.refresh()
            } catch {
                guard let self, self.run == mine else { return }
                self.untranslated += 1
                if let problem = error as? TranslationProblem, !problem.temporary { self.end(problem) }
                else if self.untranslated >= 3 { self.end(.translation) }
            }
        }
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
