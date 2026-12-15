import AppKit
import SwiftUI

@MainActor enum PublishConfirmation {
    static func uncertainMessage(_ target: PublishTarget, baseURL: URL, hasLocalEdits: Bool = false) -> String {
        let edits = hasLocalEdits ? " 요청 후 로컬에서 편집한 내용은 해당 요청에 포함되지 않습니다. 현재 초안을 저장하세요." : ""
        return "\(target.scope)\n\(target.address(baseURL).absoluteString)\n\n" +
        "요청한 버전이 서버에 이미 게시되었을 수 있습니다.\(edits)\n" +
        "같은 계정으로 파일 ▸ 초안 게시를 다시 열고 위 주소의 기존 덱과 현재 버전을 확인해 재시도하세요."
    }

    static func alert(_ title: String, _ message: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        let cancel = alert.addButton(withTitle: "취소")
        let publish = alert.addButton(withTitle: "지금 게시")
        cancel.keyEquivalent = "\u{1b}"
        publish.keyEquivalent = ""
        alert.window.defaultButtonCell = nil
        alert.window.initialFirstResponder = cancel
        return alert
    }

    static func confirm(_ title: String, _ message: String) -> Bool {
        if let answer = Dialogs.answer { return answer(title) }
        return alert(title, message).runModal() == .alertSecondButtonReturn
    }
}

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
            let previous = try? JSONDecoder().decode(PublishTarget.self, from: Data(contentsOf: preference))
            guard let window, let choice = await destination(window, publisher, account, previous),
                  current(), !Task.isCancelled else { return }
            let target = choice.target
            let address = target.address(account.baseURL)
            setActivity("로컬 파일 확인 중…")
            let snapshot = try await Task.detached { try AudienceFile.snapshot(folder) }.value
            let warning = draft.editable ? "" : "\n원본 HTML의 스크립트가 포함되며 열람자가 내장 발표자 노트를 볼 수 있습니다."
            let audience = target.customer == nil ? target.scope : target.scope + " (고객 비밀번호 보유자 열람)"
            let action = choice.existing == nil ? "새 게시" : "기존 덱 갱신"
            let remote = choice.existing.map { "기존 덱 · \($0.title) (현재 버전 \($0.headRev))\n" } ?? ""
            guard current(), !Task.isCancelled,
                  PublishConfirmation.confirm(action, "\(audience)\n\(address.absoluteString)\n\n\(remote)게시할 초안 · \(draft.title)\n파일 \(snapshot.count)개\(warning)") else { return }
            setActivity("게시 중…")
            let state = metadata.appendingPathComponent("publish-" + sha256Hex(key + address.absoluteString) + ".json")
            let revision: Int
            do {
                revision = try await publisher.publish(snapshot, title: draft.title, target: target, revision: choice.revision,
                                                       stateFile: state, preference: preference)
            } catch _ where publisher.outcomeUnknown {
                Dialogs.alert("게시 결과를 확인하지 못했습니다",
                              PublishConfirmation.uncertainMessage(target, baseURL: account.baseURL,
                                                                   hasLocalEdits: hasUnsavedEdits || notesPane.box.isEditing),
                              style: .warning)
                return
            }
            if Dialogs.alert("게시 완료", "\(target.scope) · 버전 \(revision)\n\(address.absoluteString)", ok: "브라우저에서 열기", cancel: "닫기") {
                NSWorkspace.shared.open(address)
            }
        } catch is CancellationError {
            return
        } catch {
            var reason = (error as? CoreError)?.localizedDescription ?? AccountMenu.failureMessage(error)
            if case AccountError.server(let code) = error {
                switch code {
                case 400: reason = "게시 요청을 처리할 수 없습니다. 파일과 덱 경로를 확인하세요."
                case 409: reason = "서버와 게시 요청이 충돌했습니다. 파일 ▸ 초안 게시를 다시 열어 최신 버전을 확인한 뒤 대상을 다시 선택하세요."
                case 403: reason = "이 대상에 게시할 권한이 없습니다. 관리자에게 권한을 요청하거나 파일 ▸ 초안 게시에서 권한이 있는 다른 폴더를 선택하세요."
                case 404: reason = "게시 대상을 찾을 수 없습니다. 파일 ▸ 초안 게시를 다시 열어 폴더와 경로를 확인하세요."
                default: reason += " (HTTP \(code))"
                }
            }
            Dialogs.alert("게시하지 못했습니다", reason + "\n초안은 이 Mac에 저장되어 있습니다.", style: .warning)
        }
    }

    private func destination(_ parent: NSWindow, _ publisher: Publisher, _ account: AccountSession,
                             _ previous: PublishTarget?) async -> PublishChoice? {
        let sheet = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        var result: PublishChoice?
        let browser = PublishBrowser(publisher: publisher, account: account, previous: previous) { [weak sheet] choice in
            guard let sheet else { return }
            result = choice
            parent.endSheet(sheet)
        }
        sheet.contentViewController = NSHostingController(rootView: browser)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                parent.beginSheet(sheet) { _ in
                    sheet.contentViewController = nil
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            Task { @MainActor in sheet.sheetParent?.endSheet(sheet) }
        }
    }
}
