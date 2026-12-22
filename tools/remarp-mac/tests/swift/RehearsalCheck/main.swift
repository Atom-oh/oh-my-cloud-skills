// Check the full-screen start, rehearsal and P on one display, or presenter focus and exchange on extended displays.
// Both configurations exercise audience recovery and session teardown.
// Run by scripts/check.sh: rehearsal-check <deck.remarp.md>
import AppKit
import CoreGraphics
import WebKit

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

@MainActor func onScreen(_ window: AudienceWindow) -> Bool {
    window.isVisible && window.reportedOnScreen == true
}

// Keep a real, ordered AppKit window while simulating WindowServer reports.
final class ProbeWindow: AudienceWindow {
    var report: [String: Any]? = [kCGWindowIsOnscreen as String: false]
    var queries = 0, orders = 0
    var recoverOnOrder = false
    var replacementTarget: NSScreen?
    var failReplacement = false

    override func replacement(on target: NSScreen) -> AudienceWindow {
        replacementTarget = target
        return failReplacement ? ProbeWindow(on: target) : super.replacement(on: target)
    }

    override var windowInfo: [String: Any]? {
        queries += 1
        return report
    }

    override func orderFrontRegardless() {
        orders += 1
        super.orderFrontRegardless()
        if recoverOnOrder { report = [kCGWindowIsOnscreen as String: true] }
    }
}

@MainActor func reactivate() {
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
}

@MainActor func changeSpace() {
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification,
                                               object: NSWorkspace.shared)
}

/// Report the display as mirrored, or read CoreGraphics again, as a change of displays does.
@MainActor func mirror(_ on: Bool) {
    PresentationController.displayReader = DisplayReader()
    if on { PresentationController.displayReader.isInMirrorSet = { _ in true } }
    NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
}

/// The slide alone, filling the display, with no notes anywhere.
@MainActor func slideOnly(_ s: PresentationController) -> Bool {
    onScreen(s.audience) && s.player.window === s.audience && s.audience.frame == s.audience.screen?.frame && !s.presenter.isVisible
}

@MainActor func settle() async { try? await Task.sleep(nanoseconds: 950_000_000) }

@MainActor func checkWindowReports(entry: URL, address: URL) async {
    let stuck = ProbeWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    stuck.failReplacement = true
    let viewerStore = WKWebsiteDataStore.nonPersistent()
    let session = PresentationController(entry: entry, address: address, slides: [], audience: stuck,
                                         viewerStore: viewerStore) {}
    session.presenterEnabled = false
    // Exercise the same initial arrangement without registering for unrelated desktop events.
    // The main-window sessions below exercise the notification observers.
    session.arrange()
    let target = stuck.screen
    let player = session.player, next = session.next
    session.toggleBlackout()
    stuck.orders = 0
    check(stuck.isVisible, "AppKit sees the full-screen audience window at startup")
    try? await Task.sleep(nanoseconds: 1_500_000_000)
    guard let probe = session.audience as? ProbeWindow, probe !== stuck else {
        check(false, "a failed front order replaces the audience window")
        session.stop()
        return
    }
    check(stuck.queries == 2 && stuck.orders == 1 && !stuck.isVisible && stuck.contentView == nil,
          "one failed order retires the original window")
    check(target != nil && stuck.replacementTarget == target && probe.screen == target && probe.frame == target?.frame,
          "replacement is created on the selected screen and fills its global frame")
    check(probe.queries == 1 && probe.orders == 1 && probe.replacementTarget == nil,
          "a replacement still reporting off-screen receives a final check and no further retry")
    check(session.player === player && player.window === probe && session.next === next &&
          session.blank.superview === player && !session.presenter.isVisible,
          "recovery retains both live views and blackout without opening speaker notes")
    session.toggleBlackout()

    check(player.configuration.websiteDataStore === viewerStore && next.configuration.websiteDataStore === viewerStore,
          "window replacement keeps the same temporary viewer session in both views")

    // This time let the real WindowServer report on the replacement.
    session.scheduleAudienceCheck()
    try? await Task.sleep(nanoseconds: 1_200_000_000)
    check(session.audience !== probe && onScreen(session.audience) && session.audience.frame == target?.frame &&
          session.player === player && player.window === session.audience && !probe.isVisible,
          "a persistent off-screen report moves the live slide into a visible native window on the same display")
    session.stop()
}

