import AppKit

extension MainWindowController {
    func publish(_ account: AccountSession, transport: HTTPTransport) async {
        guard let draft = deck, draft.remote == nil, session == nil else { return }
        if hasUnsavedEdits || notesPane.box.isEditing || inspector.busy {
            Dialogs.alert("초안을 먼저 저장하세요", "저장된 미리보기를 확인한 다음 게시하세요.")
            return
        }
        guard case .signedIn(let user) = account.state else { return }
        let folder = draft.entry.deletingLastPathComponent()
        let metadata = folder.deletingLastPathComponent().deletingLastPathComponent()
        let key = sha256Hex(account.baseURL.absoluteString + "\n" + user.sub)
        let preference = metadata.appendingPathComponent("target-" + key + ".json")
        let current = { [weak self] in
            self?.deck == draft && self?.hasUnsavedEdits == false && self?.session == nil &&
            self?.notesPane.box.isEditing == false && self?.inspector.busy == false
        }
        defer { setActivity(nil) }
        do {
            let publisher = try Publisher(account, transport: transport, current: current)
            setActivity("게시 경로 확인 중…")
            let customers = try await publisher.customers()
            let previous = try? JSONDecoder().decode(PublishTarget.self, from: Data(contentsOf: preference))
            guard let target = try destination(customers, previous: previous), current() else { return }
            let encoded = try JSONEncoder().encode(target)
            try encoded.write(to: preference, options: .atomic)
            let address = target.address(account.baseURL)
            let snapshot = try await Task.detached { try AudienceFile.snapshot(folder) }.value
            let scope = target.customer.map { "고객 전용 · " + $0 } ?? "전체 공개"
            let warning = draft.editable && !draft.isRemarpHTML && !draft.isForeignPage ? "" : "\n원본 HTML의 스크립트와 내장 노트도 포함됩니다."
            guard current(), !Task.isCancelled,
                  Dialogs.alert("\(scope) 게시", "\(draft.title) · 파일 \(snapshot.count)개\n\(address.absoluteString)\(warning)",
                                ok: "지금 게시", cancel: "취소", style: .warning) else { return }
            setActivity("게시 중…")
            let state = metadata.appendingPathComponent("publish-" + sha256Hex(key + address.absoluteString) + ".json")
            try await publisher.publish(snapshot, title: draft.title, target: target, stateFile: state)
            if Dialogs.alert("게시 완료", address.absoluteString, ok: "브라우저에서 열기", cancel: "닫기") {
                NSWorkspace.shared.open(address)
            }
        } catch {
            var reason = (error as? CoreError)?.localizedDescription ?? AccountMenu.failureMessage(error)
            if case AccountError.server(let code) = error { reason += " (HTTP \(code))" }
            Dialogs.alert("게시 결과를 확인하지 못했습니다", reason + "\n초안은 이 Mac에 저장되어 있습니다. 같은 경로로 다시 시도하세요.", style: .warning)
        }
    }

    private func destination(_ customers: [String], previous: PublishTarget?) throws -> PublishTarget? {
        let alert = NSAlert()
        alert.messageText = "초안 게시 경로"
        alert.informativeText = "경로를 이 Mac에 저장한 뒤 게시할 주소를 확인합니다."
        let scope = NSPopUpButton()
        scope.addItems(withTitles: ["게시 대상 선택", "전체 공개"] + customers.map { "고객 전용 · " + $0 })
        if let previous {
            if let customer = previous.customer {
                if let index = customers.firstIndex(of: customer) { scope.selectItem(at: index + 2) }
            } else {
                scope.selectItem(at: 1)
            }
        }
        let slug = NSTextField(string: previous?.slug ?? "")
        slug.placeholderString = "덱 경로 (예: demo-deck)"
        slug.widthAnchor.constraint(equalToConstant: 340).isActive = true
        let stack = NSStackView(views: [scope, slug])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame.size = stack.fittingSize
        alert.accessoryView = stack
        alert.addButton(withTitle: "경로 저장 및 확인")
        alert.addButton(withTitle: "취소")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let index = scope.indexOfSelectedItem
        guard index > 0 else { throw CoreError.failed("게시 대상을 선택하세요.") }
        return try PublishTarget(slug: slug.stringValue, customer: index == 1 ? nil : customers[index - 2])
    }
}
