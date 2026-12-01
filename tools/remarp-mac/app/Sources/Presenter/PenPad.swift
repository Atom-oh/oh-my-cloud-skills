import AppKit

/// The current-slide preview in the presenter window. It shows the latest snapshot of the
/// audience deck and, while the deck's pen is on, turns mouse strokes into pen calls with
/// points as 0..1 of the snapshot (the audience viewport). The stroke is drawn here at once,
/// because the snapshot that carries the deck's own ink arrives later.
@MainActor final class PenPad: NSView {
    var image: NSImage? {
        didSet {
            // Keep the local stroke until a snapshot taken after the deck inked it arrives.
            if let after = clearAfter, Date() >= after { stroke = []; clearAfter = nil }
            needsDisplay = true
        }
    }
    var penOn = false { didSet { window?.invalidateCursorRects(for: self) } }
    var inkColor = NSColor.systemRed
    var drawsInk = true
    var onPen: ((String, CGFloat, CGFloat) -> Void)?
    private var stroke: [NSPoint] = []
    private var clearAfter: Date?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Where the snapshot is drawn: aspect fit, centred.
    var imageRect: NSRect {
        guard let size = image?.size, size.width > 0, size.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill(); bounds.fill()
        image?.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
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
        if penOn { addCursorRect(imageRect, cursor: .crosshair) }
    }

    private func send(_ action: String, _ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil), r = imageRect
        guard r.width > 0, r.height > 0 else { return }
        let x = min(max((point.x - r.minX) / r.width, 0), 1), y = min(max((point.y - r.minY) / r.height, 0), 1)
        onPen?(action, x, y)
        if action != "up" { stroke.append(point); needsDisplay = true }
    }
    override func mouseDown(with event: NSEvent) {
        guard penOn else { return }
        stroke = []; clearAfter = nil
        send("down", event)
    }
    override func mouseDragged(with event: NSEvent) { if penOn { send("move", event) } }
    override func mouseUp(with event: NSEvent) {
        guard penOn else { return }
        send("up", event)
        clearAfter = Date().addingTimeInterval(0.6) // later snapshots show the deck's own ink
    }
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
