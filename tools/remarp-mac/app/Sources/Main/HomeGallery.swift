import AppKit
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

        var item: HomePublication? {
            if case .publication(let item) = self { return item }
            return nil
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
    private var renderingIdentity: HomePublication.Identity?
    private var loading: Task<Void, Never>?
    private var rendering: Task<Void, Never>?
    private var epoch = 0
    private(set) var selectionID = UUID()
    private var selectedIdentity: HomePublication.Identity?
    private var renderID: UUID?
    private var rebuilding = false
    private(set) var refreshingSelection = false
    typealias Fetch = @MainActor (@escaping ([HomePublication]) -> Void, ([String]) -> Void) async throws -> Bool
    var fetch: Fetch?
    var render: (@MainActor (HomePublication) async throws -> HomeCover)?
    var cachedCount: Int { covers.count }
    var onOpen: ((HomePublication) -> Void)?
    var busy = false {
        didSet {
            updatePlayback()
        }
    }
    private func entry(at row: Int) -> Entry? {
        entries.indices.contains(row) ? entries[row] : nil
    }
    var selected: HomePublication? { entry(at: table.selectedRow)?.item }

    func tableRow(for identity: HomePublication.Identity) -> Int? {
        entries.firstIndex { $0.item?.identity == identity }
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
        let info = NSStackView(views: [title, detail, controls, retryButton, presentationError])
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
        schedule()
    }

    @objc private func refreshCatalog() { onRefresh?() }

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
        loading?.cancel()
        rendering?.cancel()
        renderID = nil
        renderingIdentity = nil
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
        covers.removeAll()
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
        status.stringValue = "목록 불러오는 중…"
        let current = epoch
        loading = Task { [weak self] in
            do {
                var replacement: [HomePublication] = []
                var names: [String] = []
                let complete = try await request({ [weak self] batch in
                    guard let self, self.epoch == current, !batch.isEmpty else { return }
                    if self.refreshingSelection {
                        replacement.append(contentsOf: batch)
                    } else {
                        self.rows.append(contentsOf: batch)
                        self.rebuild()
                    }
                }, { names = $0 })
                guard let self, self.epoch == current else { return }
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
                if !complete { self.status.stringValue = "일부 목록을 불러오지 못했습니다. 새로고침하세요." }
                else { self.updateCount() }
            } catch {
                guard let self, self.epoch == current else { return }
                if error as? AccountError == .server(401) || error as? AccountError == .notSignedIn {
                    self.reset()
                } else if self.refreshingSelection {
                    self.clearCatalog()
                }
                self.status.stringValue = "목록을 불러오지 못했습니다. 새로고침하세요."
            }
        }
    }

    private func index(of deck: PublishDirectory.Deck) -> Int? {
        rows.firstIndex { $0.target.slug == deck.slug && $0.target.customer == deck.customer }
    }

    func rename(_ deck: PublishDirectory.Deck, to name: String) {
        guard let row = index(of: deck) else { return }
        rows[row].title = name
        rebuild()
    }

    func remove(_ deck: PublishDirectory.Deck) {
        guard let row = index(of: deck) else { return }
        covers[rows.remove(at: row).identity] = nil
        rebuild()
        updateCount()
    }

    private func updateCount() {
        let count = entries.compactMap(\.item).count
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
        if let renderingIdentity, tableRow(for: renderingIdentity) == nil {
            rendering?.cancel()
            renderID = nil
            self.renderingIdentity = nil
        }
        table.reloadData()
        let draftRow = currentDraft.flatMap { entries.firstIndex(of: .draft($0)) }
        let previousRow = draftRow ?? selectedIdentity.flatMap { tableRow(for: $0) } ?? group.flatMap { group in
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
        guard let row = tableRow(for: identity), let item = entries[row].item else { return }
        let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? HomeCoverCell
        cell?.configure(item, cover: covers[identity])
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
        case .publication(let item):
            let cell = tableView.makeView(withIdentifier: HomeCoverCell.id, owner: self) as? HomeCoverCell ?? HomeCoverCell()
            cell.configure(item, cover: covers[item.identity])
            schedule()
            return cell
        }
    }

    /// Render one visible row at a time, giving the selection priority. Keep a bounded set in
    /// memory only. The epoch also rejects a late WebKit reply after returning to the same user.
    private func schedule() {
        guard !refreshingSelection, !rebuilding, renderID == nil, !entries.isEmpty else { return }
        let visible = table.rows(in: table.visibleRect)
        let indices = [table.selectedRow] + Array(visible.location..<NSMaxRange(visible))
        let candidates = indices.compactMap { entry(at: $0)?.item }
        guard let item = candidates.first(where: { covers[$0.identity] == nil }) else { return }
        let request = UUID()
        renderID = request
        let current = epoch
        renderingIdentity = item.identity
        let capture = render
        let loadViewer = self.loadViewer
        rendering = Task { [weak self] in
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
            // The epoch binds this job to its account/grants. A replacement job for the
            // same viewer or the same row must also win over a late, cancelled capture.
            guard let self, self.epoch == current, self.renderID == request, !Task.isCancelled else { return }
            self.renderingIdentity = nil
            self.covers[item.identity] = cover
            if self.covers.count > 40 {
                let visible = self.table.rows(in: self.table.visibleRect)
                let keep = Set((visible.location..<NSMaxRange(visible)).compactMap { self.entry(at: $0)?.item?.identity })
                if let old = self.covers.keys.first(where: { $0 != self.selectedIdentity && !keep.contains($0) }) {
                    self.covers[old] = nil
                }
            }
            self.refreshCell(item.identity)
            if self.selectedIdentity == item.identity { self.showSelection() }
            self.renderID = nil
            self.schedule()
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !rebuilding { selectionChanged() }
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
        rendering?.cancel()
        renderID = nil
        renderingIdentity = nil
        covers[item.identity] = HomeCover(image: nil, author: nil, gated: true)
        refreshCell(item.identity)
        showSelection()
        schedule()
    }

    @objc private func retry() {
        guard !busy, let item = selected else { return }
        covers[item.identity] = nil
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

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id
        for child in [artwork, title, audience] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            child.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addSubview(child)
            if child !== artwork {
                child.leadingAnchor.constraint(equalTo: artwork.trailingAnchor, constant: 18).isActive = true
                child.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14).isActive = true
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

    func configure(_ item: HomePublication, cover: HomeCover?) {
        title.stringValue = item.title
        audience.stringValue = "게시본 · " + item.audience + " · /" + item.target.slug
        audience.textColor = item.target.customer == nil ? HomeTheme.textSecondary : HomeTheme.selectionText
        artwork.set(cover)
        toolTip = item.title + "\n" + item.audience + " · /" + item.target.slug
        setAccessibilityLabel(item.title + ", " + item.audience + ", Option Command Return 키로 앱에서 발표, Return 키로 앱에서 열기")
    }
}
