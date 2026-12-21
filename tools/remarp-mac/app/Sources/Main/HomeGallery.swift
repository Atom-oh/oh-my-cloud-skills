import AppKit
import WebKit

/// Selection previews a cover. Open and Play are separate actions.
@MainActor final class HomeGallery: NSView, NSTableViewDataSource, NSTableViewDelegate {
    let table = HomeTable()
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
    let closeButton = NSButton(title: "닫기", target: nil, action: nil)
    let recentsButton = NSButton(title: "최근 항목", target: nil, action: nil)
    let libraryButton = NSButton(title: "내 서버 발표자료", target: nil, action: nil)
    let retryButton = NSButton(title: "다시 시도", target: nil, action: nil)
    var onPreview: ((Bool) -> Void)?
    var onRecents: (() -> Void)?
    var onLibrary: (() -> Void)?
    private let scroll = NSScrollView()
    private(set) var rows: [HomePublication] = []
    enum Entry: Equatable {
        case heading(HomeRow)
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
    var disclosureDefaults = UserDefaults.standard
    private var collapsed = Set<String>()
    private var disclosureKey: String? {
        guard let account = serverList?.account else { return nil }
        return "galleryCollapsed." + sha256Hex(Settings.platformBaseURL.absoluteString + "\n" + account)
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
    var fetch: (@MainActor (@escaping ([HomePublication]) -> Void) async throws -> Bool)?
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
        let heading = HomeTheme.label("서버 발표자료", font: HomeTheme.headingFont)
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
        stack.addFullWidth(heading, inset: 28)
        stack.addFullWidth(status, inset: 28)
        stack.addFullWidth(scroll, inset: 0)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 16),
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
        recentsButton.target = self
        recentsButton.action = #selector(recents)
        libraryButton.target = self
        libraryButton.action = #selector(library)
        retryButton.target = self
        retryButton.action = #selector(retry)
        let controls = NSStackView(views: [openButton, presentButton, closeButton])
        let shortcuts = NSStackView(views: [recentsButton, libraryButton])
        for button in [recentsButton, libraryButton] {
            button.bezelStyle = .inline
            button.contentTintColor = HomeTheme.accent
        }
        presentationError.isHidden = true
        presentationError.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let info = NSStackView(views: [title, detail, controls, retryButton, presentationError, shortcuts])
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
            artwork.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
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
        let height = max(100, ((table.bounds.width - 28) * 9 / 16).rounded() + 56)
        if abs(table.rowHeight - height) > 1 {
            table.rowHeight = height
            table.noteHeightOfRows(withIndexesChanged: IndexSet(entries.indices))
        }
        schedule()
    }

    func reset() {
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
        refreshingSelection = false
        selectedIdentity = nil
        selectionID = UUID()
        onInvalidatePresentation?()
        entries.removeAll()
        rows.removeAll()
        covers.removeAll()
        table.deselectAll(nil)
        table.reloadData()
        showSelection()
        status.stringValue = "로그인하면 열람 가능한 자료가 표시됩니다."
    }

