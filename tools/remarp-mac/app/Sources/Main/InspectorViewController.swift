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
    /// A page deck: one editor per text node of the slide, in document order.
    private(set) var rows: [NodeEditor] = []
    var textViews: [NSTextView] { rows.map(\.text) }
    /// The node whose editor is marked (picked on the stage or focused here).
    private(set) var selectedRow: Int?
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
    private var localNote = false
    private var markdownActions: [NSView] = []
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
    /// A node's text changed (typing, paste, undo, IME composition): row and its text now.
    var onNodeText: ((Int, String) -> Void)?
    /// The Markdown source changed (typing, paste, undo, IME composition).
    var onSourceText: ((String) -> Void)?
    /// A node's editor became the selected one from the inspector side.
    var onSelectRow: ((Int?) -> Void)?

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
        // At the window's minimum width (900) the inspector gets 338 points: the row's buttons keep
        // their labels and the provider menu, sized for its longest name, gives up the rest.
        ai.spacing = 6
        provider.setContentCompressionResistancePriority(.init(490), for: .horizontal)
        style(sourceCaption)
        style(notesCaption)
        let sizeCaption = caption("본문 글자 크기"), aiCaption = caption("AI 수정 제안"), aiSeparator = separator()
        hidesForPage = [sizeCaption, sizeRow]
        markdownActions = [aiSeparator, aiCaption, ai]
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
        // A page has two flexible scroll views. Give the column a preferred bottom as well as
        // its upper bound, so the spare height goes to the editors after a pane or deck switch.
        let fill = column.bottomAnchor.constraint(equalTo: pane.bottomAnchor, constant: -14)
        fill.priority = .defaultHigh
        sourceCaption.setContentHuggingPriority(.required, for: .vertical)
        notesCaption.setContentHuggingPriority(.required, for: .vertical)
        NSLayoutConstraint.activate([
            fill,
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

    /// One editor per text node. Only the text changes; the markup around it stays as written.
    private func clearTexts() {
        textList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        rows = []
        selectedRow = nil
    }

    /// Why a read-only row cannot be edited, for its label and the stage's status message. The
    /// core names a reason for pages it did not build; a built page's read-only rows hold a
    /// character reference the app cannot write back unchanged.
    static func readOnlyReason(_ node: PageText) -> String {
        node.reason.isEmpty ? "문자 참조가 있어 앱에서 고칠 수 없습니다" : node.reason
    }

    private func fillTexts(_ buffer: EditBuffer) {
        clearTexts()
        if buffer.textNodes.isEmpty {
            textList.addArrangedSubview(NSTextField(wrappingLabelWithString: "이 슬라이드에는 편집할 텍스트가 없습니다."))
        }
        for (index, node) in buffer.textNodes.enumerated() {
            let why = Self.readOnlyReason(node)
            let row = NodeEditor(index: index, label: node.editable ? node.label : node.label + " · " + why, text: buffer.texts[index])
            row.text.delegate = self
            textList.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: textList.widthAnchor, constant: -16).isActive = true
            rows.append(row)
        }
        view.needsLayout = true
        // Sized once the list has its width.
        DispatchQueue.main.async { [weak self] in
            self?.view.layoutSubtreeIfNeeded()
            self?.rows.forEach { $0.fit() }
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        rows.forEach { $0.fit() }
    }

    /// Mark node `index` as the one being edited, scroll its editor into view and, with `focus`,
    /// put the cursor in it. nil clears the mark.
    func select(row index: Int?, focus: Bool) {
        selectedRow = index.flatMap { rows.indices.contains($0) ? $0 : nil }
        for row in rows { row.selected = row.index == selectedRow }
        guard let index = selectedRow else { return }
        let row = rows[index]
        view.layoutSubtreeIfNeeded()
        row.scrollToVisible(row.bounds.insetBy(dx: 0, dy: -8))
        if focus, let window = view.window {
            window.makeFirstResponder(row.text)
            if !row.text.isEditable { row.text.setSelectedRange(NSRange(location: 0, length: 0)) }
        }
    }

    /// Select a range of the Markdown source (the text picked on the stage) and show it.
    func selectSource(_ range: NSRange?, focus: Bool) {
        if focus { view.window?.makeFirstResponder(source) }
        guard let range = range, NSMaxRange(range) <= (source.string as NSString).length else { return }
        source.setSelectedRange(range)
        source.scrollRangeToVisible(range)
        source.showFindIndicator(for: range)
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
        // A copy fetched from a web address has no HTML file to write to.
        writeButton.isHidden = !page || buffer?.writesOrigin != true
        markdownActions.forEach { $0.isHidden = page || buffer?.isHTML == true }
        hidesForPage.forEach { $0.isHidden = page }
        // The column attaches a row again as it is shown; constraints need it in the view tree.
        for rule in rules where !rule.view.isHidden && rule.view.superview != nil {
            NSLayoutConstraint.activate(rule.constraints)
        }
    }

    func load(_ buffer: EditBuffer, editable: Bool) {
        _ = view
        self.buffer = buffer
        localNote = false
        source.string = buffer.body
        notes.string = buffer.notes
        let page = buffer.isPage
        show(page: page)
        sourceCaption.stringValue = page ? "슬라이드 텍스트 (미리보기에서 클릭해 선택)" : "슬라이드 원본 (미리보기에서 클릭해 선택)"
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

    /// No deck: no buffer, nothing to type into.
    func unload() {
        _ = view
        buffer = nil
        source.string = ""
        notes.string = ""
        clearTexts()
        editable = false
        refreshEnabled()
    }

    /// Show a private note without ever copying it into the HTML source buffer.
    func displayLocalNote(_ value: String?) {
        localNote = value != nil
        notes.string = value ?? buffer?.notes ?? ""
        notesCaption.stringValue = localNote || buffer?.isPage == true
            ? "발표자 노트 (노트 창에서 고치면 이 Mac에만 저장)" : "발표자 노트"
        refreshEnabled()
    }

    private func refreshEnabled() {
        let open = editable && !busy
        for control in [saveButton, revertButton, settingsButton, sizeField, scope, provider] as [NSControl] {
            control.isEnabled = open
        }
        let page = buffer?.isPage == true
        suggestButton.isEnabled = open && !suggesting && !page && buffer?.isHTML != true
        animateButton.isEnabled = open && !suggesting && !page && buffer?.isHTML != true
        writeButton.isEnabled = open
        source.isEditable = open
        // A page deck's notes live in its script; they are edited in the notes pane instead.
        notes.isEditable = open && !page && !localNote
        for (row, node) in zip(rows, buffer?.textNodes ?? []) {
            row.text.isEditable = open && node.editable
            row.text.isSelectable = true
        }
    }

    /// Which rows save typed line breaks inside a span that shows them (see EditBuffer).
    func setWrapsBreaks(_ rows: Set<Int>) { buffer?.wrapsBreaks = rows }

    /// Put an applied suggestion into the buffer and its view.
    func apply(_ text: String, toNotes: Bool) {
        if toNotes { notes.string = text } else { source.string = text }
        sync()
        if !toNotes { onSourceText?(source.string) }
    }

    private func sync() {
        buffer?.body = source.string
        if !localNote { buffer?.notes = notes.string }
        buffer?.size = sizeField.stringValue
        if let count = buffer?.texts.count, count == rows.count {
            buffer?.texts = rows.map(\.text.string)
        }
        onChange?()
    }

    func textDidChange(_ notification: Notification) {
        sync()
        if let view = notification.object as? NSTextView, let row = rows.first(where: { $0.text === view }) {
            row.fit()
            onNodeText?(row.index, view.string)
        } else if notification.object as? NSTextView === source {
            onSourceText?(source.string)
        }
    }

    /// Clicking or moving into a node's editor selects that node.
    func textViewDidChangeSelection(_ notification: Notification) {
        guard let view = notification.object as? NSTextView, view.window?.firstResponder === view,
              let row = rows.first(where: { $0.text === view }), row.index != selectedRow else { return }
        select(row: row.index, focus: false)
        onSelectRow?(row.index)
    }

    /// Tab and ⇧Tab move between a page deck's editors; Return stays a line break.
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard rows.contains(where: { $0.text === textView }) else { return false }
        switch selector {
        case #selector(NSResponder.insertTab(_:)): textView.window?.selectNextKeyView(nil); return true
        case #selector(NSResponder.insertBacktab(_:)): textView.window?.selectPreviousKeyView(nil); return true
        default: return false
        }
    }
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

/// The editor of one text node: its element label above a wrapping, scrolling text view that
/// grows with its text up to a readable height. Return inserts a line break; IME, paste, undo
/// and ⌘S work as in any text view. The selected node is outlined in the accent colour.
@MainActor final class NodeEditor: NSView {
    let index: Int
    let label: NSTextField
    let text = NSTextView()
    let scroll = NSScrollView()
    private let labelText: String
    private var height: NSLayoutConstraint!
    static let minHeight: CGFloat = 44, maxHeight: CGFloat = 260

    var selected = false {
        didSet {
            guard selected != oldValue else { return }
            updateMark()
        }
    }

    init(index: Int, label: String, text value: String) {
        self.index = index
        labelText = label
        self.label = NSTextField(wrappingLabelWithString: label)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        self.label.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        // labelColor keeps the row name readable (4.5:1 or better) in light and dark mode.
        self.label.textColor = .labelColor
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        text.isRichText = false
        text.importsGraphics = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.font = .systemFont(ofSize: 13)
        text.textContainerInset = NSSize(width: 4, height: 5)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.string = value
        text.setAccessibilityLabel("텍스트 \(index + 1), \(label)")
        scroll.documentView = text
        for view in [self.label, scroll] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        height = scroll.heightAnchor.constraint(equalToConstant: Self.minHeight)
        NSLayoutConstraint.activate([
            self.label.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            self.label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            self.label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            scroll.topAnchor.constraint(equalTo: self.label.bottomAnchor, constant: 3),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            height,
        ])
        updateMark()
    }
    required init?(coder: NSCoder) { fatalError("NodeEditor is built in code") }

    /// Grow the editor to its text, between about two lines and a readable maximum; beyond it the
    /// text scrolls inside the editor.
    func fit() {
        let width = scroll.contentSize.width
        guard width > 20, let manager = text.layoutManager, let container = text.textContainer else { return }
        if abs(text.frame.width - width) > 0.5 { text.setFrameSize(NSSize(width: width, height: text.frame.height)) }
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container).height + text.textContainerInset.height * 2 + 4
        let wanted = min(Self.maxHeight, max(Self.minHeight, ceil(used)))
        if abs(height.constant - wanted) > 0.5 { height.constant = wanted }
    }

    private func updateMark() {
        layer?.borderWidth = selected ? 2 : 0
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.backgroundColor = selected ? NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor : nil
        label.stringValue = selected ? "● 선택됨 · " + labelText : labelText
        // The state is in the text and the border; the label stays labelColor for contrast.
        label.textColor = .labelColor
        text.setAccessibilityLabel((selected ? "선택됨, " : "") + "텍스트 \(index + 1), \(labelText)")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateMark()
    }
}

/// A document view that lays out from the top, so a short text list starts at the top.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
