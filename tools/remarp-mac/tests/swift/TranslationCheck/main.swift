// Live translation: the languages, the sound's conversion, the switch with a fake sound source and
// a fake platform, and the captions and controls in the app's windows. The microphone, the Mac's
// sound, permission questions and servers are never used.
// Run by scripts/check.sh: translation-check <deck.remarp.md> <evidence folder>
import AppKit
import WebKit

@MainActor func save(_ view: NSView, _ name: String) {
    let folder = URL(fileURLWithPath: CommandLine.arguments[2])
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    view.layoutSubtreeIfNeeded()
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
}

/// Where the captions go, at the sizes of a projector, a laptop and the smallest slide window.
@MainActor func checkPlacement() {
    let short = ["Hello, everyone.", "Today I will show how the order reaches the warehouse."]
    let long = String(repeating: "이 문장은 자막 한 줄에 다 들어가지 않을 만큼 길어서 줄을 바꾸고 글자를 줄여야 합니다. ", count: 8)
    for size in [NSSize(width: 1920, height: 1080), NSSize(width: 1440, height: 900), NSSize(width: 640, height: 360), NSSize(width: 240, height: 135)] {
        for (name, lines) in [("two short lines", short), ("a long line", [long]), ("a short line before a long one", ["네.", long])] {
            guard let place = CaptionView.placement(lines, in: size) else { check(false, "\(name) at \(size) has a place"); continue }
            check(NSRect(origin: .zero, size: size).contains(place.box) && abs(place.box.midX - size.width / 2) <= 1
                  && place.box.maxY <= size.height * 0.95 && place.box.minY > size.height * 0.5 && place.rows <= 3,
                  "\(name) at \(Int(size.width))×\(Int(size.height)) stays in the lower half, centred, in three rows (\(place.box), \(place.rows))")
        }
    }
    check(CaptionView.placement([], in: NSSize(width: 640, height: 360)) == nil, "nothing to say draws nothing")

    // What is drawn: a dark box with light text at the bottom, the slide untouched above it.
    let slide = NSView(frame: NSRect(x: 0, y: 0, width: 960, height: 540)), view = CaptionView()
    view.frame = slide.bounds
    slide.addSubview(view)
    check(view.isHidden && view.hitTest(NSPoint(x: 480, y: 500)) == nil, "without captions the view is hidden, and it never takes a click")
    view.lines = short
    save(slide, "caption")
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { check(false, "the captions can be drawn"); return }
    view.cacheDisplay(in: view.bounds, to: rep)
    let scale = CGFloat(rep.pixelsHigh) / 540, box = CaptionView.placement(short, in: view.bounds.size)!.box
    var light = 0, dark = 0, above = 0
    for x in stride(from: 0, to: rep.pixelsWide, by: 2) { for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
        guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.1 else { continue }
        if box.insetBy(dx: -1, dy: -1).contains(NSPoint(x: CGFloat(x) / scale, y: CGFloat(y) / scale)) {
            if color.brightnessComponent > 0.8 { light += 1 } else if color.brightnessComponent < 0.3 { dark += 1 }
        } else { above += 1 }
    } }
    check(light > 100 && dark > 1000 && above == 0 && !view.isHidden, "light text on a dark box, and nothing outside it (\(light), \(dark), \(above))")
}

@MainActor func titles(_ controls: TranslationControls) -> [String] {
    controls.languages.itemArray.dropFirst().filter { !$0.isSeparatorItem }.map(\.title)
}

