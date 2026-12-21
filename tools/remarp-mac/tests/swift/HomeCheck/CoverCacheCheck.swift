// The home's disk caches across a relaunch, run as two processes by scripts/check.sh:
//   home-check --covers cold <cache dir> [evidence dir]   renders, stores and checks the rules
//   home-check --covers warm <cache dir> [evidence dir]   a new process: snapshot rows and disk covers
// Network and rendering are synthetic (fixed delays), so the timings it prints are fixture
// timings that compare the two launches, not field measurements.
import AppKit

/// The public catalog with a strong ETag of its body, answering after a fixed delay.
final class CatalogFixture: HTTPTransport {
    private let lock = NSLock()
    private var current: Data
    private var validators: [String?] = []
    let delay: UInt64 = 300_000_000

    init(_ body: Data) { current = body }

    var body: Data {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }
    var etag: String { "\"" + String(sha256Hex(body).prefix(16)) + "\"" }
    var sent: [String?] { lock.lock(); defer { lock.unlock() }; return validators }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let validator = request.value(forHTTPHeaderField: "If-None-Match")
        lock.lock()
        validators.append(validator)
        lock.unlock()
        try await Task.sleep(nanoseconds: delay)
        let tag = etag
        let status = validator == tag ? 304 : 200
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["ETag": tag, "Last-Modified": "Mon, 21 Dec 2026 09:34:52 GMT"])!
        return (status == 304 ? Data() : body, response)
    }
}

func fixtureImage(_ hue: CGFloat) -> NSImage {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 36, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor(calibratedHue: hue, saturation: 0.6, brightness: 0.6, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: 64, height: 36).fill()
    NSGraphicsContext.restoreGraphicsState()
    let image = NSImage(size: NSSize(width: 64, height: 36))
    image.addRepresentation(rep)
    return image
}

@MainActor func pump(_ seconds: TimeInterval = 15, until done: () -> Bool) {
    let deadline = Date().addingTimeInterval(seconds)
    while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
}

func metricLine(_ name: String, _ metrics: HomeLoadMetrics) -> String {
    func ms(_ value: Int?) -> String { value.map { "\($0) ms" } ?? "-" }
    let covers = metrics.covers
    return "     home metric \(name): firstRows=\(ms(metrics.firstRows)) (\(metrics.firstRowsSource ?? "-")) " +
        "visibleDone=\(ms(metrics.visibleDone)) visible=\(metrics.visibleCount) " +
        "disk=\(covers[.disk] ?? 0) render=\(covers[.render] ?? 0) memory=\(covers[.memory] ?? 0) complete=\(ms(metrics.complete))"
}

private let fixtureBase = URL(string: "https://fixture.example.test/")!
private let fixtureCatalog = Data("""
[{"slug":"intro","title":"소개","entry":"index.html","updatedAt":"2026-12-01T00:00:00Z"},
 {"slug":"ocean","title":"바다","entry":"index.html","updatedAt":"2026-12-02T00:00:00Z"},
 {"slug":"forest","title":"숲","entry":"index.html","updatedAt":"2026-12-03T00:00:00Z"},
 {"slug":"plan","title":"계획","entry":"index.html","updatedAt":"2026-12-04T00:00:00Z"},
 {"slug":"docs","title":"문서","entry":"index.html","updatedAt":"2026-12-05T00:00:00Z"},
 {"slug":"legacy","title":"이전 카탈로그","entry":"index.html"}]
""".utf8)

