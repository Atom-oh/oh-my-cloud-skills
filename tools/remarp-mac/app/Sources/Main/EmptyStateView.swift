import AppKit

/// Shown when no deck is open.
final class EmptyStateView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        let symbol = NSImageView()
        symbol.image = NSImage(systemSymbolName: "rectangle.on.rectangle.angled", accessibilityDescription: nil)
        symbol.symbolConfiguration = .init(pointSize: 56, weight: .light)
        symbol.contentTintColor = .tertiaryLabelColor
        let title = NSTextField(labelWithString: "Remarp 덱 열기")
        title.font = .systemFont(ofSize: 22, weight: .semibold)
        let detail = NSTextField(wrappingLabelWithString: "Remarp 원본, 빌드한 HTML 또는 프로젝트 폴더를 가져오거나, 웹에 올린 덱의 URL을 여세요.")
        detail.alignment = .center
        detail.textColor = .secondaryLabelColor
        let open = NSButton(title: "가져오기…", target: nil, action: #selector(DeckActions.importDeck(_:)))
        open.bezelStyle = .rounded
        open.keyEquivalent = "\r"
        let recent = NSButton(title: "최근 작업본", target: nil, action: #selector(DeckActions.openRecentDeck(_:)))
        recent.bezelStyle = .rounded
        let web = NSButton(title: "URL 열기…", target: nil, action: #selector(DeckActions.openURL(_:)))
        web.bezelStyle = .rounded
        let buttons = NSStackView(views: [recent, web, open])
        buttons.spacing = 10
        let column = NSStackView(views: [symbol, title, detail, buttons])
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = 12
        column.setCustomSpacing(20, after: detail)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.centerXAnchor.constraint(equalTo: centerXAnchor),
            column.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -20),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        ])
    }
    required init?(coder: NSCoder) { fatalError("EmptyStateView is built in code") }
}
