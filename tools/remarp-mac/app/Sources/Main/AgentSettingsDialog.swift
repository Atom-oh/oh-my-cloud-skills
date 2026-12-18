import AppKit

extension Dialogs {
    static func chooseExecutable(for provider: String, missing: Bool = false) -> String? {
        let title = "\(provider) 실행 파일 선택"
        if let answer = answer {
            guard answer(title) else { return nil }
            return executableAnswer.flatMap { AgentCLI.isExecutable($0) ? $0 : nil }
        }
        let panel = NSOpenPanel()
        panel.title = title
        let reason = missing ? "\(provider) CLI를 찾지 못했습니다. " : ""
        panel.message = reason + "실행 파일을 선택하세요. ⇧⌘G로 경로를 입력할 수 있습니다."
        panel.prompt = "선택"
        panel.showsHiddenFiles = true
        panel.resolvesAliases = false
        panel.directoryURL = AgentCLI().suggestedDirectory(for: provider)
        while panel.runModal() == .OK, let path = panel.url?.path {
            if AgentCLI.isExecutable(path) { return path }
            alert("실행할 수 없는 파일입니다", "\(provider) CLI 실행 파일을 선택하세요.", style: .warning)
        }
        return nil
    }

    /// Both requests resume immediately after a first-use selection.
    static func agentExecutable(for provider: String) -> String? {
        agentExecutable(for: provider, resolved: Settings.agentPath(provider)) { name in
            chooseExecutable(for: name, missing: true)
        }
    }

    static func agentExecutable(for provider: String, resolved: String,
                                choose: (String) -> String?) -> String? {
        if !resolved.isEmpty { return resolved }
        guard let path = choose(provider) else { return nil }
        Settings.setAgentPath(path, for: provider)
        return path
    }
}

/// Keep each provider's edits local until the user saves the whole dialog.
@MainActor final class AgentSettingsDialog: NSObject {
    private struct Draft {
        var path: String
        var model: String
    }

    private let providers = NSPopUpButton()
    private let automatic = NSButton(title: "자동으로 되돌리기", target: nil, action: nil)
    private let choose = NSButton(title: "직접 선택…", target: nil, action: nil)
    private let discover: (String) -> String?
    private var drafts: [String: Draft] = [:]
    private(set) var provider: String
    let status = NSTextField(labelWithString: "")
    let location = NSTextField(labelWithString: "")
    let model = NSTextField()

    init(provider: String, discover: @escaping (String) -> String? = AgentCLI().find) {
        self.provider = provider
        self.discover = discover
        super.init()
        providers.addItems(withTitles: Settings.providers)
        providers.target = self
        providers.action = #selector(switchProvider)
        choose.target = self
        choose.action = #selector(selectFile)
        automatic.target = self
        automatic.action = #selector(resetPath)
        location.isSelectable = true
        location.lineBreakMode = .byTruncatingMiddle
        location.textColor = .secondaryLabelColor
        model.placeholderString = "비워 두면 CLI 기본 모델 사용"
        for field in [location, model] {
            field.widthAnchor.constraint(equalToConstant: 400).isActive = true
        }
        selectProvider(provider)
    }

    func selectProvider(_ name: String) {
        drafts[provider]?.model = model.stringValue
        provider = name
        providers.selectItem(withTitle: name)
        if drafts[name] == nil {
            drafts[name] = Draft(path: Settings.agentPathOverride(name), model: Settings.agentModel(name))
        }
        model.stringValue = drafts[name]?.model ?? ""
        refresh()
    }

    @objc private func switchProvider() {
        guard let name = providers.titleOfSelectedItem else { return }
        selectProvider(name)
    }

    @objc private func selectFile() {
        guard let path = Dialogs.chooseExecutable(for: provider) else { return }
        drafts[provider]?.path = path
        refresh()
    }

    @objc func resetPath() {
        drafts[provider]?.path = ""
        refresh()
    }

    private func refresh() {
        let path = drafts[provider]?.path ?? ""
        automatic.isEnabled = !path.isEmpty
        if AgentCLI.isExecutable(path) {
            status.stringValue = "직접 선택한 실행 파일"
            location.stringValue = path
        } else if let found = discover(provider) {
            status.stringValue = path.isEmpty ? "자동으로 찾은 실행 파일" : "기존 경로를 사용할 수 없어 자동으로 찾았습니다."
            location.stringValue = found
        } else {
            status.stringValue = "실행 파일을 찾지 못했습니다."
            location.stringValue = path.isEmpty ? "\(provider) CLI를 설치하거나 직접 선택하세요." : path
        }
        location.toolTip = location.stringValue
    }

    /// The dialog as `run` shows it: 저장 answers Return and 취소 answers Escape.
    func makeAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "AI 설정"
        let actions = NSStackView(views: [choose, automatic])
        let column = NSStackView(views: [providers, status, location, actions,
                                         NSTextField(labelWithString: "모델 (선택)"), model])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.frame.size = column.fittingSize
        alert.accessoryView = column
        alert.addButton(withTitle: "저장")
        // NSAlert gives Escape only to a button titled "Cancel".
        alert.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
        return alert
    }

    func run() -> String? {
        guard makeAlert().runModal() == .alertFirstButtonReturn else { return nil }
        save()
        return provider
    }

    func save() {
        drafts[provider]?.model = model.stringValue
        for (name, draft) in drafts {
            Settings.setAgentPath(draft.path, for: name)
            Settings.setAgentModel(draft.model, for: name)
        }
    }
}
