import AppKit
import SwiftUI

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
            let previous = try? JSONDecoder().decode(PublishTarget.self, from: Data(contentsOf: preference))
            guard let window, let choice = await destination(window, publisher, account, previous),
                  current(), !Task.isCancelled else { return }
            let target = choice.target
            let address = target.address(account.baseURL)
            let snapshot = try await Task.detached { try AudienceFile.snapshot(folder) }.value
            let scope = target.customer.map { "고객 전용 · " + $0 } ?? PublishFolder.everyone.name
            let warning = draft.editable ? "" : "\n원본 HTML의 스크립트와 내장 노트도 포함됩니다."
            let action = choice.revision.map { "기존 덱 갱신 (현재 버전 \($0))" } ?? "새 게시"
            guard current(), !Task.isCancelled,
                  Dialogs.alert("\(scope) · \(action)", "\(draft.title) · 파일 \(snapshot.count)개\n\(address.absoluteString)\(warning)",
                                ok: "지금 게시", cancel: "취소", style: .warning) else { return }
            try JSONEncoder().encode(target).write(to: preference, options: .atomic)
            setActivity("게시 중…")
            let state = metadata.appendingPathComponent("publish-" + sha256Hex(key + address.absoluteString) + ".json")
            do {
                try await publisher.publish(snapshot, title: draft.title, target: target, revision: choice.revision, stateFile: state)
            } catch let error where publisher.outcomeUnknown {
                guard !Task.isCancelled else { return }
                let reason = (error as? CoreError)?.localizedDescription ?? "서버에 게시가 완료되었을 수 있습니다."
                Dialogs.alert("게시 결과를 확인하지 못했습니다",
                              reason + "\n같은 주소의 기존 덱을 다시 선택하고 게시해 이전 요청을 확인하세요.\n" + address.absoluteString,
                              style: .warning)
                return
            }
            if Dialogs.alert("게시 완료", address.absoluteString, ok: "브라우저에서 열기", cancel: "닫기") {
                NSWorkspace.shared.open(address)
            }
        } catch is CancellationError {
            return
        } catch {
            var reason = (error as? CoreError)?.localizedDescription ?? AccountMenu.failureMessage(error)
            if case AccountError.server(let code) = error {
                switch code {
                case 400, 409: reason = "경로나 버전을 확인한 후 게시 대상을 다시 선택하세요."
                case 403: reason = "게시 권한이 없습니다."
                case 404: reason = "기존 덱을 찾을 수 없습니다."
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
