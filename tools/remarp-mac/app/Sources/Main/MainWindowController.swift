import AppKit
import UniformTypeIdentifiers
import WebKit

/// The main window: slide sidebar | stage and notes | editing inspector (collapsed by default).
@MainActor final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarItemValidation, DeckActions {
    let split = NSSplitViewController()
    let sidebar = SidebarViewController()
    let contentHost = NSViewController()
    let inspector = InspectorViewController()
    var store: DeckStore = LocalDeckStore()
    let sidebarItem: NSSplitViewItem, contentItem: NSSplitViewItem, inspectorItem: NSSplitViewItem
    private var sidebarCollapsed = false
    private var sidebarToggleIndex: Int?
    let toolbar = MainToolbar()
    let translation = LiveTranslation { SpeechCapture() }
    let status = StatusBar()
    /// Shown while no deck is open (see HomeView).
    let home = HomeView()
    /// The signed-in user's published decks the home lists.
    let serverList = HomeServerList()
    /// Holds the deck UI: the stage over the notes, with a remembered divider.
    let deckArea = NSView()
    let stage = StageViewController()
    let notesPane = NotesPaneController()
    let stageSplit = NSSplitView()
    /// Shown while a deck file or link is dragged over the window.
    let dropHint = NSTextField(labelWithString: "놓으면 엽니다")
    private(set) var deck: Deck?
    private(set) var session: PresentationController? {
        didSet { presentationChanged() }
    }
    private enum PhoneTarget: Equatable {
        case deck(String, URL?)
        case publication(HomePublication.Identity, UUID)
    }
    private var pairing: (target: PhoneTarget, phone: PhoneRemote)?
    var pendingPhone: PhoneRemote? { pairing?.phone }
    var relayConfig: (() -> RelayHost.Config?)?
    private var publication: HomePresentation?
    var presentingPublication: Bool { publication != nil }
    var checkViewerSession: (() -> Void)?
    var platformBase = Settings.platformBaseURL {
        didSet { sidebar.gallery.platformBase = platformBase }
    }
    func canReadCopy(_ origin: String) -> Bool {
        guard let owner = WebDraft.ownerScope(of: origin, under: home.draftRoot) else { return true }
        guard case .signedIn(let user) = accountState else { return false }
        return WebDraft.scope(platformBase, user.sub) == owner
    }
    private var assistEpoch = 0
    private var saving: Task<Bool, Never>?
    /// A running `saveIfNeeded` pass: the inspector, then every pending note.
    private var savePass: Task<Bool, Never>?
    /// The latest note save from the notes pane or the presenter; each waits for the one before.
    private var noteSave: Task<Void, Never>?
    /// A reload rebuilding the current deck. Note saves wait for it and use the reloaded deck.
    var reloading: Task<Void, Never>?
    private(set) var startingPresentation = false {
        didSet { presentationChanged() }
    }
    private var presenting: Bool { session != nil || startingPresentation }
    /// The home's background covers never compete with a show; they go on when it has ended.
    private func presentationChanged() {
        updateDeckActions()
        if presenting { sidebar.gallery.stopPrefetch() } else { sidebar.gallery.scheduleSoon() }
    }
    /// A long core call in progress, shown in the status bar.
    private var activity: String?
    var position = 0
    var hasPendingSave: Bool { saving != nil || savePass != nil || noteSave != nil }

    var canRestartForUpdate: Bool {
        session == nil && !startingPresentation && !hasPendingSave && !hasUnsavedEdits &&
            !notesPane.box.isEditing && !inspector.busy && !suggesting && reloading == nil
    }

    var hasUnsavedEdits: Bool { inspector.buffer?.isEdited == true || !pendingNotes.isEmpty }
    /// Notes, by slide, for slides other than the one shown (from the presenter) whose save failed
    /// and the user chose to keep: saved again before leaving, dropped only by a discard, a reload
    /// that replaced the deck, or a deck change.
    private var pendingNotes: [Int: String] = [:]
    /// The slides with a pending note, in order.
    var pendingNoteSlides: [Int] { pendingNotes.keys.sorted() }

    var onImport: (() -> Void)?
    var onRecent: ((String) -> Void)?
    var onOpenURL: (() -> Void)?
    var onReload: (() -> Void)?
    var onNoteSize: ((Int) -> Void)?
    /// A save produced a new generation (the coordinator refreshes thumbnails and recent).
    var onSaved: ((Deck) -> Void)?
    var onAgentSettings: (() -> Void)?
    var onRebuild: (() -> Void)?
    var onMyDecks: (() -> Void)?
    var onPublish: (() -> Void)?
    var onCustomers: (() -> Void)?
    var onSignIn: (() -> Void)?
    var hasStoredSession: (() -> Bool)?
    var onSignOut: (() -> Void)?
    var onImportFolder: (() -> Void)?
    /// 홈으로: close the deck and show the home (ImportController.goHome).
    var onHome: (() -> Void)?
    var onOpenServerDeck: ((PublishDirectory.Deck) -> Void)?
    /// Publish a recent working copy from the home: it opens first, then the usual publish flow runs.
    var onPublishCopy: ((String) -> Void)?
    /// Rename a working copy: the open deck (nil) or a recent one by id (ImportController.rename).
    var onRenameCopy: ((String?) -> Void)?
    /// Change the listed title of one of the user's published decks (AppDelegate).
    var onRenameServerDeck: ((PublishDirectory.Deck) -> Void)?
    /// Delete one of the user's own published decks after its confirmation (AppDelegate).
    var onDeleteServerDeck: ((PublishDirectory.Deck) -> Void)?
    /// Make one of the user's private decks public after its confirmation (AppDelegate).
    var onReleaseServerDeck: ((PublishDirectory.Deck) -> Void)?
    /// A platform request (library, download, publish) is running in the app delegate.
    var platformBusy: (() -> Bool)?
    /// Bumped by every open, publish or rename the user starts from the home, and by 내 발표자료,
    /// so the launch restore of the last deck never replaces what the user chose meanwhile.
    private(set) var homeActions = 0
    func beginCatalogOpen() { homeActions += 1 }
    private var accountState: AccountSession.State = .signedOut
    /// Picks text on the stage for the inspector and shows typed text there (see StagePicker).
    private(set) lazy var picker = StagePicker(main: self)
    private var inspectorShown: NSKeyValueObservation?

    init(rememberLayout: Bool = true) {
        contentHost.view = NSView()
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 140
        sidebarItem.maximumThickness = 280
        sidebarItem.canCollapse = true
        contentItem = NSSplitViewItem(viewController: contentHost)
        contentItem.minimumThickness = 420
        inspectorItem = NSSplitViewItem(viewController: inspector)
        inspectorItem.minimumThickness = 280
        inspectorItem.canCollapse = true
        inspectorItem.holdingPriority = .init(260)
        let window = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Slidory"
        window.minSize = NSSize(width: 900, height: 600)
        window.toolbarStyle = .unified
        super.init(window: window)
        window.delegate = self
        window.keyHandler = { [weak self] event in self?.handleStageKey(event) ?? false }
        // Moves made inside the deck (a click on the slide, its own buttons) reach no key handler,
        // so the window checks the stage's slide, as the presenter window does.
        let poll = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.followStage() }
        }
        RunLoop.main.add(poll, forMode: .common)
        window.onDragging = { [weak self] on in self?.dropHint.isHidden = !on }
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        if rememberLayout { split.splitView.autosaveName = "remarp.main.split" }
        [sidebarItem, contentItem, inspectorItem].forEach(split.addSplitViewItem)
        inspectorItem.isCollapsed = true
        sidebarItem.viewController.view.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        layoutContent(rememberLayout: rememberLayout)
        wireHome()
        inspectorShown = inspectorItem.observe(\.isCollapsed) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.picker.update() }
        }
        window.contentViewController = split
        toolbar.translation = TranslationControls(translation)
        wireTranslation()
        window.toolbar = toolbar.toolbar
        if rememberLayout {
            placeWindow(window)
        } else {
            window.isRestorable = false
        }
        show(nil)
    }
    required init?(coder: NSCoder) { fatalError("MainWindowController is built in code") }

    private func layoutContent(rememberLayout: Bool) {
        let host = contentHost.view
        dropHint.font = .systemFont(ofSize: 22, weight: .semibold)
        dropHint.alignment = .center
        dropHint.textColor = .controlAccentColor
        dropHint.wantsLayer = true
        dropHint.layer?.cornerRadius = 14
        dropHint.layer?.borderWidth = 3
        dropHint.layer?.borderColor = NSColor.controlAccentColor.cgColor
        dropHint.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.92).cgColor
        dropHint.isHidden = true
        for view in [deckArea, home, status, dropHint] {
            view.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(view)
        }
        stageSplit.isVertical = false
        stageSplit.dividerStyle = .thin
        stageSplit.addArrangedSubview(stage.view)
        stageSplit.addArrangedSubview(notesPane.view)
        stageSplit.setHoldingPriority(.init(250), forSubviewAt: 0)
        stageSplit.setHoldingPriority(.init(260), forSubviewAt: 1)
        if rememberLayout { stageSplit.autosaveName = "remarp.main.stage" }
        firstNotesLayout = !rememberLayout || UserDefaults.standard.object(forKey: "NSSplitView Subview Frames remarp.main.stage") == nil
        stageSplit.translatesAutoresizingMaskIntoConstraints = false
        deckArea.addSubview(stageSplit)
        notesPane.onSize = { [weak self] size in self?.onNoteSize?(size) }
        notesPane.box.onSave = { [weak self] index, text in self?.editNote(index, text) }
        notesPane.box.onRevert = { [weak self] index in self?.revertNote(index) }
        status.assist.target = self
        status.assist.action = #selector(assistPresentation(_:))
        sidebar.onSelect = { [weak self] index in self?.selectSlide(index) }
        sidebar.canHide = { [weak self] index in self?.offersHiding(index) == true }
        sidebar.onToggleHidden = { [weak self] index in self?.toggleHidden(index) }
        inspector.onChange = { [weak self] in self?.refreshStatus() }
        inspector.onSave = { [weak self] in Task { _ = await self?.saveIfNeeded() } }
        inspector.onRevert = { [weak self] in self?.revertEdits() }
        inspector.onSuggest = { [weak self] name in self?.suggest(with: name) }
        inspector.onAnimate = { [weak self] name in self?.animate(with: name) }
        inspector.onSettings = { [weak self] in self?.showAgentSettings(nil) }
        inspector.onWriteOrigin = { [weak self] in Task { await self?.writeOrigin() } }
        inspector.onNodeText = { [weak self] row, text in Task { await self?.picker.show(row: row, text: text) } }
        inspector.onSelectRow = { [weak self] _ in Task { await self?.picker.markSelected() } }
        inspector.onSourceText = { [weak self] text in Task { await self?.picker.showSource(text) } }
        NSLayoutConstraint.activate([
            stageSplit.topAnchor.constraint(equalTo: deckArea.topAnchor),
            stageSplit.leadingAnchor.constraint(equalTo: deckArea.leadingAnchor),
            stageSplit.trailingAnchor.constraint(equalTo: deckArea.trailingAnchor),
            stageSplit.bottomAnchor.constraint(equalTo: deckArea.bottomAnchor),
            stage.view.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
            notesPane.view.heightAnchor.constraint(greaterThanOrEqualToConstant: 90),
            status.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            status.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            deckArea.topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor),
            deckArea.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            deckArea.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            deckArea.bottomAnchor.constraint(equalTo: status.topAnchor),
            home.topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor),
            home.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            home.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            home.bottomAnchor.constraint(equalTo: status.topAnchor),
            dropHint.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            dropHint.centerYAnchor.constraint(equalTo: host.centerYAnchor),
            dropHint.widthAnchor.constraint(equalToConstant: 320),
            dropHint.heightAnchor.constraint(equalToConstant: 110),
        ])
    }

    /// First launch fills 85 % of the main screen; later launches restore the remembered frame,
    /// moved back on screen when its display is gone.
    private func placeWindow(_ window: NSWindow) {
        let remembered = UserDefaults.standard.string(forKey: "NSWindow Frame remarp.main") != nil
        window.setFrameAutosaveName("remarp.main")
        guard let main = NSScreen.main ?? NSScreen.screens.first else { return }
        if !remembered {
            window.setFrame(initialFrame(visible: main.visibleFrame), display: false)
        } else {
            window.setFrame(repairedFrame(saved: window.frame, screens: NSScreen.screens.map(\.visibleFrame),
                                          main: main.visibleFrame), display: false)
        }
    }

    var isShowingEmptyState: Bool { !home.isHidden }

    /// A problem before the presentation, with the way to fix it where there is one.
    private func wireTranslation() {
        translation.onProblem = { problem in
            let title = "실시간 번역을 켤 수 없습니다"
            guard problem == .microphoneDenied else { Dialogs.alert(title, problem.message, style: .warning); return }
            if Dialogs.alert(title, problem.message, ok: "시스템 설정 열기", cancel: "취소", style: .warning),
               let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(settings)
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(translationSleeps), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(translationWakes), name: NSWorkspace.didWakeNotification, object: nil)
    }
    @objc private func translationSleeps() { translation.sleep() }
    @objc private func translationWakes() { translation.cleanUp() }

    /// The home's buttons send the window's own actions; an open, publish or rename counts as the
    /// user's choice.
    private func wireHome() {
        let gallery = sidebar.gallery
        home.attach(gallery)
        gallery.setTranslation(TranslationControls(translation))
        gallery.onPlaybackChange = { [weak self] in self?.updateDeckActions() }
        gallery.onPresent = { [weak self] in self?.presentPublication(nil) }
        gallery.prefetchPaused = { [weak self] in self?.presenting ?? true }
        gallery.onInvalidatePresentation = { [weak self] in
            guard let self else { return }
            if self.deck == nil { self.pendingPhone?.end() }
            self.cancelPublication()
        }
        serverList.onResetCatalog = { [weak gallery] in gallery?.reset() }
        serverList.onReloadCatalog = { [weak self] in
            guard let self, self.isShowingEmptyState else { return }
            self.sidebar.gallery.reload()
        }
        serverList.onRenamePublication = { [weak gallery] deck, title in gallery?.rename(deck, to: title) }
        serverList.onDeletePublication = { [weak gallery] deck in gallery?.remove(deck) }
        home.bind(serverList)
        home.onImport = { [weak self] in self?.homeActions += 1; self?.onImport?() }
        home.onImportFolder = { [weak self] in self?.homeActions += 1; self?.onImportFolder?() }
        home.onOpenURL = { [weak self] in self?.homeActions += 1; self?.onOpenURL?() }
        home.onOpenRecent = { [weak self] id in self?.homeActions += 1; self?.onRecent?(id) }
        home.onPublishCopy = { [weak self] id in self?.homeActions += 1; self?.onPublishCopy?(id) }
        home.onOpenServerDeck = { [weak self] deck in self?.homeActions += 1; self?.onOpenServerDeck?(deck) }
        home.onSignIn = { [weak self] in self?.onSignIn?() }
        home.onSignOut = { [weak self] in self?.onSignOut?() }
        home.onRefreshServer = { [weak self] in
            guard let self else { return }
            if self.serverList.account == nil { self.sidebar.gallery.reload() } else { self.serverList.load() }
        }
        home.onRenameRecent = { [weak self] id in self?.homeActions += 1; self?.onRenameCopy?(id) }
        home.onRenameServer = { [weak self] deck in self?.homeActions += 1; self?.onRenameServerDeck?(deck) }
        home.onDeleteServer = { [weak self] deck in self?.homeActions += 1; self?.onDeleteServerDeck?(deck) }
        home.onReleaseServer = { [weak self] deck in self?.homeActions += 1; self?.onReleaseServerDeck?(deck) }
    }

    /// The open working copy can be renamed now: kept on this Mac (not a URL deck), and nothing
    /// that replaces or reads the deck is running (a show, a save, a reload, an AI request, a write
    /// to the original or a platform request). Unsaved edits may stay: a rename changes only the
    /// name, never the generation the inspector and the notes are editing.
    var canRenameDeck: Bool {
        guard let deck, deck.canRename else { return false }
        return session == nil && !startingPresentation && !hasPendingSave && !inspector.busy && !suggesting &&
            reloading == nil && !writingOrigin && platformBusy?() != true
    }

    /// The open deck was renamed: take the new name (and only that) from `renamed`. The slides,
    /// the generation, the inspector's buffer and the notes being typed stay as they are.
    func retitle(_ renamed: Deck) {
        guard var current = deck, current.id == renamed.id, current.remote == nil else { return }
        current.title = renamed.title
        current.sourceTitle = renamed.sourceTitle
        current.named = renamed.named
        deck = current
        window?.title = current.title
        refreshStatus()
    }

    /// The home can be shown: a deck is open and nothing would be cut off by closing it (a show,
    /// a save, a reload, an AI request, an open or a platform request).
    var canGoHome: Bool {
        deck != nil && session == nil && !startingPresentation && !inspector.busy && !suggesting &&
            reloading == nil && !writingOrigin && platformBusy?() != true
    }

    /// Close the deck and show the home. The caller has saved; `Settings.lastDeckID` is kept, so
    /// the next launch still reopens this deck as before.
    func closeDeck() {
        stage.unload()
        sidebar.clear()
        inspector.unload()
        position = 0
        stageEpoch += 1
        stageConfirmed = false
        stuckOn = nil
        show(nil)
    }

    /// Switch between the empty state and a deck.
    func show(_ deck: Deck?) {
        if let deck, !canReadCopy(deck.origin) { return }
        // A note being typed belongs to the deck shown; another deck discards it.
        if deck?.id != self.deck?.id {
            assistEpoch += 1
            notesPane.box.cancel()
            pendingNotes = [:]
        }
        status.assist.isHidden = deck?.supportsPresentationAssist != true
        let returning = self.deck != nil && deck == nil
        self.deck = deck
        if pairing?.target != phoneTarget { pendingPhone?.end() }
        home.setEditing(deck != nil)
        if deck == nil {
            if split.splitViewItems.contains(sidebarItem) {
                sidebarCollapsed = sidebarItem.isCollapsed
                sidebarToggleIndex = toolbar.toolbar.items.firstIndex { $0.itemIdentifier == .toggleSidebar }
                split.removeSplitViewItem(sidebarItem)
            }
            if let index = toolbar.toolbar.items.firstIndex(where: { $0.itemIdentifier == .toggleSidebar }) {
                toolbar.toolbar.removeItem(at: index)
            }
            home.showSection(home.section)
        } else if !split.splitViewItems.contains(sidebarItem) {
            sidebar.gallery.reset()
            sidebar.gallery.isHidden = true
            split.insertSplitViewItem(sidebarItem, at: 0)
            sidebarItem.isCollapsed = sidebarCollapsed
            if let index = sidebarToggleIndex {
                toolbar.toolbar.insertItem(withItemIdentifier: .toggleSidebar, at: min(index, toolbar.toolbar.items.count))
            }
        }
        // Back on the home, or an account signed in while a deck was shown: the list loads once.
        if deck == nil, returning || serverList.phase == .idle {
            if serverList.account == nil { sidebar.gallery.reload() } else { serverList.load() }
        }
        deckArea.isHidden = deck == nil
        if let deck = deck { sidebar.load(deck) }
        if deck != nil {
            contentHost.view.layoutSubtreeIfNeeded()
            placeNotesDividerOnce()
        }
        window?.title = deck?.title ?? "Slidory"
        window?.subtitle = deck.map { "\($0.slides.count)장 · " + ($0.isPage ? "HTML 편집" : $0.editable ? "편집 가능" : $0.remote != nil ? "온라인" : "발표 전용") } ?? ""
        updateDeckActions()
        toolbar.editorItem?.toolTip = deck?.editable == false
            ? "발표 전용 덱입니다. 원본(.md)이나 프로젝트 폴더를 가져오면 편집할 수 있습니다."
            : "편집 패널 보이기/숨기기 (⌥⌘I)"
        if deck?.editable != true { inspectorItem.isCollapsed = true }
        picker.update()
        refreshStatus()
    }

    /// Show slide `index` in the sidebar, stage and notes.
    func showSlide(_ index: Int) {
        guard let deck = deck, deck.slides.indices.contains(index) else { return }
        // The same slide shown again (after a save or reload) keeps its selected text.
        let kept = inspector.buffer?.index == index ? inspector.selectedRow : nil
        position = index
        stageEpoch += 1
        stageConfirmed = false
        unconfirmedSince = Date()
        stuckOn = nil
        sidebar.select(index)
        stage.show(slide: index)
        picker.invalidate()
        loadInspector(deck, index)
        inspector.select(row: kept, focus: false)
        picker.update()
        // The same slide shown again (after a save or reload) keeps a note being typed.
        if !(notesPane.box.isEditing && notesPane.box.editingIndex == index) { notesPane.box.cancel() }
        stage.whenReady { [weak self] in
            guard let self = self, self.position == index else { return }
            // The 2 s of asking count from a loaded page, not from the start of a slow load.
            self.unconfirmedSince = Date()
            self.probeConfirm(index)
            self.showNotes(index)
        }
        refreshStatus()
    }

    /// Load the deck's pages into the stage; slide `index` shows once it is ready.
    func loadStage(address: URL, slide index: Int) {
        guard let deck = deck else { return }
        stage.load(deck, address: address)
        if WebDraft.ownerScope(of: deck.origin, under: home.draftRoot) != nil, canReadCopy(deck.origin),
           let recovery = WebDraft.resumeEdits(for: deck) {
            showSlide(recovery.index)
            inspector.load(recovery, editable: deck.editable)
            inspectorItem.isCollapsed = false
            refreshStatus()
        } else {
            showSlide(min(index, max(0, deck.slides.count - 1)))
        }
    }

    /// Show a long-running step (a save, a URL check) in the status bar; nil clears it.
    /// `announce: false` updates the text without a VoiceOver announcement (a ticking counter).
    func setActivity(_ text: String?, announce: Bool = true) {
        activity = text
        home.setActivity(text, announce: announce)
        refreshStatus()
    }

    func refreshStatus() {
        status.update(deck: deck, edited: hasUnsavedEdits, position: position)
        if let activity = activity, deck != nil { status.info.stringValue = activity }
    }

    private(set) var recentCount = 0
    private var firstNotesLayout = false

    /// Before the user has moved the stage/notes divider, give the notes about a third.
    func windowDidResize(_ notification: Notification) { placeNotesDividerOnce() }
    private func placeNotesDividerOnce() {
        guard firstNotesLayout, !deckArea.isHidden, stageSplit.frame.height > 400 else { return }
        firstNotesLayout = false
        stageSplit.setPosition((stageSplit.frame.height * 0.68).rounded(), ofDividerAt: 0)
    }

    /// Refill the toolbar and File menus of recent working copies.
    func setRecent(_ items: [RecentItem]) {
        recentCount = items.count
        home.setRecent(items)
        for menu in [toolbar.recentMenu, MainMenu.recent] {
            menu.removeAllItems()
            if items.isEmpty {
                menu.addItem(NSMenuItem(title: "최근 작업본 없음", action: nil, keyEquivalent: ""))
            }
            let titles = Dictionary(grouping: items, by: \.title)
            var destination = menu
            for (index, item) in items.enumerated() {
                if index == 12 {
                    let more = NSMenuItem(title: "더 보기", action: nil, keyEquivalent: "")
                    destination = NSMenu(title: more.title)
                    more.submenu = destination
                    menu.addItem(more)
                }
                var label = item.title
                if (titles[item.title]?.count ?? 0) > 1 {
                    label += " · " + item.touched.formatted(date: .numeric, time: .standard)
                }
                let entry = NSMenuItem(title: label, action: #selector(openRecentItem(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = item.id
                destination.addItem(entry)
            }
        }
    }

    @objc private func openRecentItem(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { onRecent?(id) }
    }

    // MARK: Stage keys

    /// Arrow keys, Space and Page Up/Down step through the deck on the stage, as in the presenter;
    /// the sidebar, status and notes follow. Text fields and editors keep their keys.
    func handleStageKey(_ event: NSEvent) -> Bool {
        guard deck != nil, session == nil, stage.isReady else { return false }
        if window?.firstResponder is NSText { return false }
        if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty { return false }
        // H hides or shows the slide in the deck itself, before the web player's own H, which
        // would only skip it in this view until the page loads again.
        if event.keyCode == 4, deck?.canHideSlides == true {
            if !event.isARepeat { toggleHidden(position) }
            return true
        }
        let action: String
        switch event.keyCode {
        case 124, 49, 121: action = "next"   // → Space PgDn
        case 123, 116: action = "prev"       // ← PgUp
        case 125: action = "down"            // ↓
        case 126: action = "up"              // ↑
        default: return false
        }
        Task { await step(action) }
        return true
    }

    private var probing = false
    /// Follow a slide change the deck made by itself. Unsaved inspector edits are never replaced.
    private func followStage() {
        guard !probing, deck != nil, session == nil, stage.isReady, saving == nil,
              window?.isVisible == true else { return }
        probing = true
        // A reply made before the app showed another slide or loaded the stage is stale.
        let epoch = stageEpoch
        let probe = "!\(DeckJS.ready) ? null : " +
            "[\(DeckJS.api).currentSlide, window.__remarpPresenter ? __remarpPresenter.cue() : null]"
        stage.deckView.evaluateJavaScript(probe) { [weak self] value, _ in
            guard let self = self else { return }
            self.probing = false
            guard let reply = value as? [Any], let index = (reply.first as? NSNumber)?.intValue,
                  let deck = self.deck, deck.slides.indices.contains(index), epoch == self.stageEpoch else { return }
            if index == self.position {
                if !self.stageConfirmed { self.confirmStage() }
                return
            }
            // Until the stage has shown the slide the app chose, a different slide is the page
            // starting up (its own first slide, its #n address) or not moving at all: ask again
            // rather than move the window, so the inspector never jumps to a slide nobody chose.
            if !self.stageConfirmed {
                // Asked again for 2 s; after that the page is left alone (no endless key presses
                // into a deck that numbers its slides differently) and the status bar says so.
                // A page that stays put for longer and then moves (the user scrolled or clicked in
                // it) is followed: that move was made on the stage, in view.
                let settledOn = self.stuckOn
                if Date().timeIntervalSince(self.unconfirmedSince) <= 2 {
                    self.stage.show(slide: self.position)
                    return
                }
                // Said once per stuck state, so a pick's own message is not replaced by it.
                if settledOn == nil {
                    self.stuckOn = index
                    self.picker.stageElsewhere()
                    return
                }
                if settledOn == index { return }
            }
            guard !self.hasUnsavedEdits, !self.notesPane.box.isEditing else { return }
            self.follow(slide: index)
            let cue = reply.count > 1 ? reply[1] as? [String: Any] : nil
            self.notesPane.notes.follow((cue?["step"] as? NSNumber)?.intValue, last: (cue?["more"] as? Bool) == false)
        }
    }

    /// Run one deck navigation on the stage and follow it in the sidebar, status and notes.
    func step(_ action: String) async {
        // Leaving a slide with unsaved edits saves first; the stage reloads, so the key ends there.
        if hasUnsavedEdits { _ = await saveIfNeeded(); return }
        let probe = "\(DeckJS.api).handleNavigationAction('\(action)'); " +
            "[\(DeckJS.api).currentSlide, window.__remarpPresenter ? __remarpPresenter.cue() : null]"
        guard let reply = try? await stage.deckView.evaluateJavaScript(probe) as? [Any],
              let index = (reply.first as? NSNumber)?.intValue, let deck = deck, deck.slides.indices.contains(index) else { return }
        if index != position { follow(slide: index) }
        let cue = reply.count > 1 ? reply[1] as? [String: Any] : nil
        notesPane.notes.follow((cue?["step"] as? NSNumber)?.intValue, last: (cue?["more"] as? Bool) == false)
    }

    /// Bumped whenever the app shows a slide, so a stage report asked for before is dropped.
    private var stageEpoch = 0
    /// The stage has reported the slide the app last showed. Until then the stage's own slide is
    /// not followed and the picker writes nothing to it.
    private(set) var stageConfirmed = false
    private var unconfirmedSince = Date.distantPast
    /// The slide an unconfirmed stage stayed on after the app stopped asking.
    private var stuckOn: Int?
    /// Ask the stage right after it is ready, and every 100 ms for a second (an adapter moves a
    /// page with key presses after a short delay), instead of waiting for the next poll.
    private func probeConfirm(_ index: Int, tries: Int = 10) {
        let epoch = stageEpoch
        stage.deckView.evaluateJavaScript("!\(DeckJS.ready) ? null : \(DeckJS.api).currentSlide") { [weak self] value, _ in
            guard let self = self, epoch == self.stageEpoch, !self.stageConfirmed else { return }
            if (value as? NSNumber)?.intValue == index { return self.confirmStage() }
            guard tries > 1 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.probeConfirm(index, tries: tries - 1) }
        }
    }
    private func confirmStage() {
        stageConfirmed = true
        picker.stageArrived()
        // Text typed while the stage was still on its way shows now.
        Task { await picker.showAll() }
    }

    /// The deck moved to `index` on its own: update everything but the stage.
    private func follow(slide index: Int) {
        guard let deck = deck else { return }
        position = index
        stageEpoch += 1
        stageConfirmed = true
        sidebar.select(index)
        picker.invalidate()
        loadInspector(deck, index)
        picker.update()
        notesPane.box.cancel()
        showNotes(index)
        refreshStatus()
    }

    // MARK: Editing

    private func loadInspector(_ deck: Deck, _ index: Int) {
        inspector.load(EditBuffer(deck: deck, index: index), editable: deck.editable)
        if let local = NoteOverrides.assistance(for: deck, at: index) {
            inspector.displayLocalNote(local.notes)
        }
    }

    /// The note of slide `index` as shown and presented, with whether it is an edit on this Mac.
    private func showNotes(_ index: Int) {
        guard let deck = deck, deck.slides.indices.contains(index) else { return }
        notesPane.box.index = index
        notesPane.box.setEdited(NoteOverrides.isEdited(deck, at: index))
        let local = NoteOverrides.assistance(for: deck, at: index)
        let text = NoteOverrides.text(for: deck, at: index)
        if inspector.buffer?.index == index, local != nil || deck.isPage {
            inspector.displayLocalNote(text)
        }
        let draft = WebDraft.ownerScope(of: deck.origin, under: home.draftRoot) != nil
        notesPane.show(notes: text, renderWith: stage.deckView, privateNote: local != nil || draft)
    }

    /// A note edited in the notes pane or the presenter window. A Markdown deck saves it into its
    /// source; a deck the app cannot write (built HTML, URL) keeps it as an edit on this Mac.
    func editNote(_ index: Int, _ text: String) {
        guard let deck = deck, deck.slides.indices.contains(index) else { return }
        if !deck.writesNotes || NoteOverrides.assistance(for: deck, at: index) != nil {
            NoteOverrides.set(text, for: deck, at: index)
            if index == position { showNotes(index) }
            return
        }
        let previous = noteSave
        let pending = Task {
            await previous?.value
            // Saved against the deck a running reload produces, not the generation it replaces.
            while let rebuild = reloading { await rebuild.value }
            // Wait for any save pass or save; the off-slide save below then starts with no await
            // in between, so no other save can begin against the same deck generation.
            await awaitIdleSaves()
            guard let current = self.deck, current.slides.indices.contains(index) else { return }
            if index == position, inspector.buffer?.index == index {
                inspector.apply(text, toNotes: true)
                _ = await saveIfNeeded() // a failure keeps the inspector dirty, so leaving asks again
            } else {
                var buffer = EditBuffer(deck: current, index: index)
                buffer.notes = text
                // This buffer is not kept anywhere else: a cancelled save keeps the note pending.
                if buffer.isEdited, !(await save(buffer)) { pendingNotes[index] = text }
                else { pendingNotes[index] = nil }
            }
        }
        noteSave = pending
        // Clear completed saves even if no navigation calls waitForSaves().
        Task {
            await pending.value
            if noteSave == pending { noteSave = nil }
        }
    }

    func revertNote(_ index: Int) {
        guard let deck = deck else { return }
        let local = NoteOverrides.assistance(for: deck, at: index)
        NoteOverrides.set(nil, for: deck, at: index)
        if local != nil, inspector.buffer?.index == index { inspector.displayLocalNote(nil) }
        if index == position { showNotes(index) }
    }

    /// Pick a slide; unsaved edits are saved first, or kept on the current slide if saving fails.
    func selectSlide(_ index: Int) {
        guard index != position || inspector.buffer == nil else { return }
        notesPane.box.save()
        Task {
            if await saveIfNeeded() { showSlide(index) } else { sidebar.select(position) }
        }
    }

    func revertEdits() {
        guard let deck = deck else { return }
        let kept = inspector.selectedRow
        loadInspector(deck, position)
        // The new buffer saves a typed break in the span the stage shows, as before the revert.
        picker.syncBreaks()
        inspector.select(row: kept, focus: false)
        // The slide shows the file's text again.
        Task { await picker.showAll(); await picker.markSelected() }
        refreshStatus()
    }

    /// Wait until no inspector save and no note save is running, without starting one.
    func waitForSaves() async {
        while true {
            // Yield after a finished save so `save` can clear `saving` before the next look.
            if let pass = savePass { _ = await pass.value; if savePass == pass { savePass = nil }; continue }
            if let running = saving { _ = await running.value; await Task.yield(); continue }
            if let note = noteSave {
                await note.value
                if noteSave == note { noteSave = nil }
                continue
            }
            return
        }
    }

    /// Commit a note being typed in the notes pane, then wait for every save to finish.
    func finishNoteEdits() async {
        notesPane.box.save()
        await waitForSaves()
    }

    /// Before another deck replaces this one, or the app quits: commit a note being typed, then
    /// save the inspector. False when the user cancelled after a failed save.
    func saveBeforeLeaving() async -> Bool {
        await finishNoteEdits()
        return await saveIfNeeded()
    }

    /// Save the inspector's edits, then the pending presenter notes. True when there was nothing
    /// to save, the saves worked, or the user chose to go on without saving. A caller arriving
    /// during another pass waits for that whole pass, then saves whatever is still unsaved;
    /// if the user cancelled in a pass it waited for, it returns false without saving, so
    /// `saveBeforeLeaving` and `selectSlide` stay where they are.
    func saveIfNeeded() async -> Bool {
        guard await awaitIdleSaves() else { return false }
        // Reserved with no await since `awaitIdleSaves` saw nothing running.
        let pass = Task { @MainActor in await self.saveEverything() }
        savePass = pass
        let ok = await pass.value
        if savePass == pass { savePass = nil }
        return ok
    }

    /// Wait until no save pass and no single save is running. Each wait suspends and other
    /// callers resume in between, so both reservations are looked at again after every wait;
    /// a caller that reserves right after this returns does so with no await in between.
    /// False when a pass the caller waited for ended with the user cancelling.
    @discardableResult
    private func awaitIdleSaves() async -> Bool {
        var ok = true
        while true {
            if let pass = savePass {
                if !(await pass.value) { ok = false }
                if savePass == pass { savePass = nil }
                continue
            }
            // A note save outside a pass (from `editNote`): its outcome is that note's, not ours.
            if let running = saving { _ = await running.value; await Task.yield(); continue }
            return ok
        }
    }

    private func saveEverything() async -> Bool {
        // The inspector first: saving the pending note afterwards reloads the inspector, which
        // must not replace an edit that is still unsaved.
        if let buffer = inspector.buffer, buffer.isEdited {
            let ok = await save(buffer)
            if !ok { return false }
            // A note typed in the inspector is newer than that slide's pending presenter note.
            if buffer.notesEdited { pendingNotes[buffer.index] = nil }
        }
        for index in pendingNoteSlides {
            guard let text = pendingNotes[index] else { continue }
            guard let current = deck, current.slides.indices.contains(index) else {
                pendingNotes[index] = nil // its slide is gone (a rebuild); nothing to save it into
                continue
            }
            var buffer = EditBuffer(deck: current, index: index)
            buffer.notes = text
            // Saved, or the user chose to go on without it: either way it is no longer pending.
            if buffer.isEdited {
                let ok = await save(buffer)
                if !ok { return false }
            }
            pendingNotes[index] = nil
        }
        return true
    }

    /// Drop the pending presenter notes: a reload replaced the deck's edits, as the user chose.
    func dropPendingNotes() { pendingNotes = [:] }

    /// Save `buffer` (validated first). Waits for nothing: every caller first waits in
    /// `awaitIdleSaves` (`saveIfNeeded` runs it inside its pass, `editNote` before its own save).
    private func save(_ buffer: EditBuffer) async -> Bool {
        guard let deck = deck else { return true }
        if let problem = buffer.validationError() {
            let discard = Dialogs.alert(problem, "편집한 내용을 버리고 계속할까요?", ok: "편집 버리기", cancel: "고치기", style: .warning)
            if discard { assistEpoch += 1; revertEdits() }
            return discard
        }
        let task = Task { @MainActor in await self.performSave(deck, buffer) }
        saving = task
        inspector.busy = true
        activity = "저장 중…"
        refreshStatus()
        let ok = await task.value
        saving = nil
        inspector.busy = false
        activity = nil
        refreshStatus()
        return ok
    }

    private func performSave(_ deck: Deck, _ buffer: EditBuffer) async -> Bool {
        let saved: Deck
        do {
            if buffer.isPage {
                saved = try await store.savePage(deck, index: buffer.index, texts: buffer.textEdits)
            } else {
                saved = try await store.save(deck, index: buffer.index, body: buffer.body, notes: buffer.notes,
                                             size: buffer.size, allSlides: buffer.allSlides)
            }
        } catch {
            let goOn = Dialogs.alert("저장하지 못했습니다", error.localizedDescription + "\n\n저장하지 않고 계속할까요?",
                                     ok: "저장하지 않고 계속", cancel: "취소", style: .warning)
            if goOn { assistEpoch += 1; revertEdits() }
            return goOn
        }
        return await adopt(saved)
    }

    /// Show the generation a save just made, on the slide shown before.
    private func adopt(_ saved: Deck) async -> Bool {
        guard self.deck?.id == saved.id, canReadCopy(saved.origin) else { return false }
        let index = position
        show(saved)
        onSaved?(saved)
        do {
            let address = try await store.address(for: saved)
            guard self.deck?.id == saved.id, canReadCopy(saved.origin) else { return false }
            loadStage(address: address, slide: index)
        } catch {
            showSlide(index)
            Dialogs.alert("저장했지만 미리보기를 다시 열지 못했습니다", error.localizedDescription, style: .warning)
        }
        return true
    }

    // MARK: Hidden slides

    /// Slide `index` can be hidden or shown again now: the deck keeps the mark and nothing that
    /// replaces or reads the deck is running.
    func canToggleHidden(_ index: Int) -> Bool {
        guard let deck, deck.canHideSlides, deck.slides.indices.contains(index) else { return false }
        return session == nil && !startingPresentation && !inspector.busy && !suggesting && reloading == nil &&
            !writingOrigin && platformBusy?() != true
    }

    /// The command is offered: it works now, or it can say why this deck's slides cannot be hidden.
    private func offersHiding(_ index: Int) -> Bool {
        canToggleHidden(index) || (deck?.hideRefusal != nil && session == nil && !startingPresentation)
    }

    @discardableResult
    func toggleHidden(_ index: Int) -> Task<Bool, Never>? {
        if let reason = deck?.hideRefusal, session == nil {
            Dialogs.alert("이 덱에서는 슬라이드를 숨길 수 없습니다", reason, style: .warning)
            return nil
        }
        guard canToggleHidden(index), let deck else { NSSound.beep(); return nil }
        let hidden = !deck.slides[index].hidden
        return Task { await setHidden(hidden, at: index, of: deck.id) }
    }

    /// Unsaved edits are saved first: the hidden mark goes into the same source.
    private func setHidden(_ hidden: Bool, at index: Int, of id: String) async -> Bool {
        notesPane.box.save()
        guard await saveIfNeeded(), let deck, deck.id == id, canToggleHidden(index) else { return false }
        let task = Task { @MainActor () async -> Bool in
            do {
                let saved = try await self.store.setHidden(deck, index: index, hidden: hidden)
                return await self.adopt(saved)
            } catch {
                Dialogs.alert(hidden ? "슬라이드를 숨기지 못했습니다" : "슬라이드를 다시 보이지 못했습니다", error.localizedDescription, style: .warning)
                return false
            }
        }
        saving = task
        inspector.busy = true
        activity = "저장 중…"
        refreshStatus()
        let ok = await task.value
        saving = nil
        inspector.busy = false
        activity = nil
        refreshStatus()
        return ok
    }

    /// Write a page deck's saved text back to the HTML file it came from. Unsaved edits are saved
    /// first; the user confirms; a file changed elsewhere since the import is replaced only when
    /// the user chooses to. The core backs the file up and replaces it atomically.
    func writeOrigin() async {
        // A second click while the first write is still asking, saving or writing does nothing.
        guard !writingOrigin else { return }
        writingOrigin = true
        defer { writingOrigin = false }
        guard let first = deck, first.writesOrigin, session == nil, await saveIfNeeded(),
              let deck = deck, deck.id == first.id, !inspector.busy else { return }
        let name = (deck.origin as NSString).lastPathComponent
        guard Dialogs.alert("원본 HTML에 쓰기", "저장한 텍스트와 슬라이드 숨김을 \(name)에 씁니다. 바뀐 텍스트와 숨김 표시만 고치고 나머지 마크업, 스타일, 스크립트, 노트는 그대로 둡니다. 쓰기 전에 지금 파일을 작업본에 백업합니다.",
                            ok: "쓰기", cancel: "취소") else { return }
        inspector.busy = true
        setActivity("원본 HTML에 쓰는 중…")
        defer { inspector.busy = false; setActivity(nil) }
        var result: OriginWrite?
        do {
            result = try await store.writeOrigin(deck, force: false)
        } catch DeckStoreError.originChanged {
            let replace = Dialogs.alert("원본 HTML이 바뀌었습니다",
                                        "\(name)이(가) 가져온 뒤 다른 곳에서 바뀌었습니다. 덮어쓰면 그 변경이 사라집니다(지금 파일은 백업합니다). 취소하면 원본과 작업본 모두 그대로 둡니다. 원본의 변경을 가져오려면 원본에서 새로고침하세요.",
                                        ok: "덮어쓰기", cancel: "취소", style: .warning)
            guard replace else { return }
            do {
                result = try await store.writeOrigin(deck, force: true)
            } catch DeckStoreError.conflict {
                await reopenAfterConflict(deck)
                return
            } catch {
                await offerCopy(deck, after: error)
                return
            }
        } catch DeckStoreError.conflict {
            await reopenAfterConflict(deck)
            return
        } catch {
            await offerCopy(deck, after: error)
            return
        }
        guard let done = result else { return }
        if self.deck?.id == done.deck.id { self.deck = done.deck; refreshStatus() }
        if done.written, let warning = done.warning {
            Dialogs.alert("원본 HTML에 썼습니다", "\(name)을(를) 바꿨지만 파일 속성은 확인하지 못했습니다. Finder 정보 가져오기에서 태그와 권한을 확인하세요.\n\(warning)\n이전 파일은 여기에 백업했습니다:\n\(done.backup ?? "")", style: .warning)
        } else if done.written {
            let system = done.systemAttributes.isEmpty ? ""
                : "\n복사한 뒤 시스템이 값을 다시 기록한 속성(\(done.systemAttributes.joined(separator: ", ")))은 시스템이 정한 값입니다."
            Dialogs.alert("원본 HTML에 썼습니다", "\(name)을(를) 바꿨습니다. 권한, 그룹, 파일 플래그, ACL, 확장 속성(격리 정보, 태그 포함)은 그대로입니다. 이전 파일은 여기에 백업했습니다:\n\(done.backup ?? "")\(system)")
        } else {
            Dialogs.alert("바꿀 내용이 없습니다", "\(name)은(는) 이미 저장한 텍스트와 같습니다.")
        }
    }

    /// True from the first click on 원본 HTML에 쓰기… until that write is done.
    private var writingOrigin = false

    /// The working copy changed elsewhere (another window saved it) since this one loaded it: saving
    /// under another name would send the same stale version, so offer to open the copy again.
    private func reopenAfterConflict(_ deck: Deck) async {
        guard Dialogs.alert("작업본이 바뀌었습니다", "다른 창에서 이 작업본을 저장했습니다. 원본 HTML에 쓰지 않았습니다. 작업본을 다시 열어 확인한 다음 다시 쓰세요.",
                            ok: "다시 열기", cancel: "닫기", style: .warning) else { return }
        do {
            let fresh = try await store.open(id: deck.id)
            guard self.deck?.id == deck.id, canReadCopy(fresh.origin) else { return }
            let index = position
            show(fresh)
            let address = try await store.address(for: fresh)
            guard self.deck?.id == fresh.id, canReadCopy(fresh.origin) else { return }
            loadStage(address: address, slide: index)
        } catch {
            Dialogs.alert("작업본을 다시 열지 못했습니다", error.localizedDescription, style: .warning)
        }
    }

    /// The original was not replaced (its metadata could not be kept, or the write failed): say why
    /// and offer to save the page as another file, leaving the original as it is.
    private func offerCopy(_ deck: Deck, after error: Error) async {
        let name = (deck.origin as NSString).lastPathComponent
        guard Dialogs.alert("원본 HTML에 쓰지 못했습니다", error.localizedDescription + "\n\n편집한 내용은 작업본에 저장되어 있습니다. 다른 이름으로 저장할 수 있습니다.",
                            ok: "다른 이름으로 저장…", cancel: "닫기", style: .warning) else { return }
        let suggested = ((name as NSString).deletingPathExtension) + " (편집됨).html"
        var target: URL?
        if let pick = Dialogs.savePath {
            target = pick(suggested)
        } else {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = suggested
            panel.allowedContentTypes = [.html]
            panel.directoryURL = URL(fileURLWithPath: (deck.origin as NSString).deletingLastPathComponent)
            if let window = window, await panel.beginSheetModal(for: window) == .OK { target = panel.url }
        }
        guard let url = target else { return }
        do {
            try await store.writeCopy(deck, to: url)
            Dialogs.alert("다른 이름으로 저장했습니다", url.path + "\n원본 HTML(\(name))은 바뀌지 않았습니다.")
        } catch {
            Dialogs.alert("저장하지 못했습니다", error.localizedDescription, style: .warning)
        }
    }

    /// Which slide a suggestion was asked for; it applies only there.
    struct SuggestionTarget { let deckID: String, generation: String, index: Int, toNotes: Bool }

    func suggestionTarget(toNotes: Bool) -> SuggestionTarget {
        SuggestionTarget(deckID: deck?.id ?? "", generation: deck?.generation ?? "",
                         index: inspector.buffer?.index ?? -1, toNotes: toNotes)
    }

    /// Put a reviewed suggestion into the inspector, if the deck and slide are still the ones asked about.
    @discardableResult
    func apply(_ target: SuggestionTarget, text: String) -> Bool {
        guard deck?.id == target.deckID, deck?.generation == target.generation,
              inspector.buffer?.index == target.index else { return false }
        inspector.apply(text, toNotes: target.toNotes)
        return true
    }

    /// Put a reviewed animation into the inspector: the body, and the notes when they were accepted.
    @discardableResult
    func apply(_ target: SuggestionTarget, body: String, notes: String?) -> Bool {
        guard deck?.id == target.deckID, deck?.generation == target.generation,
              inspector.buffer?.index == target.index else { return false }
        inspector.apply(body, toNotes: false)
        if let notes = notes { inspector.apply(notes, toNotes: true) }
        return true
    }

    var suggesting: Bool {
        get { inspector.suggesting }
        set { inspector.suggesting = newValue; status.assist.isEnabled = !newValue }
    }

    private var canAssist: Bool {
        deck?.supportsPresentationAssist == true && !suggesting && session == nil && !startingPresentation
            && !inspector.busy && reloading == nil && window?.attachedSheet == nil
    }

    func assistPresentation(_ sender: Any?) {
        guard canAssist, let window = window else { NSSound.beep(); return }
        let epoch = assistEpoch
        let index = position
        suggesting = true
        Task { [self] in
            defer { suggesting = false }
            guard await saveBeforeLeaving(), assistEpoch == epoch, let deck = self.deck,
                  deck.slides.indices.contains(index) else { return }
            let current = { [weak self] in
                guard let self = self else { return false }
                return self.assistEpoch == epoch && self.deck?.id == deck.id && self.deck?.generation == deck.generation
                    && self.session == nil && !self.startingPresentation && !self.hasUnsavedEdits
                    && !self.notesPane.box.isEditing && self.reloading == nil && !self.inspector.busy
            }
            // Saving a page reloads WebKit. Read only the newly loaded document.
            for _ in 0..<150 {
                if stage.isReady || stage.failure != nil || !current() { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard current() else { return }
            guard stage.isReady, stage.generation == deck.generation, let rows = try? await stage.deckView.callAsyncJavaScript(
                "return window.__remarpAssistText()", arguments: [:], in: nil, contentWorld: .page
            ) as? [[String: String]], rows.count == deck.slides.count else {
                Dialogs.alert("슬라이드 텍스트를 읽지 못했습니다", "미리보기가 열린 뒤 다시 시도하세요.", style: .warning)
                return
            }
            guard current() else { return }
            let inputs = rows.enumerated().map { i, row in
                PresentationAssist.Input(deck: deck, index: i, title: row["title"] ?? "", text: row["text"] ?? "")
            }
            guard inputs.contains(where: { $0.hasContent }) else {
                Dialogs.alert("보낼 텍스트가 없습니다", "이미지는 전송하지 않습니다. 발표자 노트를 작성한 뒤 다시 시도하세요.")
                return
            }
            let dialog = PresentationAssistDialog(inputs: inputs, index: index)
            guard let (requested, options) = dialog.configure(), current() else { return }
            let results = await dialog.generate(in: window, inputs: requested, options: options, current: current)
            guard !results.isEmpty, current(), let choice = dialog.choose(results), current() else { return }
            // A slide whose note changed after its request keeps that note; the others are applied.
            let stale = choice.slides.filter { NoteOverrides.text(for: deck, at: $0.input.index) != $0.input.notes }
            for proposal in choice.slides where !stale.contains(where: { $0.input.index == proposal.input.index }) {
                NoteOverrides.apply(proposal, for: deck, advance: choice.advance)
            }
            showNotes(position)
            if !stale.isEmpty {
                let numbers = stale.prefix(10).map { String($0.input.index + 1) }.joined(separator: ", ")
                let pages = stale.count > 10 ? numbers + " 외 \(stale.count - 10)장" : numbers
                Dialogs.alert("일부 장에 적용하지 못했습니다",
                              "요청 뒤 노트가 바뀐 장은 기존 노트를 유지했습니다.\n대상 슬라이드: \(pages)\n다시 요청하면 바뀐 노트로 보완합니다.",
                              style: .warning)
            }
        }
    }

    /// Ask a provider CLI for a revision of the slide body or notes, then review it before applying.
    func suggest(with provider: String) {
        guard let buffer = inspector.buffer, !buffer.isHTML, !buffer.isPage, !suggesting else { return }
        guard let path = Dialogs.agentExecutable(for: provider) else { return }
        let pick = NSAlert()
        pick.messageText = "\(provider)에게 수정 제안 받기"
        pick.informativeText = "무엇을 고칠까요?"
        pick.addButton(withTitle: "본문"); pick.addButton(withTitle: "노트"); pick.addButton(withTitle: "취소")
        let choice = pick.runModal()
        guard choice != .alertThirdButtonReturn else { return }
        let toNotes = choice == .alertSecondButtonReturn
        guard let input = Dialogs.fields("수정 요청", "선택한 내용과 함께 \(provider)에 전달합니다.",
                                         [("지시", "", false)], ok: "제안 받기"), !input[0].isEmpty else { return }
        let target = suggestionTarget(toNotes: toNotes)
        suggesting = true
        activity = "\(provider) 제안 받는 중…"
        refreshStatus()
        Task {
            defer { suggesting = false; activity = nil; refreshStatus() }
            do {
                let reply = try await CoreBridge.call("agent", [
                    "provider": provider, "executable": path, "model": Settings.agentModel(provider),
                    "instruction": input[0], "text": toNotes ? buffer.notes : buffer.body, "target": toNotes ? "notes" : "body"])
                guard let text = reply as? String,
                      let reviewed = Dialogs.review("수정 제안 검토", text, ok: "작업본에 적용") else { return }
                if apply(target, text: reviewed) {
                    _ = await saveIfNeeded()
                } else {
                    Dialogs.alert("제안을 적용하지 않았습니다", "제안을 요청한 뒤 다른 슬라이드나 덱으로 옮겼습니다. 그 슬라이드에서 다시 요청하세요.")
                }
            } catch {
                Dialogs.alert("수정 제안을 받지 못했습니다", error.localizedDescription, style: .warning)
            }
        }
    }

    /// The techniques an animation request can name; ids are those of `app/techniques.py`.
    static let techniques: [(id: String, label: String)] = [
        ("auto", "AI에게 맡기기"), ("fragments", "순차 공개"), ("canvas", "캔버스 단계"),
        ("line-art", "라인 아트 장면"), ("sketch", "스케치 다이어그램"), ("smil", "SMIL 흐름도"),
    ]
    /// Where a Claude Code hand-off is copied; the window checks use a private pasteboard.
    var pasteboard = NSPasteboard.general

    /// Ask a provider CLI to restyle the slide with a technique, reviewing the body and then any
    /// revised notes before applying them, or copy a request for Claude Code's /slide-fix.
    @discardableResult
    func animate(with provider: String) -> Task<Void, Never>? {
        guard let buffer = inspector.buffer, !buffer.isHTML, !buffer.isPage, let deck = deck, !suggesting,
              let request = Dialogs.animation("애니메이션으로 표현", techniques: Self.techniques) else { return nil }
        let index = buffer.index
        let slide = deck.slides.indices.contains(index) ? deck.slides[index] : Slide(title: "", body: "", notes: "")
        if request.handoff {
            return Task { await handOff(request, deck: deck, index: index, slide: slide) }
        }
        guard let path = Dialogs.agentExecutable(for: provider) else { return nil }
        let target = suggestionTarget(toNotes: false)
        let previous = index > 0 && deck.slides.indices.contains(index - 1) ? deck.slides[index - 1].title : ""
        let next = deck.slides.indices.contains(index + 1) ? deck.slides[index + 1].title : ""
        suggesting = true
        activity = "\(provider) 애니메이션 제안 받는 중…"
        refreshStatus()
        return Task {
            defer { suggesting = false; activity = nil; refreshStatus() }
            do {
                let reply = try await CoreBridge.call("animate", [
                    "provider": provider, "executable": path, "model": Settings.agentModel(provider),
                    "technique": request.technique, "instruction": request.instruction,
                    "body": buffer.body, "notes": buffer.notes, "index": index,
                    "previous_title": previous, "next_title": next])
                guard let result = reply as? [String: Any], let body = result["body"] as? String,
                      let reviewed = Dialogs.review("수정 제안 검토", body, ok: "작업본에 적용") else { return }
                var notes: String?
                if let proposed = result["notes"] as? String {
                    notes = Dialogs.review("노트 검토 (↓ 단계 표시)", proposed, ok: "노트에도 적용")
                }
                if apply(target, body: reviewed, notes: notes) {
                    _ = await saveIfNeeded()
                } else {
                    Dialogs.alert("제안을 적용하지 않았습니다", "제안을 요청한 뒤 다른 슬라이드나 덱으로 옮겼습니다. 그 슬라이드에서 다시 요청하세요.")
                }
            } catch {
                Dialogs.alert("애니메이션 제안을 받지 못했습니다", error.localizedDescription, style: .warning)
            }
        }
    }

    /// The app's edits stay in its working copy, so the request names the imported file instead.
    private func handOff(_ request: AnimationRequest, deck: Deck, index: Int, slide: Slide) async {
        do {
            let reply = try await CoreBridge.call("handoff", [
                "origin": deck.origin, "file": slide.file, "index": index, "title": slide.title,
                "label": request.label, "instruction": request.instruction])
            guard let text = (reply as? [String: Any])?["text"] as? String else { return }
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            var message = "Claude Code에서 /slide-fix가 원본을 고친 뒤, 원본에서 새로고침(⌘R)으로 결과를 불러오세요."
            if deck.edited { message += "\n\n이 작업본에서 저장한 수정은 원본에 없고, 새로고침하면 사라집니다." }
            Dialogs.alert("Claude Code에 붙여 넣으세요", message)
        } catch {
            Dialogs.alert("Claude Code로 넘기지 못했습니다", error.localizedDescription, style: .warning)
        }
    }

    // MARK: DeckActions

    func saveSlide(_ sender: Any?) { Task { _ = await saveIfNeeded() } }

    func importDeck(_ sender: Any?) { onImport?() }
    func goHome(_ sender: Any?) {
        guard canGoHome else { NSSound.beep(); return }
        onHome?()
    }
    func openURL(_ sender: Any?) { onOpenURL?() }
    func reloadDeck(_ sender: Any?) {
        guard deck != nil, session == nil else { NSSound.beep(); return }
        onReload?()
    }
    func openRecentDeck(_ sender: Any?) {
        guard let view = sender as? NSView else { return }
        toolbar.recentMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }

    private var phoneTarget: PhoneTarget? {
        if let deck { return .deck(deck.id, deck.remote) }
        return sidebar.gallery.selected.map { .publication($0.identity, sidebar.gallery.selectionID) }
    }

    var canConnectPhone: Bool { session != nil || canPlay }

    /// Reopen the chosen mode. A new pairing always starts with the relay.
    func connectPhone(_ sender: Any?) {
        checkViewerSession?()
        if let phone = session?.remote ?? pendingPhone, phone.link.running {
            phone.showPanel()
        } else {
            connectRelay()
        }
    }

    func connectRelay() {
        checkViewerSession?()
        guard canConnectPhone else { return }
        guard let config = relayConfig?() else {
            if Dialogs.alert("인터넷 중계에는 Mac 로그인이 필요합니다",
                             "Mac에서 로그인한 뒤 휴대폰 연결을 다시 누르세요. 휴대폰은 다른 Wi‑Fi나 모바일 데이터에서도 로그인 없이 QR 코드로 연결됩니다. 같은 Wi‑Fi라면 재생 ▸ 휴대폰 연결 (같은 네트워크)을 선택하세요.",
                             ok: "플랫폼에 로그인…", cancel: "취소",
                             level: session == nil ? nil : NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)) {
                onSignIn?()
            }
            return
        }
        showPhone(.relay(config))
    }

    func showPhone(_ mode: PhoneRemote.Mode) {
        checkViewerSession?()
        if let session {
            session.showRemote(mode, checkAccount: checkViewerSession)
            return
        }
        guard canPlay, let target = phoneTarget else { return }
        if let pairing, pairing.target == target, pairing.phone.link.running,
           (pairing.phone.relay != nil) == mode.isRelay {
            pairing.phone.showPanel()
            return
        }
        pendingPhone?.end()
        if deck == nil { homeActions += 1 }
        let phone = PhoneRemote(mode: mode)
        pairing = (target, phone)
        phone.checkAccount = checkViewerSession
        phone.onStatus = { [weak self] status in self?.updatePhoneLabel(status) }
        phone.onEnd = { [weak self, weak phone] in
            guard let self, self.pendingPhone === phone else { return }
            self.pairing = nil
            self.updatePhoneLabel("휴대폰 연결")
        }
        phone.start()
        phone.showPanel()
    }

    private func updatePhoneLabel(_ label: String) {
        toolbar.toolbar.items.first { $0.itemIdentifier == .phone }?.label = label
    }

    private var canPlay: Bool {
        if deck == nil { return canPresentPublication }
        return session == nil && !startingPresentation
    }

    private var canPresentPublication: Bool {
        guard let selection = sidebar.gallery.selected, home.section == .catalog else { return false }
        switch accountState {
        case .signedIn(let claims): guard serverList.account == claims.sub else { return false }
        case .signedOut: guard selection.target.customer == nil else { return false }
        case .signingIn: return false
        }
        return isShowingEmptyState && !sidebar.gallery.refreshingSelection &&
            window?.attachedSheet == nil && !home.busy && platformBusy?() != true &&
            session == nil && !startingPresentation && !presentingPublication
    }

    func presentPublication(_ sender: Any?) {
        checkViewerSession?()
        let gallery = sidebar.gallery
        guard canPresentPublication, let item = gallery.selected else { return }
        let request = HomePresentation(item)
        publication = request
        homeActions += 1
        startingPresentation = true
        home.setBusy(true)
        gallery.presentationError.isHidden = true
        setActivity("발표 준비 중… 미리보기를 닫으면 취소됩니다.")
        request.onFailure = { [weak self, weak request] in
            guard let self, let request, self.publication === request else { return }
            self.cancelPublication()
            let gallery = self.sidebar.gallery
            if request.denied { gallery.denyAccess(to: request.selection) }
            gallery.presentationError.stringValue = request.transferMessage ?? "발표를 시작할 수 없습니다. 로그인 상태와 접근 권한을 확인한 후 다시 시도하세요."
            gallery.presentationError.isHidden = false
        }
        request.onReady = { [weak self, weak request] show in
            guard let self, let request else { return }
            self.checkViewerSession?()
            guard self.publication === request else { return }
            let gallery = self.sidebar.gallery
            guard self.isShowingEmptyState, self.window?.isVisible == true,
                  !gallery.refreshingSelection, gallery.selected?.identity == request.selection.identity, self.session == nil else {
                self.cancelPublication()
                return
            }
            self.startingPresentation = false
            self.setActivity(nil)
            self.beginPresentation(show, from: 0)
            gallery.recordPresented(request.selection)
        }
        request.prepare(loadViewer: gallery.loadViewer, translation: translation) { [weak self, weak request] in
            guard let self, let request, self.publication === request else { return }
            self.session = nil
            self.cancelPublication()
            self.picker.update()
            self.showWindow(nil)
            self.window?.makeFirstResponder(self.sidebar.gallery.table)
            self.sidebar.gallery.preview.scrollToVisible(self.sidebar.gallery.preview.bounds)
        }
    }

    private func cancelPublication() {
        guard let request = publication else { return }
        pendingPhone?.end()
        if let session {
            session.stop()
            return
        }
        publication = nil
        request.releaseViews()
        startingPresentation = false
        home.setBusy(false)
        setActivity(nil)
    }

    func windowWillClose(_ notification: Notification) {
        pendingPhone?.end()
        cancelPublication()
    }

    private func beginPresentation(_ show: PresentationController, from slide: Int) {
        show.presenterEnabled = toolbar.presenterEnabled
        show.twoWindows = toolbar.twoWindows
        show.startSlide = slide
        show.onOpenPhone = { [weak self] in self?.connectPhone(nil) }
        if let pairing {
            self.pairing = nil
            updatePhoneLabel("휴대폰 연결")
            let phone = pairing.phone
            if pairing.target == phoneTarget, phone.link.running, phone.relay?.expireIfNeeded() != true {
                show.adopt(phone)
            } else {
                phone.end()
            }
        }
        session = show
        picker.update()
        window?.orderOut(nil)
        show.start()
    }

    /// Hide the slide on the stage from the presentation, or show it again.
    func toggleSlideHidden(_ sender: Any?) { toggleHidden(position) }
    /// Present from the slide on the stage (▶, ⌥⌘P), as PowerPoint's "from current slide"; when that
    /// one is hidden, from the next shown slide.
    func present(_ sender: Any?) { startPresenting(from: position) }
    /// Present from the first slide (⇧⌥⌘P).
    func presentFromStart(_ sender: Any?) { startPresenting(from: 0) }

    /// Edits are saved first, the main window hides while the session runs, and the note size
    /// chosen in the presenter window carries back.
    private func startPresenting(from slide: Int) {
        if deck == nil {
            presentPublication(nil)
            return
        }
        guard canPlay else { return }
        startingPresentation = true
        notesPane.box.save()
        Task {
            defer {
                startingPresentation = false
                if session == nil { pendingPhone?.end() }
            }
            guard await saveIfNeeded(), let deck = self.deck else { return }
            do {
                let address = try await store.address(for: deck)
                guard self.deck == deck else { return }
                if pendingPhone != nil { checkViewerSession?() }
                let session = PresentationController(entry: deck.entry, address: address, slides: NoteOverrides.slides(of: deck),
                                                     translation: translation) { [weak self] in
                    guard let self = self else { return }
                    self.session = nil
                    self.picker.update()
                    self.showWindow(nil)
                    self.notesPane.resize()
                }
                for index in deck.slides.indices {
                    session.assistance[index] = NoteOverrides.assistance(for: deck, at: index)
                }
                session.onEditNote = { [weak self] index, text in self?.editNote(index, text ?? "") }
                beginPresentation(session, from: deck.shownSlide(from: slide))
            } catch {
                Dialogs.alert("발표를 시작할 수 없습니다", error.localizedDescription, style: .warning)
            }
        }
    }
    func togglePresenterView(_ sender: Any?) {
        toolbar.togglePresenter()
    }
    func toggleEditor(_ sender: Any?) {
        guard deck?.editable == true else { NSSound.beep(); return }
        inspectorItem.animator().isCollapsed.toggle()
    }
    func largerNotes(_ sender: Any?) { onNoteSize?(Settings.steppedNoteSize(Settings.noteSize, by: 1)) }
    func smallerNotes(_ sender: Any?) { onNoteSize?(Settings.steppedNoteSize(Settings.noteSize, by: -1)) }
    func showAgentSettings(_ sender: Any?) {
        let name = inspector.provider.titleOfSelectedItem ?? "Claude"
        guard let selected = AgentSettingsDialog(provider: name).run() else { return }
        inspector.provider.selectItem(withTitle: selected)
        UserDefaults.standard.set(selected, forKey: "provider")
    }

    func rebuildDraft(_ sender: Any?) { onRebuild?() }
    /// 내 발표자료 brings the home's server list forward: the user's choice, as a home action is.
    func myDecks(_ sender: Any?) {
        homeActions += 1
        onMyDecks?()
    }
    /// 파일 ▸ 이름 변경…: the open working copy, or on the home the selected row.
    func renameDeck(_ sender: Any?) {
        if deck != nil {
            guard canRenameDeck else { NSSound.beep(); return }
            onRenameCopy?(nil)
        } else {
            home.renameSelection()
        }
    }
    func publishDraft(_ sender: Any?) { onPublish?() }
    func manageCustomers(_ sender: Any?) { onCustomers?() }
    func signIn(_ sender: Any?) { onSignIn?() }
    func signOut(_ sender: Any?) { onSignOut?() }
    func accountInfo(_ sender: Any?) {}

    /// The launch restore of the last deck is running (ImportController.restoreLast).
    var restoring = false

    func setAccount(_ state: AccountSession.State) {
        assistEpoch += 1
        // A token refresh for the same owner and grants keeps the current phone.
        switch (accountState, state) {
        case (.signedIn(let old), .signedIn(let new)) where old.sub == new.sub && Set(old.groups) == Set(new.groups):
            break
        case (.signedOut, .signedOut):
            // A rejected stored login can report signedOut again while the anonymous
            // catalog is loading or already visible. It owns no private state to reset.
            return
        default:
            if case .signedIn(let old) = accountState {
                CustomerClipboard.clear()
                let sameOwner: Bool
                if case .signedIn(let next) = state { sameOwner = old.sub == next.sub }
                else { sameOwner = false }
                if !sameOwner { translation.accountEnded() }
                NotificationCenter.default.post(name: CustomerSettings.signedOut, object: nil,
                                                userInfo: ["reload": sameOwner])
            }
            if let phone = pendingPhone, phone.relay != nil { phone.end() }
            if let phone = session?.remote, phone.relay != nil { phone.end() }
        }
        accountState = state
        // Closing a private working copy reloads Home. Invalidate the outgoing
        // workspace first so that reload belongs to the new account.
        let alreadyHome = isShowingEmptyState
        let changed = serverList.accountChanged(state)
        if let deck, !canReadCopy(deck.origin) {
            session?.stop()
            // Drafts are editable HTML pages. Their note callback commits locally and
            // synchronously. Preserve the text fields before unloading the inspector.
            notesPane.box.save()
            WebDraft.preserveEdits(inspector.buffer, for: deck)
            closeDeck()
        }
        let allowed = home.recents.items.filter { canReadCopy($0.origin) }
        if allowed.count != home.recents.items.count { setRecent(allowed) }
        // Another account, signing in or signing out clears the server list first; a new account's
        // list loads at once while the home shows, otherwise when the home is next shown.
        // During the launch restore the home may be about to give way to the last deck: the list
        // waits (idle) and loads when the restore ends on the home, or when the home next shows.
        if changed && alreadyHome && !restoring { serverList.load() }
        home.setAccount(state)
        if case .signedOut = state, alreadyHome, sidebar.gallery.fetchPublic != nil, sidebar.gallery.rows.isEmpty {
            sidebar.gallery.reload()
        }
        let name = AccountMenu.signedInName(state) ?? ""
        status.account.stringValue = name
        status.account.isHidden = name.isEmpty
    }

    /// A platform request started or ended: 홈 and the other deck actions follow at once.
    func refreshDeckActions() { updateDeckActions() }

    // AppKit validates only visible items. Keep overflow actions in sync with their own window.
    private func updateDeckActions() {
        for item in toolbar.toolbar.items where MainToolbar.deckActions.contains(item.itemIdentifier) {
            item.target = self
            item.isEnabled = validateToolbarItem(item)
        }
    }

    /// Toolbar autovalidation asks here; without it AppKit re-enables Edit for read-only decks.
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier {
        case .myDecks: return session == nil && !startingPresentation && (deck == nil || canGoHome)
        case .home: return canGoHome
        case .publishDeck: return deck != nil && deck?.remote == nil && session == nil && !startingPresentation
        case .editor: return deck?.editable == true
        case .phone: return canPlay || pendingPhone?.link.running == true
        case .present: return canPlay
        case .reload: return deck != nil && session == nil
        default: return true
        }
    }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(assistPresentation(_:)): return canAssist
        // A Remarp page is refused with the reason (ImportController.rebuild), not hidden.
        case #selector(rebuildDraft(_:)): return (deck?.editable == false || deck?.isPage == true) && stage.isReady && session == nil
        case #selector(myDecks(_:)): return session == nil && !startingPresentation && (deck == nil || canGoHome)
        case #selector(renameDeck(_:)):
            if deck != nil { return canRenameDeck }
            return isShowingEmptyState && home.renameTarget != nil
        case #selector(goHome(_:)): return canGoHome
        case #selector(publishDraft(_:)):
            return deck != nil && deck?.remote == nil && session == nil && !startingPresentation
        case #selector(manageCustomers(_:)):
            item.isHidden = AccountMenu.signedInName(accountState) == nil
            return !item.isHidden && session == nil && !startingPresentation &&
                platformBusy?() != true && window?.attachedSheet == nil
        case #selector(signIn(_:)), #selector(signOut(_:)): return AccountMenu.isEnabled(item.action!, state: accountState, hasStoredSession: hasStoredSession?() ?? false)
        case #selector(accountInfo(_:)):
            item.isHidden = AccountMenu.signedInName(accountState) == nil
            if case .signedIn(let claims) = accountState { item.title = AccountMenu.signedInTitle(name: claims.name, email: claims.email) }
            return false
        case #selector(importDeck(_:)), #selector(openURL(_:)): return !presentingPublication
        case #selector(presentPublication(_:)): return canPresentPublication
        case #selector(present(_:)), #selector(presentFromStart(_:)): return canPlay
        case #selector(toggleSlideHidden(_:)):
            let slides = deck?.slides ?? []
            item.title = SidebarViewController.hideTitle(slides.indices.contains(position) && slides[position].hidden)
            return offersHiding(position)
        case #selector(reloadDeck(_:)): return deck != nil && session == nil
        case #selector(toggleEditor(_:)): return deck?.editable == true
        case #selector(saveSlide(_:)): return hasUnsavedEdits
        case #selector(togglePresenterView(_:)):
            item.state = toolbar.presenterEnabled ? .on : .off
            return true
        default: return true
        }
    }
}

/// The main window hands key presses to the controller before the first responder sees them,
/// so arrow keys reach the deck even while the sidebar list has focus.
final class MainWindow: NSWindow {
    var keyHandler: ((NSEvent) -> Bool)?
    static let dragTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL]
    /// Opens dropped deck files and web links; true when the drop was taken.
    var dropHandler: (([URL]) -> Bool)?
    /// Called with true while an openable drag is over the window, false when it leaves.
    var onDragging: ((Bool) -> Void)?

    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        registerForDraggedTypes(Self.dragTypes)
    }

    private func urls(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? []
    }
    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let ok = ImportController.dropTarget(urls(sender)) != nil
        onDragging?(ok)
        return ok ? .copy : []
    }
    func draggingExited(_ sender: NSDraggingInfo?) { onDragging?(false) }
    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDragging?(false)
        return dropHandler?(urls(sender)) ?? false
    }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, keyHandler?(event) == true { return }
        super.sendEvent(event)
    }
}
