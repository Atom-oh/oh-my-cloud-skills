import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

// MARK: Languages, captions and sound

func checkParts() {
    typealias L = TranslationLanguages
    let first = L()
    check(first.twoWay && first.title == "한국어 ↔ 영어" && first.caption(for: "ko") == "en" && first.caption(for: "en") == "ko",
          "Korean and English both ways is the default")
    check(first.spoken("안녕하세요", recognized: nil) == "ko" && first.spoken("Hello", recognized: nil) == "en"
          && first.spoken("OK", recognized: "ko-KR") == "ko", "a sentence's language is what was recognized, else its script")
    var pair = L(source: "ko", target: "en")
    check(pair.title == "한국어 → 영어" && pair.caption(for: "ko") == "en" && pair.spoken("Hello", recognized: "en-US") == "ko",
          "a chosen pair does not change with what is heard")
    pair.choose(source: "en")
    check(pair == L(source: "en", target: "ko"), "the speaker's language cannot be the captions' too: they change places")
    pair.choose(target: "en")
    check(pair == L(source: "ko", target: "en"), "and back from the other side")
    var valid = true
    for a in L.sources { for b in L.targets { for c in L.sources {
        var tried = L()
        tried.choose(source: a); tried.choose(target: b); valid = valid && tried.target == b && tried.source != b
        tried.choose(source: c); valid = valid && tried.source == c && tried.target != c && tried.target != L.auto
    } } }
    check(valid && L(source: "xx", target: "auto") == L(), "no choice and no stored value leaves the same language twice or an unknown one")
    let messages: [TranslationProblem] = [.systemTooOld, .microphoneDenied, .noAudio, .signInRequired, .notAllowed, .limited(nil), .tooManySessions,
                                          .language, .network, .blocked, .busy, .translation, .unavailable, .silence, .sleep]
    check(Set(messages.map(\.message)).count == messages.count && TranslationProblem.limited("내일 09:00").message.contains("내일 09:00"),
          "no two problems read the same, and a used-up limit says when it returns")
    func filler(_ text: String) -> Bool { SpeechSegment(id: "", text: text, isFinal: true, language: nil).isFiller }
    check(filler("어...") && filler("Um, uh.") && filler("?") && !filler("네") && !filler("Umbrella") && !filler("3"), "hesitation is told from words")

    var track = CaptionTrack()
    let a = CaptionLine(id: "a", text: "First."), b = CaptionLine(id: "b", text: "Second."), c = CaptionLine(id: "c", text: "Third.")
    check(track.update([a], now: 0) == ["First."] && track.update([a, b], now: 1) == ["First.", "Second."]
          && track.update([a, b, c], now: 2) == ["Second.", "Third."], "the last two lines are on screen")
    let hold = CaptionTrack.hold("Second.")
    check(track.update([a, b, c], now: 1.1 + hold) == ["Third."] && track.update([a, b, c], now: 60) == [], "each line leaves after its reading time")
    check(CaptionTrack.hold(String(repeating: "가", count: 600)) == 12 && CaptionTrack.hold("") == 4, "between 4 and 12 seconds")

    /// Feeds `seconds` of a tone through the mixer in Core Audio's small buffers.
    func mixed(rate: Double, skip: Int, microphone: Int, channels: [Int], seconds: Double, _ value: (_ channel: Int, _ time: Double) -> Double) -> [Int16] {
        var mixer = SpeechMixer(skip: skip, microphone: microphone, rate: rate), out = Data(), sizes = Set<Int>(), frame = 0
        let total = Int(rate * seconds)
        while frame < total {
            let count = min(512, total - frame)
            var base = 0
            let raw: [[Float]] = channels.map { width in
                defer { base += width }
                return (0..<count * width).map { Float(value(base + $0 % width, Double(frame + $0 / width) / rate)) }
            }
            var buffers: [SpeechMixer.Buffer] = []
            func feed(_ index: Int) {
                guard index < raw.count else {
                    for piece in mixer.add(buffers) { sizes.insert(piece.count); out.append(piece) }
                    return
                }
                raw[index].withUnsafeBufferPointer { buffers.append(.init(channels: channels[index], samples: $0)); feed(index + 1) }
            }
            feed(0)
            frame += count
        }
        check(sizes == [3200], "\(Int(rate)) Hz comes out in tenths of a second")
        return out.withUnsafeBytes { bytes in stride(from: 0, to: bytes.count, by: 2).map { Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: Int16.self)) } }
    }
    func level(_ samples: [Int16]) -> Double { sqrt(samples.map { Double($0) * Double($0) }.reduce(0, +) / Double(max(samples.count, 1))) / 32_767 }
    func crossings(_ samples: [Int16]) -> Int { zip(samples, samples.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count }
    for rate in [48_000.0, 44_100, 24_000, 16_000, 8_000] {
        let tone = mixed(rate: rate, skip: 0, microphone: 1, channels: [1, 2], seconds: 1) { channel, time in channel == 0 ? 0.5 * sin(2 * .pi * 440 * time) : 0 }
        check(tone.count == 16_000 && abs(crossings(tone) - 880) <= 3 && abs(level(tone) - 0.5 / 2.0.squareRoot()) < 0.02,
              "a 440 Hz voice at \(Int(rate)) Hz keeps its pitch, length and level (\(tone.count), \(crossings(tone)), \(level(tone)))")
    }
    let system = mixed(rate: 48_000, skip: 0, microphone: 1, channels: [1, 2], seconds: 0.5) { channel, _ in channel == 0 ? 0.1 : 0.3 }
    check(system.allSatisfy { abs(Double($0) / 32_767 - 0.4) < 0.001 }, "the microphone and the Mac's sound are added, stereo not twice")
    let headset = mixed(rate: 48_000, skip: 1, microphone: 0, channels: [1, 2], seconds: 0.5) { channel, _ in channel == 0 ? 0.9 : 0.3 }
    check(headset.allSatisfy { abs(Double($0) / 32_767 - 0.3) < 0.001 }, "an input that was not chosen is left out")
    let loud = mixed(rate: 48_000, skip: 0, microphone: 1, channels: [1, 2], seconds: 0.5) { _, _ in 0.9 }
    check(loud.allSatisfy { $0 == 32_767 }, "too loud a sum is cut, not wrapped around")
    let high = mixed(rate: 48_000, skip: 0, microphone: 1, channels: [1], seconds: 0.5) { _, time in 0.5 * sin(2 * .pi * 15_000 * time) }
    check(level(high) < 0.12, "sound above what 16 kHz carries is mostly removed (\(level(high)))")
    /// The pieces at whose end a pause lasts, for sound of these levels.
    func paused(_ levels: [Double]) -> [Int] {
        var pauses = SpeechPauses(), out: [Int] = []
        for (index, level) in levels.enumerated() {
            let piece = (0..<1600).map { Int16(level * sin(Double($0) * 0.35)).littleEndian }.withUnsafeBytes { Data($0) }
            if pauses.add(piece) { out.append(index) }
        }
        return out
    }
    let voice = (0..<30).map { [6000.0, 3000, 1500, 5000, 900][$0 % 5] }
    for noise in [0.0, 80, 300] {
        let found = paused([Double](repeating: noise, count: 5) + voice.map { $0 + noise } + [Double](repeating: noise, count: 6) + voice.map { $0 + noise })
        check(found == [3, 4, 38, 39, 40], "in a room at level \(Int(noise)) a pause is found after 0.4 seconds, and none in speech (\(found))")
    }
    check(paused([100, 100, 100] + voice + [100, 100, 100] + voice).isEmpty, "a breath is not a pause")
    check(paused([Double](repeating: 50, count: 10) + [Double](repeating: 400, count: 400)).contains { $0 > 100 }, "a room that became louder is learnt")
    var empty = SpeechMixer(skip: 0, microphone: 1, rate: 48_000)
    check(empty.add([]).isEmpty && empty.add([.init(channels: 2, samples: UnsafeBufferPointer(start: nil, count: 0))]).isEmpty, "an empty buffer gives nothing")
}

