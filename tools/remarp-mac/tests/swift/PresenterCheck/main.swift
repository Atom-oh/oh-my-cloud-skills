// Imports a deck through the core and loads it in the app's presentation DeckView (the same
// engine and injected script as presenter mode), then checks stage mode, rich notes, the step
// cue and the pen. Built by scripts/check.sh with app/Sources/{Core,Web} and the core library.
// Usage: PresenterCheck <deck .md or .html>   (REMARP_PRESENTER_JS points at app/presenter.js)
import AppKit
import WebKit

@MainActor final class Check: NSObject {
    let view = DeckView(presenting: true)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
                          styleMask: .borderless, backing: .buffered, defer: false)
    let notes: String
    var failures = 0
    init(notes: String) {
        self.notes = notes
        super.init()
        view.frame = window.contentRect(forFrameRect: window.frame)
        window.contentView = view
        window.orderBack(nil)
        view.onReady = { [weak self] in
            guard let self = self else { return }
            Task { @MainActor in await self.run(); NSApp.terminate(nil) }
        }
    }
    func expect(_ ok: Bool, _ what: String) {
        print(ok ? "ok   " : "FAIL ", what)
        if !ok { failures += 1 }
    }
    func js(_ source: String, _ args: [String: Any] = [:]) async -> Any? {
        try? await view.callAsyncJavaScript(source, arguments: args, in: nil, contentWorld: .page)
    }
    func run() async {
        for _ in 0..<100 where (await js("return typeof deck !== 'undefined' && deck.totalSlides > 1")) as? Bool != true {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        try? await Task.sleep(nanoseconds: 800_000_000) // workshop assets load their CSS from script
        expect((await js("return !!window.__remarpPresenter")) as? Bool == true, "script injected")
        let display = "var b = document.querySelector('.fsi-sidebar-toggle'); return b ? getComputedStyle(b).display : 'absent'"
        let before = await js(display) as? String ?? "?"
        _ = await js("deck.hideSidebar(); return __remarpPresenter.stage(true)")
        let after = await js(display) as? String ?? "?"
        print("     sidebar tab display: before=\(before) after=\(after)")
        expect(after == "none" || after == "absent", "stage mode hides the sidebar tab")
        expect((await js("return document.documentElement.classList.contains('remarp-stage')")) as? Bool == true, "stage class set")
        _ = await js("return __remarpPresenter.stage()")
        let off = await js(display) as? String ?? "?"
        expect(before == "absent" || off == before, "toggling stage off restores the tab (\(off))")
        _ = await js("return __remarpPresenter.stage(true)")

        if !notes.isEmpty {
            let html = await js("return __remarpPresenter.notes(text)", ["text": notes]) as? String ?? ""
            expect(!html.isEmpty, "deck renderer returns rich notes")
            expect(html.contains("step-mark"), "↓ in notes becomes a step mark")
            expect(!html.contains("<script"), "rendered notes contain no script")
            if let out = ProcessInfo.processInfo.environment["NOTES_HTML_OUT"] { try? html.write(toFile: out, atomically: true, encoding: .utf8) }
        }
        // Find a slide that reports steps, then press ↓ the way the app does and watch the cue.
        let total = await js("return deck.totalSlides") as? Int ?? 0
        var stepped = false
        for i in 0..<total where !stepped {
            _ = await js("deck.goTo(i); return true", ["i": i])
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let cue = await js("return __remarpPresenter.cue()") as? [String: Any],
                  cue["more"] as? Bool == true, let first = cue["text"] as? String else { continue }
            _ = await js("deck.handleNavigationAction('down'); return true")
            try? await Task.sleep(nanoseconds: 400_000_000)
            let later = (await js("return __remarpPresenter.cue()") as? [String: Any])?["text"] as? String ?? ""
            let slide = await js("return deck.currentSlide") as? Int ?? -1
            print("     slide \(i + 1): \"\(first)\" -> \"\(later)\" (now slide \(slide + 1))")
            expect(later != first || slide != i, "↓ advances the step the cue reports")
            stepped = true
        }
        expect(stepped, "a slide with steps was found")

        // Pen: the presenter's calls ink the deck's own model for the current slide.
        let ink = "var c = DeckPen.controller; return c.model.visible(c.currentSlide()).length"
        let started = await js("return __remarpPresenter.pen('mode', 'pen')") as? [String: Any]
        expect(started?["active"] as? Bool == true && started?["mode"] as? String == "pen", "pen mode turns on")
        for (action, x, y) in [("down", 0.3, 0.3), ("move", 0.4, 0.35), ("move", 0.5, 0.4), ("up", 0.5, 0.4)] {
            _ = await js("return __remarpPresenter.pen(a, x, y)", ["a": action, "x": x, "y": y])
        }
        let drawn = await js(ink) as? Int ?? -1
        expect(drawn == 1, "a stroke lands on the slide (\(drawn))")
        let points = await js("var c = DeckPen.controller, s = c.model.visible(c.currentSlide())[0]; return s ? s.points.map(p => [p.x, p.y]) : []") as? [[Double]] ?? []
        print("     stroke points (slide box):", points.map { $0.map { (($0 * 100).rounded() / 100) } })
        expect(points.count >= 3 && points.allSatisfy { $0.allSatisfy { (-0.01...1.01).contains($0) } }, "points map into the slide box")
        _ = await js("return __remarpPresenter.pen('color', 3)")
        expect((await js("return DeckPen.controller.model.effectiveColor()")) as? Int == 3, "colour choice reaches the deck")
        _ = await js("return __remarpPresenter.pen('mode', 'eraser')")
        for (action, x, y) in [("down", 0.4, 0.35), ("move", 0.45, 0.37), ("up", 0.45, 0.37)] {
            _ = await js("return __remarpPresenter.pen(a, x, y)", ["a": action, "x": x, "y": y])
        }
        expect((await js(ink)) as? Int == 0, "the eraser removes the stroke")
        _ = await js("__remarpPresenter.pen('mode', 'pen'); __remarpPresenter.pen('down', .2, .2); __remarpPresenter.pen('move', .3, .3); return __remarpPresenter.pen('up', .3, .3)")
        _ = await js("return __remarpPresenter.pen('clear')")
        expect((await js(ink)) as? Int == 0, "clear removes all ink on the slide")
        let stopped = await js("return __remarpPresenter.pen('off')") as? [String: Any]
        expect(stopped?["active"] as? Bool == false, "pen turns off")
        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
}

MainActor.assumeIsolated {
    let args = CommandLine.arguments
    guard args.count >= 2 else { print("usage: PresenterCheck <deck .md or .html>"); exit(2) }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        do {
            let store = LocalDeckStore()
            let deck = try await store.importDeck(at: URL(fileURLWithPath: args[1]))
            let address = try await store.address(for: deck)
            let notes = deck.slides.first { $0.notes.contains("↓") }?.notes ?? deck.slides.first?.notes ?? ""
            let check = Check(notes: notes)
            objc_setAssociatedObject(app, "check", check, .OBJC_ASSOCIATION_RETAIN)
            check.view.open(address)
        } catch {
            print("FAIL import: \(error.localizedDescription)"); exit(1)
        }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 90) { print("FAIL timeout"); exit(1) }
    app.run()
}
