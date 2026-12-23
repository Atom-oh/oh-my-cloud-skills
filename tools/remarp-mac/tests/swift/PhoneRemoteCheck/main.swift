// The phone remote end to end in the app: present a deck, turn the remote on bound to
// loopback, and drive it with two clients instead of a phone (URLSession's WebSocket and a
// WKWebView at phone size). Next, previous and first take the presenter's path through steps
// and slides; notes, the next slide and black screen reach the phone; disconnecting and ending
// the presentation close it. The display-sleep assertion is checked with pmset for this PID only.
//
// scripts/check.sh wraps this binary in a bundle with a test-only identifier and runs it:
//   phone-remote-check <deck.remarp.md> <screenshot folder>   the checks above
//   phone-remote-check --hold <deck.remarp.md>                present and print READY, for the kill -9 path
import AppKit
import IOKit.pwr_mgt
import WebKit

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}
func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

/// This process's power assertions as `pmset -g assertions` lists them.
func assertions() -> [String] {
    let pmset = Process(), pipe = Pipe()
    pmset.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
    pmset.arguments = ["-g", "assertions"]
    pmset.standardOutput = pipe
    try? pmset.run(); pmset.waitUntilExit()
    let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let me = "pid \(ProcessInfo.processInfo.processIdentifier)("
    return text.split(separator: "\n").map(String.init).filter { $0.contains(me) }
}
/// pmset prints a non-ASCII assertion name as "", so the name is read from IOKit; pmset still
/// has to list a display-sleep assertion for this PID that is not WebKit's own Screen Wake Lock
/// (the phone page asks for one in the test's WebView).
func holdsDisplayAwake() -> Bool {
    let listed = assertions().contains { $0.contains("PreventUserIdleDisplaySleep") && !$0.contains("Screen Wake Lock") }
    var mine: Unmanaged<CFDictionary>?
    guard IOPMCopyAssertionsByProcess(&mine) == kIOReturnSuccess,
          let all = mine?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
    let named = (all[NSNumber(value: ProcessInfo.processInfo.processIdentifier)] ?? []).contains {
        $0["AssertName"] as? String == DisplayAwake.reason && $0["AssertType"] as? String == "PreventUserIdleDisplaySleep"
    }
    return listed && named
}

/// A loopback client in place of a phone. One receive loop feeds an inbox, so a wait that times
/// out never leaves a receive() behind to swallow the next message.
@MainActor final class Phone {
    let task: URLSessionWebSocketTask
    var key: String?
    var last: [String: Any]?
    private var inbox: [[String: Any]] = []
    private var done = false
    init(_ url: URL) {
        task = URLSession.shared.webSocketTask(with: url)
        task.resume()
        let task = self.task
        Task { @MainActor [weak self] in
            while let message = try? await task.receive() {
                guard case .string(let text) = message,
                      let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { continue }
                self?.inbox.append(object)
            }
            self?.done = true
        }
    }
    /// Read messages until a card satisfies `ok`, or nil after `timeout`.
    func state(timeout: Double = 4, where ok: @escaping ([String: Any]) -> Bool = { _ in true }) async -> [String: Any]? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            while !inbox.isEmpty {
                let object = inbox.removeFirst()
                if object["type"] as? String == "welcome" { key = object["key"] as? String }
                if object["type"] as? String == "state" { last = object; if ok(object) { return object } }
            }
            if done { return nil }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return nil
    }
    func send(_ command: String) { task.send(.string("{\"type\":\"command\",\"command\":\"\(command)\"}")) { _ in } }
}

@MainActor func js(_ view: WKWebView, _ script: String) async -> Any? { try? await view.evaluateJavaScript(script) }

@MainActor func shoot(_ view: WKWebView, _ file: URL) async -> Bool {
    let config = WKSnapshotConfiguration()
    config.snapshotWidth = 390
    guard let image = try? await view.takeSnapshot(configuration: config), let tiff = image.tiffRepresentation,
          let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return false }
    return (try? png.write(to: file)) != nil
}

@MainActor func startSession(_ main: MainWindowController, fromStart: Bool = true) async -> PresentationController? {
    if fromStart { main.presentFromStart(nil) } else { main.present(nil) }
    for _ in 0..<80 where main.session == nil { await wait(0.1) }
    guard let s = main.session else { return nil }
    // One display starts on the slide alone. These checks use the presenter window: P opens it.
    if !s.presenter.isVisible { s.togglePresenterView() }
    for _ in 0..<80 where s.slideIndex < 0 { await wait(0.1) }
    return s
}

