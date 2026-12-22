import AppKit
import WebKit

/// The app's own pen, for decks without the Remarp deck pen (HTML pages made by other tools).
/// Nothing is added to the page: the ink lives here and is drawn by a native view on top of the
/// audience deck and over the presenter's preview.
///
/// Each stroke belongs to one slide and is kept in 0..1 of that slide's box, so it stays on the
/// slide when the window is resized, the deck scales itself, the screens are swapped, the deck
/// moves between the audience window and the rehearsal preview, or the page scrolls. The boxes
/// come from the adapter's `__remarpFrames()` (app/compat.js): the current slide element of a
/// deck, or every block of a scrolling page that is on screen.
@MainActor final class InkModel {
    struct Stroke {
        /// Unique for the session, so a delayed laser fade finds its own stroke.
        var id: Int
        var mode: String
        var color: NSColor
        var points: [CGPoint]
    }
    /// A slide's box in the deck view's CSS pixels.
    struct Frame: Equatable { var slide: Int; var rect: CGRect }
    struct Frames: Equatable {
        var size: CGSize
        var current: Int
        var rects: [Frame]
    }

    static let modes = ["laser", "pen", "highlighter", "eraser"]
    private(set) var strokes: [Int: [Stroke]] = [:]
    private(set) var frames: Frames?
    var active = false { didSet { changed() } }
    var mode = "pen" { didSet { changed() } }
    var color: NSColor = .systemRed
    private var drawing: (slide: Int, id: Int)?
    private var nextID = 0
    /// Redraw whatever shows the ink.
    var onChange: (() -> Void)?

    var hasInk: Bool { strokes.values.contains { !$0.isEmpty } }

    private func changed() { onChange?() }

    /// Read the boxes the adapter reports; false when the page gave nothing usable.
    @discardableResult func update(_ value: Any?) -> Bool {
        guard let d = value as? [String: Any], let w = (d["width"] as? NSNumber)?.doubleValue,
              let h = (d["height"] as? NSNumber)?.doubleValue, w.isFinite, h.isFinite, w > 0, h > 0,
              let rows = d["rects"] as? [[String: Any]], rows.count <= 500 else { return false }
        let rects: [Frame] = rows.compactMap { r in
            guard let i = (r["i"] as? NSNumber)?.intValue, i >= 0,
                  let x = (r["x"] as? NSNumber)?.doubleValue, let y = (r["y"] as? NSNumber)?.doubleValue,
                  let rw = (r["w"] as? NSNumber)?.doubleValue, let rh = (r["h"] as? NSNumber)?.doubleValue,
                  [x, y, rw, rh].allSatisfy(\.isFinite), rw > 0, rh > 0 else { return nil }
            return Frame(slide: i, rect: CGRect(x: x, y: y, width: rw, height: rh))
        }
        let next = Frames(size: CGSize(width: w, height: h), current: (d["current"] as? NSNumber)?.intValue ?? 0, rects: rects)
        if next != frames { frames = next; changed() }
        return true
    }

    /// The slide box under a point given as 0..1 of the deck view, and the point in 0..1 of it.
    /// The current slide wins where boxes overlap (a cross-fade); a point outside every box
    /// belongs to the current slide.
    private func locate(_ fx: CGFloat, _ fy: CGFloat) -> (slide: Int, point: CGPoint, rect: CGRect)? {
        guard let f = frames else { return nil }
        let p = CGPoint(x: fx * f.size.width, y: fy * f.size.height)
        let hit = f.rects.first { $0.slide == f.current && $0.rect.contains(p) } ?? f.rects.first { $0.rect.contains(p) }
            ?? f.rects.first { $0.slide == f.current }
        let frame = hit ?? Frame(slide: max(f.current, 0), rect: CGRect(origin: .zero, size: f.size))
        let r = frame.rect
        return (frame.slide, CGPoint(x: (p.x - r.minX) / r.width, y: (p.y - r.minY) / r.height), r)
    }

