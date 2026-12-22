import AppKit

/// An animation request: a technique and an instruction, sent to the CLI or handed to Claude Code.
struct AnimationRequest {
    let technique: String
    let label: String
    let instruction: String
    let handoff: Bool
}

/// Calls `changed` as the user types in a field (the rename dialog's live check).
private final class FieldWatcher: NSObject, NSTextFieldDelegate {
    let changed: () -> Void
    init(_ changed: @escaping () -> Void) { self.changed = changed }
    func controlTextDidChange(_ obj: Notification) { changed() }
}

/// Small modal dialogs shared by the main window.
@MainActor enum Dialogs {
    /// When set, dialogs are answered by this closure (given the title) instead of shown.
    /// Used by the window checks; nil in the app.
    static var answer: ((String) -> Bool)?
    /// When set, a save panel is answered by this closure (given the suggested name). Checks only.
    static var savePath: ((String) -> URL?)?
    /// What `chooseExecutable(...)` returns while `answer` is set and answers its title with
    /// true, if it can be run. Checks only; no open panel is shown while `answer` is set.
    static var executableAnswer: String?
    /// What `animation(...)` returns while `answer` is set and answers its title with true.
    static var animationAnswer: AnimationRequest?
    /// What `rename(...)` returns while `answer` is set and answers its title with true; nil
    /// returns the prefilled name unchanged. Checks only.
    static var renameAnswer: String?
    /// The last rename dialog's prefilled name and explanation, for the checks.
    static private(set) var lastRename: (current: String, message: String)?

    /// The rename dialog: a field prefilled with `current` (all selected), the explanation, and
    /// 이름 변경 / 취소. Return confirms, Escape cancels. While `problem` rejects the typed name,
    /// 이름 변경 is disabled and the reason shows under the field. Nil when cancelled or unchanged.
    static func rename(_ title: String, _ message: String, current: String, ok: String = "이름 변경",
                       problem: @escaping (String) -> String?, normalize: @escaping (String) -> String) -> String? {
        lastRename = (current, message)
        if let answer = answer {
            guard answer(title) else { return nil }
            let typed = normalize(renameAnswer ?? current)
            return problem(typed) == nil && typed != normalize(current) ? typed : nil
        }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        let field = NSTextField(string: current)
        field.widthAnchor.constraint(equalToConstant: 380).isActive = true
        field.setAccessibilityLabel("새 이름")
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        let reason = NSTextField(wrappingLabelWithString: "")
        reason.textColor = .systemRed
        reason.font = .systemFont(ofSize: 11)
        reason.preferredMaxLayoutWidth = 380
        reason.widthAnchor.constraint(equalToConstant: 380).isActive = true
        // NSAlert does not lay its accessory out again, so the reason's room (two lines, more
        // than the longest reason needs) is part of the accessory from the start.
        let line = NSLayoutManager().defaultLineHeight(for: reason.font ?? .systemFont(ofSize: 11))
        reason.heightAnchor.constraint(equalToConstant: ceil(line * 2) + 2).isActive = true
        let column = NSStackView(views: [field, reason])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.frame.size = NSSize(width: 380, height: column.fittingSize.height)
        a.accessoryView = column
        a.addButton(withTitle: ok)
        a.addButton(withTitle: "취소")
        a.buttons[1].keyEquivalent = "\u{1b}"
        a.window.initialFirstResponder = field
        // 이름 변경 waits for a name it can use; the reason shows under the field as it is typed.
        let confirm = a.buttons[0]
        let check = {
            let typed = normalize(field.stringValue)
            let why = typed.isEmpty ? nil : problem(typed)
            reason.stringValue = why ?? ""
            reason.setAccessibilityElement(why != nil)
            confirm.isEnabled = problem(typed) == nil
        }
        check()
        let watcher = FieldWatcher(check)
        field.delegate = watcher
        defer { field.delegate = nil }
        // A field that becomes the first responder selects its whole text, so typing replaces the
        // prefilled name, as in the Finder and Keynote.
        // The field holds its delegate weakly: keep the watcher for as long as the dialog runs.
        let response = withExtendedLifetime(watcher) { a.runModal() }
        guard response == .alertFirstButtonReturn else { return nil }
        let typed = normalize(field.stringValue)
        guard problem(typed) == nil, typed != normalize(current) else { return nil }
        return typed
    }

    /// The last deletion confirmation's title and explanation, for the checks.
    static private(set) var lastDeletion: (title: String, message: String)?

    /// A confirmation of something that cannot be undone: 취소 first, the default for Return and
    /// also for Escape, and `ok` after it, marked destructive and on no key, so only a deliberate
    /// click (or Tab and Space) confirms. True only when `ok` was chosen.
    static func confirmDeletion(_ title: String, _ message: String, ok: String = "삭제") -> Bool {
        lastDeletion = (title, message)
        if let answer = answer { return answer(title) }
        let a = deletionAlert(title, message, ok: ok)
        // A button holds one key equivalent and 취소 holds Return, so Escape is caught here. Return
        // and Enter are caught too, so they press 취소 even when the alert is not the key window.
        // Only unmodified keys in this alert's window count.
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak a] event in
            guard let a, [53, 36, 76].contains(event.keyCode), event.window === a.window,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  let cancel = a.buttons.first else { return event }
            cancel.performClick(nil)
            return nil
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        return a.runModal() == .alertSecondButtonReturn
    }

    /// The deletion alert, built apart from running it so the checks can read its buttons.
    static func deletionAlert(_ title: String, _ message: String, ok: String) -> NSAlert {
        let a = NSAlert()
        a.alertStyle = .critical
        a.messageText = title
        a.informativeText = message
        let cancel = a.addButton(withTitle: "취소")
        let confirm = a.addButton(withTitle: ok)
        cancel.keyEquivalent = "\r"
        confirm.keyEquivalent = ""
        confirm.hasDestructiveAction = true
        confirm.setAccessibilityHelp("되돌릴 수 없습니다")
        a.window.initialFirstResponder = cancel
        return a
    }

    /// An informational alert, or a question with `ok` and `cancel` buttons. True when OK.
    @discardableResult
    static func alert(_ title: String, _ message: String = "", ok: String = "확인", cancel: String? = nil,
                      style: NSAlert.Style = .informational, level: NSWindow.Level? = nil) -> Bool {
        if let answer = answer { return answer(title) }
        let a = NSAlert()
        a.alertStyle = style
        a.messageText = title
        a.informativeText = message
        a.addButton(withTitle: ok)
        if let cancel = cancel { a.addButton(withTitle: cancel) }
        if let level { a.window.level = level }
        return a.runModal() == .alertFirstButtonReturn
    }

    /// What `choose(...)` returns while `answer` is set and answers its title with true. Checks only.
    static var choiceAnswer = 0
    /// The last choice dialog's title and explanation, for the checks.
    static private(set) var lastChoice: (title: String, message: String)?

    /// A question with several actions, the first one the default, and 취소 (also Escape). The
    /// index of the chosen action, or nil when cancelled.
    static func choose(_ title: String, _ message: String, options: [String]) -> Int? {
        lastChoice = (title, message)
        if let answer = answer { return answer(title) ? choiceAnswer : nil }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        for option in options { a.addButton(withTitle: option) }
        a.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
        let chosen = a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return options.indices.contains(chosen) ? chosen : nil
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
