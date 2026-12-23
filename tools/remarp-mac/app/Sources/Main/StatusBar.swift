import AppKit

/// The strip under the stage: deck state, version and save state, slide position.
final class StatusBar: NSView {
    let assist = NSButton(title: "Claude로 발표 보완…", target: nil, action: nil)
    let pill = NSTextField(labelWithString: "")
    let info = NSTextField(labelWithString: "")
    let position = NSTextField(labelWithString: "")
    /// The signed-in platform account, empty when signed out.
    let account = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let line = NSBox()
        line.boxType = .separator
        pill.font = .systemFont(ofSize: 11, weight: .semibold)
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 8
        pill.alignment = .center
        for label in [info, account, position] {
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
        }
        account.isHidden = true
        account.lineBreakMode = .byTruncatingTail
        account.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        position.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        assist.controlSize = .small
        assist.bezelStyle = .rounded
        assist.isHidden = true
        info.lineBreakMode = .byTruncatingTail
        info.setContentCompressionResistancePriority(.init(300), for: .horizontal)
        let row = NSStackView(views: [pill, info, NSView(), assist, account, position])
        row.orientation = .horizontal
        row.spacing = 10
        for view in [line, row] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: topAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 0.5),
            heightAnchor.constraint(equalToConstant: 28),
            pill.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
        ])
        update(deck: nil, edited: false, position: 0)
    }
    required init?(coder: NSCoder) { fatalError("StatusBar is built in code") }

    func update(deck: Deck?, edited: Bool, position index: Int) {
        // The strip is a sibling of the Aqua home, outside its appearance hierarchy.
        layer?.backgroundColor = deck == nil ? HomeTheme.body.cgColor : nil
        account.textColor = deck == nil ? HomeTheme.textSecondary : .secondaryLabelColor
        guard let deck = deck else {
            pill.isHidden = true; info.stringValue = ""; position.stringValue = ""; return
        }
        pill.isHidden = false
        pill.stringValue = deck.editable ? "  편집 가능  " : deck.remote != nil ? "  온라인 발표  " : "  발표 전용  "
        let tint: NSColor = deck.editable ? .controlAccentColor : deck.remote != nil ? .systemTeal : .systemOrange
        pill.textColor = tint
        pill.layer?.backgroundColor = tint.withAlphaComponent(0.14).cgColor
        info.stringValue = deck.remote != nil ? "\(deck.remote?.host ?? "") · 인터넷 연결 필요"
            : "v\(deck.version) · " + (edited ? "편집됨" : "저장됨")
        position.stringValue = deck.slides.isEmpty ? "" : "\(min(index, deck.slides.count - 1) + 1) / \(deck.slides.count)"
            + (deck.slides.indices.contains(index) && deck.slides[index].hidden ? " · 숨김" : "")
    }
}
