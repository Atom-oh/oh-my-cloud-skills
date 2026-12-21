// Presenting on one display is a rehearsal: only the presenter window is on screen and the
// live audience slide sits in its current-slide preview. P switches to the audience screen and
// back. Run by scripts/check.sh: rehearsal-check <deck.remarp.md>
import AppKit
import CoreGraphics

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

@MainActor func onScreen(_ window: NSWindow) -> Bool {
    guard window.isVisible else { return false }
    let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window.windowNumber))
        as? [[String: Any]]
    return info?.first?[kCGWindowIsOnscreen as String] as? Bool == true
}

@MainActor func reactivate() {
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
}

@MainActor func changeSpace() {
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification,
                                               object: NSWorkspace.shared)
}

@MainActor func settle() async { try? await Task.sleep(nanoseconds: 700_000_000) }

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.regular)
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
        main.present(nil)
        for _ in 0..<50 where main.session == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        guard let s = main.session else { check(false, "the session starts"); exit(1) }

        check(!main.canRestartForUpdate, "a presentation blocks updater restart")
        if s.current.liveView == nil {
            let target = s.audience.frame
            check(onScreen(s.audience) && s.presenter.isVisible && s.presenter.screen != s.audience.screen,
                  "automatic mode separates presenter and audience")
            s.audience.orderOut(nil)
            reactivate()
            await settle()
            check(onScreen(s.audience) && s.audience.frame == target && s.presenter.isKeyWindow,
                  "restoring the external audience keeps presenter focus")
            changeSpace()
            s.exchange()
            await settle()
            check(onScreen(s.audience) && s.audience.frame != target && s.presenter.screen?.frame == target,
                  "a pending check respects the exchanged displays")
        } else {
            reactivate()
            changeSpace()
            await settle()
            check(s.presenter.isVisible && !s.audience.isVisible, "only the presenter window is on screen")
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
                  "P shows the audience screen with the slide")
            s.audience.orderOut(nil)
            changeSpace()
            await settle()
            check(onScreen(s.audience), "Space notification restores the audience after P")
            reactivate()
            s.togglePresenterView()
            try? await Task.sleep(nanoseconds: 500_000_000)
            check(s.presenter.isVisible && !s.audience.isVisible && s.player.window === s.presenter,
                  "P again returns to the presenter view")
            let still = try? await s.player.evaluateJavaScript("deck.currentSlide") as? Int
            check(still == 1, "moving the slide between windows keeps its place (\(still ?? -1))")
        }

        s.stop()
        main.toolbar.presenterMode.selectItem(at: 1)
        main.presentFromStart(nil)
        for _ in 0..<100 where main.session == nil { try? await Task.sleep(nanoseconds: 20_000_000) }
        guard let full = main.session else { check(false, "full screen starts"); exit(1) }
        let target = full.audience.frame
        full.audience.orderOut(nil)
        await settle()
        check(onScreen(full.audience) && !full.presenter.isVisible, "startup recovers a lost full-screen window")
        full.audience.orderOut(nil)
        reactivate()
        await settle()
        check(onScreen(full.audience) && full.audience.frame == target && !full.presenter.isVisible,
              "activation restores full screen on the selected display")
        changeSpace()
        full.stop()
        reactivate()
        changeSpace()
        await settle()
        check(!full.audience.isVisible && !full.presenter.isVisible && main.session == nil,
              "pending and late events cannot reopen a stopped presentation")
        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("FAIL timeout"); exit(1) }
    NSApplication.shared.run()
}
