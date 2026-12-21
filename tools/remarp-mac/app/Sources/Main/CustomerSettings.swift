import AppKit
import SwiftUI

@MainActor struct CustomerSettings: View {
    let publisher: Publisher
    let finish: () -> Void

    private enum Action: Equatable {
        case reload, view(String), create(String), reset(String)
    }

    @State private var action: Action? = .reload
    @State private var customers: [Customer]?
    @State private var denied = false
    @State private var path = ""
    @State private var pathError: String?
    @State private var notice: String?
    @State private var reset: String?
    @State private var result: CustomerPassword?
    @State private var visible = false
    @State private var copied = false
    @State private var active = true
    @State private var focusEpoch = 0

    private var name: String { path.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var issue: String? { pathError ?? Customer.issue(name, in: customers ?? []) }
    private let success = Color(nsColor: HomeTheme.hex(0x167349))
    private let warning = Color(nsColor: HomeTheme.hex(0xa34c00))

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("고객 설정").font(.title2.bold())
                Spacer()
                if action != nil { ProgressView().controlSize(.small) }
                Button("새로고침") { start(.reload) }.disabled(action != nil)
            }
            if publisher.customerAdmin {
                creation
            } else {
                Text("고객 추가와 비밀번호 재설정은 관리자에게 요청하세요.")
                    .foregroundStyle(Color(nsColor: HomeTheme.textSecondary))
            }
            if denied {
                Text("이 계정은 고객 비밀번호를 볼 수 없습니다. 비밀번호가 필요하면 관리자에게 요청하세요.")
                    .foregroundStyle(warning)
            }
            if let notice {
                Text(notice).foregroundStyle(Color(nsColor: HomeTheme.textError))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !denied, let result { passwordPanel(result) }
            ScrollView {
                LazyVStack(spacing: 8) {
                    if customers?.isEmpty == true { Text("등록된 고객이 없습니다.").padding() }
                    ForEach(customers ?? []) { customer in row(customer) }
                }
            }
            .disabled(action != nil)
            HStack {
                Spacer()
                Button("닫기") { hide(); finish() }.keyboardShortcut(.cancelAction)
                    .disabled(writing)
            }
        }
        .padding(20)
        .frame(width: 600, height: 520)
        .foregroundStyle(Color(nsColor: HomeTheme.textPrimary))
        .background(Color(nsColor: HomeTheme.body))
        .tint(Color(nsColor: HomeTheme.accent))
        .environment(\.colorScheme, .light)
        .task(id: action) { if let action { await run(action) } }
        .task(id: result?.name) {
            guard result != nil else { return }
            do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
            hide()
        }
        .onDisappear { active = false; hide() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            active = false
            focusEpoch += 1
            hide()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            active = true
        }
        .alert("비밀번호 재설정", isPresented: Binding(get: { reset != nil }, set: { if !$0 { reset = nil } }),
               presenting: reset) { customer in
            Button("재설정", role: .destructive) { start(.reset(customer)) }
            Button("취소", role: .cancel) {}
        } message: { customer in
            Text("/\(customer)의 비밀번호를 자동 생성합니다. 지금 비밀번호로는 더 이상 열람할 수 없습니다.")
        }
    }

    private var writing: Bool {
        switch action {
        case .create, .reset: return true
        default: return false
        }
    }

    private var creation: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("고객 경로 /")
                TextField("예: acme", text: $path).onChange(of: path) { _ in pathError = nil }
                Button("고객 추가") { start(.create(name)) }
                    .buttonStyle(.borderedProminent)
                    .disabled(customers == nil || issue != nil)
            }
            if !path.isEmpty, let issue {
                Text(issue).foregroundStyle(warning)
            } else {
                Text("추가할 때 강한 비밀번호를 자동 생성합니다.").foregroundStyle(.secondary)
            }
        }.disabled(action != nil)
    }

    private func row(_ customer: Customer) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("/" + customer.name).font(.headline).lineLimit(2)
                HStack {
                    Text("자료 \(customer.decks)개")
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
            if !denied && customer.password != "reset_required" {
                Button("비밀번호 보기") { start(.view(customer.name)) }
            }
            if publisher.customerAdmin {
                Button("재설정…") { hide(); reset = customer.name }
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
                    Text(verbatim: visible ? value : "••••••••")
                        .font(.body.monospaced()).privacySensitive().lineLimit(4)
                    Spacer()
                    if !visible { Button("보기") { visible = true } }
                    Button("복사") { copy(value) }
                }
            }
            HStack {
                if let updated = password.updated {
                    Text("마지막 변경 " + updated)
                }
                Text(copied ? "복사됨 · 60초 후 클립보드 삭제" : "60초 후 자동 숨김")
                Spacer()
                Button("숨기기", action: hide)
            }.font(.caption)
        }
        .padding(12)
        .background(Color(nsColor: HomeTheme.selection), in: RoundedRectangle(cornerRadius: HomeTheme.radiusElement))
    }

    private func copy(_ value: String) {
        copied = CustomerClipboard.copy(value)
        if !copied { notice = "복사하지 못했습니다." }
    }

    private func hide() {
        result = nil
        visible = false
        copied = false
    }

    private func start(_ next: Action) {
        hide()
        notice = nil
        action = next
    }

    private func run(_ next: Action) async {
        defer { action = nil }
        switch next {
        case .reload: break
        case .view(let customer):
            guard !denied else { return }
            do {
                let epoch = focusEpoch
                let reply = try await publisher.customerPassword(customer)
                guard active, epoch == focusEpoch, !Task.isCancelled else { return }
                if reply.value != nil {
                    result = reply
                    visible = true
                } else {
                    notice = "/\(customer) · 확인 불가, 재설정 필요"
                    if let index = customers?.firstIndex(where: { $0.name == customer }) {
                        customers?[index].password = "reset_required"
                    }
                }
            } catch AccountError.server(403) where publisher.lastErrorCode == "password_view_denied" {
                denyViewing()
                await refreshList(keepingDenial: true)
            } catch { notice = message(error) }
            return
        case .create(let customer), .reset(let customer):
            let create = next == .create(customer)
            do {
                let reply = try await publisher.generatePassword(customer, create: create)
                if create { path = "" }
                if !denied && active && !Task.isCancelled && reply.value != nil { result = reply }
                if reply.storageFailed {
                    notice = "/\(customer)의 새 비밀번호를 서버에 저장하지 못했습니다. 목록에서 다시 재설정하세요."
                } else if denied || !active {
                    notice = "/\(customer)의 비밀번호가 변경되었습니다."
                }
            } catch {
                switch publisher.lastErrorCode {
                case "reserved": pathError = "예약된 경로입니다. 다른 경로를 입력하세요."
                case "deck_route", "route_taken": pathError = "사용 중인 경로입니다. 다른 경로를 입력하세요."
                case "customer_exists": notice = "이미 등록된 고객입니다. 목록에서 재설정하세요."
                case "invalid_slug", "bad_request": pathError = "경로 형식을 확인하세요."
                default: notice = message(error)
                }
            }
        }
        await refreshList()
    }

    private func refreshList(keepingDenial: Bool = false) async {
        do {
            let listing = try await publisher.customerList()
            customers = listing.customers
            if listing.canViewPasswords == false {
                if let result, !result.storageFailed { notice = "/\(result.name)의 비밀번호가 변경되었습니다." }
                denyViewing()
            } else if !keepingDenial {
                denied = false
            }
        } catch {
            customers = nil
            notice = [notice, "목록을 불러오지 못했습니다. " + message(error)].compactMap { $0 }.joined(separator: " ")
        }
    }

    private func denyViewing() {
        denied = true
        hide()
        CustomerClipboard.clear()
    }

    private func message(_ error: Error) -> String {
        if error as? AccountError == .server(403) {
            return writing ? "고객 추가와 재설정에는 관리자 권한이 필요합니다." : "고객 정보를 볼 권한이 없습니다. 관리자에게 문의하세요."
        }
        if error as? AccountError == .server(404) { return "고객을 찾을 수 없습니다. 새로고침하세요." }
        if error is CancellationError { return "요청이 취소되었습니다." }
        return (error as? CoreError)?.localizedDescription ?? AccountMenu.failureMessage(error)
    }
}

/// Keep only the pasteboard revision. A later copy, including one by another app, wins.
@MainActor enum CustomerClipboard {
    private static var revision: Int?

    static func copy(_ value: String, to board: NSPasteboard = .general) -> Bool {
        let item = NSPasteboardItem()
        guard item.setString(value, forType: .string),
              item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        else { return false }
        board.clearContents()
        guard board.writeObjects([item]) else { return false }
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
    }
}
