import AppKit

/// Speaker notes under the stage, rendered by the deck as in presenter mode, with a size control
/// and an edit mode.
@MainActor final class NotesPaneController: NSViewController {
    let box = NotesBox()
    var notes: NotesView { box.notes }
    let sizeLabel = NSTextField(labelWithString: "")
    var onSize: ((Int) -> Void)?

    override func loadView() {
        let pane = NSView()
        let caption = NSTextField(labelWithString: "발표자 노트")
        caption.font = .systemFont(ofSize: 11, weight: .semibold)
        caption.textColor = .secondaryLabelColor
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        sizeLabel.textColor = .secondaryLabelColor
        let smaller = sizeButton("textformat.size.smaller", "노트 글자 작게 (⌘−)", -1)
        let larger = sizeButton("textformat.size.larger", "노트 글자 크게 (⌘+)", 1)
        let header = NSStackView(views: [caption, box.controls, NSView(), smaller, sizeLabel, larger])
        header.spacing = 6
        for view in [header, box] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            pane.addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: pane.topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -12),
            box.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 2),
            box.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 4),
            box.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -4),
            box.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            box.heightAnchor.constraint(greaterThanOrEqualToConstant: 50),
        ])
        view = pane
        showSize()
    }

    private func sizeButton(_ symbol: String, _ tip: String, _ step: Int) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage(),
                              target: self, action: step < 0 ? #selector(smaller) : #selector(larger))
        button.bezelStyle = .inline
        button.isBordered = false
        button.toolTip = tip
        return button
    }

    @objc private func smaller() { onSize?(Settings.steppedNoteSize(Settings.noteSize, by: -1)) }
    @objc private func larger() { onSize?(Settings.steppedNoteSize(Settings.noteSize, by: 1)) }

    func showSize() {
        _ = view
        sizeLabel.stringValue = "\(Settings.noteSize)px"
    }

    func resize() {
        showSize()
        box.resize(Settings.noteSize)
    }

    /// Render `text` with the deck's presenter renderer in `deck`, or as plain text before it loads.
    func show(notes text: String, renderWith deck: DeckView, privateNote: Bool = false) {
        _ = view
        box.text = text
        guard !text.isEmpty else {
            notes.show("<p class=\"empty\">이 슬라이드에는 노트가 없습니다.</p>", size: Settings.noteSize); return
        }
        if privateNote { notes.showPrivate(text, size: Settings.noteSize); return }
        let index = box.index
        deck.callAsyncJavaScript("return window.__remarpPresenter ? __remarpPresenter.notes(text) : null",
                                 arguments: ["text": text], in: nil, in: .page) { [weak self] result in
            // A reply for a slide or note no longer shown is dropped.
            guard let self = self, self.box.index == index, self.box.text == text else { return }
            let rich = (try? result.get()) as? String
            self.notes.show(rich ?? NotesView.escape(text), size: Settings.noteSize)
        }
    }
}
