// The app's own pen on HTML pages Remarp did not build. Mouse input goes to this process's own
// windows only (NSWindow.sendEvent), from a test bundle (dev.remarp.check.pen). Checks: the ink
// sits where it was drawn on the slide after a resize, a screen swap (rehearsal preview) and slide
// moves; it follows a scrolling page; the eraser and clear remove it; with the pen off a click
// reaches the page again. Run by scripts/check.sh, which wraps the executable in the bundle:
//   PenCheck.app/Contents/MacOS/pen-check <folder holding a copy of tests/fixtures/general> [evidence dir]
import AppKit
import WebKit

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

/// The centre of the ink drawn in `view` (its own coordinates, top-left origin), or nil.
@MainActor func inkCentre(_ view: NSView) -> CGPoint? {
    guard view.bounds.width > 0, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: rep)
    var sx = 0.0, sy = 0.0, n = 0.0
    let scaleX = view.bounds.width / CGFloat(rep.pixelsWide), scaleY = view.bounds.height / CGFloat(rep.pixelsHigh)
    // A horizontal stroke in the single-display rehearsal preview can be just one
    // antialiased pixel tall. Sample every row and weight its coverage by alpha.
    for y in 0..<rep.pixelsHigh {
        for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
            guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0, c.redComponent > 0.6, c.greenComponent < 0.4 else { continue }
            let weight = Double(c.alphaComponent)
            sx += Double(x) * weight
            sy += Double(y) * weight
            n += weight
        }
    }
    guard n > 0 else { return nil }
    return CGPoint(x: sx / n * scaleX, y: sy / n * scaleY)
}

