// Editing speaker notes in the notes pane and the presenter window. A Markdown deck saves the
// note into its source; a built HTML deck (edited as a page or presented as built) or a URL keeps it as an override in this Mac, as the
// browser presenter keeps it in localStorage. Run by scripts/check.sh:
//   notes-edit-check <deck.remarp.md> <built deck.html>
import AppKit

/// The real store, with saves and reloads made to fail on demand.
final class FlakyStore: DeckStore, @unchecked Sendable {
    let base = LocalDeckStore()
    var failSave = false
    var failReload = false
    /// Seconds each save takes, so a second caller arrives while one is running.
    var saveDelay: Double = 0
    /// Saves that reached the real store.
    var saves = 0
    struct Refused: LocalizedError { var errorDescription: String? { "시험용으로 거절했습니다" } }
    /// Wait (up to 5 s) until `count` saves have reached the store, so a check starts while one runs.
    @MainActor func untilSaves(_ count: Int) async {
        for _ in 0..<500 where saves < count { try? await Task.sleep(nanoseconds: 10_000_000) }
    }
    func recent() async throws -> [RecentItem] { try await base.recent() }
    func importDeck(at url: URL) async throws -> Deck { try await base.importDeck(at: url) }
    func open(id: String) async throws -> Deck { try await base.open(id: id) }
    func reload(id: String) async throws -> Deck {
        if failReload { throw Refused() }
        return try await base.reload(id: id)
    }
    func save(_ deck: Deck, index: Int, body: String, notes: String, size: String, allSlides: Bool) async throws -> Deck {
        if failSave { throw Refused() }
        // Counted on the main actor, where `untilSaves` and the checks read it.
        await MainActor.run { saves += 1 }
        if saveDelay > 0 { try? await Task.sleep(nanoseconds: UInt64(saveDelay * 1_000_000_000)) }
        return try await base.save(deck, index: index, body: body, notes: notes, size: size, allSlides: allSlides)
    }
    func delete(id: String) async throws { try await base.delete(id: id) }
    func address(for deck: Deck) async throws -> URL { try await base.address(for: deck) }
}

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.accessory)
    let suite = "remarp.notes-edit-check.\(UUID().uuidString)"
    NoteOverrides.store = UserDefaults(suiteName: suite)!
    var asked: [String] = []
    // Opening an HTML deck tells the user it is presenting-only; that notice is expected.
    var answerYes = false
    Dialogs.answer = { title in if !title.contains("발표 전용") { asked.append(title) }; return answerYes }
    let main = MainWindowController()
    let opener = ImportController(main: main)
    let markdown = URL(fileURLWithPath: CommandLine.arguments[1])
    let html = URL(fileURLWithPath: CommandLine.arguments[2])

    @MainActor func shownNotes() async -> String {
        for _ in 0..<40 {
            if let text = try? await main.notesPane.notes.evaluateJavaScript("document.body.innerText") as? String,
               !text.isEmpty { return text }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return ""
    }
    @MainActor func waitReady() async {
        for _ in 0..<80 where !main.stage.isReady { try? await Task.sleep(nanoseconds: 100_000_000) }
        try? await Task.sleep(nanoseconds: 400_000_000)
    }
    @MainActor func type(_ text: String) {
        main.notesPane.box.beginEditing()
        main.notesPane.box.editor.string = text
    }

    Task { @MainActor in
        // (1) A built HTML deck: the edit is an override, shown at once, kept on reopen, revertible.
        await opener.open(html)
        await waitReady()
        // A built HTML opens as a page deck: its text is editable, its notes (in the page's script) are not written.
        guard let deck = main.deck, !deck.writesNotes else { check(false, "the HTML deck keeps note edits on this Mac"); exit(1) }
        let authored = deck.slides[0].notes
        check(main.notesPane.box.editButton.isEnabled, "the notes pane offers editing for an HTML deck")
        main.notesPane.box.beginEditing()
        check(main.notesPane.box.isEditing && main.notesPane.box.editor.string == authored,
              "editing starts from the slide's note text")
        main.notesPane.box.editor.string = "고친 노트입니다.↓\n다음 말."
        main.notesPane.box.save()
        try? await Task.sleep(nanoseconds: 300_000_000)
        check(!main.notesPane.box.isEditing, "saving leaves edit mode")
        check(NoteOverrides.text(for: deck, at: 0) == "고친 노트입니다.↓\n다음 말.", "the edit is stored for this deck")
        check((await shownNotes()).contains("고친 노트입니다"), "the notes pane shows the edited note")
        check(!main.notesPane.box.editedLabel.isHidden && !main.notesPane.box.revertButton.isHidden,
              "the pane says the note was edited on this Mac and offers the original")

        type("취소할 글")
        main.notesPane.box.cancel()
        check(NoteOverrides.text(for: deck, at: 0) == "고친 노트입니다.↓\n다음 말.", "cancel keeps the saved edit")

        await opener.open(markdown)
        await waitReady()
        await opener.open(html)
        await waitReady()
        check((await shownNotes()).contains("고친 노트입니다"), "the edit is still there after opening the deck again")

        main.notesPane.box.revert()
        try? await Task.sleep(nanoseconds: 300_000_000)
        check(NoteOverrides.text(for: deck, at: 0) == authored && !NoteOverrides.isEdited(deck, at: 0),
              "reverting shows the authored note again")
        check(main.notesPane.box.revertButton.isHidden, "nothing to revert afterwards")

        // An override whose authored note changed since is ignored, so notes never drift from slides.
        NoteOverrides.set("오래된 편집", for: deck, at: 0)
        var changed = deck
        changed.slides[0].notes = "새로 쓴 원본"
        check(NoteOverrides.text(for: changed, at: 0) == "새로 쓴 원본", "an edit of an older note is not applied")
        // Nor one whose slide moved: same position and authored note, but another slide's title.
        NoteOverrides.set("제목에 묶인 편집", for: deck, at: 0)
        var moved = deck
        moved.slides[0].title = deck.slides[0].title + " (다른 장)"
        check(NoteOverrides.text(for: moved, at: 0) == deck.slides[0].notes, "an edit does not follow its position to another slide")
        check(NoteOverrides.text(for: deck, at: 0) == "제목에 묶인 편집", "but applies to its own slide")
        NoteOverrides.set(nil, for: deck, at: 0)

        // (2) A Markdown deck: the edit is saved into the source file.
        await opener.open(markdown)
        await waitReady()
        guard let md = main.deck, md.editable else { check(false, "the Markdown deck opens editable"); exit(1) }
        let before = md.generation
        type("소스에 저장되는 노트.↓\n둘째.")
        main.notesPane.box.save()
        for _ in 0..<100 where main.deck?.generation == before { try? await Task.sleep(nanoseconds: 100_000_000) }
        await waitReady()
        check(main.deck?.slides[0].notes == "소스에 저장되는 노트.↓\n둘째.", "the note is saved into the deck")
        check(!NoteOverrides.isEdited(main.deck!, at: 0), "no override is kept for a Markdown deck")

        // A note being typed survives an inspector save, which reloads the stage on the same slide.
        let unsaved = main.deck!.generation
        main.inspector.apply("## 인스펙터에서 고친 제목", toNotes: false)
        type("저장하는 동안 입력 중인 노트")
        _ = await main.saveIfNeeded()
        await waitReady()
        check(main.deck?.generation != unsaved, "the inspector edit is saved")
        check(main.notesPane.box.isEditing && main.notesPane.box.editor.string == "저장하는 동안 입력 중인 노트",
              "a note being typed is kept through the save")
        main.notesPane.box.cancel()
        check(asked.isEmpty, "no dialog appears (\(asked))")

        // A presenter note for another slide whose save fails and is cancelled stays pending: the
        // window has unsaved edits, leaving retries the save, and only a discard drops it.
        main.editNote(1, "구분선이 든 노트\n---\n둘째")
        await main.waitForSaves()
        check(!asked.isEmpty && main.hasUnsavedEdits, "a cancelled note save keeps the note as an unsaved edit")
        asked.removeAll()
        let stay = await main.saveBeforeLeaving()
        check(!stay && !asked.isEmpty && main.hasUnsavedEdits, "leaving asks again and stays when cancelled")
        // An inspector edit made while the note is pending is saved first, never replaced by the retry.
        main.inspector.notes.string = "인스펙터에서 고친 노트"
        main.inspector.textDidChange(Notification(name: NSText.didChangeNotification, object: main.inspector.notes))
        answerYes = true
        let leave = await main.saveBeforeLeaving()
        answerYes = false
        check(leave && !main.hasUnsavedEdits, "choosing to discard drops the pending note")
        check(main.deck?.slides[main.position].notes == "인스펙터에서 고친 노트",
              "and an inspector edit made meanwhile is saved, not dropped")
        asked.removeAll()

        // Saves that fail for a reason other than validation: each slide keeps its own pending note.
        let flaky = FlakyStore()
        main.store = flaky
        main.showSlide(0)
        await waitReady()
        flaky.failSave = true
        main.editNote(1, "첫째로 보류된 노트")
        await main.waitForSaves()
        main.showSlide(1)
        await waitReady()
        main.editNote(0, "둘째로 보류된 노트")
        await main.waitForSaves()
        check(main.pendingNoteSlides == [0, 1], "two cancelled notes for different slides both stay pending (\(main.pendingNoteSlides))")
        // A reload that fails replaces nothing, so the pending notes stay.
        flaky.failReload = true
        answerYes = true
        await opener.reload()
        answerYes = false
        flaky.failReload = false
        check(main.pendingNoteSlides == [0, 1], "a failed reload keeps the pending notes (\(main.pendingNoteSlides))")
        // A note typed in the inspector for a slide with a pending note is newer: the retry keeps it.
        flaky.failSave = false
        main.inspector.notes.string = "인스펙터에서 더 나중에 고친 노트"
        main.inspector.textDidChange(Notification(name: NSText.didChangeNotification, object: main.inspector.notes))
        asked.removeAll()
        let retried = await main.saveIfNeeded()
        await waitReady()
        check(retried && asked.isEmpty && main.pendingNoteSlides.isEmpty, "saving retries every pending note without asking (\(asked))")
        check(main.deck?.slides[1].notes == "인스펙터에서 더 나중에 고친 노트",
              "a newer inspector note is not replaced by the older pending note")
        check(main.deck?.slides[0].notes == "둘째로 보류된 노트", "the pending note of the other slide is saved")
        // A caller arriving during a save waits for the whole save, pending notes included,
        // not only for the save that happened to be running.
        main.showSlide(0)
        await waitReady()
        flaky.failSave = true
        main.editNote(1, "기다리는 동안 보류된 노트")
        await main.waitForSaves()
        flaky.failSave = false
        flaky.saveDelay = 0.8
        main.inspector.notes.string = "먼저 저장되는 인스펙터 노트"
        main.inspector.textDidChange(Notification(name: NSText.didChangeNotification, object: main.inspector.notes))
        asked.removeAll()
        flaky.saves = 0
        let first = Task { @MainActor in await main.saveIfNeeded() }
        await flaky.untilSaves(1) // the inspector save has reached the store and is running
        let second = await main.saveIfNeeded()
        check(second && main.pendingNoteSlides.isEmpty,
              "a second caller returns only after the pending note is saved too (\(main.pendingNoteSlides))")
        _ = await first.value
        flaky.saveDelay = 0
        await waitReady()
        check(asked.isEmpty && main.deck?.slides[1].notes == "기다리는 동안 보류된 노트", "and the pending note is saved once (\(asked))")

        // Two callers waiting on a presenter note save (outside any pass) start one pass between
        // them, so a pending note is submitted once, not twice against the same deck.
        main.showSlide(1)
        await waitReady()
        flaky.failSave = true
        main.editNote(0, "두 호출자가 기다리는 노트")
        await main.waitForSaves()
        flaky.failSave = false
        main.showSlide(0)
        await waitReady()
        flaky.saveDelay = 0.8
        flaky.saves = 0
        asked.removeAll()
        main.editNote(1, "따로 저장되는 노트")
        await flaky.untilSaves(1) // the off-slide note save is running
        let waiterA = Task { @MainActor in await main.saveIfNeeded() }
        let waiterB = Task { @MainActor in await main.saveIfNeeded() }
        let both = (await waiterA.value, await waiterB.value)
        await main.waitForSaves()
        flaky.saveDelay = 0
        await waitReady()
        check(both.0 && both.1 && asked.isEmpty && flaky.saves == 2,
              "the pending note is saved by one pass only (saves \(flaky.saves), \(asked))")
        check(main.deck?.slides[0].notes == "두 호출자가 기다리는 노트" && main.deck?.slides[1].notes == "따로 저장되는 노트",
              "both notes are saved")

        // A save pass queued in the same turn as an off-slide note save: the note waits for the
        // pass instead of racing it against the same deck generation.
        flaky.saveDelay = 0.3
        flaky.saves = 0
        asked.removeAll()
        main.inspector.notes.string = "같은 차례에 저장되는 인스펙터 노트"
        main.inspector.textDidChange(Notification(name: NSText.didChangeNotification, object: main.inspector.notes))
        let pass = Task { @MainActor in await main.saveIfNeeded() }
        main.editNote(1, "같은 차례의 다른 장 노트")
        let passed = await pass.value
        await main.waitForSaves()
        flaky.saveDelay = 0
        await waitReady()
        check(passed && asked.isEmpty && flaky.saves == 2, "a note save queued beside a pass waits for it (saves \(flaky.saves), \(asked))")
        check(main.deck?.slides[0].notes == "같은 차례에 저장되는 인스펙터 노트" && main.deck?.slides[1].notes == "같은 차례의 다른 장 노트",
              "the inspector note and the other slide's note are both saved")
        main.store = flaky.base
        asked.removeAll()

        // (3) The presenter window: its edit goes through the same path and keys go to the editor.
        let current = main.deck!
        var received: (Int, String?)?
        let session = PresentationController(entry: current.entry, address: current.entry,
                                             slides: current.slides) { }
        session.onEditNote = { index, text in received = (index, text) }
        session.showNotes(0)
        session.slideIndex = 0
        session.box.beginEditing()
        check(session.box.editor.string == current.slides[0].notes, "the presenter editor starts from the note")
        session.presenter.makeFirstResponder(session.box.editor)
        let space = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: session.presenter.windowNumber, context: nil, characters: " ",
                                     charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!
        check(!session.handlesKey(space), "space types into the note instead of advancing the slide")
        session.box.editor.string = "발표 중에 고친 노트"
        session.box.save()
        try? await Task.sleep(nanoseconds: 200_000_000)
        check(received?.0 == 0 && received?.1 == "발표 중에 고친 노트", "the presenter hands the edit to the main window")
        check(session.slides[0].notes == "발표 중에 고친 노트", "the presenter shows the edit at once")
        session.presenter.makeFirstResponder(nil)
        check(session.handlesKey(space), "space advances again after editing")

        UserDefaults.standard.removePersistentDomain(forName: suite)
        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 90) { print("FAIL timeout"); exit(1) }
    NSApplication.shared.run()
}
