import AppKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var main: MainWindowController?
    private var opener: ImportController?
    private var publishing: Task<Void, Never>?
    #if canImport(Sparkle)
    private var updates: AppUpdates?
    #endif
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
        #if UPDATE_TEST
        if Bundle.main.object(forInfoDictionaryKey: "UpdateTestMarker") == nil {
            Task {
                if Settings.lastDeckID == nil {
                    let fixture = Bundle.main.resourceURL!.appendingPathComponent("UpdateFixture/steps.remarp.md")
                    await opener?.open(fixture)
                    if Bundle.main.object(forInfoDictionaryKey: "UpdateTestMenu") as? Bool == true {
                        await checkUpdateMenu(controller)
                    }
                } else {
                    await opener?.restoreLast()
                }
            }
        }
        #else
        Task { await opener?.restoreLast() }
        #endif
        #if canImport(Sparkle)
        updates = AppUpdates { [weak self] in
            self?.main?.canRestartForUpdate == true && self?.publishing == nil
        }
        #endif
        #if !UPDATE_TEST
        startAccount(controller)
        #endif
    }

    /// One session for the app; restoring never blocks launch or alerts.
    private func startAccount(_ controller: MainWindowController) {
        let session = AccountSession(baseURL: Settings.platformBaseURL, transport: PlatformNetwork.session(),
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
        let network = PlatformNetwork.session()
        controller.onPublish = { [weak self, weak controller] in
            guard let self, let controller, self.publishing == nil else { return }
            self.publishing = Task {
                defer { self.publishing = nil }
                await controller.publish(session, transport: network)
            }
        }
        controller.onSignOut = { [weak self] in
            self?.publishing?.cancel()
            Task { await session.signOut() }
        }
        Task { await session.restore() }
    }

    /// 재생 ▸ 휴대폰 리모컨…: only while presenting; the session owns the remote.
    @objc func showPhoneRemote(_ sender: Any?) { main?.session?.showRemote() }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(showPhoneRemote(_:)) ? main?.session != nil : true
    }

    /// Ending the session releases the display-sleep assertion and closes the remote's sockets.
    func applicationWillTerminate(_ notification: Notification) { main?.session?.stop() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Unsaved edits, and a note being typed, are saved first; if saving fails the user can cancel quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let main = main,
              main.hasPendingSave || main.hasUnsavedEdits || main.notesPane.box.isEditing || main.session?.box.isEditing == true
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
