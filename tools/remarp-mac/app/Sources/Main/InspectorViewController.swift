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
    /// A page deck: write the saved page back to the HTML file it came from.
    let writeButton = NSButton(title: "원본 HTML에 쓰기…", target: nil, action: nil)
    /// A page deck: one field per text node of the slide, in document order.
    private(set) var textFields: [NSTextField] = []
    private let textList = NSStackView()
    private var sourceBox = NSScrollView(), textsBox = NSScrollView()
    /// Width and height rules of the rows that are hidden for one kind of deck. A hidden row is
    /// detached from the column (so it leaves no gap), which drops its constraints; `applyRules`
    /// adds them again for every row that is shown.
    private var rules: [(view: NSView, constraints: [NSLayoutConstraint])] = []
    private var column = NSStackView()
    /// Height the shown box (source or text list) takes in the laid-out pane.
    var editorHeight: CGFloat { (textsBox.isHidden ? sourceBox : textsBox).frame.height }
    /// Names of shown full-width rows that are not as wide as the column, after layout.
    var narrowRows: [String] {
        view.layoutSubtreeIfNeeded()
        return rules.filter { !$0.view.isHidden && $0.view.frame.width.rounded() != column.frame.width.rounded() }
            .map { String(describing: type(of: $0.view)) + "@\($0.view.frame.width)/\(column.frame.width)" }
    }
    private let sourceCaption = NSTextField(labelWithString: "슬라이드 원본")
    private let notesCaption = NSTextField(labelWithString: "발표자 노트")
    private var hidesForPage: [NSView] = []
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
    var onWriteOrigin: (() -> Void)?

    override func loadView() {
        let pane = NSView()
        sourceBox = textBox(source, monospaced: true)
        let notesBox = textBox(notes, monospaced: false)
        textsBox = textListBox()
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
                                 (settingsButton, #selector(settings)), (writeButton, #selector(writeOrigin))] {
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
        }
        saveButton.toolTip = "저장 (⌘S)"
        let sizeRow = NSStackView(views: [sizeField, NSTextField(labelWithString: "px"), scope])
        let actions = NSStackView(views: [revertButton, NSView(), writeButton, saveButton])
        writeButton.toolTip = "저장한 텍스트를 원래 HTML 파일에 씁니다. 쓰기 전에 지금 파일을 백업합니다"
        animateButton.toolTip = "기법을 골라 이 슬라이드를 애니메이션으로 바꾸는 제안을 받거나 Claude Code로 넘깁니다"
        let ai = NSStackView(views: [provider, settingsButton, NSView(), animateButton, suggestButton])
        style(sourceCaption)
        style(notesCaption)
        let sizeCaption = caption("본문 글자 크기"), aiCaption = caption("AI 수정 제안"), aiSeparator = separator()
        hidesForPage = [sizeCaption, sizeRow, aiSeparator, aiCaption, ai]
        column = NSStackView(views: [
            sourceCaption, sourceBox, textsBox,
            notesCaption, notesBox,
            sizeCaption, sizeRow,
            actions, aiSeparator,
            aiCaption, ai,
        ])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.setCustomSpacing(16, after: sizeRow)
        column.setCustomSpacing(16, after: actions)
        column.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(column)
        for wide in [notesBox, actions] as [NSView] {
            wide.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: pane.safeAreaLayoutGuide.topAnchor, constant: 12),
            column.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 14),
            column.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -14),
            column.bottomAnchor.constraint(lessThanOrEqualTo: pane.bottomAnchor, constant: -14),
            notesBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 140),
        ])
        rules = [
            (sourceBox, [sourceBox.widthAnchor.constraint(equalTo: column.widthAnchor),
                         sourceBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
                         sourceBox.heightAnchor.constraint(equalTo: notesBox.heightAnchor, multiplier: 1.6)]),
            (textsBox, [textsBox.widthAnchor.constraint(equalTo: column.widthAnchor),
                        textsBox.heightAnchor.constraint(equalTo: notesBox.heightAnchor, multiplier: 2.4)]),
            (ai, [ai.widthAnchor.constraint(equalTo: column.widthAnchor)]),
        ]
        show(page: false)
        view = pane
    }

    private func caption(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        style(label)
        return label
    }

    private func style(_ label: NSTextField) {
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
    }

    /// The scrolling list of a page deck's text fields.
    private func textListBox() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        textList.orientation = .vertical
        textList.alignment = .leading
        textList.spacing = 4
        textList.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        textList.translatesAutoresizingMaskIntoConstraints = false
        let clip = FlippedView()
        clip.translatesAutoresizingMaskIntoConstraints = false
        clip.addSubview(textList)
        scroll.documentView = clip
        NSLayoutConstraint.activate([
            clip.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            textList.topAnchor.constraint(equalTo: clip.topAnchor),
            textList.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            textList.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            textList.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
        ])
        return scroll
    }

    /// One field per text node. Only the text changes; the markup around it stays as written.
    private func clearTexts() {
        textList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        textFields = []
    }

    private func fillTexts(_ buffer: EditBuffer) {
        clearTexts()
        if buffer.textNodes.isEmpty {
            textList.addArrangedSubview(NSTextField(wrappingLabelWithString: "이 슬라이드에는 편집할 텍스트가 없습니다."))
        }
        for (index, node) in buffer.textNodes.enumerated() {
            let why = node.reason.isEmpty ? "문자 참조가 있어 앱에서 고칠 수 없습니다" : node.reason
            let label = NSTextField(wrappingLabelWithString: node.editable ? node.label : node.label + " · " + why)
            label.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
            label.textColor = .tertiaryLabelColor
            let field = NSTextField(string: buffer.texts[index])
            field.usesSingleLineMode = false
            field.cell?.wraps = true
            field.cell?.isScrollable = false
            field.lineBreakMode = .byWordWrapping
            field.maximumNumberOfLines = 0
            field.font = .systemFont(ofSize: 13)
            field.delegate = self
            field.tag = index
            field.setAccessibilityLabel("텍스트 \(index + 1), \(node.label)")
            textList.addArrangedSubview(label)
            textList.addArrangedSubview(field)
            textList.setCustomSpacing(10, after: field)
            field.widthAnchor.constraint(equalTo: textList.widthAnchor, constant: -16).isActive = true
            label.widthAnchor.constraint(equalTo: textList.widthAnchor, constant: -16).isActive = true
            textFields.append(field)
        }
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

    /// Show the rows for a page deck (the text list and write button) or for a Markdown deck (the
    /// source, size and AI rows), each shown row sized by its rules.
    private func show(page: Bool) {
        sourceBox.isHidden = page
        textsBox.isHidden = !page
        writeButton.isHidden = !page
        hidesForPage.forEach { $0.isHidden = page }
        // The column attaches a row again as it is shown; constraints need it in the view tree.
        for rule in rules where !rule.view.isHidden && rule.view.superview != nil {
            NSLayoutConstraint.activate(rule.constraints)
        }
    }

    func load(_ buffer: EditBuffer, editable: Bool) {
        _ = view
        self.buffer = buffer
        source.string = buffer.body
        notes.string = buffer.notes
        let page = buffer.isPage
        show(page: page)
        sourceCaption.stringValue = page ? "슬라이드 텍스트 (⌥↩ 줄바꿈)" : "슬라이드 원본"
        notesCaption.stringValue = page ? "발표자 노트 (노트 창에서 고치면 이 Mac에만 저장)" : "발표자 노트"
        if page {
            fillTexts(buffer)
        } else {
            // No fields of an earlier page deck linger behind the source.
            clearTexts()
        }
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
        let page = buffer?.isPage == true
        suggestButton.isEnabled = open && !suggesting && !page
        animateButton.isEnabled = open && !suggesting && !page
        writeButton.isEnabled = open
        source.isEditable = open
        // A page deck's notes live in its script; they are edited in the notes pane instead.
        notes.isEditable = open && !page
        for (field, node) in zip(textFields, buffer?.textNodes ?? []) {
            field.isEditable = open && node.editable
            field.isSelectable = true
        }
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
        if let count = buffer?.texts.count, count == textFields.count {
            buffer?.texts = textFields.map(\.stringValue)
        }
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
    @objc private func writeOrigin() { onWriteOrigin?() }
}

/// A document view that lays out from the top, so a short text list starts at the top.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
