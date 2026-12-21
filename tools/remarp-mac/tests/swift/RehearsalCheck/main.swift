// Check rehearsal and P on one display, or presenter focus and exchange on extended displays.
// Both configurations exercise audience recovery and session teardown.
// Run by scripts/check.sh: rehearsal-check <deck.remarp.md>
import AppKit
import CoreGraphics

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

@MainActor func settle() async { try? await Task.sleep(nanoseconds: 950_000_000) }

@MainActor func checkWindowReports(entry: URL, address: URL) async {
    let probe = ProbeWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    let session = PresentationController(entry: entry, address: address, slides: [], audience: probe) {}
    session.presenterEnabled = false
    // Exercise the same initial arrangement without registering for unrelated desktop events.
    // The main-window sessions below exercise the notification observers.
    session.arrange()
    probe.orders = 0
    check(probe.isVisible, "AppKit sees the full-screen audience window at startup")
    try? await Task.sleep(nanoseconds: 1_200_000_000)
    check(probe.queries == 2 && probe.orders == 2, "off-screen report triggers startup recovery and exactly one retry")

    probe.report = [kCGWindowIsOnscreen as String: true]
    probe.queries = 0
    probe.orders = 0
    session.scheduleAudienceCheck()
    await settle()
    check(probe.queries == 1 && probe.orders == 0, "an on-screen audience is left alone")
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
    check(probe.orders == 1 && !probe.isVisible && onScreen(replacement.audience),
          "stop cancels the retry and later events affect only the new session")
    replacement.stop()
}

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
            print("RehearsalCheck SKIP single-display rehearsal (extended desktop)")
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
            print("RehearsalCheck SKIP extended-display focus and exchange (single logical display)")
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
            s.exchange()
            check(s.current.liveView === s.player, "exchange returns the live slide to rehearsal")
            s.exchange()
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
        for _ in 0..<250 where main.session == nil { try? await Task.sleep(nanoseconds: 20_000_000) }
        guard let full = main.session else { check(false, "full screen starts"); exit(1) }
        let target = full.audience.frame
        await settle()
        check(onScreen(full.audience) && !full.presenter.isVisible, "full-screen-only starts on screen")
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
        await checkWindowReports(entry: full.entry, address: full.address)
        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("FAIL timeout"); exit(1) }
    NSApplication.shared.run()
}
