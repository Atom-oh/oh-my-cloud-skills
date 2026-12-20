import AppKit

/// Shared Astryx light roles. HomeView pins Aqua even when the system uses dark mode.
enum HomeTheme {
    static func hex(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255,
                blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }

    static let body = hex(0xf5f7fa)
    static let surface = hex(0xffffff)
    static let muted = hex(0xeef1f6)
    static let border = hex(0xdde3ec)
    static let borderEmphasized = hex(0xc2ccda)
    static let textPrimary = hex(0x182336)
    static let textSecondary = hex(0x536279)
    static let textError = hex(0xad303c)
    static let errorSurface = hex(0xfdecef)
    static let accent = hex(0x2454d6)
    static let selection = hex(0xe8efff)
    static let selectionText = hex(0x1d43ad)
    static let selectionBorder = hex(0xb8cbfa)

    static let radiusContainer: CGFloat = 12    // --radius-container (0.75rem)
    static let radiusElement: CGFloat = 8       // --radius-element (0.5rem)
    static let radiusInner: CGFloat = 6         // --radius-inner (0.375rem)

    /// The 4 pt spacing scale: step n is n × 4 pt (--spacing-n).
    static func space(_ step: CGFloat) -> CGFloat { step * 4 }

    static let titleFont = NSFont.systemFont(ofSize: 22, weight: .semibold)   // --font-size-xl
    static let headingFont = NSFont.systemFont(ofSize: 15, weight: .semibold)
    static let bodyFont = NSFont.systemFont(ofSize: 13)
    static let captionFont = NSFont.systemFont(ofSize: 11.5)

    @MainActor static func label(_ text: String, font: NSFont = bodyFont, color: NSColor = textPrimary, wraps: Bool = false) -> NSTextField {
        let field = wraps ? HomeWrappingLabel(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        field.font = font
        field.textColor = color
        if !wraps { field.lineBreakMode = .byTruncatingTail }
        return field
    }
}

/// A wrapping label that wraps at the width layout gives it. Its height follows from that width
/// in every layout pass, never from an earlier, narrower one.
final class HomeWrappingLabel: NSTextField {
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if newSize.width > 0, abs(preferredMaxLayoutWidth - newSize.width) > 0.5 {
            preferredMaxLayoutWidth = newSize.width
        }
    }
}

/// A vertical stack whose full-width rows keep their width across hiding: the stack detaches a
/// hidden row, which drops its constraints, and attaches it again when it shows.
final class HomeStack: NSStackView {
    private var insets: [ObjectIdentifier: CGFloat] = [:]

    /// Add `view` as a row as wide as the stack less `inset`.
    func addFullWidth(_ view: NSView, inset: CGFloat) {
        insets[ObjectIdentifier(view)] = inset
        addArrangedSubview(view)
    }

    func insertFullWidth(_ view: NSView, at index: Int) {
        insets[ObjectIdentifier(view)] = 0
        insertArrangedSubview(view, at: index)
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        guard let inset = insets[ObjectIdentifier(subview)] else { return }
        subview.widthAnchor.constraint(equalTo: widthAnchor, constant: -inset).isActive = true
    }
}

/// A home card: the surface colour, a hairline border and the container radius.
final class HomeCard: NSView {
    let content = HomeStack()

    init(label: String) {
        super.init(frame: .zero)
        wantsLayer = true
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = HomeTheme.space(3)
        content.edgeInsets = NSEdgeInsets(top: HomeTheme.space(4), left: HomeTheme.space(4),
                                          bottom: HomeTheme.space(4), right: HomeTheme.space(4))
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(label)
    }
    required init?(coder: NSCoder) { fatalError("HomeCard is built in code") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = HomeTheme.surface.cgColor
        layer?.borderColor = HomeTheme.border.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = HomeTheme.radiusContainer
    }

    /// Add a full-width row.
    func add(_ view: NSView) {
        content.addFullWidth(view, inset: 2 * HomeTheme.space(4))
    }
}

/// A small pill: the kind of a recent row, or the audience of a server deck.
final class HomeBadge: NSView {
    let text = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        text.font = .systemFont(ofSize: 11, weight: .medium)
        text.textColor = HomeTheme.textSecondary
        text.lineBreakMode = .byTruncatingTail
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: HomeTheme.space(2)),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -HomeTheme.space(2)),
            text.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.init(300), for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError("HomeBadge is built in code") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = HomeTheme.muted.cgColor
        layer?.borderColor = HomeTheme.border.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = HomeTheme.radiusInner
    }
}

/// AppKit can ignore bezelColor on rounded buttons. Paint the bezel while retaining the
/// native button's sizing, symbol placement, keyboard focus ring and disabled appearance.
final class HomeActionButton: NSButton {
    private let destructive: Bool

    init(title: String, destructive: Bool = false) {
        self.destructive = destructive
        super.init(frame: .zero)
        self.title = title
    }
    required init?(coder: NSCoder) { fatalError("HomeActionButton is built in code") }

    override var isEnabled: Bool {
        didSet { if oldValue != isEnabled { applyTint() } }
    }

    // Configure the title after HomeView assigns the button's final control size.
    func applyTint() {
        let tint = destructive ? HomeTheme.textError : HomeTheme.surface
        contentTintColor = isEnabled ? tint : nil
        let titleFont = font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize(for: controlSize))
        var attributes: [NSAttributedString.Key: Any] = [.font: titleFont]
        if isEnabled { attributes[.foregroundColor] = tint }
        attributedTitle = NSAttributedString(string: title, attributes: attributes)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isEnabled, let cell else {
            super.draw(dirtyRect)
            return
        }
        // A large rounded bezel extends 2 pt above and below its alignment rectangle
        // on macOS 15. Keep the hit area intact and clip the paint to smaller frames.
        let aligned = alignmentRect(forFrame: bounds)
        let face = aligned.insetBy(dx: 0, dy: -2).intersection(bounds)
        let rect = destructive ? face.insetBy(dx: 0.5, dy: 0.5) : face
        let bezel = NSBezierPath(roundedRect: rect, xRadius: HomeTheme.radiusElement,
                                 yRadius: HomeTheme.radiusElement)
        if destructive {
            (cell.isHighlighted ? HomeTheme.errorSurface : HomeTheme.surface).setFill()
            bezel.fill()
            HomeTheme.textError.setStroke()
            bezel.stroke()
        } else {
            (cell.isHighlighted ? HomeTheme.selectionText : HomeTheme.accent).setFill()
            bezel.fill()
        }
        cell.drawInterior(withFrame: bounds, in: self)
    }
}