@MainActor func checkCoverCache(phase: String, directory: URL, evidence: URL?) {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let warm = phase == "warm"
    let server = CatalogFixture(fixtureCatalog)
    let customers = try! HomePublication.decode(Data(#"""
        [{"slug":"brief","title":"고객 브리핑","entry":"index.html","updatedAt":"2026-12-06T00:00:00Z"},
         {"slug":"review","title":"고객 리뷰","entry":"index.html","updatedAt":"2026-12-07T00:00:00Z"}]
        """#.utf8), customer: "acme", base: fixtureBase)
    let frame = NSRect(x: 0, y: 0, width: 900, height: 1100)
    let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let gallery = HomeGallery(frame: frame)
    window.contentView = gallery
    gallery.layoutSubtreeIfNeeded()
    let list = HomeServerList()
    gallery.serverList = list
    let suite = "dev.remarp.check.covers." + UUID().uuidString
    gallery.disclosureDefaults = UserDefaults(suiteName: suite)!
    defer { gallery.disclosureDefaults.removePersistentDomain(forName: suite) }
    let cache = HomeCoverCache(base: fixtureBase, root: directory)
    gallery.coverCache = cache
    gallery.catalogSnapshot = HomeCatalogSnapshot(base: fixtureBase, root: directory)
    var renders: [String: Int] = [:]
    var showCustomers = true
    gallery.render = { item in
        let name = (item.target.customer.map { $0 + "/" } ?? "") + item.target.slug
        renders[name, default: 0] += 1
        try await Task.sleep(nanoseconds: 250_000_000)
        if item.target.slug == "docs" { return HomeCover(image: nil, author: nil) }
        return HomeCover(image: fixtureImage(CGFloat(name.count % 7) / 7), author: item.title)
    }
    gallery.fetch = { append, names in
        append(try await Publisher.publicCatalog(base: fixtureBase, transport: server, snapshot: gallery.catalogSnapshot))
        if showCustomers {
            append(customers)
            names(["acme"])
        }
        return true
    }
    @MainActor func signIn(_ sub: String) {
        gallery.reset()
        list.accountChanged(.signedIn(IdClaims(sub: sub, name: "Fixture", email: "", groups: [],
                                              exp: Date().addingTimeInterval(3600))))
    }
    // Covers already in memory can finish before a later batch arrives, so a caller may name
    // the cover it waits for as well.
    @MainActor func load(until ready: () -> Bool = { true }) {
        gallery.reload()
        pump { gallery.loadMetrics.visibleDone != nil && gallery.loadMetrics.complete != nil && ready() }
    }
    @MainActor func record(_ name: String) {
        let line = metricLine(name, gallery.loadMetrics)
        print(line)
        if let evidence {
            try? FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
            if let data = try? JSONSerialization.data(withJSONObject: gallery.loadMetrics.summary, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: evidence.appendingPathComponent("home-covers-\(name).json"))
            }
        }
    }
    let publicRows = try! HomePublication.decode(fixtureCatalog, customer: nil, base: fixtureBase)
    func row(_ slug: String) -> HomePublication { publicRows.first { $0.target.slug == slug }! }

    signIn("first")
    if warm {
        // A relaunch: the stored catalog is on screen before the network answers, and every
        // public cover of a known version comes from the disk without a render.
        gallery.reload()
        check(gallery.rows.count == publicRows.count && gallery.loadMetrics.firstRowsSource == "snapshot",
              "a relaunch shows the stored public catalog at once (\(gallery.rows.count) rows)")
        // A busy runner can be slow to lay the table out, so wait for the cover or the catalog,
        // whichever comes first; the fixture answers 300 ms after the request.
        pump(5) { gallery.memoryCover(for: row("intro"))?.image != nil || gallery.loadMetrics.complete != nil }
        check(server.sent.count <= 1 && gallery.loadMetrics.complete == nil && gallery.memoryCover(for: row("intro"))?.image != nil,
              "a relaunch shows a stored public cover before the catalog request returns " +
              "(requests \(server.sent.count), complete \(gallery.loadMetrics.complete.map(String.init) ?? "-"))")
        pump {
            gallery.loadMetrics.complete != nil && customers.allSatisfy { gallery.memoryCover(for: $0) != nil }
                && gallery.memoryCover(for: row("legacy")) != nil
        }
        check(gallery.table.rows(in: gallery.table.visibleRect).length >= publicRows.count + customers.count,
              "every fixture row is visible in the check window")
        check(server.sent == [server.etag], "the relaunch revalidates the catalog with If-None-Match (\(server.sent))")
        let publicRenders = publicRows.filter { $0.updatedAt != nil }.map { renders[$0.target.slug] ?? 0 }
        check(publicRenders.allSatisfy { $0 == 0 } && renders["legacy"] == 1,
              "stored public covers do not render again; a row without updatedAt does (\(renders))")
        check(renders["acme/brief"] == 1 && renders["acme/review"] == 1 && gallery.memoryCover(for: customers[0]) != nil,
              "customer covers render again from memory-only state")
        check(gallery.loadMetrics.covers[.disk] == 5 && gallery.memoryCover(for: row("docs"))?.image == nil
              && gallery.memoryCover(for: row("docs")) != nil, "the image-less result also answers from disk within its lifetime")
        check(gallery.diskCoverCount == 6 && gallery.memoryCoverCount == publicRows.count + customers.count,
              "disk keeps both stored versions of the republished deck; memory holds every visible row")
        record("warm")
        return
    }

    // First launch: nothing stored yet.
    try? FileManager.default.removeItem(at: directory)
    load()
    check(gallery.table.rows(in: gallery.table.visibleRect).length >= publicRows.count + customers.count,
          "every fixture row is visible in the check window")
    check(server.sent == [nil] && gallery.loadMetrics.firstRowsSource == "network",
          "a first launch asks for the catalog without a validator (\(server.sent))")
    check(gallery.catalogSnapshot?.load()?.stored.etag == server.etag, "the public catalog is kept with its ETag")
    check(gallery.memoryCoverCount == publicRows.count + customers.count && gallery.diskCoverCount == 5,
          "memory holds every visible cover; disk holds only public covers of a known version (\(gallery.diskCoverCount))")
    check(HomeCoverCache.key(customers[0]) == nil && cache.cover(for: customers[0]) == nil
          && HomeCoverCache.key(row("legacy")) == nil, "customer rows and rows without updatedAt never reach the disk")
    let manager = FileManager.default
    let stored = ((try? manager.contentsOfDirectory(atPath: cache.directory.path)) ?? []).filter { $0.hasSuffix(".json") }
    let modes = stored.compactMap { (try? manager.attributesOfItem(atPath: cache.directory.appendingPathComponent($0).path))?[.posixPermissions] as? Int }
    let folder = (try? manager.attributesOfItem(atPath: cache.directory.path))?[.posixPermissions] as? Int
    check(!modes.isEmpty && modes.allSatisfy { $0 == 0o600 } && folder == 0o700, "cover files are 0600 in a 0700 folder")
    record("cold")

    // An opened deck resets the gallery for the same account; signing in as another account
    // resets it too. Public covers of a known version stay, account-bound ones go.
    gallery.reset()
    check(gallery.memoryCoverCount == 5 && gallery.memoryCover(for: customers[0]) == nil
          && gallery.memoryCover(for: row("legacy")) == nil, "a reset keeps only versioned public covers")
    showCustomers = false
    signIn("second")
    check(gallery.memoryCover(for: customers[0]) == nil && gallery.memoryCover(for: customers[1]) == nil,
          "an account switch drops the previous account's customer covers at once")
    load { gallery.memoryCover(for: row("legacy")) != nil }
    check(!gallery.rows.contains { $0.target.customer != nil } && gallery.memoryCover(for: customers[0]) == nil
          && gallery.memoryCoverCount == publicRows.count, "another account never sees the previous customer covers")
    check(renders["intro"] == 1 && renders["docs"] == 1 && renders["legacy"] == 2,
          "after the switch only the unversioned public row renders again (\(renders))")
    check(server.sent.last == server.etag && gallery.loadMetrics.firstRowsSource == "snapshot",
          "the next catalog load revalidates the stored catalog")
    record("account-switch")

    // A republished deck changes updatedAt: the stale memory and disk covers no longer answer.
    let original = server.body
    server.body = Data(String(decoding: original, as: UTF8.self)
        .replacingOccurrences(of: "2026-12-01T00:00:00Z", with: "2026-12-20T00:00:00Z").utf8)
    let previousTag = server.sent.last ?? nil
    load { gallery.memoryCover(for: row("intro"))?.version == "2026-12-20T00:00:00Z" }
    check(server.sent.last == previousTag && renders["intro"] == 2 && renders["ocean"] == 1,
          "a changed updatedAt renders that cover again and only that one (\(renders))")
    check(gallery.rows.first { $0.target.slug == "intro" }?.updatedAt == "2026-12-20T00:00:00Z"
          && gallery.memoryCover(for: row("intro"))?.version == "2026-12-20T00:00:00Z" && gallery.diskCoverCount == 6,
          "the new version replaces the shown cover and is stored under its own key")
    // Back to the published catalog for the relaunch: the earlier version is still on disk.
    server.body = original
    load { gallery.memoryCover(for: row("intro"))?.version == "2026-12-01T00:00:00Z" }
    check(renders["intro"] == 2 && gallery.memoryCover(for: row("intro"))?.version == "2026-12-01T00:00:00Z",
          "returning to an earlier version uses its stored cover")
    check(gallery.catalogSnapshot?.load()?.stored.etag == server.etag, "the stored catalog follows the latest 200 response")

    checkCoverCacheRules(directory.appendingPathComponent("rules", isDirectory: true))
    checkThumbnailPrune(directory.appendingPathComponent("thumbnails", isDirectory: true))
}

/// Lifetimes, retries and caps of the cover cache, with an injected clock.
@MainActor func checkCoverCacheRules(_ root: URL) {
    try? FileManager.default.removeItem(at: root)
    var clock = Date()
    let cache = HomeCoverCache(base: fixtureBase, root: root, maxCount: 3, maxBytes: 100 << 20)
    cache.now = { clock }
    func item(_ slug: String) -> HomePublication {
        var row = HomePublication(target: try! PublishTarget(slug: slug, customer: nil), title: slug,
                                  root: fixtureBase.appendingPathComponent(slug, isDirectory: true),
                                  viewer: fixtureBase.appendingPathComponent(slug + "/index.html"))
        row.updatedAt = "2026-12-01T00:00:00Z"
        return row
    }
    let gate = item("gate")
    check(cache.store(HomeCover(image: nil, author: nil, gated: true), for: gate)
          && cache.cover(for: gate)?.gated == true && cache.cover(for: gate, negatives: false) == nil,
          "an image-less entry answers, except to an explicit retry")
    check(!cache.store(HomeCover(image: nil, author: nil, retryable: true), for: item("flaky")),
          "a transient failure is never stored")
    clock = clock.addingTimeInterval(2 * 3_600)
    check(cache.cover(for: gate) == nil && cache.count == 0, "an image-less entry expires after an hour")
    for (index, slug) in ["a1", "a2", "a3"].enumerated() {
        clock = clock.addingTimeInterval(60)
        _ = cache.store(HomeCover(image: fixtureImage(CGFloat(index) / 5), author: nil), for: item(slug))
    }
    clock = clock.addingTimeInterval(60)
    check(cache.cover(for: item("a1"))?.image != nil, "a stored image decodes")
    clock = clock.addingTimeInterval(60)
    _ = cache.store(HomeCover(image: fixtureImage(0.9), author: nil), for: item("a4"))
    check(cache.count == 3 && cache.cover(for: item("a2")) == nil && cache.cover(for: item("a1")) != nil,
          "beyond the count cap the least recently used cover goes")
    clock = clock.addingTimeInterval(31 * 86_400)
    check(cache.cover(for: item("a3")) == nil, "a cover unused for 30 days expires")
    cache.prune()
    check(cache.count == 0, "pruning removes every expired cover")
    let small = HomeCoverCache(base: fixtureBase, root: root.appendingPathComponent("bytes"), maxCount: 300, maxBytes: 1)
    _ = small.store(HomeCover(image: fixtureImage(0.1), author: nil), for: item("big"))
    check(small.count == 0, "the byte cap applies")
    var stamp = Date()
    let entries = (0..<5).map { index -> CacheEntry in
        stamp = stamp.addingTimeInterval(10)
        return CacheEntry(urls: [root.appendingPathComponent("e\(index)")], bytes: 10, used: stamp)
    }
    let doomed = CachePrune.expired(entries, now: stamp, maxAge: 35, maxCount: 2, maxBytes: 1_000)
    check(Set(doomed.map(\.urls)) == Set(entries.prefix(3).map(\.urls)), "the shared prune rule removes the oldest first")
}

/// The editor thumbnail cache: empty and old generations go, then the oldest beyond the cap.
@MainActor func checkThumbnailPrune(_ root: URL) {
    let manager = FileManager.default
    try? manager.removeItem(at: root)
    let now = Date()
    func folder(_ name: String, age days: Double, files: Int) {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try? manager.createDirectory(at: url, withIntermediateDirectories: true)
        for index in 0..<files { try? Data(repeating: 1, count: 2_048).write(to: url.appendingPathComponent("\(index).png")) }
        try? manager.setAttributes([.modificationDate: now.addingTimeInterval(-days * 86_400)], ofItemAtPath: url.path)
    }
    folder("empty", age: 1, files: 0)
    folder("starting", age: 0, files: 0)
    folder("stale", age: 40, files: 2)
    for index in 0..<5 { folder("recent\(index)", age: Double(5 - index), files: 1) }
    ThumbnailRenderer.prune(root, now: now, maxFolders: 3)
    let left = Set((try? manager.contentsOfDirectory(atPath: root.path)) ?? [])
    check(left == ["starting", "recent2", "recent3", "recent4"],
          "thumbnail pruning drops old empty, stale and least recent folders, not one a render just created (\(left.sorted()))")
}
