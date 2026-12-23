// Edits against the real core: overlapping saves, typing during a save, opening a deck, and a
// slow AI call that must not hold up other core calls. Run by scripts/check.sh.
import AppKit

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.accessory)
    var asked: [String] = []
    Dialogs.answer = { title in asked.append(title); return false }
    let main = MainWindowController()
    let opener = ImportController(main: main)
    Task { @MainActor in
        await opener.open(URL(fileURLWithPath: CommandLine.arguments[1]))
        guard let first = main.deck else { check(false, "the deck opens"); exit(1) }
        main.inspector.view.layoutSubtreeIfNeeded()
        let notesHeight = main.inspector.notes.enclosingScrollView?.frame.height ?? 0
        check(notesHeight > 0 && abs(main.inspector.editorHeight / notesHeight - 1.6) < 0.05,
              "the source is sized against the notes (\(main.inspector.editorHeight) / \(notesHeight))")
        check(main.inspector.narrowRows.isEmpty, "every shown row is as wide as the column \(main.inspector.narrowRows)")

        // (1) Two saves started together: one save, no false conflict, nothing typed is lost.
        main.inspector.notes.string = "첫 편집"
        main.inspector.textDidChange(Notification(name: NSText.didChangeNotification, object: main.inspector.notes))
        check(!main.canRestartForUpdate, "a pending inspector edit blocks updater restart")
        let a = Task { await main.saveIfNeeded() }
        // Wait for the actor to enter the save before testing the lock on a loaded runner.
        for _ in 0..<200 where !main.inspector.busy {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        check(!main.inspector.notes.isEditable, "the inspector is read-only while a save runs")
        check(!main.canRestartForUpdate, "an active save blocks updater restart")
        let b = Task { await main.saveIfNeeded() }
        let (ra, rb) = (await a.value, await b.value)
        check(ra && rb, "both callers see the save succeed")
        check(asked.isEmpty, "no conflict or failure dialog appears (\(asked))")
        check(main.deck?.slides[0].notes == "첫 편집" && main.deck?.generation != first.generation, "the edit is saved")
        check(main.inspector.notes.isEditable && !main.hasUnsavedEdits, "editing resumes with nothing pending")

        check(main.canRestartForUpdate, "a successful save allows updater restart")

        // (2) Opening a deck locks editing until the new deck is shown, so nothing typed during
        // the import is lost, and a second open waits instead of racing it.
        let reopen = Task { await opener.open(URL(fileURLWithPath: CommandLine.arguments[1])) }
        for _ in 0..<200 where !opener.isOpening {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        check(!main.canRestartForUpdate, "an import blocks updater restart")
        check(opener.isOpening && !main.inspector.notes.isEditable, "the inspector is read-only while a deck opens")
        check(!main.notesPane.box.editButton.isEnabled, "and the notes pane cannot start editing")
        // A URL open during the import waits its turn instead of sharing (and later releasing) the lock.
        await opener.openURL(URL(string: "http://127.0.0.1:9/deck.html")!)
        check(!opener.isChecking && opener.isOpening && !main.inspector.notes.isEditable,
              "a URL open during an import returns at once and leaves the lock held")
        await reopen.value
        check(!opener.isOpening && main.inspector.notes.isEditable && main.notesPane.box.editButton.isEnabled,
              "editing resumes once the deck is shown")

        // (4) A slow AI call runs beside other core calls instead of in front of them.
        let cli = FileManager.default.temporaryDirectory.appendingPathComponent("slow-cli-\(UUID().uuidString)")
        try? "#!/bin/sh\nsleep 3\necho changed\n".write(to: cli, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let slow = Task { try? await CoreBridge.call("agent", ["provider": "Claude", "executable": cli.path, "model": "",
                                                               "instruction": "x", "text": "y", "target": "body"]) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        let started = Date()
        _ = try? await CoreBridge.call("ping", [:])
        let waited = Date().timeIntervalSince(started)
        check(waited < 1, "ping answers during an AI call (\(String(format: "%.2f", waited)) s)")
        check((await slow.value) as? String == "changed", "the AI call still finishes")

        // (5) An animation request: the reply's body and notes come apart, are reviewed one after
        // the other and saved. The fake CLI leaves a marker so (6) can tell it did not run.
        let fake = FileManager.default.temporaryDirectory.appendingPathComponent("animate-cli-\(UUID().uuidString)")
        let ran = URL(fileURLWithPath: fake.path + ".ran")
        try? "#!/bin/sh\ntouch \"$0.ran\"\ncat >/dev/null\nprintf '## 제목\\n\\n- a {.click}\\n\\n:::notes\\n하나↓\\n:::\\n'\n"
            .write(to: fake, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        UserDefaults.standard.set(fake.path, forKey: "ClaudePath")
        asked.removeAll()
        Dialogs.animationAnswer = AnimationRequest(technique: "fragments", label: "순차 공개", instruction: "단계로", handoff: false)
        Dialogs.answer = { title in
            asked.append(title)
            return ["애니메이션으로 표현", "수정 제안 검토", "노트 검토 (↓ 단계 표시)"].contains(title)
        }
        await main.animate(with: "Claude")?.value
        let animated = main.deck?.slides[0]
        check(animated?.notes == "하나↓", "the revised notes are saved (\(animated?.notes ?? "nil"))")
        check(animated?.body.contains("{.click}") == true && animated?.body.contains(":::notes") == false,
              "the body is saved without a notes block")
        check(asked.contains("노트 검토 (↓ 단계 표시)"), "the notes are reviewed on their own (\(asked))")

        // (6) Handing the slide to Claude Code copies a request naming the original file and asks no CLI.
        try? FileManager.default.removeItem(at: ran)
        let board = NSPasteboard(name: NSPasteboard.Name("remarp-check-\(UUID().uuidString)"))
        main.pasteboard = board
        Dialogs.animationAnswer = AnimationRequest(technique: "line-art", label: "라인 아트 장면", instruction: "흐름을 단계로", handoff: true)
        Dialogs.answer = { title in asked.append(title); return ["애니메이션으로 표현", "Claude Code에 붙여 넣으세요"].contains(title) }
        await main.animate(with: "Claude")?.value
        let copied = board.string(forType: .string) ?? ""
        let origin = main.deck?.origin ?? ""
        check(!origin.isEmpty && copied.contains(origin) && copied.contains("<!-- issue: 애니메이션(라인 아트 장면): 흐름을 단계로 -->"),
              "the hand-off names the original and carries the issue line (\(copied))")
        check(!FileManager.default.fileExists(atPath: ran.path), "the hand-off runs no CLI")
        board.releaseGlobally()
        Dialogs.answer = { title in asked.append(title); return false }

        // (7) A slow animation request also runs beside other core calls. Its prompt carries a
        // contract, so this CLI reads stdin before it sleeps.
        let slowCLI = FileManager.default.temporaryDirectory.appendingPathComponent("slow-animate-\(UUID().uuidString)")
        try? "#!/bin/sh\ncat >/dev/null\nsleep 3\necho changed\n".write(to: slowCLI, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: slowCLI.path)
        let slowAnimate = Task { try? await CoreBridge.call("animate", [
            "provider": "Claude", "executable": slowCLI.path, "model": "", "technique": "fragments",
            "instruction": "x", "body": "## T", "notes": "", "index": 0]) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        let pinged = Date()
        _ = try? await CoreBridge.call("ping", [:])
        let pingWait = Date().timeIntervalSince(pinged)
        check(pingWait < 1, "ping answers during an animation request (\(String(format: "%.2f", pingWait)) s)")
        check(((await slowAnimate.value) as? [String: Any])?["body"] as? String == "changed", "the animation request still finishes")

        // (8) Renaming the open working copy (파일 ▸ 이름 변경…): only its name changes. Unsaved
        // edits, the generation and the original file stay; a save, a reopen and the recent list
        // keep the name.
        guard let open = main.deck else { check(false, "a deck is open for the rename"); exit(1) }
        let originPath = open.origin
        let originBytes = FileManager.default.contents(atPath: originPath)
        let originFolder = (originPath as NSString).deletingLastPathComponent
        let folderBefore = (try? FileManager.default.contentsOfDirectory(atPath: originFolder))?.sorted()
        main.inspector.notes.string = "이름 변경 전 편집"
        main.inspector.textDidChange(Notification(name: NSText.didChangeNotification, object: main.inspector.notes))
        check(main.hasUnsavedEdits && main.canRenameDeck, "an open working copy with unsaved edits can be renamed")
        let menuRename = MainMenu.build().items.first { $0.title == "파일" }?.submenu?.items.first { $0.title == "이름 변경…" }
        check(menuRename?.action == #selector(DeckActions.renameDeck(_:)) && main.validateMenuItem(menuRename!),
              "파일 ▸ 이름 변경… is there and enabled for the open copy")
        Dialogs.renameAnswer = "  리허설 덱  "
        Dialogs.answer = { title in asked.append(title); return title == "작업본 이름 변경" }
        let renamedOpen = await opener.rename(copy: nil)
        check(renamedOpen && main.deck?.title == "리허설 덱" && main.window?.title == "리허설 덱" && main.deck?.named == true,
              "the open copy takes the trimmed name (\(main.deck?.title ?? "-"))")
        check(Dialogs.lastRename?.current == open.title
              && Dialogs.lastRename?.message.contains((originPath as NSString).lastPathComponent) == true
              && Dialogs.lastRename?.message.contains("바뀌지 않습니다") == true,
              "the dialog starts with the current name and says the original file keeps its name")
        check(main.deck?.generation == open.generation && main.hasUnsavedEdits && main.inspector.notes.string == "이름 변경 전 편집",
              "renaming keeps the generation and the unsaved edit")
        check(FileManager.default.contents(atPath: originPath) == originBytes
              && (try? FileManager.default.contentsOfDirectory(atPath: originFolder))?.sorted() == folderBefore,
              "the original file and its folder are untouched")
        check(await main.saveIfNeeded() && main.deck?.title == "리허설 덱" && !main.hasUnsavedEdits,
              "saving after the rename keeps the name")
        let reopenedCopy = try? await main.store.open(id: open.id)
        check(reopenedCopy?.title == "리허설 덱" && reopenedCopy?.sourceTitle == (originPath as NSString).lastPathComponent
              && reopenedCopy?.slides.contains { $0.notes == "이름 변경 전 편집" } == true,
              "reopening shows the name, the source title and the saved edit")
        await opener.refreshRecent()
        check(main.home.recents.items.first { $0.id == open.id }?.title == "리허설 덱", "the recent list shows the name")
        Dialogs.answer = { _ in false }
        check(!(await opener.rename(copy: nil)) && main.deck?.title == "리허설 덱", "취소 keeps the name")
        Dialogs.answer = { _ in true }
        Dialogs.renameAnswer = "\n"
        check(!(await opener.rename(copy: nil)) && main.deck?.title == "리허설 덱", "an empty name is not applied")

        // (9) 내 발표자료 goes to the home's server card: unsaved edits are saved and the deck closes
        // first, and no chooser appears.
        main.inspector.notes.string = "내 발표자료 전 편집"
        main.inspector.textDidChange(Notification(name: NSText.didChangeNotification, object: main.inspector.notes))
        asked = []
        Dialogs.answer = { title in asked.append(title); return false }
        check(await opener.showMyDecks() && main.deck == nil && main.isShowingEmptyState && asked.isEmpty,
              "내 발표자료 saves, closes the deck and shows the home without a chooser (\(asked))")
        let saved = try? await main.store.open(id: open.id)
        check(saved?.slides.contains { $0.notes == "내 발표자료 전 편집" } == true, "the edit typed before 내 발표자료 was saved")

        // (11) Hiding a slide: from the menu, the sidebar and H; the row fades, the mark is saved in
        // the deck, and the last shown slide cannot be hidden. Check (10) below needs the home again.
        await opener.open(URL(fileURLWithPath: CommandLine.arguments[1]))
        for _ in 0..<100 where !main.stage.isReady { try? await Task.sleep(nanoseconds: 50_000_000) }
        @MainActor func row(_ index: Int) -> ThumbCell? {
            main.sidebar.table.view(atColumn: 0, row: index, makeIfNecessary: true) as? ThumbCell
        }
        @MainActor func idle() async {
            try? await Task.sleep(nanoseconds: 50_000_000)
            for _ in 0..<200 where main.hasPendingSave || main.inspector.busy { try? await Task.sleep(nanoseconds: 50_000_000) }
        }
        let hideItem = MainMenu.build().items.first { $0.title == "재생" }?.submenu?.items
            .first { $0.action == #selector(DeckActions.toggleSlideHidden(_:)) }
        if let hideItem {
            check(main.validateMenuItem(hideItem) && hideItem.title == "슬라이드 숨기기" && hideItem.keyEquivalent.isEmpty,
                  "재생 ▸ 슬라이드 숨기기 is enabled for the slide on the stage")
        } else { check(false, "the 재생 menu can hide a slide") }
        check(row(0)?.isShownHidden == false, "a shown slide's row is not faded")
        // An edit not saved yet goes into the same generation as the mark.
        main.inspector.notes.string = "숨기기 전 편집"
        main.inspector.textDidChange(Notification(name: NSText.didChangeNotification, object: main.inspector.notes))
        main.toggleSlideHidden(nil)
        await idle()
        check(main.deck?.slides.map(\.hidden) == [true, false] && main.deck?.slides[0].notes == "숨기기 전 편집" && main.position == 0,
              "the slide is hidden with the edit typed before it, and stays on the stage")
        check(row(0)?.isShownHidden == true && row(1)?.isShownHidden == false, "only its row is faded")
        check(main.status.position.stringValue == "1 / 2 · 숨김", "the status bar says so (\(main.status.position.stringValue))")
        check(main.deck?.shownSlide(from: 0) == 1 && main.deck?.shownSlide(from: 1) == 1, "▶ starts from the next shown slide")
        if let hideItem {
            check(main.validateMenuItem(hideItem) && hideItem.title == "슬라이드 숨기기 취소", "the menu offers to show it again")
        }
        for _ in 0..<100 where !main.stageConfirmed { try? await Task.sleep(nanoseconds: 50_000_000) }
        let staged = try? await main.stage.deckView.evaluateJavaScript("deck.currentSlide") as? Int
        check(staged == 0, "the editor still shows the hidden slide (\(staged ?? -1))")
        // Saving and then hiding loads the stage twice. The first page finishing late must not count
        // as the second one: that page opens on its first shown slide until the app moves it.
        if let deck = main.deck, let address = try? await main.store.address(for: deck) {
            let view = main.stage.deckView
            main.loadStage(address: address, slide: 0)
            var readied = 0
            let ready = view.onReady
            view.onReady = { readied += 1; ready?() }
            view.webView(view, didFinish: nil)
            for _ in 0..<100 where !main.stageConfirmed { try? await Task.sleep(nanoseconds: 50_000_000) }
            try? await Task.sleep(nanoseconds: 500_000_000)
            let shown = try? await view.evaluateJavaScript("deck.currentSlide") as? Int
            check(readied == 1 && shown == 0 && main.position == 0,
                  "a page replaced while it loads is not taken for the new one (\(readied), \(shown ?? -1), \(main.position))")
        } else { check(false, "the hidden deck has a page to load again") }
        if let id = main.deck?.id {
            let kept = try? await main.store.open(id: id)
            check(kept?.slides.map(\.hidden) == [true, false], "a reopened copy keeps it hidden")
        }
        let menu = NSMenu()
        main.sidebar.fill(menu, for: 1)
        check(menu.items.map(\.title) == ["슬라이드 숨기기"] && menu.items[0].isEnabled, "a row's context menu acts on that row")
        asked = []
        menu.performActionForItem(at: 0)
        await idle()
        check(asked == ["슬라이드를 숨기지 못했습니다"] && main.deck?.slides.map(\.hidden) == [true, false],
              "the last shown slide cannot be hidden (\(asked))")
        main.window?.makeFirstResponder(main.sidebar.table)
        for _ in 0..<100 where !main.stage.isReady { try? await Task.sleep(nanoseconds: 50_000_000) }
        let h = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                 windowNumber: main.window?.windowNumber ?? 0, context: nil, characters: "h",
                                 charactersIgnoringModifiers: "h", isARepeat: false, keyCode: 4)!
        check(main.handleStageKey(h), "H is the app's while a deck is open")
        await idle()
        check(main.deck?.slides.map(\.hidden) == [false, false] && row(0)?.isShownHidden == false, "H shows the slide again")
        if main.window?.makeFirstResponder(main.inspector.notes) == true, main.window?.firstResponder is NSText {
            check(!main.handleStageKey(h), "H typed in an editor is text")
        }
        await opener.goHome()

        // (10) Renaming a recent working copy from the home.
        main.home.showSection(.recent)
        await opener.refreshRecent()
        main.home.recentList.table.selectRowIndexes(
            IndexSet(integer: main.home.recentList.rows.firstIndex { $0.id == open.id } ?? 0), byExtendingSelection: false)
        check(main.home.renameRecentButton.isEnabled && main.home.renameTarget == .copy(open.id),
              "the selected working copy can be renamed from the home")
        let titles = main.home.recentList.menuTitles(for: main.home.recentList.selected!).map(\.title)
        check(titles == ["열기", "이름 변경…", "게시…"], "a working copy's context menu offers 이름 변경… (\(titles))")
        Dialogs.renameAnswer = "홈에서 바꾼 이름"
        Dialogs.answer = { title in title == "작업본 이름 변경" }
        main.home.renameSelection()
        for _ in 0..<200 where main.home.recents.items.first(where: { $0.id == open.id })?.title != "홈에서 바꾼 이름" {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        check(main.home.recents.items.first { $0.id == open.id }?.title == "홈에서 바꾼 이름" && main.deck == nil,
              "the home renames the recent copy without opening it")
        // An address listed on the home, with no deck open: refused for being an address, before
        // any dialog.
        let link = "url:https://example.com/deck/"
        main.setRecent(main.home.recents.items + [RecentItem(id: link, title: "🌐 웹 덱", touched: Date())])
        asked = []
        Dialogs.renameAnswer = "주소에 붙인 이름"
        Dialogs.answer = { title in asked.append(title); return true }
        check(main.deck == nil && main.home.recents.items.contains { $0.id == link }, "the home lists an address")
        check(!(await opener.rename(copy: link)) && asked.isEmpty, "an address on the home is never renamed (\(asked))")
        Dialogs.renameAnswer = nil
        Dialogs.answer = { title in asked.append(title); return false }

        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 90) { print("FAIL timeout"); exit(1) }
    NSApplication.shared.run()
}