@MainActor func checkRecoveryCancellation(entry: URL, address: URL) async {
    let probe = ProbeWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    let session = PresentationController(entry: entry, address: address, slides: [], audience: probe) {}
    session.presenterEnabled = false
    probe.report = [kCGWindowIsOnscreen as String: true]
    session.arrange()
    probe.orders = 0
    await settle()
    check(probe.queries == 1 && probe.orders == 0 && session.audience === probe,
          "an on-screen audience is left alone")
    probe.report = nil
    session.scheduleAudienceCheck()
    await settle()
    check(probe.queries == 2 && probe.orders == 0, "unavailable WindowServer information leaves a visible window alone")

    probe.report = [kCGWindowNumber as String: probe.windowNumber]
    probe.recoverOnOrder = true
    probe.queries = 0
    // A burst of notifications must still create only one recovery sequence.
    session.scheduleAudienceCheck()
    session.scheduleAudienceCheck()
    await settle()
    check(probe.queries == 2 && probe.orders == 1,
          "an omitted on-screen flag triggers recovery and a successful restore stops the retry")

    probe.report = [kCGWindowIsOnscreen as String: false]
    probe.recoverOnOrder = false
    probe.orders = 0
    session.scheduleAudienceCheck()
    for _ in 0..<100 where probe.orders == 0 { try? await Task.sleep(nanoseconds: 20_000_000) }
    check(probe.orders == 1, "first recovery precedes stop")
    session.stop()
    let replacement = PresentationController(entry: entry, address: address, slides: []) {}
    replacement.presenterEnabled = false
    replacement.start()
    reactivate()
    changeSpace()
    await settle()
    check(probe.orders == 1 && probe.replacementTarget == nil && !probe.isVisible && onScreen(replacement.audience),
          "stop cancels the retry and later events affect only the new session")
    replacement.stop()
}

/// The slide in a normal window and the notes in another, side by side on the one display.
@MainActor func bothWindows(_ s: PresentationController) -> Bool {
    onScreen(s.audience) && s.audience.windowed && s.audience.level == .normal && s.audience.contentView === s.player &&
        s.presenter.isVisible && s.current.liveView == nil && s.hint.superview == nil
}

