import AppKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var main: MainWindowController?
    private var opener: ImportController?
    private var publishing: Task<Void, Never>?
    #if canImport(Sparkle)
    private var updates: AppUpdates?
    #endif
    private var account: AccountSession?
    /// One no-redirect session for the relay's platform requests, kept for the app's life.
    private lazy var relayNetwork = PlatformNetwork.session()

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
                                     web: SystemWebAuthenticator(), store: LocalSessionStore())
        account = session
        session.onChange = { [weak controller] state in controller?.setAccount(state) }
        controller.onSignIn = {
            Task {
                do {
                    if session.shouldNotifyMemoryOnly(try await session.signIn(interactive: true)) {
                        Dialogs.alert(AccountMenu.unsavedTitle, AccountMenu.unsavedMessage)
                    }
                } catch {
                    Dialogs.alert("로그인하지 못했습니다", AccountMenu.failureMessage(error), style: .warning)
                }
            }
        }
        controller.hasStoredSession = { session.hasStoredSession }
        let network = PlatformNetwork.session()
        controller.onMyDecks = { [weak self] in self?.usePlatform(session, network, openLibrary: true) }
        controller.onPublish = { [weak self] in self?.usePlatform(session, network, openLibrary: false) }
        controller.onSignOut = { [weak self] in
            self?.publishing?.cancel()
            Task {
                if await session.signOut() == .notRevoked {
                    Dialogs.alert(AccountMenu.notRevokedTitle, AccountMenu.notRevokedMessage, style: .warning)
                }
            }
        }
        Task { await session.restore() }
    }

    private func usePlatform(_ session: AccountSession, _ network: HTTPTransport, openLibrary: Bool) {
        guard let main, let opener, publishing == nil, main.session == nil else { return }
        let original = main.deck
        publishing = Task {
            defer { self.publishing = nil }
            do {
                session.expireIfNeeded()
                if case .signedOut = session.state {
                    if session.shouldNotifyMemoryOnly(try await session.signIn()) {
                        Dialogs.alert(AccountMenu.unsavedTitle, AccountMenu.unsavedMessage)
                    }
                }
                guard case .signedIn = session.state, main.session == nil, !main.startingPresentation, main.deck == original,
                      !Task.isCancelled else { return }
                if openLibrary {
                    try await opener.myDecks(account: session, transport: network)
                } else {
                    await main.publish(session, transport: network)
                }
            } catch {
                guard !Task.isCancelled else { return }
                let reason = (error as? CoreError)?.localizedDescription ?? AccountMenu.failureMessage(error)
                Dialogs.alert("플랫폼 요청을 완료하지 못했습니다", reason, style: .warning)
            }
        }
    }

    /// 재생 ▸ 휴대폰 리모컨…: only while presenting; the session owns the remote.
    @objc func showPhoneRemote(_ sender: Any?) { main?.session?.showRemote() }

    /// 재생 ▸ 휴대폰 리모컨 (인터넷 중계)…: never on by itself; needs a platform sign-in.
    @objc func showPhoneRelay(_ sender: Any?) {
        guard let account = account, case .signedIn = account.state else { return }
        let network = relayNetwork
        let config = RelayHost.Config(base: account.baseURL, token: { fresh in
            fresh ? try await account.refresh() : try await account.idToken()
        }, send: { try await network.send($0) })
        main?.session?.showRemote(relay: config)
    }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(showPhoneRemote(_:)): return main?.session != nil
        case #selector(showPhoneRelay(_:)):
            guard main?.session != nil, let account = account, case .signedIn = account.state else { return false }
            return true
        default: return true
        }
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
