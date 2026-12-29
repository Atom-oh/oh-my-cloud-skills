// The home as AppKit draws it: each state composited from the window's own views into a PNG, with
// the measurements beside it. AppKit only, no network, no deck. Run by scripts/check.sh:
//   home-check <evidence dir>
import AppKit
import QuartzCore

private final class MemoryNoteStore: NoteOverrideStore {
    private var values: [String: Any] = [:]
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values.removeValue(forKey: key) }
}

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

// Run twice in separate test processes. Only a fresh defaults suite crosses the exit.
@MainActor func checkRelaunch(write: Bool, suite: String) {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let gallery = HomeGallery()
    let list = HomeServerList()
    gallery.serverList = list
    gallery.disclosureDefaults = UserDefaults(suiteName: suite)!
    defer {
        if !write { gallery.disclosureDefaults.removePersistentDomain(forName: suite) }
    }
    let base = URL(string: "https://fixture.example.test/")!
    let catalog = Data(#"[{"slug":"deck","title":"Fixture","entry":"index.html"}]"#.utf8)
    let groups: [String?] = [nil, "coupang", "hana"]
    let rows = groups.flatMap { try! HomePublication.decode(catalog, customer: $0, base: base) }
    gallery.fetch = { append, _ in append(write ? rows : Array(rows.reversed())); return true }
    gallery.render = { _ in HomeCover(image: nil, author: nil) }
    @MainActor func load(_ user: String) {
        gallery.reset()
        list.accountChanged(.signedIn(IdClaims(sub: user, name: "Fixture", email: "", groups: [],
                                              exp: Date().addingTimeInterval(3600))))
        gallery.reload()
        for _ in 0..<60 where gallery.rows.count != 3 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        check(gallery.rows.count == 3, "relaunch loads only the synthetic catalog")
    }
    guard rows.count == 3 else { check(false, "fixture contains three groups"); return }
    load("first")
    if write {
        for title in ["전체 공개", "coupang"] {
            guard let row = gallery.entries.firstIndex(where: { $0.heading?.title == title }) else {
                check(false, "found \(title) for disclosure")
                return
            }
            _ = gallery.table.onHeadingClick?(row)
        }
        check(gallery.disclosureDefaults.synchronize(), "flush the isolated defaults before exiting the fixture")
    }
    check(gallery.entries.compactMap { $0.item } == [rows[2]] && gallery.selected == nil,
          "relaunch keeps public and coupang folded and hana expanded")
    if !write {
        load("second")
        check(gallery.entries.compactMap { $0.item }.count == 3, "another account starts with all groups expanded")
    }
}

if CommandLine.arguments.count == 3, ["--write-folders", "--read-folders"].contains(CommandLine.arguments[1]),
   let id = UUID(uuidString: CommandLine.arguments[2]) {
    MainActor.assumeIsolated {
        checkRelaunch(write: CommandLine.arguments[1] == "--write-folders", suite: "dev.remarp.check.folders." + id.uuidString)
    }
    exit(failures == 0 ? 0 : 1)
}

if CommandLine.arguments.count >= 4, CommandLine.arguments[1] == "--covers", ["cold", "warm"].contains(CommandLine.arguments[2]) {
    let arguments = CommandLine.arguments
    MainActor.assumeIsolated {
        checkCoverCache(phase: arguments[2], directory: URL(fileURLWithPath: arguments[3], isDirectory: true),
                        evidence: arguments.count > 4 ? URL(fileURLWithPath: arguments[4], isDirectory: true) : nil)
    }
    print(failures == 0 ? "HomeCheckCovers \(arguments[2]) PASS" : "HomeCheckCovers \(arguments[2]): \(failures) failed")
    exit(failures == 0 ? 0 : 1)
}

guard CommandLine.arguments.count > 1 else {
    print("usage: home-check <evidence dir>")
    exit(2)
}
let evidence = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try? FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.finishLaunching()
    NoteOverrides.store = MemoryNoteStore()
    let controller = MainWindowController(rememberLayout: false)
    let disclosureSuite = "home-disclosure-" + UUID().uuidString
    controller.sidebar.gallery.disclosureDefaults = UserDefaults(suiteName: disclosureSuite)!
    defer { UserDefaults.standard.removePersistentDomain(forName: disclosureSuite) }
    check(controller.window?.frameAutosaveName == "" && controller.split.splitView.autosaveName == nil
          && controller.stageSplit.autosaveName == nil && controller.window?.isRestorable == false,
          "HomeCheck does not restore or save the window or split views")

    // AppKit sets isSelected before columns exist. A reused cell must take its new row's
    // selection on attachment and stop following the previous row once removed.
    let row = HomeRowView()
    row.isSelected = true
    let cell = HomeRowCell()
    row.addSubview(cell)
    check(cell.title.textColor == HomeTheme.selectionText, "a late cell inherits selection")
    cell.removeFromSuperview()
    let otherRow = HomeRowView()
    otherRow.addSubview(cell)
    check(cell.title.textColor == HomeTheme.textPrimary, "reuse clears the old selection")
    otherRow.isSelected = true
    row.isSelected = false
    check(cell.title.textColor == HomeTheme.selectionText, "only the attached row updates a reused cell")
    cell.removeFromSuperview()
    let home = controller.home
    var log: [String: Any] = [:]

    @MainActor func settle() {
        for _ in 0..<3 {
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            controller.window?.displayIfNeeded()
            CATransaction.flush()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1)) // the home's overflow check runs after layout
        }
    }
    @MainActor func activateWindow() {
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // This command-line check normally pumps just the run loop. Dispatch AppKit activation
        // events as well, so the synthetic mouse down reaches the key window as a selection.
        let deadline = Date().addingTimeInterval(5)
        while (!app.isActive || controller.window?.isKeyWindow != true) && Date() < deadline {
            if let event = app.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) {
                app.sendEvent(event)
            }
        }
    }
    @MainActor func clickHome(at point: NSPoint, in window: NSWindow, count: Int = 1) {
        // NSTableView tracks the press synchronously. Queue the release with a later timestamp.
        let pressed = ProcessInfo.processInfo.systemUptime
        for type in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: pressed + (type == .leftMouseUp ? 0.05 : 0),
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: count, pressure: 1)!
            if type == .leftMouseUp { app.postEvent(event, atStart: true) }
            else { app.sendEvent(event) }
        }
        settle()
    }
    @MainActor func waitFor(_ done: () -> Bool) {
        for _ in 0..<40 where !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }
    @MainActor func size(_ width: CGFloat, _ height: CGFloat) {
        controller.window?.setContentSize(NSSize(width: width, height: height))
        settle()
    }
    // A correctly sized segmented control can still render all its labels as dots at
    // the leading edge. Inspect the trailing label in the actual window capture.
    @MainActor func checkFilter(_ filter: NSSegmentedControl, in content: NSView, bitmap: NSBitmapImageRep, name: String) {
        let label = filter.accessibilityLabel() ?? "filter"
        let widths = (0..<filter.segmentCount).map { filter.width(forSegment: $0) }
        check(widths.allSatisfy { $0 > 0 } && filter.bounds.width + 1 >= widths.reduce(0, +),
              "\(name): \(label) has room for its segments (\(filter.bounds.width), \(widths))")
        guard filter.isEnabled, filter.visibleRect.insetBy(dx: -1, dy: -1).contains(filter.bounds),
              let last = widths.last, let image = bitmap.cgImage else { return }
        let frame = content.convert(filter.bounds, from: filter)
        let top = content.isFlipped ? frame.minY : content.bounds.height - frame.maxY
        let scale = CGFloat(image.width) / content.bounds.width
        let sample = CGRect(x: (frame.maxX - last + 6) * scale, y: (top + 5) * scale,
                            width: (last - 12) * scale, height: (frame.height - 10) * scale)
        guard let crop = image.cropping(to: sample.integral) else {
            check(false, "\(name): \(label) is in the capture")
            return
        }
        let pixels = NSBitmapImageRep(cgImage: crop)
        var ink = 0
        for x in 0..<pixels.pixelsWide {
            for y in 0..<pixels.pixelsHigh {
                if let color = pixels.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                   color.alphaComponent > 0.5, color.greenComponent < 0.55 { ink += 1 }
            }
        }
        check(ink > 10, "\(name): \(label) draws its trailing label (\(ink) dark pixels)")
    }

    /// Every view of the window drawn by AppKit into one bitmap (no screen recording).
    @MainActor func capture(_ name: String) {
        settle()
        guard let content = controller.window?.contentView,
              let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
            check(false, "\(name): the window can be drawn")
            return
        }
        content.cacheDisplay(in: content.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            check(false, "\(name): the drawing encodes as PNG")
            return
        }
        try? png.write(to: evidence.appendingPathComponent(name + ".png"))
        var inside: [NSView] = [home.importButton, home.folderButton, home.urlButton, home.recentList, home.serverList,
                                home.openRecentButton, home.publishButton, home.openServerButton,
                                home.renameRecentButton, home.renameServerButton, home.deleteServerButton]
        for filter in [home.recentFilter, home.audienceFilter] where filter.window != nil && !filter.isHiddenOrHasHiddenAncestor {
            inside.append(filter)
            checkFilter(filter, in: content, bitmap: rep, name: name)
        }
        if !home.newTopicButton.isHidden { inside.append(home.newTopicButton) }
        if !home.clearScopeButton.isHidden { inside += [home.scopeLabel, home.clearScopeButton] }
        inside.append(home.sections)
        let clipped = inside.filter { view in
            guard view.window != nil, !view.isHiddenOrHasHiddenAncestor else { return false }
            let frame = home.convert(view.bounds, from: view)
            return view.window == nil || frame.minX < home.bounds.minX - 0.5 || frame.maxX > home.bounds.maxX + 0.5
        }
        log[name] = ["window": ["width": content.bounds.width, "height": content.bounds.height],
                     "home": ["width": home.bounds.width, "height": home.bounds.height],
                     "overflow": home.documentOverflow, "narrow": home.isNarrow, "recentRows": home.recentList.rows.count,
                     "serverRows": home.serverList.rows.count, "serverMessage": home.serverList.shownMessage ?? "",
                     "clipped": clipped.map { $0.accessibilityLabel() ?? String(describing: type(of: $0)) }] as [String: Any]
        check(clipped.isEmpty, "\(name): every action and list is inside the home (\(Int(home.bounds.width)) pt)")
        for list in [home.recentList, home.serverList] where list.shownMessage != nil && list.window != nil && !list.isHiddenOrHasHiddenAncestor {
            // The message wraps at the list's width (up to 360), is tall enough for its lines, and
            // it and its button are wholly in view; the button takes a click at its centre.
            let text = list.message, button = list.messageButton
            let wanted = min(360, list.bounds.width - 2 * HomeTheme.space(4))
            let needed = text.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: text.frame.width,
                                                                height: .greatestFiniteMagnitude)).height ?? .greatestFiniteMagnitude
            let lines = Int((needed / max(1, text.font?.boundingRectForFont.height ?? 16)).rounded())
            let visible = list.visibleRect
            check(text.frame.width >= wanted - 1 && text.frame.height >= needed - 1 && (1...6).contains(lines)
                  && visible.contains(list.convert(text.bounds, from: text).insetBy(dx: 0.5, dy: 0.5)),
                  "\(name): \(list.accessibilityLabel() ?? "list") message wraps in view (\(Int(text.frame.width)) of \(Int(wanted)) wide, \(Int(text.frame.height)) of \(Int(needed)) tall, \(lines) lines)")
            if !button.isHidden, let window = controller.window {
                let centre = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
                let hit = window.contentView?.superview?.hitTest(centre)
                check(button.isEnabled && visible.contains(list.convert(button.bounds, from: button).insetBy(dx: 0.5, dy: 0.5))
                      && (hit === button || hit?.isDescendant(of: button) == true),
                      "\(name): '\(button.title)' is in view and takes a click")
            }
        }
        print("     captured \(name).png")
    }

    /// The whole window with its title bar and toolbar, drawn by AppKit.
    @MainActor func captureWindow(_ name: String, width: CGFloat? = nil) {
        settle()
        if let width {
            // The first resize can still be tiling a legacy scrollbar after the
            // content-size notification. Wait for the layout we actually capture.
            waitFor {
                controller.window?.contentView?.layoutSubtreeIfNeeded()
                return abs(home.bounds.width - width) <= 1 && abs(home.documentOverflow) <= 0.5
            }
        }
        guard let frame = controller.window?.contentView?.superview,
              let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else {
            check(false, "\(name): the window can be drawn")
            return
        }
        if let width {
            check(abs(frame.bounds.width - width) <= 1 && abs(home.bounds.width - width) <= 1 &&
                  abs(home.documentOverflow) <= 0.5,
                  "\(name): frame \(frame.bounds.width), Home \(home.bounds.width), overflow \(home.documentOverflow)")
        }
        frame.cacheDisplay(in: frame.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            check(false, "\(name): the drawing encodes as PNG")
            return
        }
        try? png.write(to: evidence.appendingPathComponent(name + ".png"))
        log[name] = ["window": ["width": frame.bounds.width, "height": frame.bounds.height],
                     "homeWidth": home.bounds.width, "overflow": home.documentOverflow,
                     "toolbar": controller.window?.toolbar?.visibleItems?.map(\.itemIdentifier.rawValue) ?? []] as [String: Any]
        print("     captured \(name).png")
    }

    controller.window?.setFrameOrigin(NSPoint(x: 40, y: 40))
    size(1280, 820)
    check(controller.isShowingEmptyState, "with no deck the home shows")

    // First run: the anonymous catalog never loads customer decks or drafts.
    let anonymous = controller.sidebar.gallery
    let sampleCatalog = Data(#"[{"slug":"guide","title":"Claude로 시작하는 발표","entry":"index.html","folderId":"claude","folderName":"Claude"},{"slug":"open","title":"공개 발표자료","entry":"index.html"}]"#.utf8)
    let samples = try! HomePublication.decode(sampleCatalog, customer: nil, base: URL(string: "https://fixture.example.test/")!)
    anonymous.fetchPublic = { samples }
    anonymous.render = { item in
        let color = item.target.slug == "guide" ? "#25356e" : "#13574d"
        let sample = """
        <style>body{margin:0;background:\(color);color:white;font:600 64px system-ui}.slide{padding:12%;height:100vh}</style>
        <div class="slide-deck"><div class="slide">\(item.title)</div></div>
        """
        return try await HomeCoverRenderer.capture(item, html: sample)
    }
    anonymous.reload()
    // Two real WebKit captures: allow more than the usual two seconds before counting them.
    for _ in 0..<100 where !(anonymous.rows.count == 2 && anonymous.memoryCoverCount == 2) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }
    check(anonymous.memoryCoverCount == 2 && anonymous.coverCache == nil && anonymous.diskCoverCount == 0,
          "without an installed disk cache covers stay in memory only (memory \(anonymous.memoryCoverCount))")
    check(anonymous.tabFolders == [.all, .topic("claude"), .everyone] && anonymous.kinds.isHidden &&
          home.customers.isHidden && !controller.split.splitViewItems.contains(controller.sidebarItem),
          "signed out offers only public groups in the full-width home")
    if let row = anonymous.tableRow(for: samples[0].identity) {
        anonymous.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        controller.showPhone(.local(.loopback))
        let waiting = controller.pendingPhone
        controller.setAccount(.signingIn)
        controller.setAccount(.signedOut)
        check(waiting?.link.running == true && controller.pendingPhone === waiting && anonymous.selected == samples[0],
              "cancelled sign-in keeps the anonymous catalog pairing")
        waiting?.end()
        anonymous.table.deselectAll(nil)
    }
    for width in [900, 1024, 1280] {
        size(CGFloat(width), width == 900 ? 600 : 760)
        captureWindow("home-public-\(width)", width: CGFloat(width))
    }
    anonymous.selectFolder(.topic("claude"))
    check(anonymous.entries.compactMap(\.item) == [samples[0]], "a topic tab contains only its own publications")
    anonymous.selectFolder(.all)
    anonymous.fetchPublic = nil
    // First run: nothing recent, signed out.
    check(home.importButton.contentTintColor == HomeTheme.surface && home.deleteServerButton.contentTintColor == nil,
          "import uses the on-accent tint and disabled delete uses native styling")
    capture("home-first-run")

    // Recent working copies and addresses, signed out.
    home.showSection(.recent)
    let now = Date()
    controller.setRecent([
        RecentItem(id: String(repeating: "a", count: 32), title: "2026 하반기 고객 브리핑", touched: now.addingTimeInterval(-600), author: "박하늘"),
        RecentItem(id: "url:https://example.com/decks/eks-intro/", title: "🌐 EKS 소개", touched: now.addingTimeInterval(-3600 * 5)),
        RecentItem(id: String(repeating: "b", count: 32), title: "Bedrock AgentCore 워크숍", touched: now.addingTimeInterval(-86_400)),
        RecentItem(id: String(repeating: "c", count: 32), title: "보안 점검 결과 보고", touched: now.addingTimeInterval(-86_400 * 9)),
    ])
    home.recentList.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    settle()
    let selectedCell = home.recentList.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? HomeRowCell
    check(selectedCell?.title.textColor == HomeTheme.selectionText && selectedCell?.detail.textColor == HomeTheme.textSecondary,
          "the selected title and detail stay dark on the pale selection")
    check(home.recentList.rows[0].detail.contains("만든 사람 박하늘") && !home.recentList.rows[1].detail.contains("만든 사람"),
          "recents show only an explicit author")
    check(home.publishButton.isEnabled && home.openRecentButton.isEnabled, "a chosen working copy can be opened or published")
    check(home.renameRecentButton.isEnabled && home.renameTarget == .copy(String(repeating: "a", count: 32)),
          "a chosen working copy can be renamed")
    check(home.recentList.menuTitles(for: home.recentList.rows[0]).map(\.title) == ["열기", "이름 변경…", "게시…"],
          "a working copy's context menu offers 열기, 이름 변경… and 게시…")
    // The context menu opened from the keyboard (no clicked row) is for the selected row, and its
    // 이름 변경… asks to rename that copy.
    var renamedCopy: String?
    controller.onRenameCopy = { renamedCopy = $0 }
    home.recentList.menuNeedsUpdate(home.recentList.rowMenu)
    let renameItem = home.recentList.rowMenu.items.firstIndex { $0.title == "이름 변경…" }
    if let renameItem { home.recentList.rowMenu.performActionForItem(at: renameItem) }
    check(renamedCopy == String(repeating: "a", count: 32), "the context menu's 이름 변경… renames the selected copy")
    home.recentList.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    check(selectedCell?.title.textColor == HomeTheme.textPrimary, "the previous selection returns to normal text")
    check(!home.renameRecentButton.isEnabled && home.renameTarget == nil
          && home.recentList.menuTitles(for: home.recentList.rows[1]).map(\.title) == ["열기"],
          "an address cannot be renamed or published")
    home.recentList.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    capture("home-signed-out")

    // Signed in: the user's own public and customer-only decks.
    let listing: @MainActor () async throws -> PublishDirectory = {
        PublishDirectory(canPublish: true, decks: [
         PublishDirectory.Deck(slug: "agentcore-workshop", customer: nil, title: "Bedrock AgentCore 워크숍", headRev: 4, owned: true, editable: true, takenDown: nil),
         PublishDirectory.Deck(slug: "h2-briefing", customer: "acme", title: "2026 하반기 고객 브리핑", headRev: 2, owned: true, editable: true, takenDown: nil),
         PublishDirectory.Deck(slug: "eks-intro", customer: nil, title: "EKS 소개", headRev: 7, owned: true, editable: true, takenDown: nil),
         PublishDirectory.Deck(slug: "security-review", customer: "globex", title: "보안 점검 결과 보고", headRev: 1, owned: true, editable: true, takenDown: nil)])
    }
    controller.serverList.fetch = listing
    let owner = IdClaims(sub: "home-check", name: "발표자", email: "presenter@example.com", groups: [], exp: now.addingTimeInterval(3600))
    controller.setAccount(.signedIn(owner))
    home.showSection(.manage)
    waitFor { home.serverList.rows.count == 4 }
    check(home.serverList.rows.count == 4 && home.serverList.shownMessage == nil, "signed in, the home lists the user's decks")
    home.serverList.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    check(home.openServerButton.isEnabled, "a chosen server deck can be downloaded and opened")
    check(home.renameServerButton.isEnabled
          && home.serverList.menuTitles(for: home.serverList.rows[1]).map(\.title) == ["가져와서 열기", "이름 변경…", "삭제…"],
          "a chosen server deck can be renamed and deleted, also from its context menu")
    // 삭제…: the button and the context menu ask to delete the chosen own deck; nothing deletes
    // without the confirmation, whose 취소 is the default.
    check(home.deleteServerButton.isEnabled && home.deleteServerButton.accessibilityLabel() == "선택한 게시 자료 삭제"
          && home.deleteServerButton.toolTip?.contains("원본과 작업본은 그대로") == true,
          "the chosen own deck can be deleted by a labelled button")
    check(home.deleteServerButton.contentTintColor == HomeTheme.textError, "enabled delete uses the destructive tint")
    var deletedServer: [PublishDirectory.Deck] = []
    controller.onDeleteServerDeck = { deletedServer.append($0) }
    home.deleteServerButton.performClick(nil)
    home.serverList.menuNeedsUpdate(home.serverList.rowMenu)
    if let deleteItem = home.serverList.rowMenu.items.firstIndex(where: { $0.title == "삭제…" }) {
        home.serverList.rowMenu.performActionForItem(at: deleteItem)
    }
    check(deletedServer.count == 2 && deletedServer.allSatisfy { $0 == home.selectedServerDeck },
          "삭제… from the button and from the context menu asks about exactly the selected deck (\(deletedServer.map(\.slug)))")
    home.setPlatformBusy(true)
    check(!home.deleteServerButton.isEnabled && home.serverList.menuTitles(for: home.serverList.rows[1]).last?.enabled == false,
          "삭제… waits while a platform request runs, so a second click does nothing")
    home.setPlatformBusy(false)
    let notOwned = PublishDirectory.Deck(slug: "shared", customer: nil, title: "공동 편집 자료", headRev: 1, owned: false, editable: true, takenDown: nil)
    let ownedFetch = controller.serverList.fetch
    controller.serverList.fetch = { return PublishDirectory(canPublish: true, decks: [notOwned]) }
    controller.serverList.load()
    waitFor { home.serverList.rows.count == 1 }
    home.serverList.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    check(!home.deleteServerButton.isEnabled && !home.serverList.menuTitles(for: home.serverList.rows[0]).map(\.title).contains("삭제…"),
          "a deck the user does not own offers no 삭제…")
    // 공개…: only for the user's own private deck, by a button that other decks do not show.
    let hidden = PublishDirectory.Deck(slug: "secret", customer: "acme", title: "검토 중인 자료", headRev: 3, owned: true, editable: true,
                                       takenDown: nil, unreleased: true)
    let shared = PublishDirectory.Deck(slug: "shared", customer: nil, title: "공동 편집 자료", headRev: 1, owned: false, editable: true,
                                       takenDown: nil, unreleased: true)
    check(home.releaseServerButton.isHidden, "a public deck shows no 공개…")
    controller.serverList.fetch = { return PublishDirectory(canPublish: true, decks: [hidden, shared]) }
    controller.serverList.load()
    waitFor { home.serverList.rows.count == 2 }
    let sharedRow = home.serverList.rows.firstIndex { $0.deck?.slug == "shared" } ?? 0
    home.serverList.table.selectRowIndexes(IndexSet(integer: sharedRow), byExtendingSelection: false)
    check(home.releaseServerButton.isHidden && !home.serverList.menuTitles(for: home.serverList.rows[sharedRow]).map(\.title).contains("공개…"),
          "a private deck the user does not own offers no 공개…")
    home.serverList.table.selectRowIndexes(IndexSet(integer: 1 - sharedRow), byExtendingSelection: false)
    settle()
    var releasedServer: [PublishDirectory.Deck] = []
    controller.onReleaseServerDeck = { releasedServer.append($0) }
    let hiddenRow = home.serverList.rows[1 - sharedRow]
    check(hiddenRow.badge == "비공개" && !home.releaseServerButton.isHidden && home.releaseServerButton.isEnabled
          && home.serverList.menuTitles(for: hiddenRow).map(\.title) == ["가져와서 열기", "이름 변경…", "공개…", "삭제…"],
          "the user's own private deck is marked and offers 공개…")
    home.releaseServerButton.scrollToVisible(home.releaseServerButton.bounds)
    settle()
    check([home.deleteServerButton, home.renameServerButton, home.releaseServerButton, home.openServerButton].allSatisfy {
        $0.frame.width + 1 >= $0.intrinsicContentSize.width && $0.visibleRect.insetBy(dx: -0.5, dy: -0.5).contains($0.bounds)
    }, "all four buttons of a private deck are whole")
    capture("home-private-deck")
    home.releaseServerButton.performClick(nil)
    home.serverList.menuNeedsUpdate(home.serverList.rowMenu)
    if let item = home.serverList.rowMenu.items.firstIndex(where: { $0.title == "공개…" }) {
        home.serverList.rowMenu.performActionForItem(at: item)
    }
    check(releasedServer == [hidden, hidden], "공개… from the button and from the context menu asks about the selected deck")
    controller.onReleaseServerDeck = nil
    controller.serverList.fetch = ownedFetch
    controller.serverList.load()
    waitFor { home.serverList.rows.count == 4 }
    home.serverList.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    controller.onDeleteServerDeck = nil
    let shown = home.selectedServerDeck!
    let shownTarget = try! PublishTarget(slug: shown.slug, customer: shown.customer)
    let confirm = Dialogs.deletionAlert(ServerDeckDeletion.title(shown.title),
                                        ServerDeckDeletion.explanation(title: shown.title,
                                                                       address: shownTarget.address(URL(string: "https://platform.example.com")!).absoluteString,
                                                                       audience: HomeAudience.label(shown), revision: shown.headRev),
                                        ok: "삭제")
    // The confirmation as AppKit draws it, kept with the home snapshots.
    confirm.layout()
    if let content = confirm.window.contentView, let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
        content.cacheDisplay(in: content.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: evidence.appendingPathComponent("home-delete-confirm.png"))
        log["home-delete-confirm"] = ["width": content.bounds.width, "height": content.bounds.height,
                                      "buttons": confirm.buttons.map(\.title)] as [String: Any]
    }
    check(confirm.buttons.map(\.title) == ["취소", "삭제"] && confirm.buttons[0].keyEquivalent == "\r"
          && confirm.buttons[1].keyEquivalent.isEmpty && confirm.buttons[1].hasDestructiveAction && confirm.alertStyle == .critical,
          "the deletion confirmation makes 취소 the default and 삭제 destructive with no key")
    // Real Return and Escape key events in the running confirmation cancel it: 삭제… goes from the
    // button through the app's own confirmation (ServerDeckDeletionPrompt), and no deletion is
    // requested. A timeout ends the modal loop so a regression fails instead of hanging.
    final class ModalProbe { var shown: [String] = []; var timedOut = false; var posted = false }
    var removals = 0
    let savedRemove = controller.serverList.removeDeck
    controller.serverList.removeDeck = { _, _ in removals += 1 }
    controller.onDeleteServerDeck = { deck in
        if ServerDeckDeletionPrompt.confirm(deck, baseURL: URL(string: "https://platform.example.com")!) {
            Task { try? await controller.serverList.delete(deck) }
        }
    }
    for (name, code, text) in [("Return", 36, "\r"), ("Escape", 53, "\u{1b}")] {
        let probe = ModalProbe()
        // Polls until the confirmation is up, then posts the key once: only the timeout fails.
        let exercise = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard !probe.posted, let window = NSApp.modalWindow else { return }
                probe.posted = true
                probe.shown = window.contentView.map { (root: NSView) -> [String] in
                    var titles: [String] = []
                    func visit(_ view: NSView) {
                        if let button = view as? NSButton, !button.title.isEmpty { titles.append(button.title) }
                        view.subviews.forEach(visit)
                    }
                    visit(root)
                    return titles
                } ?? []
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil,
                                             characters: text, charactersIgnoringModifiers: text,
                                             isARepeat: false, keyCode: UInt16(code))!
                NSApp.postEvent(event, atStart: false)
            }
        }
        let timeout = Timer(timeInterval: 3, repeats: false) { _ in
            MainActor.assumeIsolated { probe.timedOut = true; NSApp.abortModal() }
        }
        RunLoop.main.add(exercise, forMode: .modalPanel)
        RunLoop.main.add(timeout, forMode: .modalPanel)
        home.deleteServerButton.performClick(nil)
        timeout.invalidate()
        exercise.invalidate()
        settle()
        check(probe.shown.contains("취소") && probe.shown.contains("삭제") && !probe.timedOut && removals == 0
              && Dialogs.lastDeletion?.title == ServerDeckDeletion.title(home.selectedServerDeck!.title),
              "a real \(name) key cancels the running deletion confirmation and requests no deletion (\(probe.shown), timed out: \(probe.timedOut), requests: \(removals))")
    }
    controller.serverList.removeDeck = savedRemove
    controller.onDeleteServerDeck = nil

    var renamedServer: PublishDirectory.Deck?
    controller.onRenameServerDeck = { renamedServer = $0 }
    controller.window?.makeFirstResponder(home.serverList.table)
    check(home.renameTarget == .server(home.selectedServerDeck!), "파일 ▸ 이름 변경… follows the focused list")
    controller.renameDeck(nil)
    check(renamedServer?.slug == home.selectedServerDeck?.slug && renamedServer?.customer == home.selectedServerDeck?.customer,
          "파일 ▸ 이름 변경… on the home renames the focused server deck")
    controller.onRenameServerDeck = nil
    controller.onRenameCopy = nil
    capture("home-signed-in")

    // The smallest window the user can make: the lists stack and the window keeps its size.
    let minimum = controller.window?.minSize ?? NSSize(width: 900, height: 600)
    controller.window?.setFrame(NSRect(origin: NSPoint(x: 40, y: 40), size: minimum), display: true)
    settle()
    check(home.section == .manage && abs((controller.window?.frame.width ?? 0) - minimum.width) <= 1,
          "the smallest window stacks the home and keeps its width (\(Int(home.bounds.width)) pt)")
    capture("home-signed-in-narrow")
    // In the stacked layout, scroll to the server card's buttons: 삭제… and its neighbours are whole
    // on screen and are what a click there reaches.
    home.serverList.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    settle()
    home.deleteServerButton.scrollToVisible(home.deleteServerButton.bounds)
    settle()
    if let content = controller.window?.contentView {
        for button in [home.deleteServerButton, home.renameServerButton, home.openServerButton] {
            // Since macOS 14 a view does not clip to its own bounds, so visibleRect can be larger than
            // them: the button is whole when the part its clipping ancestors leave visible holds them.
            let visible = button.visibleRect
            let whole = visible.insetBy(dx: -0.5, dy: -0.5).contains(button.bounds)
            let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            let hit = content.hitTest(content.superview?.convert(center, from: nil) ?? center)
            let reached = hit === button || hit?.isDescendant(of: button) == true
            check(whole && reached && button.isEnabled,
                  "narrow: ‘\(button.title)’ is whole after scrolling and receives a click at its centre (visible \(visible), bounds \(button.bounds), hit \(reached ? "the button" : hit.map { String(describing: type(of: $0)) } ?? "nil"))")
        }
        log["home-narrow-delete-button"] = ["visible": NSStringFromRect(home.deleteServerButton.visibleRect),
                                            "bounds": NSStringFromRect(home.deleteServerButton.bounds)]
    }
    capture("home-narrow-delete-button")
    size(1280, 820)

    // Repeat with a folder-capable server. Exercise the same callbacks as native
    // disclosure, local drag validation, VoiceOver and the confirmation dialog.
    controller.serverList.fetchFolders = { .loaded([.init(id: "cloud", name: "클라우드"), .init(id: "empty", name: "빈 폴더")]) }
    controller.serverList.fetch = { PublishDirectory(canPublish: true, decks: []) }
    controller.serverList.load()
    waitFor { !controller.serverList.refreshing }
    check(home.serverStatus.stringValue.contains("아직 게시한") && !home.serverStatus.isHidden
          && home.serverList.shownMessage == nil && home.serverList.rows.contains { $0.title == "빈 폴더" },
          "an empty folder-capable account keeps both publishing guidance and empty topics")
    capture("home-folders-empty")
    controller.serverList.fetch = {
        var rows = try await listing().decks
        rows[2] = PublishDirectory.Deck(slug: "eks-intro", customer: nil, title: rows[0].title, headRev: 7,
                                       owned: true, editable: true, takenDown: nil, folderId: "cloud")
        return PublishDirectory(canPublish: true, decks: rows)
    }
    controller.serverList.load()
    waitFor { !controller.serverList.refreshing }
    // 비공개 gathers the private decks, without the folders that hold none.
    let treeFetch = controller.serverList.fetch
    controller.serverList.fetch = {
        var rows = try await listing().decks
        rows[1].unreleased = true
        return PublishDirectory(canPublish: true, decks: rows)
    }
    controller.serverList.load()
    waitFor { !controller.serverList.refreshing }
    home.audienceFilter.selectedSegment = HomeAudience.unreleased.rawValue
    home.audienceFilter.sendAction(home.audienceFilter.action, to: home.audienceFilter.target)
    check(home.serverList.rows.compactMap(\.deck).map(\.slug) == ["h2-briefing"]
          && home.serverList.rows.filter { $0.group != nil }.map(\.title) == ["공개 후 고객 전용", "acme"],
          "비공개 lists only private decks under where they will be released (\(home.serverList.rows.map(\.title)))")
    capture("home-unreleased")
    controller.serverList.fetch = treeFetch
    controller.serverList.load()
    waitFor { !controller.serverList.refreshing }
    check(home.serverList.rows.compactMap(\.deck).isEmpty && home.serverList.shownMessage == "비공개로 게시한 발표자료가 없습니다.",
          "비공개 says when there is no private deck")
    home.audienceFilter.selectedSegment = HomeAudience.all.rawValue
    home.audienceFilter.sendAction(home.audienceFilter.action, to: home.audienceFilter.target)
    let table = home.serverList
    let topic = table.rows.first { $0.group == .folder(.topic("cloud")) }!
    let unfiled = table.rows.first { $0.group == .folder(.everyone) }!
    let publicRow = table.rows.first { $0.deck?.slug == "agentcore-workshop" }!
    let clientRow = table.rows.first { $0.deck?.customer == "acme" }!
    let clientFolder = table.rows.first { $0.group == .folder(.customer("acme")) }!
    check(table.rows.compactMap(\.deck).count == 4 && topic.badge == "1개"
          && table.rows.contains { $0.title == "빈 폴더" && $0.badge == "0개" },
          "the folder tree counts every deck once and includes empty topics")
    check(table.canDrop?(publicRow, topic) == true && table.canDrop?(publicRow, unfiled) == false
          && table.canDrop?(publicRow, clientFolder) == false && table.canDrag?(clientRow) == false,
          "dragging is local to different public folders")
    check(table.menuTitles(for: publicRow).contains { $0.title == "폴더로 이동…" && $0.enabled }
          && !table.menuTitles(for: clientRow).contains { $0.title == "폴더로 이동…" },
          "only a public deck offers the move command")
    var changes: [HomeServerList.FolderChange] = []
    home.onOrganize = { change, _ in changes.append(change) }
    Dialogs.answer = { _ in false }
    table.onDrop?(publicRow, topic)
    check(changes.isEmpty, "cancelling a drop sends nothing")
    Dialogs.answer = { _ in true }
    table.onDrop?(publicRow, topic)
    Dialogs.renameAnswer = "새 폴더"
    home.newTopicButton.performClick(nil)
    Dialogs.answer = nil
    Dialogs.renameAnswer = nil
    check(changes == [.move(publicRow.deck!, .topic("cloud")), .create("새 폴더")],
          "confirmed move and create each send one request")
    home.onOrganize = nil
    activateWindow()
    home.serverCard.scrollToVisible(home.serverCard.bounds)
    let topicRow = table.rows.firstIndex { $0.group == topic.group }!
    table.table.scrollRowToVisible(topicRow)
    settle()
    if let cell = table.table.view(atColumn: 0, row: topicRow, makeIfNecessary: true) as? HomeRowCell {
        let point = cell.convert(NSPoint(x: cell.bounds.midX, y: cell.bounds.midY), to: nil)
        check(app.isActive && controller.window?.isKeyWindow == true && cell.visibleRect.contains(cell.convert(point, from: nil)),
              "management heading receives mouse events in the active window")
        clickHome(at: point, in: controller.window!)
        check(table.selected?.group == topic.group && table.selected?.expanded == true,
              "one management heading click selects without folding")
        clickHome(at: point, in: controller.window!, count: 2)
    } else { check(false, "management heading is visible") }
    check(!table.rows.contains { $0.deck?.slug == "eks-intro" }, "folding hides the group's contents")
    for query in ["cloud", "전체 공개", "고객 전용"] {
        home.searchField.stringValue = query
        home.reloadServer()
        check(table.rows.isEmpty, "a hidden topic id or audience label does not match the search")
    }
    home.searchField.stringValue = "클라우드"
    home.reloadServer()
    check(table.rows.compactMap(\.deck).map(\.slug) == ["eks-intro"], "search reveals a match in a folded topic")
    home.searchField.stringValue = ""
    home.reloadServer()
    check(!table.rows.contains { $0.deck?.slug == "eks-intro" }, "clearing search restores disclosure")
    let topicIndex = table.rows.firstIndex { $0.group == topic.group }!
    check(table.table.onDisclosure?(topicIndex, true) == true && table.rows.contains { $0.deck?.slug == "eks-intro" },
          "the keyboard expands a folded topic")
    table.table.scrollRowToVisible(0)
    @MainActor func checkCounts(_ layout: String) {
        settle()
        var rightEdges: [CGFloat] = []
        for (index, row) in table.rows.enumerated() where row.group != nil {
            guard let cell = table.table.view(atColumn: 0, row: index, makeIfNecessary: false) as? HomeRowCell,
                  !cell.visibleRect.isEmpty else { continue }
            rightEdges.append(cell.badge.convert(cell.badge.bounds, to: table.table).maxX)
        }
        let spread = (rightEdges.max() ?? 0) - (rightEdges.min() ?? 0)
        check(rightEdges.count >= 2 && spread <= 1, "\(layout) heading counts align at the trailing edge \(rightEdges)")
        log["home-folder-counts-" + layout] = rightEdges
    }
    checkCounts("wide")
    capture("home-folders-wide")
    controller.window?.setFrame(NSRect(origin: NSPoint(x: 40, y: 40), size: minimum), display: true)
    settle()
    home.serverCard.scrollToVisible(home.serverCard.bounds)
    settle()
    check(home.section == .manage && home.newTopicButton.isEnabled && !home.newTopicButton.visibleRect.isEmpty,
          "the smallest window can reach the folder controls")
    checkCounts("narrow")
    capture("home-folders-narrow")
    @MainActor func searchIn(_ heading: HomeRow) {
        guard let action = home.serverCommands(heading).first(where: { $0.title == "이 폴더에서 검색" }) else {
            check(false, "folder offers the scoped search command")
            return
        }
        action.run()
    }
    searchIn(topic)
    home.searchField.stringValue = "워크숍"
    home.reloadServer()
    settle()
    check(table.rows.compactMap(\.deck).map(\.slug) == ["eks-intro"]
          && home.scopeLabel.stringValue.contains("전체 공개 › 클라우드")
          && home.searchField.accessibilityLabel()?.contains("클라우드") == true,
          "a scoped title search excludes the same title in unfiled and identifies the folder to VoiceOver")
    for view in [home.scopeLabel, home.clearScopeButton] as [NSView] {
        check(view.bounds.width >= view.intrinsicContentSize.width - 0.5
              && view.visibleRect.insetBy(dx: -0.5, dy: -0.5).contains(view.bounds),
              "narrow scope label and clear button fit at their natural widths")
    }
    capture("home-folder-search-narrow")
    let cachedListing = controller.serverList.fetch
    let cachedFolders = controller.serverList.fetchFolders
    for failWorkspace in [true, false] {
        if failWorkspace { controller.serverList.fetch = { throw URLError(.notConnectedToInternet) } }
        else { controller.serverList.fetchFolders = { throw URLError(.timedOut) } }
        controller.serverList.load()
        waitFor { !controller.serverList.refreshing }
        check(home.searchField.stringValue == "워크숍" && !home.clearScopeButton.isHidden
              && table.rows.compactMap(\.deck).map(\.slug) == ["eks-intro"] && !controller.serverList.canOrganize,
              "offline cached results keep their folder and query with writes disabled")
        controller.serverList.fetch = cachedListing
        controller.serverList.fetchFolders = cachedFolders
    }
    controller.serverList.load()
    waitFor { !controller.serverList.refreshing }
    home.clearScopeButton.performClick(nil)
    check(home.searchField.stringValue == "워크숍" && home.clearScopeButton.isHidden
          && table.rows.compactMap(\.deck).map(\.slug) == ["agentcore-workshop", "eks-intro"],
          "clearing only the scope reveals both titles")
    home.searchField.stringValue = ""
    home.reloadServer()
    if let client = table.rows.first(where: { $0.group == clientFolder.group }) { searchIn(client) }
    home.searchField.stringValue = "/acme/h2"
    home.reloadServer()
    check(table.rows.compactMap(\.deck).map(\.slug) == ["h2-briefing"], "a customer scope matches the address")
    controller.setAccount(.signedIn(IdClaims(sub: owner.sub, name: owner.name, email: owner.email,
                                            groups: ["changed"], exp: owner.exp)))
    check(home.clearScopeButton.isHidden && home.searchField.stringValue.isEmpty, "changed grants reset a folder search")
    controller.setAccount(.signedIn(owner))
    waitFor { !controller.serverList.refreshing }
    if let currentTopic = table.rows.first(where: { $0.group == topic.group }) { searchIn(currentTopic) }
    home.searchField.stringValue = "워크숍"
    controller.serverList.fetchFolders = { .loaded([]) }
    controller.serverList.load()
    waitFor { !controller.serverList.refreshing }
    check(home.clearScopeButton.isHidden && home.searchField.stringValue.isEmpty,
          "a vanished topic resets the search even if the workspace still refers to its id")
    if let currentUnfiled = table.rows.first(where: { $0.group == .folder(.everyone) }) {
        searchIn(currentUnfiled)
        home.searchField.stringValue = "워크숍"
        home.reloadServer()
        check(table.rows.compactMap(\.deck).map(\.slug) == ["agentcore-workshop"], "unfiled is a distinct scope")
    } else { check(false, "unfiled remains searchable") }
    controller.serverList.fetchFolders = nil
    controller.serverList.fetch = listing
    controller.serverList.load()
    waitFor { !controller.serverList.refreshing }
    check(home.clearScopeButton.isHidden && home.searchField.stringValue.isEmpty && table.rows.count == 4,
          "losing folder access clears the scoped query before the flat list returns")
    size(1280, 820)

    // Dark mode elsewhere: the home stays in its light theme.
    NSApp.appearance = NSAppearance(named: .darkAqua)
    check(home.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua, "the home stays light in dark mode")
    capture("home-system-dark")
    check(!controller.split.splitViewItems.contains(controller.sidebarItem), "Home has no slide sidebar in dark mode")
    check(controller.status.account.textColor == HomeTheme.textSecondary
          && controller.status.layer?.backgroundColor == HomeTheme.body.cgColor,
          "the home account has an opaque light background and dark text in dark mode")
    NSApp.appearance = nil

    // Offline with nothing listed yet: another account whose list cannot load.
    controller.serverList.fetch = { throw URLError(.notConnectedToInternet) }
    let other = IdClaims(sub: "home-check-2", name: "다른 사용자", email: "other@example.com", groups: [], exp: now.addingTimeInterval(3600))
    controller.setAccount(.signedIn(other))
    home.showSection(.manage)
    waitFor { home.serverList.shownMessage?.contains("연결할 수 없습니다") == true }
    check(home.serverList.rows.isEmpty && home.serverList.shownMessage?.contains("연결할 수 없습니다") == true
          && home.serverList.messageButton.title == "다시 시도", "offline, the server list says so and offers to retry")
    check(home.serverList.message.textColor == HomeTheme.textError, "offline failure uses error text")
    capture("home-offline")

    // An account whose list is empty.
    controller.serverList.fetch = { PublishDirectory(canPublish: true, decks: []) }
    home.serverList.messageButton.performClick(nil)
    waitFor { home.serverList.shownMessage?.contains("연결할 수 없습니다") != true }
    check(home.serverList.message.textColor == HomeTheme.textSecondary, "the empty list clears the error tint")
    capture("home-signed-in-empty")

    // A deck restored at launch: 홈 is in the toolbar itself (not its overflow menu) at full and
    // minimum width, 파일 ▸ 홈으로 comes first, and going home shows the server list at once.
    controller.serverList.fetch = listing
    controller.setAccount(.signedIn(owner))
    waitFor { home.serverList.rows.count == 4 }
    let restored = try! Deck(["id": String(repeating: "d", count: 32), "title": "2026 하반기 고객 브리핑",
                              "generation": String(repeating: "e", count: 32), "entry": "/tmp/remarp-home-check/index.html",
                              "editable": true, "version": 0,
                              "slides": (1...3).map { ["title": "장 \($0)", "body": "", "notes": ""] }])
    controller.showWindow(nil)
    // Synthetic pages exercise the full-width catalog without platform IO.
    home.showSection(.catalog)
    let gallery = controller.sidebar.gallery
    @MainActor func selectPublication(_ index: Int) {
        guard gallery.rows.indices.contains(index), let row = gallery.tableRow(for: gallery.rows[index].identity) else {
            check(false, "catalog publication \(index) is visible")
            return
        }
        gallery.table.scrollRowToVisible(row)
        gallery.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }
    let base = URL(string: "https://platform.example.com")!
    let publicRows = try! HomePublication.decode(Data(#"[{"slug":"ocean","title":"푸른 바다의 기록","entry":"index.html"},{"slug":"forest","title":"숲과 도시","entry":"index.html"}]"#.utf8), customer: nil, base: base)
    let privateRows = try! HomePublication.decode(Data(#"[{"slug":"brief","title":"고객 브리핑","entry":"index.html"}]"#.utf8), customer: "acme", base: base)
    let pages = [
        "ocean": """
            <!doctype html><meta charset="utf-8"><meta name="author" content="김바다">
            <style>body{margin:0}section{height:100vh;box-sizing:border-box;padding:12%;background:linear-gradient(120deg,#11345a,#086e96);color:white;font:600 76px system-ui}small{display:block;font:32px system-ui;color:#8de4df;margin-bottom:42px}</style>
            <script>const deck = { showSlide(index) { location.hash = String(index + 1); } };</script>
            <main class="slide-deck"><section class="slide"><small>해양 생태 연구소</small>푸른 바다의 기록<aside class="notes">개인 메모</aside></section><section class="slide">두 번째 장</section></main>
            """,
        "forest": """
            <!doctype html><html data-rp-web-slides="1"><meta charset="utf-8">
            <style>body{margin:0}section{height:100vh;box-sizing:border-box;padding:14%;background:#d9ead8;color:#164938;font:600 86px system-ui}</style>
            <body><section>숲과 도시</section></body></html>
            """,
        "brief": "<form id='gate-form'><input type='password'></form><div class='slide-deck'><div class='slide'>Gate</div></div>"
    ]
    gallery.fetch = { append, _ in append(publicRows + privateRows); return true }
    var rendered: [String: HomeCover] = [:]
    gallery.render = { item in
        let result = try await HomeCoverRenderer.capture(item, html: pages[item.target.slug]!)
        rendered[item.target.slug] = result
        return result
    }
    var opened: [HomePublication] = []
    gallery.onOpen = { opened.append($0) }
    controller.serverList.load()
    waitFor { gallery.rows.count == 3 }
    settle()
    for item in publicRows + privateRows {
        if let row = gallery.tableRow(for: item.identity) { gallery.table.scrollRowToVisible(row) }
        for _ in 0..<60 where rendered[item.target.slug] == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
    }
    check(rendered["ocean"]?.image != nil && rendered["ocean"]?.author == "김바다"
          && rendered["forest"]?.image != nil && rendered["forest"]?.author == nil
          && rendered["brief"] != nil && rendered["brief"]?.image == nil,
          "real slide captures distinguish explicit author, missing author and customer gate")
    // A published slug may also be a private draft. Filtering never turns one into the other.
    let oldFetch = gallery.fetch
    let oldRender = gallery.render
    var claude = publicRows[0]
    claude.folderID = "claude"
    claude.folderName = "Claude"
    let clients = ["hana", "coupang"].flatMap { name in
        try! HomePublication.decode(Data(#"[{"slug":"client","title":"고객 세미나","entry":"index.html"}]"#.utf8), customer: name, base: base)
    }
    let latest = PublishDirectory.Draft(slug: "ocean", title: "바다 발표 준비", updatedAt: "2026-12-15T12:00:00Z", revision: 4)
    let earlier = PublishDirectory.Draft(slug: "notes", title: "발표 연습", updatedAt: "2026-12-10T12:00:00Z", revision: 2)
    controller.serverList.fetch = { PublishDirectory(canPublish: true, decks: [], drafts: [earlier, latest]) }
    gallery.fetch = { append, _ in append([claude, publicRows[1]] + clients); return true }
    gallery.render = { item in rendered[item.target.slug] ?? HomeCover(image: rendered["forest"]?.image, author: nil) }
    controller.serverList.load()
    waitFor { gallery.rows.count == 4 && controller.serverList.drafts.count == 2 }
    check(gallery.tabFolders == [.all, .topic("claude"), .everyone, .customer("coupang"), .customer("hana")] &&
          !gallery.kinds.isHidden && home.customers.isHidden, "public topics, unfiled and permitted customer paths have stable tabs")
    for width in [900, 1024, 1280] {
        size(CGFloat(width), width == 900 ? 600 : 760)
        gallery.table.scrollRowToVisible(0)
        captureWindow("home-unified-\(width)", width: CGFloat(width))
    }
    // Shortcuts: a favorite and the last presentation lead the list, one click from 발표.
    gallery.toggleFavorite(clients[0])
    gallery.recordPresented(publicRows[1])
    check(gallery.entries.prefix(4).map { $0.heading?.title ?? $0.item?.title ?? "" }
          == ["즐겨찾기", clients[0].title, "최근 발표", publicRows[1].title],
          "the favorite and the last presented publication lead the gallery")
    let presentHandler = gallery.onPresent
    var played: [HomePublication.Identity] = []
    gallery.onPresent = { if let selected = gallery.selected { played.append(selected.identity) } }
    gallery.table.scrollRowToVisible(0)
    settle()
    let shortcutCell = gallery.table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? HomeCoverCell
    shortcutCell?.playButton.performClick(nil)
    check(played == [clients[0].identity] && gallery.table.selectedRow == 1,
          "a row's 발표 button selects that row and presents it in one click")
    for width in [900, 1280] {
        size(CGFloat(width), width == 900 ? 600 : 760)
        gallery.table.scrollRowToVisible(0)
        captureWindow("home-shortcuts-\(width)", width: CGFloat(width))
    }
    gallery.onPresent = presentHandler
    gallery.table.deselectAll(nil)
    gallery.toggleFavorite(clients[0])
    for key in gallery.disclosureDefaults.dictionaryRepresentation().keys where key.hasPrefix("galleryPresented.") {
        gallery.disclosureDefaults.removeObject(forKey: key)
    }
    gallery.rebuild()
    check(!gallery.entries.contains { $0.isShortcut }, "without shortcuts the gallery lists each publication once")
    gallery.kinds.selectedSegment = 2
    gallery.filterChanged()
    check(gallery.entries == [.draft(latest), .draft(earlier)], "only the current account's drafts appear, newest first")
    gallery.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    check(gallery.selected == nil && gallery.selectedDraft == latest && !controller.canConnectPhone &&
          !gallery.presentButton.isEnabled && gallery.openButton.isEnabled, "a private draft must open in the editor before Play")
    captureWindow("home-drafts")
    gallery.selectFolder(.customer("hana"))
    check(gallery.selectedDraft == nil && gallery.entries.compactMap(\.item) == [clients[0]],
          "a customer tab clears the previous draft selection")
    let completeFetch = gallery.fetch
    var resumeCatalog: CheckedContinuation<Void, Never>?
    gallery.fetch = { append, customers in
        append([claude, publicRows[1]])
        await withCheckedContinuation { resumeCatalog = $0 }
        append(clients)
        customers(.directory(["coupang", "empty", "hana"]))
        return true
    }
    controller.serverList.load()
    waitFor { resumeCatalog != nil }
    check(resumeCatalog != nil && gallery.refreshingSelection && gallery.tabs.selectedSegment == 4 &&
          gallery.entries.compactMap(\.item) == [clients[0]], "the public batch cannot displace a customer tab")
    resumeCatalog?.resume()
    waitFor { !gallery.refreshingSelection }
    check(gallery.tabFolders.indices.contains(gallery.tabs.selectedSegment) &&
          gallery.tabFolders[gallery.tabs.selectedSegment] == .customer("hana") &&
          gallery.entries.compactMap(\.item) == [clients[0]], "a refreshed customer tab follows the path, not the index")
    gallery.selectFolder(.customer("empty"))
    gallery.fetch = completeFetch
    gallery.reload()
    waitFor { !gallery.refreshingSelection }
    check(gallery.tabs.selectedSegment == 0 && !gallery.tabFolders.contains(.customer("empty")),
          "only a completed listing that removed the customer falls back to all")
    gallery.selectFolder(.all)
    controller.setAccount(.signedIn(IdClaims(sub: owner.sub, name: owner.name, email: owner.email,
                                              groups: ["admins"], exp: owner.exp)))
    waitFor { gallery.rows.count == 4 && !controller.serverList.refreshing }
    check(!home.customers.isHidden, "only administrators can open customer management")
    captureWindow("home-admin")
    gallery.fetch = oldFetch
    gallery.render = oldRender
    controller.serverList.fetch = listing
    controller.setAccount(.signedIn(owner))
    check(home.customers.isHidden, "dropping the administrator grant hides customer management")
    waitFor { gallery.rows.count == 3 && controller.serverList.drafts.isEmpty && gallery.memoryCoverCount > 0 }
    var rejected = 0
    Task { @MainActor in
        for html in ["<form><input type='password'></form>", "<h1>Server error</h1>"] {
            let item = publicRows[0]
            let result = try? await HomeCoverRenderer.capture(item, html: html)
            if result?.image == nil { rejected += 1 }
        }
    }
    for _ in 0..<60 where rejected != 2 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    check(rejected == 2, "login and error pages never become covers")
    activateWindow()
    @MainActor func previewWindow(_ width: CGFloat, _ height: CGFloat) {
        size(width, height)
        size(width, height)
        check(abs((controller.window?.contentView?.bounds.width ?? 0) - width) <= 1,
              "the preview window reaches \(width) points")
    }
    @MainActor func checkCatalogWidth(_ name: String) {
        settle()
        let sidebar = controller.split.splitViewItems.contains(controller.sidebarItem)
        let width = gallery.bounds.width
        let table = gallery.table.bounds.width
        let visible = gallery.table.enclosingScrollView?.contentView.bounds.width ?? 0
        log[name + "-catalog"] = ["sidebar": sidebar, "gallery": width, "table": table, "clip": visible] as [String: Any]
        check(!sidebar && width >= min(800, home.bounds.width - 64) && abs(table - visible) <= 1 && width - visible <= 20,
              "\(name): sidebar \(sidebar), gallery \(width), table \(table), clip \(visible)")
    }
    gallery.table.scrollRowToVisible(0)
    checkCatalogWidth("natural")
    capture("home-catalog-natural")
    previewWindow(1024, 684)
    check(!home.isNarrow && abs(home.documentOverflow) <= 0.5, "the catalog fills 1024 points before preview")
    home.showSection(.manage)
    let originalOpenTitle = home.openServerButton.title
    home.openServerButton.title = "선택한 서버 자료를 내 Mac에 가져와서 열기"
    settle()
    @MainActor func checkActions(_ name: String, stacked: Bool) {
        home.openServerButton.scrollToVisible(home.openServerButton.bounds)
        settle()
        let buttons = [home.deleteServerButton, home.renameServerButton, home.openServerButton]
        let whole = buttons.allSatisfy { button in
            let frame = home.convert(button.bounds, from: button)
            return button.frame.width + 1 >= button.intrinsicContentSize.width &&
                home.visibleRect.contains(frame.insetBy(dx: 5, dy: 5)) && !button.isHiddenOrHasHiddenAncestor
        }
        check(home.isNarrow == stacked && whole && abs(home.documentOverflow) <= 0.5,
              "\(name): all labels and buttons are visible, stacked=\(home.isNarrow), overflow=\(home.documentOverflow)")
        capture(name)
    }
    checkActions("home-long-label-minimum", stacked: false)
    previewWindow(1280, 820)
    checkActions("home-long-label-restored", stacked: false)
    home.openServerButton.title = originalOpenTitle
    home.showSection(.catalog)
    previewWindow(1024, 684)
    home.titleLabel.scrollToVisible(home.titleLabel.bounds)
    settle()
    check(!home.isNarrow && abs(home.documentOverflow) <= 0.5, "the catalog reclaims the management scrollbar width at 1024")
    capture("home-catalog")
    gallery.table.scrollRowToVisible(0)
    settle()
    if let window = controller.window,
       let heading = gallery.table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? HomeRowCell {
        check(heading.accessibilityLabel() == "전체 공개, 2개, 펼쳐짐"
              && heading.accessibilityCustomActions()?.first?.name == "접기"
              && heading.bounds.contains(heading.convert(heading.badge.bounds, from: heading.badge)),
              "the public heading exposes its count, state and action in the narrow sidebar")
        let point = heading.convert(NSPoint(x: heading.bounds.midX, y: heading.bounds.midY), to: nil)
        clickHome(at: point, in: window)
        check(gallery.table.selectedRow == -1 && gallery.entries.compactMap({ $0.item }) == privateRows,
              "one gallery heading click folds without selecting")
        clickHome(at: point, in: window, count: 2)
        check(gallery.entries.compactMap({ $0.item }) == privateRows && gallery.selected == nil && opened.isEmpty,
              "a double click folds the public section once without opening a publication")
        if let folded = gallery.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? HomeRowCell {
            let arrow = folded.title.convert(NSPoint(x: 4, y: folded.title.bounds.midY), to: nil)
            clickHome(at: arrow, in: window)
            clickHome(at: arrow, in: window, count: 2)
            check(gallery.entries.compactMap({ $0.item }).count == 3, "clicking the arrow expands the same header")
        } else { check(false, "folded public header is visible") }
    } else { check(false, "public folder header is visible") }
    @MainActor func clickCatalog(row index: Int, artwork: Bool, record: String) {
        let item = publicRows[index]
        guard let row = gallery.tableRow(for: item.identity) else {
            check(false, "expected a visible publication")
            return
        }
        let beforeClick = opened.count
        gallery.table.scrollRowToVisible(row)
        settle()
        guard let window = controller.window,
              let cell = gallery.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? HomeCoverCell else {
            check(false, "\(record): catalog row is visible")
            return
        }
        let target: NSView = artwork ? cell.artwork : cell.title
        let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        let clicked = gallery.table.row(at: gallery.table.convert(point, from: nil))
        let hit = window.contentView?.superview?.hitTest(point)
        let active = app.isActive
        let keyWindow = window.isKeyWindow
        check(active && keyWindow, "\(record): active \(active), key \(keyWindow)")
        check(clicked == row && (hit === gallery.table || hit?.isDescendant(of: gallery.table) == true),
              "\(record): the click lands inside row \(row) (\(String(describing: hit)))")
        clickHome(at: point, in: window)
        let calls = opened.count - beforeClick
        log[record] = ["active": active, "keyWindow": keyWindow, "clicked": clicked,
                       "target": artwork ? "cover" : "title", "selected": gallery.table.selectedRow,
                       "preview": gallery.title.stringValue, "opens": calls] as [String: Any]
        check(gallery.selected == item && calls == 0 && controller.deck == nil,
              "\(record): one click selects the target (row \(gallery.table.selectedRow), opens \(calls))")
        check(!gallery.preview.isHidden && gallery.title.stringValue == item.title
              && gallery.artwork.image.image != nil && gallery.artwork.image.image === rendered[item.target.slug]?.image,
              "\(record): the matching image and title are visible")
    }
    clickCatalog(row: 0, artwork: true, record: "catalogClick")
    check(gallery.detail.stringValue.contains("김바다"), "the cover preview shows the document author")
    @MainActor func capturePreview(_ name: String) {
        capture(name)
        checkCatalogWidth(name)
        if let row = gallery.tableRow(for: publicRows[0].identity),
           let cell = gallery.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? HomeCoverCell {
            check(cell.artwork.bounds.width > 90 && cell.artwork.bounds.height > 45
                  && cell.bounds.contains(cell.audience.frame) && cell.bounds.contains(cell.title.frame),
                  "\(name): cover, title and audience fit the sidebar")
        } else { check(false, "\(name): first cover is visible") }
        check(abs(home.documentOverflow) <= 0.5, "\(name): document matches clip width (excess \(home.documentOverflow))")
        let controls: [NSView] = [gallery.artwork, gallery.presentButton, gallery.openButton, gallery.closeButton,
                                  gallery.translation!.check, gallery.search, gallery.kinds,
                                  home.importButton, home.folderButton, home.urlButton]
        for view in controls {
            let frame = home.convert(view.bounds, from: view)
            check(!view.isHiddenOrHasHiddenAncestor && home.visibleRect.contains(frame.insetBy(dx: 1, dy: 1)),
                  "\(name): \(view.accessibilityLabel() ?? String(describing: type(of: view))) is visible \(frame)")
        }
        check(gallery.artwork.bounds.width >= 192 && abs(gallery.artwork.bounds.height / gallery.artwork.bounds.width - 0.5625) < 0.01,
              "\(name): compact preview preserves the first slide aspect ratio")
    }
    previewWindow(1024, 684)
    capturePreview("home-cover-selected")
    let menuBar = MainMenu.build()
    let playback = menuBar.items.flatMap { $0.submenu?.items ?? [] }
    let remotes = playback.filter {
        $0.action == #selector(AppDelegate.showPhoneRelay(_:)) || $0.action == #selector(AppDelegate.showPhoneRemote(_:))
    }
    check(remotes.count == 2 && remotes.first?.action == #selector(AppDelegate.showPhoneRelay(_:)),
          "the playback menu offers relay first and an explicit local link")
    let command = playback.first { $0.action == #selector(DeckActions.presentPublication(_:)) }
    let play = controller.toolbar.toolbar.items.first { $0.itemIdentifier == .present }
    let playCommands = playback.filter {
        $0.action == #selector(DeckActions.present(_:)) || $0.action == #selector(DeckActions.presentFromStart(_:))
    }
    check(play?.isEnabled == true && playCommands.count == 2 && playCommands.allSatisfy { controller.validateMenuItem($0) },
          "toolbar and playback commands accept the selected server viewer")
    let shortcuts = playback.filter { $0.keyEquivalent == "\r" && $0.keyEquivalentModifierMask == [.command, .option] }
    check(command != nil && shortcuts.count == 1 && shortcuts.first === command &&
          controller.validateMenuItem(command!) && gallery.presentButton.isEnabled,
          "one presentation shortcut targets the selected catalog viewer")
    home.setBusy(true)
    check(play?.isEnabled == false && playCommands.allSatisfy { !controller.validateMenuItem($0) } &&
          !gallery.presentButton.isEnabled && command.map { !controller.validateMenuItem($0) } == true,
          "busy disables both presentation entry points")
    home.setBusy(false)
    gallery.closeButton.performClick(nil)
    settle()
    check(play?.isEnabled == false && playCommands.allSatisfy { !controller.validateMenuItem($0) } &&
          !gallery.presentButton.isEnabled && command.map { !controller.validateMenuItem($0) } == true,
          "closing the preview disables catalog presentation")
    check(gallery.preview.isHidden && abs(home.documentOverflow) <= 0.5, "closing the preview restores the 1024 clip width")
    clickCatalog(row: 0, artwork: true, record: "catalogReopen")
    check(abs(home.documentOverflow) <= 0.5, "reopening at 1024 follows the vertical scrollbar")
    previewWindow(900, 600)
    capturePreview("home-cover-narrow")
    NSApp.appearance = NSAppearance(named: .darkAqua)
    capturePreview("home-cover-dark")
    NSApp.appearance = nil
    home.showSection(.manage)
    settle()
    check(!home.serverList.visibleRect.isEmpty, "the preview shortcut reaches the server list")
    home.showSection(.recent)
    settle()
    check(!home.recentList.visibleRect.isEmpty, "the preview shortcut reaches recents")
    home.showSection(.catalog)
    selectPublication(0)
    gallery.preview.scrollToVisible(gallery.preview.bounds)
    previewWindow(1024, 684)
    check(abs(home.documentOverflow) <= 0.5, "900 to 1024 with the preview keeps the clip width")
    previewWindow(1280, 820)
    capturePreview("home-cover-wide")
    let beforeButton = opened.count
    gallery.openButton.performClick(nil)
    let buttonCalls = opened.count - beforeButton
    check(gallery.openButton.title == "열기" && gallery.selected == publicRows[0] && buttonCalls == 1 && opened.last == publicRows[0]
          && controller.deck == nil, "button requests an editor copy of the selected row (calls \(opened.count - beforeButton))")
    clickCatalog(row: 1, artwork: false, record: "catalogTitleClick")
    capturePreview("home-title-selected")
    check(!gallery.detail.stringValue.contains("만든 사람"), "switching selection clears the previous byline")
    let beforeReturn = opened.count
    controller.window?.makeFirstResponder(gallery.table)
    if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                windowNumber: controller.window!.windowNumber, context: nil, characters: "\r",
                                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
        controller.window?.sendEvent(key)
    }
    let returnCalls = opened.count - beforeReturn
    check(gallery.selected == publicRows[1] && returnCalls == 1 && opened.last == publicRows[1]
          && controller.deck == nil, "Return requests an editor copy of the selected row (calls \(opened.count - beforeReturn))")
    selectPublication(2)
    check(gallery.artwork.image.image == nil && gallery.detail.stringValue.contains("acme"), "the gate has no preview")
    capture("home-cover-unavailable")
    selectPublication(0)
    let sample = PublishDirectory.Deck(slug: "ocean", customer: nil, title: "푸른 바다의 기록", headRev: 1,
                                       owned: true, editable: true, takenDown: nil)
    controller.serverList.onRenamePublication?(sample, "바다와 사람")
    check(gallery.title.stringValue == "바다와 사람" && gallery.selected?.target.slug == "ocean"
          && gallery.artwork.image.image === rendered["ocean"]?.image, "a rename keeps selection and image")
    controller.serverList.onDeletePublication?(sample)
    check(gallery.selected == nil && gallery.preview.isHidden && gallery.rows.count == 2,
          "deleting the selected publication clears its preview")
    selectPublication(0)
    gallery.fetch = { _, _ in true }
    controller.setAccount(.signedIn(other))
    check(gallery.rows.isEmpty && gallery.preview.isHidden && gallery.artwork.image.image == nil,
          "switching account synchronously clears the selection and image")
    var deletedRender: CheckedContinuation<HomeCover, Never>?
    let retainedCustomerCover = NSImage(size: NSSize(width: 160, height: 90))
    var deletedRequests = 0
    var nextRender: CheckedContinuation<HomeCover, Never>?
    var nextRequests = 0
    gallery.fetch = { append, _ in append(publicRows + privateRows); return true }
    gallery.render = { item in
        if item == privateRows.first { return HomeCover(image: retainedCustomerCover, author: item.title) }
        if item.target.slug == "ocean" {
            deletedRequests += 1
            if deletedRequests == 1 { return await withCheckedContinuation { deletedRender = $0 } }
        }
        if item.target.slug == "forest" {
            nextRequests += 1
            if nextRequests == 1 { return await withCheckedContinuation { nextRender = $0 } }
        }
        return HomeCover(image: rendered[item.target.slug]?.image, author: item.title)
    }
    controller.serverList.load()
    waitFor { deletedRender != nil }
    selectPublication(0)
    controller.serverList.onDeletePublication?(sample)
    selectPublication(0)
    waitFor { nextRender != nil }
    deletedRender?.resume(returning: HomeCover(image: rendered["ocean"]?.image, author: "late"))
    settle()
    check(nextRender != nil && gallery.artwork.image.image == nil && !gallery.detail.stringValue.contains("late")
          && gallery.selected?.target.slug == "forest", "a late response cannot replace the pending neighbor")
    nextRender?.resume(returning: HomeCover(image: rendered["forest"]?.image, author: "숲과 도시"))
    waitFor { gallery.memoryCoverCount == 2 }
    check(deletedRender != nil && deletedRequests == 1 && nextRequests == 1 && gallery.memoryCoverCount == 2 && gallery.diskCoverCount == 0
          && gallery.selected?.target.slug == "forest"
          && gallery.artwork.image.image === rendered["forest"]?.image && gallery.detail.stringValue.contains("숲과 도시"),
          "deleting during capture cannot transfer an image or byline to the next row")
    // The public topic uses the same id as a customer. Neither disclosure nor a
    // delayed capture can cross that boundary, even when the visible indices change.
    let filed = try! HomePublication.decode(Data(#"[{"slug":"ocean","title":"공개 자료","entry":"index.html","folderId":"acme","folderName":"클라우드"}]"#.utf8), customer: nil, base: base)
    let coupang = try! HomePublication.decode(Data(#"[{"slug":"brief","title":"다른 고객","entry":"index.html","folderId":"acme"}]"#.utf8), customer: "coupang", base: base)
    var delayedCover: CheckedContinuation<HomeCover, Never>?
    gallery.fetch = { append, _ in
        append([publicRows[1]] + filed)
        append(coupang + privateRows)
        return true
    }
    gallery.render = { item in
        if item == filed.first { return await withCheckedContinuation { delayedCover = $0 } }
        return HomeCover(image: rendered["forest"]?.image, author: item.title)
    }
    controller.serverList.load()
    waitFor { gallery.rows.count == 4 }
    let headings = gallery.entries.compactMap { $0.heading }
    check(headings.map(\.title) == ["전체 공개", "클라우드", "미분류", "acme", "coupang"]
          && headings.map(\.badge) == ["2개", "1개", "1개", "1개", "1개"]
          && coupang.first?.folderID == nil, "public topic and unfiled precede separate customer groups")
    selectPublication(1)
    waitFor { delayedCover != nil }
    controller.showPhone(.local(.loopback))
    let foldedPhone = controller.pendingPhone
    let pendingSelection = gallery.selectionID
    check(gallery.table.onDisclosure?(1, false) == true && gallery.selected == nil
          && gallery.selectionID != pendingSelection && gallery.preview.isHidden && !gallery.presentButton.isEnabled,
          "folding a selected topic invalidates its pending publication")
    check(foldedPhone?.link.running == false && controller.pendingPhone == nil,
          "hiding the selected topic stops its phone")
    selectPublication(3)
    waitFor { gallery.artwork.image.image != nil }
    controller.showPhone(.local(.loopback))
    let keptPhone = controller.pendingPhone
    let keptSelection = gallery.selectionID
    delayedCover?.resume(returning: HomeCover(image: rendered["ocean"]?.image, author: "late"))
    settle()
    check(delayedCover != nil && gallery.table.onDisclosure?(0, false) == true
          && gallery.selected == privateRows.first && gallery.selectionID == keptSelection
          && gallery.artwork.image.image === retainedCustomerCover && !gallery.detail.stringValue.contains("late"),
          "a customer keeps its cached image across refresh and folding preceding rows")
    keptPhone?.panel.orderOut(nil)
    controller.window?.makeKeyAndOrderFront(nil)
    gallery.table.scrollRowToVisible(0)
    settle()
    var viewerPending: CheckedContinuation<Void, Never>?
    gallery.loadViewer = { _, _ in
        await withCheckedContinuation { viewerPending = $0 }
        throw CancellationError()
    }
    controller.presentPublication(nil)
    waitFor { viewerPending != nil }
    for expanded in [true, false] {
        gallery.table.scrollRowToVisible(0)
        settle()
        guard let heading = gallery.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? HomeRowCell else {
            check(false, "public heading remains available during presentation preparation")
            break
        }
        let point = heading.convert(NSPoint(x: heading.bounds.midX, y: heading.bounds.midY), to: nil)
        clickHome(at: point, in: controller.window!)
        check(gallery.entries.first?.heading?.expanded == expanded && gallery.selected == privateRows.first &&
              keptPhone?.link.running == true && controller.pendingPhone === keptPhone && gallery.selectionID == keptSelection &&
              viewerPending != nil && controller.presentingPublication && controller.startingPresentation,
              "gallery heading click preserves paired customer and pending presentation")
    }
    let beforeFolder = opened.count
    gallery.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                 windowNumber: controller.window!.windowNumber, context: nil, characters: "\r",
                                 charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
        gallery.table.keyDown(with: key)
    }
    viewerPending?.resume()
    gallery.loadViewer = nil
    check(keptPhone?.link.running == false && controller.pendingPhone == nil && !controller.presentingPublication,
          "selecting a heading explicitly ends the customer pairing")
    check(gallery.selected == nil && opened.count == beforeFolder && !gallery.openButton.isEnabled
          && !gallery.presentButton.isEnabled && gallery.entries.compactMap({ $0.item }) == coupang,
          "Return on a customer toggles only that customer and offers no publication actions")
    controller.serverList.load()
    waitFor { gallery.rows.count == 4 }
    check(gallery.entries.compactMap({ $0.item }) == coupang, "refresh preserves independent disclosure")
    check(gallery.table.onDisclosure?(0, true) == true
          && gallery.entries.compactMap({ $0.item }) == [publicRows[1]] + coupang,
          "expanding the parent keeps its topic folded")
    _ = gallery.table.onDisclosure?(0, false)
    controller.setAccount(.signedOut)
    gallery.render = { item in HomeCover(image: nil, author: item.title) }
    controller.setAccount(.signedIn(other))
    waitFor { gallery.rows.count == 4 }
    check(gallery.entries.compactMap({ $0.item }) == coupang && gallery.selected == nil,
          "the same account restores its folder choices without restoring the previous selection")

    captureWindow("home-restored-folders")

    // A recreated sidebar reads its own defaults instance and a fresh catalog in a different order.
    let recreated = HomeGallery()
    let accounts = HomeServerList()
    recreated.serverList = accounts
    recreated.disclosureDefaults = UserDefaults(suiteName: disclosureSuite)!
    let hana = try! HomePublication.decode(Data(#"[{"slug":"demo","title":"자료","entry":"index.html"}]"#.utf8),
                                           customer: "hana", base: base)
    recreated.fetch = { append, _ in append(hana + coupang + filed + privateRows); return true }
    recreated.render = { _ in HomeCover(image: nil, author: nil) }
    @MainActor func restoreFolders(_ account: IdClaims) {
        recreated.reset()
        accounts.accountChanged(.signedIn(account))
        recreated.reload()
        waitFor { recreated.rows.count == 4 }
    }
    restoreFolders(other)
    check(recreated.entries.compactMap({ $0.item }) == coupang + hana && recreated.selected == nil,
          "a recreated catalog restores public and acme independently and opens new customers")
    if let index = recreated.entries.firstIndex(where: { $0.heading?.title == "coupang" }) {
        _ = recreated.table.onHeadingClick?(index)
    }
    check(recreated.entries.compactMap({ $0.item }) == hana, "folding coupang keeps hana open")
    restoreFolders(owner)
    check(recreated.entries.compactMap({ $0.item }).count == 4, "another account has independent folder choices")
    restoreFolders(other)
    check(recreated.entries.compactMap({ $0.item }) == hana, "switching back restores only this account’s preferences")
    _ = gallery.table.onDisclosure?(0, true)
    var late: [CheckedContinuation<HomeCover, Never>] = []
    gallery.fetch = { append, _ in append(publicRows); return true }
    gallery.render = { _ in await withCheckedContinuation { late.append($0) } }
    controller.serverList.load()
    waitFor { late.count == 2 }
    check(late.count == 2, "both visible covers render at once (\(late.count))")
    controller.setAccount(.signedOut)
    for capture in late { capture.resume(returning: HomeCover(image: NSImage(size: NSSize(width: 20, height: 20)), author: "late")) }
    settle()
    check(gallery.rows.isEmpty && gallery.artwork.image.image == nil, "a late render after sign-out is ignored")
    let many = (0..<55).map { index in
        HomePublication(target: try! PublishTarget(slug: "demo-\(index)", customer: nil), title: "자료 \(index)",
                        root: base.appendingPathComponent("demo-\(index)"), viewer: base.appendingPathComponent("demo-\(index)/index.html"))
    }
    gallery.fetch = { append, _ in append(many); return true }
    var attempts: [String: Int] = [:]
    gallery.render = { item in
        attempts[item.title, default: 0] += 1
        if item == many[0] && attempts[item.title] == 1 { throw URLError(.timedOut) }
        return HomeCover(image: NSImage(size: NSSize(width: 160, height: 90)), author: item.title)
    }
    controller.setAccount(.signedIn(owner))
    waitFor { gallery.rows.count == 55 && attempts[many[0].title] == 1 }
    selectPublication(0)
    waitFor { attempts[many[0].title] == 2 }
    check(gallery.artwork.image.image != nil && attempts[many[0].title] == 2, "reselecting a failed cover retries it")
    for index in many.indices {
        selectPublication(index)
        waitFor { gallery.artwork.image.image != nil }
        check(gallery.memoryCoverCount <= 40 && gallery.detail.stringValue.hasSuffix(many[index].title),
              "scrolling keeps the matching cover and bounds the cache at row \(index)")
    }
    gallery.table.scrollRowToVisible(0)
    selectPublication(0)
    waitFor { gallery.artwork.image.image != nil }
    check(gallery.detail.stringValue.hasSuffix(many[0].title) && attempts.count == many.count,
          "the first preview is correct after scrolling beyond the cache")
    let captures = attempts[many[0].title]
    gallery.reload()
    waitFor { !gallery.refreshingSelection && gallery.artwork.image.image != nil }
    check(attempts[many[0].title] == captures, "refresh reuses an unchanged selected cover")
    var revised = many
    revised[0].revision = 2
    gallery.fetch = { append, _ in append(revised); return true }
    gallery.reload()
    waitFor { !gallery.refreshingSelection && gallery.artwork.image.image != nil }
    check(attempts[many[0].title] == (captures ?? 0) + 1, "refresh recaptures a changed revision at the same URL")
    log["catalogScroll"] = ["visited": attempts.count, "cached": gallery.memoryCoverCount]
    gallery.fetch = { append, _ in append(publicRows); return true }
    gallery.render = { _ in HomeCover(image: nil, author: nil) }
    controller.serverList.load()
    waitFor { gallery.rows.count == 2 && home.serverList.rows.count == 4 }
    selectPublication(0)
    let beforeEditing = opened.count
    controller.show(restored)
    check(gallery.isHidden && gallery.preview.isHidden && controller.sidebar.table.numberOfRows == 3,
          "editing replaces the preview and catalog with real slide navigation")
    controller.sidebar.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    waitFor { controller.position == 1 }
    check(controller.position == 1 && controller.sidebar.table.selectedRow == 1 && opened.count == beforeEditing,
          "slide navigation never invokes a viewer (slide \(controller.position), calls \(opened.count - beforeEditing))")
    log["viewerActions"] = ["button": buttonCalls, "return": returnCalls,
                            "editing": opened.count - beforeEditing, "targets": opened.map { $0.target.slug }] as [String: Any]
    @MainActor func homeInToolbar() -> Bool {
        controller.window?.toolbar?.visibleItems?.contains { $0.itemIdentifier == .home } == true
    }
    settle()
    check(controller.status.layer?.backgroundColor == nil && controller.status.account.textColor == .secondaryLabelColor,
          "the deck restores the system status colors")
    check(controller.canGoHome && homeInToolbar(), "with a restored deck, 홈 shows in the toolbar")
    check(controller.sidebar.view.appearance == nil && controller.sidebar.table.backgroundColor == .clear,
          "the deck sidebar inherits the system appearance and source-list material")
    captureWindow("deck-toolbar")
    controller.window?.setFrame(NSRect(origin: NSPoint(x: 40, y: 40), size: minimum), display: true)
    settle()
    check(homeInToolbar(), "at the minimum width, 홈 stays in the toolbar")
    captureWindow("deck-toolbar-minimum")
    size(1280, 820)
    // One menu bar: the File ▸ Recent submenu is shared and can sit in one menu only.
    let fileMenu = menuBar.items.first { $0.title == "파일" }?.submenu
    let first = fileMenu?.items.first
    check(first?.title == "홈으로" && first?.keyEquivalent == "H" && first?.action == #selector(DeckActions.goHome(_:)),
          "파일 ▸ 홈으로 (⇧⌘H) comes first")
    if let rename = fileMenu?.items.first(where: { $0.action == #selector(DeckActions.renameDeck(_:)) }),
       let library = fileMenu?.items.first(where: { $0.action == #selector(DeckActions.myDecks(_:)) }) {
        check(rename.title == "이름 변경…" && controller.validateMenuItem(rename) && controller.canRenameDeck,
              "파일 ▸ 이름 변경… is enabled for the open working copy")
        check(library.title == "내 발표자료" && controller.validateMenuItem(library), "파일 ▸ 내 발표자료 is enabled with a deck open")
    } else {
        check(false, "파일 has 이름 변경… and 내 발표자료")
    }
    controller.closeDeck()
    waitFor { home.serverList.rows.count == 4 && !controller.serverList.refreshing }
    check(controller.isShowingEmptyState && home.serverList.rows.count == 4 && NSApp.modalWindow == nil
          && controller.window?.attachedSheet == nil, "going home lists the server decks at once, with no dialog")
    check(!controller.split.splitViewItems.contains(controller.sidebarItem), "going home removes the editor sidebar")
    checkCatalogWidth("returned")
    capture("home-after-deck")

    for section in [HomeView.Section.recent, .manage] {
        home.showSection(section)
        let list = section == .recent ? home.recentList : home.serverList
        list.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let selected = list.selected?.id
        controller.show(restored)
        if section == .recent {
            controller.sidebarItem.isCollapsed = true
            let toolbar = controller.toolbar.toolbar
            if let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == .toggleSidebar }) {
                toolbar.removeItem(at: index)
            }
        } else {
            check(controller.sidebarItem.isCollapsed &&
                  !controller.toolbar.toolbar.items.contains(where: { $0.itemIdentifier == .toggleSidebar }),
                  "reopening keeps the collapsed sidebar and omitted toolbar toggle")
        }
        controller.closeDeck()
        waitFor { !controller.serverList.refreshing }
        check(home.section == section && selected != nil && list.selected?.id == selected,
              "closing a deck restores the selected home row in \(section)")
    }

    controller.setAccount(.signedOut)
    check(home.serverList.rows.isEmpty && !home.signInButton.isHidden, "signing out clears the list and offers sign-in again")
    controller.serverList.fetch = nil

    if let data = try? JSONSerialization.data(withJSONObject: log, options: [.prettyPrinted, .sortedKeys]) {
        try? data.write(to: evidence.appendingPathComponent("home.json"))
    }
}

print(failures == 0 ? "HomeCheck PASS" : "HomeCheck: \(failures) failed")
exit(failures == 0 ? 0 : 1)
