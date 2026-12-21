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
    private func libraryPublisher(_ account: AccountSession, _ transport: HTTPTransport, original: Deck?,
                                  selectionID: UUID?) throws -> Publisher {
        try Publisher(account, transport: transport, stale: Self.libraryChanged) { [weak self] in
            guard let self else { return false }
            if let selectionID, self.main.sidebar.gallery.selectionID != selectionID { return false }
            return self.isIdle && self.main.deck == original && self.main.session == nil && !self.main.startingPresentation
        }
    }

    func openOwned(_ deck: PublishDirectory.Deck, account: AccountSession, transport: HTTPTransport) async throws {
        try await openServerCopy(account, transport: transport) { publisher in
            try await publisher.download(deck)
        }
    }

    func openPublication(_ item: HomePublication, account: AccountSession, transport: HTTPTransport,
                         support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) async throws {
        guard main.deck == nil, main.isShowingEmptyState, main.sidebar.gallery.selected == item else { return }
        try await openServerCopy(account, transport: transport, selection: item) { publisher in
            try await publisher.download(item, support: support)
        }
    }

    private func openServerCopy(_ account: AccountSession, transport: HTTPTransport, selection: HomePublication? = nil,
                                download: (Publisher) async throws -> Publisher.Download) async throws {
        guard isIdle else { return }
        let original = main.deck
        let generation = account.generation
        let gallery = main.sidebar.gallery
        let selectionID = gallery.selectionID
        let publisher = try libraryPublisher(account, transport, original: original,
                                             selectionID: selection == nil ? nil : selectionID)
        @MainActor func current() -> Bool {
            account.expireIfNeeded()
            guard !Task.isCancelled, case .signedIn = account.state, account.generation == generation,
                  main.session == nil, !main.startingPresentation, main.deck?.id == original?.id else { return false }
            return selection == nil || (gallery.selectionID == selectionID && gallery.selected == selection && main.isShowingEmptyState)
        }
        main.setActivity("발표자료 내려받는 중…")
        defer { main.setActivity(nil) }
        let snapshot = try await download(publisher)
        guard current(), isIdle, await main.saveBeforeLeaving(), current(), isIdle,
              !main.hasUnsavedEdits, !main.notesPane.box.isEditing else { return }
        await open(snapshot.entry, reuseWorkingCopy: true, canDisplay: current)
    }
}
