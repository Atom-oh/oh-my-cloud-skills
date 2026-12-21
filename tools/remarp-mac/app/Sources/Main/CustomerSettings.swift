import AppKit
import SwiftUI

@MainActor struct CustomerSettings: View {
    static let signedOut = Notification.Name("CustomerSettingsSignedOut")
    let publisher: Publisher
    let finish: () -> Void

    private enum Action: Equatable {
        case reload, view(String), create(String), reset(String)
    }

    private struct Request: Equatable {
        let action: Action?
        let epoch: Int
    }

    @State private var grantEpoch = 0
    @State private var action: Action? = .reload
    @State private var customers: [Customer]?
    @State private var denied = false
    @State private var path = ""
    @State private var pathError: String?
    @State private var notice: String?
    @State private var reset: String?
    @State private var input = ""
    @State private var reveal = false
    @State private var generate = false
    @State private var passwordError: String?
    @State private var saved: String?
    @State private var panel = CustomerPasswordPanel()
    @State private var supported = false
    @State private var warningText: String?
    @State private var active = true
    @State private var focusEpoch = 0

    private var name: String { path.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var issue: String? { pathError ?? Customer.issue(name, in: customers ?? []) }
    private let success = Color(nsColor: HomeTheme.hex(0x146347))
    private let warning = Color(nsColor: HomeTheme.hex(0x894a0b))

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("고객 설정").font(.title2.bold())
                Spacer()
                if action != nil { ProgressView().controlSize(.small) }
                Link("웹 대시보드 ↗", destination: publisher.customerDashboard)
                Button("새로고침") { start(.reload) }.disabled(action != nil)
            }
            if customers != nil && !supported {
                Text("이 서버에서는 아직 앱에서 비밀번호를 관리할 수 없습니다. 웹 대시보드에서 고객 설정을 여세요.")
                    .foregroundStyle(warning)
            } else if publisher.customerAdmin {
                if supported && !panel.requiresConfirmation { editor }
            } else {
                Text("고객 추가와 비밀번호 재설정은 관리자에게 요청하세요.")
                    .foregroundStyle(Color(nsColor: HomeTheme.textSecondary))
            }
            if denied {
                Text("이 계정은 고객 비밀번호를 볼 수 없습니다. 비밀번호가 필요하면 관리자에게 요청하세요.")
                    .foregroundStyle(warning)
            }
            if let saved { Text(saved).foregroundStyle(success) }
            if let notice {
                Text(notice).foregroundStyle(Color(nsColor: HomeTheme.textError))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let warningText {
                Text(warningText).foregroundStyle(warning).fixedSize(horizontal: false, vertical: true)
            }
            if let result = panel.result { passwordPanel(result) }
            ScrollView {
                LazyVStack(spacing: 8) {
                    if customers?.isEmpty == true { Text("등록된 고객이 없습니다.").padding() }
                    ForEach(customers ?? []) { customer in row(customer) }
                }
            }
            .disabled(action != nil || panel.requiresConfirmation || reset != nil)
            HStack {
                Spacer()
                Button("닫기") { panel.dismissIfRecoverable(); finish() }.keyboardShortcut(.cancelAction)
                    .disabled(writing || panel.requiresConfirmation)
            }
        }
        .padding(20)
        .frame(width: 600, height: 520)
        .foregroundStyle(Color(nsColor: HomeTheme.textPrimary))
        .background(Color(nsColor: HomeTheme.body))
        .tint(Color(nsColor: HomeTheme.accent))
        .environment(\.colorScheme, .light)
        .task(id: Request(action: action, epoch: grantEpoch)) {
            if let action { await run(action, epoch: grantEpoch) }
        }
        .task(id: panel.result?.name) {
            guard panel.result != nil, !panel.requiresConfirmation else { return }
            do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
            panel.dismissIfRecoverable()
        }
        .onDisappear { clearEditor(); active = false; panel = CustomerPasswordPanel() }
        .onReceive(NotificationCenter.default.publisher(for: CustomerClipboard.cleared)) { _ in
            panel.copied = false
        }
        .onReceive(NotificationCenter.default.publisher(for: Self.signedOut)) { change in
            clearEditor()
            panel = CustomerPasswordPanel()
            grantEpoch += 1
            notice = nil
            warningText = nil
            if change.userInfo?["reload"] as? Bool == true {
                action = .reload
            } else {
                action = nil
                customers = nil
                supported = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            active = false
            reveal = false
            focusEpoch += 1
            panel.dismissIfRecoverable()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            active = true
        }
    }

