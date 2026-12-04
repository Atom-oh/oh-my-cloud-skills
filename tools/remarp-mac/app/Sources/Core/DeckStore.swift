import Foundation

enum DeckStoreError: LocalizedError, Equatable {
    case conflict
    var errorDescription: String? { "작업본이 변경되었습니다. 다시 열어 확인하세요." }
}

/// Where working copies live. The cloud sharing work adds publish and share on top of this.
protocol DeckStore {
    func recent() async throws -> [RecentItem]
    func importDeck(at url: URL) async throws -> Deck
    func open(id: String) async throws -> Deck
    /// Rebuild the working copy from the file it was imported from, keeping its id.
    func reload(id: String) async throws -> Deck
    func save(_ deck: Deck, index: Int, body: String, notes: String, size: String, allSlides: Bool) async throws -> Deck
    func delete(id: String) async throws
    func address(for deck: Deck) async throws -> URL
}

final class LocalDeckStore: DeckStore {
    func recent() async throws -> [RecentItem] {
        let items = try await CoreBridge.call("recent", [:]) as? [[String: Any]] ?? []
        return items.compactMap {
            guard let id = $0["id"] as? String else { return nil }
            return RecentItem(id: id, title: $0["title"] as? String ?? id,
                              touched: Date(timeIntervalSince1970: $0["touched"] as? Double ?? 0))
        }
    }

    func importDeck(at url: URL) async throws -> Deck {
        try Deck(await CoreBridge.call("import", ["path": url.path]))
    }

    func open(id: String) async throws -> Deck {
        try Deck(await CoreBridge.call("open", ["id": id]))
    }

    func reload(id: String) async throws -> Deck {
        try Deck(await CoreBridge.call("reload", ["id": id]))
    }

    func save(_ deck: Deck, index: Int, body: String, notes: String, size: String, allSlides: Bool) async throws -> Deck {
        do {
            return try Deck(await CoreBridge.call("save", ["id": deck.id, "generation": deck.generation, "index": index,
                                                           "body": body, "notes": notes, "size": size, "all": allSlides]))
        } catch CoreError.failed(let message) where message == DeckStoreError.conflict.errorDescription {
            throw DeckStoreError.conflict
        }
    }

    func delete(id: String) async throws {
        _ = try await CoreBridge.call("delete", ["id": id])
    }

    func address(for deck: Deck) async throws -> URL {
        if let remote = deck.remote { return remote }
        guard let text = try await CoreBridge.call("address", ["entry": deck.entry.path]) as? String,
              let url = URL(string: text) else { throw CoreError.failed("로컬 재생 서버를 시작하지 못했습니다.") }
        return url
    }
}
