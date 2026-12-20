import AppKit

extension PublishDirectory.Deck {
    func matchesLibrarySearch(_ query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = "/" + (customer.map { $0 + "/" } ?? "") + slug
        return term.isEmpty || title.localizedCaseInsensitiveContains(term) || path.localizedCaseInsensitiveContains(term)
    }
}

extension ImportController {
    /// A library list or download stops when the window opens another deck or starts presenting.
    static let libraryChanged = "열린 자료나 발표 상태가 바뀌어 내 발표자료 요청을 멈췄습니다. 홈의 내 서버 발표자료에서 다시 선택하세요."

    /// The publisher for listing and downloading the signed-in user's decks. Its requests stop
    /// when the window starts presenting, opens another deck or another open starts.
    private func libraryPublisher(_ account: AccountSession, _ transport: HTTPTransport, original: Deck?) throws -> Publisher {
        try Publisher(account, transport: transport, stale: Self.libraryChanged) { [weak self] in
            guard let self else { return false }
            return self.isIdle && self.main.deck == original && self.main.session == nil && !self.main.startingPresentation
        }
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