    private func clearEditor() {
        saved = nil
        reset = nil
        input = ""
        reveal = false
        generate = false
        passwordError = nil
    }

    private var writing: Bool {
        switch action {
        case .create, .reset: return true
        default: return false
        }
    }

    private var editor: some View {
        let problem = passwordError ?? (generate ? nil : CustomerPasswordChoice.issue(input))
        return VStack(alignment: .leading, spacing: 6) {
            if let reset {
                Text("/\(reset) 비밀번호 재설정").bold()
                Text("재설정하면 기존 비밀번호로는 더 이상 열람할 수 없습니다.").foregroundStyle(warning)
            } else {
                HStack {
                    Text("고객 경로 /")
                    TextField("예: acme", text: $path).onChange(of: path) { _ in pathError = nil }
                }
                if !path.isEmpty, let issue { Text(issue).foregroundStyle(warning) }
            }
            HStack {
                Text("새 비밀번호")
                if generate {
                    Text("저장할 때 서버에서 자동 생성합니다.").foregroundStyle(.secondary)
                    Spacer()
                } else {
                    Group {
                        if reveal {
                            TextField("8~128자", text: $input)
                                .disableAutocorrection(true)
                        } else {
                            SecureField("8~128자", text: $input)
                        }
                    }
                    .privacySensitive()
                    .onChange(of: input) { _ in passwordError = nil }
                    Button(reveal ? "가리기" : "보기") { reveal.toggle() }
                }
                Button(generate ? "직접 입력" : "자동 생성") {
                    generate.toggle()
                    reveal = false
                    passwordError = nil
                }
            }
            HStack {
                if let problem, !input.isEmpty || passwordError != nil {
                    Text(problem).foregroundStyle(warning)
                } else if !generate {
                    Text("앞뒤 공백 제외 8자 이상, 전체 128자 이하").foregroundStyle(.secondary)
                }
                Spacer()
                if reset != nil { Button("취소") { clearEditor() } }
                Button(reset == nil ? "고객 추가" : "재설정") {
                    reveal = false
                    if let reset { start(.reset(reset)) } else { start(.create(name)) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(customers == nil || (reset == nil && issue != nil) || problem != nil)
            }
        }.disabled(action != nil)
    }

    private func row(_ customer: Customer) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("/" + customer.name).font(.headline).lineLimit(2)
                HStack {
                    if let count = customer.decks { Text("자료 \(count)개") }
                    if denied {
                        Text("비밀번호 보기 권한 없음").foregroundStyle(.secondary)
                    } else {
                        switch customer.password {
                        case "stored": Text("저장됨").foregroundStyle(success)
                        case "reset_required": Text("확인 불가, 재설정 필요").foregroundStyle(warning)
                        default: Text("상태 확인 불가").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Spacer()
            if supported && !denied && customer.password != "reset_required" {
                Button("비밀번호 보기") { start(.view(customer.name)) }
            }
            if supported && publisher.customerAdmin {
                Button("재설정…") {
                    panel.dismissIfRecoverable()
                    clearEditor()
                    notice = nil
                    warningText = nil
                    reset = customer.name
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: HomeTheme.surface), in: RoundedRectangle(cornerRadius: HomeTheme.radiusElement))
    }

    private func passwordPanel(_ password: CustomerPassword) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("/" + password.name).bold()
            if let value = password.value {
                HStack {
                    Text(verbatim: panel.visible ? value : "••••••••")
                        .font(.body.monospaced()).privacySensitive().lineLimit(4)
                    Spacer()
                    if !panel.visible {
                        Button("보기") { panel.visible = true }
                    } else if panel.requiresConfirmation {
                        Button("가리기") { panel.visible = false }
                    }
                    Button("복사") { copy(value) }
                }
            }
            HStack {
                if let updated = password.updated {
                    Text("마지막 변경 " + updated)
                }
                if panel.copied { Text("복사됨 · 60초 후 클립보드 삭제") }
                if panel.requiresConfirmation {
                    Text("다시 볼 수 없습니다. 지금 복사하세요.").foregroundStyle(warning)
                    Spacer()
                    Button(panel.copied ? "복사 확인" : "직접 기록 완료") { panel = CustomerPasswordPanel() }
                        .disabled(!panel.copied && !panel.visible)
                } else {
                    if !panel.copied { Text("60초 후 자동 숨김") }
                    Spacer()
                    Button("숨기기") { panel.dismissIfRecoverable() }
                }
            }.font(.caption)
        }
        .padding(12)
        .background(Color(nsColor: HomeTheme.selection), in: RoundedRectangle(cornerRadius: HomeTheme.radiusElement))
    }

    private func copy(_ value: String) {
        panel.copied = CustomerClipboard.copy(value)
        if !panel.copied { notice = "복사하지 못했습니다. 직접 기록하거나 다시 복사하세요." }
    }

    private func start(_ next: Action) {
        guard !panel.requiresConfirmation || next == .reload else { return }
        panel.dismissIfRecoverable()
        if !panel.requiresConfirmation {
            notice = nil
            warningText = nil
        }
        saved = nil
        action = next
    }

    private func run(_ next: Action, epoch: Int) async {
        defer { if epoch == grantEpoch { action = nil } }
        switch next {
        case .reload: break
        case .view(let customer):
            guard !denied else { return }
            do {
                let focus = focusEpoch
                let reply = try await publisher.customerPassword(customer)
                guard epoch == grantEpoch, !Task.isCancelled else { return }
                guard active, focus == focusEpoch else {
                    notice = "화면을 전환해 비밀번호를 숨겼습니다. 다시 보기를 누르세요."
                    return
                }
                if reply.value != nil {
                    panel.show(reply, generated: false, denied: denied)
                } else {
                    notice = "/\(customer) · 확인 불가, 재설정 필요"
                    if let index = customers?.firstIndex(where: { $0.name == customer }) {
                        customers?[index].password = "reset_required"
                    }
                }
            } catch AccountError.server(403) where publisher.lastErrorCode == "password_view_denied" {
                guard epoch == grantEpoch else { return }
                denyViewing()
                await refreshList(epoch: epoch, keepingDenial: true)
            } catch {
                if epoch == grantEpoch { notice = message(error) }
            }
            return
        case .create(let customer), .reset(let customer):
            let create = next == .create(customer)
            do {
                let choice: CustomerPasswordChoice = generate ? .generate : .manual(input)
                let reply = try await publisher.setPassword(customer, create: create, choice: choice)
                guard epoch == grantEpoch else { return }
                clearEditor()
                if create { path = "" }
                guard !Task.isCancelled else { return }
                panel.show(reply, generated: true, denied: denied)
                warningText = reply.warningText
                if !reply.storageFailed, case .manual = choice {
                    saved = "/\(customer)의 비밀번호를 저장했습니다."
                }
                if reply.storageFailed {
                    notice = "/\(customer)의 새 비밀번호가 적용됐지만 서버에 저장되지 않았습니다. 목록에서 다시 재설정하세요."
                }
            } catch {
                guard epoch == grantEpoch else { return }
                let reason: String
                let status = error as? AccountError
                if status == .server(400), let problem = CustomerPasswordChoice.message(for: publisher.lastErrorCode) {
                    // Validation did not change the list. Keep the draft available for correction.
                    passwordError = problem
                    return
                }
                let pathFailure = status == .server(400) || status == .server(409)
                switch pathFailure ? publisher.lastErrorCode : nil {
                case "reserved": reason = "예약된 경로입니다. 다른 경로를 입력하세요."
                case "deck_route", "route_taken": reason = "사용 중인 경로입니다. 다른 경로를 입력하세요."
                case "customer_exists": reason = "이미 등록된 고객입니다. 목록에서 재설정하세요."
                case "invalid_slug": reason = "경로 형식을 확인하세요."
                case "bad_request": reason = "입력 내용을 확인하세요."
                default: reason = message(error, write: true)
                }
                if create && pathFailure && publisher.lastErrorCode != "bad_request" {
                    pathError = reason
                } else {
                    notice = "/\(customer) · " + reason
                }
            }
        }
        await refreshList(epoch: epoch)
    }

    private func refreshList(epoch: Int, keepingDenial: Bool = false) async {
        do {
            let listing = try await publisher.customerList()
            guard epoch == grantEpoch, !Task.isCancelled else { return }
            customers = listing.customers
            supported = listing.supportsPasswords
            if let reset, !supported || !listing.customers.contains(where: { $0.name == reset }) {
                clearEditor()
                notice = notice ?? "/\(reset) 고객을 재설정할 수 없습니다. 고객 목록을 확인하세요."
            }
            if listing.canViewPasswords == false {
                denyViewing()
            } else if !keepingDenial {
                denied = false
            }
        } catch {
            guard epoch == grantEpoch, !Task.isCancelled else { return }
            if let status = error as? AccountError, [.server(401), .server(403), .notSignedIn].contains(status) {
                customers = nil
                supported = false
            }
            let failure = "목록을 불러오지 못했습니다. " + message(error)
            if notice?.hasSuffix(failure) != true {
                notice = [notice, failure].compactMap { $0 }.joined(separator: " ")
            }
        }
    }

    private func denyViewing() {
        denied = true
        panel.denyViewing()
        if !panel.requiresConfirmation { CustomerClipboard.clear() }
    }

    private func message(_ error: Error, write: Bool = false) -> String {
        if error as? AccountError == .server(403) {
            return write ? "고객 추가와 재설정에는 관리자 권한이 필요합니다." : "고객 정보를 볼 권한이 없습니다. 관리자에게 문의하세요."
        }
        if error as? AccountError == .server(404) { return "고객을 찾을 수 없습니다. 새로고침하세요." }
        if error is CancellationError { return "요청이 취소되었습니다." }
        return (error as? CoreError)?.localizedDescription ?? AccountMenu.failureMessage(error)
    }
}

/// Keep only the pasteboard revision. A later copy, including one by another app, wins.
@MainActor enum CustomerClipboard {
    static let cleared = Notification.Name("CustomerClipboardCleared")
    private static var revision: Int?

    static func copy(_ value: String, to board: NSPasteboard = .general) -> Bool {
        let item = NSPasteboardItem()
        guard item.setString(value, forType: .string),
              item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        else { return false }
        // AppKit requires the host-only option when preparing the pasteboard, before the write.
        board.prepareForNewContents(with: .currentHostOnly)
        guard board.writeObjects([item]) else {
            revision = nil
            return false
        }
        let copied = board.changeCount
        revision = copied
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            if revision == copied { clear(board) }
        }
        return true
    }

    static func clear(_ board: NSPasteboard = .general) {
        guard let copied = revision else { return }
        revision = nil
        if board.changeCount == copied { board.clearContents() }
        NotificationCenter.default.post(name: cleared, object: nil)
    }
}
