import AppKit
import os
import WebKit

/// Selection previews a cover. Open and Play are separate actions.
@MainActor final class HomeGallery: NSView, NSTableViewDataSource, NSTableViewDelegate {
    let table = HomeTable()
    let tabs = NSSegmentedControl(labels: ["전체"], trackingMode: .selectOne, target: nil, action: nil)
    let kinds = NSSegmentedControl(labels: ["모두", "게시본", "내 초안"], trackingMode: .selectOne, target: nil, action: nil)
    let search = NSSearchField()
    let refresh = NSButton(title: "새로고침", target: nil, action: nil)
    var onRefresh: (() -> Void)?
    private var customerNames: [String] = []
    private(set) var tabFolders: [PublishFolder] = [.all]
    private var filter: PublishFolder = .all
    private var currentDraft: PublishDirectory.Draft?
    var onDraft: ((PublishDirectory.Draft) -> Void)?
    var fetchPublic: (@MainActor () async throws -> [HomePublication])?
    var selectedDraft: PublishDirectory.Draft? {
        guard case .draft(let draft)? = entry(at: table.selectedRow) else { return nil }
        return draft
    }
    let status = HomeTheme.label("", font: HomeTheme.captionFont, color: HomeTheme.textSecondary, wraps: true)
    let preview = HomeCard(label: "첫 장 미리보기")
    let artwork = HomeArtwork()
    let title = HomeTheme.label("", font: HomeTheme.headingFont)
    let detail = HomeTheme.label("", color: HomeTheme.textSecondary)
    let presentationError = HomeTheme.label("", font: HomeTheme.captionFont, color: HomeTheme.textError, wraps: true)
    let presentButton = NSButton(title: "앱에서 발표", target: nil, action: nil)
    /// The 실시간 번역 checkbox under 앱에서 발표.
    let presentOptions = NSStackView()
    private(set) var translation: TranslationControls?
    var onPresent: (() -> Void)?
    var onPlaybackChange: (() -> Void)?
    var onInvalidatePresentation: (() -> Void)?
    var loadViewer: (@MainActor (HomePublication, Bool) async throws -> PublicationViewer)?
    let openButton = NSButton(title: "열기", target: nil, action: nil)
    let manageButton = NSButton(title: "게시본 관리", target: nil, action: nil)
    var onManage: ((PublishDirectory.Deck) -> Void)?
    private var managedDeck: PublishDirectory.Deck? {
        guard let selected else { return nil }
        return serverList?.decks.first {
            $0.owned == true && $0.slug == selected.target.slug && $0.customer == selected.target.customer
        }
    }
    let closeButton = NSButton(title: "닫기", target: nil, action: nil)
    let retryButton = NSButton(title: "다시 시도", target: nil, action: nil)
    private let scroll = NSScrollView()
    private(set) var rows: [HomePublication] = []
    enum Entry: Equatable {
        case heading(HomeRow)
        case draft(PublishDirectory.Draft)
        case publication(HomePublication)
        /// The same publication again, under 즐겨찾기 or 최근 발표 at the top.
        case shortcut(HomePublication)

        var item: HomePublication? {
            switch self {
            case .publication(let item), .shortcut(let item): return item
            case .heading, .draft: return nil
            }
        }

        var isShortcut: Bool {
            if case .shortcut = self { return true }
            return false
        }

        var heading: HomeRow? {
            if case .heading(let row) = self { return row }
            return nil
        }
    }

    weak var serverList: HomeServerList?
    private(set) var entries: [Entry] = []
    // Keep only stable disclosure IDs. A preference never restores a publication, cover or link.
    var platformBase = Settings.platformBaseURL
    var disclosureDefaults = UserDefaults.standard
    private var collapsed = Set<String>()
    private var searchCollapsed = Set<HomeGroup>()
    private var disclosureKey: String? {
        guard let account = serverList?.account else { return nil }
        return "galleryCollapsed." + sha256Hex(platformBase.absoluteString + "\n" + account)
    }
    private var covers: [HomePublication.Identity: HomeCover] = [:]
    /// One running capture. A background capture fills the disk for a row that is not on screen.
    private struct Capture {
        let id: UUID
        let background: Bool
        let task: Task<Void, Never>
    }
    private var captures: [HomePublication.Identity: Capture] = [:]
    /// Covers rendered at once; at most one of them is a background capture.
    static let captureLimit = 2
    /// Background captures started by one catalog load.
    static let prefetchLimit = 60
    private struct Version: Hashable {
        let identity: HomePublication.Identity
        let updatedAt: String?
    }
    /// Rows this load already looked up on disk without a hit.
    private var missed = Set<Version>()
    /// Rows the background fill is done with in this load (stored, tried or without room), and how
    /// many it rendered.
    private var settled = Set<Version>()
    private var prefetchCount = 0
    /// The catalog of this load arrived, so its rows are the ones worth filling.
    private var prefetchReady = false
    /// True while a presentation runs or starts: background captures wait.
    var prefetchPaused: (() -> Bool)?
    private var loading: Task<Void, Never>?
    private var epoch = 0
    private(set) var selectionID = UUID()
    private var selectedIdentity: HomePublication.Identity?
    /// Which of a publication's two rows is selected, so a rebuild keeps that one.
    private var selectedShortcut = false
    private var rebuilding = false
    private(set) var refreshingSelection = false
    /// Deliver rows as they arrive, and report what the customer side learned
    /// (`Publisher.browseCatalogs`); the `.directory` event names the finished customer list.
    typealias Fetch = @MainActor (@escaping ([HomePublication]) -> Void, (Publisher.CustomerCatalogEvent) -> Void) async throws -> Bool
    var fetch: Fetch?
    var render: (@MainActor (HomePublication) async throws -> HomeCover)?
    /// Public covers on disk. Nil (no disk) unless the app installs one at launch.
    var coverCache: HomeCoverCache?
    /// The signed-in account's stored lists and customer covers; it follows the server list's
    /// account, so a reset for another account or a sign-out closes it at the same time.
    private var accountStore: HomeAccountStore? { serverList?.account == nil ? nil : serverList?.store }
    /// The disk cache a row's cover belongs to: the shared one for a public row, the account's own
    /// for a customer row.
    private func diskCache(for item: HomePublication) -> HomeCoverCache? {
        item.target.customer == nil ? coverCache : accountStore?.covers
    }
    /// The last public catalog, shown at once while the network revalidates it.
    var catalogSnapshot: HomeCatalogSnapshot?
    /// The visible public rows came from `catalogSnapshot`; the first network public batch replaces them.
    private var provisionalPublic = false
    /// Customers whose visible rows came from the account's store; that customer's network batch
    /// replaces them, and the finished load settles the rest from the store.
    private var provisionalCustomers = Set<String>()
    /// Rows whose image-less disk entry must not answer, after a retry or a reselection.
    private var forceRender = Set<HomePublication.Identity>()
    var memoryCoverCount: Int { covers.count }
    func memoryCover(for item: HomePublication) -> HomeCover? { covers[item.identity] }
    var diskCoverCount: Int { coverCache?.count ?? 0 }
    private(set) var loadMetrics = HomeLoadMetrics()
    private var loadInterval: OSSignpostIntervalState?
    private var scheduleQueued = false
    var onOpen: ((HomePublication) -> Void)?
    var busy = false {
        didSet {
            updatePlayback()
            if oldValue && !busy { scheduleSoon() }
        }
    }
    private func entry(at row: Int) -> Entry? {
        entries.indices.contains(row) ? entries[row] : nil
    }
    var selected: HomePublication? { entry(at: table.selectedRow)?.item }

