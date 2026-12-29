import AppKit

/// Audience headings and their children have distinct identities even when a customer
/// and a public topic have the same server id or display name.
enum HomeGroup: Hashable {
    case everyone, customers
    /// The gallery's shortcut groups (HomeShortcuts).
    case favorites, recentShows
    case folder(PublishFolder)

    var id: String {
        switch self {
        case .everyone: return ":public"
        case .customers: return ":customers"
        case .favorites: return ":favorites"
        case .recentShows: return ":recent-shows"
        case .folder(.customer(let name)): return ":customer:" + name
        case .folder(.topic(let id)): return ":topic:" + id
        case .folder(.everyone): return ":unfiled"
        case .folder(.all): return ":all"
        }
    }
}

extension HomeServerList {
    /// Only confirmed topics, unfiled and customers in this account's library are searchable.
    func searchLabel(_ folder: PublishFolder) -> String? {
        guard let topics else { return nil }
        switch phase {
        case .loaded, .offline: break
        default: return nil
        }
        switch folder {
        case .everyone: return "전체 공개 › " + PublishChoice.unfiled
        case .topic(let id): return topics.first { $0.id == id }.map { "전체 공개 › " + $0.name }
        case .customer(let name): return decks.contains { $0.customer == name } ? "고객 전용 › " + name : nil
        case .all: return nil
        }
    }

    func homeRows(search: String, audience: HomeAudience, collapsed: Set<HomeGroup>,
                  scope: PublishFolder? = nil) -> [HomeRow] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        func item(_ deck: PublishDirectory.Deck, level: Int) -> HomeRow {
            let path = (deck.customer.map { $0 + "/" } ?? "") + deck.slug
            return HomeRow(id: path, title: deck.title, detail: "/\(path) · v\(deck.headRev)",
                           badge: deck.unreleased == true ? "비공개" : HomeAudience.label(deck),
                           level: level, deck: deck, epoch: epoch)
        }
        if let scope {
            guard searchLabel(scope) != nil else { return [] }
            return decks.compactMap { deck in
                guard PublishFolder(deck) == scope, audience.includes(deck) else { return nil }
                guard deck.matchesLibrarySearch(query) else { return nil }
                return item(deck, level: 0)
            }
        }
        guard let topics else {
            return rows(search: query, audience: audience).map { item($0, level: 0) }
        }
        // 비공개 gathers the private decks only, so folders without one are left out.
        let privateOnly = audience == .unreleased
        let listed = privateOnly ? decks.filter(audience.includes) : decks
        let grouped = Dictionary(grouping: listed, by: { PublishFolder($0) })
        var visible: [HomeRow] = []
        func append(_ parent: HomeGroup, title: String, children: [PublishFolder]) {
            var rows: [HomeRow] = []
            var count = 0
            for folder in children {
                let label = name(of: folder)
                let match = query.isEmpty || label.localizedCaseInsensitiveContains(query)
                let results = (grouped[folder] ?? []).filter { match || $0.matchesLibrarySearch(query) }
                guard (match && !privateOnly) || !results.isEmpty else { continue }
                count += results.count
                let group = HomeGroup.folder(folder)
                let open = !collapsed.contains(group)
                rows.append(HomeRow.heading(group, label, count: results.count, level: 1, open: open, epoch: epoch))
                if open { rows += results.map { item($0, level: 2) } }
            }
            guard !rows.isEmpty || (query.isEmpty && !privateOnly) else { return }
            let open = !collapsed.contains(parent)
            visible.append(HomeRow.heading(parent, title, count: count, level: 0, open: open, epoch: epoch))
            if open { visible += rows }
        }
        if audience != .customer {
            var folders = [PublishFolder.everyone] + topics.map { .topic($0.id) }
            // A workspace and folder read can straddle a catalog update. Preserve unmatched
            // rows under their real id without offering that id as a move destination.
            let unknown = Set(grouped.keys.filter(\.isPublic)).subtracting(folders)
            folders += unknown.sorted { $0.name < $1.name }
            append(.everyone, title: (privateOnly ? "공개 후 " : "") + HomeAudience.everyone.title, children: folders)
        }
        if audience != .everyone {
            let names = Set(decks.compactMap(\.customer)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            append(.customers, title: (privateOnly ? "공개 후 " : "") + HomeAudience.customer.title,
                   children: names.map(PublishFolder.customer))
        }
        return visible
    }
}

extension HomeRow {
    static func heading(_ group: HomeGroup, _ label: String, count: Int, level: Int, open: Bool, epoch: Int) -> HomeRow {
        HomeRow(id: group.id, title: label, detail: "", badge: "\(count)개",
                level: level, group: group, expanded: open, epoch: epoch)
    }
}
