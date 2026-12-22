import AppKit

/// The 실시간 번역 checkbox and, only while it is checked, the menu of the two languages. The same
/// pair is in the main window's toolbar, next to 앱에서 발표 on the home and in the presenter window.
@MainActor final class TranslationControls: NSObject {
    let check = NSButton(checkboxWithTitle: "실시간 번역", target: nil, action: nil)
    let languages = NSPopUpButton(frame: .zero, pullsDown: true)
    /// After each change, as the titles and the menu differ in width.
    var updated: (() -> Void)?
    private let translation: LiveTranslation
    /// What the menu was built from. Captions change several times a minute, and rebuilding it then
    /// would disturb a menu that is open.
    private var listed: [[String]] = []

    init(_ translation: LiveTranslation) {
        self.translation = translation
        super.init()
        check.target = self
        check.action = #selector(toggle)
        languages.menu?.autoenablesItems = false
        languages.setAccessibilityLabel("번역 언어")
        languages.toolTip = "말하는 언어와 자막으로 보여 줄 언어"
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: LiveTranslation.changed, object: translation)
        update()
    }

    /// The two side by side, for a place without a row of its own.
    func row() -> NSStackView {
        let row = NSStackView(views: [check, languages])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    static func title(_ translation: LiveTranslation) -> String {
        if translation.isChecking { return "TTOBAK 확인 중…" }
        guard translation.presenting else { return "실시간 번역" }
        switch translation.state {
        case .off: return "실시간 번역"
        case .starting: return "번역 준비 중…"
        case .on: return "번역 켜짐"
        case .reconnecting: return "번역 다시 연결 중…"
        case .stopping: return "번역 끄는 중…"
        case .failed(.ended): return "번역 꺼짐"
        case .failed: return "번역 문제"
        }
    }

    static func tip(_ translation: LiveTranslation) -> String {
        if translation.presenting, case .failed(let problem) = translation.state { return problem.message }
        return "말하는 내용을 TTOBAK이 번역하고 슬라이드 아래쪽에 자막으로 보여 줍니다 (⌥⌘T). 필요할 때만 켜세요. 소리와 글자는 번역을 위해 AWS로 전송됩니다."
    }

    @objc private func toggle() {
        translation.toggle()
        update() // a click already flipped the box; show what the model says
    }

    @objc private func update() {
        defer { updated?() }
        check.title = Self.title(translation)
        check.toolTip = Self.tip(translation)
        check.state = translation.isOn ? .on : .off
        languages.isHidden = !translation.isOn
        let chosen = translation.languages
        let list = [[chosen.source, chosen.target], translation.sources, translation.targets]
        guard list != listed else { return }
        listed = list
        languages.removeAllItems()
        languages.addItem(withTitle: chosen.title) // the button's own title
        add(header: "말하는 언어")
        for code in translation.sources {
            add(code, title: TranslationLanguages.name(code) + (code == "ko" ? " (비용이 더 들 수 있음)" : ""),
                on: code == chosen.source, #selector(chooseSource))
        }
        guard !chosen.twoWay else { return }
        languages.menu?.addItem(.separator())
        add(header: "번역 언어")
        for code in translation.targets where TranslationLanguages.pairs(chosen.source, code) {
            add(code, title: TranslationLanguages.name(code), on: code == chosen.target, #selector(chooseTarget))
        }
    }

    private func add(header title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        languages.menu?.addItem(item)
    }
    private func add(_ code: String, title: String, on: Bool, _ action: Selector) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = code
        item.state = on ? .on : .off
        item.indentationLevel = 1
        languages.menu?.addItem(item)
    }
    @objc private func chooseSource(_ item: NSMenuItem) {
        if let code = item.representedObject as? String { translation.choose(source: code) }
    }
    @objc private func chooseTarget(_ item: NSMenuItem) {
        if let code = item.representedObject as? String { translation.choose(target: code) }
    }
}
