import AppKit

/// Astryx Butter, light: the token values of the platform's generated butter.css as AppKit
/// colours, for the home only. The home pins the aqua appearance, so these never sit under the
/// dark system label colours. Text colours meet WCAG AA on `surface` and `body`.
enum HomeTheme {
    static func hex(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255,
                blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }

    static let body = hex(0xfdfbe4)             // --color-background-body
    static let surface = hex(0xffffff)          // --color-background-surface, --color-background-card
    static let muted = hex(0xf3f2e2)            // --color-background-muted
    static let border = hex(0xe5e3d4)           // --color-border
    static let borderEmphasized = hex(0xc7c4b2) // --color-border-emphasized
    static let textPrimary = hex(0x1d1c11)      // --color-text-primary
    static let textSecondary = hex(0x605f52)    // --color-text-secondary
    static let textError = hex(0x6f1400)        // --color-text-error
    static let accent = hex(0x225bff)           // --color-accent

    /// A badge: --color-background-*, --color-border-* and --color-text-* of one hue.
    struct Tone {
        let background: NSColor, border: NSColor, text: NSColor
    }
    static let blue = Tone(background: hex(0xdbe1ff), border: hex(0xbdc5eb), text: hex(0x203a6c))
    static let green = Tone(background: hex(0xcaeec8), border: hex(0xa2d7a0), text: hex(0x004a05))
    static let orange = Tone(background: hex(0xffdcb6), border: hex(0xf2bd81), text: hex(0x622e00))
    static let gray = Tone(background: hex(0xf0edd4), border: hex(0xd6d3b8), text: hex(0x4a4732))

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

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        guard let inset = insets[ObjectIdentifier(subview)] else { return }
        subview.widthAnchor.constraint(equalTo: widthAnchor, constant: -inset).isActive = true
    }
}

/// A Butter card: the surface colour, a hairline border and the container radius.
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
    var tone = HomeTheme.gray { didSet { needsDisplay = true; text.textColor = tone.text } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        text.font = .systemFont(ofSize: 11, weight: .medium)
        text.textColor = tone.text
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
        layer?.backgroundColor = tone.background.cgColor
        layer?.borderColor = tone.border.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = HomeTheme.radiusInner
    }
}
