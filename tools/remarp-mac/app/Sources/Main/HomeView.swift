import AppKit

/// The home, shown while no deck is open: import a file, HTML or folder, open a URL, reopen a
/// recent working copy or address, sign in, and, once signed in, the user's own published decks
/// (public and customer-only) to download and open, and a working copy to publish. Publishing
/// goes through the usual destination browser and final confirmation; the home never publishes
/// by itself. It is drawn in Astryx light with native controls.
@MainActor final class HomeView: NSView {
    // Actions, wired by the window controller.
    var onImport: (() -> Void)?
    var onImportFolder: (() -> Void)?
    var onOpenURL: (() -> Void)?
    var onSignIn: (() -> Void)?
    var onSignOut: (() -> Void)?
    var onOpenRecent: ((String) -> Void)?
    var onPublishCopy: ((String) -> Void)?
    var onOpenServerDeck: ((PublishDirectory.Deck) -> Void)?
    var onRefreshServer: (() -> Void)?
    /// Rename a recent working copy (by id); never sent for an address row.
    var onRenameRecent: ((String) -> Void)?
    /// Change the listed title of one of the signed-in user's published decks.
    var onRenameServer: ((PublishDirectory.Deck) -> Void)?
    /// Delete one of the signed-in user's own published decks (after its confirmation).
    var onDeleteServer: ((PublishDirectory.Deck) -> Void)?

    let titleLabel = HomeTheme.label("remarp", font: HomeTheme.titleFont)
    let subtitle = HomeTheme.label("발표자료를 가져오거나 최근 항목을 다시 여세요.", color: HomeTheme.textSecondary)
    let accountLabel = HomeTheme.label("로그인하지 않음", font: HomeTheme.captionFont, color: HomeTheme.textSecondary)
    let signInButton = NSButton(title: "로그인…", target: nil, action: nil)
    let signOutButton = NSButton(title: "로그아웃", target: nil, action: nil)

    let importButton = HomeActionButton(title: "파일·HTML 가져오기…")
    let folderButton = NSButton(title: "폴더 가져오기…", target: nil, action: nil)
    let urlButton = NSButton(title: "URL 열기…", target: nil, action: nil)
    let dropNote = HomeTheme.label("Markdown, HTML, PDF, PPTX 파일이나 프로젝트 폴더, 링크를 창에 끌어다 놓아도 됩니다.",
                                   font: HomeTheme.captionFont, color: HomeTheme.textSecondary, wraps: true)
    let activitySpinner = NSProgressIndicator()
    let activityLabel = HomeTheme.label("", font: HomeTheme.captionFont, color: HomeTheme.textSecondary)
    private let activityRow = NSStackView()

    let recentFilter = NSSegmentedControl(labels: HomeRecents.Filter.allCases.map(\.title), trackingMode: .selectOne,
                                          target: nil, action: nil)
    let recentList = HomeList(label: "최근 항목 목록")
    let openRecentButton = NSButton(title: "열기", target: nil, action: nil)
    let publishButton = NSButton(title: "게시…", target: nil, action: nil)
    let renameRecentButton = NSButton(title: "이름 변경…", target: nil, action: nil)

    let searchField = NSSearchField()
    private var searchScope: (folder: PublishFolder, label: String)?
    let scopeLabel = HomeTheme.label("")
    let clearScopeButton = NSButton(title: "범위 해제", target: nil, action: nil)
    let audienceFilter = NSSegmentedControl(labels: HomeAudience.allCases.map(\.title), trackingMode: .selectOne,
                                            target: nil, action: nil)
    let refreshButton = NSButton(title: "새로고침", target: nil, action: nil)
    let serverStatus = HomeTheme.label("", font: HomeTheme.captionFont, color: HomeTheme.textSecondary, wraps: true)
    let serverList = HomeList(label: "내 서버 발표자료 목록")
    let openServerButton = NSButton(title: "가져와서 열기", target: nil, action: nil)
    let renameServerButton = NSButton(title: "이름 변경…", target: nil, action: nil)
    let deleteServerButton = HomeActionButton(title: "삭제…", destructive: true)

    private let scroll = NSScrollView()
    private var documentWidth: NSLayoutConstraint?
    private var minimumWidth: NSLayoutConstraint?
    private let column = HomeStack()
    private weak var gallery: HomeGallery?

    func attach(_ gallery: HomeGallery) {
        self.gallery = gallery
        column.insertFullWidth(gallery.preview, at: 1)
        gallery.onPreview = { [weak self] showing in
            guard let self else { return }
            self.dropNote.isHidden = showing
            self.importHeading.isHidden = showing
            self.configureActions()
        }
        gallery.onRecents = { [weak self] in
            guard let self else { return }
            self.recentCard.scrollToVisible(self.recentCard.bounds)
            self.window?.makeFirstResponder(self.recentList.table)
        }
        gallery.onLibrary = { [weak self] in self?.focusServerList() }
    }

    var documentOverflow: CGFloat { (scroll.documentView?.frame.width ?? 0) - scroll.contentView.bounds.width }

