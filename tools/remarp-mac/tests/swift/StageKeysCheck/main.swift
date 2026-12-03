// Arrow keys in the main window step through the deck on the stage, as in the presenter, and
// the sidebar, position and notes follow. Run by scripts/check.sh (shows the window briefly).
import AppKit

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    Dialogs.answer = { _ in true }
    let main = MainWindowController()
    let opener = ImportController(main: main)
    main.window?.setFrame(NSRect(x: 60, y: 60, width: 1400, height: 900), display: true)
    main.showWindow(nil)
    app.activate(ignoringOtherApps: true)

    @MainActor func key(_ code: UInt16, _ scalar: Int) {
        let chars = String(UnicodeScalar(UInt32(scalar))!)
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: main.window!.windowNumber, context: nil, characters: chars,
                                     charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
        main.window!.sendEvent(event)
    }
    @MainActor func deckState() async -> (Int, Int) {
        let value = try? await main.stage.deckView.evaluateJavaScript(
            "[deck.currentSlide, Number((deck.fragmentState[deck.currentSlide] || {currentIndex: -1}).currentIndex)]") as? [Int]
        return (value?[0] ?? -9, value?[1] ?? -9)
    }
    @MainActor func press(_ code: UInt16, _ scalar: Int) async -> (Int, Int) {
        key(code, scalar)
        try? await Task.sleep(nanoseconds: 600_000_000)
        return await deckState()
    }
    let down = (UInt16(125), NSDownArrowFunctionKey), right = (UInt16(124), NSRightArrowFunctionKey)
    let left = (UInt16(123), NSLeftArrowFunctionKey)

    Task { @MainActor in
        await opener.open(URL(fileURLWithPath: CommandLine.arguments[1]))
        for _ in 0..<50 where !main.stage.isReady { try? await Task.sleep(nanoseconds: 100_000_000) }
        try? await Task.sleep(nanoseconds: 500_000_000)
        check(await deckState() == (0, -1), "the deck opens on slide 1 with nothing revealed")

        let afterDown = await press(down.0, down.1)
        check(afterDown == (0, 0) && main.position == 0, "↓ reveals the first step and stays on the slide (\(afterDown), position \(main.position))")
        let afterRight = await press(right.0, right.1)
        check(afterRight == (0, 1) && main.position == 0, "→ reveals the next step (\(afterRight))")
        let nextSlide = await press(right.0, right.1)
        check(nextSlide.0 == 1 && main.position == 1 && main.sidebar.table.selectedRow == 1,
              "→ after the last step moves to slide 2, and the sidebar follows (\(nextSlide), row \(main.sidebar.table.selectedRow))")
        check(main.status.position.stringValue.hasPrefix("2 /"), "the status bar follows (\(main.status.position.stringValue))")
        let back = await press(left.0, left.1)
        check(back.0 == 0 && main.position == 0, "← goes back to slide 1 (\(back))")

        // A move made inside the deck itself (a click on the slide, the deck's own buttons) is
        // followed too: the sidebar, position and notes catch up.
        _ = try? await main.stage.deckView.evaluateJavaScript("deck.showSlide(1, false); 0")
        for _ in 0..<30 where main.position != 1 { try? await Task.sleep(nanoseconds: 100_000_000) }
        try? await Task.sleep(nanoseconds: 600_000_000)
        let noteText = (try? await main.notesPane.notes.evaluateJavaScript("document.body.innerText") as? String) ?? ""
        check(main.position == 1 && main.sidebar.table.selectedRow == 1, "a move inside the deck is followed (position \(main.position))")
        check(noteText.contains("노트가 없습니다"), "the notes show that slide's notes (\(noteText.prefix(30)))")
        _ = try? await main.stage.deckView.evaluateJavaScript("deck.showSlide(0, false); 0")
        for _ in 0..<30 where main.position != 0 { try? await Task.sleep(nanoseconds: 100_000_000) }

        // Typing in the inspector keeps its arrow keys.
        main.inspectorItem.isCollapsed = false
        try? await Task.sleep(nanoseconds: 300_000_000)
        main.window?.makeFirstResponder(main.inspector.source)
        let typing = await press(right.0, right.1)
        check(typing == back && main.position == 0, "arrow keys in the source editor do not move the deck (\(typing))")

        // A dropped deck file opens like an import.
        main.inspectorItem.isCollapsed = true
        let dropped = (main.window as? MainWindow)?.dropHandler?([URL(fileURLWithPath: CommandLine.arguments[1])]) ?? false
        for _ in 0..<60 where main.position != 0 || !main.stage.isReady { try? await Task.sleep(nanoseconds: 100_000_000) }
        try? await Task.sleep(nanoseconds: 800_000_000)
        check(dropped && main.deck?.slides.count == 2 && main.stage.isReady, "a dropped .md opens in the window")

        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("FAIL timeout"); exit(1) }
    app.run()
}
