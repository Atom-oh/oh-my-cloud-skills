import AppKit

/// An animation request: a technique and an instruction, sent to the CLI or handed to Claude Code.
struct AnimationRequest {
    let technique: String
    let label: String
    let instruction: String
    let handoff: Bool
}

/// Small modal dialogs shared by the main window.
@MainActor enum Dialogs {
    /// When set, dialogs are answered by this closure (given the title) instead of shown.
    /// Used by the window checks; nil in the app.
    static var answer: ((String) -> Bool)?
    /// When set, a save panel is answered by this closure (given the suggested name). Checks only.
    static var savePath: ((String) -> URL?)?
    /// What `animation(...)` returns while `answer` is set and answers its title with true.
    static var animationAnswer: AnimationRequest?

    /// An informational alert, or a question with `ok` and `cancel` buttons. True when OK.
    @discardableResult
    static func alert(_ title: String, _ message: String = "", ok: String = "확인", cancel: String? = nil,
                      style: NSAlert.Style = .informational) -> Bool {
        if let answer = answer { return answer(title) }
        let a = NSAlert()
        a.alertStyle = style
        a.messageText = title
        a.informativeText = message
        a.addButton(withTitle: ok)
        if let cancel = cancel { a.addButton(withTitle: cancel) }
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Text fields (label, value, secret). Nil when cancelled.
    static func fields(_ title: String, _ message: String = "", _ rows: [(String, String, Bool)], ok: String) -> [String]? {
        if let answer = answer { return answer(title) ? rows.map { $0.1 } : nil }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        var inputs: [NSTextField] = []
        var views: [NSView] = []
        for (label, value, secret) in rows {
            let field: NSTextField = secret ? NSSecureTextField() : NSTextField()
            field.stringValue = value
            field.widthAnchor.constraint(equalToConstant: 380).isActive = true
            let caption = NSTextField(labelWithString: label)
            caption.font = .systemFont(ofSize: 11, weight: .medium)
            caption.textColor = .secondaryLabelColor
            views += [caption, field]
            inputs.append(field)
        }
        let column = NSStackView(views: views)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.frame.size = column.fittingSize
        a.accessoryView = column
        a.addButton(withTitle: ok)
        a.addButton(withTitle: "취소")
        a.window.initialFirstResponder = inputs.first
        return a.runModal() == .alertFirstButtonReturn ? inputs.map(\.stringValue) : nil
    }

    /// Pick a technique and write what the slide should show. Nil when cancelled.
    static func animation(_ title: String, techniques: [(id: String, label: String)]) -> AnimationRequest? {
        if let answer = answer { return answer(title) ? animationAnswer : nil }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = "기법을 고르고 무엇을 어떻게 보여 줄지 적으세요. 무거운 장면은 Claude Code로 넘기세요."
        let popup = NSPopUpButton()
        popup.addItems(withTitles: techniques.map(\.label))
        let field = NSTextField()
        field.placeholderString = "예: 요청이 네 단계를 거쳐 돌아오는 흐름을 보여 줘"
        field.widthAnchor.constraint(equalToConstant: 380).isActive = true
        let column = NSStackView(views: [popup, field])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.frame.size = column.fittingSize
        a.accessoryView = column
        a.addButton(withTitle: "제안 받기")
        a.addButton(withTitle: "Claude Code로 넘기기")
        a.addButton(withTitle: "취소")
        a.window.initialFirstResponder = field
        let choice = a.runModal()
        guard choice != .alertThirdButtonReturn, techniques.indices.contains(popup.indexOfSelectedItem) else { return nil }
        let pick = techniques[popup.indexOfSelectedItem]
        return AnimationRequest(technique: pick.id, label: pick.label, instruction: field.stringValue,
                                handoff: choice == .alertSecondButtonReturn)
    }

    /// Review and optionally edit `text` before it is applied. Nil when cancelled.
    static func review(_ title: String, _ text: String, ok: String) -> String? {
        if let answer = answer { return answer(title) ? text : nil }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = "적용하기 전에 고칠 수 있습니다."
        let view = NSTextView()
        view.string = text
        view.font = .systemFont(ofSize: 13)
        view.isRichText = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 300))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        view.frame = scroll.bounds
        view.autoresizingMask = [.width]
        scroll.documentView = view
        a.accessoryView = scroll
        a.addButton(withTitle: ok)
        a.addButton(withTitle: "취소")
        return a.runModal() == .alertFirstButtonReturn ? view.string : nil
    }
}
