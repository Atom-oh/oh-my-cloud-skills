import AppKit
import os

/// The signed-in account's private home lists on disk, one folder per platform base and Cognito
/// `sub`, apart from the shared public cache: the 내 초안 list, the account's own published decks with
/// their topic folders, customer catalogs and customer covers.
/// It holds lists and first-slide covers (with the deck's author name) only: no draft or deck body,
/// token, password or customer password. `HomeServerList` opens an account's store only once the
/// session reports that account signed in (a restore has refreshed its tokens), and removes every
/// other account's folder then. Losing the session (`sessionChanged`) removes every account of the
/// base. Folders are 0700 and files 0600.
final class HomeAccountCache {
    let base: URL
    /// The folder of this base's accounts.
    let directory: URL
    private let protected: [URL]

    init(base: URL, root: URL = HomeCoverCache.defaultRoot) {
        self.base = base
        let accounts = root.appendingPathComponent("HomeAccounts", isDirectory: true)
        directory = accounts.appendingPathComponent(sha256Hex(base.absoluteString), isDirectory: true)
        protected = [accounts, directory]
    }

    /// The folder name of one account: its `sub` never appears in a path.
    func folder(for sub: String) -> URL {
        directory.appendingPathComponent(sha256Hex(base.absoluteString + "\n" + sub), isDirectory: true)
    }

    /// Open the store of `sub`, the account the session just confirmed, with its current groups.
    /// Every other account's folder under this base goes. A store kept under other groups loses its
    /// customer entries, so a grant change made while the app was closed applies too.
    func open(_ sub: String, grants: Set<String>) -> HomeAccountStore {
        let mine = folder(for: sub)
        var others = 0
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where name != mine.lastPathComponent {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            others += 1
        }
        if others > 0 { HomeMetrics.log.info("account.cache wipe scope=other-accounts count=\(others)") }
        let store = HomeAccountStore(folder: mine, base: base, protected: protected + [mine])
        store.adopt(grants: grants)
        return store
    }

    /// Follow every state the session reports, repeated ones included. Signed out with no session
    /// left to restore (a sign-out, expiry or rejection, even after a launch that never reached the
    /// server) means nobody owns the stored lists. A cancelled sign-in or a transient restore
    /// failure still holds the stored session, so its lists stay.
    func sessionChanged(_ state: AccountSession.State, hasStoredSession: Bool) {
        if case .signedOut = state, !hasStoredSession { removeAll() }
    }

    /// Every account of this base.
    func removeAll() {
        let count = accountCount
        try? FileManager.default.removeItem(at: directory)
        if count > 0 { HomeMetrics.log.info("account.cache wipe scope=all count=\(count)") }
    }

    /// Account folders stored under this base.
    var accountCount: Int { ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).count }
}

/// One account's private lists. Every read checks its own lifetime and shape; anything that does
/// not decode is removed rather than shown.
final class HomeAccountStore {
    let folder: URL
    let base: URL
    let covers: HomeCoverCache
    private let protected: [URL]
    private let customersFolder: URL
    static let maxListBytes = 4 << 20
    static let maxCustomers = 200
    /// A list unused this long is not shown again; the next sign-in reads it from the server.
    let maxAge: TimeInterval = 30 * 86_400
    var now: () -> Date = Date.init

    init(folder: URL, base: URL, protected: [URL]) {
        self.folder = folder
        self.base = base
        self.protected = protected
        customersFolder = folder.appendingPathComponent("customers", isDirectory: true)
        let coverFolder = folder.appendingPathComponent("covers", isDirectory: true)
        covers = HomeCoverCache(customerCovers: coverFolder, protected: protected + [coverFolder])
    }

    private var grantsFile: URL { folder.appendingPathComponent("grants.json") }
    private var draftsFile: URL { folder.appendingPathComponent("drafts.json") }
    private var libraryFile: URL { folder.appendingPathComponent("library.json") }
    private func customerFile(_ name: String) -> URL { customersFolder.appendingPathComponent(sha256Hex(name) + ".json") }

    private struct Grants: Codable { let digest: String }
    private struct Drafts: Codable { let saved: Double; let drafts: [PublishDirectory.Draft] }
    private struct Library: Codable {
        struct Topic: Codable { let id: String; let name: String }
        let saved: Double
        let decks: [PublishDirectory.Deck]
        let folders: [Topic]?
    }
    private struct Catalog: Codable { let name: String; let saved: Double; let rows: Data }

    static func digest(_ grants: Set<String>) -> String { sha256Hex(grants.sorted().joined(separator: "\n")) }

