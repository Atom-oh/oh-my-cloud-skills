import Foundation

/// A sound source and a platform for the checks: no microphone, permission question or network.
@MainActor final class FakeSource: SpeechSource {
    var problem: TranslationProblem?
    private(set) var asked = 0, started = 0, stopped = 0
    private(set) var onAudio: (@MainActor (Data) -> Void)?, onFailure: (@MainActor () -> Void)?
    var listening: Bool { onAudio != nil }

    func authorize() async throws { asked += 1; if let problem { throw problem } }
    func start(onAudio: @escaping @MainActor (Data) -> Void, onFailure: @escaping @MainActor () -> Void) async throws {
        started += 1
        self.onAudio = onAudio
        self.onFailure = onFailure
    }
    func stop() { stopped += 1; onAudio = nil; onFailure = nil }
}

@MainActor final class FakeSession: SpeechSession {
    let segments: AsyncThrowingStream<SpeechSegment?, Error>
    private let feed: AsyncThrowingStream<SpeechSegment?, Error>.Continuation
    private(set) var audio: [Data] = [], closed = false

    init() {
        var feed: AsyncThrowingStream<SpeechSegment?, Error>.Continuation!
        segments = AsyncThrowingStream { feed = $0 }
        self.feed = feed
        feed.yield(nil)
    }
    func send(_ audio: Data) { self.audio.append(audio) }
    func close() { closed = true; feed.finish() }
    func say(_ id: String, _ text: String, _ language: String? = nil, final: Bool = true) {
        feed.yield(SpeechSegment(id: id, text: text, isFinal: final, language: language))
    }
    func end(_ error: Error? = nil) { feed.finish(throwing: error) }
}

@MainActor final class FakeService: SpeechService {
    struct Request: Equatable { var text: String, from: String, to: String, previous: [String] = [] }
    var refusal: TranslationProblem?, openProblem: TranslationProblem?, translationProblem: TranslationProblem?
    /// Seconds each answer takes.
    var openDelay = 0.0, delays: [String: Double] = [:]
    private(set) var checks = 0, cleaned = 0, sessions: [FakeSession] = [], opened: [TranslationLanguages] = [], requests: [Request] = []
    var last: FakeSession? { sessions.last }
    var live: Int { sessions.filter { !$0.closed }.count }

    func check(_ languages: TranslationLanguages) async throws { checks += 1; if let refusal { throw refusal } }
    func cleanUp() async { cleaned += 1 }
    func open(_ languages: TranslationLanguages) async throws -> SpeechSession {
        opened.append(languages)
        if openDelay > 0 { try? await Task.sleep(nanoseconds: UInt64(openDelay * 1_000_000_000)) }
        if let openProblem { throw openProblem }
        let session = FakeSession()
        sessions.append(session)
        return session
    }
    func translate(_ text: String, from: String, to: String, previous: [String]) async throws -> String {
        requests.append(Request(text: text, from: from, to: to, previous: previous))
        if let delay = delays[text] { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        if let translationProblem { throw translationProblem }
        return "[\(to)] \(text)"
    }
}
