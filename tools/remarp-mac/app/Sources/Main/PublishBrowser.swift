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
    @State private var managing = false
    @State private var newFolder = ""
    @State private var working = false
    @State private var actionNotice: String?
    @State private var pendingFolder: PublishFolder?
    @State private var moveTarget: PublishFolder?

    var body: some View {
        if managing {
            CustomerSettings(publisher: publisher) {
                reload()
                managing = false
            }
        } else {
            browser
        }
    }

    private var browser: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("게시 대상").font(.title2.bold())
                Spacer()
                Button("고객 설정…") { managing = true }.disabled(loading || working)
                Button("새로고침") {
                    actionNotice = nil
                    reload()
                }.disabled(loading || working)
            }
            if let actionNotice { notice(actionNotice) }
            if loading {
                ProgressView("게시 대상 불러오는 중…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let failure {
                VStack {
                    notice(failure)
                    Button("다시 시도", action: reload).disabled(working)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let directory = selection.directory {
                if selection.folder == .all, let message = selection.selectionNotice { notice(message) }
                if selection.folder == .all, let message = directory.customerFailure { notice(message) }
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
                .disabled(loading || working || failure != nil || (try? selection.choice()) == nil)
            }
        }
        .padding(20)
        .frame(width: 600, height: 520)
        .task(id: request) {
            do {
                let listing = try await publisher.directory()
                try Task.checkCancellation()
                selection.refresh(listing, previous: previous)
                if let next = pendingFolder {
                    pendingFolder = nil
                    switch next {
                    case .everyone: selection.navigate(next)
                    case .topic(let id) where listing.folder(id) != nil: selection.navigate(next)
                    default: break
                    }
                }
                loading = false
            } catch {
                guard !Task.isCancelled else { return }
                pendingFolder = nil
                failure = (error as? CoreError)?.localizedDescription ?? (error as? AccountError == .server(403)
                    ? "게시 대상 목록을 볼 권한이 없습니다. 관리자에게 권한을 요청하세요." : "게시 대상 목록을 불러오지 못했습니다. " + AccountMenu.failureMessage(error))
                loading = false
            }
        }
        // The destination is captured when the alert is built, so dismissal cannot drop it.
        .alert("폴더 이동", isPresented: Binding(get: { moveTarget != nil }, set: { if !$0 { moveTarget = nil } }),
               presenting: moveTarget) { destination in
            Button("이동") { move(to: destination) }
            Button("취소", role: .cancel) { moveTarget = nil }
        } message: { destination in
            Text(moveMessage(destination))
        }
    }

    private func moveMessage(_ destination: PublishFolder) -> String {
        guard let deck = selection.update else { return "" }
        return "\(deck.title) (\(deck.slug))\n\(selection.title(selection.folder)) → \(selection.title(destination))\n\n" +
            "목록 분류만 바뀝니다. 주소, 공개 범위와 게시된 버전은 그대로입니다."
    }

    private func failureText(_ error: Error) -> String {
        (error as? CoreError)?.localizedDescription ?? AccountMenu.failureMessage(error)
    }

    /// An explicit server write. The listing is read again afterwards whatever the result.
    private func createFolder() {
        let name = newFolder
        working = true
        actionNotice = nil
        Task {
            do {
                let created = try await publisher.createFolder(name)
                newFolder = ""
                pendingFolder = .topic(created.id)
                actionNotice = "주제 폴더 \(created.name)을(를) 사용할 수 있습니다. 공개 자료의 분류이며 고객이나 비밀번호는 만들지 않습니다."
            } catch {
                actionNotice = failureText(error)
            }
            working = false
            reload()
        }
    }

    /// A conflict is never retried: the listing is reloaded and the user chooses again.
    private func move(to destination: PublishFolder) {
        guard let deck = selection.update else { return }
        moveTarget = nil
        let id: String?
        if case .topic(let folder) = destination { id = folder } else { id = nil }
        let label = selection.title(destination)
        working = true
        actionNotice = nil
        Task {
            do {
                let result = try await publisher.classify(deck, to: id)
                pendingFolder = destination
                switch result {
                case .unchanged:
                    actionNotice = "\(deck.title) 덱은 이미 \(label)에 있습니다."
                case .listingDelayed:
                    actionNotice = "\(deck.title) 덱을 \(label)(으)로 옮겼습니다. 웹 공개 목록에는 조금 늦게 반영됩니다. 다시 옮기지 마세요."
                case .moved:
                    actionNotice = "\(deck.title) 덱을 \(label)(으)로 옮겼습니다. 주소와 공개 범위는 그대로입니다."
                }
            } catch {
                actionNotice = failureText(error)
            }
            working = false
            reload()
        }
    }

    private func notice(_ message: String) -> some View {
        Label(message, systemImage: "info.circle")
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .task(id: message) {
                guard let window = NSApp.keyWindow else { return }
                NSAccessibility.post(element: window, notification: .announcementRequested,
                                     userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
    }

    private func reload() {
        loading = true
        failure = nil
        request += 1
    }

    private func folders(_ directory: PublishDirectory) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Text(PublishFolder.all.name).bold().accessibilityAddTraits(.isHeader)
                Spacer()
                TextField(directory.foldersLoaded ? "폴더 또는 고객 검색" : "고객 검색", text: $selection.query)
                    .accessibilityLabel(directory.foldersLoaded ? "폴더 또는 고객 검색" : "고객 검색")
                    .disabled(directory.customers.isEmpty && directory.folders.isEmpty)
                    .frame(width: 220)
            }
            List {
                if directory.foldersLoaded {
                    Text(PublishFolder.everyone.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)
                }
                folder(.everyone, icon: "globe")
                if directory.foldersLoaded {
                    if directory.folders.isEmpty {
                        Text("주제 폴더가 없습니다.")
                    } else if selection.topicFolders.isEmpty {
                        Text("검색 결과가 없습니다.")
                    }
                    ForEach(selection.topicFolders, id: \.id) { item in
                        folder(.topic(item.id), icon: "folder")
                    }
                    if directory.canPublish {
                        HStack {
                            TextField("새 주제 폴더 이름 (예: Claude)", text: $newFolder)
                                .accessibilityLabel("새 주제 폴더 이름")
                            Button("폴더 만들기", action: createFolder)
                                .disabled(working || newFolder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                } else if let reason = directory.folderFailure {
                    notice(reason)
                }
                Text("고객 전용")
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                Group {
                    if directory.customerFailure != nil {
                        Text("고객 폴더를 선택할 수 없습니다.")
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
                Label(selection.title(folder), systemImage: icon)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(folder.isPublic ? "전체 공개" : "고객 전용")
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { selection.navigate(.all) } label: {
                    Label(PublishFolder.all.name, systemImage: "chevron.left")
                }
                Text(breadcrumb).bold()
            }
            if selection.folder == .everyone, let reason = selection.directory?.folderFailure {
                // Decks filed in a topic folder are not listed while the classification is unknown.
                notice(reason)
            }
            HStack {
                Text("새 게시").font(.headline).accessibilityAddTraits(.isHeader)
                TextField(selection.folder == .everyone && selection.directory?.foldersLoaded == true
                          ? "새 덱 경로 (예: demo-deck 또는 claude-code/ch2-bedrock)" : "새 덱 경로 (예: demo-deck)",
                          text: $selection.slug)
                    .accessibilityLabel("새 덱 경로")
                    .onChange(of: selection.slug) { value in
                        if !value.isEmpty { selection.selectionNotice = nil }
                    }
                    .disabled(selection.update != nil || !selection.canChooseDeck)
                if selection.update != nil && selection.canChooseDeck {
                    Button("기존 덱 선택 해제") { selection.selectRow(nil) }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                if customerUnavailable, let reason = selection.directory?.customerFailure {
                    notice(reason)
                } else if let reason = selection.selectionNotice {
                    notice(reason)
                } else if !selection.slug.isEmpty && selection.canChooseDeck && (try? selection.choice()) == nil {
                    notice("경로 오류 · " + validationMessage)
                }
            }
            .frame(minHeight: 36, alignment: .topLeading)
            HStack {
                Text("기존 덱 갱신").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if !selection.moveDestinations.isEmpty {
                    Menu("다른 폴더로 이동") {
                        ForEach(selection.moveDestinations, id: \.self) { destination in
                            Button(selection.title(destination)) { moveTarget = destination }
                        }
                    }
                    .accessibilityLabel("선택한 덱을 다른 폴더로 이동")
                    .disabled(working)
                    .fixedSize()
                }
            }
            if selection.decks.isEmpty {
                Text("이 폴더에 표시할 덱이 없습니다.").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                PublishDeckList(selection: $selection).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if selection.canKeepPrivate { privacy }
            VStack(alignment: .leading, spacing: 4) {
                if let choice = try? selection.choice() {
                    Text(choice.audience + (choice.revision == nil ? " · 새 게시" : " · 기존 덱 갱신")).bold()
                    Text(choice.target.address(account.baseURL).absoluteString).textSelection(.enabled)
                    if let listing = choice.target.folderListing(account.baseURL) {
                        Text("폴더 목록 · " + listing.absoluteString).font(.caption).textSelection(.enabled)
                    }
                    if choice.existing == nil, choice.isFiled, let label = choice.folderLabel {
                        Text("분류 경로 · 전체 공개 / \(label) / \(choice.target.slug) (\(choice.newFolder == nil ? "기존 폴더" : "새 폴더, 게시 버튼을 누른 뒤에 만듭니다"))")
                            .font(.caption)
                    }
                    if let typed = choice.typedDeck {
                        Text("덱 경로 · \(typed) → \(choice.target.slug)").font(.caption)
                    }
                } else if customerUnavailable, let saved = selection.update {
                    Text("고객 전용 · \(selection.folder.name) · 이전 선택 유지 중").bold()
                    Text("\(saved.title) · \(saved.slug) · 게시할 수 없습니다.").lineLimit(1)
                } else if selection.update != nil && selection.canChooseDeck {
                    notice(validationMessage)
                }
            }
            .frame(minHeight: 58, alignment: .topLeading)
        }
    }

    /// Only a new deck offers the choice; an existing one shows its state and says why it is fixed.
    private var privacy: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("비공개로 게시", isOn: Binding(get: { selection.isPrivate }, set: { selection.keepsPrivate = $0 }))
                .disabled(selection.update != nil || !selection.canChooseDeck)
                .accessibilityHint(selection.privacyNote)
            Text(selection.privacyNote).font(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var customerUnavailable: Bool {
        selection.folder.customerName != nil && selection.directory?.customerFailure != nil
    }

    private var breadcrumb: String {
        switch selection.folder {
        case .customer(let name): return "/ 고객 전용 / " + name
        case .topic: return "/ 전체 공개 / " + selection.title(selection.folder)
        case .everyone where selection.directory?.foldersLoaded == true: return "/ 전체 공개 / " + PublishChoice.unfiled
        default: return "/ " + selection.folder.name
        }
    }

    private var validationMessage: String {
        do { _ = try selection.choice(); return "" }
        catch { return error.localizedDescription }
    }
}