    /// The publication's row in its folder, else (that folder folded) its shortcut row.
    func tableRow(for identity: HomePublication.Identity) -> Int? {
        entries.firstIndex { !$0.isShortcut && $0.item?.identity == identity }
            ?? entries.firstIndex { $0.item?.identity == identity }
    }

    private var shortcutScope: String {
        sha256Hex(platformBase.absoluteString + "\n" + (serverList?.account ?? ""))
    }
    var shortcuts: HomeShortcuts { .load(disclosureDefaults, scope: shortcutScope) }

    private func updateShortcuts(_ change: (inout HomeShortcuts) -> Void) {
        var next = shortcuts
        change(&next)
        next.save(disclosureDefaults, scope: shortcutScope)
        rebuild()
    }

    func toggleFavorite(_ item: HomePublication) {
        updateShortcuts { $0.toggleFavorite(HomeShortcuts.id(item)) }
        refreshCell(item.identity)
    }

    /// A presentation of this publication started.
    func recordPresented(_ item: HomePublication) {
        updateShortcuts { $0.presented(HomeShortcuts.id(item)) }
    }

    /// One click on a row's 발표: select that row, then present as 앱에서 발표 does.
    private func play(row: Int) {
        guard !busy, !refreshingSelection, let item = entry(at: row)?.item else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        guard selected?.identity == item.identity else { return }
        onPresent?()
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = HomeTheme.body.cgColor
        tabs.setAccessibilityLabel("발표자료 그룹")
        kinds.setAccessibilityLabel("자료 종류")
        for control in [tabs, kinds] {
            control.selectedSegment = 0
            control.target = self
            control.action = #selector(filterChanged)
            control.segmentDistribution = .fit
        }
        search.placeholderString = "제목, 경로 또는 고객 검색"
        search.setAccessibilityLabel("발표자료 검색")
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(filterChanged)
        search.setContentHuggingPriority(.defaultLow, for: .horizontal)
        refresh.target = self
        refresh.action = #selector(refreshCatalog)
        let filters = NSStackView(views: [search, kinds, refresh])
        filters.spacing = 12
        let groups = NSScrollView()
        groups.drawsBackground = false
        groups.hasHorizontalScroller = true
        groups.autohidesScrollers = true
        groups.documentView = tabs
        groups.heightAnchor.constraint(equalToConstant: 41).isActive = true
        table.rowHeight = 82
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.setContentHuggingPriority(.required, for: .vertical)
        table.style = .plain
        table.allowsEmptySelection = true
        table.headerView = nil
        table.backgroundColor = HomeTheme.body
        table.intercellSpacing = .zero
        table.setAccessibilityLabel("열람 가능한 서버 발표자료")
        let column = NSTableColumn(identifier: .init("publication"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        // A disclosure click must not select the heading and cancel an unrelated pairing.
        table.onHeadingClick = { [weak self] row in self?.disclose(row) ?? false }
        table.onActivate = { [weak self] row in
            guard let self else { return }
            if !self.disclose(row) { self.open() }
        }
        table.onDisclosure = { [weak self] row, expand in
            self?.disclose(row, expand: expand) ?? false
        }
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = table
        let stack = HomeStack()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.addFullWidth(groups, inset: 0)
        stack.addFullWidth(filters, inset: 0)
        stack.addFullWidth(status, inset: 0)
        stack.addFullWidth(preview, inset: 0)
        stack.addFullWidth(scroll, inset: 0)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 112).isActive = true
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        table.backgroundColor = HomeTheme.surface
        tabs.sizeToFit()
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        for field in [title, detail] {
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        presentButton.target = self
        presentButton.action = #selector(presentSelection)
        presentButton.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
        presentButton.imagePosition = .imageLeading
        openButton.bezelColor = HomeTheme.accent
        openButton.toolTip = "작업본을 앱에서 열기 (Return)"
        presentButton.toolTip = "선택한 서버 자료를 앱에서 발표 (⌥⌘↩)"
        presentButton.setAccessibilityHelp("선택한 자료를 처음부터 발표합니다. 단축키 Option Command Return")
        openButton.target = self
        openButton.action = #selector(open)
        closeButton.target = self
        closeButton.action = #selector(closePreview)
        retryButton.target = self
        retryButton.action = #selector(retry)
        manageButton.target = self
        manageButton.action = #selector(manage)
        let controls = NSStackView(views: [openButton, presentButton, manageButton, closeButton])
        presentationError.isHidden = true
        presentationError.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        presentOptions.isHidden = true
        let info = NSStackView(views: [title, detail, controls, presentOptions, retryButton, presentationError])
        info.orientation = .vertical
        info.alignment = .leading
        info.spacing = 8
        let body = NSStackView(views: [artwork, info])
        body.spacing = 18
        body.alignment = .centerY
        preview.add(body)
        let ideal = artwork.widthAnchor.constraint(equalTo: body.widthAnchor, multiplier: 0.37)
        ideal.priority = .init(260)
        NSLayoutConstraint.activate([
            artwork.heightAnchor.constraint(equalTo: artwork.widthAnchor, multiplier: 9.0 / 16),
            artwork.widthAnchor.constraint(lessThanOrEqualToConstant: 232),
            ideal,
            presentationError.widthAnchor.constraint(lessThanOrEqualTo: info.widthAnchor),
            title.widthAnchor.constraint(lessThanOrEqualTo: info.widthAnchor),
            detail.widthAnchor.constraint(lessThanOrEqualTo: info.widthAnchor),
        ])
        preview.isHidden = true
        reset()
    }

    required init?(coder: NSCoder) { fatalError("HomeGallery is built in code") }

    override func layout() {
        super.layout()
        scheduleSoon()
    }

    /// A disk hit updates cells and the preview at once, so a layout pass or a table asking for
    /// a cell defers the lookup to the next turn of the run loop.
    func scheduleSoon() {
        guard !scheduleQueued else { return }
        scheduleQueued = true
        DispatchQueue.main.async { [weak self] in
            self?.scheduleQueued = false
            self?.schedule()
        }
    }

    @objc private func refreshCatalog() { onRefresh?() }

    func setTranslation(_ controls: TranslationControls) {
        translation = controls
        presentOptions.addArrangedSubview(controls.row())
        presentOptions.isHidden = false
    }

    @objc func filterChanged(_ sender: NSControl? = nil) {
        searchCollapsed.removeAll()
        if sender === tabs && kinds.selectedSegment == 2 { kinds.selectedSegment = 0 }
        if tabFolders.indices.contains(tabs.selectedSegment) { filter = tabFolders[tabs.selectedSegment] }
        if kinds.selectedSegment == 2 { filter = .all; tabs.selectedSegment = 0 }
        rebuild()
    }

    func selectFolder(_ folder: PublishFolder) {
        guard let index = tabFolders.firstIndex(of: folder) else { return }
        tabs.selectedSegment = index
        kinds.selectedSegment = 0
        filterChanged()
    }

    func reset() {
        filter = .all
        tabFolders = [.all]
        tabs.segmentCount = 1
        tabs.setLabel("전체", forSegment: 0)
        tabs.selectedSegment = 0
        tabs.sizeToFit()
        kinds.selectedSegment = 0
        kinds.isHidden = true
        search.stringValue = ""
        searchCollapsed.removeAll()
        collapsed.removeAll()
        clearCatalog()
    }

    private func cancelRequests() {
        epoch += 1
        // Snapshot rows belong to the cancelled load; the next batch is never their replacement.
        provisionalPublic = false
        provisionalCustomers.removeAll()
        loading?.cancel()
        for capture in captures.values { capture.task.cancel() }
        captures.removeAll()
        prefetchReady = false
        missed.removeAll()
        settled.removeAll()
        prefetchCount = 0
    }

    private func clearCatalog() {
        cancelRequests()
        customerNames = []
        refreshingSelection = false
        selectedIdentity = nil
        currentDraft = nil
        selectionID = UUID()
        onInvalidatePresentation?()
        entries.removeAll()
        rows.removeAll()
        provisionalPublic = false
        provisionalCustomers.removeAll()
        forceRender.removeAll()
        // Account-bound covers go. A finished public cover of a known version is the same
        // for every account; the next catalog drops it if that version changed.
        covers = covers.filter { $0.value.reusable }
        table.deselectAll(nil)
        table.reloadData()
        showSelection()
        status.stringValue = "공개 발표자료를 불러오는 중…"
    }

    func reload() {
        let request: Fetch
        if serverList?.account == nil, let fetchPublic {
            request = { append, _ in append(try await fetchPublic()); return true }
        } else if let fetch {
            request = fetch
        } else {
            clearCatalog()
            return
        }
        if let disclosureKey {
            collapsed = Set(disclosureDefaults.stringArray(forKey: disclosureKey) ?? [])
        }
        // Public rows arrive before customer rows. Keep both a selected row and
        // a tab with no selection until the entire replacement catalog is ready.
        if filter != .all || selected != nil || selectedDraft != nil {
            cancelRequests()
            refreshingSelection = true
            updatePlayback()
        } else {
            clearCatalog()
        }
        startMetrics()
        status.stringValue = "목록 불러오는 중…"
        // Show the last public catalog and, signed in, the account's stored customer catalogs at
        // once. The network batches replace these rows.
        if !refreshingSelection {
            let publicRows = catalogSnapshot?.publications() ?? []
            let stored = accountStore?.customerCatalogs() ?? []
            let seeded = publicRows + stored.flatMap(\.rows)
            if !seeded.isEmpty {
                provisionalPublic = !publicRows.isEmpty
                provisionalCustomers = Set(stored.map(\.name))
                if !stored.isEmpty {
                    let customers = stored.count, count = seeded.count - publicRows.count
                    HomeMetrics.log.info("account.cache customers=\(customers) rows=\(count)")
                }
                adopt(seeded)
                rows = seeded
                rebuild()
                markFirstRows(publicRows.isEmpty ? "account" : "snapshot")
                schedule()
                status.stringValue = "목록 불러오는 중…"
            }
        }
        let current = epoch
        loading = Task { [weak self] in
            do {
                var replacement: [HomePublication] = []
                var names: [String] = []
                var keptSnapshot = false
                let complete = try await request({ [weak self] batch in
                    guard let self, self.epoch == current else { return }
                    // Both fetches deliver the public catalog first, and only when it loaded; a
                    // customer batch is never empty. An all-customer first batch means the public
                    // request failed: keep the snapshot.
                    if self.provisionalPublic {
                        self.provisionalPublic = false
                        if batch.isEmpty || batch.contains(where: { $0.target.customer == nil }) {
                            self.rows.removeAll { $0.target.customer == nil }
                            if batch.isEmpty { self.rebuild() }
                        } else {
                            keptSnapshot = true
                        }
                    }
                    guard !batch.isEmpty else { return }
                    // A customer's own batch replaces the rows the store gave for that customer.
                    let replaced = Set(batch.compactMap(\.target.customer)).intersection(self.provisionalCustomers)
                    if !replaced.isEmpty {
                        self.provisionalCustomers.subtract(replaced)
                        self.rows.removeAll { $0.target.customer.map { replaced.contains($0) } == true }
                    }
                    if self.refreshingSelection {
                        replacement.append(contentsOf: batch)
                    } else {
                        self.adopt(batch)
                        self.rows.append(contentsOf: batch)
                        self.rebuild()
                        self.markFirstRows("network")
                        self.schedule()
                    }
                }, { [weak self] event in
                    guard let self, self.epoch == current else { return }
                    if case .directory(let list) = event { names = list }
                    // Only this load, for the account that still owns the list, changes its store.
                    self.accountStore?.apply(event)
                    // What the server refused leaves the screen now, not when the load ends.
                    switch event {
                    case .refused(let name): self.dropCustomers { $0 == name }
                    case .denied: self.dropCustomers { _ in true }
                    case .loaded, .directory: break
                    }
                })
                guard let self, self.epoch == current else { return }
                keptSnapshot = keptSnapshot || self.provisionalPublic
                self.provisionalPublic = false
                self.settleStoredCustomers()
                self.finishMetrics()
                self.prefetchReady = true
                self.customerNames = names
                if self.refreshingSelection {
                    self.refreshingSelection = false
                    let previous = Dictionary(self.rows.map { ($0.identity, $0) }, uniquingKeysWith: { first, _ in first })
                    let unchanged = Set(replacement.filter { previous[$0.identity] == $0 }.map(\.identity))
                    self.covers = self.covers.filter { identity, cover in
                        unchanged.contains(identity) && !cover.retryable && !cover.gated
                    }
                    self.rows = replacement
                    self.rebuild()
                    self.showSelection()
                    self.schedule()
                }
                self.rebuild()
                if !complete {
                    self.status.stringValue = keptSnapshot ? Self.staleSnapshotStatus : "일부 목록을 불러오지 못했습니다. 새로고침하세요."
                } else { self.updateCount() }
                self.schedule()
            } catch {
                guard let self, self.epoch == current else { return }
                let stale = self.provisionalPublic && !self.rows.isEmpty
                self.provisionalPublic = false
                self.settleStoredCustomers()
                self.finishMetrics()
                // The server refused the customer lists after a token refresh: the stored ones go.
                if error as? AccountError == .server(401) { self.accountStore?.removeCustomers(reason: "unauthorized") }
                if error as? AccountError == .server(401) || error as? AccountError == .notSignedIn {
                    self.reset()
                } else if self.refreshingSelection {
                    self.clearCatalog()
                }
                // The stored public rows stay visible after a failed refresh; say so. A sign-out or
                // selection refresh above may have emptied the rows since `stale` was taken.
                self.status.stringValue = stale && !self.rows.isEmpty ? Self.staleSnapshotStatus : "목록을 불러오지 못했습니다. 새로고침하세요."
                // Covers of the rows still shown finish, and the visible-done metric is recorded.
                self.schedule()
            }
        }
    }

    static let staleSnapshotStatus = "마지막으로 받은 공개 목록입니다. 최신 목록을 불러오지 못했습니다. 새로고침하세요."

    /// Stored customers that sent no batch in this load: show what the store now holds for them.
    /// A refusal, an empty catalog or an unlisted customer has changed the store; a transient
    /// failure has not, so those rows stay until a later load.
    private func settleStoredCustomers() {
        guard !provisionalCustomers.isEmpty else { return }
        let left = provisionalCustomers
        provisionalCustomers.removeAll()
        rows.removeAll { $0.target.customer.map { left.contains($0) } == true }
        for name in left.sorted() { rows.append(contentsOf: accountStore?.customerRows(name) ?? []) }
        rebuild()
    }

    /// Remove the refused customers' rows and covers in memory. A cover still rendering for one of
    /// them is cancelled with its row (`rebuild`).
    private func dropCustomers(where refused: (String) -> Bool) {
        provisionalCustomers = provisionalCustomers.filter { !refused($0) }
        let gone = rows.filter { $0.target.customer.map(refused) == true }
        guard !gone.isEmpty else { return }
        for item in gone { covers[item.identity] = nil }
        let identities = Set(gone.map(\.identity))
        rows.removeAll { identities.contains($0.identity) }
        rebuild()
    }

    private func index(of deck: PublishDirectory.Deck) -> Int? {
        rows.firstIndex { $0.target.slug == deck.slug && $0.target.customer == deck.customer }
    }

    func rename(_ deck: PublishDirectory.Deck, to name: String) {
        // The stored row follows, so the next load does not show the old title first.
        if let customer = deck.customer { accountStore?.updateRow(deck.slug, customer: customer, title: name) }
        guard let row = index(of: deck) else { return }
        rows[row].title = name
        rebuild()
    }

    func remove(_ deck: PublishDirectory.Deck) {
        if let customer = deck.customer { accountStore?.updateRow(deck.slug, customer: customer, title: nil) }
        guard let row = index(of: deck) else { return }
        let item = rows.remove(at: row)
        covers[item.identity] = nil
        diskCache(for: item)?.remove(item)
        rebuild()
        updateCount()
    }

    private func updateCount() {
        let count = entries.filter { !$0.isShortcut }.compactMap(\.item).count
        let drafts = entries.filter { if case .draft = $0 { return true }; return false }.count
        status.stringValue = entries.isEmpty ? "조건에 맞는 자료가 없습니다." :
            (drafts > 0 ? "게시본 \(count)개 · 내 비공개 초안 \(drafts)개" : "게시본 \(count)개")
    }

    /// Only the catalog supplies publications. Older catalogs can borrow a classification
    /// from an owned public deck, never from a customer with the same slug.
    private func groupedEntries() -> [Entry] {
        var topics: [String: String] = [:]
        var owned: [String: PublishFolder] = [:]
        for topic in serverList?.topics ?? [] { topics[topic.id] = topic.name }
        for deck in serverList?.decks ?? [] where deck.customer == nil {
            owned[deck.slug] = PublishFolder(deck)
        }
        let groups = Dictionary(grouping: rows) { item -> PublishFolder in
            if let customer = item.target.customer { return .customer(customer) }
            if let id = item.folderID {
                if topics[id] == nil { topics[id] = item.folderName }
                return .topic(id)
            }
            return owned[item.target.slug] ?? .everyone
        }
        func label(_ folder: PublishFolder) -> String {
            switch folder {
            case .everyone: return PublishChoice.unfiled
            case .topic(let id): return topics[id] ?? id
            default: return folder.name
            }
        }
        let topicsInOrder = groups.keys.filter { $0.isPublic && $0 != .everyone }.sorted {
            let order = label($0).compare(label($1), options: [.caseInsensitive], locale: Locale(identifier: "ko_KR"))
            return order == .orderedSame ? $0.name < $1.name : order == .orderedAscending
        }
        let customerPaths = Set(groups.keys.compactMap { $0.customerName }).union(customerNames)
        let customers = customerPaths.sorted().map(PublishFolder.customer)
        let folders = topicsInOrder + [PublishFolder.everyone] + customers
        let choices = [PublishFolder.all] + folders
        // Do not discard a selected customer while earlier batches are still arriving.
        if !choices.contains(filter) { filter = .all }
        let names = choices.map { $0 == .all ? "전체" : label($0) }
        if choices != tabFolders || names.indices.contains(where: { tabs.label(forSegment: $0) != names[$0] }) {
            tabFolders = choices
            tabs.segmentCount = names.count
            for (index, name) in names.enumerated() {
                tabs.setLabel(name, forSegment: index)
                let width = (name as NSString).size(withAttributes: [.font: tabs.font ?? NSFont.systemFont(ofSize: 13)]).width
                tabs.setWidth(ceil(width) + 30, forSegment: index)
            }
            tabs.sizeToFit()
        }
        tabs.selectedSegment = choices.firstIndex(of: filter) ?? 0
        kinds.isHidden = serverList?.account == nil
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = groups.mapValues { items in
            items.filter { item in
                query.isEmpty || item.title.localizedCaseInsensitiveContains(query) ||
                    item.viewer.path.localizedCaseInsensitiveContains(query)
            }
        }
        var result: [Entry] = []
        let pinned = filter == .all && query.isEmpty && kinds.selectedSegment != 2
            ? shortcuts.rows(in: rows) : (favorites: [], recent: [])
        func heading(_ group: HomeGroup, _ title: String, _ count: Int, level: Int) -> Bool {
            let open = query.isEmpty ? !collapsed.contains(sha256Hex(group.id)) : !searchCollapsed.contains(group)
            let row = HomeRow.heading(group, title, count: count, level: level, open: open, epoch: epoch)
            result.append(.heading(row))
            return open
        }
        func append(_ folder: PublishFolder, level: Int) {
            guard let items = matches[folder], !items.isEmpty, heading(.folder(folder), label(folder), items.count, level: level) else { return }
            result.append(contentsOf: items.map(Entry.publication))
        }
        for (group, label, items) in [(HomeGroup.favorites, "즐겨찾기", pinned.favorites),
                                      (HomeGroup.recentShows, "최근 발표", pinned.recent)] {
            if !items.isEmpty, heading(group, label, items.count, level: 0) {
                result.append(contentsOf: items.map(Entry.shortcut))
            }
        }
        if kinds.selectedSegment != 2 {
            if filter == .all {
                let count = folders.filter(\.isPublic).reduce(0) { $0 + (matches[$1]?.count ?? 0) }
                if count > 0, heading(.everyone, HomeAudience.everyone.title, count, level: 0) {
                    for folder in folders where folder.isPublic { append(folder, level: 1) }
                }
                for folder in customers { append(folder, level: 0) }
            } else {
                result.append(contentsOf: (matches[filter] ?? []).map(Entry.publication))
            }
        }
        if filter == .all, kinds.selectedSegment != 1, let serverList, serverList.account != nil {
            for draft in serverList.drafts where query.isEmpty || draft.title.localizedCaseInsensitiveContains(query)
                || draft.slug.localizedCaseInsensitiveContains(query) {
                result.append(.draft(draft))
            }
        }
        return result
    }

    /// AppKit may send synchronous selection changes during reload. Restore identity before
    /// updating the preview or dispatching another capture.
    func rebuild() {
        let next = groupedEntries()
        guard next != entries else { updatePlayback(); return }
        let group = entry(at: table.selectedRow)?.heading?.group
        rebuilding = true
        entries = next
        updateCount()
        // A background capture belongs to the catalog, so a folded row keeps it.
        for (identity, capture) in captures where tableRow(for: identity) == nil {
            if capture.background && rows.contains(where: { $0.identity == identity }) { continue }
            cancelCapture(identity)
        }
        table.reloadData()
        let draftRow = currentDraft.flatMap { entries.firstIndex(of: .draft($0)) }
        let shortcutRow = selectedShortcut
            ? entries.firstIndex { $0.isShortcut && $0.item?.identity == selectedIdentity } : nil
        let previousRow = draftRow ?? shortcutRow ?? selectedIdentity.flatMap { tableRow(for: $0) } ?? group.flatMap { group in
            entries.firstIndex { $0.heading?.group == group }
        }
        if let row = previousRow {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
        rebuilding = false
        if selectedIdentity != selected?.identity || currentDraft != selectedDraft { selectionChanged() }
        else {
            showSelection()
            schedule()
        }
    }

    private func disclose(_ row: Int, expand: Bool? = nil) -> Bool {
        guard let heading = entry(at: row)?.heading, let group = heading.group else { return false }
        if expand == heading.expanded { return true }
        if search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let id = sha256Hex(group.id)
            if heading.expanded { collapsed.insert(id) } else { collapsed.remove(id) }
            if let disclosureKey { disclosureDefaults.set(collapsed.sorted(), forKey: disclosureKey) }
        } else if heading.expanded {
            searchCollapsed.insert(group)
        } else {
            searchCollapsed.remove(group)
        }
        rebuild()
        return true
    }

    private func refreshCell(_ identity: HomePublication.Identity) {
        for (row, entry) in entries.enumerated() {
            guard let item = entry.item, item.identity == identity,
                  let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? HomeCoverCell else { continue }
            configure(cell, item)
        }
    }

    private func configure(_ cell: HomeCoverCell, _ item: HomePublication) {
        cell.configure(item, cover: covers[item.identity],
                       favorite: shortcuts.favorites.contains(HomeShortcuts.id(item)))
        cell.onPlay = { [weak self, weak cell] in
            guard let self, let cell else { return }
            self.play(row: self.table.row(for: cell))
        }
        cell.onFavorite = { [weak self] in self?.toggleFavorite(item) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HomeRowView() }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch entry(at: row) {
        case .heading?: return 34
        case .draft?: return 54
        default: return tableView.rowHeight
        }
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let entry = entry(at: row) else { return nil }
        switch entry {
        case .draft(let draft):
            let cell = tableView.makeView(withIdentifier: .init("homeRow"), owner: self) as? HomeRowCell ?? HomeRowCell()
            cell.show(HomeRow(id: "draft:" + draft.slug, title: draft.title,
                              detail: "/\(draft.slug) · \(draft.updatedAt.prefix(10)) · 버전 \(draft.revision)", badge: "비공개 초안"))
            cell.setAccessibilityCustomActions([])
            return cell
        case .heading(let heading):
            let cell = tableView.makeView(withIdentifier: .init("homeRow"), owner: self) as? HomeRowCell ?? HomeRowCell()
            cell.show(heading)
            cell.setAccessibilityElement(true)
            let action = heading.expanded ? "접기" : "펼치기"
            cell.setAccessibilityCustomActions([NSAccessibilityCustomAction(name: action) { [weak self] in
                guard let self, let index = self.entries.firstIndex(of: entry) else { return false }
                return self.disclose(index)
            }])
            return cell
        case .publication(let item), .shortcut(let item):
            let cell = tableView.makeView(withIdentifier: HomeCoverCell.id, owner: self) as? HomeCoverCell ?? HomeCoverCell()
            configure(cell, item)
            scheduleSoon()
            return cell
        }
    }

    /// Cover the selection and the visible rows, then fill the disk for the rest of the catalog.
    /// Every disk hit resolves first, also while captures run, so a slow page never holds back a
    /// cover that is already stored. At most `captureLimit` rows without one render at once.
    /// Memory keeps a bounded set; a cover of a known version also goes to its disk cache.
    /// The epoch also rejects a late WebKit reply after returning to the same user.
    private func schedule() {
        guard !refreshingSelection, !rebuilding, !rows.isEmpty else { return }
        let candidates = self.candidates
        if loadMetrics.shown == nil, !candidates.isEmpty { loadMetrics.shown = ProcessInfo.processInfo.systemUptime }
        for item in candidates where covers[item.identity] == nil && captures[item.identity] == nil {
            let version = Version(identity: item.identity, updatedAt: item.updatedAt)
            guard !missed.contains(version) else { continue }
            let disk = diskCache(for: item)
            if let cached = disk?.cover(for: item, negatives: !forceRender.contains(item.identity)) {
                keep(cached, for: item, source: .disk)
                continue
            }
            missed.insert(version)
            let kind = item.target.customer == nil ? "public" : "customer", reason = disk?.lastMiss?.rawValue ?? "no-cache"
            HomeMetrics.log.info("cover source=disk kind=\(kind, privacy: .public) outcome=miss reason=\(reason, privacy: .public)")
        }
        let missing = candidates.filter { covers[$0.identity] == nil }
        // Rows on screen come first: a background capture gives up its slot when they need both.
        let waiting = Set(missing.map(\.identity)).subtracting(captures.keys)
        if waiting.count > Self.captureLimit - captures.count,
           !missing.contains(where: { captures[$0.identity]?.background == true }) { stopPrefetch() }
        for item in missing where captures[item.identity] == nil {
            guard captures.count < Self.captureLimit else { return }
            capture(item, background: false)
        }
        guard missing.isEmpty else { return }
        if let shown = loadMetrics.shown, loadMetrics.visibleReady == nil, !candidates.isEmpty {
            let elapsed = HomeMetrics.milliseconds(since: shown), count = Set(candidates.map(\.identity)).count
            loadMetrics.visibleReady = elapsed
            HomeMetrics.log.info("covers.visibleReady visible=\(count) ms=\(elapsed)")
        }
        markVisibleDone(candidates)
        prefetch()
    }

    /// The selected row, then the visible ones.
    private var candidates: [HomePublication] {
        let visible = table.rows(in: table.visibleRect)
        return ([table.selectedRow] + Array(visible.location..<NSMaxRange(visible))).compactMap { entry(at: $0)?.item }
    }

    /// With every visible cover ready, store the covers of the other rows, folded ones included, one
    /// at a time, so scrolling and the next launch read them from disk. Only a row whose cover can
    /// be stored qualifies, once per load, and a nearly full cache is left alone: filling it would
    /// only push out stored covers. It also runs while another section of the home shows, where this
    /// gallery is hidden and has no visible row.
    private func prefetch() {
        guard prefetchReady, prefetchCount < Self.prefetchLimit, captures.count < Self.captureLimit,
              !captures.values.contains(where: { $0.background }), !busy, prefetchPaused?() != true,
              superview?.isHiddenOrHasHiddenAncestor != true else { return }
        var room: [ObjectIdentifier: Bool] = [:]
        for item in rows where covers[item.identity] == nil && captures[item.identity] == nil {
            guard let disk = diskCache(for: item), disk.key(for: item) != nil,
                  settled.insert(Version(identity: item.identity, updatedAt: item.updatedAt)).inserted,
                  !disk.contains(item) else { continue }
            // Reads the folder, so once per cache and pass.
            let free = room[ObjectIdentifier(disk)] ?? disk.hasRoom
            room[ObjectIdentifier(disk)] = free
            guard free else { continue }
            prefetchCount += 1
            capture(item, background: true)
            return
        }
    }

    /// Stop a running background capture; its row is filled later.
    func stopPrefetch() {
        for (identity, capture) in captures where capture.background {
            cancelCapture(identity)
            settled = settled.filter { $0.identity != identity }
            prefetchCount -= 1
        }
    }

    private func cancelCapture(_ identity: HomePublication.Identity) {
        captures.removeValue(forKey: identity)?.task.cancel()
    }

    /// Render one row's cover in its own slot. A cancelled capture frees the slot at once.
    private func capture(_ item: HomePublication, background: Bool) {
        let request = UUID()
        let current = epoch
        let capture = render
        let loadViewer = self.loadViewer
        let kind = item.target.customer == nil ? "public" : "customer"
        let interval = HomeMetrics.signposter.beginInterval("cover", id: HomeMetrics.signposter.makeSignpostID(), "kind=\(kind)")
        let started = ProcessInfo.processInfo.systemUptime
        let task = Task { [weak self] in
            let cover: HomeCover
            do {
                if let capture { cover = try await capture(item) }
                else if item.target.customer != nil {
                    guard let loadViewer else { throw AccountError.notSignedIn }
                    let viewer = try await loadViewer(item, true)
                    defer { withExtendedLifetime(viewer) {} }
                    cover = try await HomeCoverRenderer.capture(viewer.item)
                } else {
                    cover = try await HomeCoverRenderer.capture(item)
                }
            } catch Publisher.TransferError.coverLimit {
                cover = HomeCover(image: nil, author: nil)
            } catch AccountError.server(let status) where status == 403 || status == 404 {
                cover = HomeCover(image: nil, author: nil, gated: true)
            } catch {
                cover = HomeCover(image: nil, author: nil, retryable: true)
            }
            let outcome = cover.image != nil ? "image" : (cover.gated ? "gated" : (cover.retryable ? "retryable" : "none"))
            HomeMetrics.signposter.endInterval("cover", interval, "outcome=\(outcome)")
            // The epoch binds this job to its account/grants. A replacement job for the
            // same viewer or the same row must also win over a late, cancelled capture.
            guard let self, self.epoch == current, self.captures[item.identity]?.id == request, !Task.isCancelled else { return }
            let elapsed = HomeMetrics.milliseconds(since: started), slug = item.target.slug
            HomeMetrics.log.info("cover source=render kind=\(kind, privacy: .public) outcome=\(outcome, privacy: .public) background=\(background) ms=\(elapsed) slug=\(slug, privacy: .private)")
            self.captures[item.identity] = nil
            self.forceRender.remove(item.identity)
            // The network may have replaced or removed a stored row while its cover rendered. A
            // capture of another version answers for no row now; the row's own version renders next.
            guard self.rows.contains(where: { $0.identity == item.identity && $0.updatedAt == item.updatedAt }) else {
                self.schedule()
                return
            }
            // Only the catalog's own row decides persistence, never the capture path: a public row
            // goes to the shared cache, a customer row to the signed-in account's own, where a
            // denial removes the entry rather than storing it.
            if item.target.customer == nil { self.coverCache?.store(cover, for: item) }
            else { self.accountStore?.storeCover(cover, for: item) }
            self.missed.remove(Version(identity: item.identity, updatedAt: item.updatedAt))
            // A filled row off screen stays on disk only; memory is for rows the user looks at.
            if !background || self.candidates.contains(where: { $0.identity == item.identity }) {
                self.keep(cover, for: item, source: .render)
            }
            self.schedule()
        }
        captures[item.identity] = Capture(id: request, background: background, task: task)
    }

    /// Hold a cover in memory, stamped with the version it shows, and repaint its row.
    private func keep(_ found: HomeCover, for item: HomePublication, source: HomeLoadMetrics.Source) {
        var cover = found
        cover.version = item.updatedAt
        cover.shared = item.target.customer == nil
        covers[item.identity] = cover
        if loadMetrics.started != nil {
            loadMetrics.covers[source, default: 0] += 1
            loadMetrics.found.insert(item.identity)
        }
        if source == .disk {
            let outcome = cover.image == nil ? "none" : "image", kind = item.target.customer == nil ? "public" : "customer"
            HomeMetrics.log.debug("cover source=disk kind=\(kind, privacy: .public) outcome=\(outcome, privacy: .public)")
        }
        if covers.count > 40 {
            let visible = table.rows(in: table.visibleRect)
            let onScreen = Set((visible.location..<NSMaxRange(visible)).compactMap { entry(at: $0)?.item?.identity })
            if let old = covers.keys.first(where: { $0 != selectedIdentity && $0 != item.identity && !onScreen.contains($0) }) {
                covers[old] = nil
            }
        }
        refreshCell(item.identity)
        if selectedIdentity == item.identity { showSelection() }
    }

    /// A catalog row replaces any memory cover made for another version of the same address.
    private func adopt(_ batch: [HomePublication]) {
        for item in batch {
            if let cover = covers[item.identity], cover.version != item.updatedAt { covers[item.identity] = nil }
        }
    }

    private func startMetrics() {
        if let loadInterval { HomeMetrics.signposter.endInterval("gallery.load", loadInterval, "superseded") }
        loadMetrics = HomeLoadMetrics()
        loadMetrics.started = ProcessInfo.processInfo.systemUptime
        loadInterval = HomeMetrics.signposter.beginInterval("gallery.load", id: HomeMetrics.signposter.makeSignpostID())
    }

    private func markFirstRows(_ source: String) {
        guard let started = loadMetrics.started, loadMetrics.firstRows == nil, !rows.isEmpty else { return }
        let elapsed = HomeMetrics.milliseconds(since: started)
        loadMetrics.firstRows = elapsed
        loadMetrics.firstRowsSource = source
        let count = rows.count
        HomeMetrics.signposter.emitEvent("gallery.firstRows", "source=\(source) ms=\(elapsed)")
        HomeMetrics.log.info("gallery.firstRows source=\(source, privacy: .public) rows=\(count) ms=\(elapsed)")
    }

    private func finishMetrics() {
        guard let started = loadMetrics.started, loadMetrics.complete == nil else { return }
        let elapsed = HomeMetrics.milliseconds(since: started)
        loadMetrics.complete = elapsed
        let count = rows.count
        if let loadInterval { HomeMetrics.signposter.endInterval("gallery.load", loadInterval, "rows=\(count)") }
        loadInterval = nil
        HomeMetrics.log.info("gallery.complete rows=\(count) ms=\(elapsed)")
    }

    /// The catalog request has finished and every visible row (and the selection) has a cover,
    /// for the first time in this load.
    private func markVisibleDone(_ candidates: [HomePublication]) {
        guard let started = loadMetrics.started, loadMetrics.firstRows != nil, loadMetrics.complete != nil,
              loadMetrics.visibleDone == nil, !candidates.isEmpty else { return }
        let elapsed = HomeMetrics.milliseconds(since: started)
        let shown = Set(candidates.map(\.identity))
        loadMetrics.visibleDone = elapsed
        loadMetrics.visibleCount = shown.count
        loadMetrics.covers[.memory] = shown.subtracting(loadMetrics.found).count
        let counts = loadMetrics.covers
        let visibleCount = shown.count, memory = counts[.memory] ?? 0, disk = counts[.disk] ?? 0, rendered = counts[.render] ?? 0
        HomeMetrics.signposter.emitEvent("covers.visibleDone", "ms=\(elapsed)")
        HomeMetrics.log.info("covers.visibleDone visible=\(visibleCount) memory=\(memory) disk=\(disk) render=\(rendered) ms=\(elapsed)")
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if rebuilding { return }
        selectedShortcut = entry(at: table.selectedRow)?.isShortcut == true
        selectionChanged()
    }

    private func selectionChanged() {
        if selectedIdentity != selected?.identity || currentDraft != selectedDraft {
            selectedIdentity = selected?.identity
            currentDraft = selectedDraft
            selectionID = UUID()
            onInvalidatePresentation?()
        }
        presentationError.isHidden = true
        if let identity = selectedIdentity, let cover = covers[identity], cover.retryable || cover.gated {
            covers[identity] = nil
            forceRender.insert(identity)
            if let selected { diskCache(for: selected)?.remove(selected) }
            refreshCell(identity)
        }
        showSelection()
        schedule()
        if selected != nil {
            preview.window?.contentView?.layoutSubtreeIfNeeded()
            preview.scrollToVisible(preview.bounds)
        }
    }

    private func updatePlayback() {
        presentButton.isEnabled = !busy && !refreshingSelection && selected != nil
        openButton.isEnabled = presentButton.isEnabled ||
            (!busy && !refreshingSelection && serverList?.readingWorkspace == false && selectedDraft != nil)
        presentButton.isHidden = selectedDraft != nil
        presentOptions.isHidden = presentButton.isHidden || translation == nil
        manageButton.isHidden = managedDeck == nil
        manageButton.isEnabled = !busy && !refreshingSelection
        openButton.title = selectedDraft != nil ? "초안 가져오기" : (serverList?.account == nil ? "로그인 후 열기…" : "열기")
        refresh.isEnabled = !busy && !refreshingSelection && serverList?.refreshing != true
        retryButton.isEnabled = presentButton.isEnabled
        onPlaybackChange?()
    }

    private func showSelection() {
        updatePlayback()
        let cover = selectedIdentity.flatMap { covers[$0] }
        artwork.set(cover)
        artwork.isHidden = selectedDraft != nil
        title.stringValue = selected?.title ?? selectedDraft?.title ?? ""
        title.toolTip = title.stringValue
        var fields: [String] = []
        if let item = selected {
            fields = [item.audience, "/" + item.target.slug]
            if let author = cover?.author { fields.append("만든 사람 " + author) }
        }
        if let draft = selectedDraft {
            fields = ["내 비공개 초안", "/" + draft.slug, "발표자 노트는 첫 장의 로컬 노트로 가져옵니다."]
        }
        detail.stringValue = fields.joined(separator: "  ·  ")
        detail.toolTip = detail.stringValue
        let locked = cover?.gated == true && selected?.target.customer != nil
        retryButton.isHidden = !locked && cover?.retryable != true
        let visible = selected != nil || selectedDraft != nil
        if preview.isHidden == visible {
            preview.isHidden = !visible
        }
    }


    /// A fresh denial invalidates both a cached image and any older capture still in flight.
    func denyAccess(to item: HomePublication) {
        guard selected == item else { return }
        cancelCapture(item.identity)
        covers[item.identity] = HomeCover(image: nil, author: nil, gated: true)
        diskCache(for: item)?.remove(item)
        refreshCell(item.identity)
        showSelection()
        schedule()
    }

    @objc private func retry() {
        guard !busy, let item = selected else { return }
        covers[item.identity] = nil
        forceRender.insert(item.identity)
        diskCache(for: item)?.remove(item)
        refreshCell(item.identity)
        showSelection()
        schedule()
    }

    @objc private func manage() {
        if !busy, !refreshingSelection, let managedDeck { onManage?(managedDeck) }
    }

    @objc private func presentSelection() { onPresent?() }

    @objc private func closePreview() {
        table.deselectAll(nil)
        window?.makeFirstResponder(table)
    }

    @objc private func open() {
        guard !busy, !refreshingSelection, !isHidden else { return }
        if let selectedDraft, serverList?.readingWorkspace == false { onDraft?(selectedDraft) }
        else if let selected { onOpen?(selected) }
    }
}

final class HomeArtwork: NSView {
    let image = NSImageView()
    let message = HomeTheme.label("", font: HomeTheme.captionFont, color: HomeTheme.textSecondary)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = HomeTheme.muted.cgColor
        layer?.cornerRadius = HomeTheme.radiusElement
        layer?.masksToBounds = true
        image.imageScaling = .scaleProportionallyUpOrDown
        image.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        image.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        for child in [image, message] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: leadingAnchor), image.trailingAnchor.constraint(equalTo: trailingAnchor),
            image.topAnchor.constraint(equalTo: topAnchor), image.bottomAnchor.constraint(equalTo: bottomAnchor),
            message.centerXAnchor.constraint(equalTo: centerXAnchor), message.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("HomeArtwork is built in code") }

