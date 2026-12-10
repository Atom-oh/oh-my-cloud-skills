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

        // (1) Two saves started together: one save, no false conflict, nothing typed is lost.
        main.inspector.notes.string = "첫 편집"
        main.inspector.textDidChange(Notification(name: NSText.didChangeNotification, object: main.inspector.notes))
        let a = Task { await main.saveIfNeeded() }
        try? await Task.sleep(nanoseconds: 20_000_000)
        check(!main.inspector.notes.isEditable, "the inspector is read-only while a save runs")
        let b = Task { await main.saveIfNeeded() }
        let (ra, rb) = (await a.value, await b.value)
        check(ra && rb, "both callers see the save succeed")
        check(asked.isEmpty, "no conflict or failure dialog appears (\(asked))")
        check(main.deck?.slides[0].notes == "첫 편집" && main.deck?.generation != first.generation, "the edit is saved")
        check(main.inspector.notes.isEditable && !main.hasUnsavedEdits, "editing resumes with nothing pending")

        // (2) Opening a deck locks editing until the new deck is shown, so nothing typed during
        // the import is lost, and a second open waits instead of racing it.
        let reopen = Task { await opener.open(URL(fileURLWithPath: CommandLine.arguments[1])) }
        try? await Task.sleep(nanoseconds: 20_000_000)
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

        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("FAIL timeout"); exit(1) }
    NSApplication.shared.run()
}