// MARK: The switch

@MainActor func wait(_ seconds: Double = 5, _ done: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if done() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return done()
}
@MainActor func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

let fastTiming = LiveTranslation.Timing(retries: [0.02, 0.02, 0.02], busy: 1.5, tick: 0.03, silence: 60, stall: 60)

/// Turned off right after it was turned on, the capture's stop can come before its start.
@MainActor func checkCapture() async {
    var calls: [String] = []
    let late = CaptureGate("late")
    late.close { calls.append("close") }
    try? await late.open { calls.append("open") }
    check(calls == ["close"], "a capture that was stopped before it started never opens (\(calls))")
    calls = []
    let gate = CaptureGate("gate")
    try? await gate.open { calls.append("open") }
    gate.close { calls.append("close") }
    gate.queue.sync {}
    check(calls == ["open", "close"], "else it opens, and closes at the stop (\(calls))")
    var refused: TranslationProblem?
    do { try await CaptureGate("failing").open { throw TranslationProblem.noAudio } } catch { refused = error as? TranslationProblem }
    check(refused == .noAudio, "a capture that cannot open says why")
}

@MainActor func checkModel() async {
    let source = FakeSource(), service = FakeService()
    var made = 0, told: [TranslationProblem] = []
    let t = LiveTranslation { made += 1; return source }
    t.timing = fastTiming
    t.systemSupported = true
    t.onProblem = { told.append($0) }
    check(!t.included && !t.isOn && t.state == .off, "translation starts off")
    t.service = service
    t.presentationStarted(); t.presentationEnded(); t.sleep()
    await pause(0.1)
    check(made == 0 && service.checks == 0 && service.opened.isEmpty, "a presentation without it opens no sound and asks no server")

    // Before a presentation: the box, and what is missing.
    t.toggle()
    check(t.included && t.isChecking, "checking the box asks at once")
    check(await wait { !t.isChecking } && t.included && told.isEmpty && source.asked == 1 && service.checks == 1, "permissions and the account are fine, so it stays")
    check(source.started == 0 && service.opened.isEmpty, "and still nothing listens")
    t.toggle()
    check(!t.included, "the box clears without a question")
    t.toggle(); t.toggle()
    await pause(0.1)
    check(!t.included && !t.isChecking && told.isEmpty, "cleared while it asks, it stays clear")
    for problem in [TranslationProblem.signInRequired, .limited(nil), .language] {
        let asked = source.asked
        service.refusal = problem
        t.toggle()
        check(await wait { !t.isChecking } && told.last == problem && !t.included && source.asked == asked,
              "\(problem) is told before the presentation, without a permission question")
    }
    service.refusal = nil
    source.problem = .microphoneDenied
    t.toggle()
    check(await wait { !t.isChecking } && told.last == .microphoneDenied && !t.included, "a denied microphone clears the box")
    source.problem = nil
    t.systemSupported = false
    t.toggle()
    check(await wait { !t.isChecking } && told.last == .systemTooOld && !t.included, "an older macOS is named")
    t.systemSupported = true
    t.service = nil
    t.toggle()
    check(await wait { !t.isChecking } && told.last == .unavailable && !t.included, "no server is named")
    t.service = service

    // With the presentation.
    t.toggle()
    _ = await wait { !t.isChecking }
    t.presentationStarted()
    check(t.isOn && t.state == .starting, "it starts with the presentation")
    check(await wait { t.state == .on } && source.listening && service.live == 1 && service.opened == [TranslationLanguages()], "and listens")
    source.onAudio?(Data([1, 2]))
    check(service.last?.audio == [Data([1, 2])], "the sound goes to recognition")
    service.last?.say("1", "안녕하", "ko-KR", final: false)
    await pause(0.05)
    check(t.captions.isEmpty && service.requests.isEmpty, "an unfinished sentence is neither shown nor translated")
    service.last?.say("1", " 안녕하세요\n 여러분 ", "ko-KR")
    check(await wait { t.captions == ["[en] 안녕하세요 여러분"] } && service.requests == [.init(text: "안녕하세요 여러분", from: "ko", to: "en")], "a finished one is")
    service.last?.say("1", "안녕하세요 여러분", "ko-KR"); service.last?.say("2", "음...", "ko-KR"); service.last?.say("3", "Good morning.", "en-US")
    check(await wait { t.captions == ["[en] 안녕하세요 여러분", "[ko] Good morning."] } && service.requests.count == 2,
          "English goes the other way; a repeated sentence and hesitation are left out")
    service.delays["느린 문장"] = 0.2
    service.last?.say("4", "느린 문장", "ko-KR"); service.last?.say("5", "빠른 문장", "ko-KR")
    _ = await wait { t.captions.contains("[en] 빠른 문장") }
    check(await wait { t.captions == ["[en] 느린 문장", "[en] 빠른 문장"] }, "a slow translation takes its place in the order of speech")

    check(service.requests.last?.previous == ["안녕하세요 여러분", "느린 문장"], "each goes with what was said before in its language")

    // Another language during the presentation.
    let before = service.last
    t.choose(source: "en"); t.choose(target: "ko")
    check(await wait { t.state == .on && service.live == 1 && service.opened.last == TranslationLanguages(source: "en", target: "ko") }
          && before?.closed == true && t.captions.isEmpty && source.listening, "other languages start recognition again")
    check(Settings.translationLanguages == TranslationLanguages(source: "en", target: "ko"), "the languages are remembered")
    t.choose(source: "auto")
    _ = await wait { t.state == .on && service.live == 1 }

    // The network goes away and comes back.
    var opened = service.opened.count
    let lost = service.last
    service.openProblem = .network
    lost?.end(URLError(.networkConnectionLost))
    check(await wait { t.state == .reconnecting }, "a lost connection is named")
    service.openProblem = nil
    check(await wait { t.state == .on } && service.opened.count > opened && lost?.closed == true && service.live == 1 && source.listening, "and made again, still listening")
    service.last?.say("6", "다시 연결", "ko-KR")
    check(await wait { t.captions == ["[en] 다시 연결"] }, "with captions after it")
    service.last?.end()
    check(await wait { t.state == .on && service.live == 1 && service.last?.closed == false && service.sessions.count >= 2 }, "a session the server ends is replaced")
    opened = service.opened.count
    service.openProblem = .network
    service.last?.end()
    check(await wait { t.state == .failed(.network) } && !t.isOn && !source.listening && service.live == 0 && service.opened.count == opened + 3,
          "after three more tries it stops and says so")
    service.openProblem = nil

    // Refusals after connecting, and what counts as a try.
    t.toggle()
    _ = await wait { t.state == .on }
    let times = service.opened.count
    service.last?.end(TranslationProblem.busy)
    await pause(0.15)
    check(t.state == .reconnecting && service.opened.count == times, "a busy server is given more time")
    check(await wait { t.state == .on }, "before the next try")
    service.last?.end(TranslationProblem.blocked)
    check(await wait { service.opened.count == times + 2 && t.state == .on }, "a network that worked before is tried again")
    for _ in 0..<4 { let session = service.last; session?.end(); _ = await wait { service.last !== session || !t.isOn } }
    check(await wait { t.state == .failed(.network) }, "connections that hear nothing are not made for ever")
    service.openProblem = .blocked
    t.toggle()
    check(await wait { t.state == .failed(.blocked) }, "a blocked port is told at once at the start")
    service.openProblem = nil

    // Off, on, and quick changes.
    @MainActor func on() async { if !t.isOn { t.toggle() }; _ = await wait { t.state == .on } }
    @MainActor func quiet(_ what: String) async {
        let opened = service.opened.count
        await pause(0.15)
        check(!source.listening && service.live == 0 && service.opened.count == opened && t.captions.isEmpty, what)
    }
    await on()
    check(t.isOn, "it can be turned on again")
    t.toggle()
    check(!t.isOn && t.state == .off && !source.listening && service.live == 0, "turned off, it stops listening at once")
    service.openDelay = 0.1
    t.toggle(); await pause(0.03); t.toggle()
    await quiet("turned off while it connects, nothing is left open")
    t.toggle(); await pause(0.03); t.toggle(); t.toggle()
    check(await wait { t.state == .on } && service.live == 1 && source.listening, "off and on again ends on, once")
    service.openDelay = 0

    // A late translation belongs to a run that is over.
    service.delays["늦은 문장"] = 0.1
    service.last?.say("7", "늦은 문장", "ko-KR")
    _ = await wait { service.requests.last?.text == "늦은 문장" }
    t.toggle()
    await quiet("a translation that comes after the end is dropped")

    // How it can end by itself.
    await on(); service.translationProblem = .network
    service.last?.say("e", "실패한 문장", "ko-KR")
    check(await wait { t.captions == ["실패한 문장"] } && t.state == .on, "a sentence that cannot be translated shows as it was said")
    for i in 0..<9 { service.last?.say("e\(i)", "문장 \(i)", "ko-KR") }
    check(await wait { t.state == .failed(.translation) } && !source.listening, "translation that keeps failing turns it off")
    await on(); service.translationProblem = .limited(nil)
    service.last?.say("l", "한도", "ko-KR")
    check(await wait { t.state == .failed(.limited(nil)) }, "a used-up limit turns it off at once")
    service.translationProblem = nil
    await on(); service.last?.end(TranslationProblem.tooManySessions)
    check(await wait { t.state == .failed(.tooManySessions) } && !source.listening, "a refusal is not tried again")
    await on(); source.onFailure?()
    check(t.state == .failed(.noAudio) && service.live == 0, "without sound it stops")
    await on(); t.sleep()
    check(t.state == .failed(.sleep) && !source.listening, "sleep turns it off")
    await on(); t.accountEnded()
    check(t.state == .failed(.signInRequired) && !source.listening && service.live == 0, "without its account nothing listens and nothing is connected")
    t.toggle(); t.toggle(); t.accountEnded()
    check(t.state == .off, "turned off, it has no account to lose")
    t.timing.silence = 0.2
    await on()
    service.last?.say("s", "말", "ko-KR", final: false); await pause(0.12); service.last?.say("s", "말하는 중", "ko-KR", final: false)
    await pause(0.12)
    check(t.state == .on, "speech keeps it on, also before a sentence is finished")
    check(await wait { t.state == .failed(.silence) } && !source.listening && service.live == 0, "a long silence turns it off")
    t.timing.silence = 60
    t.timing.stall = 0.1
    await on()
    let starts = source.started
    check(await wait { source.started > starts } && t.state == .on && service.live == 1, "sound that stops coming is opened again, in the same session")
    t.timing.stall = 60

    t.presentationEnded()
    check(!t.included && !t.isOn && t.state == .off, "the end of the presentation clears the box")
    await quiet("and nothing listens after it")
    let cleaned = service.cleaned
    t.cleanUp()
    check(await wait { service.cleaned == cleaned + 1 } && made == 1, "after sleep and at launch only old sessions are ended")
    check(made == 1 && told.count == 6, "problems during a presentation open no dialog (\(told.count))")
}
