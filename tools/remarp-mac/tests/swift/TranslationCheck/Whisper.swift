import Foundation

// MARK: Which of the two gives the captions

private func said(_ id: String, _ start: Double, _ end: Double, _ language: String? = "ko-KR", words: Int = 3, final: Bool = true) -> SpeechSegment {
    let list = (0..<words).map { SpeechSegment.Word(text: "\(id)\($0)", start: start + Double($0) * (end - start) / Double(max(words, 1))) }
    return SpeechSegment(id: id, text: list.map(\.text).joined(separator: " "), isFinal: final, language: language, start: start, end: end, words: list)
}
private func whispered(_ id: String, _ start: Double, _ end: Double) -> SpeechSegment {
    SpeechSegment(id: id, text: id, isFinal: true, language: "ko-KR", start: start, end: end)
}
private func ids(_ sentences: [SpeechSegment]) -> [String] { sentences.filter(\.isFinal).map(\.id) }

func checkJoin() {
    // Korean and English both ways.
    var join = SpeechJoin(twoWay: true)
    check(join.takeOver(clock: 1) == nil, "Whisper cannot take over before Transcribe has finished a sentence")
    check(ids(join.transcribe([said("a", 0, 3)], clock: 4).captions) == ["a"] && join.takeOver(clock: 9) == nil, "nor when that sentence is long ago")
    check(ids(join.transcribe([said("b", 5, 6, "en-US")], clock: 7).captions) == ["b"] && join.takeOver(clock: 7) == nil, "nor after English")
    check(ids(join.transcribe([said("c", 7, 7.5, words: 1)], clock: 8).captions) == ["c"] && join.takeOver(clock: 8) == nil, "nor after a single word")
    check(ids(join.transcribe([said("d", 8, 10)], clock: 11).captions) == ["d"] && join.takeOver(clock: 11) == 10 && join.whispering, "it takes over at the end of a Korean sentence")
    check(join.transcribe([said("e", 10.2, 13)], clock: 14).captions.isEmpty, "then Transcribe's Korean is not shown")
    check(ids(join.whisper(whispered("W1", 10.1, 13.2), now: 0)) == ["W1"], "Whisper's is, once Transcribe has heard that stretch too")
    check(join.whisper(whispered("W1", 10.1, 13.2), now: 0).isEmpty, "and only once")
    check(join.whisper(whispered("W2", 13.4, 16), now: 1).isEmpty && ids(join.transcribe([said("f", 13.5, 15.8)], clock: 17).captions) == ["W2"], "a faster Whisper waits for Transcribe")
    check(join.whisper(SpeechSegment(id: "none", text: "", isFinal: true, language: nil, start: 16, end: 17), now: 1).isEmpty, "an empty sentence is no caption")

    // English comes: what was Korean stays Whisper's, the rest is Transcribe's.
    check(join.whisper(whispered("W3", 17, 19), now: 2).isEmpty && join.whisper(whispered("wrong", 19.2, 22), now: 2).isEmpty, "two more wait")
    let english = join.transcribe([said("g", 19.1, 22, "en-US")], clock: 23)
    check(ids(english.captions) == ["W3", "g"] && english.leave && !join.whispering, "at English the Korean before it is finished, and English written as Korean is dropped")
    check(join.whisper(whispered("late", 22, 24), now: 3).isEmpty, "nothing of Whisper follows")
    check(ids(join.transcribe([said("h", 22.5, 25)], clock: 26).captions) == ["h"], "Transcribe goes on")

    // It fails in the middle of what Transcribe has already finished.
    check(join.takeOver(clock: 26) == 25, "it takes over again")
    _ = join.whisper(whispered("W4", 25.1, 27), now: 0)
    check(ids(join.transcribe([said("i", 25.2, 29, words: 4)], clock: 30).captions) == ["W4"] && join.transcribe([said("j", 29.5, 31)], clock: 32).captions.isEmpty, "two sentences of Transcribe are kept")
    let back = join.giveBack()
    check(back.map(\.text) == ["i2 i3", "j0 j1 j2"] && back.map(\.start).first == 27.1, "when it fails, only the words after its last caption are shown (\(back.map(\.text)))")
    check(join.giveBack().isEmpty, "once")

    // Waiting has an end.
    _ = join.transcribe([said("k", 32, 34)], clock: 35)
    check(join.takeOver(clock: 35) == 34, "it takes over a third time")
    _ = join.whisper(whispered("W5", 34.1, 37), now: 100)
    check(join.due(now: 105).captions.isEmpty && ids(join.due(now: 106).captions) == ["W5"], "a sentence that Transcribe does not finish is shown after six seconds")
    _ = join.whisper(whispered("wrong", 37.2, 40), now: 110)
    _ = join.transcribe([said("l", 37.3, 40, "en-US", final: false)], clock: 41)
    let doubt = join.due(now: 117)
    check(doubt.captions.isEmpty && doubt.leave && !join.whispering, "not if Transcribe is writing English there")
    check(ids(join.transcribe([said("l", 37.3, 41, "en-US")], clock: 42).captions) == ["l"], "which then becomes the caption")
    _ = join.transcribe([said("m", 42, 44)], clock: 45); _ = join.takeOver(clock: 45)
    _ = join.transcribe([said("n", 44.1, 44.5, "en-US", words: 1)], clock: 46)
    check(join.whispering, "one word that looks English changes nothing")
    check(join.whisper(whispered("W6", 44.6, 47), now: 0).isEmpty && ids(join.transcribeLost()) == ["W6"], "when Transcribe is lost, what waited for it is shown")
    check(ids(join.whisper(whispered("W7", 47.1, 49), now: 0)) == ["W7"], "and nothing waits while it is away")
    _ = join.transcribe([said("o", 45, 49.5)], clock: 50)
    check(!join.alone, "until its first sentence")

    // A Korean speaker only.
    var korean = SpeechJoin(twoWay: false)
    _ = korean.transcribe([said("a", 0, 1, nil, words: 1)], clock: 2)
    check(korean.takeOver(clock: 2) == 1 && ids(korean.whisper(whispered("W1", 1, 5), now: 0)) == ["W1"], "for a Korean speaker nothing has to be confirmed")
    check(!korean.transcribe([said("b", 1, 5, "en-US")], clock: 6).leave, "and no language ends it")

    // What the two say.
    let timed = try? SpeechWire.segments(SpeechWire.frame([(":message-type", "event"), (":event-type", "TranscriptEvent")], Data(#"{"Transcript":{"Results":[{"ResultId":"r","StartTime":1.5,"EndTime":2.5,"IsPartial":false,"Alternatives":[{"Transcript":"네, 그래요.","Items":[{"Content":"네","StartTime":1.5,"Type":"pronunciation"},{"Content":",","StartTime":1.6,"Type":"punctuation"},{"Content":"그래요","StartTime":2,"Type":"pronunciation"},{"Content":".","Type":"punctuation"}]}]}]}}"#.utf8)))
    check(timed?.first?.start == 1.5 && timed?.first?.end == 2.5 && timed?.first?.words == [.init(text: "네,", start: 1.5), .init(text: "그래요.", start: 2)], "Transcribe's times and words are read")
    func told(_ json: String) -> SpeechWire.Whisper? { SpeechWire.whisper(Data(json.utf8)) }
    check(told(#"{"type":"final","text":" 네. ","start":0.5,"end":2}"#) == .sentence("네.", start: 0.5, end: 2) && told(#"{"type":"refused","reason":"full"}"#) == .refused("full")
          && told(#"{"type":"new"}"#) == .other && told("?") == nil && told(#"{"type":"final","text":"x","start":3,"end":2}"#) == nil, "Whisper's messages are read, new ones are ignored, broken ones are not")
}

// MARK: Two connections

/// A talk in Korean that has just connected to Whisper.
@MainActor private final class Attempt {
    let platform = FakePlatform(), session: SpeechSession, stream: FakeSocket, whisper: FakeSocket
    private let speech: PlatformSpeech
    private(set) var heard: [SpeechSegment] = [], ended = false

    init?(_ what: String, _ languages: TranslationLanguages, _ timing: PlatformSpeech.Timing) async {
        let platform = platform
        platform.name = what.replacingOccurrences(of: " ", with: "-")
        platform.place = FakePlatform.ready
        speech = platform.made()
        speech.timing = timing
        guard let session = try? await speech.open(languages), let stream = platform.streams.last else { return nil }
        stream.answer(#"{"Transcript":{"Results":[]}}"#)
        guard await wait(10, { !platform.whispers.isEmpty }), let whisper = platform.whispers.last else { return nil }
        self.session = session
        self.stream = stream
        self.whisper = whisper
        Task { @MainActor in
            do { for try await segment in session.segments { if let segment, segment.isFinal { heard.append(segment) } } } catch {}
            ended = true
        }
    }
}

/// The real socket, which finds nobody at this address: a redirect is refused, wherever it leads.
@MainActor func checkRedirect() {
    let here = URL(string: "wss://127.0.0.1:1/live-stt/ws")!, elsewhere = URLRequest(url: URL(string: "wss://elsewhere.test/live-stt/ws")!)
    let socket = WebSpeechSocket(here)
    var answered = false, followed: URLRequest?
    let answer = HTTPURLResponse(url: here, statusCode: 302, httpVersion: nil, headerFields: ["Location": "wss://elsewhere.test/live-stt/ws"])!
    (socket as URLSessionTaskDelegate).urlSession?(.shared, task: URLSession.shared.dataTask(with: here), willPerformHTTPRedirection: answer,
                                                   newRequest: elsewhere) { answered = true; followed = $0 }
    check(answered && followed == nil, "the sound and the sign-in follow no redirect")
    socket.close()
}

@MainActor func checkWhisper() async {
    Settings.translationSessions = [:]
    let platform = FakePlatform(), speech = platform.made()
    speech.timing = .init(lead: 0.1, dead: 60, patience: 60, tail: 0.2, retries: [0.05, 0.05, 0.05], whisper: 0.1)
    var heard: [SpeechSegment] = [], ended = false
    @MainActor func open(_ languages: TranslationLanguages = .init()) async -> (SpeechSession, FakeSocket)? {
        guard let session = try? await speech.open(languages), let stream = platform.streams.last else { check(false, "a session opens"); return nil }
        heard = []; ended = false
        Task { @MainActor in
            do { for try await segment in session.segments { if let segment, segment.isFinal { heard.append(segment) } } } catch {}
            ended = true
        }
        return (session, stream)
    }
    func piece(_ index: Int) -> Data { (0..<1600).map { _ in Int16(index).littleEndian }.withUnsafeBytes { Data($0) } }
    /// Sends the sound of these seconds; each tenth has its own value.
    @MainActor func speak(_ session: SpeechSession, _ from: Double, _ to: Double) { for i in Int(from * 10)..<Int(to * 10) { session.send(piece(i)) } }
    func result(_ id: String, _ start: Double, _ end: Double, _ language: String = "ko-KR") -> String {
        #"{"Transcript":{"Results":[{"ResultId":"\#(id)","StartTime":\#(start),"EndTime":\#(end),"IsPartial":false,"LanguageCode":"\#(language)","Alternatives":[{"Transcript":"\#(id) x","Items":[{"Content":"\#(id)","StartTime":\#(start),"Type":"pronunciation"},{"Content":"x","StartTime":\#(end - 0.5),"Type":"pronunciation"}]}]}]}}"#
    }
    func final(_ text: String, _ start: Double, _ end: Double) -> String { #"{"type":"final","text":"\#(text)","start":\#(start),"end":\#(end)}"# }
    let ready = #"{"type":"ready","sessionId":"x","expiresAt":9999999999}"#
    @MainActor func asked(_ method: String) -> Int { platform.count(method, "/whisper") }

    // A server without it, from the start to the end of a talk with two sessions.
    for languages in [TranslationLanguages(), .init(source: "ko", target: "en")] {
        // The next session comes after 3 seconds and has 1.5 to take over.
        platform.seconds = 6
        speech.timing.lead = 3
        let asks = platform.count("GET", "/translation"), before = platform.streams.count
        if let (session, stream) = await open(languages) {
            speak(session, 0, 4)
            stream.answer(result("a", 0, 2)); stream.answer(result("b", 2, 4))
            check(await wait { platform.streams.count == before + 2 }, "the next session comes")
            platform.streams.last?.answer(#"{"Transcript":{"Results":[]}}"#); await pause(0.1)
            for _ in 0..<10 { session.send(Data(count: 3200)) }
            check(await wait { stream.closed }, "and takes over")
            check(heard.map(\.id) == ["a", "b"] && !ended && platform.whispers.isEmpty, "a server without Whisper captions with Transcribe")
            session.close(); await pause(0.1)
            check(!platform.calls.contains { $0.path.hasSuffix("/whisper") } && platform.count("GET", "/translation") == asks + 1, "it is asked once what it has, and never for Whisper")
        }
    }
    platform.seconds = 3300
    speech.timing.lead = 0.1
    platform.place = FakePlatform.ready

    // Languages without Korean.
    if let (session, stream) = await open(.init(source: "en", target: "ko")) {
        stream.answer(result("a", 0, 2)); await pause(0.2)
        check(asked("POST") == 0 && platform.whispers.isEmpty, "nor is it for an English speaker")
        session.close()
    }

    // Both ways: asked at the first Korean sentence, used from the next.
    platform.place = #"{"state":"starting","retryAfter":5}"#
    if let (session, stream) = await open() {
        speak(session, 0, 3)
        stream.answer(result("hello", 0, 2.5, "en-US")); await pause(0.15)
        check(asked("POST") == 0, "English alone does not start a host")
        speak(session, 3, 6); stream.answer(result("하나", 3, 5.5))
        check(await wait { asked("GET") >= 2 } && asked("POST") == 1 && platform.whispers.isEmpty, "a Korean sentence asks once, then only looks whether the host is ready")
        platform.place = FakePlatform.ready
        check(await wait { !platform.whispers.isEmpty } && platform.whispers.last?.texts.first?.contains(#""type":"start""#) == true
              && platform.whispers.last?.texts.first?.contains(#""token":"old""#) == true, "then it connects with the sign-in")
        guard let whisper = platform.whispers.last else { return }
        whisper.say(ready); await pause(0.1)
        speak(session, 6, 9)
        check(whisper.sent.isEmpty, "it hears nothing before it takes over")
        stream.answer(result("둘", 6, 7.5))
        check(await wait { !whisper.sent.isEmpty } && whisper.sent == (75..<90).map(piece), "it takes over at the end of a sentence and gets the sound since then, no more and no less (\(whisper.sent.count))")
        speak(session, 9, 12)
        check(whisper.sent.count == 45 && whisper.sent.last == piece(119) && stream.sent.count == 120, "then both hear the talk")
        whisper.say(final("셋", 0.1, 3)); await pause(0.05)
        stream.answer(result("transcribe", 7.6, 10.5))
        check(await wait { heard.map(\.text) == ["hello x", "하나 x", "둘 x", "셋"] } && heard.last?.language == "ko-KR" && abs((heard.last?.end ?? 0) - 10.5) < 0.001, "Whisper's sentence is the caption, on the common clock (\(heard.map(\.text)))")
        stream.answer(result("bye", 10.6, 12, "en-US"))
        check(await wait { heard.last?.text == "bye x" } && whisper.closed && whisper.texts.last == #"{"type":"stop"}"#, "at English it stops, and Transcribe goes on")
        check(await wait { asked("DELETE") == 1 }, "and the place is free for somebody else")
        let posts = asked("POST"), connections = platform.whispers.count
        await pause(0.3) // it looks twice a second, here every 0.05, and then starts to count anew
        speak(session, 12, 15); stream.answer(result("넷", 12, 14)); await pause(2)
        check(asked("POST") == posts && platform.whispers.count == connections, "one Korean sentence does not bring it back")
        stream.answer(result("다섯", 14, 15))
        check(await wait(12) { platform.whispers.count == connections + 1 } && heard.last?.text == "다섯 x", "two in a row do")

        // It fails while it gives the captions.
        guard let second = platform.whispers.last else { return }
        second.say(ready); await pause(0.1)
        speak(session, 15, 18); stream.answer(result("여섯", 15, 17)); _ = await wait { !second.sent.isEmpty }
        speak(session, 18, 20); stream.answer(result("일곱", 17.2, 19)); await pause(0.1)
        check(heard.last?.text == "여섯 x", "a sentence is Whisper's to give")
        second.lose()
        check(await wait { heard.last?.text == "일곱 x" } && !ended, "when it is lost, Transcribe's own sentence is shown at once")
        check(asked("DELETE") == 1, "and the place is kept for the next try")
        check(await wait(12) { platform.whispers.count == connections + 2 } && heard.map(\.text).filter { $0 == "일곱 x" }.count == 1, "and it is asked for again later")

        // Transcribe fails while Whisper gives the captions.
        guard let third = platform.whispers.last else { return }
        third.say(ready); await pause(0.1)
        speak(session, 20, 23); stream.answer(result("여덟", 20, 22)); _ = await wait { !third.sent.isEmpty }
        let streams = platform.streams.count, moves = asked("POST")
        stream.lose()
        third.say(final("아홉", 0.1, 2))
        check(await wait { heard.last?.text == "아홉" } && !ended, "without Transcribe its sentences do not wait")
        check(await wait { platform.streams.count == streams + 1 && asked("POST") == moves + 1 && Settings.translationSessions.count == 1 } && !third.closed,
              "Transcribe is connected again, and the place moves to the new session before the old one ends")
        let order = platform.calls.map { "\($0.method) \($0.path.components(separatedBy: "/").suffix(2).joined(separator: "/"))" }
        check((order.lastIndex { $0.hasPrefix("POST s") && $0.hasSuffix("/whisper") } ?? 99) < (order.lastIndex { $0.hasPrefix("DELETE") } ?? 0), "in that order")
        guard let fresh = platform.streams.last else { return }
        speak(session, 23, 26)
        check(fresh.sent.count == 30, "it gets no old sound")
        fresh.answer(result("english", 1, 2.5, "en-US"))
        check(await wait { heard.last?.text == "english x" } && abs((heard.last?.start ?? 0) - 24) < 0.001 && third.closed, "and its times count from where it began")
        session.close()
        check(await wait { ended && Settings.translationSessions.isEmpty } && platform.sockets.allSatisfy(\.closed), "the end closes both and gives the session back")
    }

    // A Korean speaker: asked for at once. How it can be refused or go wrong.
    // Each has its own platform, so they run at the same time.
    let korean = TranslationLanguages(source: "ko", target: "en"), timing = speech.timing
    var attempts: [Task<Void, Never>] = []
    @MainActor func attempt(_ what: String, _ work: @escaping @MainActor (Attempt) async -> Void) {
        attempts.append(Task { @MainActor in
            guard let attempt = await Attempt(what, korean, timing) else { check(false, "\(what): it connects"); return }
            await work(attempt)
            check(!attempt.ended && !attempt.stream.closed, "\(what): Transcribe goes on")
            attempt.session.close()
        })
    }
    attempt("full") { a in
        a.whisper.say(#"{"type":"refused","reason":"full"}"#); await pause(0.4)
        check(a.whisper.closed && a.platform.whispers.last === a.whisper, "a full host is not asked again at once")
        check(await wait(12) { a.platform.whispers.last !== a.whisper }, "but later")
    }
    attempt("unauthorized") { a in
        a.whisper.end(4401)
        check(await wait { a.platform.whispers.last !== a.whisper } && a.platform.whispers.last?.texts.first?.contains(#""token":"new""#) == true, "a refused sign-in is refreshed once")
        let second = a.platform.whispers.last
        second?.end(4401); await pause(0.8)
        check(a.platform.whispers.last === second, "and not again soon")
    }
    attempt("bad request") { a in
        a.whisper.end(4400); await pause(1)
        check(a.platform.whispers.last === a.whisper, "a mistake in the message is not repeated")
    }
    attempt("never ready") { a in
        check(await wait { a.whisper.closed }, "a server that never becomes ready is left")
    }
    attempt("unused") { a in
        a.whisper.say(ready)
        await pause(3)
        check(!a.whisper.closed && a.whisper.texts.contains { $0.contains(#""type":"token""#) }, "the sign-in is shown again to keep the place")
        check(await wait(12) { a.whisper.closed }, "a place that nobody uses is given up")
        check(await wait { a.platform.count("DELETE", "/whisper") == 1 }, "and freed")
    }
    attempt("silent") { a in
        a.whisper.takesTokens = false
        a.whisper.say(ready)
        check(await wait(8) { a.whisper.closed }, "without an answer to the sign-in the connection is dead")
    }
    attempt("backlog") { a in
        a.whisper.say(ready); await pause(0.1)
        speak(a.session, 0, 3); a.stream.answer(result("a", 0, 2)); _ = await wait { !a.whisper.sent.isEmpty }
        a.whisper.waiting = 200_000
        check(await wait { a.whisper.closed }, "sound that does not leave ends it")
    }
    attempt("behind") { a in
        a.whisper.say(ready); await pause(0.1)
        speak(a.session, 0, 3); a.stream.answer(result("a", 0, 2)); _ = await wait { !a.whisper.sent.isEmpty }
        for second in 3..<36 { speak(a.session, Double(second), Double(second + 1)); await pause(0.005) }
        a.whisper.say(final("late", 0, 1))
        check(await wait { a.whisper.closed } && a.heard.map(\.text) == ["a x"], "captions half a minute late are not shown")
    }
    for attempt in attempts { await attempt.value }
    _ = await wait { Settings.translationSessions.isEmpty }

    // Captions of two connections in one talk.
    var names: [String] = []
    for _ in 0..<2 {
        guard let (session, stream) = await open(TranslationLanguages(source: "ko", target: "en")) else { return }
        let before = platform.whispers.count
        stream.answer(#"{"Transcript":{"Results":[]}}"#)
        guard await wait(10, { platform.whispers.count > before }), let whisper = platform.whispers.last else { check(false, "Whisper is connected"); return }
        whisper.say(ready); await pause(0.1)
        speak(session, 0, 3); stream.answer(result("a\(before)", 0, 2)); _ = await wait { !whisper.sent.isEmpty }
        whisper.say(final("b", 0.1, 1)); _ = await wait { heard.count == 2 }
        names += heard.map(\.id)
        session.close()
        _ = await wait { Settings.translationSessions.isEmpty }
    }
    check(names.count == 4 && Set(names).count == 4, "no two sentences share an ID, also after connecting again")

    for other in ["wss://elsewhere.test/live-stt/ws", "wss://platform.test:8443/live-stt/ws"] {
        platform.place = #"{"state":"ready","url":"\#(other)"}"#
        let known = platform.sockets.count
        if let (session, stream) = await open(korean) {
            stream.answer(#"{"Transcript":{"Results":[]}}"#); await pause(0.4)
            check(platform.sockets.count == known + 1, "the sign-in goes to no other server (\(other))")
            session.close()
        }
        _ = await wait { Settings.translationSessions.isEmpty }
    }
    platform.place = #"{"state":"ready","url":"wss://platform.test:443/live-stt/ws"}"#
    check(await speech.whisper("s", start: true).url?.port == 443, "the platform's own port may be written out")
    checkRedirect()

    // A server that offered it and has it no longer.
    platform.place = FakePlatform.ready
    let posts = asked("POST"), connections = platform.whispers.count
    platform.answers = [("/whisper", 404, "<html>")]
    if let (session, stream) = await open(.init(source: "ko", target: "en")) {
        speak(session, 0, 2); stream.answer(result("a", 0, 2))
        check(await wait { asked("POST") == posts + 1 }, "Whisper is asked for")
        await pause(1)
        speak(session, 2, 4); stream.answer(result("b", 2, 4)); await pause(0.1)
        check(heard.map(\.id) == ["a", "b"] && !ended && asked("POST") == posts + 1 && platform.whispers.count == connections, "a missing route changes nothing and is not asked again soon")
        session.close()
    }
}