    func reload() {
        guard let fetch else { clearCatalog(); return }
        if let disclosureKey {
            collapsed = Set(disclosureDefaults.stringArray(forKey: disclosureKey) ?? [])
        }
        // A customer can arrive several batches after the public catalog. Keep the selected
        // row until the replacement is complete, but never launch from the old listing.
        if selected != nil {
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
                let complete = try await fetch { [weak self] batch in
                    guard let self, self.epoch == current, !batch.isEmpty else { return }
                    if self.refreshingSelection {
                        replacement.append(contentsOf: batch)
                    } else {
                        self.rows.append(contentsOf: batch)
                        self.rebuild()
                    }
                }
                guard let self, self.epoch == current else { return }
                if self.refreshingSelection {
                    self.refreshingSelection = false
                    self.rows = replacement
                    self.covers.removeAll()
                    self.rebuild()
                    self.showSelection()
                    self.schedule()
                }
                if !complete { self.status.stringValue = "일부 목록을 불러오지 못했습니다. 새로고침하세요." }
                else { self.status.stringValue = self.rows.isEmpty ? "열람 가능한 자료가 없습니다." : "\(self.rows.count)개 · 선택하면 미리보기" }
            } catch {
                guard let self, self.epoch == current else { return }
                if error as? AccountError == .server(401) || error as? AccountError == .notSignedIn {
                    self.reset()
                    return
                }
                if self.refreshingSelection { self.clearCatalog() }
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
        status.stringValue = rows.isEmpty ? "열람 가능한 자료가 없습니다." : "\(rows.count)개 · 선택하면 미리보기"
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
        let folders = groups.keys.sorted {
            let order = label($0).localizedStandardCompare(label($1))
            return order == .orderedSame ? $0.name < $1.name : order == .orderedAscending
        }
        var result: [Entry] = []
        func heading(_ group: HomeGroup, _ title: String, _ count: Int, level: Int) -> Bool {
            let open = !collapsed.contains(sha256Hex(group.id))
            let row = HomeRow.heading(group, title, count: count, level: level, open: open, epoch: epoch)
            result.append(.heading(row))
            return open
        }
        func append(_ folder: PublishFolder, level: Int) {
            guard let items = groups[folder], heading(.folder(folder), label(folder), items.count, level: level) else { return }
            result.append(contentsOf: items.map(Entry.publication))
        }
        let count = rows.filter { $0.target.customer == nil }.count
        if count > 0, heading(.everyone, HomeAudience.everyone.title, count, level: 0) {
            for folder in folders where folder.isPublic && folder != .everyone { append(folder, level: 1) }
            append(.everyone, level: 1)
        }
        for folder in folders where !folder.isPublic { append(folder, level: 0) }
        return result
    }

    /// AppKit may send synchronous selection changes during reload. Restore identity before
    /// updating the preview or dispatching another capture.
    func rebuild() {
        let next = groupedEntries()
        guard next != entries else { return }
        let group = entry(at: table.selectedRow)?.heading?.group
        rebuilding = true
        entries = next
        if let renderingIdentity, tableRow(for: renderingIdentity) == nil {
            rendering?.cancel()
            renderID = nil
            self.renderingIdentity = nil
        }
        table.reloadData()
        let previousRow = selectedIdentity.flatMap { tableRow(for: $0) } ?? group.flatMap { group in
            entries.firstIndex { $0.heading?.group == group }
        }
        if let row = previousRow {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
        rebuilding = false
        if selectedIdentity != selected?.identity { selectionChanged() }
        else {
            showSelection()
            schedule()
        }
    }

    private func disclose(_ row: Int, expand: Bool? = nil) -> Bool {
        guard let heading = entry(at: row)?.heading, let group = heading.group else { return false }
        if expand == heading.expanded { return true }
        let id = sha256Hex(group.id)
        if heading.expanded { collapsed.insert(id) } else { collapsed.remove(id) }
        if let disclosureKey { disclosureDefaults.set(collapsed.sorted(), forKey: disclosureKey) }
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
        entry(at: row)?.heading == nil ? tableView.rowHeight : 34
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let entry = entry(at: row) else { return nil }
        switch entry {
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
        if selectedIdentity != selected?.identity {
            selectedIdentity = selected?.identity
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
        openButton.isEnabled = presentButton.isEnabled
        retryButton.isEnabled = presentButton.isEnabled
        onPlaybackChange?()
    }

    private func showSelection() {
        updatePlayback()
        let cover = selectedIdentity.flatMap { covers[$0] }
        artwork.set(cover)
        title.stringValue = selected?.title ?? ""
        title.toolTip = selected?.title
        var fields: [String] = []
        if let item = selected {
            fields = [item.audience, "/" + item.target.slug]
            if let author = cover?.author { fields.append("만든 사람 " + author) }
        }
        detail.stringValue = fields.joined(separator: "  ·  ")
        detail.toolTip = detail.stringValue
        let locked = cover?.gated == true && selected?.target.customer != nil
        retryButton.isHidden = !locked && cover?.retryable != true
        if preview.isHidden != (selected == nil) {
            preview.isHidden = selected == nil
            onPreview?(selected != nil)
        }
    }

    @objc private func recents() { onRecents?() }
    @objc private func library() { onLibrary?() }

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

    @objc private func presentSelection() { onPresent?() }

    @objc private func closePreview() {
        table.deselectAll(nil)
        window?.makeFirstResponder(table)
    }

    @objc private func open() {
        guard !busy, !refreshingSelection, let selected else { return }
        onOpen?(selected)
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
            child.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14).isActive = true
            child.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14).isActive = true
        }
        NSLayoutConstraint.activate([
            artwork.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            artwork.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -48),
            title.topAnchor.constraint(equalTo: artwork.bottomAnchor, constant: 5),
            audience.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
        ])
        setAccessibilityElement(true)
    }
    required init?(coder: NSCoder) { fatalError("HomeCoverCell is built in code") }

    func configure(_ item: HomePublication, cover: HomeCover?) {
        title.stringValue = item.title
        audience.stringValue = item.audience
        audience.textColor = item.target.customer == nil ? HomeTheme.textSecondary : HomeTheme.selectionText
        artwork.set(cover)
        toolTip = item.title + "\n" + item.audience + " · /" + item.target.slug
        setAccessibilityLabel(item.title + ", " + item.audience + ", Option Command Return 키로 앱에서 발표, Return 키로 앱에서 열기")
    }
}