    /// Record the account's groups. Customer entries kept under other groups go first, and so does
    /// the published deck list, which names customers.
    func adopt(grants: Set<String>) {
        let digest = Self.digest(grants)
        if let data = try? Data(contentsOf: grantsFile), let stored = try? JSONDecoder().decode(Grants.self, from: data),
           stored.digest == digest { return }
        removeCustomers(reason: "grants")
        removeLibrary()
        guard prepareOwnerOnly(protected), let data = try? JSONEncoder().encode(Grants(digest: digest)) else { return }
        _ = writeOwnerOnly(data, to: grantsFile)
    }

    // MARK: 내 초안

    /// The last 내 초안 list the server gave this account, if it is still within its lifetime.
    func drafts() -> [PublishDirectory.Draft]? {
        guard let data = try? Data(contentsOf: draftsFile) else { return nil }
        guard let stored = try? JSONDecoder().decode(Drafts.self, from: data),
              Date(timeIntervalSince1970: stored.saved) >= now().addingTimeInterval(-maxAge) else {
            removeDrafts()
            return nil
        }
        return stored.drafts
    }

    /// Keep the list exactly as the server gave it: slug, title, date and revision of each draft.
    func saveDrafts(_ drafts: [PublishDirectory.Draft]) {
        guard prepareOwnerOnly(protected), let data = try? JSONEncoder().encode(Drafts(saved: now().timeIntervalSince1970, drafts: drafts)),
              data.count <= Self.maxListBytes else { removeDrafts(); return }
        _ = writeOwnerOnly(data, to: draftsFile)
    }

    func removeDrafts() { try? FileManager.default.removeItem(at: draftsFile) }

    // MARK: 내 게시본

    /// The last list of the account's own published decks, and its topic folders if they were read.
    func library() -> (decks: [PublishDirectory.Deck], folders: [PublishDirectory.Folder]?)? {
        guard let data = try? Data(contentsOf: libraryFile) else { return nil }
        guard let stored = try? JSONDecoder().decode(Library.self, from: data),
              Date(timeIntervalSince1970: stored.saved) >= now().addingTimeInterval(-maxAge) else {
            removeLibrary()
            return nil
        }
        let decks = stored.decks.filter { (try? PublishTarget(slug: $0.slug, customer: $0.customer)) != nil }
        // Folders that no longer parse are left out; the list then shows ungrouped until they load.
        let folders = stored.folders?.compactMap { try? PublishDirectory.Folder.parse(["id": $0.id, "name": $0.name]) }
        return (decks, folders?.count == stored.folders?.count ? folders : nil)
    }

    func saveLibrary(_ decks: [PublishDirectory.Deck], folders: [PublishDirectory.Folder]?) {
        let list = Library(saved: now().timeIntervalSince1970, decks: decks, folders: folders?.map { .init(id: $0.id, name: $0.name) })
        guard prepareOwnerOnly(protected), let data = try? JSONEncoder().encode(list),
              data.count <= Self.maxListBytes else { removeLibrary(); return }
        _ = writeOwnerOnly(data, to: libraryFile)
    }

    func removeLibrary() { try? FileManager.default.removeItem(at: libraryFile) }

    // MARK: Customer catalogs

    /// Follow what one catalog load learned: a loaded catalog replaces the stored one, a refusal
    /// removes that customer (or every customer), and the finished directory drops the unlisted.
    /// A transient failure reports nothing, so the stored list stays.
    func apply(_ event: Publisher.CustomerCatalogEvent) {
        switch event {
        case .directory(let names): retainCustomers(names)
        case .denied: removeCustomers()
        case .loaded(let name, let body): saveCustomer(name, body: body)
        case .refused(let name): removeCustomer(name)
        }
    }

    /// The row fields a stored customer catalog keeps; `HomePublication.decode` reads nothing else.
    static let catalogFields: Set<String> = ["slug", "title", "entry", "updatedAt", "headRev", "revision", "takenDown", "customer"]

    /// Keep one customer's catalog: only the listed fields of each row, read back through the same
    /// validation as a server reply.
    func saveCustomer(_ name: String, body: Data) {
        guard let rows = try? JSONSerialization.jsonObject(with: body) as? [[String: Any]] else { removeCustomer(name); return }
        writeCustomer(name, rows: rows.map { $0.filter { Self.catalogFields.contains($0.key) } }, saved: now().timeIntervalSince1970)
        pruneCustomers()
    }

    /// The server accepted a new title for one customer deck, or its deletion (`title` nil): the
    /// stored row follows. The catalog keeps the age of the server reply it came from.
    func updateRow(_ slug: String, customer name: String, title: String?) {
        guard let data = try? Data(contentsOf: customerFile(name)) else { return }
        guard let stored = try? JSONDecoder().decode(Catalog.self, from: data),
              var rows = try? JSONSerialization.jsonObject(with: stored.rows) as? [[String: Any]] else { removeCustomer(name); return }
        if let title {
            for index in rows.indices where rows[index]["slug"] as? String == slug { rows[index]["title"] = title }
        } else {
            rows.removeAll { $0["slug"] as? String == slug }
        }
        writeCustomer(name, rows: rows, saved: stored.saved)
    }