    private let importHeading = HomeTheme.label("이 Mac에서 가져오기 · URL 열기", font: HomeTheme.headingFont)
    private let header = NSStackView()
    private let accountRow = NSStackView()
    private let actionRow = NSStackView()
    private let lists = NSStackView()
    /// The import and open card: as tall as its rows, never stretched.
    let actionsCard = HomeCard(label: "이 Mac에서 가져오기 · URL 열기")
    private let recentCard = HomeCard(label: "최근 항목")
    let serverCard = HomeCard(label: "내 서버 발표자료")
    /// Side by side, both list cards fill the height the home leaves them.
    private var wideRules: [NSLayoutConstraint] = []
    /// Stacked, each list card takes the column's width and a fixed height, and the home scrolls.
    private var narrowRules: [NSLayoutConstraint] = []

    private(set) var recents = HomeRecents([])
    private(set) var account: AccountSession.State = .signedOut
    /// The account whose search and audience filter the server card shows.
    private var filterOwner: String?
    private weak var server: HomeServerList?
    var onOrganize: ((HomeServerList.FolderChange, Int) -> Void)?
    let newTopicButton = NSButton(title: "새 주제 폴더…", target: nil, action: nil)
    private var collapsed = Set<HomeGroup>()
    private var searchCollapsed = Set<HomeGroup>()
    /// An open, import or check is running, or a platform request (a download, a publish): the
    /// home's actions wait.
    var busy: Bool { opening || platformBusy }
    private var opening = false
    private var platformBusy = false
    /// True when the home lays its lists out one above the other.
    private(set) var isNarrow = false
    /// Content widths below this stack the two lists and the actions.
    static let narrowWidth: CGFloat = 760
    /// The smallest width the side-by-side layout turned out to need (longer labels, larger text).
    private var wideNeeds: CGFloat = 0
    private var measuredActions: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .aqua)
        wantsLayer = true
        build()
        setAccount(.signedOut)
        setRecent([])
        applyWidth(frame.width)
    }
    required init?(coder: NSCoder) { fatalError("HomeView is built in code") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = HomeTheme.body.cgColor }

    /// After each layout pass, see whether the side-by-side layout overflowed (`checkOverflow`).
    override func layout() {
        super.layout()
        queueWidthCheck()
    }

    @objc private func actionResized(_ notification: Notification) {
        queueWidthCheck()
    }

    private func queueWidthCheck() {
        if !overflowCheckQueued && !isHiddenOrHasHiddenAncestor {
            overflowCheckQueued = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.overflowCheckQueued = false
                self.checkOverflow()
            }
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyWidth(newSize.width)
    }

    /// Each time the home shows again it tries the side-by-side layout afresh: the width it was
    /// seen to need (text size, labels) may have changed meanwhile.
    override func viewDidUnhide() {
        super.viewDidUnhide()
        // Layout passes while hidden skipped the overflow check: the next pass runs it.
        needsLayout = true
        guard wideNeeds > 0 else { return }
        wideNeeds = 0
        applyWidth(bounds.width)
    }

    // MARK: Building

    private func button(_ control: NSButton, symbol: String?, _ action: Selector, tip: String? = nil) {
        control.bezelStyle = .rounded
        control.controlSize = .large
        control.target = self
        control.action = action
        if let symbol {
            control.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            control.imagePosition = .imageLeading
        }
        (control as? HomeActionButton)?.applyTint()
        control.toolTip = tip
    }

    private func heading(_ text: String) -> NSTextField { HomeTheme.label(text, font: HomeTheme.headingFont) }

    private func row(_ views: [NSView], spacing: CGFloat = HomeTheme.space(2)) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        return stack
    }

    private func spacer() -> NSView {
        let view = NSView()
        view.setContentHuggingPriority(.init(1), for: .horizontal)
        return view
    }

    private func build() {
        button(signInButton, symbol: "person.crop.circle", #selector(signIn),
               tip: "플랫폼에 로그인하면 내가 게시한 발표자료를 여기서 열고 작업본을 게시할 수 있습니다.")
        button(signOutButton, symbol: nil, #selector(signOut))
        button(importButton, symbol: "doc.badge.plus", #selector(importFile),
               tip: "Markdown, HTML, PDF, PPTX 파일이나 프로젝트 폴더 가져오기 (⌘O)")
        button(folderButton, symbol: "folder.badge.plus", #selector(importFolder),
               tip: "블록 프로젝트 폴더나 HTML 덱 폴더를 가져와 작업본을 만듭니다.")
        button(urlButton, symbol: "link", #selector(openURL), tip: "웹에 올린 덱의 주소로 발표 (⇧⌘O)")
        button(openRecentButton, symbol: nil, #selector(openRecent))
        button(publishButton, symbol: "square.and.arrow.up", #selector(publishCopy),
               tip: "선택한 작업본을 열고 게시 대상을 고릅니다. 게시하기 전에 주소와 공개 범위를 다시 확인합니다.")
        button(openServerButton, symbol: "arrow.down.doc", #selector(openServerDeck),
               tip: "최신 게시본을 내려받아 이 Mac의 작업본으로 엽니다.")
        button(renameRecentButton, symbol: "pencil", #selector(renameRecent),
               tip: "선택한 작업본의 이름만 바꿉니다. 원본 파일의 이름과 위치, 편집·게시 기록은 그대로입니다. 항목을 보조 클릭해도 됩니다.")
        button(renameServerButton, symbol: "pencil", #selector(renameServer),
               tip: "선택한 게시 자료가 목록에 보이는 제목만 바꿉니다. 주소, 공개 범위, 폴더, 버전은 그대로입니다. 항목을 보조 클릭해도 됩니다.")
        renameRecentButton.setAccessibilityLabel("선택한 작업본 이름 변경")
        renameServerButton.setAccessibilityLabel("선택한 게시 자료 제목 변경")
        button(deleteServerButton, symbol: "trash", #selector(deleteServer),
               tip: "선택한 내 게시본을 서버에서 삭제합니다. 삭제하기 전에 제목, 주소, 공개 범위를 다시 확인합니다. 이 Mac의 원본과 작업본은 그대로입니다. 항목을 보조 클릭해도 됩니다.")
        deleteServerButton.setAccessibilityLabel("선택한 게시 자료 삭제")
        button(refreshButton, symbol: "arrow.clockwise", #selector(refreshServer), tip: "내 서버 발표자료 목록을 다시 불러옵니다.")
        refreshButton.controlSize = .regular
        refreshButton.setAccessibilityLabel("서버 목록 새로고침")

        activitySpinner.style = .spinning
        activitySpinner.controlSize = .small
        activitySpinner.isDisplayedWhenStopped = false
        // Above the title stack's own hugging (250), so the subtitle is not cut to the title's
        // width; below the window's (500), so a narrow window truncates it instead of widening.
        subtitle.setContentCompressionResistancePriority(.init(260), for: .horizontal)

        // Header: the title, and the account with its sign-in or sign-out.
        let titles = NSStackView(views: [titleLabel, subtitle])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = HomeTheme.space(1)
        accountRow.setViews([accountLabel, signInButton, signOutButton], in: .leading)
        accountRow.orientation = .horizontal
        accountRow.alignment = .centerY
        accountRow.spacing = HomeTheme.space(2)
        accountRow.setAccessibilityElement(true)
        accountRow.setAccessibilityRole(.group)
        accountRow.setAccessibilityLabel("플랫폼 계정")
        header.setViews([titles, spacer(), accountRow], in: .leading)
        header.spacing = HomeTheme.space(4)

        // Import and open.
        let actions = actionsCard
        actions.content.setHuggingPriority(.defaultHigh, for: .vertical)
        actions.add(importHeading)
        actionRow.setViews([importButton, folderButton, urlButton], in: .leading)
        actionRow.spacing = HomeTheme.space(2)
        actions.add(actionRow)
        actions.add(dropNote)
        activityRow.setViews([activitySpinner, activityLabel], in: .leading)
        activityRow.spacing = HomeTheme.space(2)
        activityRow.isHidden = true
        actions.add(activityRow)

        // Keep each label's width through stack reflow. On macOS 26 automatic segment
        // widths can collapse even when the control itself has plenty of room.
        for filter in [recentFilter, audienceFilter] {
            filter.segmentDistribution = .fit
            let font = filter.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
            for index in 0..<filter.segmentCount {
                let label = (filter.label(forSegment: index) ?? "") as NSString
                let width = ceil(label.size(withAttributes: [.font: font]).width)
                filter.setWidth(width + HomeTheme.space(5), forSegment: index)
            }
            filter.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        // Recent working copies and addresses.
        recentFilter.selectedSegment = 0
        recentFilter.target = self
        recentFilter.action = #selector(recentFilterChanged)
        recentFilter.setAccessibilityLabel("최근 항목 종류")
        recentCard.add(row([heading("최근 항목"), spacer(), recentFilter]))
        recentCard.add(recentList)
        recentCard.add(row([spacer(), renameRecentButton, publishButton, openRecentButton]))
        recentList.onSelect = { [weak self] _ in self?.updateButtons() }
        recentList.onActivate = { [weak self] row in self?.open(recent: row) }
        recentList.commands = { [weak self] row in self?.recentCommands(row) ?? [] }

        // The signed-in user's server decks.
        searchField.placeholderString = "제목, 주소 또는 고객 검색"
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(serverFilterChanged)
        searchField.setAccessibilityLabel("내 서버 발표자료 검색")
        audienceFilter.selectedSegment = 0
        audienceFilter.target = self
        audienceFilter.action = #selector(serverFilterChanged)
        audienceFilter.setAccessibilityLabel("공개 범위")
        searchField.setContentHuggingPriority(.init(1), for: .horizontal)
        serverStatus.isHidden = true
        serverCard.add(row([heading("내 서버 발표자료"), spacer(), refreshButton]))
        serverCard.add(searchField)
        button(newTopicButton, symbol: nil, #selector(createTopic), tip: "전체 공개에 주제 폴더 만들기")
        button(clearScopeButton, symbol: nil, #selector(clearScope), tip: "폴더 검색 범위를 해제하고 검색어 유지")
        clearScopeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        scopeLabel.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        serverCard.add(row([audienceFilter, scopeLabel, spacer(), clearScopeButton, newTopicButton]))
        serverCard.add(serverStatus)
        serverCard.add(serverList)
        serverCard.add(row([spacer(), deleteServerButton, renameServerButton, openServerButton]))
        serverList.onSelect = { [weak self] _ in self?.updateButtons() }
        serverList.onActivate = { [weak self] row in
            if row.group != nil { self?.toggle(row) } else { self?.open(server: row) }
        }
        serverList.table.onDisclosure = { [weak self] index, open in
            guard let self, self.serverList.rows.indices.contains(index) else { return false }
            let row = self.serverList.rows[index]
            guard row.group != nil else { return false }
            if open != row.expanded { self.toggle(row) }
            return true
        }
        serverList.table.onMove = { [weak self] in
            guard let self, let row = self.serverList.selected else { return false }
            return self.chooseDestination(row)
        }
        serverList.enableDeckDrag()
        serverList.canDrag = { [weak self] row in self?.destinations(row).isEmpty == false }
        serverList.canDrop = { [weak self] row, target in
            guard case .folder(let folder)? = target.group else { return false }
            return self?.destinations(row).contains(folder) == true
        }
        serverList.onDrop = { [weak self] row, target in
            guard case .folder(let folder)? = target.group else { return }
            self?.confirmMove(row, to: folder)
        }
        serverList.commands = { [weak self] row in self?.serverCommands(row) ?? [] }

        lists.setViews([recentCard, serverCard], in: .leading)
        lists.distribution = .fillEqually
        lists.alignment = .top
        lists.spacing = HomeTheme.space(4)
        lists.setContentHuggingPriority(.init(1), for: .vertical)
        for card in [recentCard, serverCard] {
            card.heightAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
            wideRules.append(card.heightAnchor.constraint(equalTo: lists.heightAnchor))
            narrowRules.append(card.heightAnchor.constraint(equalToConstant: 340))
            narrowRules.append(card.widthAnchor.constraint(equalTo: lists.widthAnchor))
        }
        NSLayoutConstraint.activate(wideRules)
        // A changed label can redistribute width between the two cards without resizing Home.
        for item in [recentCard, serverCard, renameRecentButton, publishButton, openRecentButton,
                     deleteServerButton, renameServerButton, openServerButton] as [NSView] {
            item.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(actionResized(_:)),
                                                   name: NSView.frameDidChangeNotification, object: item)
        }

        column.setViews([header, actions, lists], in: .top)
        column.orientation = .vertical
        column.alignment = .leading
        column.distribution = .fill
        column.spacing = HomeTheme.space(4)
        column.edgeInsets = NSEdgeInsetsZero
        for view in [header, actions, lists] as [NSView] {
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        header.setContentHuggingPriority(.required, for: .vertical)
        actions.setContentHuggingPriority(.required, for: .vertical)

        let document = HomeDocument()
        document.translatesAutoresizingMaskIntoConstraints = false
        column.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(column)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        let inset = HomeTheme.space(6)
        let clip = scroll.contentView
        let centred = column.centerXAnchor.constraint(equalTo: document.centerXAnchor)
        let fill = column.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -2 * inset)
        fill.priority = .init(750)
        // The document is as tall as the visible area, or taller when the content needs it (the
        // stacked layout); side by side the lists stretch to its bottom.
        let tall = document.heightAnchor.constraint(equalTo: clip.heightAnchor)
        tall.priority = .init(250)
        // Let the document grow before compressing the controls. The measured overflow
        // below includes the space lost to an always-visible vertical scrollbar.
        let wide = document.widthAnchor.constraint(equalToConstant: clip.bounds.width)
        wide.priority = .init(490)
        documentWidth = wide
        let minimum = document.widthAnchor.constraint(greaterThanOrEqualToConstant: clip.bounds.width)
        minimumWidth = minimum
        clip.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipResized(_:)),
                                               name: NSView.frameDidChangeNotification, object: clip)
        let reach = column.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -inset)
        reach.priority = .init(500)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            minimum, wide,
            document.heightAnchor.constraint(greaterThanOrEqualTo: clip.heightAnchor),
            tall,
            column.topAnchor.constraint(equalTo: document.topAnchor, constant: inset),
            column.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -inset),
            reach, centred, fill,
            column.widthAnchor.constraint(lessThanOrEqualToConstant: 1120),
            column.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: inset),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("remarp 홈")
    }

    // NSScrollView can tile its legacy scrollers after the home layout has completed.
    // Measure the actual viewport after each tile, including changes without a window resize.
    @objc private func clipResized(_ notification: Notification) {
        updateDocumentWidth()
    }

    private func updateDocumentWidth() {
        let width = scroll.contentView.bounds.width
        guard width > 0, let documentWidth, abs(documentWidth.constant - width) > 0.5 else { return }
        minimumWidth?.constant = width
        documentWidth.constant = width
        needsLayout = true
    }

    /// Below `narrowWidth` (or the width the side-by-side layout was seen to need) the header, the
    /// import buttons and the two lists stack;
    /// each list then keeps a fixed height and the home scrolls.
    func applyWidth(_ width: CGFloat) {
        let narrow = width > 0 && width < max(Self.narrowWidth, wideNeeds)
        // NSView's own init sets the frame before `build` has made the rules.
        guard !wideRules.isEmpty, narrow != isNarrow else { return }
        isNarrow = narrow
        let orientation: NSUserInterfaceLayoutOrientation = narrow ? .vertical : .horizontal
        configureActions()
        lists.orientation = orientation
        lists.alignment = narrow ? .leading : .top
        lists.distribution = narrow ? .fill : .fillEqually
        NSLayoutConstraint.deactivate(narrow ? wideRules : narrowRules)
        NSLayoutConstraint.activate(narrow ? narrowRules : wideRules)
        needsLayout = true
    }

    private func configureActions() {
        let stacked = isNarrow && gallery?.selected == nil
        header.orientation = stacked ? .vertical : .horizontal
        header.alignment = stacked ? .leading : .centerY
        actionRow.orientation = stacked ? .vertical : .horizontal
        actionRow.alignment = stacked ? .leading : .centerY
    }

    /// The side-by-side layout did not fit (longer labels, larger text): the document grew wider
    /// than the visible area. Remember the width it needed and stack instead. Checked after the
    /// layout pass, once the scroll view's frames are final.
    private func checkOverflow() {
        guard bounds.width > 0, scroll.contentView.bounds.width > 0, column.bounds.width > 0 else { return }
        updateDocumentWidth()
        scroll.documentView?.layoutSubtreeIfNeeded()
        // AppKit can compress a button before widening its stack. Each column must fit the
        // longer action row at its intrinsic widths, with the spacer and both card insets.
        let actions = [[renameRecentButton, publishButton, openRecentButton],
                       [deleteServerButton, renameServerButton, openServerButton]]
        let widest = actions.map { buttons in
            buttons.reduce(CGFloat(0)) { $0 + $1.intrinsicContentSize.width + HomeTheme.space(2) }
        }.max() ?? 0
        if widest < measuredActions - 0.5 {
            wideNeeds = 0
            applyWidth(bounds.width)
        }
        measuredActions = widest
        guard !isNarrow else { return }
        let needed = 2 * (widest + HomeTheme.space(8)) + lists.spacing
        let available = min(column.bounds.width, scroll.contentView.bounds.width - 2 * HomeTheme.space(6))
        let excess = max(documentOverflow, needed - available)
        guard excess > 0.5 else { return }
        wideNeeds = bounds.width + excess + HomeTheme.space(1)
        applyWidth(bounds.width)
    }
    private var overflowCheckQueued = false

    // MARK: State

    /// Recent working copies and addresses, newest first (the same list as the recent menus).
    func setRecent(_ items: [RecentItem]) {
        recents = HomeRecents(items)
        reloadRecent()
    }

    private func reloadRecent() {
        let filter = HomeRecents.Filter(rawValue: recentFilter.selectedSegment) ?? .all
        let shown = recents.rows(filter).map { item -> HomeRow in
            let when = HomeRecents.when(item.touched)
            if let address = HomeRecents.address(item) {
                let host = URL(string: address)?.host ?? address
                return HomeRow(id: item.id, title: HomeRecents.title(item), detail: host + " · " + when, badge: "URL")
            }
            let detail = HomeRecents.copyDetail(item, when: when)
            let byline = item.author.map { "만든 사람 " + $0 + " · " } ?? ""
            return HomeRow(id: item.id, title: item.title, detail: byline + detail, badge: "작업본")
        }
        recentList.set(shown)
        if !shown.isEmpty {
            recentList.showMessage(nil)
        } else if recents.items.isEmpty {
            recentList.showMessage("아직 최근 항목이 없습니다. 파일·HTML이나 폴더를 가져오거나 URL을 열면 여기에서 다시 열 수 있습니다.")
        } else {
            recentList.showMessage(filter == .links ? "최근에 연 URL이 없습니다." : "최근 작업본이 없습니다.")
        }
        updateButtons()
    }

    /// The account in the header and the server list's state.
    func setAccount(_ state: AccountSession.State) {
        if case .signedIn(let previous) = account, case .signedIn(let next) = state,
           Set(previous.groups) != Set(next.groups), searchScope != nil {
            resetScope()
        }
        account = state
        // Another account, signing in or signing out drops the previous search and audience; a token
        // refresh of the same account keeps them.
        var owner: String?
        if case .signedIn(let claims) = state { owner = claims.sub }
        if owner == nil || owner != filterOwner {
            collapsed.removeAll()
            resetScope()
            audienceFilter.selectedSegment = HomeAudience.all.rawValue
        }
        filterOwner = owner
        switch state {
        case .signedOut:
            accountLabel.stringValue = "로그인하지 않음"
            signInButton.isHidden = false
            signInButton.isEnabled = true
            signInButton.title = "로그인…"
            signOutButton.isHidden = true
        case .signingIn:
            accountLabel.stringValue = "로그인하는 중…"
            signInButton.isHidden = false
            signInButton.isEnabled = false
            signOutButton.isHidden = true
        case .signedIn(let claims):
            accountLabel.stringValue = AccountMenu.signedInTitle(name: claims.name, email: claims.email)
            signInButton.isHidden = true
            signOutButton.isHidden = false
        }
        reloadServer()
    }

    /// Follow `list`: its changes redraw the server card.
    func bind(_ list: HomeServerList) {
        server = list
        gallery?.serverList = list
        list.onChange = { [weak self] in
            self?.gallery?.rebuild()
            self?.reloadServer()
        }
        reloadServer()
    }

    /// A long step (a URL check, a download) in progress; nil clears it.
    func setActivity(_ text: String?) {
        activityLabel.stringValue = text ?? ""
        activityRow.isHidden = text == nil
        if text == nil { activitySpinner.stopAnimation(nil) } else { activitySpinner.startAnimation(nil) }
        if let text, window != nil, !isHidden {
            NSAccessibility.post(element: activityLabel, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    /// An open is running: the actions that would open or publish wait.
    func setBusy(_ busy: Bool) {
        opening = busy
        updateButtons()
    }

    /// A platform request (a download or a publish) started or ended.
    func setPlatformBusy(_ busy: Bool) {
        platformBusy = busy
        updateButtons()
    }

    func reloadServer() {
        let signedIn: Bool
        if case .signedIn = account { signedIn = true } else { signedIn = false }
        let phase = server?.phase ?? .signedOut
        if let scope = searchScope, !signedIn || server?.account != filterOwner || server?.searchLabel(scope.folder) != scope.label {
            resetScope()
        }
        var rows: [HomeRow] = []
        var status: String?
        var statusIsError = false
        if !signedIn {
            if case .signingIn = account {
                serverList.showMessage("로그인하는 중…", spinning: true)
            } else {
                serverList.showMessage("로그인하면 내가 게시한 발표자료(전체 공개·고객 전용)를 여기에서 바로 가져와 열고, 최근 작업본을 게시할 수 있습니다.",
                                       button: ("로그인…", { [weak self] in self?.onSignIn?() }))
            }
        } else if let server {
            let audience = HomeAudience(rawValue: audienceFilter.selectedSegment) ?? .all
            rows = server.homeRows(search: searchField.stringValue, audience: audience,
                                   collapsed: searching ? searchCollapsed : collapsed, scope: searchScope?.folder)
            if case .failed(let text) = server.folderLookup {
                status = text
                statusIsError = true
            }
            switch phase {
            case .failed(let text), .offline(let text):
                if server.decks.isEmpty {
                    serverList.showMessage(text, error: true, button: ("다시 시도", { [weak self] in self?.onRefreshServer?() }))
                } else {
                    status = text + " 아래는 이전에 받은 목록입니다."
                    statusIsError = true
                }
            case .idle:
                // Signed in, nothing requested yet: the window asks when the home shows; never a
                // spinner for a request that is not running.
                serverList.showMessage("내 발표자료 목록을 아직 불러오지 않았습니다.",
                                       button: ("불러오기", { [weak self] in self?.onRefreshServer?() }))
            case .loading:
                if server.decks.isEmpty { serverList.showMessage("목록을 불러오는 중…", spinning: true) }
            case .loaded, .signedOut, .signingIn:
                break
            }
            if server.refreshing && !server.decks.isEmpty { status = "목록을 새로 불러오는 중…"; statusIsError = false }
            let hasRows = !server.decks.isEmpty
            if hasRows || phase == .loaded {
                // A folded tree can hide every deck. Check the underlying audience before
                // showing guidance and keep empty topic headings available as destinations.
                if status == nil, !searching, !rows.isEmpty, !server.decks.contains(where: audience.includes) {
                    status = hasRows ? "이 공개 범위에 게시한 발표자료가 없습니다."
                                     : "아직 게시한 발표자료가 없습니다. 최근 항목에서 작업본을 고른 다음 게시…를 누르세요."
                }
                if rows.isEmpty {
                    serverList.showMessage(hasRows ? "검색 결과가 없습니다."
                                                   : "아직 게시한 발표자료가 없습니다. 최근 항목에서 작업본을 고른 다음 게시…를 누르세요.")
                } else {
                    serverList.showMessage(nil)
                }
            }
        }
        serverList.set(rows)
        audienceFilter.isHidden = searchScope != nil
        newTopicButton.isHidden = !signedIn || server?.topics == nil || searchScope != nil
        scopeLabel.isHidden = searchScope == nil
        clearScopeButton.isHidden = searchScope == nil
        scopeLabel.stringValue = searchScope.map { "검색 범위 · " + $0.label } ?? ""
        scopeLabel.toolTip = scopeLabel.stringValue
        if let scope = searchScope {
            searchField.setAccessibilityLabel(scope.label + " 폴더에서 검색")
            searchField.placeholderString = "이 폴더에서 제목 또는 주소 검색"
        } else {
            searchField.setAccessibilityLabel("내 서버 발표자료 검색")
            searchField.placeholderString = newTopicButton.isHidden ? "제목, 주소 또는 고객 검색" : "제목, 주소, 고객 또는 폴더 검색"
        }
        serverStatus.stringValue = status ?? ""
        serverStatus.textColor = statusIsError ? HomeTheme.textError : HomeTheme.textSecondary
        serverStatus.isHidden = status == nil
        for control in [searchField, audienceFilter, refreshButton] as [NSControl] { control.isEnabled = signedIn }
        updateButtons()
    }

    private func updateButtons() {
        gallery?.busy = busy
        for control in [importButton, folderButton, urlButton] { control.isEnabled = !busy }
        let recent = recentList.selected
        openRecentButton.isEnabled = !busy && recent != nil
        // Only a working copy can be published; an address is a deck already on the web.
        publishButton.isEnabled = !busy && recent.map { !HomeRecents.isLink($0.id) } == true
        openServerButton.isEnabled = !busy && selectedServerDeck != nil
        // An address has no name of its own here: only a working copy can be renamed.
        renameRecentButton.isEnabled = !busy && recent.map { !HomeRecents.isLink($0.id) } == true
        var signedIn = false
        if case .signedIn = account { signedIn = true }
        renameServerButton.isEnabled = !busy && signedIn && selectedServerDeck != nil
        // Only the owner's own deck is offered for deletion.
        deleteServerButton.isEnabled = !busy && signedIn && selectedServerDeck?.owned == true
        newTopicButton.isEnabled = !busy && signedIn && server?.canOrganize == true
        refreshButton.isEnabled = !busy && signedIn && server?.refreshing != true
        recentList.refreshCommands()
        serverList.refreshCommands()
    }

    // MARK: Commands

    /// A recent row's context menu: 열기, and for a working copy 이름 변경… and 게시….
    func recentCommands(_ row: HomeRow) -> [HomeCommand] {
        var commands = [HomeCommand(title: "열기", enabled: !busy) { [weak self] in self?.open(recent: row) }]
        if !HomeRecents.isLink(row.id) {
            commands.append(HomeCommand(title: "이름 변경…", enabled: !busy) { [weak self] in self?.rename(recent: row) })
            commands.append(HomeCommand(title: "게시…", enabled: !busy) { [weak self] in self?.publish(recent: row) })
        }
        return commands
    }

    /// A server row's context menu: 가져와서 열기, 이름 변경… and, for the user's own deck, 삭제….
    func serverCommands(_ row: HomeRow) -> [HomeCommand] {
        if row.group != nil {
            var actions = [HomeCommand(title: row.expanded ? "접기" : "펼치기") { [weak self] in self?.toggle(row) }]
            if case .folder(let folder)? = row.group, let label = server?.searchLabel(folder) {
                actions.append(HomeCommand(title: "이 폴더에서 검색") { [weak self] in
                    guard let self, self.server?.epoch == row.epoch, self.serverList.rows.contains(row),
                          self.server?.searchLabel(folder) == label else { return }
                    self.searchScope = (folder, label)
                    self.reloadServer()
                    self.searchField.selectText(nil)
                })
            }
            return actions
        }
        var commands = [HomeCommand(title: "가져와서 열기", enabled: !busy) { [weak self] in self?.open(server: row) },
                        HomeCommand(title: "이름 변경…", enabled: !busy) { [weak self] in self?.rename(server: row) }]
        if !destinations(row).isEmpty {
            commands.append(HomeCommand(title: "폴더로 이동…") { [weak self] in _ = self?.chooseDestination(row) })
        }
        if serverDeck(row)?.owned == true {
            commands.append(HomeCommand(title: "삭제…", enabled: !busy) { [weak self] in self?.delete(server: row) })
        }
        return commands
    }

    /// The deck a server row shows, by its place in the list.
    private func serverDeck(_ row: HomeRow) -> PublishDirectory.Deck? {
        guard row.epoch == server?.epoch, serverList.rows.contains(row) else { return nil }
        return row.deck
    }

    /// What 파일 ▸ 이름 변경… renames on the home: the selection of the list with the keyboard
    /// focus, else the selected working copy, else the selected server deck.
    enum RenameTarget: Equatable {
        case copy(String)
        case server(PublishDirectory.Deck)
    }

    var renameTarget: RenameTarget? {
        guard !busy else { return nil }
        let copy = recentList.selected.flatMap { HomeRecents.isLink($0.id) ? nil : RenameTarget.copy($0.id) }
        var signedIn = false
        if case .signedIn = account { signedIn = true }
        let deck = signedIn ? selectedServerDeck.map(RenameTarget.server) : nil
        let focus = window?.firstResponder
        if focus === serverList.table { return deck }
        if focus === recentList.table { return copy }
        return copy ?? deck
    }

    func renameSelection() {
        switch renameTarget {
        case .copy(let id)?: onRenameRecent?(id)
        case .server(let deck)?: onRenameServer?(deck)
        case nil: NSSound.beep()
        }
    }

    /// 내 발표자료: bring the server card into view and give its list (or its search field
    /// while there are no rows) the keyboard focus.
    func focusServerList() {
        serverCard.scrollToVisible(serverCard.bounds)
        let target: NSView = serverList.rows.isEmpty || serverList.shownMessage != nil ? searchField : serverList.table
        if serverList.table.selectedRow < 0, !serverList.rows.isEmpty {
            serverList.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        window?.makeFirstResponder(target)
    }

    var selectedServerDeck: PublishDirectory.Deck? {
        serverList.selected?.deck
    }

    // MARK: Actions

    @objc private func signIn() { onSignIn?() }
    @objc private func signOut() { onSignOut?() }
    @objc private func importFile() { if !busy { onImport?() } }
    @objc private func importFolder() { if !busy { onImportFolder?() } }
    @objc private func openURL() { if !busy { onOpenURL?() } }
    @objc private func recentFilterChanged() { reloadRecent() }
    @objc private func serverFilterChanged() {
        searchCollapsed.removeAll()
        reloadServer()
    }

    private func resetScope() {
        searchScope = nil
        searchField.stringValue = ""
        searchCollapsed.removeAll()
    }

    @objc private func clearScope() {
        searchScope = nil
        serverFilterChanged()
        searchField.selectText(nil)
    }

    private var searching: Bool {
        !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func toggle(_ row: HomeRow) {
        guard let group = row.group, serverList.rows.contains(row) else { return }
        if searching {
            if row.expanded { searchCollapsed.insert(group) } else { searchCollapsed.remove(group) }
        } else {
            if row.expanded { collapsed.insert(group) } else { collapsed.remove(group) }
        }
        reloadServer()
    }

    @objc private func createTopic() {
        guard !busy, let server, server.canOrganize else { return }
        let epoch = server.epoch
        let name = Dialogs.rename("새 주제 폴더", "전체 공개 목록에 폴더를 만듭니다. 같은 이름의 폴더가 있으면 다시 사용합니다.",
                                  current: "", ok: "만들기", problem: { name in
            PublishPath.validName(name) ? nil : "글자나 숫자로 시작하는 60자 이내 이름을 입력하세요. 전체와 미분류는 쓸 수 없습니다."
        }, normalize: PublishPath.displayName)
        guard let name, !busy, epoch == server.epoch, server.canOrganize else { return }
        onOrganize?(.create(name), epoch)
    }

    private func destinations(_ row: HomeRow) -> [PublishFolder] {
        guard !busy, let deck = serverDeck(row), let server else { return [] }
        return server.destinations(for: deck)
    }

    private func chooseDestination(_ row: HomeRow) -> Bool {
        let choices = destinations(row)
        guard !choices.isEmpty, let server, let deck = row.deck else { return false }
        let alert = NSAlert()
        alert.messageText = "‘\(deck.title)’ 자료를 옮길 폴더 선택"
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26), pullsDown: false)
        picker.setAccessibilityLabel("전체 공개 대상 폴더")
        for folder in choices {
            picker.menu?.addItem(withTitle: server.name(of: folder), action: nil, keyEquivalent: "")
        }
        picker.selectItem(at: 0)
        alert.accessoryView = picker
        alert.window.initialFirstResponder = picker
        alert.addButton(withTitle: "계속")
        alert.addButton(withTitle: "취소")
        if alert.runModal() == .alertFirstButtonReturn, choices.indices.contains(picker.indexOfSelectedItem) {
            confirmMove(row, to: choices[picker.indexOfSelectedItem])
        }
        return true
    }

    private func confirmMove(_ row: HomeRow, to folder: PublishFolder) {
        guard let server, let deck = row.deck, destinations(row).contains(folder) else { return }
        let message = "전체 공개 · /\(deck.slug) · v\(deck.headRev)\n" +
            "\(server.name(of: PublishFolder(deck))) → \(server.name(of: folder))\n\n" +
            "목록 분류만 바뀝니다. 공유 주소, 공개 범위, 게시 버전과 이 Mac의 원본 및 작업본은 그대로입니다."
        guard Dialogs.alert("‘\(deck.title)’ 자료를 옮길까요?", message, ok: "이동", cancel: "취소"),
              destinations(row).contains(folder) else { return }
        onOrganize?(.move(deck, folder), row.epoch)
    }
    @objc private func refreshServer() { onRefreshServer?() }

    @objc private func openRecent() {
        if let row = recentList.selected { open(recent: row) }
    }

    private func open(recent row: HomeRow) {
        guard !busy else { NSSound.beep(); return }
        onOpenRecent?(row.id)
    }

    @objc private func publishCopy() {
        guard !busy, let row = recentList.selected, !HomeRecents.isLink(row.id) else { NSSound.beep(); return }
        onPublishCopy?(row.id)
    }

    @objc private func renameRecent() {
        if let row = recentList.selected { rename(recent: row) }
    }

    private func rename(recent row: HomeRow) {
        guard !busy, !HomeRecents.isLink(row.id) else { NSSound.beep(); return }
        onRenameRecent?(row.id)
    }

    private func publish(recent row: HomeRow) {
        guard !busy, !HomeRecents.isLink(row.id) else { NSSound.beep(); return }
        onPublishCopy?(row.id)
    }

    @objc private func renameServer() {
        if let row = serverList.selected { rename(server: row) }
    }

    private func rename(server row: HomeRow) {
        guard !busy, let deck = serverDeck(row) else {
            NSSound.beep(); return
        }
        onRenameServer?(deck)
    }

    @objc private func deleteServer() {
        if let row = serverList.selected { delete(server: row) }
    }

    private func delete(server row: HomeRow) {
        var signedIn = false
        if case .signedIn = account { signedIn = true }
        guard !busy, signedIn, let deck = serverDeck(row), deck.owned == true else { NSSound.beep(); return }
        onDeleteServer?(deck)
    }

    @objc private func openServerDeck() {
        guard let row = serverList.selected else { return }
        open(server: row)
    }

    private func open(server row: HomeRow) {
        guard !busy, let deck = serverDeck(row) else {
            NSSound.beep(); return
        }
        onOpenServerDeck?(deck)
    }
}

/// The home's scrolling document: flipped, so the column starts at the top.
private final class HomeDocument: NSView {
    override var isFlipped: Bool { true }
}
