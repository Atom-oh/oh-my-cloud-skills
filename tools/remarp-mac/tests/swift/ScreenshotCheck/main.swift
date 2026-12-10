// Opens a deck through the app's own ImportController and saves the main window in light and
// dark appearance to build/screenshots/ for review. Run by scripts/check.sh; the window shows on
// screen for a few seconds while it is captured.
import AppKit

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

@MainActor func capture(_ window: NSWindow, to path: String) -> Bool {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    task.arguments = ["-x", "-o", "-l", String(window.windowNumber), path]
    try? task.run()
    task.waitUntilExit()
    return task.terminationStatus == 0 && FileManager.default.fileExists(atPath: path)
}

MainActor.assumeIsolated {
    let args = CommandLine.arguments
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let main = MainWindowController()
    let opener = ImportController(main: main)
    main.window?.setFrame(NSRect(x: 80, y: 80, width: 1600, height: 1000), display: true)
    main.showWindow(nil)
    app.activate(ignoringOtherApps: true)
    let out = URL(fileURLWithPath: args[2], isDirectory: true)
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    Task { @MainActor in
        await opener.open(URL(fileURLWithPath: args[1]))
        check(main.deck != nil && !main.isShowingEmptyState, "the deck opens in the main window")
        for _ in 0..<60 where !(main.stage.isReady && main.sidebar.image(at: 0) != nil) {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        check(main.stage.isReady, "the stage loaded the deck")
        check(main.sidebar.image(at: 0) != nil, "the sidebar has its first thumbnail")
        check(main.recentCount > 0, "the deck is listed in recent")
        main.inspectorItem.isCollapsed = false
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        guard let window = main.window else { check(false, "the main window exists"); print("FAILED \(failures)"); exit(1) }
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: look)
            window.display()
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            let path = out.appendingPathComponent("main-\(name).png").path
            check(capture(window, to: path), "captured \(path)")
        }
        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("FAIL timeout"); exit(1) }
    app.run()
}
