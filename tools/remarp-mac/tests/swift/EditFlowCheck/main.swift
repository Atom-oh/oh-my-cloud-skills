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

        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("FAIL timeout"); exit(1) }
    NSApplication.shared.run()
}
