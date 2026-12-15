import AppKit

/// The current-slide preview in the presenter window. It shows the latest snapshot of the
/// audience deck and, while the deck's pen is on, turns mouse strokes into pen calls with
/// points as 0..1 of the snapshot (the audience viewport). The stroke is drawn here at once,
/// because the snapshot that carries the deck's own ink arrives later.
@MainActor final class PenPad: NSView {
    /// The live audience deck shown in place of snapshots (a rehearsal on one display). It sits
    /// under a transparent layer that draws the ink and takes the mouse, so a click on the
    /// preview never drives the deck.
    private(set) weak var liveView: NSView?
    private lazy var overlay = InkOverlay(pad: self)
    var image: NSImage? {
        didSet {
            // Keep the local stroke until a snapshot taken after the deck inked it arrives.
            if let after = clearAfter, Date() >= after { stroke = []; clearAfter = nil }
            needsDisplay = true
        }
    }
    var penOn = false { didSet { window?.invalidateCursorRects(for: self); window?.invalidateCursorRects(for: overlay) } }
    var inkColor = NSColor.systemRed
    var drawsInk = true
    /// The app's own pen (a deck without the deck pen): its ink is drawn over the snapshot here;
    /// over a live deck, the deck's ink view draws it.
    weak var ink: InkModel?
    var onPen: ((String, CGFloat, CGFloat) -> Void)?
    private var stroke: [NSPoint] = []
    private var clearAfter: Date?
    /// Counts strokes, so a timer started for one stroke never clears the next.
    private var strokeNumber = 0
    /// Whether a locally drawn stroke is still shown over the preview.
    var hasLocalStroke: Bool { !stroke.isEmpty }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func showLive(_ view: NSView?) {
        if let old = liveView, old !== view, old.superview === self { old.removeFromSuperview() }
        liveView = view
        if overlay.superview == nil { addSubview(overlay) }
        if let view = view { addSubview(view, positioned: .below, relativeTo: overlay) }
        needsLayout = true
        needsDisplay = true
        window?.invalidateCursorRects(for: overlay)
    }

    override func layout() {
        super.layout()
        overlay.frame = bounds
        liveView?.frame = imageRect
    }

    /// Where the slide is drawn: aspect fit, centred (16:9 for the live deck).
    var imageRect: NSRect {
        let live = liveView != nil ? NSSize(width: 16, height: 9) : nil
        guard let size = live ?? image?.size, size.width > 0, size.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill(); bounds.fill()
        if liveView == nil {
            image?.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        if overlay.superview == nil { drawInk() }
    }

    /// The pen frame and the stroke in progress (drawn by the overlay when one is in place).
    fileprivate func drawInk() {
        if let ink = ink, liveView == nil { ink.draw(in: imageRect) }
        if penOn {
            NSColor.systemOrange.setStroke()
            let frame = NSBezierPath(rect: imageRect.insetBy(dx: 1, dy: 1)); frame.lineWidth = 2; frame.stroke()
        }
        guard drawsInk, stroke.count > 1 else { return }
        let path = NSBezierPath()
        path.move(to: stroke[0]); stroke.dropFirst().forEach { path.line(to: $0) }
        path.lineWidth = 3; path.lineCapStyle = .round; path.lineJoinStyle = .round
        inkColor.setStroke(); path.stroke()
    }

    override func resetCursorRects() {
        if penOn && overlay.superview == nil { addCursorRect(imageRect, cursor: .crosshair) }
    }
    override var needsDisplay: Bool {
        didSet { if needsDisplay { overlay.needsDisplay = true } }
    }

    fileprivate func send(_ action: String, _ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil), r = imageRect
        guard r.width > 0, r.height > 0 else { return }
        let x = min(max((point.x - r.minX) / r.width, 0), 1), y = min(max((point.y - r.minY) / r.height, 0), 1)
        onPen?(action, x, y)
        if action != "up" { stroke.append(point); needsDisplay = true }
    }
    override func mouseDown(with event: NSEvent) {
        guard penOn else { return }
        stroke = []; clearAfter = nil; strokeNumber += 1
        send("down", event)
    }
    override func mouseDragged(with event: NSEvent) { if penOn { send("move", event) } }
    override func mouseUp(with event: NSEvent) {
        guard penOn else { return }
        send("up", event)
        clearAfter = Date().addingTimeInterval(0.6) // later snapshots show the deck's own ink
        // A live preview gets no snapshots, so the local stroke is cleared on a timer instead;
        // by then the deck draws its own ink (or has cleared it) under the overlay.
        if liveView != nil {
            let drawn = strokeNumber
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self = self, self.liveView != nil, self.strokeNumber == drawn else { return }
                    self.stroke = []; self.clearAfter = nil; self.needsDisplay = true
                }
            }
        }
    }
}

/// The transparent top layer of a live preview: ink, pen frame, cursor and mouse.
@MainActor private final class InkOverlay: NSView {
    weak var pad: PenPad?
    init(pad: PenPad) { self.pad = pad; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) { pad?.drawInk() }
    override func resetCursorRects() {
        if let pad = pad, pad.penOn { addCursorRect(convert(pad.imageRect, from: pad), cursor: .crosshair) }
    }
    override func mouseDown(with event: NSEvent) { pad?.mouseDown(with: event) }
    override func mouseDragged(with event: NSEvent) { pad?.mouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) { pad?.mouseUp(with: event) }
}

extension NSColor {
    /// "#rrggbb", as in the deck pen palette.
    convenience init?(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat(value >> 16 & 0xff) / 255, green: CGFloat(value >> 8 & 0xff) / 255,
                  blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }
}
