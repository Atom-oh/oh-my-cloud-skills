import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

// MARK: Pure parts

func checkProtocol() {
    typealias L = TranslationLanguages
    let first = L()
    check(first.twoWay && first.title == "한국어 ↔ 영어", "Korean and English both ways is the default")
    check(first.request["sourceLang"] as? String == "auto" && first.request["targetLang"] as? String == "auto"
          && first.request["languages"] as? [String] == ["ko", "en"] && first.request["quiet"] as? Bool == true
          && first.request["overlay"] as? Bool == false, "both ways asks for auto to auto, quietly and without TTOBAK's caption windows")
    var pair = L(source: "ko", target: "en")
    check(pair.title == "한국어 → 영어" && pair.request["sourceLang"] as? String == "ko" && pair.request["targetLang"] as? String == "en"
          && pair.request["languages"] as? [String] == ["en"], "a fixed pair names its target in languages")
    pair.choose(source: "en")
    check(pair == L(source: "en", target: "ko"), "the speaker's language cannot be the captions' too: they change places")
    pair.choose(target: "en")
    check(pair == L(source: "ko", target: "en"), "and back from the other side")
    // Every order of choices leaves a pair TTOBAK takes.
    var valid = true
    for a in ["auto", "ko", "en", "ja", "zh"] { for b in ["ko", "en", "ja", "zh"] { for c in ["auto", "ko", "en", "ja", "zh"] {
        var tried = L()
        tried.choose(source: a); tried.choose(target: b); valid = valid && (tried.twoWay || L.pairs(tried.source, tried.target)) && (tried.twoWay || tried.target == b)
        tried.choose(source: c); valid = valid && (tried.twoWay || L.pairs(tried.source, tried.target)) && tried.source == c
    } } }
    check(valid && !L.pairs("ja", "zh") && !L.pairs("zh", "ja") && !L.pairs("en", "en") && L.pairs("ja", "ko"),
          "no choice leaves the same language twice, or Japanese with Chinese")

    let line = TtobakWire.line("status")
    let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    check(line.last == 0x0A && line.filter { $0 == 0x0A }.count == 1 && object?["v"] as? Int == 1 && object?["action"] as? String == "status"
          && (object?["id"] as? String)?.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil,
          "a request is one line with a version and a plain id")
    let stop = (try? JSONSerialization.jsonObject(with: TtobakWire.stop("s-1"))) as? [String: Any]
    check(stop?["action"] as? String == "interpret_stop" && stop?["session"] as? String == "s-1", "a stop names its session")
    func problem(_ reply: String) -> TranslationProblem? {
        do { _ = try TtobakWire.data(from: Data(reply.utf8)); return nil } catch { return error as? TranslationProblem }
    }
    func refused(_ code: String) -> TranslationProblem? { problem("{\"ok\":false,\"error\":{\"code\":\"\(code)\",\"message\":\"x\"}}") }
    check(problem("{\"ok\":true}") == nil && problem("nonsense") == .noAnswer && problem("[]") == .noAnswer, "only a reply that says ok is one")
    check(refused("login_required") == .loginRequired && refused("app_not_ready") == .notReady && refused("permission_required") == .permission
          && refused("busy") == .busy && refused("unsupported_feature") == .updateNeeded && refused("bad_request") == .language
          && refused("start_failed") == .refused("x"), "each refusal has its own message")

    typealias S = TtobakWire.Status
    let all = Array(TtobakWire.features)
    check(S(["signedIn": true]).problem == .updateNeeded && S(["signedIn": true, "features": ["interpret_quiet"]]).problem == .updateNeeded,
          "a TTOBAK that does not list the features needs an update")
    check(S(["features": all, "signedIn": NSNull()]).problem == .notReady && S(["features": all, "signedIn": false]).problem == .loginRequired
          && S(["features": all, "signedIn": true]).problem == nil, "it must have loaded and be signed in")
    check(S(["features": all, "signedIn": true, "native": ["recording": true]]).problem == .recording
          && S(["features": all, "signedIn": true, "updateBusyReasons": ["uploading"]]).problem == .recording
          && S(["features": all, "signedIn": true, "updateBusyReasons": ["interpreting"]]).problem == .interpreting,
          "a recording, its upload or TTOBAK's own interpretation comes first")
    let messages: [TranslationProblem] = [.systemTooOld, .notInstalled, .notRunning, .notReady, .loginRequired, .permission, .recording,
                                          .interpreting, .busy, .updateNeeded, .language, .noAnswer, .stopUnconfirmed]
    check(Set(messages.map(\.message)).count == messages.count, "no two problems read the same")
    check(TranslationProblem.systemTooOld.message.contains("14.2") && TranslationProblem.updateNeeded.message.contains("업데이트"),
          "an old macOS and an old TTOBAK say what to update")
    check(!TranslationProblem.refused("The caption windows could not open.").message.contains("caption")
          && TranslationProblem.refused("마이크를 찾지 못했습니다.").message.contains("마이크를 찾지 못했습니다."),
          "TTOBAK's Korean reason is shown, its English one is not")

    let feed = TtobakWire.Captions(["active": true, "phase": "reconnecting", "session": "s", "lines": [
        ["id": "1", "original": "안녕", "translated": ""], ["id": "2", "original": "Hi", "translated": " Hi\n there "],
        ["original": "no id", "translated": "x"]]])
    check(feed.active && feed.reconnecting && !feed.over && feed.session == "s" && feed.lines == [.init(id: "2", text: "Hi there")],
          "only translated lines are taken, on one row, and never what was said")
    check(TtobakWire.Captions(["active": false, "phase": "stopped"]).over && !TtobakWire.Captions(["active": false]).over,
          "a stopped session is told apart from one not reported yet")

    var track = CaptionTrack()
    typealias Line = TtobakWire.Captions.Line
    let a = Line(id: "a", text: "First."), b = Line(id: "b", text: "Second."), c = Line(id: "c", text: "Third.")
    check(track.update([a], now: 0) == ["First."] && track.update([a, b], now: 1) == ["First.", "Second."]
          && track.update([a, b, c], now: 2) == ["Second.", "Third."], "the last two lines are on screen")
    let hold = CaptionTrack.hold("Second.")
    check(track.update([a, b, c], now: 1.1 + hold) == ["Third."] && track.update([a, b, c], now: 60) == [], "each line leaves after its reading time")
    check(track.update([a, b, c, Line(id: "d", text: "New.")], now: 61) == ["New."], "and does not come back with the next one")
    check(CaptionTrack.hold(String(repeating: "가", count: 600)) == 12 && CaptionTrack.hold("") == 4, "between 4 and 12 seconds")
}