    /// Replace one customer's file. A catalog that cannot be kept leaves nothing older behind.
    private func writeCustomer(_ name: String, rows: [[String: Any]], saved: Double) {
        guard let list = try? JSONSerialization.data(withJSONObject: rows, options: .sortedKeys),
              let data = try? JSONEncoder().encode(Catalog(name: name, saved: saved, rows: list)), data.count <= Self.maxListBytes,
              prepareOwnerOnly(protected + [customersFolder]), writeOwnerOnly(data, to: customerFile(name)) else {
            removeCustomer(name)
            return
        }
    }

    /// The catalog in `file`: nil when it does not decode, expired, or belongs to another name.
    private func readCustomer(_ file: URL) -> (name: String, rows: [HomePublication])? {
        guard let data = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode(Catalog.self, from: data),
              customerFile(stored.name).lastPathComponent == file.lastPathComponent,
              Date(timeIntervalSince1970: stored.saved) >= now().addingTimeInterval(-maxAge),
              let rows = try? HomePublication.decode(stored.rows, customer: stored.name, base: base) else { return nil }
        return (stored.name, rows)
    }

    /// One customer's stored rows: nil when none are stored (or they expired); empty when the
    /// customer's last catalog was empty.
    func customerRows(_ name: String) -> [HomePublication]? {
        let file = customerFile(name)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        guard let stored = readCustomer(file) else { removeCustomer(name); return nil }
        return stored.rows
    }

    /// Every stored customer catalog, by customer name.
    func customerCatalogs() -> [(name: String, rows: [HomePublication])] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: customersFolder.path)) ?? []
        var result: [(name: String, rows: [HomePublication])] = []
        for file in files {
            let url = customersFolder.appendingPathComponent(file)
            if let stored = readCustomer(url) { result.append(stored) } else { try? FileManager.default.removeItem(at: url) }
        }
        return result.sorted { $0.name < $1.name }
    }

    /// The customer directory now lists exactly `names`: everyone else's entries go.
    func retainCustomers(_ names: [String]) {
        let keep = Set(names.map { customerFile($0).lastPathComponent })
        let files = (try? FileManager.default.contentsOfDirectory(atPath: customersFolder.path)) ?? []
        var dropped = 0
        for file in files where !keep.contains(file) {
            let url = customersFolder.appendingPathComponent(file)
            if let data = try? Data(contentsOf: url), let stored = try? JSONDecoder().decode(Catalog.self, from: data) {
                covers.removeAll(prefix: HomeCoverCache.customerPrefix(stored.name))
            }
            try? FileManager.default.removeItem(at: url)
            dropped += 1
        }
        if dropped > 0 { HomeMetrics.log.info("account.cache wipe scope=customer reason=unlisted count=\(dropped)") }
    }

    /// Keep a customer cover only while this store still lists that version of the row, so a render
    /// that finishes after the customer was refused or unlisted cannot bring its cover back.
    @discardableResult
    func storeCover(_ cover: HomeCover, for item: HomePublication) -> Bool {
        guard let name = item.target.customer,
              customerRows(name)?.contains(where: { $0.identity == item.identity && $0.updatedAt == item.updatedAt }) == true else { return false }
        return covers.store(cover, for: item)
    }

    /// The server refused this customer's list (403 or 404): its catalog and covers go.
    func removeCustomer(_ name: String) {
        try? FileManager.default.removeItem(at: customerFile(name))
        covers.removeAll(prefix: HomeCoverCache.customerPrefix(name))
    }

    /// Every customer catalog and cover: a grant change, or the customer directory was refused.
    func removeCustomers(reason: String = "denied") {
        let count = ((try? FileManager.default.contentsOfDirectory(atPath: customersFolder.path)) ?? []).count
        try? FileManager.default.removeItem(at: customersFolder)
        covers.removeAll()
        if count > 0 { HomeMetrics.log.info("account.cache wipe scope=customers reason=\(reason, privacy: .public) count=\(count)") }
    }

    /// The least recently written catalogs beyond the customer cap go, with their covers.
    private func pruneCustomers() {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: customersFolder.path)) ?? []
        guard files.count > Self.maxCustomers else { return }
        let entries = files.map { name -> CacheEntry in
            let url = customersFolder.appendingPathComponent(name)
            return CacheEntry(urls: [url], bytes: CachePrune.size(of: url), used: CachePrune.modified(url))
        }
        for entry in CachePrune.expired(entries, now: now(), maxAge: maxAge, maxCount: Self.maxCustomers, maxBytes: .max) {
            for url in entry.urls {
                if let data = try? Data(contentsOf: url), let stored = try? JSONDecoder().decode(Catalog.self, from: data) {
                    covers.removeAll(prefix: HomeCoverCache.customerPrefix(stored.name))
                }
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
