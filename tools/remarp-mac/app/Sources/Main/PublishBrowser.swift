import AppKit
import SwiftUI

@MainActor struct PublishBrowser: View {
    let publisher: Publisher
    let account: AccountSession
    let previous: PublishTarget?
    let finish: (PublishChoice?) -> Void

    @State private var selection = PublishSelection()
    @State private var request = 0
    @State private var loading = true
    @State private var failure: String?
    @State private var returning = false
    @State private var settingsError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("게시 대상").font(.title2.bold())
                Spacer()
                if selection.directory?.isAdmin == true && failure == nil {
                    Button("고객 설정 및 추가…", action: settings)
                        .disabled(loading)
                }
                Button("새로고침", action: reload).disabled(loading)
            }
            if settingsError {
                notice("브라우저를 열 수 없습니다. 고객 설정을 다시 시도하세요.")
            } else if returning {
                notice("웹에서 로그인 후 고객 관리 탭을 여세요. 돌아와 목록이 그대로면 새로고침하세요.")
            }
            if loading {
                ProgressView("게시 대상 불러오는 중…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let failure {
                VStack {
                    notice(failure)
                    Button("다시 시도", action: reload)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let directory = selection.directory {
                if let message = selection.selectionNotice { notice(message) }
                if let message = directory.customerFailure { notice(message) }
                if !directory.canPublish {
                    notice("게시 권한이 없습니다. 관리자에게 권한을 요청하세요.")
                }
                if selection.folder == .all {
                    folders(directory)
                } else {
                    contents
                }
            }
            Spacer(minLength: 0)
            Divider()
            HStack {
                Spacer()
                Button("취소") { finish(nil) }.keyboardShortcut(.cancelAction)
                Button("게시 내용 확인") {
                    if let choice = try? selection.choice() { finish(choice) }
                }
                .disabled(loading || failure != nil || (try? selection.choice()) == nil)
            }
        }
        .padding(20)
        .frame(width: 580, height: 480)
        .task(id: request) {
            do {
                let listing = try await publisher.directory()
                try Task.checkCancellation()
                selection.refresh(listing, previous: previous)
                loading = false
            } catch {
                guard !Task.isCancelled else { return }
                failure = (error as? CoreError)?.localizedDescription ?? (error as? AccountError == .server(403)
                    ? "게시 대상 목록을 볼 권한이 없습니다. 관리자에게 권한을 요청하세요." : "게시 대상 목록을 불러오지 못했습니다. " + AccountMenu.failureMessage(error))
                loading = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if returning { reload() }
        }
    }

    private func notice(_ message: String) -> some View {
        Text(message).fixedSize(horizontal: false, vertical: true)
            .task(id: message) {
                guard let window = NSApp.keyWindow else { return }
                NSAccessibility.post(element: window, notification: .announcementRequested,
                                     userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
    }

    private func reload() {
        returning = false
        settingsError = false
        loading = true
        failure = nil
        request += 1
    }

    private func settings() {
        let url = account.customerSettings ?? account.baseURL.appendingPathComponent("login", isDirectory: true)
        returning = NSWorkspace.shared.open(url)
        settingsError = !returning
    }

    private func folders(_ directory: PublishDirectory) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Text(PublishFolder.all.name).bold().accessibilityAddTraits(.isHeader)
                Spacer()
                TextField("고객 검색", text: $selection.query)
                    .accessibilityLabel("고객 검색")
                    .frame(width: 220)
            }
            List {
                folder(.everyone, icon: "globe")
                Section("고객 전용") {
                    if directory.customerFailure != nil {
                        Text("고객 폴더를 사용할 수 없습니다.")
                    } else if directory.customers.isEmpty {
                        Text(directory.isAdmin ? "등록된 고객이 없습니다. 고객 설정에서 추가하세요."
                            : directory.canPublish ? "등록된 고객이 없습니다." : "고객 목록을 볼 권한이 없습니다.")
                    } else if selection.customers.isEmpty {
                        Text("검색 결과가 없습니다.")
                    }
                    ForEach(selection.customers, id: \.self) { name in
                        folder(.customer(name), icon: "folder.fill")
                    }
                }
            }
        }
    }

    private func folder(_ folder: PublishFolder, icon: String) -> some View {
        Button {
            selection.navigate(folder)
        } label: {
            HStack {
                Label(folder.name, systemImage: icon)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { selection.navigate(.all) } label: {
                    Label(PublishFolder.all.name, systemImage: "chevron.left")
                }
                Text(selection.folder == .everyone ? "/ " + selection.folder.name : "/ 고객 전용 / " + selection.folder.name).bold()
            }
            HStack {
                Text("새 게시").font(.headline).accessibilityAddTraits(.isHeader)
                TextField("새 덱 경로 (예: demo-deck)", text: $selection.slug)
                    .accessibilityLabel("새 덱 경로")
                    .disabled(selection.update != nil || selection.directory?.canPublish != true || customerUnavailable)
                if selection.update != nil {
                    Button("기존 덱 선택 해제") { selection.update = nil }
                }
            }
            Text("기존 덱 갱신").font(.headline).accessibilityAddTraits(.isHeader)
            List(selection: selectedSlug) {
                if selection.decks.isEmpty { Text("이 폴더에 표시할 덱이 없습니다.") }
                ForEach(selection.decks, id: \.slug) { deck in
                    let status = deck.takenDown == true ? "게시 중단" : deck.editable == true ? "현재 버전 \(deck.headRev)" : "읽기 전용"
                    HStack {
                        Image(systemName: selection.update == deck ? "checkmark.circle.fill" : "doc")
                            .accessibilityHidden(true)
                        VStack(alignment: .leading) {
                            Text(deck.title).lineLimit(1)
                            Text(deck.slug).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(status)
                    }
                    .tag(deck.slug)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(Text("\(deck.title), \(deck.slug), \(status)"))
                    .accessibilityAddTraits(selection.update == deck ? .isSelected : [])
                    .accessibilityValue(selection.update == deck ? Text("선택됨") : Text("선택 안 됨"))
                    .disabled(!deck.available || selection.directory?.canPublish != true || customerUnavailable)
                }
            }
            if let choice = try? selection.choice() {
                Text(choice.target.scope + (choice.revision == nil ? " · 새 게시" : " · 기존 덱 갱신")).bold()
                Text(choice.target.address(account.baseURL).absoluteString).textSelection(.enabled)
            } else if (selection.update != nil || !selection.slug.isEmpty) && selection.directory?.canPublish == true {
                notice(validationMessage).foregroundStyle(.red)
            }
        }
    }

    private var selectedSlug: Binding<String?> {
        Binding(get: { selection.update?.slug }, set: { slug in
            guard selection.directory?.canPublish == true, !customerUnavailable,
                  let slug, let deck = selection.decks.first(where: { $0.slug == slug && $0.available }) else { return }
            selection.update = deck
        })
    }

    private var customerUnavailable: Bool {
        selection.folder != .everyone && selection.directory?.customerFailure != nil
    }

    private var validationMessage: String {
        do { _ = try selection.choice(); return "" }
        catch { return error.localizedDescription }
    }
}