// MARK: The model against a TTOBAK on a real socket

@MainActor func wait(_ seconds: Double = 5, _ done: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if done() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return done()
}
@MainActor func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

@MainActor func model(_ server: FakeTtobak) -> LiveTranslation {
    let translation = LiveTranslation()
    translation.socket = TtobakSocket(path: server.path)
    translation.timing = .init(poll: 0.05, retry: 0.05, loading: 0.3, opening: 2, start: 1.5, stop: 1, short: 1, settling: 0.3)
    translation.systemSupported = true
    translation.installed = { true }
    translation.openTtobak = { _ in }
    return translation
}

@MainActor func checkModel(_ server: FakeTtobak) async {
    // Before a presentation: the box, and what is missing.
    let t = model(server)
    var told: [TranslationProblem] = [], notices: [String] = []
    t.onProblem = { told.append($0); return false }
    t.onNotice = { notices.append($0) }
    check(!t.included && !t.isOn && t.state == .off, "translation starts off")
    t.presentationStarted(); t.presentationEnded()
    await pause(0.2)
    check(server.requests.isEmpty, "a presentation without it never contacts TTOBAK")

    t.installed = { false }
    t.toggle()
    check(t.included && t.isChecking, "checking the box asks TTOBAK")
    check(await wait { !t.isChecking } && told == [.notInstalled] && !t.included, "without TTOBAK it says so and clears the box")
    t.installed = { true }
    t.toggle()
    check(await wait { !t.isChecking } && told.last == .notRunning && !t.included, "a TTOBAK that is not running is named")
    t.systemSupported = false
    t.toggle()
    check(await wait { !t.isChecking } && told.last == .systemTooOld && !t.included, "an older macOS is named first")
    t.systemSupported = true

    // Opening it from the question waits for its page, then keeps the box.
    var openings = 0
    t.onProblem = { told.append($0); return $0 == .notRunning }
    t.openTtobak = { _ in
        openings += 1
        server.edit { $0.signedIn = nil }
        check(server.open(), "the fake TTOBAK listens")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { server.edit { $0.signedIn = true } }
    }
    t.toggle()
    await pause(0.2)
    check(await wait { !t.isChecking } && openings == 1 && t.included && t.sources.contains("ja"),
          "opening TTOBAK waits until it is ready, keeps the box and takes its languages")
    t.toggle()
    check(!t.included, "the box clears without a question")

    for (what, problem, change) in [
        ("an old TTOBAK", TranslationProblem.updateNeeded, { $0.features = [] }),
        ("a signed-out TTOBAK", .loginRequired, { $0.signedIn = false }),
        ("a recording", .recording, { $0.recording = true }),
        ("TTOBAK's own interpretation", .interpreting, { $0.active = true }),
    ] as [(String, TranslationProblem, (inout FakeTtobak.State) -> Void)] {
        server.reset(); server.edit(change)
        t.toggle()
        check(await wait { !t.isChecking } && told.last == problem && !t.included && server.count("interpret") == 0,
              "\(what) is told before the presentation and nothing starts")
        // The same during a presentation.
        t.presentationStarted(); t.toggle()
        check(await wait { t.state == .failed(problem) } && !t.isOn && server.count("interpret") == 0 && server.count("interpret_stop") == 0,
              "\(what) during a presentation turns the switch off, and nothing is started or stopped")
        t.presentationEnded()
    }

    // With the presentation.
    server.reset()
    server.edit { $0.lines = [["id": "1", "original": "안녕하세요", "translated": "Hello."]] }
    t.toggle()
    _ = await wait { !t.isChecking }
    check(server.count("interpret") == 0, "a checked box alone starts nothing")
    t.presentationStarted()
    check(t.isOn && t.state == .starting, "it starts with the presentation")
    check(await wait { t.captions == ["Hello."] } && t.state == .on, "and its captions arrive")
    let sent = server.requests.first { $0["action"] as? String == "interpret" } ?? [:]
    check(sent["quiet"] as? Bool == true && sent["overlay"] as? Bool == false && sent["sourceLang"] as? String == "auto"
          && sent["targetLang"] as? String == "auto" && sent["languages"] as? [String] == ["ko", "en"] && sent["session"] == nil,
          "the request asks for a quiet start with captions only here")
    check(server.requests.allSatisfy { $0["session"] == nil }, "neither a start nor captions name a session")
    server.edit { $0.lines.append(["id": "2", "original": "반갑습니다", "translated": "Nice to meet you."]) }
    check(await wait { t.captions == ["Hello.", "Nice to meet you."] }, "a new line joins the one before")

    // Another language: TTOBAK starts again with it.
    check(notices.isEmpty, "no cost notice for both ways")
    t.choose(source: "ko")
    check(notices == [LiveTranslation.costNotice], "choosing Korean speech says that it can cost more")
    check(await wait { server.count("interpret") == 2 && t.state == .on } && server.count("interpret_stop") == 1
          && server.requests.last { $0["action"] as? String == "interpret" }?["sourceLang"] as? String == "ko",
          "a new language stops and starts the session")
    check(Settings.translationLanguages == TranslationLanguages(source: "ko", target: "en"), "the languages are remembered")
    t.choose(source: "auto")
    _ = await wait { server.count("interpret") == 3 && t.state == .on }

    t.presentationEnded()
    check(t.captions.isEmpty && !t.included && !t.isOn, "the end of the presentation clears the captions and the box")
    check(await wait { t.state == .off } && !server.now.active && server.count("interpret_stop") == 3, "and TTOBAK stops listening")
    let quiet = server.requests.count
    await pause(0.4)
    check(server.requests.count == quiet, "once off, TTOBAK is left alone")
    check(!LiveTranslation().included, "that it was on is not remembered")

    // On and off during a presentation, also while TTOBAK is still starting.
    server.reset()
    server.edit { $0.startDelay = 0.6; $0.stopErrors = ["busy"] }
    t.presentationStarted()
    t.toggle()
    _ = await wait { server.count("interpret") == 1 }
    t.toggle()
    await pause(0.2)
    check(t.state == .stopping && !t.isOn && server.count("interpret_stop") == 0, "turned off while it starts, it waits for the session's name")
    check(await wait { t.state == .off } && !server.now.active && server.count("interpret") == 1 && server.count("interpret_stop") == 2
          && server.count("captions") == 0, "and then stops that session, again when TTOBAK is busy")
    server.edit { $0.startDelay = 0.4 }
    t.toggle()
    _ = await wait { server.count("interpret") == 2 }
    t.toggle(); t.toggle()
    check(await wait { t.state == .on } && t.isOn && server.now.active && server.count("interpret") == 2 && server.count("interpret_stop") == 2,
          "off and on again keeps the start under way")
    t.toggle()
    check(await wait { t.state == .off } && !server.now.active, "and off again ends off")

    server.reset(); server.edit { $0.signedIn = nil }
    t.toggle()
    _ = await wait { server.count("status") >= 1 }
    t.toggle()
    check(t.state == .stopping, "turned off while TTOBAK loads, it no longer says that it starts")
    check(await wait { t.state == .off } && server.count("interpret") == 0 && server.count("interpret_stop") == 0, "and nothing was started or stopped")

    // How it can end by itself.
    @MainActor func started(_ change: @escaping (inout FakeTtobak.State) -> Void = { _ in }) async {
        _ = await wait { t.state == .off || { if case .failed = t.state { return true }; return false }() }
        server.reset(); server.edit(change)
        t.toggle()
        _ = await wait { t.state == .on }
        await pause(0.1)
    }
    await started { $0.lines = [["id": "1", "translated": "Hello."]] }
    server.edit { $0.active = false; $0.captions = ["stopped": "silence"] }
    check(await wait { t.state == .failed(.ended("silence")) } && !t.isOn && t.captions.isEmpty && server.count("interpret_stop") == 0,
          "ten silent minutes turn the switch off and say why")
    await started()
    server.edit { $0.active = false }
    check(await wait { t.state == .failed(.ended(nil)) } && !t.isOn && server.count("interpret_stop") == 0
          && TranslationProblem.ended(nil).message == TranslationProblem.ended("new").message
          && !TranslationProblem.ended(nil).message.contains("10분") && TranslationProblem.ended("silence").message.contains("10분")
          && TranslationProblem.ended("idle").message.contains("30초"), "an end without a reason, or with an unknown one, names no cause")
    t.toggle()
    check(await wait { t.state == .on }, "and it can")
    t.toggle()
    // Line ids start again with each session.
    await started { $0.lines = [["id": "s0", "translated": "Old."]] }
    _ = await wait { t.captions == ["Old."] }
    server.edit { $0.session = "two"; $0.active = false; $0.lines = [] }
    _ = await wait { t.state == .failed(.ended("replaced")) }
    check(t.captions.isEmpty, "the end of a session clears its lines")
    server.edit { $0.lines = [["id": "s0", "translated": "New."]] }
    t.toggle()
    check(await wait { t.captions == ["New."] }, "a new session's first line shows although its id was used before")
    t.toggle()
    await started()
    server.edit { $0.active = false; $0.captions = ["stopped": "user"] }
    check(await wait { t.state == .off } && !t.isOn, "stopping it in TTOBAK turns the switch off without a warning")
    await started { $0.session = "mine" }
    server.edit { $0.session = "other"; $0.lines = [["id": "9", "translated": "Not ours."]] }
    check(await wait { t.state == .failed(.ended("replaced")) } && t.captions.isEmpty && server.count("interpret_stop") == 0 && server.now.active,
          "another session is neither shown nor stopped")
    await started { $0.startError = "permission_required" }
    check(await wait { t.state == .failed(.permission) } && server.count("interpret_stop") == 0, "a missing permission is named, with nothing to stop")
    await started { $0.silentStart = true }
    check(await wait { t.state == .failed(.noAnswer) } && server.count("interpret_stop") == 0,
          "a start without an answer has no session to stop, so nothing is sent")
    server.reset(); server.edit { $0.silentStart = true }
    t.toggle()
    _ = await wait { server.count("interpret") == 1 }
    t.toggle()
    check(await wait { t.state == .failed(.stopUnconfirmed) } && server.count("interpret_stop") == 0, "turned off meanwhile, it says that it may still listen")
    await started { $0.session = nil }
    t.toggle()
    check(await wait { t.state == .failed(.stopUnconfirmed) } && server.count("interpret_stop") == 0, "a session without a name is not stopped either, and that is told")
    let asked = server.requests.count
    await pause(0.3)
    check(server.requests.count == asked, "nor are its captions asked for, so TTOBAK ends it")
    await started()
    server.edit { $0.captionsError = "timeout" }
    check(await wait { t.state == .failed(.noAnswer) } && server.count("interpret_stop") == 1, "captions that stay away stop the session")
    await started()
    server.edit { $0.stopErrors = ["stop_failed"] }
    t.toggle()
    check(await wait { t.state == .failed(.stopUnconfirmed) }, "a stop TTOBAK cannot confirm is told")
    t.toggle()
    check(await wait { t.state == .on } && server.count("interpret_stop") == 2, "the next start first stops what may still run")
    // After a timeout, "not interpreting" does not confirm that the capture has stopped.
    @MainActor func timedOut() async {
        t.toggle(); _ = await wait { t.state == .off }
        await started()
        server.edit { $0.stopErrors = ["timeout"] }
        t.toggle(); _ = await wait { t.state == .failed(.stopUnconfirmed) }
        server.edit { $0.active = false }
    }
    await timedOut()
    told = []
    t.presentationEnded()
    check(await wait { told == [.stopUnconfirmed] } && t.state == .failed(.stopUnconfirmed) && server.count("interpret_stop") == 2,
          "a repeated stop that finds nothing running after a timeout stays unconfirmed, and says so")
    t.presentationStarted(); t.toggle()
    check(await wait { t.state == .on } && server.count("interpret_stop") == 2, "a new start is still possible, without a third stop")
    await timedOut()
    server.edit { $0.startError = "start_failed" }
    t.toggle()
    let both = TranslationProblem.unconfirmedStart(.refused("The app said start_failed."))
    check(await wait { t.state == .failed(both) } && both.message.contains("시작하지 못했습니다") && both.message.contains("꺼졌는지도 확인하지 못했으니"),
          "a start that fails then names both: that it did not start, and that the last one may still listen")
    server.edit { $0.startError = nil }
    t.toggle()
    check(await wait { t.state == .on }, "and the next one can start")
    t.toggle()
    check(await wait { t.state == .off } && !server.now.active, "a confirmed stop ends the doubt")
    t.toggle(); _ = await wait { t.state == .on }
    // A stop that comes too late, when TTOBAK runs another session.
    t.toggle()
    t.timing.poll = 5
    await started { $0.session = "mine" }
    server.edit { $0.session = "newer" }
    t.toggle()
    check(await wait { t.state == .off } && server.count("interpret_stop") == 1 && server.now.active, "a late stop leaves a newer session running, and is not repeated")
    t.timing.poll = 0.05
    await started()
    server.edit { $0.stopErrors = ["bad_request"] }
    t.toggle()
    _ = await wait { t.state == .failed(.stopUnconfirmed) }
    server.edit { $0.active = false }
    t.toggle()
    check(await wait { t.state == .on } && server.count("interpret_stop") == 1, "a name TTOBAK does not take is not sent again")

    // Quitting, and TTOBAK going away.
    server.reset(); server.edit { $0.active = true }
    t.quit()
    check(server.count("interpret_stop") == 1 && !server.now.active, "quitting stops it before the app is gone")
    _ = await wait { !t.isOn }
    server.reset(); server.edit { $0.startDelay = 0.4 }
    t.toggle(); _ = await wait { server.count("interpret") == 1 }
    t.quit()
    check(server.count("interpret_stop") == 0, "quitting while it starts sends nothing, as there is no name yet")
    _ = await wait { t.state == .on }
    server.quit()
    check(await wait { t.state == .failed(.notRunning) } && !t.isOn, "a TTOBAK that quits turns the switch off")
    t.presentationEnded()
    check(server.unnamedStops == 0, "no stop was ever sent without its session")
    unlink(server.path)

    var long = TtobakSocket()
    long.path = "/tmp/" + String(repeating: "x", count: 200)
    check((try? long.exchange(TtobakWire.line("status"), timeout: 1)) == nil, "a path too long for a socket is refused, not cut")
}
