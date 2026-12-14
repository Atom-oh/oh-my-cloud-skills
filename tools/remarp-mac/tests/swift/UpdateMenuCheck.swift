// Compiled only into the loopback update test app. Exercise the app menu through AppKit.
import AppKit

@MainActor func checkUpdateMenu(_ main: MainWindowController) async {
    let menu = NSApp.mainMenu!.items[0].submenu!
    let check = menu.item(withTitle: "업데이트 확인…")!
    let automatic = menu.item(withTitle: "업데이트 자동 설치")!
    func expect(_ enabled: Bool, _ phase: String) {
        menu.update()
        precondition(check.isEnabled == enabled, "Unexpected update menu state during " + phase)
        print("Update menu enabled=\(enabled) during \(phase)")
    }

    precondition(main.deck?.editable == true && main.deck?.slides.count == 2)
    expect(true, "initial launch")
    precondition(automatic.state == .off, "A fresh session inherited automatic installation")
    main.inspector.notes.string = "업데이트 확인 테스트"
    main.inspector.textDidChange(Notification(name: NSText.didChangeNotification, object: main.inspector.notes))
    precondition(main.hasUnsavedEdits)
    expect(false, "unsaved edit")
    let saved = await main.saveIfNeeded()
    precondition(saved && main.deck?.slides.first?.notes == "업데이트 확인 테스트")
    expect(true, "saved edit")
    for _ in 0..<120 where !main.stage.isReady {
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    precondition(main.stage.isReady)
    main.present(nil)
    for _ in 0..<100 where main.session == nil {
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    guard let session = main.session else { fatalError("Presentation failed to start") }
    expect(false, "presentation")
    session.stop()
    precondition(main.session == nil)
    expect(true, "presentation ended")
    print("PASS UpdateMenuCheck")
    NSApp.terminate(nil)
}
