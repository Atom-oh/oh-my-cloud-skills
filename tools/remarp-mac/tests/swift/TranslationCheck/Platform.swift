import Foundation

/// The platform's API and Amazon Transcribe's socket for the checks.
@MainActor final class FakeSocket: SpeechSocket {
    var opened = true
    let url: URL
    var waiting = 0, closeCode = 0, takesTokens = true
    private(set) var sent: [Data] = [], texts: [String] = [], closed = false
    private var feed: AsyncThrowingStream<Data, Error>.Continuation!
    private var replies: AsyncThrowingStream<Data, Error>.Iterator!

    init(_ url: URL) {
        self.url = url
        replies = AsyncThrowingStream { self.feed = $0 }.makeAsyncIterator()
    }
    func send(_ message: Data) { sent.append(message) }
    func send(text: String) {
        texts.append(text)
        if takesTokens && text.contains(#""type":"token""#) { say(#"{"type":"token_ok","expiresAt":1}"#) }
    }
    func say(_ json: String) { feed.yield(Data(json.utf8)) }
    func end(_ code: Int) { closeCode = code; feed.finish() }
    func receive() async throws -> Data {
        var next = replies!
        guard let data = try await next.next() else { throw URLError(.networkConnectionLost) }
        return data
    }
    func close() { closed = true; feed.finish() }

    func answer(_ json: String) { feed.yield(SpeechWire.frame([(":event-type", "TranscriptEvent"), (":message-type", "event")], Data(json.utf8))) }
    func refuse(_ type: String) {
        feed.yield(SpeechWire.frame([(":message-type", "exception"), (":exception-type", type)], Data(#"{"Message":"wss://secret"}"#.utf8)))
        feed.finish()
    }
    func lose() { feed.finish(throwing: URLError(.networkConnectionLost)) }
}

@MainActor final class FakePlatform {
    struct Call: Equatable { var method: String, path: String, body: String, token: String }
    /// Answers for the next calls whose method and path end like this; without one the call works.
    var answers: [(call: String, status: Int, body: String)] = []
    var signedIn = true, offline = false, seconds = 3300.0, reachable = true
    private(set) var calls: [Call] = [], sockets: [FakeSocket] = [], hashed = true, routed = true
    private var count = 0
    /// Session IDs start with it.
    var name = "s"
    var socket: FakeSocket? { sockets.last }
    /// Nil: a server without Whisper. Else what it answers to a request for a place.
    var place: String?
    static let ready = #"{"state":"ready","url":"wss://platform.test/live-stt/ws"}"#
    var whispers: [FakeSocket] { sockets.filter { $0.url.path == "/live-stt/ws" } }
    var streams: [FakeSocket] { sockets.filter { $0.url.path != "/live-stt/ws" } }

    func made() -> PlatformSpeech {
        PlatformSpeech(connect: { url in
            let socket = FakeSocket(url)
            socket.opened = self.reachable
            self.sockets.append(socket)
            return socket
        }, account: {
            guard self.signedIn else { return nil }
            return .init(base: URL(string: "https://platform.test")!, token: { $0 ? "new" : "old" }, send: { try self.reply($0) })
        })
    }
    func count(_ method: String, _ path: String = "") -> Int { calls.filter { $0.method == method && $0.path.hasSuffix(path) }.count }

    private func reply(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        if offline { throw URLError(.notConnectedToInternet) }
        routed = routed && request.url!.absoluteString.hasPrefix("https://platform.test/api/v1/translation")
        let method = request.httpMethod ?? "", path = request.url!.path, body = request.httpBody ?? Data()
        calls.append(Call(method: method, path: path, body: String(decoding: body, as: UTF8.self), token: request.value(forHTTPHeaderField: "X-Remarp-Token") ?? ""))
        if !body.isEmpty { hashed = hashed && request.value(forHTTPHeaderField: "x-amz-content-sha256") == sha256Hex(body) }
        func answer(_ status: Int, _ text: String) -> (Data, HTTPURLResponse) {
            (Data(text.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        if let index = answers.firstIndex(where: { "\(method) \(path)".hasSuffix($0.call) }) {
            let next = answers.remove(at: index)
            return answer(next.status, next.body)
        }
        switch method {
        // Without Whisper its routes do not exist, and a route that does not exist answers with a web page.
        case _ where path.hasSuffix("/whisper") && place == nil: return answer(404, "<!DOCTYPE html><html></html>")
        case "GET" where path.hasSuffix("/whisper"), "POST" where path.hasSuffix("/whisper"): return answer(200, place ?? "")
        case "GET": return answer(200, Self.status().replacingOccurrences(of: #","open""#, with: place == nil ? #","open""# : #","whisper":{"languages":["ko"]},"open""#))
        case "DELETE": return answer(204, "")
        default:
            if path.hasSuffix("/translate") {
                let text = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["text"] as? String ?? ""
                return answer(200, #"{"text":"<\#(text)>","engine":"model"}"#)
            }
            count += 1
            return answer(201, #"{"id":"\#(name)\#(count)","url":"wss://recognition.test:8443/stream?n=\#(count)","connectBy":1,"startedAt":0,"endsAt":2,"maxSeconds":\#(seconds)}"#)
        }
    }
    static func status(sessions: Int = 1, open: String = "", longest: Int = 1000) -> String {
        #"{"languages":["ko","en","ja","zh"],"auto":["ko","en"],"limits":{"maxSessionSeconds":3300,"openSessions":2,"sessionsPerDay":15,"audioSecondsPerDay":21600,"charactersPerDay":200000,"charactersPerRequest":\#(longest)},"used":{"sessions":\#(sessions),"audioSeconds":540,"characters":3100},"resetsAt":1798038000,"open":[\#(open)]}"#
    }
}

private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
private func problem(_ work: () throws -> Void) -> TranslationProblem? {
    do { try work(); return nil } catch { return error as? TranslationProblem }
}
@MainActor private func problem(_ work: () async throws -> Void) async -> TranslationProblem? {
    do { try await work(); return nil } catch { return error as? TranslationProblem }
}

// MARK: Frames and answers

func checkWire() {
    let head = "0d3a636f6e74656e742d747970650700186170706c69636174696f6e2f6f637465742d73747265616d0b3a6576656e742d7479706507000a417564696f4576656e740d3a6d6573736167652d747970650700056576656e74"
    check(hex(SpeechWire.audio(Data())) == "0000006800000058a9d03a23" + head + "5cc64095"
          && hex(SpeechWire.audio(Data([1, 0, 255, 255]))) == "0000006c000000585c509ce3" + head + "0100ffffe5aed301", "sound is framed as the contract's two examples")
    check(SpeechWire.checksum(Data("123456789".utf8)) == 0xCBF4_3926, "the checksum is zlib's")
    let good = SpeechWire.frame([("a", "가"), (":message-type", "event")], Data([7]))
    check(SpeechWire.parse(good) == .init(headers: ["a": "가", ":message-type": "event"], payload: Data([7])), "a frame reads back")
    var damaged = 0
    for index in good.indices { var bad = good; bad[index] ^= 1; if SpeechWire.parse(bad) == nil { damaged += 1 } }
    let cut = (0..<good.count).allSatisfy { SpeechWire.parse(good.prefix($0)) == nil }
    check(damaged == good.count && cut, "a frame with one wrong bit or a missing end is refused, not a crash")
    let long = SpeechWire.frame([("a", String(repeating: "b", count: 300))], Data())
    check(SpeechWire.parse(long)?.headers["a"]?.count == 300 && SpeechWire.parse(Data([0]) + good).map { _ in false } ?? true, "long header values are read")

    func event(_ json: String) -> Data { SpeechWire.frame([(":message-type", "event"), (":event-type", "TranscriptEvent")], Data(json.utf8)) }
    let said = try? SpeechWire.segments(event(#"{"Transcript":{"Results":[{"ResultId":"r","IsPartial":true,"Alternatives":[{"Transcript":"오늘"}]},{"ResultId":"q","IsPartial":false,"LanguageCode":"ko-KR","Alternatives":[{"Transcript":"오늘은"}]},{"ResultId":"x","Alternatives":[]}]}}"#))
    check(said == [SpeechSegment(id: "r", text: "오늘", isFinal: false, language: nil), SpeechSegment(id: "q", text: "오늘은", isFinal: true, language: "ko-KR")], "what was heard, with its language")
    check((try? SpeechWire.segments(event(#"{"Transcript":{"Results":[]}}"#))) == [] && (try? SpeechWire.segments(event("?"))) == [], "an answer without words is no error")
    func refused(_ type: String) -> TranslationProblem? {
        problem { _ = try SpeechWire.segments(SpeechWire.frame([(":message-type", "exception"), (":exception-type", type)], Data())) }
    }
    check(refused("LimitExceededException") == .busy && refused("BadRequestException") == .network && problem { _ = try SpeechWire.segments(Data([1])) } == .network, "a refusal after connecting is an error")

    func told(_ status: Int, _ body: String) -> TranslationProblem { SpeechAPI.problem(status, Data(body.utf8)) }
    check(told(401, #"{"code":"invalid_token"}"#) == .signInRequired && told(403, #"{"code":"forbidden"}"#) == .notAllowed && told(404, "<html>") == .unavailable
          && told(400, #"{"code":"unsupported_language_pair"}"#) == .language && told(409, #"{"code":"too_many_sessions"}"#) == .tooManySessions
          && told(503, #"{"code":"temporarily_unavailable","retryAfter":3}"#) == .busy && told(500, #"{"code":"internal"}"#) == .network && told(502, "") == .network
          && told(409, #"{"code":"session_ended"}"#) == .network, "each code has its own problem")
    if case .limited(let when?) = told(429, #"{"code":"limit_reached","limit":"audio","scope":"user","resetsAt":1798038000}"#) { check(when.contains("월") && when.contains(":"), "a limit says when it returns (\(when))") }
    else { check(false, "a limit says when it returns") }
    func start(_ status: String, _ languages: TranslationLanguages = .init()) -> TranslationProblem? { SpeechAPI.problem(in: Data(status.utf8), for: languages) }
    let used: Bool
    if case .limited? = start(FakePlatform.usedUp) { used = true } else { used = false }
    check(start(FakePlatform.fine) == nil && used && start(FakePlatform.full) == .tooManySessions && start("[]") == .network
          && start(#"{"languages":["ko","en"],"auto":[]}"#) == .language && start(#"{"languages":["ko","en"]}"#, .init(source: "ko", target: "en")) == nil
          && start(#"{"languages":["ko","en"]}"#, .init(source: "ja", target: "en")) == .language, "the status answer says what stops it before it starts")

    check(SpeechAPI.pieces("짧은 글", longest: 1000) == ["짧은 글"] && SpeechAPI.pieces("One two. Three four", longest: 12) == ["One two.", "Three four"]
          && SpeechAPI.pieces("one two three", longest: 9) == ["one two", "three"] && SpeechAPI.pieces("가나다라마", longest: 2) == ["가나", "다라", "마"], "a long text is cut after a sentence, a word, or where it must be")
}
extension FakePlatform {
    nonisolated static let fine = #"{"languages":["ko","en"],"auto":["ko","en"],"limits":{"sessionsPerDay":15,"openSessions":2},"used":{"sessions":14},"open":[{"id":"a"}]}"#
    nonisolated static let usedUp = #"{"languages":["ko","en"],"auto":["ko","en"],"limits":{"sessionsPerDay":15},"used":{"sessions":15},"resetsAt":1798038000}"#
    nonisolated static let full = #"{"languages":["ko","en"],"auto":["ko","en"],"limits":{"openSessions":2},"open":[{"id":"a"},{"id":"b"}]}"#
}

// MARK: Sessions

@MainActor func checkPlatform() async {
    Settings.translationSessions = [:]
    let both = TranslationLanguages(), platform = FakePlatform(), speech = platform.made()
    speech.timing = .init(lead: 0.1, dead: 60, tail: 1)
    func stored() -> [String] { Settings.translationSessions.keys.sorted() }

    platform.signedIn = false
    check(await problem { try await speech.check(both) } == .signInRequired && platform.calls.isEmpty, "signed out, no server is asked")
    platform.signedIn = true
    platform.answers = [("GET /api/v1/translation", 401, "{}")]
    check(await problem { try await speech.check(both) } == nil && platform.calls.map(\.token) == ["old", "new"], "an expired sign-in is refreshed once")
    platform.answers = [("GET /api/v1/translation", 401, "{}"), ("GET /api/v1/translation", 401, "{}")]
    check(await problem { try await speech.check(both) } == .signInRequired, "and only once")
    platform.answers = [("GET /api/v1/translation", 404, "<html>")]
    check(await problem { try await speech.check(both) } == .unavailable, "a server without the feature is named")
    platform.offline = true
    check(await problem { try await speech.check(both) } == .network, "no network is named")
    platform.offline = false

    // One session: reserved, heard, translated, ended.
    guard let session = try? await speech.open(both), let socket = platform.socket else { check(false, "a session opens"); return }
    var heard: [SpeechSegment?] = [], ended = false, reason: TranslationProblem?
    func listen(_ session: SpeechSession) {
        heard = []; ended = false; reason = nil
        Task { @MainActor in
            do { for try await segment in session.segments { heard.append(segment) } } catch { reason = error as? TranslationProblem }
            ended = true
        }
    }
    listen(session)
    let post = platform.calls.last { $0.method == "POST" }
    check(post?.path == "/api/v1/translation/sessions" && post?.body.contains(#""source":"auto""#) == true && post?.body.contains(#""target":"auto""#) == true
          && socket.url.absoluteString == "wss://recognition.test:8443/stream?n=1" && stored() == ["s1"], "both ways is asked for, the address is used as given, and the session is remembered")
    session.send(Data([1, 2]))
    check(socket.sent == [SpeechWire.audio(Data([1, 2]))], "the sound goes out framed")
    socket.answer(#"{"Transcript":{"Results":[]}}"#)
    socket.answer(#"{"Transcript":{"Results":[{"ResultId":"r","IsPartial":false,"LanguageCode":"en-US","Alternatives":[{"Transcript":"Hi."}]}]}}"#)
    check(await wait { heard.count == 3 } && heard == [nil, nil, SpeechSegment(id: "r", text: "Hi.", isFinal: true, language: "en-US")], "every answer is told, with or without words")
    let translated = try? await speech.translate("Hi.", from: "en", to: "ko", previous: ["a", String(repeating: "b", count: 301), "c"])
    let body = platform.calls.last?.body ?? ""
    check(translated == "<Hi.>" && platform.calls.last?.path == "/api/v1/translation/sessions/s1/translate" && body.contains(#""previous":["c"]"#), "a sentence is translated with what was said before, without what is too long (\(body))")
    platform.answers = [("/translate", 503, #"{"code":"temporarily_unavailable"}"#)]
    check((try? await speech.translate("x", from: "en", to: "ko", previous: [])) == "<x>", "a busy moment is tried once more")
    platform.answers = [("/translate", 503, #"{"code":"temporarily_unavailable"}"#), ("/translate", 503, #"{"code":"temporarily_unavailable"}"#)]
    check(await problem { _ = try await speech.translate("x", from: "en", to: "ko", previous: []) } == .busy, "and not twice")
    let asked = platform.count("POST", "/translate")
    platform.answers = [("/translate", 500, #"{"code":"internal"}"#)]
    check(await problem { _ = try await speech.translate("x", from: "en", to: "ko", previous: []) } == .network && platform.count("POST", "/translate") == asked + 1, "another failure is not tried again")
    platform.answers = [("GET /api/v1/translation", 200, FakePlatform.status(longest: 9))]
    try? await speech.check(both)
    check((try? await speech.translate("One two. Three.", from: "en", to: "ko", previous: [])) == "<One two.> <Three.>", "the platform's own limit decides how a long text is cut")
    session.close()
    check(await wait { stored().isEmpty && ended } && socket.closed && reason == nil && platform.count("DELETE", "/s1") == 1, "the end closes the socket and gives the session back")
    check(await problem { _ = try await speech.translate("x", from: "en", to: "ko", previous: []) } == .network, "nothing is translated without a session")

    // What the end of a connection means.
    @MainActor func open(_ languages: TranslationLanguages = .init()) async -> FakeSocket? {
        guard let session = try? await speech.open(languages) else { check(false, "a session opens"); return nil }
        listen(session)
        return platform.socket
    }
    var next = await open(.init(source: "ko", target: "ja"))
    check(platform.calls.last?.body.contains(#""source":"ko""#) == true && platform.calls.last?.body.contains(#""target":"ja""#) == true, "a chosen pair is asked for")
    next?.refuse("LimitExceededException")
    check(await wait { ended } && reason == .busy && next?.closed == true, "a refusal after connecting ends it, and its socket is closed")
    next = await open(); next?.lose()
    check(await wait { ended } && reason == .network, "a lost connection is the network")
    platform.reachable = false
    next = await open(); next?.lose()
    check(await wait { ended } && reason == .blocked && TranslationProblem.blocked.message.contains("8443"), "never connected while the platform answers: the port is named")
    speech.timing.dead = 1
    _ = await open()
    check(await wait { ended } && reason == .blocked, "also when the network just swallows it")
    platform.reachable = true
    next = await open()
    for _ in 0..<30 { next?.answer(#"{"Transcript":{"Results":[]}}"#); await pause(0.05) }
    check(!ended, "answers in silence keep it alive")
    check(await wait { ended } && reason == .network, "without them it is dead")
    speech.timing.dead = 60
    _ = await wait { stored().isEmpty }
    check(stored().isEmpty && platform.sockets.allSatisfy(\.closed), "every one of them is given back and closed")

    // Longer than one session may last: the next one takes over at a pause.
    func piece(_ level: Int16) -> Data { (0..<1600).map { ($0 % 2 == 0 ? level : -level).littleEndian }.withUnsafeBytes { Data($0) } }
    let speech1 = piece(4_000), room = piece(20), silence = Data(count: 3200), end = SpeechWire.audio(Data())
    func words(_ id: String, final: Bool = true) -> String {
        #"{"Transcript":{"Results":[{"ResultId":"\#(id)","IsPartial":\#(!final),"Alternatives":[{"Transcript":"\#(id)"}]}]}}"#
    }
    let nothing = #"{"Transcript":{"Results":[]}}"#
    @MainActor func overlap(_ patience: Double = 60) async -> (SpeechSession, FakeSocket, FakeSocket)? {
        speech.timing.patience = patience
        platform.seconds = 6
        speech.timing.lead = 5.9
        let before = platform.sockets.count
        guard let session = try? await speech.open(both), let old = platform.socket else { check(false, "a session opens"); return nil }
        listen(session)
        platform.seconds = 3300
        guard await wait(5, { platform.sockets.count == before + 2 }), let new = platform.socket else { check(false, "the next session opens before the end"); return nil }
        return (session, old, new)
    }
    if let (session, old, new) = await overlap() {
        for _ in 0..<6 { session.send(room) }
        check(!old.sent.contains(end) && new.sent.allSatisfy { $0 == SpeechWire.audio(silence) } && new.sent.count == 6, "until it answers, the next one hears silence and the pause is not used")
        for _ in 0..<5 { session.send(speech1) }
        new.answer(nothing)
        await pause(0.1)
        for _ in 0..<3 { session.send(speech1); session.send(room) }
        check(!old.sent.contains(end) && old.sent.count == 17, "in the middle of speech it still waits")
        for _ in 0..<4 { session.send(room) }
        let handed = new.sent.count
        session.send(speech1)
        check(old.sent.last == end && old.sent.filter { $0 == end }.count == 1 && new.sent.count == handed + 1 && new.sent.last == SpeechWire.audio(speech1),
              "at a pause it takes over: the old one hears the end, and the next word goes to the new one only")
        new.answer(words("new"))
        await pause(0.1)
        check(!heard.contains { $0?.id == "new" }, "what the new one hears waits")
        old.answer(words("old"))
        await pause(0.05)
        old.lose()
        check(await wait { heard.compactMap { $0?.id } == ["old", "new"] } && old.closed && !new.closed && !ended, "for the last words of the old one, so the order is that of the speech")
        check(await wait { stored().count == 1 }, "then only the new session is left")
        let id = stored().first ?? "?"
        _ = try? await speech.translate("x", from: "en", to: "ko", previous: [])
        check(platform.calls.last?.path.contains("/\(id)/") == true, "which translates from now on")
        session.close()
    }
    if let (session, old, new) = await overlap(0.3) {
        new.answer(nothing)
        await pause(0.4)
        session.send(speech1)
        check(old.sent.last == end, "speech without a pause is not waited for longer than that")
        new.answer(words("new"))
        check(await wait { heard.contains { $0?.id == "new" } } && old.closed, "an old one that says nothing more holds the captions up only for a moment")
        session.close()
    }
    if let (session, old, new) = await overlap() {
        new.refuse("LimitExceededException")
        _ = await wait { new.closed }
        for _ in 0..<6 { session.send(room) }
        old.answer(words("on"))
        check(await wait { heard.contains { $0?.id == "on" } } && !old.sent.contains(end) && !ended, "a next one that is refused changes nothing")
        session.close()
    }
    if let (session, old, new) = await overlap() {
        new.answer(nothing)
        await pause(0.1)
        old.lose()
        _ = await wait { old.closed }
        session.send(speech1)
        check(new.sent.last == SpeechWire.audio(speech1) && !ended, "when the old one is lost early, the next one takes over at once")
        session.close()
    }
    check(await wait { stored().isEmpty } && platform.sockets.allSatisfy(\.closed), "and every session is given back")
    speech.timing.lead = 0.1
    platform.seconds = 0.4
    let only = await open()
    platform.answers = [("/sessions", 429, #"{"code":"limit_reached"}"#)]
    check(await wait { ended } && reason == nil && only?.closed == true, "without a next session it ends in time")
    platform.seconds = 3300
    _ = await wait { stored().isEmpty }

    // Sessions that could not be given back.
    next = await open()
    platform.offline = true
    next?.lose()
    _ = await wait { ended }
    await pause(0.05)
    check(stored().count == 1, "one that cannot be given back is remembered")
    platform.offline = false
    Settings.translationSessions["old"] = 1
    let deleted = platform.count("DELETE")
    await platform.made().cleanUp()
    check(stored().isEmpty && platform.count("DELETE") == deleted + 1, "the next launch gives it back, and forgets one that is long over")
    let live = await open()
    await speech.cleanUp()
    check(stored().count == 1 && live?.closed == false, "a session in use is left alone")
    live?.lose()
    _ = await wait { stored().isEmpty }
    let task = Task { try await speech.open(both) }
    task.cancel()
    let late = try? await task.value
    late?.close()
    check(await wait { stored().isEmpty } && platform.hashed && platform.routed && platform.sockets.allSatisfy(\.closed), "a start that was cancelled leaves nothing reserved, and every request went to the right place with its hash")
}