    /// Pen input with the point in 0..1 of the deck view.
    func input(_ action: String, _ fx: CGFloat, _ fy: CGFloat) {
        guard active, let (slide, point, rect) = locate(fx, fy) else { return }
        switch (mode, action) {
        case ("eraser", "down"), ("eraser", "move"):
            erase(slide: slide, at: point, radius: 14 / max(rect.height, 1), aspect: rect.width / max(rect.height, 1))
        case ("eraser", _):
            break
        case (_, "down"):
            nextID += 1
            strokes[slide, default: []].append(Stroke(id: nextID, mode: mode, color: color, points: [point]))
            drawing = (slide, nextID)
            changed()
        case (_, "move"):
            guard let d = drawing, var list = strokes[d.slide], let index = list.firstIndex(where: { $0.id == d.id }) else { return }
            // A stroke stays on the slide it began on, in that slide's coordinates.
            let p = d.slide == slide ? point : project(fx, fy, onto: d.slide) ?? point
            list[index].points.append(p)
            strokes[d.slide] = list
            changed()
        case (_, "up"):
            if let d = drawing, strokes[d.slide]?.first(where: { $0.id == d.id })?.mode == "laser" { fadeLaser(d) }
            drawing = nil
        default:
            break
        }
    }

    private func project(_ fx: CGFloat, _ fy: CGFloat, onto slide: Int) -> CGPoint? {
        guard let f = frames, let r = f.rects.first(where: { $0.slide == slide })?.rect else { return nil }
        return CGPoint(x: (fx * f.size.width - r.minX) / r.width, y: (fy * f.size.height - r.minY) / r.height)
    }

