import AppKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var main: MainWindowController?
    private var opener: ImportController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build()
        let controller = MainWindowController()
        main = controller
        opener = ImportController(main: controller)
        controller.setRecent([])
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        Task { await opener?.restoreLast() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Unsaved edits, and a note being typed, are saved first; if saving fails the user can cancel quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let main = main, main.hasUnsavedEdits || main.notesPane.box.isEditing else { return .terminateNow }
        Task {
            await main.finishNoteEdits()
            let ok = await main.saveIfNeeded()
            NSApp.reply(toApplicationShouldTerminate: ok)
        }
        return .terminateLater
    }
}
