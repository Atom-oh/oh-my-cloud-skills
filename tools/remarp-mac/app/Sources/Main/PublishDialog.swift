import AppKit
import SwiftUI

/// NSAlert changes the order of its standard buttons according to title length.
/// Keep the explicit action with its destination, always above the native Cancel.
@MainActor final class PublishActions: NSView {
    let address: NSTextField
    let publish: NSButton
    /// The pre-publish check's score card, above the address; nil when no check ran.
    let quality: PublishQualityCard?
    private(set) var confirmed = false

    init(url: URL, title: String, check: PublishCheckOutcome? = nil) {
        let width: CGFloat = 340
        let label = NSTextField(wrappingLabelWithString: url.absoluteString)
        label.lineBreakMode = .byCharWrapping
        label.maximumNumberOfLines = 0
        label.preferredMaxLayoutWidth = width
        label.setAccessibilityLabel("최종 게시 주소")
        label.cell?.setAccessibilityLabel("최종 게시 주소")
        label.cell?.setAccessibilityValue(url.absoluteString)
        let height = Self.addressHeight(label, width: width)
        address = label
        publish = NSButton(title: title, target: nil, action: nil)
        quality = check.map { PublishQualityCard($0, width: width) }
        let card = quality.map { $0.frame.height + 12 } ?? 0
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height + 48 + card))
        address.frame = NSRect(x: 0, y: 48, width: width, height: height)
        publish.frame = NSRect(x: 0, y: 4, width: width, height: 34)
        quality?.setFrameOrigin(NSPoint(x: 0, y: 48 + height + 12))
        publish.target = self
        publish.action = #selector(confirm)
        for control in ([quality, address, publish] as [NSView?]).compactMap({ $0 }) {
            control.autoresizingMask = .width
            addSubview(control)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // The intrinsic size can undercount the last fragment of an unbroken URL.
    // Measure the cell and the actual glyph layout inside its drawing margins.
    private static func addressHeight(_ label: NSTextField, width: CGFloat) -> CGFloat {
        let bounds = NSRect(x: 0, y: 0, width: width, height: 10_000)
        let cell = label.cell
        let drawingWidth = cell?.drawingRect(forBounds: bounds).width ?? width
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = label.lineBreakMode
        let font = label.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let text = NSTextStorage(string: label.stringValue, attributes: [.font: font, .paragraphStyle: paragraph])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: drawingWidth, height: bounds.height))
        layout.addTextContainer(container)
        text.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let glyphHeight = layout.usedRect(for: container).height
        let cellHeight = cell?.cellSize(forBounds: bounds).height ?? 0
        return ceil(max(glyphHeight, cellHeight, label.fittingSize.height)) + 4
    }

    @objc private func confirm() {
        guard let window, NSApp.modalWindow === window else { return }
        confirmed = true
        NSApp.stopModal()
    }
}

@MainActor enum PublishConfirmation {
    static func uncertainMessage(_ target: PublishTarget, baseURL: URL, hasLocalEdits: Bool = false,
                                 scope: String? = nil) -> String {
        let edits = hasLocalEdits ? " 요청 후 로컬에서 편집한 내용은 해당 요청에 포함되지 않습니다. 현재 초안을 저장하세요." : ""
        return "\(scope ?? target.scope)\n\(target.address(baseURL).absoluteString)\n\n" +
        "요청한 버전이 서버에 이미 게시되었을 수 있습니다.\(edits)\n" +
        "같은 계정으로 파일 ▸ 초안 게시를 다시 열고 위 주소의 기존 덱과 현재 버전을 확인해 재시도하세요."
    }

    private static func alert(_ title: String, _ message: String, address: URL, button: String, exposesNotes: Bool,
                              check: PublishCheckOutcome? = nil) -> NSAlert {
        let alert = NSAlert()
        var critical = exposesNotes
        if case .scored(let quality)? = check, quality.critical > 0 { critical = true }
        alert.alertStyle = critical ? .critical : .warning
        alert.messageText = title
        alert.informativeText = message
        alert.accessoryView = PublishActions(url: address, title: button, check: check)
        alert.addButton(withTitle: "취소")
        alert.layout()
        alert.window.layoutIfNeeded()
        focusCancel(alert)
        return alert
    }

    private static func focusCancel(_ alert: NSAlert) {
        let cancel = alert.buttons[0]
        cancel.keyEquivalent = "\u{1b}"
        alert.window.defaultButtonCell = nil
        alert.window.makeFirstResponder(cancel)
        alert.window.initialFirstResponder = cancel
    }