@MainActor func wait(_ seconds: Double = 6, until done: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<Int(seconds * 10) {
        if done() { return true }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    return done()
}

@MainActor func startTwoWindows(_ main: MainWindowController) async -> PresentationController {
    main.toolbar.presenterMode.selectItem(at: 2)
    main.presentFromStart(nil)
    _ = await wait { main.session != nil }
    guard let s = main.session else { check(false, "two windows start"); exit(1) }
    _ = await wait { s.slideIndex == 0 }
    return s
}

/// 창 두 개로 발표 on one display.
@MainActor func checkTwoWindows(_ main: MainWindowController) async {
    UserDefaults.standard.removeObject(forKey: WindowPair.key)
    let s = await startTwoWindows(main)
    await settle()
    let area = s.audience.screen?.visibleFrame ?? .zero, slide = s.audience.frame, notes = s.presenter.frame
    check(bothWindows(s) && !slide.intersects(notes) && area.contains(slide) && area.contains(notes),
          "two windows start side by side on the display (slide \(slide), notes \(notes), area \(area))")
    let page = s.player.frame.size
    check(abs(page.width / page.height - 16.0 / 9.0) < 0.02 && s.audience.styleMask.contains(.resizable), "the slide window is 16:9 and resizable (\(page))")
    check(s.audience.tabbingMode == .disallowed && s.presenter.tabbingMode == .disallowed, "the two windows never become tabs of one")
    check(s.notes.window === s.presenter && s.box.text.contains("도입 말입니다"), "the notes are in the presenter window")
    check(!main.canRestartForUpdate && main.window?.isVisible == false, "the main window is hidden")

    // A key in the slide window moves both windows.
    @MainActor func forward() async -> Bool {
        for _ in 0..<6 where s.slideIndex == 0 {
            _ = s.handlesKey(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                              windowNumber: s.audience.windowNumber, context: nil, characters: " ",
                                              charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!)
            _ = await wait(1) { s.slideIndex == 1 }
        }
        let shown = try? await s.player.evaluateJavaScript("deck.currentSlide") as? Int
        return shown == 1 && s.slideIndex == 1 && s.box.index == 1
    }
    check(await forward(), "Space in the slide window moves the slide and the notes together")

    let window = s.audience
    let chosen = NSRect(x: slide.minX + 10, y: slide.minY + 10, width: slide.width - 32, height: slide.height - 18)
    window.setFrame(chosen, display: true)
    reactivate(); changeSpace()
    mirror(false) // the notification alone, as a change of the Dock sends it
    await settle()
    check(s.audience === window && window.frame == chosen && bothWindows(s), "a window the presenter resized stays as it is (\(window.frame))")

    s.togglePresenterView()
    await settle()
    check(onScreen(window) && window.frame == chosen && !s.presenter.isVisible, "P hides the notes and leaves the slide window")
    s.togglePresenterView()
    check(await wait { bothWindows(s) } && window.frame == chosen && s.presenter.frame == notes, "P brings the notes back beside it")

    window.miniaturize(nil)
    check(await wait { window.isMiniaturized }, "the slide window can be minimized")
    reactivate(); changeSpace(); mirror(false)
    await settle()
    check(s.audience === window && window.isMiniaturized && s.presenter.isVisible, "a minimized slide window stays minimized")
    s.first()
    check(await wait { s.slideIndex == 0 && s.box.index == 0 }, "the deck still moves while its window is minimized")
    window.deminiaturize(nil)
    check(await wait { bothWindows(s) } && window.frame == chosen, "and comes back in its place")

    s.exchange()
    check(s.audience === window && window.frame.minX > s.presenter.frame.minX && window.frame.size == chosen.size &&
          !window.frame.intersects(s.presenter.frame), "화면 맞바꾸기 changes the sides of the two windows")
    s.exchange()

    mirror(true)
    try? await Task.sleep(nanoseconds: 500_000_000)
    check(slideOnly(s) && !s.audience.windowed && !window.isVisible, "mirroring hides the notes and fills the screen with the slide")
    s.togglePresenterView()
    await settle()
    check(slideOnly(s), "P opens no notes on a mirrored display")
    mirror(false)
    await settle()
    check(bothWindows(s) && !s.audience.frame.intersects(s.presenter.frame), "the end of mirroring brings the two windows back")
    s.toggleBlackout()
    check(s.blank.superview === s.player, "화면 가리기 covers the slide window")
    s.toggleBlackout()

    s.audience.setFrame(chosen, display: true)
    s.audience.performClose(nil)
    check(await wait { main.session == nil } && !s.audience.isVisible && !s.presenter.isVisible && main.window?.isVisible == true,
          "closing the slide window ends the presentation")
    let again = await startTwoWindows(main)
    await settle()
    check(bothWindows(again) && again.audience.frame == chosen, "the next start reuses the presenter's frames (\(again.audience.frame))")
    again.presenter.performClose(nil)
    check(await wait { main.session == nil } && !again.audience.isVisible, "closing the notes window ends the presentation too")

    // Mirrored from the start: the slide alone, as in the other modes.
    PresentationController.displayReader.isInMirrorSet = { _ in true }
    let mirrored = await startTwoWindows(main)
    await settle()
    check(slideOnly(mirrored) && mirrored.hint.superview == nil, "a mirrored start in two windows shows the slide alone")
    mirrored.stop()
    PresentationController.displayReader = DisplayReader()
    UserDefaults.standard.removeObject(forKey: WindowPair.key)
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.regular)
    PresentationController.hintSeconds = 10 // long enough to see over a slowly loading page
    Dialogs.answer = { _ in false }
    let main = MainWindowController()
    let opener = ImportController(main: main)
    main.showWindow(nil)
    Task { @MainActor in
        await opener.open(URL(fileURLWithPath: CommandLine.arguments[1]))
        for _ in 0..<80 where !main.stage.isReady { try? await Task.sleep(nanoseconds: 100_000_000) }
        main.showSlide(1) // ▶ starts from the slide on the stage
        try? await Task.sleep(nanoseconds: 500_000_000)
        main.toolbar.presenterMode.selectItem(at: 0)
        guard let play = main.toolbar.toolbar.items.first(where: { $0.itemIdentifier == .present }),
              let action = play.action, play.isEnabled, NSApp.sendAction(action, to: play.target, from: play) else {
            check(false, "toolbar Play dispatches the open local deck")
            exit(1)
        }
        for _ in 0..<50 where main.session == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        guard let s = main.session else { check(false, "the session starts"); exit(1) }
        let extended = NSScreen.screens.count > 1
        // The hint goes in before the page loads; the loaded page must not cover it.
        for _ in 0..<40 {
            if (try? await s.player.evaluateJavaScript("deck.currentSlide") as? Int) != nil { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        check(extended ? s.hint.superview == nil : s.hint.superview === s.player && s.player.subviews.last === s.hint,
              "the Esc and P hint shows over the loaded slide on one display only")
        if !extended {
            s.player.layoutSubtreeIfNeeded()
            let size = s.hint.frame.size
            check(size.width > 100 && size.height > 20 && s.player.bounds.contains(s.hint.frame) &&
                  s.hint.hitTest(NSPoint(x: s.hint.frame.midX, y: s.hint.frame.midY)) == nil,
                  "the hint fits on the slide and takes no mouse (\(s.hint.frame))")
        }
        try? await Task.sleep(nanoseconds: 3_000_000_000)

        check(!main.canRestartForUpdate, "a presentation blocks updater restart")
        if extended {
            print("RehearsalCheck SKIP single-display rehearsal (extended desktop)")
            let original = s.audience
            let target = original.frame
            let presenterWasKey = s.presenter.isKeyWindow
            check(onScreen(s.audience) && s.presenter.isVisible && s.presenter.screen != s.audience.screen,
                  "automatic mode separates presenter and audience")
            s.audience.orderOut(nil)
            reactivate()
            await settle()
            check(onScreen(s.audience) && s.audience.frame == target && s.presenter.isKeyWindow == presenterWasKey,
                  "restoring the external audience keeps presenter focus")
            changeSpace()
            s.exchange()
            await settle()
            check(onScreen(s.audience) && s.audience !== original && !original.isVisible &&
                  s.audience.frame != target && s.presenter.screen?.frame == target && s.player.window === s.audience,
                  "exchange replaces the audience on its new display and cancels the previous check")
        } else {
            print("RehearsalCheck SKIP extended-display focus and exchange (single logical display)")
            check(slideOnly(s), "one display starts with the slide in its own window, filling the screen (\(s.audience.frame))")
            check(main.window?.isVisible == false, "the main window is hidden")
            check(!NSApp.isActive || s.audience.isKeyWindow, "the full-screen slide takes the keys (app active: \(NSApp.isActive))")
            for _ in 0..<100 where s.hint.superview != nil { try? await Task.sleep(nanoseconds: 100_000_000) }
            check(s.hint.superview == nil && s.player.window === s.audience, "the hint leaves by itself")
            s.togglePresenterView()
            reactivate()
            changeSpace()
            await settle()
            check(s.presenter.isVisible && !s.audience.isVisible, "P opens the presenter view alone")
            check(s.current.liveView === s.player && s.player.window === s.presenter,
                  "the live audience slide sits in the current-slide preview")
            let frame = s.player.frame
            check(frame.width > 100 && abs(frame.width / frame.height - 16.0 / 9.0) < 0.02,
                  "the live slide keeps 16:9 inside the preview (\(frame.size))")
            let first = try? await s.player.evaluateJavaScript("deck.currentSlide") as? Int
            check(first == 1, "the presentation starts on the slide shown in the main window (\(first ?? -1))")
            s.previous(); try? await Task.sleep(nanoseconds: 800_000_000)
            for _ in 0..<3 { s.advance(); try? await Task.sleep(nanoseconds: 600_000_000) } // two steps, then the next slide
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let slide = try? await s.player.evaluateJavaScript("deck.currentSlide") as? Int
            check(slide == 1 && s.slideIndex == 1, "the deck moves on and the presenter follows (\(slide ?? -1), \(s.slideIndex))")

            s.togglePresenterView()
            try? await Task.sleep(nanoseconds: 500_000_000)
            check(s.audience.isVisible && s.player.window === s.audience && !s.presenter.isVisible,
                  "P again shows the audience screen with the slide")
            s.audience.orderOut(nil)
            changeSpace()
            await settle()
            check(onScreen(s.audience), "Space notification restores the audience after P")
            s.exchange()
            check(s.current.liveView === s.player, "exchange returns the live slide to rehearsal")
            s.exchange()
            reactivate()
            s.togglePresenterView()
            try? await Task.sleep(nanoseconds: 500_000_000)
            check(s.presenter.isVisible && !s.audience.isVisible && s.player.window === s.presenter,
                  "P returns to the presenter view")
            let still = try? await s.player.evaluateJavaScript("deck.currentSlide") as? Int
            check(still == 1, "moving the slide between windows keeps its place (\(still ?? -1))")

            mirror(true)
            try? await Task.sleep(nanoseconds: 500_000_000)
            check(slideOnly(s), "mirroring that starts over the presenter view hides the notes and fills the screen")
            s.stop()
            main.present(nil)
            for _ in 0..<50 where main.session == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
            guard let m = main.session else { check(false, "a mirrored session starts"); exit(1) }
            check(m.hint.superview == nil, "a mirrored start shows the audience no hint")
            await settle()
            check(slideOnly(m), "a mirrored display starts with the slide alone, filling the screen")
            let swapped = m.swap
            m.togglePresenterView()
            try? await Task.sleep(nanoseconds: 500_000_000)
            check(slideOnly(m) && m.swap == swapped && m.presenterEnabled && m.hint.superview === m.player,
                  "P while mirrored keeps the slide and says why")
            mirror(false)
            try? await Task.sleep(nanoseconds: 500_000_000)
            check(slideOnly(m), "the end of mirroring keeps the slide")
            m.togglePresenterView()
            try? await Task.sleep(nanoseconds: 500_000_000)
            check(m.presenter.isVisible && !m.audience.isVisible && m.hint.superview == nil,
                  "P opens the presenter view once the display is private again")
            m.stop()
        }

        s.stop()
        if extended { print("RehearsalCheck SKIP two windows on one display (extended desktop)") }
        else { await checkTwoWindows(main) }
        main.toolbar.presenterMode.selectItem(at: 1)
        main.presentFromStart(nil)
        for _ in 0..<250 where main.session == nil { try? await Task.sleep(nanoseconds: 20_000_000) }
        guard let full = main.session else { check(false, "full screen starts"); exit(1) }
        let target = full.audience.frame
        await settle()
        check(onScreen(full.audience) && !full.presenter.isVisible, "full-screen-only starts on screen")
        let original = full.audience
        original.orderOut(nil)
        original.setFrame(target.insetBy(dx: 60, dy: 60), display: false)
        reactivate()
        await settle()
        check(onScreen(full.audience) && full.audience === original && full.audience.frame == target && !full.presenter.isVisible,
              "activation refits a hidden window and keeps it when the first order succeeds")
        changeSpace()
        full.stop()
        reactivate()
        changeSpace()
        await settle()
        check(!full.audience.isVisible && !full.presenter.isVisible && main.session == nil,
              "pending and late events cannot reopen a stopped presentation")
        await checkWindowReports(entry: full.entry, address: full.address)
        await checkRecoveryCancellation(entry: full.entry, address: full.address)
        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 210) { print("FAIL timeout"); exit(1) }
    NSApplication.shared.run()
}
