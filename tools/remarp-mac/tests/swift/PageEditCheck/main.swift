// A built Remarp HTML edited in place through the main window: text fields per text node, a save
// into the working copy, writing back to the file (confirmed, cancelled, and against a file changed
// elsewhere), notes kept on this Mac, and the draft conversion refused. Run by scripts/check.sh:
//   page-edit-check <folder holding a copy of tests/fixtures/page>
import AppKit

var failures = 0
/// The fixture the locked-original check locks; unlocked at exit however the harness ends.
var lockedFixture: String?
func unlockFixture() {
    if let path = lockedFixture { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: path) }
}
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.accessory)
    // Note edits go to a scratch defaults suite, never the user's.
    NoteOverrides.store = UserDefaults(suiteName: "remarp.page-edit-check.\(UUID().uuidString)")!
    var asked: [String] = []
    var answers: [String: Bool] = [:]
    // Set to run a second click while the confirmation is up, as a modal alert's run loop allows.
    var clickDuringConfirmation: (() -> Void)?
    Dialogs.answer = { title in
        asked.append(title)
        if title == "원본 HTML에 쓰기", let click = clickDuringConfirmation {
            clickDuringConfirmation = nil
            click()
        }
        return answers[title] ?? false
    }
    let main = MainWindowController()
    let opener = ImportController(main: main)
    let html = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("deck.html")
    let original = try! Data(contentsOf: html)
    func file() -> String { (try? String(contentsOf: html, encoding: .utf8)) ?? "" }
    @MainActor func type(_ field: Int, _ text: String) {
        let input = main.inspector.textFields[field]
        input.stringValue = text
        main.inspector.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: input))
    }
    /// The shown editor box (the text list or the source) against the notes height.
    @MainActor func editorRatio(_ main: MainWindowController) -> CGFloat {
        main.inspector.view.layoutSubtreeIfNeeded()
        let notes = main.inspector.notes.enclosingScrollView?.frame.height ?? 0
        return notes > 0 ? main.inspector.editorHeight / notes : 0
    }
    Task { @MainActor in
        await opener.open(html)
        guard let first = main.deck else { check(false, "the page opens"); exit(1) }
        check(first.isPage && first.editable && first.notice == nil, "a Remarp page opens editable, with no notice")
        check(main.inspector.buffer?.isPage == true && main.inspector.textFields.count == 10, "the inspector shows one field per text node")
        check(main.inspector.textFields[3].stringValue == "Hello" && main.inspector.textFields[3].isEditable, "a text field holds its node")
        check(!main.inspector.textFields[9].isEditable, "a node with a legacy reference is read-only")
        check(!main.inspector.notes.isEditable && !main.inspector.suggestButton.isEnabled, "notes and AI rewrites are off for a page")
        check(abs(editorRatio(main) - 2.4) < 0.05, "the text list is sized against the notes (\(editorRatio(main)))")
        check(main.inspector.narrowRows.isEmpty, "every shown row is as wide as the column \(main.inspector.narrowRows)")

        // Edit and save: the working copy changes, the file does not.
        type(3, "Hi <there>")
        check(main.hasUnsavedEdits, "a typed text is an unsaved edit")
        check(await main.saveIfNeeded(), "the save works")
        check(main.deck?.slides[0].texts[3].text == "Hi <there>" && main.deck?.generation != first.generation, "the saved deck has the text")
        check((try? Data(contentsOf: html)) == original, "saving keeps the original file as it was")

        // Writing back: cancelled, then confirmed.
        await main.writeOrigin()
        check(asked.last == "원본 HTML에 쓰기" && (try? Data(contentsOf: html)) == original, "a cancelled write leaves the file")
        answers["원본 HTML에 쓰기"] = true
        await main.writeOrigin()
        let expected = String(decoding: original, as: UTF8.self).replacingOccurrences(of: ">Hello <", with: ">Hi &lt;there&gt; <")
        check(file() == expected, "the write changes only that text node")
        check(asked.last == "원본 HTML에 썼습니다" && main.deck?.edited == false, "the write is reported and the copy is clean")

        // A file changed elsewhere: cancelled keeps it, overwrite replaces it.
        type(4, "strong text")
        check(await main.saveIfNeeded(), "a second edit saves")
        let theirs = file().replacingOccurrences(of: "Text one", with: "Changed elsewhere")
        try? theirs.write(to: html, atomically: true, encoding: .utf8)
        await main.writeOrigin()
        check(asked.last == "원본 HTML이 바뀌었습니다" && file() == theirs, "a conflict asks first and cancel keeps the other change")
        answers["원본 HTML이 바뀌었습니다"] = true
        await main.writeOrigin()
        check(file().contains("strong text") && !file().contains("Changed elsewhere"), "overwrite replaces the changed file")

        // Notes on a page stay on this Mac; the file is not touched.
        let before = file()
        main.editNote(0, "이 Mac의 노트")
        await main.waitForSaves()
        check(NoteOverrides.text(for: main.deck!, at: 0) == "이 Mac의 노트" && file() == before, "a note edit stays on this Mac")

        // A write the original's ACL forbids leaves it, and offers to save under another name.
        type(3, "Saved elsewhere")
        check(await main.saveIfNeeded(), "an edit to save elsewhere saves")
        let locked = file()
        func acl(_ args: [String]) {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/chmod")
            task.arguments = args + [html.path]
            try? task.run(); task.waitUntilExit()
        }
        acl(["+a", "everyone deny delete"])
        let copy = html.deletingLastPathComponent().appendingPathComponent("copy.html")
        Dialogs.savePath = { _ in copy }
        answers["원본 HTML에 쓰지 못했습니다"] = true
        await main.writeOrigin()
        acl(["-N"])
        check(file() == locked, "a refused replacement leaves the original")
        check(asked.contains("원본 HTML에 쓰지 못했습니다") && asked.last == "다른 이름으로 저장했습니다", "the user is offered another name")
        check(((try? String(contentsOf: copy, encoding: .utf8)) ?? "").contains("Saved elsewhere"), "the copy holds the edited page")

        // A locked original (uchg) is neither unlocked nor replaced; saving elsewhere is offered.
        func flags(_ value: String) {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/chflags")
            task.arguments = [value, html.path]
            try? task.run(); task.waitUntilExit()
        }
        flags("uchg")
        // Unlocked again even if the harness stops early (a failed guard or its timeout).
        lockedFixture = html.path
        atexit { unlockFixture() }
        asked.removeAll()
        await main.writeOrigin()
        let stillLocked = ((try? FileManager.default.attributesOfItem(atPath: html.path))?[.immutable] as? Bool) == true
        flags("nouchg")
        check(file() == locked && stillLocked, "a locked original stays as it was, still locked")
        check(asked.contains("원본 HTML에 쓰지 못했습니다") && asked.last == "다른 이름으로 저장했습니다", "a locked original offers another name")

        // Two clicks in a row ask once and write once.
        type(3, "Clicked twice")
        check(await main.saveIfNeeded(), "an edit to write twice saves")
        asked.removeAll()
        var secondDone = false
        clickDuringConfirmation = {
            // The second click runs as a main-actor task while this answer is pending, as it would
            // under a modal alert's run loop: spinning the run loop lets the main queue run it.
            Task { @MainActor in await main.writeOrigin(); secondDone = true }
            let until = Date().addingTimeInterval(5)
            while !secondDone && Date() < until { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
        }
        await main.writeOrigin()
        check(secondDone, "the second click returned while the first was asking")
        check(asked.filter { $0 == "원본 HTML에 쓰기" }.count == 1 && asked.filter { $0 == "원본 HTML에 썼습니다" }.count == 1
              && file().contains("Clicked twice"), "a double click asks once and writes once \(asked)")

        // A working copy made before page editing (no kind, presenting only) opens editable in place,
        // with the note kept on this Mac; its original is written back first so they match.
        answers["원본 HTML이 바뀌었습니다"] = true
        await main.writeOrigin()
        let env = ProcessInfo.processInfo.environment["REMARP_LIBRARY"] ?? ""
        @MainActor func legacy(_ id: String) {
            let folder = URL(fileURLWithPath: env).appendingPathComponent(id)
            let headURL = folder.appendingPathComponent("head.json")
            var head = (try? JSONSerialization.jsonObject(with: Data(contentsOf: headURL))) as? [String: Any] ?? [:]
            head["kind"] = nil; head["base"] = nil
            try? JSONSerialization.data(withJSONObject: head).write(to: headURL)
            let dataURL = folder.appendingPathComponent(head["gen"] as? String ?? "").appendingPathComponent("data.json")
            var data = (try? JSONSerialization.jsonObject(with: Data(contentsOf: dataURL))) as? [String: Any] ?? [:]
            data["private"] = NSNull()
            try? JSONSerialization.data(withJSONObject: data).write(to: dataURL)
        }
        guard let legacyID = main.deck?.id else { check(false, "a deck to age"); exit(1) }
        legacy(legacyID)
        await opener.openRecent(id: legacyID)
        check(main.deck?.id == legacyID && main.deck?.isPage == true && main.deck?.editable == true, "a legacy copy of an unchanged page opens editable")
        check(NoteOverrides.text(for: main.deck!, at: 0) == "이 Mac의 노트", "the note kept on this Mac still applies")
        // One whose original changed since stays presenting, and its draft conversion is refused.
        legacy(legacyID)
        try? file().replacingOccurrences(of: "K1", with: "K9").write(to: html, atomically: true, encoding: .utf8)
        await opener.openRecent(id: legacyID)
        check(main.deck?.kind == "remarp-html" && main.deck?.editable == false && main.deck?.reason.contains("바뀌었습니다") == true,
              "a legacy copy whose original changed stays presenting, with the reason")
        await opener.rebuild()
        check(asked.last == "Remarp가 만든 HTML은 초안으로 바꾸지 않습니다" && main.deck?.id == legacyID, "its draft conversion is refused")
        answers["Remarp가 만든 HTML은 초안으로 바꾸지 않습니다"] = true
        answers["앱에서 고친 내용이 사라집니다"] = true
        await opener.rebuild()
        check(main.deck?.id == legacyID && main.deck?.isPage == true && main.deck?.slides[1].texts.contains { $0.text == "K9" } == true,
              "reading the original again from the refusal makes it editable")
        answers["Remarp가 만든 HTML은 초안으로 바꾸지 않습니다"] = false

        // The draft conversion is refused with the reason; no new working copy replaces it.
        let id = main.deck?.id
        await opener.rebuild()
        check(asked.last == "Remarp가 만든 HTML은 초안으로 바꾸지 않습니다" && main.deck?.id == id, "the draft conversion is refused")

        // A Markdown slide after a page: the source and the AI row come back at full size.
        let markdown = try? Deck(["id": "md", "generation": "g", "entry": html.path, "title": "md", "editable": true] as [String: Any])
        check(markdown != nil, "a Markdown deck to show")
        if let markdown {
            main.inspector.load(EditBuffer(deck: markdown, index: 0), editable: true)
            check(abs(editorRatio(main) - 1.6) < 0.05 && main.inspector.narrowRows.isEmpty,
                  "after a page, a Markdown slide shows the source and every row at full size \(main.inspector.narrowRows)")
            check(main.inspector.textFields.isEmpty, "the page deck's text fields are cleared for a Markdown deck")
        }
        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 90) { print("FAIL timeout"); exit(1) }
    NSApplication.shared.run()
}