/// The box is beside every start, the captions are in the slide's own window, and both end with
/// the presentation.
@MainActor func checkWindows() async {
    let main = MainWindowController()
    let opener = ImportController(main: main)
    let translation = main.translation
    let source = FakeSource(), service = FakeService()
    translation.makeSource = { source }
    translation.service = service
    translation.timing = fastTiming
    translation.systemSupported = true
    main.window?.setFrame(NSRect(x: 40, y: 40, width: 1280, height: 800), display: true)
    main.showWindow(nil)
    guard let item = main.toolbar.toolbar.items.first(where: { $0.itemIdentifier == .translation }),
          let bar = main.toolbar.translation, let home = main.sidebar.gallery.translation else {
        check(false, "the toolbar and the home have the box"); return
    }
    check(bar.check.isDescendant(of: item.view!) && item.visibilityPriority == .high && bar.check.state == .off && bar.languages.isHidden,
          "the toolbar shows a clear box beside 발표 시작, without the language menu")
    check(home.check.isDescendant(of: main.sidebar.gallery.presentOptions) && home.check.state == .off && home.languages.isHidden,
          "and so does the home beside 앱에서 발표")
    if let frame = main.window?.contentView?.superview { save(frame, "home-off") }

    // A click asks at once; the answer is a dialog, not a failed presentation.
    var asked: [String] = []
    Dialogs.answer = { asked.append($0); return false }
    service.refusal = .signInRequired
    home.check.performClick(nil)
    check(await wait { !translation.isChecking } && asked == ["실시간 번역을 켤 수 없습니다"] && bar.check.state == .off && home.check.state == .off,
          "being signed out is told at the click, and the box clears")
    service.refusal = nil
    home.check.performClick(nil)
    check(await wait { !translation.isChecking } && bar.check.state == .on && home.check.state == .on && !bar.languages.isHidden && !home.languages.isHidden,
          "checking one box checks both and shows the languages")
    check(bar.languages.title == "한국어 ↔ 영어" && titles(bar) == ["말하는 언어", "자동 (한국어 ↔ 영어)", "한국어", "영어", "일본어", "중국어"],
          "both ways is chosen and needs no translation language (\(titles(bar)))")
    translation.choose(source: "ja")
    check(titles(bar).suffix(4) == ["번역 언어", "한국어", "영어", "중국어"], "Japanese speech offers no Japanese captions (\(titles(bar)))")
    translation.choose(source: "ko")
    check(bar.languages.title == "한국어 → 영어" && home.languages.title == "한국어 → 영어", "both menus name the chosen pair")
    if let frame = main.window?.contentView?.superview { save(frame, "home-on") }

    // A real deck, started from the toolbar.
    await opener.open(URL(fileURLWithPath: CommandLine.arguments[1]))
    for _ in 0..<80 where !main.stage.isReady { await pause(0.1) }
    check(main.deck != nil && bar.check.state == .on, "opening a deck keeps the box")
    if let frame = main.window?.contentView?.superview { save(frame, "editor-on") }
    check(source.started == 0 && service.opened.isEmpty, "nothing listens before the presentation")
    main.present(nil)
    guard await wait(10, { main.session != nil }), let show = main.session else { check(false, "the presentation starts"); return }
    _ = await wait { translation.state == .on }
    service.last?.say("1", "안녕하세요")
    check(await wait { show.captionView.superview === show.player } && show.captionView.lines == ["[en] 안녕하세요"],
          "the captions arrive with the presentation")
    check(show.captionView.window === show.player.window && show.captionView.frame == show.player.bounds && show.captionView.superview !== show.next,
          "they are inside the slide's window, over the whole slide")
    check(show.audience.level == .screenSaver || show.audience.windowed, "the slide keeps its window level")
    show.toggleBlackout()
    let order = show.player.subviews
    check(show.player.window !== show.audience || (order.firstIndex(of: show.blank) ?? -1) > (order.firstIndex(of: show.captionView) ?? 99),
          "화면 가리기 covers the captions too")
    show.toggleBlackout()

    // The presenter window: the switch with its state, at its smallest width too.
    guard let controls = show.translationControls, let content = show.presenter.contentView else { check(false, "the presenter window has the switch"); return }
    check(controls.check.title == "번역 켜짐" && controls.check.state == .on && !controls.languages.isHidden, "the switch says that it is on")
    for width in [CGFloat(640), 1200, 640, 1200] {
        show.presenter.setFrame(NSRect(x: 0, y: 0, width: width, height: 620), display: true)
        content.layoutSubtreeIfNeeded()
        // What gave way in the narrow window comes back in the wide one.
        let row = controls.check.superview as? NSStackView
        let gone = (row?.arrangedSubviews ?? []).filter(\.isHidden).compactMap { ($0 as? NSButton)?.title }
        let always = ["이전", "다음", "화면 맞바꾸기", "휴대폰 리모컨…", "발표 종료"]
        let shown = (row?.arrangedSubviews ?? []).filter { !$0.isHidden && $0.superview != nil && $0.window != nil }
        let titles = shown.compactMap { ($0 as? NSButton)?.title }
        let squeezed = shown.filter { $0 is NSButton && $0.frame.width < $0.intrinsicContentSize.width - 1 }
        check(row != nil && always.allSatisfy(titles.contains) && squeezed.isEmpty && (width < 1200 ? Set(gone) == ["덱 메뉴 숨김 (⌘F)", "화면 가리기 (B)"] : gone.isEmpty),
              "at \(Int(width)) points only the buttons with a key give way (gone \(gone), squeezed \(squeezed.count))")
        let place = controls.check.convert(controls.check.bounds, to: nil)
        check(abs(show.presenter.frame.width - width) <= 1 && controls.check.window === show.presenter
              && content.bounds.insetBy(dx: -1, dy: -1).contains(place), "at \(Int(width)) points the switch is whole and the window keeps its width (\(place))")
        save(content, "presenter-\(Int(width))")
    }
    let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option], timestamp: 0,
                               windowNumber: show.audience.windowNumber, context: nil, characters: "t",
                               charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 17)!
    check(show.handlesKey(key) && !translation.isOn && show.captionView.superview == nil, "⌥⌘T turns it off and clears the captions at once")
    check(translation.state == .off && !source.listening && service.live == 0 && !show.ended, "the presentation goes on without it")
    source.problem = .microphoneDenied
    check(show.handlesKey(key), "⌥⌘T turns it on")
    let message = TranslationProblem.microphoneDenied.message
    check(await wait { translation.state == .failed(.microphoneDenied) } && (show.presenter.isVisible ? show.cue.stringValue == message
          : show.hint.superview === show.player && show.hint.text.stringValue == message), "a denied microphone is told where the presenter looks")
    check(controls.check.title == "번역 문제" && controls.check.toolTip == message, "and stays on the switch")
    source.problem = nil
    _ = show.handlesKey(key)
    check(await wait { translation.state == .on }, "it starts again")
    translation.timing.silence = 0.1
    let silence = TranslationProblem.silence.message
    check(await wait { translation.state == .failed(.silence) } && controls.check.title == "번역 꺼짐" && controls.check.state == .off
          && controls.check.toolTip == silence && (show.presenter.isVisible ? show.cue.stringValue == silence : show.hint.text.stringValue == silence),
          "an end after a long silence is told, not as a problem")
    translation.timing.silence = 60
    _ = show.handlesKey(key)
    check(await wait { translation.state == .on }, "and it can be turned on again")

    // The account it runs with.
    @MainActor func account(_ sub: String, _ groups: [String] = []) -> AccountSession.State {
        .signedIn(IdClaims(sub: sub, name: sub, email: sub + "@example.com", groups: groups, exp: Date().addingTimeInterval(3600)))
    }
    for (next, what) in [(account("translation-2"), "another account"), (.signedOut, "signing out")] {
        main.setAccount(account("translation-1"))
        if !translation.isOn { _ = show.handlesKey(key) }
        _ = await wait { translation.state == .on }
        main.setAccount(account("translation-1"))
        main.setAccount(account("translation-1", ["speakers"]))
        check(translation.state == .on && source.listening && service.live == 1, "a refreshed sign-in of the same user changes nothing")
        main.setAccount(next)
        check(translation.state == .failed(.signInRequired) && !source.listening && service.live == 0 && !show.ended,
              "\(what) stops listening at once, and the presentation goes on")
    }
    _ = show.handlesKey(key)
    _ = await wait { translation.state == .on }
    show.stop()
    check(await wait { main.session == nil && translation.state == .off } && !source.listening && service.live == 0 && bar.check.state == .off && bar.languages.isHidden,
          "the end of the presentation stops listening and clears the box for the next one")
    main.present(nil)
    guard await wait(10, { main.session != nil }), let plain = main.session else { check(false, "the next presentation starts"); return }
    let opened = service.opened.count, starts = source.started
    await pause(0.6)
    check(service.opened.count == opened && source.started == starts && plain.captionView.superview == nil,
          "the next presentation is without translation and does not listen")
    for width in [CGFloat(640), 1200] {
        plain.presenter.setFrame(NSRect(x: 0, y: 0, width: width, height: 620), display: true)
        plain.presenter.contentView?.layoutSubtreeIfNeeded()
        check(plain.translationControls?.languages.isHidden == true && plain.translationControls?.check.isHidden == false,
              "at \(Int(width)) points its presenter window has the box without the language menu")
    }
    plain.stop()
}

MainActor.assumeIsolated {
    setvbuf(stdout, nil, _IOLBF, 0)
    NSApplication.shared.setActivationPolicy(.regular)
    let saved = Settings.translationLanguages
    for key in ["translationSource", "translationTarget"] { UserDefaults.standard.removeObject(forKey: key) }
    let sessions = Settings.translationSessions
    checkParts()
    checkWire()
    checkJoin()
    checkPlacement()
    Task { @MainActor in
        await checkCapture()
        await checkModel()
        await checkPlatform()
        await checkWhisper()
        for key in ["translationSource", "translationTarget"] { UserDefaults.standard.removeObject(forKey: key) }
        await checkWindows()
        Settings.translationLanguages = saved
        Settings.translationSessions = sessions
        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 240) { print("FAIL timeout"); exit(1) }
    NSApplication.shared.run()
}