    // The artwork is decoration. Selection and tooltips belong to its enclosing table cell.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func set(_ cover: HomeCover?) {
        image.image = cover?.image
        message.isHidden = cover?.image != nil
        if cover?.gated == true { message.stringValue = "접근 권한을 확인하세요" }
        else if cover?.retryable == true { message.stringValue = "표지 로드 실패" }
        else { message.stringValue = cover == nil ? "표지 불러오는 중…" : "표지 없음" }
    }
}

final class HomeCoverCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("home-cover")
    let artwork = HomeArtwork()
    let title = HomeTheme.label("", font: .systemFont(ofSize: 13, weight: .medium))
    let audience = HomeTheme.label("", font: HomeTheme.captionFont, color: HomeTheme.textSecondary)
    let playButton = NSButton(title: "발표", target: nil, action: nil)
    let favoriteButton = NSButton(title: "", target: nil, action: nil)
    var onPlay: (() -> Void)?
    var onFavorite: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id
        playButton.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
        playButton.imagePosition = .imageLeading
        playButton.bezelStyle = .rounded
        playButton.target = self
        playButton.action = #selector(play)
        favoriteButton.isBordered = false
        favoriteButton.imagePosition = .imageOnly
        favoriteButton.target = self
        favoriteButton.action = #selector(favorite)
        let buttons = NSStackView(views: [favoriteButton, playButton])
        buttons.spacing = 10
        buttons.translatesAutoresizingMaskIntoConstraints = false
        addSubview(buttons)
        NSLayoutConstraint.activate([
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            buttons.centerYAnchor.constraint(equalTo: centerYAnchor),
            favoriteButton.widthAnchor.constraint(equalToConstant: 24),
        ])
        for child in [artwork, title, audience] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            child.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addSubview(child)
            if child !== artwork {
                child.leadingAnchor.constraint(equalTo: artwork.trailingAnchor, constant: 18).isActive = true
                child.trailingAnchor.constraint(equalTo: buttons.leadingAnchor, constant: -12).isActive = true
            }
        }
        NSLayoutConstraint.activate([
            artwork.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            artwork.widthAnchor.constraint(equalToConstant: 112),
            artwork.heightAnchor.constraint(equalToConstant: 63),
            artwork.centerYAnchor.constraint(equalTo: centerYAnchor),
            title.bottomAnchor.constraint(equalTo: centerYAnchor, constant: -2),
            audience.topAnchor.constraint(equalTo: centerYAnchor, constant: 3),
        ])
        setAccessibilityElement(true)
    }
    required init?(coder: NSCoder) { fatalError("HomeCoverCell is built in code") }

    @objc private func play() { onPlay?() }
    @objc private func favorite() { onFavorite?() }

    func configure(_ item: HomePublication, cover: HomeCover?, favorite: Bool) {
        let star = favorite ? "즐겨찾기 해제" : "즐겨찾기에 추가"
        favoriteButton.image = NSImage(systemSymbolName: favorite ? "star.fill" : "star", accessibilityDescription: star)
        favoriteButton.toolTip = star
        favoriteButton.setAccessibilityLabel(item.title + " " + star)
        playButton.toolTip = item.title + " 처음부터 발표"
        playButton.setAccessibilityLabel(item.title + " 발표")
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "앱에서 발표") { [weak self] in self?.onPlay?(); return true },
            NSAccessibilityCustomAction(name: star) { [weak self] in self?.onFavorite?(); return true },
        ])
        title.stringValue = item.title
        audience.stringValue = "게시본 · " + item.audience + " · /" + item.target.slug
        audience.textColor = item.target.customer == nil ? HomeTheme.textSecondary : HomeTheme.selectionText
        artwork.set(cover)
        toolTip = item.title + "\n" + item.audience + " · /" + item.target.slug
        setAccessibilityLabel(item.title + ", " + item.audience + ", Option Command Return 키로 앱에서 발표, Return 키로 앱에서 열기")
    }
}
