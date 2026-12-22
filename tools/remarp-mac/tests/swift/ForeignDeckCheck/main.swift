// HTML decks not built by Remarp: the adapter (app/compat.js) finds their slides and drives
// their own keys and #n address. scripts/check.sh serves tests/fixtures/foreign at /foreign/ and
// a compiled Remarp deck at /deck/. Usage: foreign-deck-check <site base URL> <tests/fixtures/foreign>
import AppKit
import WebKit

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.accessory)
    ForeignSlides.probe = { await ForeignProbe.slides(at: $0) }
    let base = CommandLine.arguments[1]
    let frame = NSRect(x: 0, y: 0, width: 1280, height: 720)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.alphaValue = 0
    window.isReleasedWhenClosed = false
    window.orderFrontRegardless()

    /// Load a page in a fresh deck view and wait until the document has finished loading.
    @MainActor func load(_ path: String) async -> DeckView {
        let view = DeckView(presenting: true)
        view.frame = frame
        window.contentView = view
        view.open(URL(string: base + path)!)
        for _ in 0..<100 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if let state = try? await view.evaluateJavaScript("document.readyState") as? String, state == "complete",
               view.url?.path == URL(string: base + path)?.path { break }
        }
        try? await Task.sleep(nanoseconds: 200_000_000)
        return view
    }
    @MainActor func js(_ view: DeckView, _ body: String) async -> Any? {
        try? await view.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page)
    }
    @MainActor func current(_ view: DeckView) async -> Int {
        (await js(view, "return __remarpApi().currentSlide") as? NSNumber)?.intValue ?? -99
    }
    @MainActor func wait(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
    /// Load through the app's own readiness: onReady (the deck is usable) or onFail.
    @MainActor func ready(_ path: String) async -> (DeckView, Bool) {
        let view = DeckView(presenting: true)
        view.frame = frame
        window.contentView = view
        let ok = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            var resumed = false
            let finish = { (ok: Bool) in if !resumed { resumed = true; done.resume(returning: ok) } }
            view.onReady = { finish(true) }
            view.onFail = { _ in finish(false) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { finish(false) }
            view.open(URL(string: base + path)!)
        }
        return (view, ok)
    }

    Task { @MainActor in
        // A page in the shape of a deck that keeps notes in <aside class="notes">.
        var view = await load("/foreign/on-aside.html")
        let slides = await js(view, "return __remarpApi().describe()") as? [[String: Any]] ?? []
        check(slides.map { $0["title"] as? String ?? "" } == ["첫 장", "둘째 장", "셋째 장"], "titles come from the headings (\(slides))")
        check(slides.first?["notes"] as? String == "첫 장 노트\n둘째 줄" && slides.last?["notes"] as? String == "",
              "notes come from aside.notes, line breaks kept")
        check((await js(view, "return __remarpApi().totalSlides") as? NSNumber)?.intValue == 3, "three slides")
        _ = await js(view, "__remarpApi().showSlide(2, false)")
        await wait(300)
        check(await current(view) == 2, "showSlide jumps through #n")
        _ = await js(view, "__remarpApi().handleNavigationAction('prev')")
        _ = await js(view, "__remarpApi().handleNavigationAction('next')")
        check(await current(view) == 2, "prev then next comes back to the same slide")
        check(await js(view, "return await window.__remarpProbe()") is [String: Any], "the probe accepts the deck")

        // A deck that reads #n only when it loads: a jump falls back to its own keys.
        view = await load("/foreign/on-no-hashchange.html")
        _ = await js(view, "__remarpApi().showSlide(2, false)")
        await wait(400)
        check(await current(view) == 2, "showSlide reaches slide 3 without hashchange")
        let quiet = await js(view, "return __remarpApi().describe().map(function (s) { return s.notes })") as? [String]
        check(quiet == ["", "", ""], "a deck without notes gives empty notes")

        // Click builds: the first press reveals a step, later presses change the slide.
        view = await load("/foreign/active-steps.html")
        let built = await js(view, "return __remarpApi().describe()") as? [[String: Any]] ?? []
        check(built.first?["title"] as? String == "표지", "data-title wins over the heading")
        check(built.first?["notes"] as? String == "첫 장 굵은 노트\n항목", "template notes lose their markup (\(built.first?["notes"] ?? "nil"))")
        _ = await js(view, "__remarpApi().handleNavigationAction('next')")
        let stepped = await js(view, "return document.querySelector('[data-step=\"1\"]').classList.contains('on')") as? Bool
        check(await current(view) == 0 && stepped == true, "the first press reveals a step on the same slide")
        // Two steps on slide 1: the second press shows step 2, the third reaches slide 2.
        for _ in 0..<2 { _ = await js(view, "__remarpApi().handleNavigationAction('next')") }
        check(await current(view) == 1, "later presses reach the next slide")
        let image = await js(view, "return document.querySelector('img').naturalWidth") as? NSNumber
        check((image?.intValue ?? 0) > 0, "the deck's own image loads")

        // A page element named "deck" is not the Remarp runtime.
        view = await load("/foreign/id-deck.html")
        check(await js(view, "return typeof __remarpApi().describe") as? String == "function",
              "a page with <div id=\"deck\"> still gets the adapter")
        check(await js(view, "return JSON.stringify(__remarpPresenter.cue())") as? String == "null",
              "the presenter takes no Remarp step cue from a page <div id=\"deck\">")

        // Slides with a class of their own (s1, s2) shown by inline display; notes in a template.
        view = await load("/foreign/own-class-inline.html")
        check((await js(view, "var r = await __remarpProbe(); return r ? r.slides.length : -1") as? NSNumber)?.intValue == 3,
              "slides with their own class and inline display pass the probe")
        _ = await js(view, "__remarpApi().handleNavigationAction('next'); return 0")
        check(await current(view) == 1, "next moves past a slide whose own class looked like a marker")
        check(await js(view, "return __remarpApi().describe()[0].notes") as? String == "표지 노트",
              "a <template class=\"notes\"> is read as notes")

        // Pages that only look like decks are refused.
        view = await load("/foreign/widgets-only.html")
        check((await js(view, "return (await window.__remarpProbe()) === null") as? Bool) == true,
              "tabs inside one page are not slides")
        view = await load("/foreign/keys-ignored.html")
        check((await js(view, "return (await window.__remarpProbe()) === null") as? Bool) == true,
              "a deck that ignores the keys is refused")

        // While a fade runs two slides are visible: the index stays on a settled slide.
        view = await load("/foreign/fade.html")
        check(await current(view) == 0, "the fade deck starts on slide 1")
        _ = await js(view, "__remarpApi().handleNavigationAction('next')")
        await wait(100)
        let midway = await current(view)
        check(midway == 0 || midway == 1, "mid-fade the index is the old or the new slide (\(midway))")
        await wait(400)
        check(await current(view) == 1, "after the fade the index is the new slide")

        // The app's readiness check and its slide calls reach the adapter.
        for page in ["/foreign/on-aside.html", "/foreign/id-deck.html"] {
            let (shown, ok) = await ready(page)
            check(ok, "\(page) counts as a ready deck")
            shown.show(slide: 1)
            await wait(300)
            check(await current(shown) == 1, "\(page): the stage's show(slide:) moves the deck")
        }

        // A Remarp deck keeps its own runtime.
        view = await load("/deck/default.html")
        check(await js(view, "return __remarpApi() === deck") as? Bool == true, "a Remarp deck is reached as itself")

        // Opening: a local file imports as it is, its safe text editable in place (htmlpage.rs),
        // and the original is only read.
        let suite = "remarp.foreign-deck-check.\(UUID().uuidString)"
        NoteOverrides.store = UserDefaults(suiteName: suite)!
        var asked: [String] = []
        Dialogs.answer = { title in asked.append(title); return true }
        let main = MainWindowController()
        let opener = ImportController(main: main)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("foreign-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fixtures = URL(fileURLWithPath: CommandLine.arguments[2])
        for name in ["on-aside.html", "widgets-only.html"] {
            try? FileManager.default.copyItem(at: fixtures.appendingPathComponent(name), to: folder.appendingPathComponent(name))
        }
        let original = folder.appendingPathComponent("on-aside.html")
        let bytes = try? Data(contentsOf: original)
        let before = (try? await main.store.recent().count) ?? -1
        await opener.open(original)
        check(main.deck?.slides.count == 3 && main.deck?.kind == "html" && main.deck?.editable == true,
              "a foreign file opens as the original HTML with its slides (\(main.deck?.slides.count ?? -1), \(main.deck?.kind ?? ""))")
        check(asked.contains("가져오기 안내") && main.deck?.slides[0].texts.first?.text == "첫 장",
              "the notice says it opened as it is, and its text is listed (\(asked))")
        check(main.deck?.slides.flatMap(\.texts).contains { $0.text.contains("노트") } == false, "notes are not listed as slide text")
        check((try? Data(contentsOf: original)) == bytes, "the original file is unchanged")
        let opened = main.deck?.id
        asked.removeAll()
        await opener.open(folder.appendingPathComponent("widgets-only.html"))
        check(asked.contains("가져오지 못했습니다") && main.deck?.id == opened, "a page without slides is refused (\(asked))")
        check((try? await main.store.recent().count) == before + 1, "and leaves no working copy behind")
        asked.removeAll()
        await opener.reload()
        check(asked.filter { $0 != "앱에서 고친 내용이 사라집니다" }.isEmpty && main.deck?.slides.count == 3,
              "reloading the foreign copy keeps its slides (\(asked))")

        // A URL: the page is checked, then probed at its address.
        let steps = await URLInspector.inspect(URL(string: base + "/foreign/active-steps.html")!)
        check(steps.errors.isEmpty && steps.deck?.slides.count == 3, "a foreign deck URL passes with its slides (\(steps.errors))")
        let plain = await URLInspector.inspect(URL(string: base + "/plain.html")!)
        check(plain.errors.contains("이 HTML에서 슬라이드를 찾지 못해 발표할 수 없습니다."), "a page without slides is refused (\(plain.errors))")

        // Presenting: click steps, the deck's own moves, notes, the presenter window.
        main.showWindow(nil)
        let stepsFolder = folder.appendingPathComponent("steps")
        try? FileManager.default.createDirectory(at: stepsFolder, withIntermediateDirectories: true)
        for name in ["active-steps.html", "img"] {
            try? FileManager.default.copyItem(at: fixtures.appendingPathComponent(name), to: stepsFolder.appendingPathComponent(name))
        }
        await opener.open(stepsFolder.appendingPathComponent("active-steps.html"))
        for _ in 0..<80 where !main.stage.isReady { await wait(100) }
        await wait(500)
        check(main.deck?.slides.count == 3 && main.position == 0, "the steps deck opens on slide 1")
        await main.step("next")
        check(main.position == 0, "the first press is a click step on the same slide")
        for _ in 0..<4 where main.position == 0 { await main.step("next"); await wait(200) }
        check(main.position == 1, "pressing on reaches slide 2 (\(main.position))")
        var pane = ""
        for _ in 0..<20 {
            pane = (try? await main.notesPane.notes.evaluateJavaScript("document.body.innerText") as? String) ?? ""
            if pane.contains("둘째 노트") { break }
            await wait(100)
        }
        check(pane.contains("둘째 노트"), "the notes pane shows slide 2's notes (\(pane))")
        _ = try? await main.stage.deckView.evaluateJavaScript(
            "document.dispatchEvent(new KeyboardEvent('keydown', {key: 'ArrowRight', bubbles: true})); 0")
        for _ in 0..<30 where main.position == 1 { await wait(100) }
        check(main.position == 2, "a move the deck makes itself is followed (\(main.position))")
        if let deck = main.deck {
            let page = try? Data(contentsOf: deck.entry)
            main.editNote(0, "고친 노트")
            await wait(200)
            check(NoteOverrides.text(for: deck, at: 0) == "고친 노트", "a note edit is kept on this Mac")
            check((try? Data(contentsOf: deck.entry)) == page, "and the staged page is unchanged")
            NoteOverrides.set(nil, for: deck, at: 0)
        }
        main.showSlide(0)
        await wait(500)
        main.present(nil)
        for _ in 0..<50 where main.session == nil { await wait(100) }
        await wait(3000)
        if let session = main.session {
            // One display starts on the slide alone; the presenter view follows the deck.
            if !session.presenter.isVisible { session.togglePresenterView() }
            for _ in 0..<3 { session.advance(); await wait(600) } // two steps, then slide 2
            await wait(1000)
            check(session.slideIndex == 1, "the presenter follows the deck to slide 2 (\(session.slideIndex))")
            var upcoming = -1
            for _ in 0..<20 {
                upcoming = (try? await session.next.evaluateJavaScript("__remarpApi().currentSlide") as? Int) ?? -1
                if upcoming == 2 { break }
                await wait(100)
            }
            check(upcoming == 2, "the next-slide view shows slide 3 (\(upcoming))")
            let pen = try? await session.player.evaluateJavaScript("window.__remarpPresenter ? __remarpPresenter.pen('mode', 'pen') : 'none'")
            // No deck pen: the page says so and the app's native pen takes over.
            check((pen as? [String: Any])?["none"] as? Bool == true, "the deck has no pen of its own (\(String(describing: pen)))")
            session.stop()
        } else { check(false, "the presentation starts (\(asked))") }

        // Optional: the user's real decks (REMARP_FOREIGN_DECKS, a colon-separated list of files
        // or https addresses). Prints what was found; never copies them anywhere.
        var extra: [String] = []
        for part in (ProcessInfo.processInfo.environment["REMARP_FOREIGN_DECKS"] ?? "").components(separatedBy: ":") {
            // "https://host/x" was split at its own colon: join the scheme back on.
            if let last = extra.last, last == "https" || last == "http", part.hasPrefix("//") { extra[extra.count - 1] += ":" + part }
            else { extra.append(part) }
        }
        for item in extra where !item.isEmpty {
            let slides: [Slide]
            if item.hasPrefix("https://") || item.hasPrefix("http://") {
                let found = await URLInspector.inspect(URL(string: item)!)
                check(found.errors.isEmpty, "\(item) passes the URL check (\(found.errors))")
                slides = found.deck?.slides ?? []
            } else {
                await opener.open(URL(fileURLWithPath: (item as NSString).expandingTildeInPath))
                slides = main.deck?.origin.hasSuffix((item as NSString).lastPathComponent) == true ? main.deck?.slides ?? [] : []
                check(!slides.isEmpty, "\(item) opens")
            }
            print("deck \((item as NSString).lastPathComponent): \(slides.count) slides, \(slides.filter { !$0.notes.isEmpty }.count) with notes")
        }

        UserDefaults.standard.removePersistentDomain(forName: suite)
        window.orderOut(nil)
        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 300) { print("FAIL timeout"); exit(1) }
    NSApplication.shared.run()
}