    static func present(_ alert: NSAlert) -> NSApplication.ModalResponse {
        guard let actions = alert.accessoryView as? PublishActions, !actions.confirmed else { return .abort }
        // runModal can lay the alert out again. Reassert focus inside its run loop
        // and guard the opening keystroke even with Full Keyboard Access disabled.
        RunLoop.main.perform(inModes: [.modalPanel]) {
            MainActor.assumeIsolated {
                if NSApp.modalWindow === alert.window { focusCancel(alert) }
            }
        }
        var navigated = false
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard NSApp.modalWindow === alert.window else { return event }
            switch event.keyCode {
            case 53:
                alert.buttons[0].performClick(nil)
                return nil
            case 36, 76:
                return nil
            case 49:
                guard navigated, !event.isARepeat else { return nil }
            case 48, 123...126:
                navigated = true
            default: break
            }
            return event
        }
        defer {
            if let monitor { NSEvent.removeMonitor(monitor) }
            alert.window.orderOut(nil)
        }
        let response = alert.runModal()
        guard actions.confirmed else {
            return response == .alertFirstButtonReturn ? .alertFirstButtonReturn : .abort
        }
        return .alertSecondButtonReturn
    }

    /// What a public publication does to the folder classification. Nothing is claimed when the
    /// server did not report its folders, because the deck's classification is then unknown.
    static func classification(_ choice: PublishChoice, baseURL: URL?) -> String {
        let mapping = choice.typedDeck.map { "덱 경로 · \($0) → \(choice.target.slug)\n\n" } ?? ""
        guard choice.target.customer == nil, let label = choice.folderLabel else { return mapping }
        var effect: String
        if choice.existing != nil {
            effect = "폴더 분류는 바꾸지 않습니다 (현재 \(label))."
        } else if let name = choice.newFolder {
            effect = "새 주제 폴더 \(name)을(를) 만들고 새 덱을 넣습니다. 폴더는 게시 버튼을 누른 뒤에 만듭니다."
        } else if choice.target.folder == nil {
            effect = "새 덱은 \(label)(으)로 만듭니다."
        } else {
            effect = "새 덱을 기존 폴더 \(label)에 넣습니다."
        }
        var details = ""
        if choice.existing == nil, choice.isFiled {
            let kind = choice.newFolder == nil ? "기존 폴더" : "새 폴더"
            details += "\n분류 경로 · 전체 공개 / \(label) / \(choice.target.slug) (\(kind))"
        }
        if let listing = baseURL.flatMap({ choice.target.folderListing($0) }) {
            details += "\n폴더 목록 · \(listing.absoluteString)"
        }
        return "\(mapping)\(effect) 폴더는 목록 분류이며 주소와 공개 범위는 폴더와 관계없이 같습니다.\(details)\n\n"
    }

    /// `check`, when given, puts the pre-publish score in the text and as a card above the address.
    /// It changes neither the title nor the buttons: a low score warns and never blocks.
    static func confirmation(_ choice: PublishChoice, address: URL, draft: Deck, count: Int, retry: Bool,
                             baseURL: URL? = nil, check: PublishCheckOutcome? = nil) -> NSAlert {
        let target = choice.target
        let scope = choice.isPrivate ? "비공개" : target.customer == nil ? "전체 공개" : "고객 전용"
        let action = retry ? "이전 요청 재확인" : choice.existing == nil ? "새 게시" : "기존 덱 갱신"
        let warning = PublishCheck.exposesNotes(draft) ? "⚠️ 열람자가 내장 발표자 노트를 볼 수 있습니다. 원본 HTML 스크립트도 포함됩니다.\n\n" : ""
        let opened = target.customer == nil ? choice.scope : target.scope + " (고객 비밀번호 보유자 열람)"
        let audience = choice.isPrivate
            ? "비공개 · 나와 편집자, 관리자만 열람합니다. 아래 주소는 공개하기 전까지 열리지 않습니다.\n공개한 뒤 · \(opened)" : opened
        let remote = choice.existing.map { "기존 덱 · \($0.title) (현재 버전 \($0.headRev))\n" } ?? ""
        // A copy fetched from a web address may be someone else's deck: say where it came from.
        let provenance = draft.source.map { "출처 · \($0.url.absoluteString)\n\(ImportController.ownershipNotice)\n\n" } ?? ""
        let recovery = retry ? "이전 요청이 이미 반영되었는지 확인합니다. 파일이 변경되었다면 새 버전으로 게시합니다.\n\n" : ""
        let score = check.map { PublishCheck.summary($0) } ?? ""
        let message = "\(provenance)\(warning)\(score)\(audience)\n\n\(classification(choice, baseURL: baseURL))\(recovery)\(remote)게시할 초안 · \(draft.title)\n파일 \(count)개"
        let button = scope + (retry ? " 재시도" : " 게시")
        let title = warning.isEmpty ? "\(scope) · \(action)" : "\(scope) · 발표자 노트 노출 주의\n\(action)"
        let label = warning.isEmpty ? "확인한 주소로 " + button : "노트 노출 가능 · " + button
        return alert(title, message, address: address, button: label,
                     exposesNotes: !warning.isEmpty, check: check)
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
        // Start the pre-publish check now, while the destination sheet is open. Edits stay blocked
        // while publishing, but other programs can still change the folder: the result is used only
        // when its digest matches the upload snapshot, and otherwise the check runs once more.
        var early = Task { await PublishCheck.checked(folder: folder, draft: draft) }
        var checkStarted = Date()
        defer { early.cancel() }
        do {
            let publisher = try Publisher(account, transport: transport, current: current)
            var previous = try? JSONDecoder().decode(PublishTarget.self, from: Data(contentsOf: preference))
            // A copy of a page fetched from a web address stays private by default: no public
            // destination is preselected, so publishing it to everyone is always chosen anew.
            if draft.isFetched, previous?.customer == nil { previous = nil }
            while current(), !Task.isCancelled, let window,
                  let choice = await destination(window, publisher, account, previous) {
                guard current(), !Task.isCancelled else { return }
                var target = choice.target
                let address = target.address(account.baseURL)
                setActivity("로컬 파일 확인 중…")
                var snapshot = try await Task.detached { try AudienceFile.snapshot(folder) }.value
                let state = metadata.appendingPathComponent("publish-" + sha256Hex(key + address.absoluteString) + ".json")
                let record = try Publication.load(state, revision: choice.revision)
                let retry = choice.revision.map { record.hasPendingRequest(at: $0) } ?? false
                guard current(), !Task.isCancelled else { return }
                // The check started with publishing; wait for what is left of it, with its elapsed time.
                var checked = await waitForCheck(early, since: checkStarted)
                // One re-check: a folder that keeps changing is reported as such, not waited on.
                if !PublishCheck.matches(checked, snapshot) {
                    guard current(), !Task.isCancelled else { return }
                    early = Task { await PublishCheck.checked(folder: folder, draft: draft) }
                    checkStarted = Date()
                    checked = await waitForCheck(early, since: checkStarted, again: true)
                    snapshot = try await Task.detached { try AudienceFile.snapshot(folder) }.value
                }
                setActivity(nil)
                guard current(), !Task.isCancelled else { return }
                // Still not the files being uploaded: reported as not checked, never as their score.
                let check = PublishCheck.matches(checked, snapshot) ? checked.outcome : .failed(PublishCheck.changedReason)
                let alert = PublishConfirmation.confirmation(choice, address: address, draft: draft, count: snapshot.count,
                                                             retry: retry, baseURL: account.baseURL, check: check)
                guard Dialogs.answer?(alert.messageText) ?? (PublishConfirmation.present(alert) == .alertSecondButtonReturn) else { return }
                if let name = choice.newFolder {
                    // Only now, after the final confirmation. The same name again returns the same
                    // folder, so a retry after a later failure creates no duplicate.
                    setActivity("주제 폴더 만드는 중…")
                    let created = try await publisher.createFolder(name)
                    guard PublishPath.key(created.name) == PublishPath.key(name) else {
                        throw CoreError.failed("만든 폴더가 입력한 이름과 다릅니다. 파일 ▸ 초안 게시에서 폴더를 확인한 다음 다시 게시하세요.")
                    }
                    guard current(), !Task.isCancelled else { return }
                    target = try PublishTarget(slug: target.slug, customer: nil, folder: created.id)
                }
                setActivity("게시 중…")
                let revision: Int
                do {
                    revision = try await publisher.publish(snapshot, title: draft.title, target: target, revision: choice.revision,
                                                           isPrivate: choice.isPrivate, stateFile: state, preference: preference)
                } catch AccountError.server(409) {
                    setActivity(nil)
                    guard Dialogs.alert("게시 버전 충돌", "서버와 게시 요청이 충돌했습니다. 목록을 다시 불러와 대상과 최신 버전을 확인하세요.",
                                        ok: "목록 갱신 및 다시 선택", cancel: "취소", style: .warning) else { return }
                    previous = nil
                    continue
                } catch _ where publisher.outcomeUnknown {
                    Dialogs.alert("게시 결과를 확인하지 못했습니다",
                                  PublishConfirmation.uncertainMessage(target, baseURL: account.baseURL,
                                                                       hasLocalEdits: hasUnsavedEdits || notesPane.box.isEditing,
                                                                       scope: choice.audience),
                                  style: .warning)
                    return
                }
                let completion = retry ? "이전 요청 재확인 완료" : "게시 완료"
                let prior = publisher.confirmedPriorRevision.map { "이전 요청은 버전 \($0)에 이미 반영되었습니다.\n" } ?? ""
                if choice.isPrivate {
                    Dialogs.alert(retry ? completion : "비공개로 게시했습니다",
                                  "\(prior)\(choice.audience) · 버전 \(revision)\n\(address.absoluteString)\n\n" +
                                  "이 주소는 아직 열리지 않습니다. 홈 ▸ 내 게시본 관리에서 가져와서 열어 확인한 다음 공개…를 선택하세요.")
                    return
                }
                let listing = target.folderListing(account.baseURL).map { "\n폴더 목록 · \($0.absoluteString)" } ?? ""
                if Dialogs.alert(completion, "\(prior)\(choice.scope) · 버전 \(revision)\n\(address.absoluteString)\(listing)",
                                 ok: "브라우저에서 열기", cancel: "닫기") {
                    NSWorkspace.shared.open(address)
                }
                return
            }
        } catch is CancellationError {
            return
        } catch {
            var reason = (error as? CoreError)?.localizedDescription ?? AccountMenu.failureMessage(error)
            if case AccountError.server(let code) = error {
                switch code {
                case 400: reason = "게시 요청을 처리할 수 없습니다. 파일과 덱 경로를 확인하세요."
                case 403: reason = "이 대상에 게시할 권한이 없습니다. 관리자에게 권한을 요청하거나 파일 ▸ 초안 게시에서 권한이 있는 다른 폴더를 선택하세요."
                case 404: reason = "게시 대상을 찾을 수 없습니다. 파일 ▸ 초안 게시를 다시 열어 폴더와 경로를 확인하세요."
                default: reason += " (HTTP \(code))"
                }
            }
            Dialogs.alert("게시하지 못했습니다", reason, style: .warning)
        }
    }

    func showCustomers(_ parent: NSWindow, _ publisher: Publisher) async {
        _ = await platformSheet(parent) { finish in
            CustomerSettings(publisher: publisher) { finish(nil) }
        }
    }

    /// Await the pre-publish check, showing its elapsed seconds in the status bar. The browser
    /// measurement and the static check each have their own time limit, so this wait is bounded.
    private func waitForCheck(_ task: Task<CheckedBundle, Never>, since start: Date, again: Bool = false) async -> CheckedBundle {
        let label = again ? "파일이 바뀌어 게시 전 자동 점검을 다시 하는 중" : "게시 전 자동 점검 중"
        // VoiceOver hears the first line only; the seconds then update silently.
        let ticker = Task { @MainActor [weak self] in
            var first = true
            while !Task.isCancelled {
                self?.setActivity("\(label)… \(Int(Date().timeIntervalSince(start)))초 (화면 확인과 파일 검사, 보통 최대 \(PublishCheck.limit)초)",
                                  announce: first)
                first = false
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        defer { ticker.cancel() }
        return await task.value
    }

    private func destination(_ parent: NSWindow, _ publisher: Publisher, _ account: AccountSession,
                             _ previous: PublishTarget?) async -> PublishChoice? {
        await platformSheet(parent) { finish in
            PublishBrowser(publisher: publisher, account: account, previous: previous, finish: finish)
        }
    }

    private func platformSheet<Content: View>(_ parent: NSWindow,
                                            content: (@escaping (PublishChoice?) -> Void) -> Content) async -> PublishChoice? {
        let sheet = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        sheet.sharingType = .none
        var result: PublishChoice?
        let browser = content { [weak sheet] choice in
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
