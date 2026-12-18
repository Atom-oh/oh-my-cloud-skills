import AppKit
import SwiftUI

extension PublishDirectory.Deck {
    func matchesLibrarySearch(_ query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let audience = customer.map { "고객 전용 · " + $0 } ?? "전체 공개"
        return term.isEmpty || [title, slug, audience].contains { $0.localizedCaseInsensitiveContains(term) }
    }
}

private struct MyDeckList: View {
    let decks: [PublishDirectory.Deck]
    let choose: (PublishDirectory.Deck) -> Void
    @State private var search = ""

    private var matches: [PublishDirectory.Deck] {
        decks.filter { $0.matchesLibrarySearch(search) }
    }

    var body: some View {
        VStack {
            TextField("제목, 주소 또는 고객 검색", text: $search)
            if matches.isEmpty {
                Text(decks.isEmpty ? "게시한 발표자료가 없습니다." : "검색 결과가 없습니다.")
                    .foregroundStyle(.secondary).frame(maxHeight: .infinity)
            } else {
                List(matches, id: \.slug) { deck in
                    Button { choose(deck) } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(deck.title).lineLimit(1)
                                Text((deck.customer.map { "고객 전용 · " + $0 } ?? "전체 공개") +
                                     " / " + deck.slug + " · v" + String(deck.headRev))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "arrow.down.doc").accessibilityLabel("열기")
                        }.padding(.vertical, 4).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }.frame(width: 480, height: 330)
    }
}

extension ImportController {
    /// A library list or download stops when the window opens another deck or starts presenting.
    static let libraryChanged = "열린 자료나 발표 상태가 바뀌어 내 발표자료 요청을 멈췄습니다. 내 발표자료에서 다시 선택하세요."

    /// The publisher for listing and downloading the signed-in user's decks. Its requests stop
    /// when the window starts presenting, opens another deck or another open starts.
    private func libraryPublisher(_ account: AccountSession, _ transport: HTTPTransport, original: Deck?) throws -> Publisher {
        try Publisher(account, transport: transport, stale: Self.libraryChanged) { [weak self] in
            guard let self else { return false }
            return self.isIdle && self.main.deck == original && self.main.session == nil && !self.main.startingPresentation
        }
    }

    func myDecks(account: AccountSession, transport: HTTPTransport) async throws {
        guard isIdle else { return }
        let original = main.deck
        let publisher = try libraryPublisher(account, transport, original: original)
        main.setActivity("내 발표자료 불러오는 중…")
        defer { main.setActivity(nil) }
        let decks = try await publisher.ownedDecks()
        let alert = NSAlert()
        alert.messageText = "내 발표자료"
        alert.informativeText = "자료를 선택하면 최신 게시본을 이 Mac의 작업본으로 엽니다."
        alert.addButton(withTitle: "닫기")
        var selected: PublishDirectory.Deck?
        let view = NSHostingView(rootView: MyDeckList(decks: decks) { deck in
            selected = deck
            NSApp.stopModal()
        })
        view.frame.size = view.fittingSize
        alert.accessoryView = view
        alert.runModal()
        guard let selected else { return }
        try await download(selected, with: publisher, original: original)
    }

    /// The home's 가져와서 열기: the latest published version of one of the user's decks, opened
    /// as a working copy. The publisher checks ownership and the account again before the files.
    func openOwned(_ deck: PublishDirectory.Deck, account: AccountSession, transport: HTTPTransport) async throws {
        guard isIdle else { return }
        let original = main.deck
        let publisher = try libraryPublisher(account, transport, original: original)
        defer { main.setActivity(nil) }
        try await download(deck, with: publisher, original: original)
    }

    private func download(_ selected: PublishDirectory.Deck, with publisher: Publisher, original: Deck?) async throws {
        main.setActivity("발표자료 내려받는 중…")
        let download = try await publisher.download(selected)
        guard await main.saveBeforeLeaving(), isIdle, main.deck?.id == original?.id,
              main.session == nil, !main.startingPresentation else { return }
        try Task.checkCancellation()
        await open(download.entry) {
            !Task.isCancelled && main.session == nil && !main.startingPresentation
        }
    }
}
