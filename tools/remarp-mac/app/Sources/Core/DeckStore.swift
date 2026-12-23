import Foundation

enum DeckStoreError: LocalizedError, Equatable {
    case conflict
    /// The original HTML changed on disk since it was imported or last written.
    case originChanged
    var errorDescription: String? {
        switch self {
        case .conflict: return "작업본이 변경되었습니다. 다시 열어 확인하세요."
        case .originChanged: return "원본 HTML이 가져온 뒤 다른 곳에서 바뀌었습니다."
        }
    }
}

/// What writing a page deck back to its HTML file did.
struct OriginWrite {
    /// False when the file already held the page, so nothing was written.
    var written: Bool
    /// The copy of the file as it was before the write, inside the working copy.
    var backup: String?
    /// Attributes whose value the system rewrote on the replacement after they were copied (a
    /// security agent's file id, for example); the owner's attributes and the ACL were kept.
    var systemAttributes: [String] = []
    /// Set when the file was replaced but its metadata could not be confirmed afterwards.
    var warning: String?
    var deck: Deck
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
                              touched: Date(timeIntervalSince1970: $0["touched"] as? Double ?? 0),
                              sourceTitle: $0["source_title"] as? String ?? "", origin: $0["origin"] as? String ?? "",
                              author: $0["author"] as? String)
        }
    }

    func importDeck(at url: URL) async throws -> Deck {
        try await settle(await CoreBridge.call("import", ["path": url.path]))
    }

    func open(id: String) async throws -> Deck {
        try Deck(await CoreBridge.call("open", ["id": id]))
    }

    func reload(id: String) async throws -> Deck {
        try await settle(await CoreBridge.call("reload", ["id": id]))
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

/// A page Remarp did not build comes back staged, not yet current: find its slides in that
/// copy (the one the audience will see), then commit it, or discard it and refuse.
private func settle(_ value: Any) async throws -> Deck {
    guard let probe = (value as? [String: Any])?["probe"] as? [String: Any],
          let id = probe["id"] as? String, let generation = probe["generation"] as? String,
          let entry = probe["entry"] as? String else { return try Deck(value) }
    let staged = ["id": id, "generation": generation]
    var slides: ForeignFound?
    if let text = try? await CoreBridge.call("address", ["entry": entry]) as? String, let address = URL(string: text) {
        slides = await ForeignSlides.find(at: address)
    }
    guard let found = slides else {
        _ = try? await CoreBridge.call("discard_probe", staged)
        throw CoreError.failed(ForeignSlides.refusal)
    }
    var commit: [String: Any] = staged
    commit["slides"] = found.slides.map { ["title": $0.title, "notes": $0.notes] }
    if let texts = found.texts { commit["texts"] = texts }
    do {
        return try Deck(await CoreBridge.call("commit_probe", commit))
    } catch {
        _ = try? await CoreBridge.call("discard_probe", staged)
        throw error
    }
}

/// Page decks (a built Remarp HTML edited in place) go straight to the core; every store keeps
/// working copies in the same library.
extension DeckStore {
    /// Replace text nodes of slide `index`: each edit names a node, its new text and the text it
    /// had when the edit started (`was`).
    func savePage(_ deck: Deck, index: Int, texts: [[String: Any]]) async throws -> Deck {
        do {
            return try Deck(await CoreBridge.call("save", ["id": deck.id, "generation": deck.generation, "index": index, "texts": texts]))
        } catch CoreError.failed(let message) where message == DeckStoreError.conflict.errorDescription {
            throw DeckStoreError.conflict
        }
    }

    /// Hide slide `index` from the presentation or show it again, in the working copy's own source.
    func setHidden(_ deck: Deck, index: Int, hidden: Bool) async throws -> Deck {
        do {
            return try Deck(await CoreBridge.call("set_hidden", ["id": deck.id, "generation": deck.generation,
                                                                 "index": index, "hidden": hidden]))
        } catch CoreError.failed(let message) where message == DeckStoreError.conflict.errorDescription {
            throw DeckStoreError.conflict
        }
    }

    /// Commit a page fetched from a web address (the core's `import_url` reply, see
    /// URLImport.fetch) the way a local HTML import is committed: probe its slides, then commit.
    func importFetched(_ staged: Any) async throws -> Deck {
        try await settle(staged)
    }

    /// Write the page back to the file it came from; `force` replaces a file changed elsewhere.
    func writeOrigin(_ deck: Deck, force: Bool) async throws -> OriginWrite {
        let value: Any
        do {
            value = try await CoreBridge.call("write_origin", ["id": deck.id, "generation": deck.generation, "force": force])
        } catch CoreError.failed(let message) where message == DeckStoreError.originChanged.errorDescription {
            throw DeckStoreError.originChanged
        } catch CoreError.failed(let message) where message == DeckStoreError.conflict.errorDescription {
            throw DeckStoreError.conflict
        }
        guard let reply = value as? [String: Any], let deck = reply["deck"] else { throw CoreError.failed("코어 응답을 읽지 못했습니다.") }
        return OriginWrite(written: reply["written"] as? Bool == true, backup: reply["backup"] as? String,
                           systemAttributes: reply["system_attributes"] as? [String] ?? [],
                           warning: reply["warning"] as? String, deck: try Deck(deck))
    }

    /// Give the working copy `id` its own name. Only the copy's name changes (core
    /// `Library::rename`, under the copy's lock): its generation, edits, published state and the
    /// original file stay as they are. Never called for an address (`url:`).
    func rename(id: String, to name: String) async throws -> Deck {
        guard !id.hasPrefix("url:") else { throw CoreError.failed("웹 주소로 연 자료는 이름을 바꿀 수 없습니다.") }
        return try Deck(await CoreBridge.call("rename", ["id": id, "name": WorkingCopyName.normalized(name)]))
    }

    /// Save the page under another name; the original HTML is not touched.
    func writeCopy(_ deck: Deck, to url: URL) async throws {
        _ = try await CoreBridge.call("write_copy", ["id": deck.id, "generation": deck.generation, "path": url.path])
    }
}
