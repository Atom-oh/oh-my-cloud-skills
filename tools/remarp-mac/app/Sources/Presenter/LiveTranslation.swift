import AppKit

/// Live translation of what is said, by the TTOBAK app on this Mac. TTOBAK listens, recognizes
/// and translates; the captions are drawn on the slide here (CaptionView). Rarely used, so it is
/// off until someone turns it on, that is never remembered, and while it is off nothing runs and
/// TTOBAK is not contacted.
@MainActor final class LiveTranslation {
    static let changed = Notification.Name("remarp.translation.changed")

    enum State: Equatable {
        case off, starting, on, reconnecting, stopping
        case failed(TranslationProblem)
    }
    /// Seconds. The checks shorten them.
    struct Timing {
        var poll = 0.4, retry = 0.5
        /// How long TTOBAK may load its page, and how long after Remarp opened it.
        var loading = 8.0, opening = 30.0
        /// A start can wait for a permission question in TTOBAK, which gives up after 45 s.
        var start = 50.0, stop = 25.0, short = 3.0
        /// TTOBAK's page reports a new session a moment after the start is confirmed.
        var settling = 3.0
    }

    var socket = TtobakSocket()
    var timing = Timing()
    var systemSupported = ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 14, minorVersion: 2, patchVersion: 0))
    var installed: () -> Bool = {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: TtobakSocket.bundleID) != nil
    }
    /// A problem with no presentation to show it in. True when the user chose to open TTOBAK.
    var onProblem: ((TranslationProblem) -> Bool)?
    /// Something to know about the choice just made.
    var onNotice: ((String) -> Void)?
    static let costNotice = "한국어만 듣도록 고르면 TTOBAK의 음성 인식용 GPU 서버가 켜져 비용이 더 들 수 있습니다. ‘자동 (한국어 ↔ 영어)’은 이 서버를 켜지 않습니다."
    var openTtobak: (_ inFront: Bool) -> Void = { inFront in
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: TtobakSocket.bundleID) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = inFront
        NSWorkspace.shared.openApplication(at: app, configuration: configuration)
    }

    /// The next presentation starts with translation: the box checked before it starts.
    private(set) var included = false
    private(set) var presenting = false
    private(set) var state = State.off
    private(set) var captions: [String] = []
    private(set) var languages = Settings.translationLanguages
    private(set) var sources = TranslationLanguages.sources, targets = TranslationLanguages.targets
    var isOn: Bool { presenting ? wanted : included }
    var isChecking: Bool { checking != nil }

    private var wanted = false
    /// The session TTOBAK confirmed, with the languages it runs in.
    private var running: (languages: TranslationLanguages, session: String?, since: TimeInterval)?
    /// A session started here that may still be listening: it is stopped before anything else.
    private var unsettled: String?
    /// A stop was not confirmed, so TTOBAK may still listen. Only a confirmed stop or start ends
    /// the doubt: after a timeout, "not interpreting" does not say that the capture has stopped.
    private var doubted = false
    private enum Stop { case confirmed, unconfirmed, over }
    private var checking: Task<Void, Never>?, worker: Task<Void, Never>?, polling: Task<Void, Never>?
    private var track = CaptionTrack()
    private var opened: TimeInterval?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: What the controls do

    /// Before a presentation, check or clear the box. During one, start or stop.
    func toggle() {
        if presenting {
            run(!wanted)
            if wanted { noteCost() }
            return
        }
        included.toggle()
        checking?.cancel(); checking = nil
        announce()
        guard included else { return }
        noteCost()
        check()
    }

    func choose(source: String) { var new = languages; new.choose(source: source); choose(new) }
    func choose(target: String) { var new = languages; new.choose(target: target); choose(new) }
    private func choose(_ new: TranslationLanguages) {
        let old = languages
        guard new != old else { return }
        languages = new
        Settings.translationLanguages = new
        announce()
        // A running session keeps the languages it started with, so it starts again.
        if presenting && wanted { settle() }
        if new.source != old.source { noteCost() }
    }
    private func noteCost() {
        if languages.source == "ko" { onNotice?(Self.costNotice) }
    }

    func presentationStarted() {
        checking?.cancel(); checking = nil
        presenting = true
        state = .off
        if included { run(true) } else { announce() }
    }

    /// Nothing would show the captions any more, so TTOBAK stops listening too. The next
    /// presentation starts with the box clear.
    func presentationEnded() {
        presenting = false
        included = false
        run(false)
    }

    /// The app is quitting: ask once and wait briefly. A start that TTOBAK has not answered has no
    /// session to name; it ends by itself, as nothing asks for its captions.
    func quit() {
        guard let session = running?.session ?? unsettled else { return }
        _ = try? socket.exchange(TtobakWire.stop(session), timeout: 2)
    }

    // MARK: Before the presentation

    /// Ask TTOBAK while there is still time to fix what is missing.
    private func check() {
        checking = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.ready { [weak self] in self?.included == true && !Task.isCancelled }
                guard !Task.isCancelled else { return }
                self.checking = nil
                self.announce()
            } catch {
                guard !Task.isCancelled else { return }
                self.checking = nil
                let problem = error as? TranslationProblem ?? .noAnswer
                guard self.included, problem != .cancelled else { return }
                let open = self.onProblem?(problem) == true
                if open { self.openTtobak(problem != .notRunning) }
                if open && problem == .notRunning {
                    self.opened = self.now
                    self.check()
                } else {
                    self.included = false
                }
                self.announce()
            }
        }
    }

    /// TTOBAK's answer to whether it can start, waiting while it loads. `keep` ends the wait.
    private func ready(while keep: () -> Bool) async throws -> TtobakWire.Status {
        guard systemSupported else { throw TranslationProblem.systemTooOld }
        let began = now
        while true {
            var problem: TranslationProblem
            do {
                let status = TtobakWire.Status(try await ask("status", timeout: timing.short))
                if status.problem == nil || status.problem == .loginRequired {
                    if let list = status.sources { sources = list }
                    if let list = status.targets { targets = list }
                }
                guard let found = status.problem else {
                    guard status.offers(languages) else { throw TranslationProblem.language }
                    return status
                }
                problem = found
            } catch { problem = error as? TranslationProblem ?? .noAnswer }
            guard keep() else { throw TranslationProblem.cancelled }
            let opening = opened.map { now - $0 < timing.opening } == true
            switch problem {
            case .notReady where opening || now - began < timing.loading: break
            case .notRunning where opening: break
            case .notRunning where !installed(): throw TranslationProblem.notInstalled
            default: throw problem
            }
            try? await Task.sleep(nanoseconds: UInt64(timing.retry * 1_000_000_000))
        }
    }

    // MARK: Starting and stopping

    private func run(_ on: Bool) {
        wanted = on
        if !on {
            show([])
            // A start under way ends first: only its answer names the session to stop.
            if worker != nil { set(.stopping) }
        } else if running == nil {
            set(.starting)
        }
        settle()
        announce()
    }

    /// One task at a time brings TTOBAK to what is wanted, however often that changes meanwhile.
    /// `reason` is why it stopped, shown once that is done.
    private func settle(after reason: TranslationProblem? = nil) {
        guard worker == nil, wanted || running != nil || unsettled != nil else { return }
        worker = Task { [weak self] in
            await self?.work(reason)
        }
    }

    private func work(_ reason: TranslationProblem?) async {
        var failure = reason
        while true {
            if unsettled != nil || running.map({ !wanted || $0.languages != languages }) == true {
                let stopped = await stop()
                doubted = stopped != .confirmed
                // With the session over, there is nothing left to stop by name: a new start may try.
                if stopped == .unconfirmed || (stopped == .over && !wanted) { wanted = false; break }
            } else if wanted && running == nil {
                failure = nil
                do { try await start() } catch {
                    let problem = error as? TranslationProblem ?? .noAnswer
                    // Turned off before anything was sent: go on with what is wanted now.
                    if problem == .cancelled { continue }
                    if problem == .stopUnconfirmed { doubted = true }
                    if problem == .notRunning || problem == .notInstalled { doubted = false } // gone, and its capture with it
                    if wanted { failure = doubted ? .unconfirmedStart(problem) : problem }
                    wanted = false
                }
            } else { break }
        }
        worker = nil
        if doubted && running == nil {
            if case .unconfirmedStart = failure {} else { failure = .stopUnconfirmed }
        }
        if let failure { fail(failure) } else if running == nil { set(.off) }
    }

    private func fail(_ problem: TranslationProblem) {
        wanted = false
        show([])
        set(.failed(problem))
        // After the presentation only a session that may still be listening matters.
        if !presenting && problem == .stopUnconfirmed { _ = onProblem?(problem) }
    }

    private func start() async throws {
        set(.starting)
        _ = try await ready { [weak self] in self?.wanted == true }
        guard wanted else { throw TranslationProblem.cancelled }
        let chosen = languages
        do {
            let data = try await ask("interpret", chosen.request, timeout: timing.start)
            running = (chosen, (data["session"] as? String).flatMap { $0.isEmpty ? nil : $0 }, now)
        } catch TranslationProblem.noAnswer where !wanted {
            // It may have started after all, and nothing names it.
            throw TranslationProblem.stopUnconfirmed
        }
        doubted = false
        track = CaptionTrack() // line ids start again with each session
        guard wanted else { return }
        set(.on)
        poll()
    }

    /// Names the session, so that a late stop never ends another one. Without a name nothing is
    /// sent: TTOBAK ends a session whose captions nobody asks for.
    private func stop() async -> Stop {
        polling?.cancel(); polling = nil
        show([])
        set(.stopping)
        let named = unsettled ?? running?.session
        running = nil
        unsettled = named
        guard let named else { return .unconfirmed }
        for _ in 0..<10 {
            do { _ = try TtobakWire.data(from: await socket.send(TtobakWire.stop(named), timeout: timing.stop)) }
            catch TranslationProblem.busy {
                try? await Task.sleep(nanoseconds: UInt64(timing.retry * 1_000_000_000))
                continue
            }
            // Over already, or another session runs now.
            catch TranslationProblem.notInterpreting where doubted { unsettled = nil; return .over }
            catch TranslationProblem.notInterpreting {}
            catch TranslationProblem.notRunning {}
            catch {
                // A name TTOBAK does not take is not worth trying again.
                if error as? TranslationProblem == .language { unsettled = nil }
                return .unconfirmed
            }
            unsettled = nil
            return .confirmed
        }
        return .unconfirmed
    }

    // MARK: Captions

    private func poll() {
        polling?.cancel()
        polling = Task { [weak self] in
            var misses = 0
            while let self, !Task.isCancelled, self.running != nil {
                do {
                    let captions = TtobakWire.Captions(try await self.ask("captions", timeout: self.timing.short))
                    guard !Task.isCancelled else { return }
                    misses = 0
                    guard self.take(captions) else { return }
                } catch {
                    guard !Task.isCancelled else { return }
                    let problem = error as? TranslationProblem ?? .noAnswer
                    misses += 1
                    if problem == .notRunning || misses >= 5 {
                        // Gone, or silent: then make sure that it does not go on listening.
                        self.unsettled = problem == .notRunning ? nil : self.running?.session
                        self.running = nil
                        self.lost(problem)
                        return
                    }
                }
                try? await Task.sleep(nanoseconds: UInt64(self.timing.poll * 1_000_000_000))
            }
        }
    }

    /// False when the session has ended.
    private func take(_ new: TtobakWire.Captions) -> Bool {
        guard let running else { return false }
        // Another session than the one started here is not ours to show or to stop.
        let foreign = running.session != nil && new.session != nil && running.session != new.session
        guard new.active, !foreign else {
            if !foreign && !new.over && now - running.since < timing.settling { return true }
            self.running = nil
            if new.stopped == "user" && !foreign && wanted {
                wanted = false
                show([])
                set(.off)
            } else {
                lost(.ended(foreign ? "replaced" : new.stopped))
            }
            return false
        }
        guard wanted else { return true }
        set(new.reconnecting ? .reconnecting : .on)
        show(track.update(new.lines, now: now))
        return true
    }

    private func lost(_ problem: TranslationProblem) {
        guard wanted else { return }
        wanted = false
        show([])
        if unsettled != nil { settle(after: problem) } else { fail(problem) }
    }

    private func ask(_ action: String, _ fields: [String: Any] = [:], timeout: TimeInterval) async throws -> [String: Any] {
        try TtobakWire.data(from: await socket.send(TtobakWire.line(action, fields), timeout: timeout))
    }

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
