import AppKit
import os

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var main: MainWindowController?
    private var opener: ImportController?
    private var publishing: Task<Void, Never>? {
        didSet {
            main?.home.setPlatformBusy(publishing != nil)
            main?.refreshDeckActions()
        }
    }
    #if canImport(Sparkle)
    private var updates: AppUpdates?
    #endif

    func attach(_ importer: ImportController) {
        main = importer.main
        opener = importer
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ForeignSlides.probe = { await ForeignProbe.slides(at: $0) }
        NSApp.mainMenu = MainMenu.build()
        let controller = MainWindowController()
        attach(ImportController(main: controller))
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
        Task { _ = try? await CoreBridge.call("clean_viewers", [:]) }
        let session = AccountSession(baseURL: Settings.platformBaseURL, transport: PlatformNetwork.session(),
                                     web: SystemWebAuthenticator(), store: LocalSessionStore())
        bindAccount(controller, session: session, network: PlatformNetwork.session())
        // Public covers and the public catalog persist across launches. The signed-in account's
        // 내 초안 list, customer catalogs and customer covers persist in that account's own folder
        // and show only once the restored session reports the same account (HomeServerList).
        let gallery = controller.sidebar.gallery
        gallery.coverCache = HomeCoverCache(base: session.baseURL)
        gallery.catalogSnapshot = HomeCatalogSnapshot(base: session.baseURL)
        let accounts = HomeAccountCache(base: session.baseURL)
        controller.serverList.accountCache = accounts
        gallery.coverCache?.prune()
        if let thumbnails = opener?.renderer.cache {
            Task.detached(priority: .background) { ThumbnailRenderer.prune(thumbnails) }
        }
        HomeMetrics.signposter.emitEvent("launch")
        HomeMetrics.log.info("launch")
        gallery.reload()
        Task {
            let started = ProcessInfo.processInfo.systemUptime
            let interval = HomeMetrics.signposter.beginInterval("account.restore", id: HomeMetrics.signposter.makeSignpostID())
            await restoreAccount(session, accounts: accounts)
            HomeMetrics.signposter.endInterval("account.restore", interval)
            HomeMetrics.log.info("account.restore ms=\(HomeMetrics.milliseconds(since: started))")
            controller.translation.cleanUp() // a session that a crash or quitting left behind
        }
    }

    /// The launch restore. A launch that found no session reports no change, so the stored lists
    /// are settled here as well as on every report (`bindAccount`).
    func restoreAccount(_ session: AccountSession, accounts: HomeAccountCache) async {
        await session.restore()
        accounts.sessionChanged(session.state, hasStoredSession: session.hasStoredSession)
    }

    /// Both launch and the native regression harness use the same platform actions.
    func bindAccount(_ controller: MainWindowController, session: AccountSession, network: HTTPTransport) {
        controller.relayConfig = {
            guard case .signedIn(let owner) = session.state else { return nil }
            let generation = session.generation
            @MainActor func verifyOwner() throws {
                guard session.generation == generation, case .signedIn(let current) = session.state,
                      current.sub == owner.sub else { throw URLError(.cancelled) }
            }
            return RelayHost.Config(base: session.baseURL, token: { fresh in
                try verifyOwner()
                let token = fresh ? try await session.refresh() : try await session.idToken()
                try verifyOwner()
                return token
            }, send: { try await network.send($0) })
        }
        // The platform calls of the phone's relay and of live translation are authorized alike.
        controller.translation.service = PlatformSpeech(connect: { WebSpeechSocket($0) }) { [weak controller] in
            (controller?.relayConfig?()).map { PlatformSpeech.Account(base: $0.base, token: $0.token, send: $0.send) }
        }
        controller.platformBase = session.baseURL
        session.onChange = { [weak controller, weak self, weak session] state in
            controller?.setAccount(state)
            // Not through setAccount: it ignores a repeated signedOut, which is what signing out
            // after an offline launch reports.
            if let session {
                controller?.serverList.accountCache?.sessionChanged(state, hasStoredSession: session.hasStoredSession)
            }
            Task { await self?.opener?.refreshRecent() }
        }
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
        // 내 발표자료 is the home's server card: go home first (outside any platform request, which
        // would refuse 홈으로), then sign in if needed.
        controller.onMyDecks = { [weak self] in
            Task {
                guard let opener = self?.opener, await opener.showMyDecks() else { return }
                self?.usePlatform(session, network, .library)
            }
        }
        controller.onRenameServerDeck = { [weak self] deck in self?.renameServer(deck, session) }
        controller.onDeleteServerDeck = { [weak self] deck in self?.deleteServer(deck, session) }
        controller.onReleaseServerDeck = { [weak self] deck in self?.releaseServer(deck, session) }
        controller.onCustomers = { [weak self] in self?.usePlatform(session, network, .customers) }
        controller.onPublish = { [weak self] in self?.usePlatform(session, network, .publish) }
        controller.onOpenServerDeck = { [weak self] deck in self?.usePlatform(session, network, .openServer(deck)) }
        controller.onPublishCopy = { [weak self] id in self?.usePlatform(session, network, .publishCopy(id)) }
        controller.platformBusy = { [weak self] in self?.publishing != nil }
        // The home's list of the user's decks. It never signs in: a signed-out session throws, and a
        // reply that arrives after a sign-out or an account switch is dropped by the list.
        controller.sidebar.gallery.fetchPublic = { [weak controller] in
            try await Publisher.publicCatalog(base: session.baseURL, transport: network,
                                              snapshot: controller?.sidebar.gallery.catalogSnapshot)
        }
        controller.sidebar.gallery.fetch = { [weak controller] append, customers in
            guard let controller else { return false }
            return try await Publisher(session, transport: network, current: { true }).browseCatalogs(
                publicSnapshot: controller.sidebar.gallery.catalogSnapshot,
                allowCustomers: { await controller.serverList.shouldRequestCustomerCatalog() },
                onCustomers: customers, append: append)
        }
        controller.sidebar.gallery.onDraft = { [weak self] draft in
            self?.usePlatform(session, network, .openDraft(draft))
        }
        controller.home.onCustomerSettings = { [weak controller] in
            session.expireIfNeeded()
            guard case .signedIn(let user) = session.state, user.groups.contains("admins") else { return }
            controller?.manageCustomers(nil)
        }
        controller.checkViewerSession = { session.expireIfNeeded() }
        controller.sidebar.gallery.loadViewer = { publication, cover in
            try await Publisher(session, transport: network, current: { true }).viewer(publication, cover: cover)
        }
        controller.sidebar.gallery.onOpen = { [weak self, weak controller] publication in
            session.expireIfNeeded()
            if case .signedOut = session.state, publication.target.customer == nil {
                controller?.onSignIn?()
                return
            }
            guard let controller, controller.isShowingEmptyState, case .signedIn(let claims) = session.state,
                  controller.serverList.account == claims.sub,
                  controller.sidebar.gallery.selected == publication else {
                Dialogs.alert("발표자료를 열 수 없습니다", "로그인 상태를 확인하고 자료를 다시 선택하세요.", style: .warning)
                return
            }
            self?.usePlatform(session, network, .openPublication(publication))
        }
        controller.serverList.fetch = {
            try await Publisher(session, transport: network, current: { true }).ownedLibrary()
        }
        controller.serverList.fetchFolders = {
            try await Publisher(session, transport: network, current: { true }).folderLookup(forHome: true)
        }
        controller.home.onOrganize = { [weak self] change, epoch in
            self?.organize(change, epoch: epoch, session: session, network: network)
        }
        controller.serverList.renameThrough(session, transport: network)
        controller.serverList.deleteThrough(session, transport: network)
        controller.serverList.releaseThrough(session, transport: network)
        controller.onSignOut = { [weak self] in
            self?.publishing?.cancel()
            Task {
                if let main = self?.main, let deck = main.deck, WebDraft.ownerScope(of: deck.origin, under: main.home.draftRoot) != nil {
                    guard await main.saveBeforeLeaving() else { return }
                }
                if await session.signOut() == .notRevoked {
                    Dialogs.alert(AccountMenu.notRevokedTitle, AccountMenu.notRevokedMessage, style: .warning)
                }
            }
        }
    }

    /// What a platform request does once signed in. `library` (내 발표자료) only signs in and
    /// focuses the home's server card, which ImportController.showMyDecks has shown. A server deck
    /// downloads and opens as a working copy, and a working copy opens and then goes through the
    /// destination browser and the final confirmation like 초안 게시.
    private enum PlatformAction {
        case library, publish
        case openDraft(PublishDirectory.Draft)
        case openServer(PublishDirectory.Deck)
        case openPublication(HomePublication)
        case publishCopy(String)
        case customers
    }

    private func usePlatform(_ session: AccountSession, _ network: HTTPTransport, _ action: PlatformAction) {
        guard let main, let opener, publishing == nil, main.session == nil else { return }
        let scoped: Bool
        switch action {
        case .openPublication, .openDraft: scoped = true; main.beginCatalogOpen()
        case .customers: scoped = true
        default: scoped = false
        }
        let original = main.deck
        let generation = session.generation
        publishing = Task {
            defer { self.publishing = nil }
            do {
                session.expireIfNeeded()
                if scoped {
                    guard case .signedIn = session.state, session.generation == generation else { return }
                } else if case .signedOut = session.state {
                    if session.shouldNotifyMemoryOnly(try await session.signIn()) {
                        Dialogs.alert(AccountMenu.unsavedTitle, AccountMenu.unsavedMessage)
                    }
                }
                guard case .signedIn = session.state, main.session == nil, !main.startingPresentation, main.deck == original,
                      !Task.isCancelled else { return }
                switch action {
                case .library:
                    guard main.deck == nil, main.isShowingEmptyState else { return }
                    if main.serverList.phase == .idle { main.serverList.load() }
                    main.home.focusServerList()
                case .customers:
                    guard let window = main.window, window.attachedSheet == nil else { return }
                    let publisher = try Publisher(session, transport: network, current: { true })
                    await main.showCustomers(window, publisher)
                    if session.generation == generation, main.isShowingEmptyState, !Task.isCancelled {
                        main.serverList.load()
                    }
                case .publish:
                    await main.publish(session, transport: network)
                case .openPublication(let item):
                    try await opener.openPublication(item, account: session, transport: network)
                case .openDraft(let draft):
                    try await opener.openDraft(draft, account: session, transport: network)
                case .openServer(let deck):
                    try await opener.openOwned(deck, account: session, transport: network)
                case .publishCopy(let id):
                    guard await opener.openRecent(id: id), main.deck?.id == id, main.deck?.remote == nil,
                          case .signedIn = session.state, !Task.isCancelled else { return }
                    await main.publish(session, transport: network)
                }
            } catch {
                guard !Task.isCancelled else { return }
                if case .openDraft(let item) = action {
                    guard session.generation == generation, main.sidebar.gallery.selectedDraft == item else { return }
                }
                if case .openPublication(let item) = action {
                    guard session.generation == generation, main.sidebar.gallery.selected == item else { return }
                    switch error as? AccountError {
                    case .server(403)?, .server(404)?:
                        main.sidebar.gallery.denyAccess(to: item)
                        Dialogs.alert("발표자료를 열 수 없습니다", "자료가 없거나 읽을 권한이 없습니다. 목록을 새로고침하세요.", style: .warning)
                        return
                    default: break
                    }
                }
                let reason = (error as? Publisher.TransferError)?.localizedDescription ??
                    (error as? CoreError)?.localizedDescription ?? AccountMenu.failureMessage(error)
                Dialogs.alert("플랫폼 요청을 완료하지 못했습니다", reason, style: .warning)
            }
        }
    }

    private func organize(_ change: HomeServerList.FolderChange, epoch: Int, session: AccountSession,
                          network: HTTPTransport) {
        guard let main, publishing == nil, main.session == nil, main.deck == nil, !main.home.busy,
              main.serverList.epoch == epoch, main.serverList.canOrganize else { NSSound.beep(); return }
        let generation = session.generation
        publishing = Task {
            defer { self.publishing = nil }
            main.setActivity("주제 폴더를 업데이트하는 중…")
            defer { main.setActivity(nil) }
            do {
                let message = try await main.serverList.organize(change, epoch: epoch, session: session, transport: network)
                guard !Task.isCancelled, session.generation == generation else { return }
                Dialogs.alert("주제 폴더", message)
            } catch {
                guard !Task.isCancelled, session.generation == generation else { return }
                let reason = (error as? CoreError)?.localizedDescription ?? AccountMenu.failureMessage(error)
                Dialogs.alert("주제 폴더 변경을 확인하지 못했습니다", reason, style: .warning)
            }
        }
    }

    /// 이름 변경… of a published deck on the home: ask for the title, then change only the listed
    /// title (Publisher.rename). It runs as a platform request, so the home's other platform actions
    /// wait, and it is dropped if the account changes while the dialog is open or the request runs.
    private func renameServer(_ deck: PublishDirectory.Deck, _ session: AccountSession) {
        guard let main, publishing == nil, main.session == nil, main.deck == nil, !main.home.busy,
              case .signedIn = session.state, let owner = main.serverList.account else { NSSound.beep(); return }
        let path = (deck.customer.map { $0 + "/" } ?? "") + deck.slug
        guard let title = Dialogs.rename("게시한 자료 제목 변경",
                                         ServerDeckTitle.explanation(path: path, audience: HomeAudience.label(deck), revision: deck.headRev),
                                         current: deck.title, problem: ServerDeckTitle.problem,
                                         normalize: ServerDeckTitle.normalized) else { return }
        guard main.serverList.isCurrent(owner) else {
            Dialogs.alert("제목을 바꾸지 못했습니다", HomeServerList.renameStale, style: .warning)
            return
        }
        guard publishing == nil, main.session == nil, main.deck == nil else { NSSound.beep(); return }
        publishing = Task {
            defer { self.publishing = nil }
            main.setActivity("게시한 자료의 제목을 바꾸는 중…")
            defer { main.setActivity(nil) }
            do {
                let result = try await main.serverList.rename(deck, to: title)
                if case .listingDelayed = result {
                    Dialogs.alert("제목을 바꿨습니다", "서버에 새 제목을 저장했습니다. 공개 목록에는 조금 늦게 반영될 수 있습니다.")
                }
            } catch {
                guard !Task.isCancelled else { return }
                let reason = (error as? CoreError)?.localizedDescription ?? AccountMenu.failureMessage(error)
                Dialogs.alert("제목을 바꾸지 못했습니다", reason, style: .warning)
            }
        }
    }

    /// 공개… of one of the user's private decks on the home. It runs as a platform request, like a
    /// title change, and is dropped if the account changes while the confirmation is open.
    private func releaseServer(_ deck: PublishDirectory.Deck, _ session: AccountSession) {
        guard let main, publishing == nil, main.session == nil, main.deck == nil, !main.home.busy,
              case .signedIn = session.state, let owner = main.serverList.account,
              (try? PublishTarget(slug: deck.slug, customer: deck.customer)) != nil else { NSSound.beep(); return }
        guard ServerDeckReleasePrompt.confirm(deck, baseURL: session.baseURL) else { return }
        guard main.serverList.isCurrent(owner) else {
            Dialogs.alert("공개하지 못했습니다", HomeServerList.releaseStale, style: .warning)
            return
        }
        guard publishing == nil, main.session == nil, main.deck == nil else { NSSound.beep(); return }
        publishing = Task {
            defer { self.publishing = nil }
            main.setActivity("자료를 공개하는 중…")
            defer { main.setActivity(nil) }
            do {
                try await main.serverList.release(deck)
                guard let address = try? PublishTarget(slug: deck.slug, customer: deck.customer).address(session.baseURL) else { return }
                if Dialogs.alert("공개했습니다", "‘\(deck.title)’\n\(address.absoluteString)", ok: "브라우저에서 열기", cancel: "닫기") {
                    NSWorkspace.shared.open(address)
                }
            } catch {
                guard !Task.isCancelled else { return }
                let reason = (error as? CoreError)?.localizedDescription ?? AccountMenu.failureMessage(error)
                Dialogs.alert(reason == Publisher.releaseUnconfirmed || reason == Publisher.releaseUnsettled
                    ? "공개 결과를 확인하지 못했습니다" : "공개하지 못했습니다", reason, style: .warning)
            }
        }
    }

    /// 삭제… of one of the user's own published decks on the home. The confirmation names its
    /// title, full address, audience and version, says it cannot be undone and the address cannot
    /// be published again, and that nothing on this Mac is removed; 취소 is its default. Then the
    /// deck is deleted on the server (HomeServerList.delete) as a platform request, so the home's
    /// other platform actions and a second 삭제… wait. It is dropped if the account changes while
    /// the confirmation is open. When the server's deck changed since (a newer version), nothing is
    /// deleted: the list is read again and the user is asked again about the current row.
    private func deleteServer(_ deck: PublishDirectory.Deck, _ session: AccountSession, changed: String? = nil) {
        guard let main, publishing == nil, main.session == nil, main.deck == nil, !main.home.busy,
              case .signedIn = session.state, let owner = main.serverList.account, deck.owned == true,
              main.serverList.deleting == nil,
              (try? PublishTarget(slug: deck.slug, customer: deck.customer)) != nil else { NSSound.beep(); return }
        guard ServerDeckDeletionPrompt.confirm(deck, baseURL: session.baseURL, changed: changed) else { return }
        guard main.serverList.isCurrent(owner), case .signedIn(let claims) = session.state, claims.sub == owner else {
            Dialogs.alert(HomeServerList.deleteFailureTitle(HomeServerList.deleteStale), HomeServerList.deleteStale, style: .warning)
            return
        }
        guard publishing == nil, main.session == nil, main.deck == nil else { NSSound.beep(); return }
        publishing = Task {
            defer { self.publishing = nil }
            main.setActivity("게시본을 삭제하는 중…")
            defer { main.setActivity(nil) }
            do {
                try await main.serverList.delete(deck)
                let done = "‘\(deck.title)’ 게시본을 삭제했습니다."
                if let window = main.window {
                    NSAccessibility.post(element: window, notification: .announcementRequested,
                                         userInfo: [.announcement: done, .priority: NSAccessibilityPriorityLevel.high.rawValue])
                }
            } catch let stale as Publisher.DeleteStale {
                guard !Task.isCancelled else { return }
                let reason = stale.errorDescription ?? ""
                // Ask again only about the row this account's own successful new read returned,
                // once this request has ended; otherwise stop and say why.
                guard let current = stale.current, main.serverList.isCurrent(owner) else {
                    Dialogs.alert(HomeServerList.deleteFailureTitle(reason), reason, style: .warning)
                    return
                }
                Task { @MainActor [weak self] in self?.deleteServer(current, session, changed: reason) }
            } catch {
                let reason = (error as? CoreError)?.localizedDescription ?? AccountMenu.failureMessage(error)
                // A request already sent when the user signed out still says that its outcome is unknown.
                guard !Task.isCancelled || reason == Publisher.deleteInterrupted else { return }
                Dialogs.alert(HomeServerList.deleteFailureTitle(reason), reason, style: .warning)
            }
        }
    }

    @objc func showPhoneRemote(_ sender: Any?) { main?.showPhone(.local(.lan)) }
    @objc func showPhoneRelay(_ sender: Any?) { main?.connectRelay() }
    @objc func toggleTranslation(_ sender: Any?) {
        if let session = main?.session { session.toggleTranslation() } else { main?.translation.toggle() }
    }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(showPhoneRemote(_:)), #selector(showPhoneRelay(_:)):
            return main?.canConnectPhone == true
        case #selector(toggleTranslation(_:)):
            item.state = main?.translation.isOn == true ? .on : .off
            return main != nil
        default: return true
        }
    }

    /// Ending the session releases the display-sleep assertion and closes the remote's sockets.
    func applicationWillTerminate(_ notification: Notification) {
        main?.pendingPhone?.end()
        main?.session?.stop()
        main?.translation.presentationEnded()
        PublicationViewer.finishSession()
        CustomerClipboard.clear()
    }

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
