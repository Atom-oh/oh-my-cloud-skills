// AppKit-only checks of the app's windows (no network, no compiled deck), run by scripts/build.sh.
import AppKit

var failures = 0

/// Every split view under `view`, outermost first.
@MainActor func splitViews(in view: NSView) -> [NSSplitView] {
    ((view as? NSSplitView).map { [$0] } ?? []) + view.subviews.flatMap { splitViews(in: $0) }
}
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}
func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 1) -> Bool { abs(a - b) <= tolerance }

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.accessory)
    for key in ["NSWindow Frame remarp.main", "NSSplitView Subview Frames remarp.main.split"] {
        UserDefaults.standard.removeObject(forKey: key)
    }

    // Use a known executable as a fixture. These checks never launch it.
    do {
        let defaults = UserDefaults.standard
        let keys = ["CodexPath", "CodexModel", "KiroPath", "KiroModel"]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }
        let missing = "/missing-\(UUID().uuidString)/codex"
        Settings.setAgentPath(missing, for: "Codex")
        Settings.setAgentModel("original", for: "Codex")
        Settings.setAgentPath("/bin/sh", for: "Kiro")
        Settings.setAgentModel("kiro", for: "Kiro")
        let dialog = AgentSettingsDialog(provider: "Codex") { $0 == "Codex" ? "/bin/ls" : nil }
        check(dialog.location.stringValue == "/bin/ls" && dialog.status.stringValue.contains("기존"),
              "a missing override visibly falls back to discovery")
        let buttons = dialog.makeAlert().buttons
        check(buttons.map(\.title) == ["저장", "취소"] && buttons[0].keyEquivalent == "\r"
              && buttons[1].keyEquivalent == "\u{1b}", "AI 설정 saves with Return and cancels with Escape")
        dialog.resetPath()
        dialog.model.stringValue = "edited"
        dialog.selectProvider("Kiro")
        check(dialog.location.stringValue == "/bin/sh" && dialog.model.stringValue == "kiro",
              "switching providers shows the matching manual path and model")
        dialog.selectProvider("Codex")
        check(dialog.model.stringValue == "edited" && Settings.agentModel("Codex") == "original"
              && Settings.agentPathOverride("Codex") == missing, "edits stay local until Save")
        dialog.save()
        check(Settings.agentPathOverride("Codex").isEmpty && Settings.agentModel("Codex") == "edited"
              && Settings.agentPathOverride("Kiro") == "/bin/sh", "Save keeps automatic discovery automatic")

        var prompts: [String] = []
        let found = Dialogs.agentExecutable(for: "Codex", resolved: "/bin/ls") { prompts.append($0); return nil }
        check(found == "/bin/ls" && prompts.isEmpty, "discovery skips the file picker")
        let cancelled = Dialogs.agentExecutable(for: "Codex", resolved: "") { prompts.append($0); return nil }
        check(cancelled == nil && Settings.agentPathOverride("Codex").isEmpty, "cancelling stops the request")
        let chosen = Dialogs.agentExecutable(for: "Codex", resolved: "") { prompts.append($0); return "/bin/ls" }
        check(chosen == "/bin/ls" && Settings.agentPathOverride("Codex") == chosen && prompts == ["Codex", "Codex"],
              "first-use selection supplies the same request and saves the correct provider")

        // With the window checks' answer set, the file picker is answered, never shown.
        var asked: [String] = []
        let earlier = Dialogs.answer
        defer { Dialogs.answer = earlier; Dialogs.executableAnswer = nil }
        Dialogs.answer = { title in asked.append(title); return false }
        Dialogs.executableAnswer = "/bin/ls"
        check(Dialogs.chooseExecutable(for: "Kiro", missing: true) == nil && asked == ["Kiro 실행 파일 선택"],
              "a cancelled picker answer stops without a panel")
        Dialogs.answer = { title in asked.append(title); return true }
        check(Dialogs.chooseExecutable(for: "Kiro") == "/bin/ls", "an answered picker returns its executable")
        Dialogs.executableAnswer = "/missing-\(UUID().uuidString)/kiro-cli"
        check(Dialogs.chooseExecutable(for: "Kiro") == nil, "an answered picker still refuses a file it cannot run")
        let picked = Dialogs.agentExecutable(for: "Kiro", resolved: "") { Dialogs.chooseExecutable(for: $0, missing: true) }
        check(picked == nil && Settings.agentPathOverride("Kiro") == "/bin/sh",
              "a refused first-use pick keeps the saved setting")
    }

    // First launch: 85 % of the visible frame, centred.
    let visible = NSRect(x: 0, y: 25, width: 2560, height: 1415)
    let first = initialFrame(visible: visible)
    check(near(first.width, 2176) && near(first.height, 1202.75), "initial frame is 85 % (\(first.size))")
    check(near(first.midX, visible.midX) && near(first.midY, visible.midY), "initial frame is centred")
    let small = initialFrame(visible: NSRect(x: 0, y: 0, width: 1000, height: 700))
    check(small.width >= 960 - 0.5 && small.height >= 640 - 0.5, "initial frame keeps the 960 × 640 floor")

    // A saved frame on an unplugged display comes back onto the main screen.
    let main = NSRect(x: 0, y: 0, width: 2560, height: 1440)
    let lost = repairedFrame(saved: NSRect(x: 3000, y: 200, width: 1600, height: 1000), screens: [main], main: main)
    check(main.contains(lost), "an off-screen frame moves onto the main screen (\(lost))")
    let huge = repairedFrame(saved: NSRect(x: 4000, y: 0, width: 5000, height: 3000), screens: [main], main: main)
    check(main.contains(huge), "an oversized lost frame shrinks to fit")
    let half = NSRect(x: 2000, y: 300, width: 1200, height: 800)
    check(repairedFrame(saved: half, screens: [main], main: main) == half, "a frame partly on screen stays")

    // The window: collapsed inspector, sidebar within its limits, empty state first.
    let controller = MainWindowController()
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1600, height: 1000), display: true)
    controller.window?.layoutIfNeeded()
    check(controller.inspectorItem.isCollapsed, "the inspector starts collapsed")
    check(!controller.split.splitViewItems.contains(controller.sidebarItem), "Home uses the full window without a sidebar")
    check(controller.isShowingEmptyState, "with no deck the empty state shows")
    check(controller.window?.toolbar?.items.contains { $0.itemIdentifier == .present } == true, "the toolbar has Present")
    check(controller.window?.frameAutosaveName == "remarp.main", "the window frame is remembered")

    // The home: import, folder import, URL and sign-in in view, in the Astryx light theme.
    let home = controller.home
    func inside(_ view: NSView) -> Bool {
        let frame = home.convert(view.bounds, from: view)
        return view.window != nil && frame.minX >= home.bounds.minX - 0.5 && frame.maxX <= home.bounds.maxX + 0.5
    }
    check(home.importButton.title == "파일·HTML 가져오기…" && home.folderButton.title == "폴더 가져오기…"
          && home.urlButton.title == "URL 열기…" && !home.signInButton.isHidden && home.signInButton.title == "로그인…",
          "the home offers file and HTML import, folder import, a URL and sign-in")
    check(home.appearance?.name == .aqua && home.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua,
          "the home stays light in dark mode")
    check(!home.isNarrow && [home.importButton, home.folderButton, home.urlButton, home.signInButton].allSatisfy(inside),
          "a wide home shows every action inside the window")
    check(home.recentList.shownMessage?.contains("아직 최근 항목이 없습니다") == true, "no recent item says how to add one")
    check(home.serverList.shownMessage?.contains("로그인하면") == true && home.serverList.messageButton.title == "로그인…",
          "signed out, the server list asks to sign in")
    home.showSection(.recent)
    let copyID = String(repeating: "c", count: 32)
    controller.setRecent([RecentItem(id: copyID, title: "작업본", touched: Date()),
                          RecentItem(id: "url:https://example.com/d/", title: "🌐 웹 덱", touched: Date())])
    check(home.recentList.rows.map(\.badge) == ["작업본", "URL"] && home.recentList.rows[1].title == "웹 덱",
          "recent working copies and addresses are listed with their kind")
    check(!home.openRecentButton.isEnabled && !home.publishButton.isEnabled, "nothing to open or publish before a choice")
    home.recentList.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    check(home.openRecentButton.isEnabled && !home.publishButton.isEnabled, "an address opens again but is not published")
    home.recentList.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    check(home.publishButton.isEnabled, "a working copy can be published from the home")
    var reopened: [String] = [], published: [String] = []
    controller.onRecent = { reopened.append($0) }
    controller.onPublishCopy = { published.append($0) }
    home.openRecentButton.performClick(nil)
    home.publishButton.performClick(nil)
    check(reopened == [copyID] && published == [copyID] && controller.homeActions == 2,
          "the home opens and publishes the chosen working copy through the window's actions")
    // Renaming from the home and 내 발표자료 are the user's choice too: the launch restore then
    // leaves the home as it is (ImportController.restoreLast).
    var renamed: [String?] = []
    controller.onRenameCopy = { renamed.append($0) }
    home.renameRecentButton.performClick(nil)
    controller.myDecks(nil)
    check(renamed == [copyID] && controller.homeActions == 4,
          "renaming from the home and 내 발표자료 count as the user's choice (\(controller.homeActions))")
    controller.onRenameCopy = nil
    home.setBusy(true)
    check(!home.importButton.isEnabled && !home.publishButton.isEnabled && !home.openRecentButton.isEnabled,
          "while a deck opens, the home's actions wait")
    home.setBusy(false)
    controller.onRecent = nil
    controller.onPublishCopy = nil

    // Signed in: the server list loads for that account and empties at once on sign-out.
    let owner = IdClaims(sub: "home-u", name: "Owner", email: "o@example.com", groups: [], exp: Date().addingTimeInterval(3600))
    var fetched = 0
    controller.serverList.fetch = {
        fetched += 1
        return PublishDirectory(canPublish: true, decks: [PublishDirectory.Deck(slug: "intro", customer: nil, title: "소개", headRev: 2, owned: true, editable: true, takenDown: nil),
                PublishDirectory.Deck(slug: "plan", customer: "acme", title: "고객 계획", headRev: 1, owned: true, editable: true, takenDown: nil)])
    }
    controller.setAccount(.signedIn(owner))
    for _ in 0..<20 where home.serverList.rows.count < 2 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    check(fetched == 1 && home.serverList.rows.map(\.badge) == ["전체 공개", "고객 전용 · acme"] && home.serverList.shownMessage == nil,
          "signed in, the home lists the user's public and customer-only decks")
    check(home.signInButton.isHidden && !home.signOutButton.isHidden && home.accountLabel.stringValue == "Owner로 로그인됨",
          "the header names the account and offers sign-out")
    controller.setAccount(.signedIn(owner))
    check(fetched == 1, "a token refresh of the same account does not reload the list")
    home.audienceFilter.selectedSegment = HomeAudience.customer.rawValue
    home.reloadServer()
    check(home.serverList.rows.map(\.id) == ["acme/plan"], "the audience filter shows customer-only decks")
    home.showSection(.manage)
    home.serverList.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    var downloaded: [String] = []
    controller.onOpenServerDeck = { downloaded.append($0.slug) }
    home.openServerButton.performClick(nil)
    check(downloaded == ["plan"], "가져와서 열기 hands the chosen deck to the download flow")
    controller.onOpenServerDeck = nil
    // The search and audience belong to the account: a token refresh keeps them, another account
    // and signing out drop them.
    home.searchField.stringValue = "plan"
    home.reloadServer()
    controller.setAccount(.signedIn(owner))
    check(home.searchField.stringValue == "plan" && home.audienceFilter.selectedSegment == HomeAudience.customer.rawValue
          && home.serverList.rows.map(\.id) == ["acme/plan"], "a token refresh keeps the search and the audience filter")
    let second = IdClaims(sub: "home-u2", name: "Second", email: "s@example.com", groups: [], exp: Date().addingTimeInterval(3600))
    controller.setAccount(.signedIn(second))
    check(home.searchField.stringValue.isEmpty && home.audienceFilter.selectedSegment == HomeAudience.all.rawValue,
          "another account starts with no search and every audience")
    for _ in 0..<20 where home.serverList.rows.count < 2 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    check(home.serverList.rows.count == 2, "the other account's list is not filtered by the previous search")
    home.searchField.stringValue = "intro"
    home.audienceFilter.selectedSegment = HomeAudience.everyone.rawValue
    home.reloadServer()
    controller.setAccount(.signedOut)
    check(home.serverList.rows.isEmpty && controller.serverList.decks.isEmpty && !home.openServerButton.isEnabled,
          "signing out clears the server list at once")
    check(home.searchField.stringValue.isEmpty && home.audienceFilter.selectedSegment == HomeAudience.all.rawValue,
          "signing out drops the search and the audience filter")
    controller.serverList.fetch = nil

    // Narrow: the actions and the two lists stack inside the window, which keeps its size.
    func within(_ view: NSView, _ box: NSView) -> Bool {
        let frame = box.convert(view.bounds, from: view)
        return view.window != nil && frame.minX >= box.bounds.minX - 0.5 && frame.maxX <= box.bounds.maxX + 0.5
    }
    func settle(_ window: NSWindow?) {
        window?.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1)) // the home's overflow check runs after layout
        window?.contentView?.layoutSubtreeIfNeeded()
    }
    let actionsAndLists: [NSView] = [home.importButton, home.folderButton, home.urlButton, home.signInButton,
                                     home.sections, controller.sidebar.gallery, controller.sidebar.gallery.search]
    controller.window?.setContentSize(NSSize(width: 900, height: 640))
    settle(controller.window)
    check(near(controller.window?.contentLayoutRect.width ?? 0, 900), "the home never widens a 900-point window (\(controller.window?.contentLayoutRect.width ?? 0))")
    check(home.bounds.width >= 899 && actionsAndLists.allSatisfy { within($0, home) },
          "a narrow home stacks and keeps every action and list inside the window (\(home.bounds.width))")
    // The smallest content pane (420 points) on its own, signed in.
    let pane = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 560), styleMask: [.titled, .resizable],
                         backing: .buffered, defer: false)
    let alone = HomeView(frame: NSRect(x: 0, y: 0, width: 420, height: 560))
    pane.contentView = alone
    alone.setAccount(.signedIn(owner))
    alone.showSection(.manage)
    settle(pane)
    check(near(pane.contentLayoutRect.width, 420) && alone.isNarrow
          && ([alone.importButton, alone.folderButton, alone.urlButton, alone.signOutButton, alone.searchField,
               alone.audienceFilter, alone.openServerButton, alone.serverList] as [NSView]).allSatisfy { within($0, alone) },
          "a 420-point home stacks and keeps every control inside (\(pane.contentLayoutRect.width))")
    // With a deck open and the inspector shown, the hidden home does not widen the window either.
    let tiny = try! Deck(["id": String(repeating: "f", count: 32), "title": "t", "generation": String(repeating: "f", count: 32),
                          "entry": "/tmp/x/index.html", "editable": true, "version": 0,
                          "slides": [["title": "장", "body": "", "notes": ""]]])
    // At the window's minimum width (900) the narrowest sidebar (140), the stage (420), the open
    // inspector's controls and two dividers fit: opening the inspector widens nothing.
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: 900, height: 760), display: true)
    settle(controller.window)
    controller.show(tiny)
    let panes = { () -> String in
        let widths = controller.split.splitViewItems.map { $0.isCollapsed ? 0 : Int($0.viewController.view.frame.width) }
        return "window \(Int(controller.window?.contentLayoutRect.width ?? 0)), panes \(widths), inspector fits \(Int(controller.inspector.view.fittingSize.width)), home fits \(Int(home.fittingSize.width))"
    }
    controller.inspectorItem.isCollapsed = false
    settle(controller.window)
    print("     inspector open: \(panes())")
    check(controller.window?.minSize.width == 900, "the window's minimum width is 900")
    check(near(controller.window?.contentLayoutRect.width ?? 0, 900), "a deck with the inspector open keeps a 900-point window (\(panes()))")
    let stage = controller.contentItem.viewController.view.frame.width
    check(stage >= controller.contentItem.minimumThickness - 0.5 && home.fittingSize.width <= stage,
          "the hidden home needs less than the stage's width (\(panes()))")
    check(controller.inspector.narrowRows.isEmpty && controller.inspector.provider.frame.width >= 48
          && [controller.inspector.settingsButton, controller.inspector.animateButton, controller.inspector.suggestButton]
            .allSatisfy { $0.frame.width >= $0.intrinsicContentSize.width - 0.5 },
          "the open inspector's AI row keeps its buttons whole at 900 points (provider \(Int(controller.inspector.provider.frame.width)))")
    // Signed in while a deck shows: the list waits, without a spinner, and loads when the home shows.
    var later = 0
    controller.serverList.fetch = {
        later += 1
        return PublishDirectory(canPublish: true, decks: [PublishDirectory.Deck(slug: "intro", customer: nil, title: "소개", headRev: 2, owned: true, editable: true, takenDown: nil)])
    }
    let third = IdClaims(sub: "home-u3", name: "Third", email: "t@example.com", groups: [], exp: Date().addingTimeInterval(3600))
    controller.setAccount(.signedIn(third))
    check(later == 0 && controller.serverList.phase == .idle && home.serverList.messageButton.title == "불러오기"
          && home.serverList.shownMessage?.contains("아직 불러오지 않았습니다") == true,
          "signed in behind a deck, the list waits with no spinner")
    controller.inspectorItem.isCollapsed = true
    controller.show(nil)
    for _ in 0..<20 where home.serverList.rows.isEmpty { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    check(later == 1 && home.serverList.rows.map(\.id) == ["intro"], "showing the home loads the waiting list")
    controller.setAccount(.signedOut)
    controller.serverList.fetch = nil
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1600, height: 1000), display: true)
    settle(controller.window)
    check(!home.isNarrow && actionsAndLists.allSatisfy { within($0, home) }, "a wide window lays the lists side by side again")

    // 홈으로: closing a deck shows the home and clears the deck's views; refused while busy.
    let leaving = MainWindowController()
    leaving.show(try! Deck(["id": String(repeating: "d", count: 32), "title": "닫을 덱", "generation": String(repeating: "e", count: 32),
                            "entry": "/tmp/x/index.html", "editable": true, "version": 0,
                            "slides": (1...2).map { ["title": "장 \($0)", "body": "", "notes": ""] }]))
    leaving.showSlide(1)
    check(leaving.canGoHome && !leaving.isShowingEmptyState, "a deck that is not busy can go home")
    leaving.platformBusy = { true }
    check(!leaving.canGoHome, "no home while a platform request runs")
    leaving.platformBusy = nil
    leaving.inspector.busy = true
    check(!leaving.canGoHome, "no home while a save or open runs")
    leaving.inspector.busy = false
    var workspaceReads = 0
    leaving.serverList.fetch = {
        workspaceReads += 1
        return PublishDirectory(canPublish: true, decks: [PublishDirectory.Deck(slug: "intro", customer: nil, title: "소개", headRev: 2, owned: true, editable: true, takenDown: nil)])
    }
    let leaver = IdClaims(sub: "home-leaver", name: "Leaver", email: "l@example.com", groups: [], exp: Date().addingTimeInterval(3600))
    leaving.setAccount(.signedIn(leaver))
    let spin = { (until: () -> Bool) in
        for _ in 0..<20 where !until() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }
    check(workspaceReads == 0, "signed in behind a deck, no workspace read yet")
    leaving.closeDeck()
    spin { workspaceReads >= 1 && leaving.serverList.phase == .loaded }
    check(workspaceReads == 1 && leaving.home.serverList.rows.map(\.id) == ["intro"], "going home reads the server list once (\(workspaceReads))")
    leaving.show(nil)
    spin { false }
    check(workspaceReads == 1, "showing the home again asks nothing more (\(workspaceReads))")
    leaving.home.refreshButton.performClick(nil)
    spin { workspaceReads >= 2 && leaving.serverList.phase == .loaded }
    check(workspaceReads == 2, "새로고침 asks again (\(workspaceReads))")
    leaving.setAccount(.signedIn(leaver))
    spin { false }
    check(workspaceReads == 2, "a token refresh asks nothing more (\(workspaceReads))")
    leaving.setAccount(.signedIn(IdClaims(sub: "home-leaver-2", name: "Other", email: "o2@example.com", groups: [], exp: Date().addingTimeInterval(3600))))
    spin { workspaceReads >= 3 && leaving.serverList.phase == .loaded }
    check(workspaceReads == 3, "another account asks once for its own list (\(workspaceReads))")
    leaving.setAccount(.signedOut)
    leaving.serverList.fetch = nil
    check(leaving.isShowingEmptyState && leaving.deck == nil && leaving.sidebar.table.numberOfRows == 0
          && leaving.inspector.buffer == nil && !leaving.hasUnsavedEdits && leaving.window?.title == "Slidory",
          "going home closes the deck and empties the sidebar and inspector")
    check(!leaving.canGoHome, "the home itself has no home action")
    let homeItem = MainMenu.build().items.first { $0.title == "파일" }?.submenu?.items.first
    check(homeItem?.action == #selector(DeckActions.goHome(_:)) && homeItem?.keyEquivalent == "H",
          "파일 ▸ 홈으로 (⇧⌘H) comes first")
    check(leaving.toolbar.toolbarDefaultItemIdentifiers(leaving.toolbar.toolbar).contains(.home), "the toolbar has 홈")

    let status = StatusBar()
    status.update(deck: nil, edited: false, position: 0)
    check(status.pill.isHidden, "no deck, no state pill")

    // Sidebar: one numbered row per slide, placeholders until images arrive, selection both ways.
    let sample = try! Deck(["id": String(repeating: "a", count: 32), "title": "t", "generation": String(repeating: "b", count: 32),
                            "entry": "/tmp/x/index.html", "editable": true, "version": 0,
                            "slides": (1...3).map { ["title": "장 \($0)", "body": "", "notes": ""] }])
    let list = SidebarViewController()
    list.view.frame = NSRect(x: 0, y: 0, width: 200, height: 600)
    var picked: [Int] = []
    list.onSelect = { picked.append($0) }
    list.load(sample)
    check(list.table.numberOfRows == 3, "one sidebar row per slide")
    check(list.image(at: 1) == nil, "rows show a placeholder before their thumbnail")
    list.setImage(NSImage(size: NSSize(width: 320, height: 180)), at: 1)
    check(list.image(at: 1) != nil, "a thumbnail lands in its row")
    list.select(2)
    check(list.table.selectedRow == 2 && picked.isEmpty, "select(_:) moves the selection without calling back")
    list.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    check(picked == [0], "choosing a row calls onSelect")

    // Stage: the slide keeps 16:9 inside the stage, centred, with an inset.
    let wide = fitted(aspect: NSSize(width: 16, height: 9), in: NSRect(x: 0, y: 0, width: 1000, height: 800), inset: 24)
    check(near(wide.width, 952) && near(wide.height, 535.5) && near(wide.midX, 500) && near(wide.midY, 400),
          "a tall stage fits the slide to its width (\(wide))")
    let narrow = fitted(aspect: NSSize(width: 16, height: 9), in: NSRect(x: 0, y: 0, width: 400, height: 800), inset: 24)
    check(near(narrow.width, 352) && near(narrow.height, 198), "a narrow stage fits too (\(narrow.size))")
    let flat = fitted(aspect: NSSize(width: 16, height: 9), in: NSRect(x: 0, y: 0, width: 1600, height: 400), inset: 24)
    check(near(flat.height, 352) && near(flat.width, 625.78), "a flat stage fits the slide to its height (\(flat.size))")

    // Stage | notes: the divider moves and is remembered for the next window.
    UserDefaults.standard.removeObject(forKey: "NSSplitView Subview Frames remarp.main.stage")
    let one = MainWindowController()
    one.window?.setFrame(NSRect(x: 0, y: 0, width: 1600, height: 1000), display: true)
    one.show(sample)
    one.window?.contentView?.layoutSubtreeIfNeeded()
    let rows = one.stageSplit
    check(rows.frame.height > 600, "stage and notes fill the deck area (\(Int(rows.frame.height)))")
    rows.setPosition(520, ofDividerAt: 0)
    one.window?.contentView?.layoutSubtreeIfNeeded()
    check(near(rows.arrangedSubviews[0].frame.height, 520), "the stage/notes divider moves")
    // NSSplitView autosaves asynchronously. Wait for the moved frame before restoring it.
    let deadline = Date().addingTimeInterval(3)
    while Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let frames = UserDefaults.standard.stringArray(forKey: "NSSplitView Subview Frames remarp.main.stage")
        if frames?.first?.contains("520") == true { break }
    }
    let two = MainWindowController()
    two.window?.setFrame(NSRect(x: 0, y: 0, width: 1600, height: 1000), display: true)
    two.show(sample)
    two.window?.contentView?.layoutSubtreeIfNeeded()
    check(near(two.stageSplit.arrangedSubviews[0].frame.height, 520, 2), "the divider position is remembered (\(two.stageSplit.arrangedSubviews[0].frame.height))")
    check(one.notesPane.sizeLabel.stringValue == "\(Settings.noteSize)px", "the notes pane shows the note size")

    // Editing: what counts as an unsaved edit, and what the size field accepts.
    var sized = sample
    sized.sizes = ["1": 30, "all": 24]
    var buffer = EditBuffer(deck: sized, index: 1)
    check(!buffer.isEdited && buffer.size == "30", "a fresh buffer is not edited and shows the slide's size")
    buffer.notes = "새 노트"
    check(buffer.isEdited, "changing notes is an edit")
    buffer = EditBuffer(deck: sized, index: 1)
    buffer.allSlides = true
    check(buffer.size == "24" && !buffer.isEdited, "switching to the whole deck shows the deck size, not an edit")
    for (value, ok) in [("9", false), ("abc", false), ("97", false), ("", true), ("30", true), ("10", true), ("96", true)] {
        buffer.size = value
        check((buffer.validationError() == nil) == ok, "size \"\(value)\" is \(ok ? "accepted" : "refused")")
    }
    buffer.size = "9"
    check(buffer.validationError() == "글자 크기는 10~96px 사이의 정수입니다.", "the size message matches")

    // A presentation-only deck cannot be edited.
    var readOnly = sample
    readOnly.editable = false
    let inspector = InspectorViewController()
    inspector.load(EditBuffer(deck: readOnly, index: 0), editable: false)
    check(!inspector.saveButton.isEnabled && !inspector.suggestButton.isEnabled && !inspector.animateButton.isEnabled,
          "Save, Suggest and Animate are off for a presentation-only deck")
    check(!inspector.source.isEditable && !inspector.notes.isEditable, "its text is read-only")
    let viewer = MainWindowController()
    viewer.show(readOnly)
    check(viewer.toolbar.editorItem?.isEnabled == false, "the toolbar Edit item is off")
    check(viewer.toolbar.editorItem?.toolTip == "발표 전용 덱입니다. 원본(.md)이나 프로젝트 폴더를 가져오면 편집할 수 있습니다.",
          "its tooltip says how to edit")
    let writer = MainWindowController()
    writer.show(sample)
    writer.showSlide(1)
    check(writer.inspector.buffer?.index == 1 && !writer.hasUnsavedEdits, "the inspector follows the slide with no edits")
    writer.inspector.notes.string = "바뀐 노트"
    writer.inspector.textDidChange(Notification(name: NSText.didChangeNotification, object: writer.inspector.notes))
    check(writer.hasUnsavedEdits && writer.status.info.stringValue.hasSuffix("편집됨"), "typing marks the deck edited")

    // Final review fixes. Dialogs are answered by the check instead of shown.
    var asked: [String] = []
    Dialogs.answer = { title in asked.append(title); return false }

    // (3) Toolbar validation must not switch Edit back on for a presentation-only deck.
    viewer.window?.toolbar?.validateVisibleItems()
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    check(viewer.toolbar.editorItem?.isEnabled == false, "Edit stays off after toolbar validation")
    let idle = MainWindowController()
    idle.window?.toolbar?.validateVisibleItems()
    let presentItem = idle.window?.toolbar?.items.first { $0.itemIdentifier == .present }
    check(presentItem?.isEnabled == false, "Present is off with no deck")
    for width in [CGFloat(760), 1600, 760] {
        idle.window?.setContentSize(NSSize(width: width, height: 740))
        idle.window?.contentView?.layoutSubtreeIfNeeded()
        for deck in [sample, nil] {
            idle.show(deck)
            idle.window?.toolbar?.validateVisibleItems()
            for id in [NSToolbarItem.Identifier.present, .publishDeck] {
                let item = idle.window?.toolbar?.items.first { $0.itemIdentifier == id }
                check(item?.isEnabled == (deck != nil), "\(id.rawValue) follows deck availability at width \(width)")
            }
        }
    }

    // (2) A suggestion applies only to the slide it was asked for.
    writer.showSlide(1)
    let ask = writer.suggestionTarget(toNotes: true)
    writer.showSlide(0)
    let before = writer.inspector.notes.string
    check(!writer.apply(ask, text: "다른 장의 제안"), "a suggestion for another slide is refused")
    check(writer.inspector.notes.string == before, "the current slide's notes are untouched")
    writer.showSlide(1)
    check(writer.apply(ask, text: "제안된 노트") && writer.inspector.notes.string == "제안된 노트", "it applies to its own slide")
    writer.revertEdits()
    writer.suggesting = true
    writer.showSlide(0)
    check(!writer.inspector.suggestButton.isEnabled && !writer.inspector.animateButton.isEnabled,
          "Suggest and Animate stay off while a suggestion is running")
    writer.suggesting = false

    // (5) An invalid text size can be discarded, so quitting is never blocked.
    writer.showSlide(1)
    writer.inspector.sizeField.stringValue = "9"
    writer.inspector.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    Dialogs.answer = { title in asked.append(title); return true } // choose "discard"
    var discarded: Bool?
    Task { discarded = await writer.saveIfNeeded() }
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    check(discarded == true && !writer.hasUnsavedEdits, "an invalid size can be discarded")

    // (4) Present twice in a row starts one attempt, not two.
    Dialogs.answer = { title in asked.append(title); return false }
    asked = []
    let twice = MainWindowController()
    twice.show(sample)
    twice.present(nil)
    twice.present(nil)
    RunLoop.main.run(until: Date().addingTimeInterval(1.5))
    check(asked.filter { $0.contains("발표") }.count == 1, "a double Present makes one attempt (\(asked))")

    // Drag and drop: what a drop opens, and who receives it.
    let dir = FileManager.default.temporaryDirectory
    check(ImportController.dropTarget([dir.appendingPathComponent("deck.html")]) == dir.appendingPathComponent("deck.html"), "a dropped .html opens")
    check(ImportController.dropTarget([dir.appendingPathComponent("a.txt"), dir.appendingPathComponent("b.remarp.md")])?.lastPathComponent == "b.remarp.md",
          "the first openable file of a drop is used")
    check(ImportController.dropTarget([dir]) == dir, "a dropped folder opens as a project")
    check(ImportController.dropTarget([URL(string: "https://example.com/deck.html")!])?.scheme == "https", "a dropped web link opens as a URL")
    check(ImportController.dropTarget([dir.appendingPathComponent("photo.png"), URL(string: "ftp://x/y")!]) == nil, "nothing else is accepted")
    let dropWindow = MainWindowController()
    check(dropWindow.window is MainWindow && MainWindow.dragTypes.contains(.fileURL) && MainWindow.dragTypes.contains(.URL),
          "the main window accepts files and links")
    check(dropWindow.stage.deckView.registeredDraggedTypes.isEmpty && dropWindow.notesPane.notes.registeredDraggedTypes.isEmpty,
          "the deck and notes views leave drops to the window")

    // Presenter window: both dividers, pen strokes on the preview, notes that follow ↓.
    for name in ["remarp.presenter.split", "remarp.presenter.previews"] {
        UserDefaults.standard.removeObject(forKey: "NSSplitView Subview Frames \(name)")
    }
    let session = PresentationController(entry: URL(fileURLWithPath: "/tmp/a/b/public/index.html"),
                                         address: URL(string: "about:blank")!, slides: []) {}
    // Where the windows go. One display starts swapped, on the audience screen; P or 화면 맞바꾸기
    // flips it to a rehearsal, the presenter view alone, and back.
    typealias P = PresentationController
    check(P.plan(external: true, presenter: true, swap: false) == .split, "two displays: presenter and audience apart")
    check(P.plan(external: true, presenter: false, swap: false) == .audience, "two displays, presenter off: audience only")
    check(P.plan(external: false, presenter: true, swap: false) == .rehearsal, "one display, not swapped: the presenter view is shown")
    check(P.plan(external: false, presenter: true, swap: true) == .audience, "one display, swapped (the start): the audience screen")
    check(P.plan(external: false, presenter: false, swap: false) == .audience, "one display, presenter off: audience only")
    check(P.plan(external: false, presenter: true, swap: false, windows: true) == .windows &&
          P.plan(external: false, presenter: false, swap: false, windows: true) == .windows,
          "one display, two windows: the slide keeps its window with or without the notes")
    check(P.plan(external: true, presenter: true, swap: false, windows: true) == .split &&
          P.plan(external: true, presenter: false, swap: false, windows: true) == .audience,
          "two displays place the windows the same way in the two-window mode")
    // Two windows on one display: 16:9 beside the notes, nothing overlapping or off the display.
    do {
        let defaults = UserDefaults.standard, saved = defaults.object(forKey: WindowPair.key)
        defer { defaults.set(saved, forKey: WindowPair.key) }
        defaults.removeObject(forKey: WindowPair.key)
        let bar = NSWindow.frameRect(forContentRect: .zero, styleMask: AudienceWindow.windowStyle).height
        for area in [NSRect(x: 0, y: 0, width: 1024, height: 743), NSRect(x: 100, y: 0, width: 924, height: 743), NSRect(x: 0, y: 70, width: 1440, height: 805),
                     NSRect(x: 80, y: 0, width: 1840, height: 1055), NSRect(x: -3440, y: 200, width: 3440, height: 1415)] {
            let (slide, notes) = WindowPair.frames(in: area)
            let wide = near(slide.width * 9 / 16, slide.height - bar)
            check(wide && area.contains(slide) && area.contains(notes) && !slide.intersects(notes) && notes.width >= 640, "two windows fit \(area.size): slide \(slide), notes \(notes)")
            let (other, moved) = WindowPair.exchanged((slide, notes))
            check(other.size == slide.size && moved.size == notes.size && other.minX > moved.minX && area.contains(other) &&
                  area.contains(moved) && !other.intersects(moved) && WindowPair.exchanged((other, moved)) == (slide, notes),
                  "exchanging the two windows changes their sides, and back")
        }
        let area = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let chosen = (slide: NSRect(x: 40, y: 300, width: 640, height: 388), notes: NSRect(x: 700, y: 40, width: 700, height: 600))
        WindowPair.save(chosen, in: area)
        check(WindowPair.frames(in: area) == chosen, "frames the presenter chose are remembered")
        let small = NSRect(x: 0, y: 0, width: 1024, height: 743)
        check(WindowPair.frames(in: small) == WindowPair.standard(in: small), "remembered frames that leave a smaller display are not used")
        WindowPair.save(chosen, in: small)
        check(WindowPair.frames(in: area) == chosen, "frames off a changed display keep the remembered ones")
        WindowPair.save(WindowPair.standard(in: area), in: area)
        check(defaults.object(forKey: WindowPair.key) == nil, "the standard frames are not remembered")
    }
    // 발표 방식: the third mode keeps the presenter on, and 발표자 화면 사용 comes back to it.
    do {
        let defaults = UserDefaults.standard, keys = ["presenterOff", "presenterWindows"]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        keys.forEach { defaults.removeObject(forKey: $0) }
        let first = MainToolbar()
        check(first.presenterMode.numberOfItems == 3 && first.presenterEnabled && !first.twoWindows, "automatic mode is the default")
        first.presenterMode.selectItem(at: 2); first.modeChanged()
        check(first.presenterEnabled && first.twoWindows && MainToolbar().twoWindows, "two windows is remembered")
        first.togglePresenter()
        check(!first.presenterEnabled && !first.twoWindows && !MainToolbar().presenterEnabled, "발표자 화면 사용 turns the presenter off")
        first.togglePresenter()
        check(first.twoWindows && MainToolbar().twoWindows, "and returns to two windows")
        first.presenterMode.selectItem(at: 0); first.modeChanged()
        check(first.presenterEnabled && !MainToolbar().twoWindows, "automatic mode is remembered again")
        keys.forEach { defaults.removeObject(forKey: $0) }
        defaults.set(true, forKey: "presenterOff")
        check(!MainToolbar().presenterEnabled, "전체 화면만 saved by an earlier version stays")
    }
    // Mirroring: the built-in display is 1, projectors are 2 and 3. `copies` maps a copy to its source.
    func reader(_ copies: [CGDirectDisplayID: CGDirectDisplayID], inSet: Set<CGDirectDisplayID>? = nil) -> DisplayReader {
        let set = inSet ?? Set(copies.keys).union(copies.values)
        return DisplayReader(isBuiltin: { $0 == 1 }, isInMirrorSet: { set.contains($0) },
                             source: { copies[$0] ?? kCGNullDirectDisplay }, online: { [1, 2, 3] })
    }
    func roles(_ r: DisplayReader, _ ids: [CGDirectDisplayID]) -> [Int?] { r.roles(ids).map { [$0.home, $0.external] } ?? [] }
    check(roles(reader([:]), []) == [] && roles(reader([:]), [1]) == [0, nil] && !reader([:]).isMirrored(1),
          "one display: the slide and the notes share it, and it is private")
    check(roles(reader([:]), [2, 1]) == [1, 0], "two displays: the slide goes to the projector")
    check(roles(reader([2: 1]), [1]) == [0, nil] && reader([2: 1]).isMirrored(1), "a projector copies the Mac: one mirrored display")
    check(roles(reader([1: 2]), [2]) == [0, nil] && reader([1: 2]).isMirrored(2), "the Mac copies a projector: one mirrored display")
    check(reader([2: 1], inSet: []).isMirrored(1), "a copy alone is enough to call the source mirrored")
    check(roles(reader([2: 1]), [1, 2]) == [0, nil], "a listed copy of the Mac's display is not a second display")
    check(roles(reader([3: 2]), [1, 2]) == [0, 1] && !reader([3: 2]).isMirrored(1),
          "two projectors that mirror each other show the slide, and the Mac keeps the notes")
    check(roles(reader([2: 1]), [1, 3]) == [0, 1] && reader([2: 1]).isMirrored(1), "a mirrored Mac beside a separate display")
    let window = session.presenter
    window.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: true)
    window.orderBack(nil)
    func relayout() { window.contentView!.layoutSubtreeIfNeeded() }
    relayout()
    let all = splitViews(in: window.contentView!)
    guard let rows = all.first(where: { !$0.isVertical }), let sides = all.first(where: { $0.isVertical }) else {
        print("FAIL missing split views (\(all.count))"); exit(1)
    }
    check(rows.frame.height > 500, "slides/notes split fills the window (\(Int(rows.frame.height)))")
    // Nothing saved yet: the next slide and the notes start with real room.
    session.applyDefaultDividers(); relayout()
    let firstLeft = sides.arrangedSubviews[0].frame.width, firstTop = rows.arrangedSubviews[0].frame.height
    check(abs(firstLeft / sides.frame.width - 0.62) < 0.03, "current/next start at about 62:38 (\(Int(firstLeft)) of \(Int(sides.frame.width)))")
    check(abs(firstTop / rows.frame.height - 0.6) < 0.03, "slides/notes start at about 60:40 (\(Int(firstTop)) of \(Int(rows.frame.height)))")
    for target in [CGFloat(150), rows.frame.height - 150] {
        rows.setPosition(target, ofDividerAt: 0); relayout()
        let top = rows.arrangedSubviews[0].frame.height
        check(abs(top - target) <= 1, "slides/notes divider at \(Int(target)) -> \(Int(top))")
    }
    rows.setPosition(rows.frame.height - 150, ofDividerAt: 0); relayout()
    for target in [CGFloat(300), sides.frame.width - 300] {
        sides.setPosition(target, ofDividerAt: 0); relayout()
        let left = sides.arrangedSubviews[0].frame.width
        check(abs(left - target) <= 1, "current/next divider at \(Int(target)) -> \(Int(left))")
    }

    // Beside the slide on a small display the window is 640 wide: its rows must not push it wider.
    func shown(_ view: NSView) -> [NSView] {
        view.subviews.filter { !$0.isHidden }.flatMap { [$0] + shown($0) }
    }
    session.flashCue(String(repeating: "긴 안내 ", count: 30))
    window.setFrame(NSRect(x: 0, y: 0, width: 640, height: 600), display: true); relayout()
    let bounds = window.contentView!.bounds
    let controls = shown(window.contentView!).filter { $0 is NSButton || $0 is NSSegmentedControl }
    let outside = controls.filter { !bounds.insetBy(dx: -1, dy: -1).contains($0.convert($0.bounds, to: nil)) }
    let titles = controls.compactMap { ($0 as? NSButton)?.title }
    let squeezed = controls.filter { $0.frame.width < $0.intrinsicContentSize.width - 1 }
    check(near(window.frame.width, 640) && near(bounds.width, 640) && outside.isEmpty && squeezed.isEmpty,
          "the presenter window stays 640 wide with its controls whole and inside " +
          "(\(window.frame.width), content \(bounds.width), outside \(outside.count), squeezed \(squeezed.count))")
    check(["이전", "다음", "화면 맞바꾸기", "발표 종료"].allSatisfy(titles.contains), "and keeps its main buttons (\(titles))")
    window.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: true); relayout()
    let restored = shown(window.contentView!).compactMap { ($0 as? NSButton)?.title }
    check(["화면 가리기 (B)", "덱 메뉴 숨김 (⌘F)", "모두 지우기"].allSatisfy(restored.contains), "a wide window shows every button again")

    // A stroke on the current-slide preview becomes pen calls in 0..1 of the snapshot.
    let pad = session.current
    pad.image = NSImage(size: NSSize(width: 1600, height: 900), flipped: false) { r in NSColor.gray.setFill(); r.fill(); return true }
    var calls: [(String, CGFloat, CGFloat)] = []
    pad.onPen = { calls.append(($0, $1, $2)) }
    @MainActor func mouse(_ type: NSEvent.EventType, _ fx: CGFloat, _ fy: CGFloat) -> NSEvent {
        let r = pad.imageRect // flipped: fy from the top
        let inWindow = pad.convert(NSPoint(x: r.minX + fx * r.width, y: r.minY + fy * r.height), to: nil)
        return NSEvent.mouseEvent(with: type, location: inWindow, modifierFlags: [], timestamp: 0,
                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    pad.mouseDown(with: mouse(.leftMouseDown, 0.25, 0.25))
    check(calls.isEmpty, "with the pen off, a click sends nothing")
    pad.penOn = true
    pad.mouseDown(with: mouse(.leftMouseDown, 0.25, 0.25))
    pad.mouseDragged(with: mouse(.leftMouseDragged, 0.5, 0.5))
    pad.mouseUp(with: mouse(.leftMouseUp, 0.75, 0.6))
    let shape = calls.map { "\($0.0)(\(String(format: "%.2f", $0.1)),\(String(format: "%.2f", $0.2)))" }
    print("     pen calls:", shape.joined(separator: " "))
    check(calls.map { $0.0 } == ["down", "move", "up"], "down, move and up reach the pen")
    check(calls.count == 3 && abs(calls[0].1 - 0.25) < 0.01 && abs(calls[0].2 - 0.25) < 0.01 &&
          abs(calls[2].1 - 0.75) < 0.01 && abs(calls[2].2 - 0.6) < 0.01, "points are fractions of the snapshot, y from the top")
    // On a live preview (a rehearsal on one display) no snapshot replaces the local stroke, so it
    // clears itself shortly after the mouse goes up.
    let live = NSView()
    pad.showLive(live)
    pad.mouseDown(with: mouse(.leftMouseDown, 0.3, 0.3))
    pad.mouseDragged(with: mouse(.leftMouseDragged, 0.4, 0.4))
    pad.mouseUp(with: mouse(.leftMouseUp, 0.5, 0.5))
    check(pad.hasLocalStroke, "a stroke on the live preview shows at once")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
        check(!pad.hasLocalStroke, "and clears itself without a snapshot")
        pad.showLive(nil); live.removeFromSuperview()
    }
    // Notes follow ↓: rendered deck notes (NOTES_HTML, from PresenterCheck) or a fixture in the
    // deck renderer's shape. Three ↓ marks; the slide has two steps.
    let mark = "<span class=\"fsi-step-mark\">↓</span>"
    let fixture = "<div class=\"fsi-notes-lead\">🎬 [2min]</div>세 단계로 일해요.\(mark)<br>먼저 접수.\(mark)<br>" +
        "다음은 분류.\(mark)<br>마지막은 배송.<div class=\"fsi-notes-meta\">[요약]<br>• 요약</div>"
    let html = ProcessInfo.processInfo.environment["NOTES_HTML"].flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? fixture
    let notes = NotesView(); notes.frame = NSRect(x: 0, y: 0, width: 500, height: 120)
    window.contentView!.addSubview(notes)
    func lit(_ done: @escaping (String) -> Void) {
        notes.evaluateJavaScript("Array.from(document.querySelectorAll('mark.rp-now')).map(m => m.textContent).join('|')") { v, _ in done(v as? String ?? "?") }
    }
    let cases: [(Int?, Bool, String, String)] = [
        (0, false, "세 단계", "step 0 lights the intro"),
        (1, false, "먼저 접수", "step 1 lights the text after the first ↓"),
        (2, true, "다음은 분류", "the last step lights the rest, including what follows the extra ↓"),
    ]
    func run(_ i: Int) {
        guard i < cases.count else {
            notes.follow(nil, last: false)
            lit { v in
                check(v.isEmpty, "nil clears the highlight")
                // Notes the deck renders itself mark ↓ but leave the [요약] layer unclassed.
                let badge = "<span class=\"rp-step-mark\">↓</span>"
                notes.show("먼저 접수.\(badge)<br>마지막은 배송.<br>[요약]<br>• 접수와 배송", size: 20)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    notes.follow(1, last: true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        lit { v in
                            check(v.contains("마지막은 배송") && !v.contains("[요약]") && !v.contains("접수와 배송"),
                                  "the last step stops before an unclassed [요약] layer (\(v.prefix(60)))")
                            // The schema's order: [요약] and its bullets first, then the script.
                            notes.show("[요약] <strong>접수</strong>와 배송<br>• 핵심 두 가지<br>세 단계로 일해요.\(badge)<br>" +
                                       "먼저 접수.\(badge)<br>마지막은 배송.", size: 20)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                                notes.follow(0, last: false)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                    lit { first in
                                        check(first.contains("세 단계로") && !first.contains("요약") && !first.contains("접수와") &&
                                              !first.contains("핵심"), "step 0 skips a leading [요약] layer (\(first.prefix(60)))")
                                        notes.follow(2, last: true)
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                            lit { final in
                                                check(final.contains("마지막은 배송") && !final.contains("요약") && !final.contains("핵심"),
                                                      "the last step lights the rest when [요약] comes first (\(final.prefix(60)))")
                                                // A blank line ends the meta layer, so a spoken bullet after it is script.
                                                notes.show("[요약]<br>• 요점<br><br>• 말할 것\(badge)<br>다음.", size: 20)
                                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                                                    notes.follow(0, last: false)
                                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                                        lit { v in
                                                            check(v.contains("말할 것") && !v.contains("요점"),
                                                                  "a blank line ends the [요약] layer (\(v.prefix(60)))")
                                                            // A classed meta block first: the line after it is script.
                                                            notes.show("<div class=\"fsi-notes-meta\">[요약]<br>• 요점</div>첫 줄.\(badge)<br>다음.", size: 20)
                                                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                                                                notes.follow(0, last: false)
                                                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                                                    lit { w in
                                                                        check(w.contains("첫 줄") && !w.contains("요점"),
                                                                              "the line after a leading classed meta block is script (\(w.prefix(60)))")
                                                                        print(failures == 0 ? "PASS" : "FAILED \(failures)"); exit(failures == 0 ? 0 : 1)
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            return
        }
        let (step, last, want, what) = cases[i]
        notes.follow(step, last: last)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            lit { v in
                print("     step \(step.map(String.init) ?? "nil") last=\(last): \(v.prefix(90))")
                var ok = v.contains(want) && !v.contains("[요약]") && !v.contains("🎬")
                if i == 2 && html == fixture { ok = ok && v.contains("마지막은 배송") }
                if i == 0 && html == fixture { ok = ok && !v.contains("먼저") }
                check(ok, what); run(i + 1)
            }
        }
    }
    notes.show(html, size: 20)
    // Start once the notes page has loaded: a slow runner can take more than a second.
    func whenLoaded(_ tries: Int) {
        notes.evaluateJavaScript("document.querySelectorAll('.rp-step-mark, .fsi-step-mark').length") { v, _ in
            if (v as? Int ?? 0) > 0 || tries == 0 { run(0) } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { whenLoaded(tries - 1) }
            }
        }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { whenLoaded(50) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { print("FAIL timeout"); exit(1) }
    NSApplication.shared.run()
}