@MainActor func savePNG(_ view: NSView, under deck: WKWebView, _ url: URL) async {
    let config = WKSnapshotConfiguration()
    guard let page = try? await deck.takeSnapshot(configuration: config),
          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    let ink = NSImage(size: view.bounds.size); ink.addRepresentation(rep)
    let out = NSImage(size: view.bounds.size, flipped: false) { rect in
        page.draw(in: rect); ink.draw(in: rect); return true
    }
    if let tiff = out.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
        try? png.write(to: url)
    }
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.regular)
    Dialogs.answer = { _ in false }
    NoteOverrides.store = UserDefaults(suiteName: "remarp.pen-check.\(UUID().uuidString)")!
    ForeignSlides.probe = { await ForeignProbe.slides(at: $0) }
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    let evidence = CommandLine.arguments.count > 2 ? URL(fileURLWithPath: CommandLine.arguments[2]) : nil
    if let evidence = evidence { try? FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true) }
    let main = MainWindowController()
    let opener = ImportController(main: main)
    main.showWindow(nil)
    var log: [String: Any] = ["bundle": Bundle.main.bundleIdentifier ?? ""]

    @MainActor func wait(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
    @MainActor func present(_ file: String) async -> PresentationController? {
        main.session?.stop()
        await wait(300)
        await opener.open(root.appendingPathComponent(file))
        for _ in 0..<100 where !main.stage.isReady { await wait(100) }
        main.present(nil)
        for _ in 0..<50 where main.session == nil { await wait(100) }
        await wait(2000)
        guard let s = main.session else { return nil }
        // The deck on the audience screen (one display: P swaps the rehearsal to it).
        if s.current.liveView != nil { s.togglePresenterView(); await wait(800) }
        return s
    }
    /// A mouse event into one of this app's windows, at `point` in `view`'s coordinates.
    @MainActor func mouse(_ type: NSEvent.EventType, _ point: CGPoint, in view: NSView) {
        guard let window = view.window else { return }
        let at = view.convert(point, to: nil)
        let event = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        window.sendEvent(event)
    }
    @MainActor func drag(_ from: CGPoint, _ to: CGPoint, in view: NSView, steps: Int = 12) async {
        mouse(.leftMouseDown, from, in: view)
        for k in 1...steps {
            let t = CGFloat(k) / CGFloat(steps)
            mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t), in: view)
        }
        mouse(.leftMouseUp, to, in: view)
        await wait(150)
    }
    /// The current slide box in `view` coordinates (the ink view fills the deck view).
    @MainActor func slideBox(_ s: PresentationController, slide: Int? = nil) -> CGRect? {
        guard let f = s.nativeInk?.frames, let ink = s.inkView, f.size.width > 0 else { return nil }
        let want = slide ?? f.current
        guard let r = f.rects.first(where: { $0.slide == want })?.rect else { return nil }
        let k = ink.bounds.width / f.size.width
        return CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k)
    }
    @MainActor func at(_ box: CGRect, _ fx: CGFloat, _ fy: CGFloat) -> CGPoint {
        CGPoint(x: box.minX + fx * box.width, y: box.minY + fy * box.height)
    }
    /// How far the ink's centre is from where it should be, as a share of the slide width.
    @MainActor func offset(_ s: PresentationController, expected fx: CGFloat, _ fy: CGFloat, slide: Int? = nil) async -> CGFloat? {
        await wait(250) // the frames timer runs at 30 Hz
        guard let ink = s.inkView, let box = slideBox(s, slide: slide), let c = inkCentre(ink) else { return nil }
        let e = at(box, fx, fy)
        return hypot(c.x - e.x, c.y - e.y) / box.width
    }

    Task { @MainActor in
        guard Bundle.main.bundleIdentifier == "dev.remarp.check.pen" else {
            print("not running from the test bundle dev.remarp.check.pen"); exit(3)
        }
        // 1. A deck driven by its own script (jsdeck.html), scaled to the window.
        guard let s = await present("jsdeck.html") else { check(false, "the session starts"); exit(1) }
        check(s.audience.isVisible, "the deck is on the audience screen")
        s.toggleBlackout()
        s.pen("mode", "pen")
        await wait(500)
        check(s.usesNativePen && s.nativeInk?.active == true, "a deck without the deck pen gets the app's own pen")
        check(s.nativeInk?.frames?.rects.isEmpty == false, "the adapter reports the slide box")
        guard let ink = s.inkView, let box = slideBox(s) else { check(false, "the ink view and slide box"); exit(1) }
        check(ink.superview === s.player && ink.frame == s.player.bounds, "the ink view lies over the deck, filling it")
        check(s.player.subviews.last === s.blank, "starting the pen keeps the blackout above the ink")
        s.toggleBlackout()
        await wait(200)
        let domBefore = try? await s.player.evaluateJavaScript("document.body.innerHTML.length") as? Int
        await drag(at(box, 0.3, 0.5), at(box, 0.6, 0.5), in: ink)
        let stroke = s.nativeInk?.strokes[0]?.first
        check(s.nativeInk?.strokes[0]?.count == 1, "a stroke is kept for slide 1")
        if let p = stroke?.points.first { check(abs(p.x - 0.3) < 0.01 && abs(p.y - 0.5) < 0.01, "the stroke is stored in slide coordinates (\(p))") }
        var d = await offset(s, expected: 0.45, 0.5)
        log["drawn"] = d ?? -1
        check((d ?? 1) < 0.02, "the ink is drawn where it was drawn (\(d ?? -1))")
        let domAfter = try? await s.player.evaluateJavaScript("document.body.innerHTML.length") as? Int
        check(domBefore != nil && domBefore == domAfter, "the pen adds nothing to the page")
        if let evidence = evidence { await savePNG(ink, under: s.player, evidence.appendingPathComponent("pen-drawn.png")) }

        // Resize: the deck scales itself; the ink stays on the slide.
        let before = slideBox(s)
        s.audience.setFrame(NSRect(x: 80, y: 80, width: 900, height: 620), display: true)
        await wait(600)
        let after = slideBox(s)
        check(before != nil && after != nil && before != after, "the slide box changes with the window (\(before ?? .zero) → \(after ?? .zero))")
        d = await offset(s, expected: 0.45, 0.5)
        log["resized"] = d ?? -1
        check((d ?? 1) < 0.02, "after a resize the ink stays in place on the slide (\(d ?? -1))")
        if let evidence = evidence { await savePNG(ink, under: s.player, evidence.appendingPathComponent("pen-resized.png")) }

        // Slide moves: the ink belongs to slide 1 only.
        s.advance(); await wait(700)
        check(s.nativeInk?.frames?.current == 1, "next moves to slide 2")
        check(inkCentre(ink) == nil, "slide 2 shows no ink of slide 1")
        s.previous(); await wait(700)
        d = await offset(s, expected: 0.45, 0.5)
        log["back"] = d ?? -1
        check((d ?? 1) < 0.02, "back on slide 1 the ink is where it was (\(d ?? -1))")

        // Screen swap: the deck moves into the rehearsal preview, with its ink.
        s.togglePresenterView(); await wait(900)
        // One display: the deck moves into the rehearsal preview. Two: the audience window moves
        // to the other screen and stays shown.
        let live = s.current.liveView === s.player || (NSScreen.screens.count > 1 && s.audience.isVisible)
        check(live, "the swap moves the deck (rehearsal preview or the other screen)")
        d = await offset(s, expected: 0.45, 0.5)
        log["swapped"] = d ?? -1
        check((d ?? 1) < 0.02, "after the swap the ink stays in place (\(d ?? -1))")
        if s.current.liveView === s.player, let pbox = slideBox(s) {
            // Drawing on the preview goes through the presenter pad into the same model.
            let inPad = { (p: CGPoint) in s.current.convert(p, from: ink) }
            await drag(inPad(at(pbox, 0.3, 0.7)), inPad(at(pbox, 0.6, 0.7)), in: s.current)
            check(s.nativeInk?.strokes[0]?.count == 2, "a stroke drawn on the presenter preview is kept for the slide")
            if let evidence = evidence { await savePNG(ink, under: s.player, evidence.appendingPathComponent("pen-rehearsal.png")) }
            s.togglePresenterView(); await wait(900)
        }

        // Eraser: a drag across the strokes removes them.
        s.pen("mode", "eraser"); await wait(200)
        if let b = slideBox(s) {
            await drag(at(b, 0.2, 0.5), at(b, 0.7, 0.5), in: ink, steps: 30)
            await drag(at(b, 0.2, 0.7), at(b, 0.7, 0.7), in: ink, steps: 30)
        }
        check(s.nativeInk?.strokes[0]?.isEmpty == true, "the eraser removes the strokes it crosses")
        await wait(250)
        check(inkCentre(ink) == nil, "erased ink is no longer drawn")
        // Clear: C (or 모두 지우기) empties the slide.
        s.pen("mode", "pen"); await wait(200)
        if let b = slideBox(s) { await drag(at(b, 0.2, 0.3), at(b, 0.5, 0.3), in: ink) }
        check(s.nativeInk?.strokes[0]?.count == 1, "a new stroke")
        s.pen("clear"); await wait(250)
        check(s.nativeInk?.strokes[0]?.isEmpty == true && inkCentre(ink) == nil, "clear removes the slide's ink")
        s.pen("mode", "magnifier"); await wait(200)
        check(s.cue.stringValue.contains("돋보기"), "the magnifier is explained as not available (\(s.cue.stringValue))")

        // 2. Clicks: with the pen on the page gets none; off, the page's own button works.
        guard let r = await present("relative/index.html") else { check(false, "the second session starts"); exit(1) }
        r.pen("mode", "pen"); await wait(400)
        let rect = try? await r.player.callAsyncJavaScript(
            "const b = document.getElementById('next').getBoundingClientRect(); return [b.left + b.width / 2, b.top + b.height / 2]",
            arguments: [:], in: nil, contentWorld: .page) as? [Double]
        guard let button = rect, button.count == 2, let rink = r.inkView else { check(false, "the page's button"); exit(1) }
        let point = CGPoint(x: button[0], y: button[1])
        let inInk = rink.convert(point, from: r.player)
        r.audience.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); await wait(300)
        mouse(.leftMouseDown, inInk, in: rink); await wait(80); mouse(.leftMouseUp, inInk, in: rink)
        await wait(400)
        var clicks = try? await r.player.evaluateJavaScript("window.clicks") as? Int
        check(clicks == 0, "with the pen on a click draws instead of pressing the page's button")
        r.pen("off"); await wait(300)
        // The audience screen is the key window while presenting there, as it is for the presenter.
        r.audience.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); await wait(300)
        check(rink.hitTest(rink.convert(inInk, to: rink.superview)) == nil, "with the pen off the ink view takes no mouse")
        let hit = r.audience.contentView?.hitTest(r.audience.contentView!.convert(rink.convert(inInk, to: nil), from: nil))
        check(hit is DeckView, "with the pen off the click lands on the deck (\(hit.map { String(describing: type(of: $0)) } ?? "nil"))")
        mouse(.leftMouseDown, inInk, in: rink); await wait(80); mouse(.leftMouseUp, inInk, in: rink)
        await wait(400)
        clicks = try? await r.player.evaluateJavaScript("window.clicks") as? Int
        check(clicks == 1, "with the pen off the click reaches the page (\(clicks ?? -1))")
        let moved = try? await r.player.evaluateJavaScript("__remarpApi().currentSlide") as? Int
        check(moved == 1, "the page's button moved its own deck")

        // 3. A scrolling page: ink stays on its block as the page scrolls.
        guard let p = await present("scroll.html") else { check(false, "the scroll session starts"); exit(1) }
        p.audience.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        p.pen("mode", "pen"); await wait(400)
        _ = try? await p.player.evaluateJavaScript("__remarpApi().showSlide(1)"); await wait(600)
        guard let pink = p.inkView, let block = slideBox(p, slide: 1) else { check(false, "block 2 on screen"); exit(1) }
        // Keep the stroke visible even after the 160 pt scroll on a small display.
        let start = at(block, 0.4, 0.5)
        let hitView = p.player.hitTest(pink.convert(start, to: p.player.superview))
        check(hitView === pink, "scrolling deck routes the drag to ink (\(String(describing: hitView)), block \(block), ink \(pink.bounds))")
        await drag(start, at(block, 0.6, 0.5), in: pink)
        check(p.nativeInk?.strokes[1]?.count == 1, "a stroke is kept for block 2")
        d = await offset(p, expected: 0.5, 0.5, slide: 1)
        check((d ?? 1) < 0.02, "the ink is on block 2 (\(d ?? -1))")
        let top = slideBox(p, slide: 1)?.minY ?? 0
        _ = try? await p.player.evaluateJavaScript("window.scrollBy(0, 160)"); await wait(500)
        let moved2 = (slideBox(p, slide: 1)?.minY ?? top) - top
        d = await offset(p, expected: 0.5, 0.5, slide: 1)
        log["scrolled"] = d ?? -1
        log["scrolledBy"] = moved2
        check(moved2 < -100 && (d ?? 1) < 0.02, "after scrolling \(Int(moved2)) pt the ink moves with its block (\(d ?? -1))")
        if let evidence = evidence { await savePNG(pink, under: p.player, evidence.appendingPathComponent("pen-scrolled.png")) }
        p.pen("off")
        p.stop()
        check(p.awake == nil && p.inkTimer == nil && p.inkView == nil, "stop releases display and pen resources")
        if let evidence = evidence, let data = try? JSONSerialization.data(withJSONObject: log, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: evidence.appendingPathComponent("pen.json"))
        }
        print(failures == 0 ? "all checks passed" : "\(failures) checks failed")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 180) { print("FAIL timeout"); exit(1) }
}
NSApplication.shared.run()
