import AppKit

/// Translated captions at the bottom centre of the slide, as a video player shows subtitles. It
/// lies inside the deck view, so it is in the slide window a video call shares, follows the deck
/// to another window, and lets every click through.
final class CaptionView: NSView {
    var lines: [String] = [] {
        didSet {
            guard lines != oldValue else { return }
            isHidden = lines.isEmpty
            setAccessibilityLabel(lines.joined(separator: " "))
            needsDisplay = true
        }
    }

    init() {
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    struct Placement {
        let text: NSAttributedString
        let box: NSRect, inner: NSRect
        let rows: Int
    }

    /// The text and its box in a flipped view of `size`: at most three rows. When there is more,
    /// the older line goes first, then the text gets smaller, and last its end is cut.
    static func placement(_ lines: [String], in size: NSSize) -> Placement? {
        guard let last = lines.last, !last.isEmpty, size.width > 40, size.height > 40 else { return nil }
        let base = max(size.height * 0.043, 11), width = (size.width * 0.8).rounded(.down)
        let choices = [(lines.joined(separator: "\n"), base), (last, base), (last, base * 0.85), (last, base * 0.7)]
        for (index, (string, points)) in choices.enumerated() {
            let font = NSFont.systemFont(ofSize: points, weight: .medium)
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byWordWrapping
            paragraph.lineBreakStrategy = .hangulWordPriority
            let text = NSAttributedString(string: string, attributes: [
                .font: font, .foregroundColor: NSColor.white, .paragraphStyle: paragraph])
            func measure(_ string: NSAttributedString) -> NSSize {
                string.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                    options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).size
            }
            let row = measure(NSAttributedString(string: "가g", attributes: text.attributes(at: 0, effectiveRange: nil))).height
            let full = measure(text), rows = Int((full.height / row).rounded())
            guard rows <= 3 || index == choices.count - 1 else { continue }
            let shown = NSSize(width: min(ceil(full.width), width), height: ceil(row * CGFloat(min(rows, 3))))
            let pad = NSSize(width: ceil(points * 0.5), height: ceil(points * 0.25))
            let box = NSRect(x: ((size.width - shown.width) / 2 - pad.width).rounded(),
                             y: (size.height * 0.94 - shown.height - pad.height * 2).rounded(),
                             width: shown.width + pad.width * 2, height: shown.height + pad.height * 2)
            return Placement(text: text, box: box, inner: box.insetBy(dx: pad.width, dy: pad.height), rows: min(rows, 3))
        }
        return nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let place = Self.placement(lines, in: bounds.size) else { return }
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: place.box, xRadius: 4, yRadius: 4).fill()
        place.text.draw(with: place.inner, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
    }
}
