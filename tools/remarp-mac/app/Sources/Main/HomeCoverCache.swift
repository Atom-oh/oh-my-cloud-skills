import AppKit

/// First-slide covers on disk. The shared cache (`init(base:)`) has one folder per platform base
/// and holds public covers only: `key(_:)` refuses any row with a customer. A signed-in account's
/// store (`HomeAccountStore`) opens a second, private instance that holds that account's customer
/// covers only, never a public row, a draft or a gated (403) result. A row whose catalog gives no
/// `updatedAt` cannot prove which version it shows, so neither cache stores it. The key includes
/// that version and the renderer revision, so a republished deck renders again.
final class HomeCoverCache {
    static let rendererVersion = "home-cover-1"
    let directory: URL
    let maxCount: Int
    let maxBytes: Int
    let maxAge: TimeInterval
    /// A cover without an image (no recognizable first slide, or a password page) is retried after this.
    let negativeAge: TimeInterval
    /// True for an account's private instance: it takes customer rows and refuses public ones.
    let customers: Bool
    /// The folders `prepare()` creates owner-only, outermost first.
    private let protected: [URL]
    var now: () -> Date = Date.init

    static var defaultRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(HomeMetrics.subsystem, isDirectory: true)
    }

    init(base: URL, root: URL = HomeCoverCache.defaultRoot, maxCount: Int = 300, maxBytes: Int = 100 << 20,
         maxAge: TimeInterval = 30 * 86_400, negativeAge: TimeInterval = 3_600) {
        let covers = root.appendingPathComponent("HomeCovers", isDirectory: true)
        directory = covers.appendingPathComponent(sha256Hex(base.absoluteString), isDirectory: true)
        protected = [covers, directory]
        customers = false
        self.maxCount = maxCount
        self.maxBytes = maxBytes
        self.maxAge = maxAge
        self.negativeAge = negativeAge
    }

    /// An account's private customer covers in `directory`; `protected` lists the owner-only folders
    /// from the outermost down to `directory`.
    init(customerCovers directory: URL, protected: [URL], maxCount: Int = 200, maxBytes: Int = 50 << 20,
         maxAge: TimeInterval = 30 * 86_400, negativeAge: TimeInterval = 3_600) {
        self.directory = directory
        self.protected = protected
        customers = true
        self.maxCount = maxCount
        self.maxBytes = maxBytes
        self.maxAge = maxAge
        self.negativeAge = negativeAge
    }

    /// The shared cache's key: public rows of a known version only.
    static func key(_ item: HomePublication) -> String? {
        guard item.target.customer == nil else { return nil }
        return versionKey(item)
    }

    private static func versionKey(_ item: HomePublication) -> String? {
        guard let version = item.updatedAt, !version.isEmpty else { return nil }
        return sha256Hex([item.root.absoluteString, item.viewer.absoluteString, version, rendererVersion].joined(separator: "|"))
    }

    /// The file prefix of one customer's covers, so that customer's entries can go together.
    static func customerPrefix(_ name: String) -> String { String(sha256Hex("customer|" + name).prefix(16)) + "-" }

    /// This instance's key: the shared cache takes public rows, a private one customer rows.
    func key(for item: HomePublication) -> String? {
        guard customers else { return Self.key(item) }
        guard let customer = item.target.customer, let key = Self.versionKey(item) else { return nil }
        return Self.customerPrefix(customer) + key
    }

    private struct Meta: Codable {
        let outcome: String
        let author: String?
        let created: Double
        let updatedAt: String
    }

    private func files(_ key: String) -> (meta: URL, image: URL) {
        (directory.appendingPathComponent(key + ".json"), directory.appendingPathComponent(key + ".png"))
    }

    /// Why the last `cover(for:)` found nothing, for the home log.
    enum Miss: String { case unversioned, absent, damaged, expired, retry }
    private(set) var lastMiss: Miss?

    /// The stored cover of this exact version, if any. `negatives: false` skips an image-less
    /// result so an explicit retry renders again.
    func cover(for item: HomePublication, negatives: Bool = true) -> HomeCover? {
        lastMiss = nil
        guard let key = key(for: item) else { lastMiss = .unversioned; return nil }
        let (metaURL, imageURL) = files(key)
        guard let data = try? Data(contentsOf: metaURL) else { lastMiss = .absent; return nil }
        let date = now()
        guard let meta = try? JSONDecoder().decode(Meta.self, from: data), meta.updatedAt == item.updatedAt else {
            lastMiss = .damaged
            remove(key)
            return nil
        }
        guard CachePrune.modified(metaURL) >= date.addingTimeInterval(-maxAge) else {
            lastMiss = .expired
            remove(key)
            return nil
        }
        switch meta.outcome {
        case "image":
            guard let png = try? Data(contentsOf: imageURL), let image = NSImage(data: png), image.isValid else {
                lastMiss = .damaged
                remove(key)
                return nil
            }
            CachePrune.touch(metaURL, now: date)
            return HomeCover(image: image, author: meta.author)
        case "none", "gated":
            guard Date(timeIntervalSince1970: meta.created) >= date.addingTimeInterval(-negativeAge) else {
                lastMiss = .expired
                remove(key)
                return nil
            }
            guard negatives else { lastMiss = .retry; return nil }
            return HomeCover(image: nil, author: nil, gated: meta.outcome == "gated")
        default:
            lastMiss = .damaged
            remove(key)
            return nil
        }
    }

    /// True when `cover(for:)` would answer, without decoding the image or marking it used.
    func contains(_ item: HomePublication) -> Bool {
        guard let key = key(for: item) else { return false }
        let (metaURL, imageURL) = files(key)
        let date = now()
        guard let data = try? Data(contentsOf: metaURL), let meta = try? JSONDecoder().decode(Meta.self, from: data),
              meta.updatedAt == item.updatedAt, CachePrune.modified(metaURL) >= date.addingTimeInterval(-maxAge) else { return false }
        if meta.outcome == "image" { return FileManager.default.fileExists(atPath: imageURL.path) }
        return Date(timeIntervalSince1970: meta.created) >= date.addingTimeInterval(-negativeAge)
    }

    /// Room for another cover without pruning a stored one: below the count cap and nine tenths of
    /// the byte cap.
    var hasRoom: Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let bytes = names.reduce(0) { $0 + CachePrune.size(of: directory.appendingPathComponent($1)) }
        return names.filter { $0.hasSuffix(".json") }.count < maxCount && bytes < maxBytes / 10 * 9
    }

    /// Keep a finished capture. A transient failure (`retryable`) is never stored.
    @discardableResult
    func store(_ cover: HomeCover, for item: HomePublication) -> Bool {
        // A private (customer) cache never keeps a denial: a 403 removes the entry instead.
        if customers && cover.gated {
            remove(item)
            return false
        }
        guard !cover.retryable, let key = key(for: item), let version = item.updatedAt, prepare() else { return false }
        let (metaURL, imageURL) = files(key)
        var outcome = cover.gated ? "gated" : "none"
        if !cover.gated, let image = cover.image {
            guard let png = Self.png(image), writeOwnerOnly(png, to: imageURL) else { return false }
            outcome = "image"
        } else {
            try? FileManager.default.removeItem(at: imageURL)
        }
        let meta = Meta(outcome: outcome, author: cover.author, created: now().timeIntervalSince1970, updatedAt: version)
        guard let data = try? JSONEncoder().encode(meta), writeOwnerOnly(data, to: metaURL) else {
            remove(key)
            return false
        }
        CachePrune.touch(metaURL, now: now())
        prune()
        return true
    }

    func remove(_ item: HomePublication) {
        if let key = key(for: item) { remove(key) }
    }

    /// Every stored cover whose file name starts with `prefix` (one customer's covers).
    func removeAll(prefix: String) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// Every stored cover of this instance.
    func removeAll() { try? FileManager.default.removeItem(at: directory) }

    private func remove(_ key: String) {
        let (metaURL, imageURL) = files(key)
        try? FileManager.default.removeItem(at: metaURL)
        try? FileManager.default.removeItem(at: imageURL)
    }

    /// Stored covers, with or without an image.
    var count: Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.count
    }

    /// Drop covers unused for `maxAge`, then the least recently used beyond the caps. An image
    /// whose description is missing is an interrupted write and goes first.
    func prune() {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: directory.path) else { return }
        var groups: [String: [URL]] = [:]
        for name in names {
            let url = directory.appendingPathComponent(name)
            guard ["json", "png"].contains(url.pathExtension) else {
                try? manager.removeItem(at: url)
                continue
            }
            groups[url.deletingPathExtension().lastPathComponent, default: []].append(url)
        }
        let entries = groups.map { key, urls -> CacheEntry in
            let meta = files(key).meta
            let used = urls.contains(meta) ? CachePrune.modified(meta) : .distantPast
            return CacheEntry(urls: urls, bytes: urls.reduce(0) { $0 + CachePrune.size(of: $1) }, used: used)
        }
        CachePrune.delete(CachePrune.expired(entries, now: now(), maxAge: maxAge, maxCount: maxCount, maxBytes: maxBytes))
    }

    /// Owner-only folders: public content still belongs to this user's cache, and a private
    /// instance's folders hold one account's customer covers.
    private func prepare() -> Bool { prepareOwnerOnly(protected) }

    static func png(_ image: NSImage) -> Data? {
        if let bitmap = image.representations.compactMap({ $0 as? NSBitmapImageRep }).first,
           let data = bitmap.representation(using: .png, properties: [:]) {
            return data
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}

/// Create `folders` (outermost first) and make each one owner-only (0700).
func prepareOwnerOnly(_ folders: [URL]) -> Bool {
    let manager = FileManager.default
    do {
        for folder in folders {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }
        return true
    } catch {
        return false
    }
}

/// Write `data` atomically and make the file owner-only (0600); a failure leaves no file.
func writeOwnerOnly(_ data: Data, to url: URL) -> Bool {
    do {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return true
    } catch {
        try? FileManager.default.removeItem(at: url)
        return false
    }
}

/// The last public `catalog.json` of one platform base, with its validator. The home shows it at
/// once and asks the server whether it changed. Only the anonymous public catalog is kept here.
final class HomeCatalogSnapshot {
    let file: URL
    let base: URL
    static let maxBytes = 4 << 20

    init(base: URL, root: URL = HomeCoverCache.defaultRoot) {
        self.base = base
        file = root.appendingPathComponent("HomeCatalog", isDirectory: true)
            .appendingPathComponent(sha256Hex(base.absoluteString) + ".json")
    }

    struct Stored: Codable {
        let body: Data
        let etag: String?
        let lastModified: String?
        let saved: Double
    }

    /// The stored catalog and its rows, only if it still decodes for this base.
    func load() -> (stored: Stored, publications: [HomePublication])? {
        guard let data = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode(Stored.self, from: data),
              let rows = try? HomePublication.decode(stored.body, customer: nil, base: base) else { return nil }
        return (stored, rows)
    }

    func publications() -> [HomePublication]? { load()?.publications }

    func save(_ body: Data, response: HTTPURLResponse) {
        guard body.count <= Self.maxBytes else { remove(); return }
        let stored = Stored(body: body, etag: response.value(forHTTPHeaderField: "ETag"),
                            lastModified: response.value(forHTTPHeaderField: "Last-Modified"),
                            saved: Date().timeIntervalSince1970)
        let folder = file.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        } catch {
            return
        }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        _ = writeOwnerOnly(data, to: file)
    }

    func remove() { try? FileManager.default.removeItem(at: file) }
}
