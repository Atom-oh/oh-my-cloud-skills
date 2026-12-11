import AppKit

/// The editing inspector for the current slide: source, notes, text size, save and revert, and
/// AI suggestions. Collapsed by default; off for presentation-only decks.
@MainActor final class InspectorViewController: NSViewController, NSTextViewDelegate, NSTextFieldDelegate {
    let source = NSTextView(), notes = NSTextView()
    let sizeField = NSTextField(), scope = NSPopUpButton()
    let saveButton = NSButton(title: "저장", target: nil, action: nil)
    let revertButton = NSButton(title: "되돌리기", target: nil, action: nil)
    let provider = NSPopUpButton()
    let suggestButton = NSButton(title: "수정 제안…", target: nil, action: nil)
    let animateButton = NSButton(title: "애니메이션…", target: nil, action: nil)
    let settingsButton = NSButton(title: "설정…", target: nil, action: nil)
    private(set) var buffer: EditBuffer?
    private var editable = false
    /// A save is running: nothing can be typed until it returns.
    var busy = false { didSet { refreshEnabled() } }
    /// An AI suggestion is running: no second request.
    var suggesting = false { didSet { refreshEnabled() } }

    var onChange: (() -> Void)?
    var onSave: (() -> Void)?
    var onRevert: (() -> Void)?
    var onSuggest: ((_ provider: String) -> Void)?
    var onAnimate: ((_ provider: String) -> Void)?
    var onSettings: (() -> Void)?

    override func loadView() {
        let pane = NSView()
        let sourceBox = textBox(source, monospaced: true)
        let notesBox = textBox(notes, monospaced: false)
        sizeField.placeholderString = "기본값"
        sizeField.delegate = self
        sizeField.widthAnchor.constraint(equalToConstant: 64).isActive = true
        scope.addItems(withTitles: ["이 슬라이드", "전체 덱"])
        scope.target = self
        scope.action = #selector(scopeChanged)
        provider.addItems(withTitles: Settings.providers)
        provider.selectItem(withTitle: UserDefaults.standard.string(forKey: "provider") ?? "Claude")
        for (button, action) in [(saveButton, #selector(save)), (revertButton, #selector(revert)),
                                 (suggestButton, #selector(suggest)), (animateButton, #selector(animate)),
                                 (settingsButton, #selector(settings))] {
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
        }
        saveButton.toolTip = "저장 (⌘S)"
        let sizeRow = NSStackView(views: [sizeField, NSTextField(labelWithString: "px"), scope])
        let actions = NSStackView(views: [revertButton, NSView(), saveButton])
        animateButton.toolTip = "기법을 골라 이 슬라이드를 애니메이션으로 바꾸는 제안을 받거나 Claude Code로 넘깁니다"
        let ai = NSStackView(views: [provider, settingsButton, NSView(), animateButton, suggestButton])
        let column = NSStackView(views: [
            caption("슬라이드 원본"), sourceBox,
            caption("발표자 노트"), notesBox,
            caption("본문 글자 크기"), sizeRow,
            actions, separator(),
            caption("AI 수정 제안"), ai,
        ])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.setCustomSpacing(16, after: sizeRow)
        column.setCustomSpacing(16, after: actions)
        column.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(column)
        for wide in [sourceBox, notesBox, actions, ai] as [NSView] {
            wide.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: pane.safeAreaLayoutGuide.topAnchor, constant: 12),
            column.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 14),
            column.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -14),
            column.bottomAnchor.constraint(lessThanOrEqualTo: pane.bottomAnchor, constant: -14),
            sourceBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
            notesBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 140),
            sourceBox.heightAnchor.constraint(equalTo: notesBox.heightAnchor, multiplier: 1.6),
        ])
        view = pane
    }

    private func caption(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    private func textBox(_ text: NSTextView, monospaced: Bool) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        text.isRichText = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.font = monospaced ? .monospacedSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 13)
        text.textContainerInset = NSSize(width: 6, height: 6)
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.delegate = self
        scroll.documentView = text
        return scroll
    }

    func load(_ buffer: EditBuffer, editable: Bool) {
        _ = view
        self.buffer = buffer
        source.string = buffer.body
        notes.string = buffer.notes
        sizeField.stringValue = buffer.size
        scope.selectItem(at: buffer.allSlides ? 1 : 0)
        self.editable = editable
        refreshEnabled()
    }

    private func refreshEnabled() {
        let open = editable && !busy
        for control in [saveButton, revertButton, settingsButton, sizeField, scope, provider] as [NSControl] {
            control.isEnabled = open
        }
        suggestButton.isEnabled = open && !suggesting
        animateButton.isEnabled = open && !suggesting
        source.isEditable = open
        notes.isEditable = open
    }

    /// Put an applied suggestion into the buffer and its view.
    func apply(_ text: String, toNotes: Bool) {
        if toNotes { notes.string = text } else { source.string = text }
        sync()
    }

    private func sync() {
        buffer?.body = source.string
        buffer?.notes = notes.string
        buffer?.size = sizeField.stringValue
        onChange?()
    }

    func textDidChange(_ notification: Notification) { sync() }
    func controlTextDidChange(_ notification: Notification) { sync() }

    @objc private func scopeChanged() {
        buffer?.allSlides = scope.indexOfSelectedItem == 1
        sizeField.stringValue = buffer?.size ?? ""
        onChange?()
    }
    @objc private func save() { onSave?() }
    @objc private func revert() { onRevert?() }
    @objc private func suggest() { onSuggest?(selectedProvider()) }
    @objc private func animate() { onAnimate?(selectedProvider()) }
    private func selectedProvider() -> String {
        let name = provider.titleOfSelectedItem ?? "Claude"
        UserDefaults.standard.set(name, forKey: "provider")
        return name
    }
    @objc private func settings() { onSettings?() }
}
