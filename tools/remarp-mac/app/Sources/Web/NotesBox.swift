import AppKit

/// A text view that saves on ⌘↩ and cancels on Esc.
final class NoteTextView: NSTextView {
    var onCommit: (() -> Void)?, onCancel: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if (event.keyCode == 36 || event.keyCode == 76) && mods == [.command] { onCommit?(); return }
        if event.keyCode == 53 { onCancel?(); return }
        super.keyDown(with: event)
    }
}

/// Speaker notes with an edit mode, as in the browser presenter: the rendered notes, or a text
/// editor holding the note's raw text (↓ marks included). The owner places `controls` in its
/// header, sets `text` and `index` for the slide shown, and stores what `onSave` hands back.
@MainActor final class NotesBox: NSView {
    let notes = NotesView()
    let editor = NoteTextView()
    let editButton = NSButton(title: "노트 편집", target: nil, action: nil)
    let saveButton = NSButton(title: "저장 (⌘↩)", target: nil, action: nil)
    let cancelButton = NSButton(title: "취소", target: nil, action: nil)
    let revertButton = NSButton(title: "원래 노트로", target: nil, action: nil)
    let editedLabel = NSTextField(labelWithString: "이 Mac에서 고친 노트")
    lazy var controls: NSStackView = {
        let row = NSStackView(views: [editedLabel, revertButton, editButton, saveButton, cancelButton])
        row.spacing = 6
        row.setHuggingPriority(.required, for: .horizontal)
        return row
    }()
    /// The raw note of the slide shown, and that slide's index.
    var text = ""
    var index = 0
    /// Called with the slide's index (as it was when editing began) and the new text.
    var onSave: ((Int, String) -> Void)?
    var onRevert: ((Int) -> Void)?
    private(set) var isEditing = false
    /// The slide whose note is being typed, as it was when editing began.
    private(set) var editingIndex = 0
    private let scroll = NSScrollView()

    init() {
        super.init(frame: .zero)
        for (button, action) in [(editButton, #selector(beginEditing)), (saveButton, #selector(save)),
                                 (cancelButton, #selector(cancel)), (revertButton, #selector(revert))] {
            button.target = self; button.action = action
            button.bezelStyle = .rounded; button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        }
        editButton.toolTip = "노트를 고칩니다. ⌘↩ 저장, Esc 취소"
        revertButton.toolTip = "이 Mac에서 고친 내용을 지우고 덱에 들어 있는 노트를 보여 줍니다"
        editedLabel.font = .systemFont(ofSize: 11)
        editedLabel.textColor = .systemOrange
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.textContainerInset = NSSize(width: 8, height: 8)
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.onCommit = { [weak self] in self?.save() }
        editor.onCancel = { [weak self] in self?.cancel() }
        scroll.documentView = editor
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        for view in [notes, scroll] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: topAnchor), view.bottomAnchor.constraint(equalTo: bottomAnchor),
                view.leadingAnchor.constraint(equalTo: leadingAnchor), view.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }
        setEdited(false)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("NotesBox is built in code") }

    /// Show whether the note is an edit kept on this Mac, with the way back to the original.
    func setEdited(_ edited: Bool) {
        editedLabel.isHidden = !edited
        revertButton.isHidden = !edited || isEditing || onRevert == nil
    }

    func resize(_ size: Int) {
        notes.resize(size)
        editor.font = .systemFont(ofSize: CGFloat(size))
    }

    @objc func beginEditing() {
        guard !isEditing, editButton.isEnabled else { return }
        isEditing = true
        editingIndex = index
        editor.font = .systemFont(ofSize: CGFloat(Settings.noteSize))
        editor.string = text
        editor.undoManager?.removeAllActions()
        refresh()
        window?.makeFirstResponder(editor)
    }

    @objc func save() {
        guard isEditing else { return }
        let value = editor.string
        finish()
        if value != text { text = value; onSave?(editingIndex, value) }
    }

    @objc func cancel() {
        guard isEditing else { return }
        finish()
    }

    @objc func revert() { onRevert?(index) }

    private func finish() {
        isEditing = false
        if window?.firstResponder === editor { window?.makeFirstResponder(nil) }
        refresh()
    }

    private func refresh() {
        scroll.isHidden = !isEditing
        notes.isHidden = isEditing
        editButton.isHidden = isEditing
        saveButton.isHidden = !isEditing
        cancelButton.isHidden = !isEditing
        if isEditing { revertButton.isHidden = true } else { setEdited(!editedLabel.isHidden) }
    }
}
