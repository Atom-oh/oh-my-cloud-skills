import Foundation

/// The gallery's two shortcut groups: publications the user starred and the ones presented last.
/// Only hashes of catalog addresses are stored. A shortcut shows a row only while the current
/// catalog lists it, so it never restores a publication, a cover or access to either.
struct HomeShortcuts: Equatable {
    static let recentLimit = 5
    private(set) var favorites: [String] = []
    private(set) var recent: [String] = []

    static func id(_ item: HomePublication) -> String {
        sha256Hex(item.identity.root.absoluteString + "\n" + item.identity.viewer.absoluteString)
    }

    mutating func toggleFavorite(_ id: String) {
        if let index = favorites.firstIndex(of: id) { favorites.remove(at: index) }
        else { favorites.append(id) }
    }

    /// Newest first, without repeats.
    mutating func presented(_ id: String) {
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        recent = Array(recent.prefix(Self.recentLimit))
    }

    /// The catalog rows of both groups, favorites in the order they were starred. A favorite is not
    /// repeated under the recent ones.
    func rows(in catalog: [HomePublication]) -> (favorites: [HomePublication], recent: [HomePublication]) {
        let byID = Dictionary(catalog.map { (Self.id($0), $0) }, uniquingKeysWith: { first, _ in first })
        return (favorites.compactMap { byID[$0] },
                recent.filter { !favorites.contains($0) }.compactMap { byID[$0] })
    }

    /// `scope` separates platforms and accounts.
    static func load(_ defaults: UserDefaults, scope: String) -> HomeShortcuts {
        HomeShortcuts(favorites: defaults.stringArray(forKey: "galleryFavorites." + scope) ?? [],
                      recent: defaults.stringArray(forKey: "galleryPresented." + scope) ?? [])
    }

    func save(_ defaults: UserDefaults, scope: String) {
        defaults.set(favorites, forKey: "galleryFavorites." + scope)
        defaults.set(recent, forKey: "galleryPresented." + scope)
    }
}
