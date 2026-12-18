import AppKit

/// The home, shown while no deck is open: import a file, HTML or folder, open a URL, reopen a
/// recent working copy or address, sign in, and, once signed in, the user's own published decks
/// (public and customer-only) to download and open, and a working copy to publish. Publishing
/// goes through the usual destination browser and final confirmation; the home never publishes
/// by itself. It is drawn in Astryx Butter (light) with native controls.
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

    let titleLabel = HomeTheme.label("remarp", font: HomeTheme.titleFont)
    let subtitle = HomeTheme.label("발표자료를 가져오거나 최근 항목을 다시 여세요.", color: HomeTheme.textSecondary)
    let accountLabel = HomeTheme.label("로그인하지 않음", font: HomeTheme.captionFont, color: HomeTheme.textSecondary)
    let signInButton = NSButton(title: "로그인…", target: nil, action: nil)
    let signOutButton = NSButton(title: "로그아웃", target: nil, action: nil)

    let importButton = NSButton(title: "파일·HTML 가져오기…", target: nil, action: nil)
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

    let searchField = NSSearchField()
    let audienceFilter = NSSegmentedControl(labels: HomeAudience.allCases.map(\.title), trackingMode: .selectOne,
                                            target: nil, action: nil)
    let refreshButton = NSButton(title: "새로고침", target: nil, action: nil)
    let serverStatus = HomeTheme.label("", font: HomeTheme.captionFont, color: HomeTheme.textSecondary, wraps: true)
    let serverList = HomeList(label: "내 서버 발표자료 목록")
    let openServerButton = NSButton(title: "가져와서 열기", target: nil, action: nil)

    private let scroll = NSScrollView()
    private let column = NSStackView()
    private let header = NSStackView()
    private let accountRow = NSStackView()
    private let actionRow = NSStackView()
    private let lists = NSStackView()
    /// The import and open card: as tall as its rows, never stretched.
    let actionsCard = HomeCard(label: "가져오기와 열기")
    private let recentCard = HomeCard(label: "최근 항목")
    private let serverCard = HomeCard(label: "내 서버 발표자료")
    /// Side by side, both list cards fill the height the home leaves them.
    private var wideRules: [NSLayoutConstraint] = []
    /// Stacked, each list card takes the column's width and a fixed height, and the home scrolls.
    private var narrowRules: [NSLayoutConstraint] = []

    private(set) var recents = HomeRecents([])
    private(set) var account: AccountSession.State = .signedOut
    /// The account whose search and audience filter the server card shows.
    private var filterOwner: String?
    private weak var server: HomeServerList?
    /// The server decks shown, in row order.
    private var shownDecks: [PublishDirectory.Deck] = []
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

    /// Wrapping labels wrap at the width layout gave them.
    override func layout() {
        super.layout()
        var changed = false
        for label in [dropNote, serverStatus]
        where label.frame.width > 0 && label.preferredMaxLayoutWidth != label.frame.width {
            label.preferredMaxLayoutWidth = label.frame.width
            changed = true
        }
        if changed { super.layout() }
        if !isNarrow && !overflowCheckQueued {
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
        guard wideNeeds > 0 else { return }
        wideNeeds = 0
        applyWidth(bounds.width)
    }

    // MARK: Building

    private func button(_ control: NSButton, symbol: String?, _ action: Selector, primary: Bool = false, tip: String? = nil) {
        control.bezelStyle = .rounded
        control.controlSize = .large
        control.target = self
        control.action = action
        if let symbol {
            control.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            control.imagePosition = .imageLeading
        }
        if primary { control.bezelColor = HomeTheme.accent }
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
        button(signInButton, symbol: "person.crop.circle", #selector(signIn), primary: true,
               tip: "플랫폼에 로그인하면 내가 게시한 발표자료를 여기서 열고 작업본을 게시할 수 있습니다.")
        button(signOutButton, symbol: nil, #selector(signOut))
        button(importButton, symbol: "doc.badge.plus", #selector(importFile), primary: true,
               tip: "Markdown, HTML, PDF, PPTX 파일이나 프로젝트 폴더 가져오기 (⌘O)")
        button(folderButton, symbol: "folder.badge.plus", #selector(importFolder),
               tip: "블록 프로젝트 폴더나 HTML 덱 폴더를 가져와 작업본을 만듭니다.")
        button(urlButton, symbol: "link", #selector(openURL), tip: "웹에 올린 덱의 주소로 발표 (⇧⌘O)")
        button(openRecentButton, symbol: nil, #selector(openRecent))
        button(publishButton, symbol: "square.and.arrow.up", #selector(publishCopy),
               tip: "선택한 작업본을 열고 게시 대상을 고릅니다. 게시하기 전에 주소와 공개 범위를 다시 확인합니다.")
        button(openServerButton, symbol: "arrow.down.doc", #selector(openServerDeck), primary: true,
               tip: "최신 게시본을 내려받아 이 Mac의 작업본으로 엽니다.")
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
        actions.add(heading("가져오기와 열기"))
        actionRow.setViews([importButton, folderButton, urlButton], in: .leading)
        actionRow.spacing = HomeTheme.space(2)
        actions.add(actionRow)
        actions.add(dropNote)
        activityRow.setViews([activitySpinner, activityLabel], in: .leading)
        activityRow.spacing = HomeTheme.space(2)
        activityRow.isHidden = true
        actions.add(activityRow)

        // Recent working copies and addresses.
        recentFilter.selectedSegment = 0
        recentFilter.target = self
        recentFilter.action = #selector(recentFilterChanged)
        recentFilter.setAccessibilityLabel("최근 항목 종류")
        recentCard.add(row([heading("최근 항목"), spacer(), recentFilter]))
        recentCard.add(recentList)
        recentCard.add(row([spacer(), publishButton, openRecentButton]))
        recentList.onSelect = { [weak self] _ in self?.updateButtons() }
        recentList.onActivate = { [weak self] row in self?.open(recent: row) }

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
        serverCard.add(row([audienceFilter, spacer()]))
        serverCard.add(serverStatus)
        serverCard.add(serverList)
        serverCard.add(row([spacer(), openServerButton]))
        serverList.onSelect = { [weak self] _ in self?.updateButtons() }
        serverList.onActivate = { [weak self] row in self?.open(server: row) }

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
        // Below the window's own size priority (500): content that does not fit widens the
        // document, which scrolls, instead of pushing the window or the split view wider.
        let wide = document.widthAnchor.constraint(equalTo: clip.widthAnchor)
        wide.priority = .init(490)
        let reach = column.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -inset)
        reach.priority = .init(500)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.widthAnchor.constraint(greaterThanOrEqualTo: clip.widthAnchor),
            wide,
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

    /// Below `narrowWidth` (or the width the side-by-side layout was seen to need) the header, the
    /// import buttons and the two lists stack;
    /// each list then keeps a fixed height and the home scrolls.
    func applyWidth(_ width: CGFloat) {
        let narrow = width > 0 && width < max(Self.narrowWidth, wideNeeds)
        // NSView's own init sets the frame before `build` has made the rules.
        guard !wideRules.isEmpty, narrow != isNarrow else { return }
        isNarrow = narrow
        let orientation: NSUserInterfaceLayoutOrientation = narrow ? .vertical : .horizontal
        header.orientation = orientation
        header.alignment = narrow ? .leading : .centerY
        actionRow.orientation = orientation
        actionRow.alignment = narrow ? .leading : .centerY
        lists.orientation = orientation
        lists.alignment = narrow ? .leading : .top
        lists.distribution = narrow ? .fill : .fillEqually
        NSLayoutConstraint.deactivate(narrow ? wideRules : narrowRules)
        NSLayoutConstraint.activate(narrow ? narrowRules : wideRules)
        needsLayout = true
    }

    /// The side-by-side layout did not fit (longer labels, larger text): the document grew wider
    /// than the visible area. Remember the width it needed and stack instead. Checked after the
    /// layout pass, once the scroll view's frames are final.
    private func checkOverflow() {
        guard !isNarrow, bounds.width > 0, let document = scroll.documentView,
              document.frame.width > scroll.contentView.bounds.width + 0.5 else { return }
        wideNeeds = document.frame.width + HomeTheme.space(1)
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
                return HomeRow(id: item.id, title: HomeRecents.title(item), detail: host + " · " + when, badge: "URL", tone: .gray)
            }
            return HomeRow(id: item.id, title: item.title, detail: when, badge: "작업본", tone: .blue)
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
        account = state
        // Another account, signing in or signing out drops the previous search and audience; a token
        // refresh of the same account keeps them.
        var owner: String?
        if case .signedIn(let claims) = state { owner = claims.sub }
        if owner == nil || owner != filterOwner {
            searchField.stringValue = ""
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
        list.onChange = { [weak self] in self?.reloadServer() }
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
        var rows: [PublishDirectory.Deck] = []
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
            rows = server.rows(search: searchField.stringValue,
                               audience: HomeAudience(rawValue: audienceFilter.selectedSegment) ?? .all)
            switch phase {
            case .failed(let text), .offline(let text):
                if server.decks.isEmpty {
                    serverList.showMessage(text, button: ("다시 시도", { [weak self] in self?.onRefreshServer?() }))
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
                if rows.isEmpty {
                    serverList.showMessage(hasRows ? "검색 결과가 없습니다."
                                                   : "아직 게시한 발표자료가 없습니다. 최근 항목에서 작업본을 고른 다음 게시…를 누르세요.")
                } else {
                    serverList.showMessage(nil)
                }
            }
        }
        shownDecks = rows
        serverList.set(rows.map { deck in
            let path = (deck.customer.map { $0 + "/" } ?? "") + deck.slug
            return HomeRow(id: path, title: deck.title, detail: "/\(path) · v\(deck.headRev)",
                           badge: HomeAudience.label(deck), tone: deck.customer == nil ? .green : .orange)
        })
        serverStatus.stringValue = status ?? ""
        serverStatus.textColor = statusIsError ? HomeTheme.textError : HomeTheme.textSecondary
        serverStatus.isHidden = status == nil
        for control in [searchField, audienceFilter, refreshButton] as [NSControl] { control.isEnabled = signedIn }
        updateButtons()
    }

    private func updateButtons() {
        for control in [importButton, folderButton, urlButton] { control.isEnabled = !busy }
        let recent = recentList.selected
        openRecentButton.isEnabled = !busy && recent != nil
        // Only a working copy can be published; an address is a deck already on the web.
        publishButton.isEnabled = !busy && recent.map { !HomeRecents.isLink($0.id) } == true
        openServerButton.isEnabled = !busy && selectedServerDeck != nil
        var signedIn = false
        if case .signedIn = account { signedIn = true }
        refreshButton.isEnabled = signedIn && server?.refreshing != true
    }

    var selectedServerDeck: PublishDirectory.Deck? {
        let index = serverList.table.selectedRow
        return shownDecks.indices.contains(index) ? shownDecks[index] : nil
    }

    // MARK: Actions

    @objc private func signIn() { onSignIn?() }
    @objc private func signOut() { onSignOut?() }
    @objc private func importFile() { if !busy { onImport?() } }
    @objc private func importFolder() { if !busy { onImportFolder?() } }
    @objc private func openURL() { if !busy { onOpenURL?() } }
    @objc private func recentFilterChanged() { reloadRecent() }
    @objc private func serverFilterChanged() { reloadServer() }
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

    @objc private func openServerDeck() {
        guard let row = serverList.selected else { return }
        open(server: row)
    }

    private func open(server row: HomeRow) {
        guard !busy, let index = serverList.rows.firstIndex(of: row), shownDecks.indices.contains(index) else {
            NSSound.beep(); return
        }
        onOpenServerDeck?(shownDecks[index])
    }
}

/// The home's scrolling document: flipped, so the column starts at the top.
private final class HomeDocument: NSView {
    override var isFlipped: Bool { true }
}