@MainActor func run() async {
    let args = Array(CommandLine.arguments.dropFirst())
    let hold = args.first == "--hold"
    let deck = URL(fileURLWithPath: hold ? args[1] : args[0])
    let shots = hold ? nil : URL(fileURLWithPath: args[1])
    let id = Bundle.main.bundleIdentifier ?? ""
    guard id.hasPrefix("studio.reactive.presenter.test.") else {
        print("FAIL not a test bundle identifier (\(id))"); exit(1)
    }
    let main = MainWindowController()
    let opener = ImportController(main: main)
    main.showWindow(nil)
    await opener.open(deck)
    for _ in 0..<80 where !main.stage.isReady { await wait(0.1) }

    if hold {
        guard let s = await startSession(main) else { print("FAIL the session starts"); exit(1) }
        _ = s
        print(holdsDisplayAwake() ? "READY \(ProcessInfo.processInfo.processIdentifier)" : "FAIL no assertion")
        fflush(stdout)
        await wait(60)
        exit(1)
    }

    var askedToSignIn = false
    Dialogs.answer = { title in askedToSignIn = title.contains("로그인"); return false }
    main.connectPhone(nil)
    check(askedToSignIn && main.pendingPhone == nil, "signed out: relay explains sign-in without opening a local port")
    Dialogs.answer = { _ in false }
    var creates = 0
    main.relayConfig = {
        RelayHost.Config(base: URL(string: "https://fixture.invalid")!, token: { _ in "fixture" }, send: { _ in
            creates += 1
            throw URLError(.notConnectedToInternet)
        })
    }
    main.connectPhone(nil)
    let attempted = main.pendingPhone
    main.connectPhone(nil)
    check(attempted?.relay != nil && attempted?.server == nil && main.pendingPhone === attempted,
          "the default button reuses one relay even during creation")
    for _ in 0..<30 where attempted?.link.running == true { await wait(0.05) }
    check(creates == 1 && attempted?.url == nil && attempted?.panel.status.isHidden == false,
          "failed relay creation reports the problem and never falls back to LAN")
    attempted?.panel.performClose(nil)
    main.relayConfig = nil
    check(main.pendingPhone == nil, "closing a failed attempt discards its inactive link")
    check(!holdsDisplayAwake(), "no display assertion before presenting")
    guard let s = await startSession(main) else { check(false, "the session starts"); return }
    check(holdsDisplayAwake(), "presenting holds PreventUserIdleDisplaySleep \"\(DisplayAwake.reason)\" (\(assertions()))")
    check(s.remote == nil, "the remote is off until asked for")

    s.showRemote(bind: .loopback)
    for _ in 0..<50 where s.remote?.url == nil { await wait(0.1) }
    guard let remote = s.remote, let page = remote.url else { check(false, "the remote opens an address"); return }
    check(remote.panel.isVisible && remote.panel.qr.image != nil && remote.panel.address.stringValue == page.absoluteString,
          "the panel shows the QR code and the address")
    if s.audience.isVisible, let audienceScreen = s.audience.screen, NSScreen.screens.count > 1 {
        check(remote.panel.screen != audienceScreen, "with a second display the QR panel opens away from the audience's")
    } else {
        print("info one display or no audience window: the panel placement check does not apply")
    }
    check(page.host == "127.0.0.1" && page.path.hasPrefix("/r/"), "the address carries the pairing token")
    if let shots = shots, let view = remote.panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        let code = remote.panel.qr.image
        remote.panel.qr.image = nil
        remote.panel.address.stringValue = "127.0.0.1"
        defer {
            remote.panel.qr.image = code
            remote.panel.address.stringValue = page.absoluteString
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        try? rep.representation(using: .png, properties: [:])?.write(to: shots.appendingPathComponent("phone-remote-panel.png"))
    }
    let socket = URL(string: page.absoluteString.replacingOccurrences(of: "http://", with: "ws://").replacingOccurrences(of: "/r/", with: "/ws/"))!

    let phone = Phone(socket)
    let first = await phone.state { $0["total"] as? Int == 2 }
    check(first?["index"] as? Int == 0 && first?["title"] as? String == "단계가 있는 장", "the card starts on slide 1 of 2 (\(first ?? [:]))")
    check((first?["notes"] as? String)?.contains("도입 말입니다.↓") == true, "the slide's notes come from the deck source")
    check(first?["nextIndex"] as? Int == 1 && first?["nextTitle"] as? String == "마지막 장", "the next slide's title")
    check(first?["deck"] as? String == "단계 확인", "the deck title")
    // A fast preview can already be present in the initial state. The server only sends changes.
    var thumb = first
    if thumb?["nextThumb"] as? Int != 1 {
        thumb = await phone.state(timeout: 5) { $0["nextThumb"] as? Int == 1 }
    }
    check(thumb?["nextThumb"] as? Int == 1, "a thumbnail of the next slide is announced")
    if let key = phone.key, let url = URL(string: "http://127.0.0.1:\(page.port!)/next/\(key).jpg?i=1"),
       let (data, response) = try? await URLSession.shared.data(from: url) {
        check((response as? HTTPURLResponse)?.statusCode == 200 && NSImage(data: data) != nil, "the thumbnail downloads with the device key")
    } else { check(false, "the thumbnail downloads with the device key") }

    // Next takes the presenter's path: the slide's two click steps first, then the next slide.
    remote.panel.performClose(nil)
    check(!remote.panel.isVisible && s.remote === remote && remote.link.running, "closing the QR keeps the LAN connection")
    phone.send("next")
    let step = await phone.state { $0["step"] as? Int == 1 }
    let slide = try? await s.player.evaluateJavaScript("deck.currentSlide") as? Int
    check(step?["index"] as? Int == 0 && slide == 0, "next on the phone reveals the first step (\(phone.last ?? [:]))")
    phone.send("next")
    _ = await phone.state { $0["step"] as? Int == 2 }
    phone.send("next")
    let second = await phone.state { $0["index"] as? Int == 1 }
    let moved = try? await s.player.evaluateJavaScript("deck.currentSlide") as? Int
    check(second != nil && moved == 1 && s.slideIndex == 1, "after the steps, next moves the deck and the presenter (\(moved ?? -1))")
    check(second?["notes"] as? String == "" && second?["nextIndex"] as? Int == -1, "the last slide has no notes and no next slide")
    await wait(1) // the deck ignores navigation while its slide transition runs, as for keys
    phone.send("prev")
    let back = await phone.state { $0["index"] as? Int == 0 }
    check(back != nil && s.slideIndex == 0, "previous goes back a slide (\(phone.last ?? [:]), \(s.slideIndex))")
    // First from the first slide resets its steps; from another slide it goes back.
    phone.send("next")
    _ = await phone.state { $0["step"] as? Int == 1 }
    phone.send("first")
    let reset = await phone.state { $0["index"] as? Int == 0 && $0["step"] as? Int == 0 }
    let shown = try? await s.player.evaluateJavaScript("document.querySelectorAll('.slide.active .fragment.visible').length") as? Int
    check(reset != nil && shown == 0, "first on slide 1 hides its revealed steps (\(phone.last ?? [:]), \(shown ?? -1))")
    phone.send("next")
    _ = await phone.state { $0["step"] as? Int == 1 }
    phone.send("next")
    _ = await phone.state { $0["step"] as? Int == 2 }
    phone.send("next")
    _ = await phone.state { $0["index"] as? Int == 1 }
    await wait(1)
    phone.send("first")
    let start = await phone.state { $0["index"] as? Int == 0 && ($0["step"] as? Int ?? 0) == 0 }
    let home = try? await s.player.evaluateJavaScript("deck.currentSlide") as? Int
    check(start != nil && home == 0, "first returns to slide 1 at its first step (\(phone.last ?? [:]))")

    // Notes edited in the presenter window reach the phone.
    s.box.onSave?(0, "새 노트입니다.↓둘째")
    let edited = await phone.state { $0["notes"] as? String == "새 노트입니다.↓둘째" }
    check(edited != nil, "an edited note is sent to the phone")

    // Black screen, from the phone and with B's action.
    phone.send("blackout")
    let dark = await phone.state { $0["blackout"] as? Bool == true }
    let covered = s.player.subviews.contains { $0.layer?.backgroundColor == NSColor.black.cgColor }
    // With one display (a rehearsal) the deck is the presenter's preview, which stays visible.
    let onAudience = s.player.window === s.audience
    check(dark != nil && s.blackout && covered == onAudience,
          onAudience ? "black screen covers the audience slide" : "black screen leaves the rehearsal preview showing the slide")
    s.toggleBlackout()
    let light = await phone.state { $0["blackout"] as? Bool == false }
    check(light != nil && !s.blackout, "and comes back")
    phone.send("pause")
    let paused = await phone.state { $0["paused"] as? Bool == true }
    check(paused != nil && s.clock.paused, "the phone pauses the timer")
    phone.send("pause")
    _ = await phone.state { $0["paused"] as? Bool == false }

    // A hidden keyword card replaces the notes on the phone: a step's own card first, then the
    // slide card's ↓ phrase, never a layout .card. Without a card the phone gets the notes again.
    let addCards = "(function () { var s = deck.slides[0]; " +
        "s.insertAdjacentHTML('beforeend', '<template class=\"card\" data-check-card>도입 ↓ 첫째 요점</template>" +
        "<template class=\"card\" data-step=\"2\" data-check-card>둘째 전용</template>" +
        "<div class=\"card\" data-check-card>레이아웃</div>'); return true; })()"
    _ = try? await s.player.evaluateJavaScript(addCards)
    let opening = await phone.state { $0["hasCard"] as? Bool == true }
    check(opening?["notes"] as? String == "도입" && opening?["index"] as? Int == 0,
          "the phone gets the slide card's first phrase, not the layout card (\(phone.last ?? [:]))")
    phone.send("next")
    let firstCue = await phone.state { $0["step"] as? Int == 1 && $0["hasCard"] as? Bool == true }
    check(firstCue?["notes"] as? String == "첫째 요점", "↓ on the phone moves the card to the next phrase (\(phone.last ?? [:]))")
    phone.send("next")
    let stepCard = await phone.state { $0["step"] as? Int == 2 && $0["hasCard"] as? Bool == true }
    check(stepCard?["notes"] as? String == "둘째 전용", "a step's own card wins over the slide card (\(phone.last ?? [:]))")
    _ = try? await s.player.evaluateJavaScript(
        "deck.slides[0].querySelectorAll('[data-check-card]').forEach(function (e) { e.remove(); }); true")
    let plain = await phone.state { $0["hasCard"] as? Bool == false }
    check(plain?["notes"] as? String == "새 노트입니다.↓둘째", "without a card the phone gets the notes again (\(phone.last ?? [:]))")
    phone.send("first")
    _ = await phone.state { $0["index"] as? Int == 0 && $0["step"] as? Int == 0 }

    // The page itself in WebKit at phone size.
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 390, height: 844), styleMask: .borderless, backing: .buffered, defer: false)
    window.alphaValue = 0.01; window.ignoresMouseEvents = true; window.isReleasedWhenClosed = false
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: window.contentLayoutRect, configuration: config)
    web.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"
    window.contentView = web
    window.orderFrontRegardless()
    web.load(URLRequest(url: page))
    func text(_ id: String) async -> String { await js(web, "document.getElementById('\(id)').textContent") as? String ?? "" }
    for _ in 0..<60 where await text("pos") != "1 / 2" { await wait(0.1) }
    check(await text("pos") == "1 / 2", "the phone page shows the position")
    check(await text("notes").contains("새 노트입니다."), "the phone page shows the notes")
    check(await text("nextTitle") == "2. 마지막 장", "the phone page shows the next slide")
    for _ in 0..<40 where await js(web, "!document.getElementById('thumb').hidden && document.getElementById('thumb').complete && document.getElementById('thumb').naturalWidth > 0") as? Bool != true { await wait(0.1) }
    check(await js(web, "document.getElementById('thumb').naturalWidth") as? Int ?? 0 > 0, "the phone page shows the next slide's thumbnail")
    let path = await js(web, "location.pathname") as? String ?? ""
    check(path.hasPrefix("/r/") && !path.contains(remote.server!.pairing), "the page swaps the pairing token for its device key")
    check(remote.server!.connectedDevices.count == 2 && remote.server!.connectedDevices.contains { $0.name == "iPhone" },
          "the panel lists both clients (\(remote.server!.connectedDevices.map(\.name)))")
    _ = await js(web, "document.getElementById('go').click()")
    for _ in 0..<40 where s.cueInfo(step: true) != 1 { await wait(0.1) }
    check(s.cueInfo(step: true) == 1, "tapping 다음 on the page steps the deck")
    for _ in 0..<40 where await js(web, "document.querySelector('#notes .now') ? document.querySelector('#notes .now').textContent : ''") as? String != "둘째" { await wait(0.1) }
    check(await js(web, "document.querySelector('#notes .now').textContent") as? String == "둘째", "the page highlights what to say at this step")
    if let shots = shots {
        try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        check(await shoot(web, shots.appendingPathComponent("phone-remote.png")), "screenshot phone-remote.png (390x844)")
        _ = await js(web, "document.getElementById('black').click()")
        for _ in 0..<40 where !s.blackout { await wait(0.1) }
        await wait(0.4)
        let shot = await shoot(web, shots.appendingPathComponent("phone-remote-blackout.png"))
        check(s.blackout && shot, "screenshot phone-remote-blackout.png")
        s.toggleBlackout()
    }

    // Disconnecting the page's device: it is told, it stays away, the QR code changes.
    let pairing = remote.server!.pairing
    if let device = remote.server!.connectedDevices.first(where: { $0.name == "iPhone" }) {
        remote.server!.disconnect(key: device.key)
    }
    for _ in 0..<40 where (await text("banner")).isEmpty { await wait(0.1) }
    check(await text("banner").contains("연결을 끊었습니다"), "the disconnected page says so")
    check(remote.server!.pairing != pairing && remote.url?.absoluteString.contains(remote.server!.pairing) == true
          && remote.panel.address.stringValue == remote.url?.absoluteString, "the QR code changes")
    check(remote.server!.connectedDevices.count == 1, "the other client stays connected")
    if let shots = shots { _ = await shoot(web, shots.appendingPathComponent("phone-remote-disconnected.png")) }
    // Scanning the new QR code in a tab that still stores a dead key joins with the new token.
    _ = await js(web, "sessionStorage.setItem('remarp-key', 'AAAAAAAAAAAAAAAAAAAAAA')")
    if let fresh = remote.url { web.load(URLRequest(url: fresh)) }
    for _ in 0..<60 where await js(web, "document.getElementById('dot').className") as? String != "on" { await wait(0.1) }
    let rejoined = await js(web, "document.getElementById('dot').className") as? String
    let quiet = (await text("banner")).isEmpty
    check(rejoined == "on" && quiet, "a fresh QR address wins over a stale stored key")

    // Reconnect: the socket drops; the client comes back with its key.
    if let key = phone.key, let url = URL(string: "ws://127.0.0.1:\(page.port!)/ws/\(key)") {
        phone.task.cancel(with: .goingAway, reason: nil)
        let again = Phone(url)
        let card = await again.state()
        check(card?["index"] as? Int == 0 && again.key == key, "a dropped client reconnects with its key and gets the card")
        // Ending the presentation by closing the presenter window ends the remote and the assertion.
        let port = page.port!
        s.presenter.performClose(nil)
        _ = await again.state(timeout: 2) { _ in false }
        check(again.task.closeCode.rawValue == Int(RemoteServer.endedCode), "closing the presenter window tells the phone the session ended")
        check(main.session == nil && !holdsDisplayAwake(), "closing the presenter window releases the display assertion (\(assertions()))")
        let closed = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/ping/\(key)")!)
        check(closed == nil, "nothing listens after the presentation")
    } else { check(false, "device key") }

    // Pair on loopback before Play and keep the same phone through the handoff.
    main.showPhone(.local(.loopback))
    for _ in 0..<50 where main.pendingPhone?.url == nil { await wait(0.1) }
    guard let prepared = main.pendingPhone, let qr = prepared.url, let port = qr.port,
          let endpoint = URL(string: "ws://127.0.0.1:\(port)/ws/\(qr.lastPathComponent)") else {
        check(false, "the selected working copy can pair before Play")
        return
    }
    let early = Phone(endpoint)
    let waiting = await early.state()
    let key = early.key
    check(key != nil && waiting?["total"] as? Int == 0 && waiting?["notes"] as? String == "" &&
          waiting?["deck"] as? String == "" && waiting?["nextThumb"] == nil && prepared.link.thumbnail == nil,
          "the waiting phone receives no deck, notes or preview")
    early.send("blackout")
    await wait(0.2)
    check(main.session == nil && !holdsDisplayAwake(), "a waiting phone cannot start a presentation")
    guard let s2 = await startSession(main, fromStart: false) else { check(false, "a second session starts"); return }
    check(holdsDisplayAwake(), "a second presentation holds the assertion again")
    let firstLive = await early.state { $0["total"] as? Int == 2 }
    check(firstLive != nil && early.key == key && s2.remote === prepared && main.pendingPhone == nil &&
          !prepared.panel.isVisible && !s2.remoteState().blackout, "Play hides the QR and hands off the live socket exactly once")
    early.send("blackout")
    check(await early.state { $0["blackout"] as? Bool == true } != nil, "the same phone controls the show")
    s2.openRemote()
    check(s2.remote === prepared && prepared.panel.isVisible, "the presenter button reopens the current mode")
    for _ in 0..<50 where s2.remote?.url == nil { await wait(0.1) }
    let fresh = s2.remote?.url
    check(fresh != nil && fresh != page, "each presentation gets a new address and token")
    if let fresh = fresh { web.load(URLRequest(url: fresh)) }
    for _ in 0..<60 where await js(web, "document.getElementById('dot').className") as? String != "on" { await wait(0.1) }
    prepared.panel.performClose(nil)
    s2.openRemote()
    check(s2.remote === prepared && prepared.panel.isVisible && prepared.url == fresh,
          "reopening the QR preserves the LAN address and session")
    prepared.panel.onTurnOff?()
    await wait(0.3)
    for _ in 0..<30 where !(await text("banner")).contains("리모컨을 껐습니다") { await wait(0.1) }
    let offBanner = await text("banner")
    let offTimer = await js(web, "document.getElementById('timer').disabled") as? Bool
    check(offBanner.hasPrefix("Mac에서 리모컨을 껐습니다") && offTimer == true,
          "turning the remote off tells the phone so, not that the presentation ended (\(offBanner))")
    check(s2.remote == nil && main.session === s2 && holdsDisplayAwake(), "explicit turn-off disconnects the remote and the show goes on")
    if let fresh = fresh {
        let gone = try? await URLSession.shared.data(from: fresh)
        check(gone == nil, "the closed remote no longer answers")
    }
    s2.stop()
    check(!holdsDisplayAwake(), "ending the presentation releases the assertion")

    // Hidden slides are skipped everywhere a presentation shows one. The deck's first slide is
    // hidden and stays the slide on the stage, so both starts would have shown it.
    main.showSlide(0)
    check(await main.toggleHidden(0)?.value == true && main.deck?.slides.map(\.hidden) == [true, false], "slide 1 is hidden")
    for fromStart in [false, true] {
        for _ in 0..<50 where !main.stage.isReady { await wait(0.1) }
        guard let s3 = await startSession(main, fromStart: fromStart) else { check(false, "a session with a hidden slide starts"); return }
        for _ in 0..<50 where s3.slideIndex != 1 { await wait(0.1) }
        s3.first()
        await wait(1)
        let shown = await js(s3.player, "deck.currentSlide") as? Int
        let state = s3.remoteState()
        check(shown == 1 && s3.slideIndex == 1 && state.index == 1 && state.nextIndex < 0,
              "the audience, the presenter and the phone skip the hidden slide (from start: \(fromStart), audience \(shown ?? -1), phone \(state.index), next \(state.nextIndex))")
        s3.handle(.prev)
        await wait(1)
        let back = await js(s3.player, "deck.currentSlide") as? Int
        check(back == 1, "previous on the phone does not go back to it (\(back ?? -1))")
        s3.stop()
        await wait(0.5)
    }
    window.orderOut(nil)
}

extension PresentationController {
    /// The deck's reported step on this slide, for the checks.
    func cueInfo(step: Bool) -> Int? { remoteState().step }
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.regular)
    Dialogs.answer = { _ in false }
    Task { @MainActor in
        await run()
        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 120) { print("FAIL timeout"); exit(1) }
    NSApplication.shared.run()
}