    /// A laser trace disappears shortly after the button comes up.
    private func fadeLaser(_ d: (slide: Int, id: Int)) {
        let points = strokes[d.slide]?.first(where: { $0.id == d.id })?.points.count ?? 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            MainActor.assumeIsolated {
                guard let self = self, var list = self.strokes[d.slide],
                      let index = list.firstIndex(where: { $0.id == d.id }), list[index].points.count == points else { return }
                list.remove(at: index)
                self.strokes[d.slide] = list
                self.changed()
            }
        }
    }

    private func erase(slide: Int, at p: CGPoint, radius: CGFloat, aspect: CGFloat) {
        guard let list = strokes[slide] else { return }
        let kept = list.filter { stroke in
            !stroke.points.contains { q in hypot((q.x - p.x) * aspect, q.y - p.y) <= radius }
        }
        if kept.count != list.count { strokes[slide] = kept; changed() }
    }

    /// Clear the slide on screen (every block on screen of a scrolling page).
    func clearShown() {
        drawing = nil
        let shown = Set((frames?.rects ?? []).map(\.slide) + [frames?.current ?? 0])
        shown.forEach { strokes[$0] = [] }
        changed()
    }

    /// Draw the ink of every slide on screen. `target` is where the deck view's viewport sits in
    /// the drawing view's (flipped) coordinates.
    func draw(in target: CGRect) {
        guard let f = frames, f.size.width > 0, target.width > 0 else { return }
        let scale = target.width / f.size.width
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: target).addClip()
        for frame in f.rects {
            guard let list = strokes[frame.slide], !list.isEmpty else { continue }
            let r = frame.rect
            let box = CGRect(x: target.minX + r.minX * scale, y: target.minY + r.minY * scale,
                             width: r.width * scale, height: r.height * scale)
            for stroke in list where !stroke.points.isEmpty {
                let path = NSBezierPath()
                let pts = stroke.points.map { CGPoint(x: box.minX + $0.x * box.width, y: box.minY + $0.y * box.height) }
                path.move(to: pts[0])
                if pts.count == 1 { path.line(to: CGPoint(x: pts[0].x + 0.1, y: pts[0].y)) }
                pts.dropFirst().forEach { path.line(to: $0) }
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                let unit = max(box.height / 720, 0.2)
                switch stroke.mode {
                case "highlighter":
                    path.lineWidth = 18 * unit
                    stroke.color.withAlphaComponent(0.35).setStroke()
                case "laser":
                    path.lineWidth = 6 * unit
                    NSColor.systemRed.withAlphaComponent(0.85).setStroke()
                default:
                    path.lineWidth = 4 * unit
                    stroke.color.setStroke()
                }
                path.stroke()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// The ink on top of a deck view, filling it. It takes the mouse only while the pen is on and
/// the deck is on the audience screen; otherwise every click reaches the page underneath.
@MainActor final class InkView: NSView {
    let model: InkModel
    /// Whether this view may take pen input itself (the deck is shown full screen).
    var acceptsInput: () -> Bool = { false }
    init(model: InkModel) {
        self.model = model
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        model.active && acceptsInput() ? super.hitTest(point) : nil
    }
    override func draw(_ dirtyRect: NSRect) { model.draw(in: bounds) }
    override func resetCursorRects() {
        if model.active && acceptsInput() { addCursorRect(bounds, cursor: .crosshair) }
    }
    private func send(_ action: String, _ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard bounds.width > 0, bounds.height > 0 else { return }
        model.input(action, min(max(p.x / bounds.width, 0), 1), min(max(p.y / bounds.height, 0), 1))
    }
    override func mouseDown(with event: NSEvent) { send("down", event) }
    override func mouseDragged(with event: NSEvent) { send("move", event) }
    override func mouseUp(with event: NSEvent) { send("up", event) }
}

/// The native pen in a presentation: used when the deck has no deck pen of its own.
extension PresentationController {
    /// Install the ink view on the audience deck and keep the slide boxes current.
    func startNativePen() {
        guard !ended, nativeInk == nil else { return }
        let model = InkModel()
        nativeInk = model
        let view = InkView(model: model)
        view.frame = player.bounds
        view.acceptsInput = { [weak self] in
            guard let self = self else { return false }
            return self.current.liveView == nil && self.audience.isVisible
        }
        // The phone can black out the audience before the first pen action.
        if blank.superview === player {
            player.addSubview(view, positioned: .below, relativeTo: blank)
        } else {
            player.addSubview(view)
        }
        inkView = view
        current.ink = model
        model.onChange = { [weak self, weak view] in
            if let view = view {
                view.needsDisplay = true
                view.window?.invalidateCursorRects(for: view)
            }
            self?.current.needsDisplay = true
        }
        // Boxes move with resizing, scaling, scrolling and slide changes: follow them at 30 Hz
        // while the pen is on, and at 5 Hz while ink is only shown.
        inkTick = 0
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.inkTick += 1
                guard self.nativeInk?.active == true || self.inkTick % 6 == 0 else { return }
                self.refreshFrames()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        inkTimer = t
        refreshFrames()
    }

    func refreshFrames(force: Bool = false) {
        guard let model = nativeInk, !ended, !framesBusy, force || model.active || model.hasInk else { return }
        framesBusy = true
        player.evaluateJavaScript("typeof __remarpFrames === 'function' ? __remarpFrames() : null") { [weak self] value, _ in
            guard let self = self else { return }
            self.framesBusy = false
            if !model.update(value) {
                // No boxes: the whole view is the current slide.
                let size = self.player.bounds.size
                model.update(["width": size.width, "height": size.height, "current": max(self.slideIndex, 0),
                              "rects": [["i": max(self.slideIndex, 0), "x": 0, "y": 0, "w": size.width, "h": size.height]]])
            }
        }
    }

    func stopNativePen() {
        inkTimer?.invalidate(); inkTimer = nil
        inkView?.removeFromSuperview(); inkView = nil
        current.ink = nil
        nativeInk = nil
    }

    /// Handle a pen action with the app's own pen and show its state in the toolbar.
    func nativePen(_ action: String, _ a: Any, _ b: Any) {
        startNativePen()
        guard let model = nativeInk else { return }
        switch action {
        case "mode":
            let mode = a as? String ?? "pen"
            if InkModel.modes.contains(mode) {
                model.mode = mode
                model.active = true
            } else {
                flashCue("돋보기는 Remarp 덱에서만 쓸 수 있습니다. 이 덱에서는 펜, 형광펜, 레이저, 지우개를 쓸 수 있습니다.")
            }
        case "color":
            let i = a as? Int ?? 0
            model.color = penPalette.indices.contains(i) ? NSColor(hex: penPalette[i]) ?? .systemRed : .systemRed
            nativeColor = i
        case "clear": model.clearShown()
        case "off": model.active = false
        case "down", "move", "up":
            if let x = a as? CGFloat, let y = b as? CGFloat { model.input(action, x, y) }
            else if let x = (a as? NSNumber).map({ CGFloat($0.doubleValue) }), let y = (b as? NSNumber).map({ CGFloat($0.doubleValue) }) { model.input(action, x, y) }
        default: break
        }
        refreshFrames(force: true)
        showPen(active: model.active, mode: model.mode, color: nativeColor)
        // The model draws the stroke itself, in the preview and on the audience screen.
        current.drawsInk = false
        if let view = inkView { view.window?.invalidateCursorRects(for: view) }
    }

    /// Show a short message under the arrows instead of the step cue for a moment.
    func flashCue(_ text: String, for seconds: TimeInterval = 3) {
        cue.isHidden = false
        cue.stringValue = text
        cue.textColor = .systemOrange
        cueHeld = Date().addingTimeInterval(seconds)
    }
}
