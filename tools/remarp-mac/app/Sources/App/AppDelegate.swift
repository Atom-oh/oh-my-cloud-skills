import AppKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var main: MainWindowController?
    private var opener: ImportController?
    private var account: AccountSession?

    func applicationDidFinishLaunching(_ notification: Notification) {
        ForeignSlides.probe = { await ForeignProbe.slides(at: $0) }
        NSApp.mainMenu = MainMenu.build()
        let controller = MainWindowController()
        main = controller
        opener = ImportController(main: controller)
        controller.setRecent([])
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        Task { await opener?.restoreLast() }
        startAccount(controller)
    }

    /// One session for the app; restoring never blocks launch or alerts.
    private func startAccount(_ controller: MainWindowController) {
        let session = AccountSession(baseURL: Settings.platformBaseURL, transport: URLSession(configuration: .ephemeral),
                                     web: SystemWebAuthenticator(), keychain: SystemKeychain())
        account = session
        session.onChange = { [weak controller] state in controller?.setAccount(state) }
        controller.onSignIn = {
            Task {
                do { try await session.signIn() } catch {
                    Dialogs.alert("로그인하지 못했습니다", AccountMenu.failureMessage(error), style: .warning)
                }
            }
        }
        controller.hasStoredSession = { session.hasStoredSession }
        controller.onSignOut = { Task { await session.signOut() } }
        Task { await session.restore() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Unsaved edits, and a note being typed, are saved first; if saving fails the user can cancel quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let main = main,
              main.hasUnsavedEdits || main.notesPane.box.isEditing || main.session?.box.isEditing == true
        else { return .terminateNow }
        // A note being typed in the presenter goes to the main window first, as ending the show does.
        main.session?.box.save()
        Task {
            let ok = await main.saveBeforeLeaving()
            NSApp.reply(toApplicationShouldTerminate: ok)
        }
        return .terminateLater
    }
}
