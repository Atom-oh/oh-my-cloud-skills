// Run by scripts/check.sh. No CLI, network, app library or standard defaults are used.
import Foundation

private final class MemoryNoteStore: NoteOverrideStore {
    var values: [String: Any] = [:]
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values.removeValue(forKey: key) }
}

@MainActor func checkAssistance() async throws {
    let memory = MemoryNoteStore()
    NoteOverrides.store = memory
    let directory = URL(fileURLWithPath: CommandLine.arguments[1])
    let fixture: [String: Any] = [
        "id": "one", "generation": "g1", "entry": directory.appendingPathComponent("index.html").path,
        "origin": directory.appendingPathComponent("origin.html").path, "kind": "document-html", "editable": true,
        "slides": [["title": "First", "body": "<p>Text</p>", "notes": "Authored"],
                   ["title": "Second"], ["title": "Third"], ["title": "Empty"]]
    ]
    let deck = try Deck(fixture)
    precondition(deck.supportsPresentationAssist)
    var markdown = deck
    markdown.kind = ""
    precondition(!markdown.supportsPresentationAssist)
    NoteOverrides.set("Manual", for: deck, at: 0)
    let inputs = deck.slides.enumerated().map { index, slide in
        PresentationAssist.Input(deck: deck, index: index, title: slide.title, text: index == 3 ? " " : "Text")
    }
    let atLimit = String(repeating: "한", count: 11_999) + "\r\n"
    precondition(!PresentationAssist.Input(deck: deck, index: 0, title: "", text: atLimit).willBeShortened)
    precondition(PresentationAssist.Input(deck: deck, index: 0, title: "", text: atLimit + "글").willBeShortened)
    var pdf = deck
    pdf.slides[3].documentText = "PDF text"
    let extracted = PresentationAssist.Input(deck: pdf, index: 3, title: "", text: "")
    precondition(extracted.usesPDFText && extracted.text == "PDF text")
    let typed = PresentationAssist.Input(deck: pdf, index: 3, title: "", text: "Typed")
    precondition(!typed.usesPDFText && typed.text == "Typed")
    precondition(!inputs[3].hasContent)
    let api = PresentationAssist.Options(backend: "api", executable: "", model: "claude-test", instruction: "Brief")
    precondition(PresentationAssist.validAPIModel(api.model))
    precondition(!PresentationAssist.validAPIModel("") && !PresentationAssist.validAPIModel("opus"))
    var calls = 0
    let output = await PresentationAssist.run(inputs, total: 4, options: api, current: { true },
                                             progress: { done, index in precondition(done == index) }) { op, args in
        precondition(op == "presentationAssist" && args["backend"] as? String == "api")
        precondition(args["executable"] as? String == "" && args["model"] as? String == "claude-test")
        precondition(args["index"] as? Int == calls && args["total"] as? Int == 4)
        precondition(args["text"] as? String == "Text" && args["notes"] as? String == inputs[calls].notes)
        calls += 1
        if calls == 2 { throw CoreError.failed("fake failure") }
        return ["notes": "Intro↓Detail", "cards": ["A", "B"]]
    }
    precondition(calls == 3 && output.count == 3)
    precondition(!output[0].selectedByDefault && !output[1].selectedByDefault && output[2].selectedByDefault)
    precondition(NoteOverrides.text(for: deck, at: 0) == "Manual")
    NoteOverrides.apply(output[0], for: deck, advance: true)
    NoteOverrides.apply(output[1], for: deck, advance: true)
    precondition(NoteOverrides.assistance(for: deck, at: 1) == nil)
    // Reopen from a snapshot of the stored values, without creating a preferences domain.
    let restored = MemoryNoteStore()
    restored.values = memory.values
    NoteOverrides.store = restored
    let reopened = try Deck(fixture)
    precondition(NoteOverrides.slides(of: reopened)[0].notes == "Intro↓Detail")
    precondition(NoteOverrides.unassistedText(for: reopened, at: 0) == "Manual")
    let local = NoteOverrides.assistance(for: reopened, at: 0)
    precondition(local?.advance == true && local?.card(at: 0) == "A" && local?.card(at: 12) == "B")
    var other = reopened
    other.id = "two"
    NoteOverrides.apply(output[0], for: other, advance: true)
    precondition(NoteOverrides.assistance(for: other, at: 0) == nil)
    var changed = reopened
    changed.generation = "new"
    NoteOverrides.apply(output[2], for: changed, advance: true)
    precondition(NoteOverrides.assistance(for: changed, at: 2) == nil)
    NoteOverrides.set("Edited locally", for: reopened, at: 0)
    precondition(NoteOverrides.text(for: reopened, at: 0) == "Edited locally")
    precondition(NoteOverrides.unassistedText(for: reopened, at: 0) == "Manual")
    NoteOverrides.set(nil, for: reopened, at: 0)
    precondition(NoteOverrides.text(for: reopened, at: 0) == "Manual")
    precondition(NoteOverrides.assistance(for: reopened, at: 0) == nil)
    let cli = PresentationAssist.Options(backend: "cli", executable: "/fake", model: "", instruction: "")
    var current = true
    let stale = await PresentationAssist.run(inputs, total: 4, options: cli, current: { current },
                                            progress: { _, _ in }) { _, args in
        precondition(args["backend"] as? String == "cli" && args["executable"] as? String == "/fake")
        precondition(current)
        current = false
        return ["notes": "Discard", "cards": ["Discard"]]
    }
    precondition(stale.isEmpty && !current)
    let cancelled = Task { @MainActor in
        await PresentationAssist.run(inputs, total: 4, options: cli, current: { true },
                                     progress: { _, _ in }) { _, args in
            precondition(args["index"] as? Int == 0)
            withUnsafeCurrentTask { $0?.cancel() }
            return ["notes": "Discard", "cards": ["Discard"]]
        }
    }
    let dropped = await cancelled.value
    precondition(dropped.isEmpty)
    let malformed = await PresentationAssist.run([inputs[0]], total: 4, options: cli, current: { true },
                                                progress: { _, _ in }) { _, _ in
        ["notes": "Intro↓Detail", "cards": ["Only one"]]
    }
    precondition(malformed.first?.error != nil)
}

Task { @MainActor in
    do {
        try await checkAssistance()
        print("PASS")
        exit(0)
    } catch {
        print("FAIL", error)
        exit(1)
    }
}
dispatchMain()
