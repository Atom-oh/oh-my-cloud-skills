// The home's disk caches across a relaunch, run as two processes by scripts/check.sh:
//   home-check --covers cold <cache dir> [evidence dir]   renders, stores and checks the rules
//   home-check --covers warm <cache dir> [evidence dir]   a new process: snapshot rows and disk covers
// The shared public cache and the signed-in account's own (customer catalogs and covers) are both
// checked. Network and rendering are synthetic: the catalog answers only when the check releases it,
// so "shown before the network answers" never depends on a delay. The timings it prints are fixture
// timings that compare the two launches, not field measurements.
import AppKit

/// The public catalog with a strong ETag of its body. While `holding`, a request waits until
/// `release()`; otherwise it answers on the next turn.
final class CatalogFixture: HTTPTransport {
    private let lock = NSLock()
    private var current: Data
    private var validators: [String?] = []
    private var holding = false
    private var held: [CheckedContinuation<Void, Never>] = []

    init(_ body: Data) { current = body }

    private func locked<T>(_ work: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return work()
    }
    var body: Data {
        get { locked { current } }
        set { locked { current = newValue } }
    }
    var etag: String { "\"" + String(sha256Hex(body).prefix(16)) + "\"" }
    var sent: [String?] { locked { validators } }
    /// Requests waiting for `release()`.
    var waiting: Int { locked { held.count } }

    func hold() { locked { holding = true } }
    func release() {
        let waiters: [CheckedContinuation<Void, Never>] = locked {
            holding = false
            defer { held = [] }
            return held
        }
        for waiter in waiters { waiter.resume() }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let validator = request.value(forHTTPHeaderField: "If-None-Match")
        locked { validators.append(validator) }
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let wait: Bool = locked {
                if holding { held.append(waiter) }
                return holding
            }
            if !wait { waiter.resume() }
        }
        await Task.yield()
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
        "visibleReady=\(ms(metrics.visibleReady)) visibleDone=\(ms(metrics.visibleDone)) visible=\(metrics.visibleCount) " +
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
    if !warm { try? FileManager.default.removeItem(at: directory) }
    let server = CatalogFixture(fixtureCatalog)
    let customerBody = Data(#"""
        [{"slug":"brief","title":"고객 브리핑","entry":"index.html","updatedAt":"2026-12-06T00:00:00Z"},
         {"slug":"review","title":"고객 리뷰","entry":"index.html","updatedAt":"2026-12-07T00:00:00Z"}]
        """#.utf8)
    let customers = try! HomePublication.decode(customerBody, customer: "acme", base: fixtureBase)
    let frame = NSRect(x: 0, y: 0, width: 900, height: 1100)
    let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let gallery = HomeGallery(frame: frame)
    window.contentView = gallery
    gallery.layoutSubtreeIfNeeded()
    let list = HomeServerList()
    let accounts = HomeAccountCache(base: fixtureBase, root: directory)
    list.accountCache = accounts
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
    // The order and events of Publisher.browseCatalogs: the public catalog, then each customer's.
    gallery.fetch = { append, events in
        append(try await Publisher.publicCatalog(base: fixtureBase, transport: server, snapshot: gallery.catalogSnapshot))
        if showCustomers {
            events(.loaded("acme", customerBody))
            append(customers)
            events(.directory(["acme"]))
        } else {
            events(.directory([]))
        }
        return true
    }
    /// The session reports `sub` signed in (a sign-in, or a restore at launch).
    @MainActor func signIn(_ sub: String, groups: [String] = []) {
        gallery.reset()
        list.accountChanged(.signedIn(IdClaims(sub: sub, name: "Fixture", email: "", groups: groups,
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
    func customerRowsShown() -> Int { gallery.rows.filter { $0.target.customer != nil }.count }
    let manager = FileManager.default

    signIn("first")
    if warm {
        // A relaunch of the same account: the stored public catalog, that account's stored customer
        // catalog and every stored cover are on screen while the catalog request is still held.
        server.hold()
        gallery.reload()
        check(gallery.rows.count == publicRows.count + customers.count && customerRowsShown() == customers.count
              && gallery.loadMetrics.firstRowsSource == "snapshot",
              "a relaunch shows the stored public and customer catalogs at once (\(gallery.rows.count) rows)")
        pump {
            server.waiting == 1 && gallery.memoryCover(for: row("intro"))?.image != nil
                && customers.allSatisfy { gallery.memoryCover(for: $0)?.image != nil }
        }
        check(server.waiting == 1 && gallery.loadMetrics.complete == nil && gallery.memoryCover(for: row("intro"))?.image != nil,
              "a relaunch shows a stored public cover before the catalog request returns " +
              "(waiting \(server.waiting), complete \(gallery.loadMetrics.complete.map(String.init) ?? "-"))")
        check(customers.allSatisfy { gallery.memoryCover(for: $0)?.image != nil } && renders["acme/brief"] == nil
              && renders["acme/review"] == nil, "a relaunch of the same account shows its customer covers from its own disk (\(renders))")
        server.release()
        pump {
            gallery.loadMetrics.complete != nil && gallery.loadMetrics.visibleDone != nil
                && gallery.memoryCover(for: row("legacy")) != nil
        }
        check(gallery.table.rows(in: gallery.table.visibleRect).length >= publicRows.count + customers.count,
              "every fixture row is visible in the check window")
        check(gallery.rows.count == publicRows.count + customers.count && customerRowsShown() == customers.count,
              "the network customer batch replaces the stored rows without duplicates (\(gallery.rows.count))")
        check(server.sent == [server.etag], "the relaunch revalidates the catalog with If-None-Match (\(server.sent))")
        let publicRenders = publicRows.filter { $0.updatedAt != nil }.map { renders[$0.target.slug] ?? 0 }
        check(publicRenders.allSatisfy { $0 == 0 } && renders["legacy"] == 1 && renders["acme/brief"] == nil,
              "stored covers do not render again; a row without updatedAt does (\(renders))")
        check(gallery.loadMetrics.covers[.disk] == 5 + customers.count && gallery.memoryCover(for: row("docs"))?.image == nil
              && gallery.memoryCover(for: row("docs")) != nil, "the image-less result also answers from disk within its lifetime")
        check(gallery.diskCoverCount == 6 && list.store?.covers.count == customers.count
              && gallery.memoryCoverCount == publicRows.count + customers.count,
              "disk keeps both stored versions of the republished deck and the account's customer covers; memory holds every visible row")
        record("warm")

        // Another account signs in on this Mac: none of the first account's rows or covers show,
        // even before its own catalog answers, and the first account's folder leaves the disk.
        let first = accounts.folder(for: "first")
        showCustomers = false
        server.hold()
        signIn("intruder")
        gallery.reload()
        check(customerRowsShown() == 0 && customers.allSatisfy { gallery.memoryCover(for: $0) == nil }
              && list.store?.customerCatalogs().isEmpty == true && !manager.fileExists(atPath: first.path),
              "a different account never sees the other account's stored customer catalog or covers")
        server.release()
        pump { gallery.loadMetrics.complete != nil }
        check(customerRowsShown() == 0 && renders["acme/brief"] == nil, "the other account's own load shows no customer rows")
        // Signing out removes every stored private list of the base.
        list.accountChanged(.signedOut)
        accounts.sessionChanged(.signedOut, hasStoredSession: false)
        gallery.reset()
        check(accounts.accountCount == 0 && !manager.fileExists(atPath: accounts.directory.path),
              "signing out removes the stored private lists")
        return
    }

    // First launch: nothing stored yet.
    load()
    check(gallery.table.rows(in: gallery.table.visibleRect).length >= publicRows.count + customers.count,
          "every fixture row is visible in the check window")
    check(server.sent == [nil] && gallery.loadMetrics.firstRowsSource == "network",
          "a first launch asks for the catalog without a validator (\(server.sent))")
    check(gallery.catalogSnapshot?.load()?.stored.etag == server.etag, "the public catalog is kept with its ETag")
    check(gallery.memoryCoverCount == publicRows.count + customers.count && gallery.diskCoverCount == 5,
          "memory holds every visible cover; the shared disk cache holds only public covers of a known version (\(gallery.diskCoverCount))")
    check(HomeCoverCache.key(customers[0]) == nil && cache.cover(for: customers[0]) == nil
          && HomeCoverCache.key(row("legacy")) == nil, "customer rows and rows without updatedAt never reach the shared cache")
    check(list.store?.covers.count == customers.count && list.store?.customerRows("acme")?.count == customers.count,
          "the signed-in account keeps its customer catalog and covers in its own folder")
    let stored = ((try? manager.contentsOfDirectory(atPath: cache.directory.path)) ?? []).filter { $0.hasSuffix(".json") }
    let modes = stored.compactMap { (try? manager.attributesOfItem(atPath: cache.directory.appendingPathComponent($0).path))?[.posixPermissions] as? Int }
    let folder = (try? manager.attributesOfItem(atPath: cache.directory.path))?[.posixPermissions] as? Int
    check(!modes.isEmpty && modes.allSatisfy { $0 == 0o600 } && folder == 0o700, "cover files are 0600 in a 0700 folder")
    let privateFiles = (manager.enumerator(atPath: accounts.directory.path)?.allObjects as? [String]) ?? []
    let privateModes = privateFiles.compactMap { path -> Bool? in
        let url = accounts.directory.appendingPathComponent(path)
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        return ((try? manager.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int) == (isFolder ? 0o700 : 0o600)
    }
    check(!privateModes.isEmpty && privateModes.allSatisfy { $0 }
          && (try? manager.attributesOfItem(atPath: accounts.directory.path))?[.posixPermissions] as? Int == 0o700,
          "the account's files are 0600 in 0700 folders")
    record("cold")

    // An opened deck resets the gallery for the same account; signing in as another account
    // resets it too. Public covers of a known version stay in memory, account-bound ones go.
    gallery.reset()
    check(gallery.memoryCoverCount == 5 && gallery.memoryCover(for: customers[0]) == nil
          && gallery.memoryCover(for: row("legacy")) == nil, "a reset keeps only versioned public covers")
    showCustomers = false
    signIn("second")
    check(gallery.memoryCover(for: customers[0]) == nil && gallery.memoryCover(for: customers[1]) == nil
          && !manager.fileExists(atPath: accounts.folder(for: "first").path),
          "an account switch drops the previous account's customer covers at once, in memory and on disk")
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

    // The first account again, with its customer: the account's lists are stored for the relaunch.
    showCustomers = true
    signIn("first")
    load { customers.allSatisfy { gallery.memoryCover(for: $0)?.image != nil } }
    check(list.store?.covers.count == customers.count && list.store?.customerRows("acme")?.count == customers.count,
          "the first account's customer catalog and covers are stored again")
    // A grant change of the same account removes its stored customer entries before anything shows.
    signIn("first", groups: ["admins"])
    check(list.store?.customerCatalogs().isEmpty == true && list.store?.covers.count == 0,
          "a grant change removes the stored customer catalog and covers")
    server.hold()
    gallery.reload()
    check(customerRowsShown() == 0 && customers.allSatisfy { gallery.memoryCover(for: $0) == nil },
          "after a grant change no stored customer row shows before the network answers")
    server.release()
    pump { gallery.loadMetrics.complete != nil && customers.allSatisfy { gallery.memoryCover(for: $0)?.image != nil } }
    // Back to the original grants (another change, so the entries go once more) and store them for the relaunch.
    signIn("first")
    load { customers.allSatisfy { gallery.memoryCover(for: $0)?.image != nil } }
    check(list.store?.covers.count == customers.count && list.store?.customerRows("acme")?.count == customers.count
          && accounts.accountCount == 1, "only the first account's lists are stored for the relaunch")

    checkStoredCoversFirst(directory.appendingPathComponent("first", isDirectory: true))
    checkBackgroundFill(directory.appendingPathComponent("fill", isDirectory: true))
    checkLateCovers(directory.appendingPathComponent("late", isDirectory: true))
    checkCoverCacheRules(directory.appendingPathComponent("rules", isDirectory: true))
    checkThumbnailPrune(directory.appendingPathComponent("thumbnails", isDirectory: true))
}

/// Holds each caller until the check opens the gate.
@MainActor final class Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var opened = false
    var waiting: Bool { !waiters.isEmpty }
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        opened = true
        let ready = waiters
        waiters = []
        for waiter in ready { waiter.resume() }
    }
}

/// A gallery in a window of `height`, with its own disk caches under `root`.
@MainActor func coverFixture(_ root: URL, height: CGFloat, cache: HomeCoverCache? = nil,
                             account: String? = nil) -> (gallery: HomeGallery, cache: HomeCoverCache, list: HomeServerList, window: NSWindow) {
    let frame = NSRect(x: 0, y: 0, width: 900, height: height)
    let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let gallery = HomeGallery(frame: frame)
    window.contentView = gallery
    gallery.layoutSubtreeIfNeeded()
    let list = HomeServerList()
    list.accountCache = HomeAccountCache(base: fixtureBase, root: root)
    gallery.serverList = list
    gallery.disclosureDefaults = UserDefaults(suiteName: "dev.remarp.check.fill")!
    let covers = cache ?? HomeCoverCache(base: fixtureBase, root: root)
    gallery.coverCache = covers
    if let account {
        list.accountChanged(.signedIn(IdClaims(sub: account, name: "Fixture", email: "", groups: [], exp: Date().addingTimeInterval(3600))))
    }
    return (gallery, covers, list, window)
}

func coverRows(_ slugs: [String], customer: String? = nil, versioned: Bool = true) -> (body: Data, rows: [HomePublication]) {
    let entries = slugs.map { slug in
        #"{"slug":"\#(slug)","title":"\#(slug)","entry":"index.html""# + (versioned ? #","updatedAt":"2026-12-01T00:00:00Z"}"# : "}")
    }
    let body = Data(("[" + entries.joined(separator: ",") + "]").utf8)
    return (body, try! HomePublication.decode(body, customer: customer, base: fixtureBase))
}

/// Rows without a stored cover come first and their renders are held at a gate: the stored covers
/// below them are on screen anyway, and only two rows render at once.
@MainActor func checkStoredCoversFirst(_ root: URL) {
    try? FileManager.default.removeItem(at: root)
    let slow = coverRows(["slow1", "slow2", "slow3"]).rows, stored = coverRows(["kept1", "kept2", "kept3"]).rows
    let (gallery, cache, _, window) = coverFixture(root, height: 1100)
    for item in stored { _ = cache.store(HomeCover(image: fixtureImage(0.2), author: nil), for: item) }
    let gate = Gate()
    var started: [String] = []
    gallery.render = { item in
        started.append(item.target.slug)
        await gate.wait()
        return HomeCover(image: fixtureImage(0.4), author: nil)
    }
    gallery.fetchPublic = { slow + stored }
    gallery.reload()
    pump(5) { started.count == 2 && stored.allSatisfy { gallery.memoryCover(for: $0)?.image != nil } }
    check(stored.allSatisfy { gallery.memoryCover(for: $0)?.image != nil } && slow.allSatisfy { gallery.memoryCover(for: $0) == nil },
          "stored covers show while the rows above them still render")
    check(started == ["slow1", "slow2"], "two covers render at once, in row order (\(started))")
    gate.open()
    pump { gallery.loadMetrics.visibleDone != nil }
    check(started == ["slow1", "slow2", "slow3"] && slow.allSatisfy { gallery.memoryCover(for: $0)?.image != nil }
          && gallery.loadMetrics.covers[.disk] == 3 && gallery.loadMetrics.covers[.render] == 3
          && gallery.loadMetrics.visibleReady != nil,
          "each missing cover renders once (\(started), \(gallery.loadMetrics.covers))")
    gallery.reset()
    withExtendedLifetime(window) {}
}

/// Rows below the visible part: once the catalog and the visible covers are complete, their covers
/// are stored in the background, one at a time, and the next launch renders none of them.
@MainActor func checkBackgroundFill(_ root: URL) {
    try? FileManager.default.removeItem(at: root)
    defer { UserDefaults.standard.removePersistentDomain(forName: "dev.remarp.check.fill") }
    let versioned = coverRows((0..<16).map { "deck\($0)" }).rows
    let flaky = coverRows(["flaky"]).rows, legacy = coverRows(["legacy"], versioned: false).rows
    let acme = coverRows(["brief", "review"], customer: "acme")
    let publicRows = versioned + flaky + legacy
    var attempts: [String: Int] = [:]
    var active = 0, mostHidden = 0
    @MainActor func prepare(_ gallery: HomeGallery, finish: Gate) {
        gallery.render = { item in
            attempts[item.target.slug, default: 0] += 1
            active += 1
            if gallery.loadMetrics.visibleDone != nil { mostHidden = max(mostHidden, active) }
            try? await Task.sleep(nanoseconds: 20_000_000)
            active -= 1
            if item == flaky[0] { throw URLError(.timedOut) }
            return HomeCover(image: fixtureImage(0.6), author: nil)
        }
        gallery.fetch = { append, events in
            append(publicRows)
            events(.loaded("acme", acme.body))
            append(acme.rows)
            await finish.wait()
            events(.directory(["acme"]))
            return true
        }
    }
    func rendered(_ rows: [HomePublication]) -> Int { rows.filter { attempts[$0.target.slug] != nil }.count }

    let first = coverFixture(root, height: 480, account: "fill")
    let finish = Gate()
    prepare(first.gallery, finish: finish)
    first.gallery.reload()
    pump { first.gallery.memoryCoverCount > 0 && active == 0 }
    pump(0.5) { false }
    let visible = first.gallery.memoryCoverCount
    check(visible > 0 && visible < versioned.count && attempts.count == visible,
          "before the catalog completes only the visible rows render (\(visible) of \(publicRows.count + acme.rows.count))")
    finish.open()
    pump { first.cache.count == versioned.count && first.list.store?.covers.count == acme.rows.count && attempts["flaky"] != nil && active == 0 }
    pump(0.3) { false }
    check(first.cache.count == versioned.count && first.list.store?.covers.count == acme.rows.count,
          "the covers of rows off screen are stored too, customers in their own account (\(first.cache.count), \(first.list.store?.covers.count ?? -1))")
    check(attempts.values.allSatisfy { $0 == 1 } && attempts["legacy"] == nil && mostHidden == 1,
          "each is rendered once and alone, a failed one is not repeated, and one that cannot be stored is left (\(attempts), \(mostHidden) at once)")
    check(first.gallery.memoryCoverCount == visible, "a filled cover off screen stays out of memory (\(first.gallery.memoryCoverCount))")
    first.gallery.table.scrollRowToVisible(first.gallery.table.numberOfRows - 1)
    pump { acme.rows.allSatisfy { first.gallery.memoryCover(for: $0)?.image != nil } }
    check(acme.rows.allSatisfy { first.gallery.memoryCover(for: $0)?.image != nil && attempts[$0.target.slug] == 1 },
          "scrolling to a filled row reads its cover from disk")
    pump(0.3) { false }
    pump { active == 0 }
    first.gallery.reset()

    // The next launch: only the row that failed renders again.
    attempts = [:]
    let next = coverFixture(root, height: 480, account: "fill")
    prepare(next.gallery, finish: finish)
    next.gallery.reload()
    pump { attempts["flaky"] != nil && active == 0 && next.gallery.loadMetrics.visibleDone != nil }
    pump(0.3) { false }
    check(attempts == ["flaky": 1] && (next.gallery.loadMetrics.covers[.render] ?? 0) == 0
          && next.gallery.memoryCoverCount >= next.gallery.loadMetrics.visibleCount,
          "a relaunch renders no stored cover (\(attempts), \(next.gallery.loadMetrics.covers))")

    // Too little room for every cover: filling stops instead of pushing out stored covers.
    attempts = [:]
    let smallRoot = root.appendingPathComponent("small", isDirectory: true)
    let small = coverFixture(smallRoot, height: 480, cache: HomeCoverCache(base: fixtureBase, root: smallRoot, maxCount: visible + 2))
    small.gallery.fetchPublic = { versioned }
    prepare(small.gallery, finish: finish)
    small.gallery.reload()
    pump { small.cache.count == visible + 2 && active == 0 }
    pump(0.3) { false }
    check(small.cache.count == visible + 2 && rendered(versioned) == visible + 2,
          "a full cache ends the background fill (\(small.cache.count) stored, \(rendered(versioned)) rendered)")
    checkFillPause(root.appendingPathComponent("pause", isDirectory: true), rows: versioned)
    next.gallery.reset()
    small.gallery.reset()
    withExtendedLifetime((first.window, next.window, small.window)) {}
}

/// A presentation holds the background fill back and stops a running one; both go on afterwards.
@MainActor func checkFillPause(_ root: URL, rows: [HomePublication]) {
    // Another section of the home shows: the gallery is hidden, and its covers are stored anyway.
    let hiddenRoot = root.appendingPathComponent("hidden", isDirectory: true)
    let hidden = coverFixture(hiddenRoot, height: 480)
    hidden.gallery.isHidden = true
    hidden.gallery.render = { _ in HomeCover(image: fixtureImage(0.1), author: nil) }
    hidden.gallery.fetchPublic = { rows }
    hidden.gallery.reload()
    pump { hidden.cache.count == rows.count }
    check(hidden.cache.count == rows.count, "covers are stored while another section shows (\(hidden.cache.count) of \(rows.count))")
    hidden.gallery.reset()

    let (gallery, cache, _, window) = coverFixture(root, height: 480)
    var paused = true, held: Gate?
    var attempts = 0
    gallery.prefetchPaused = { paused }
    gallery.render = { _ in
        attempts += 1
        if let held { await held.wait() }
        return HomeCover(image: fixtureImage(0.8), author: nil)
    }
    gallery.fetchPublic = { rows }
    gallery.reload()
    pump { gallery.loadMetrics.visibleDone != nil }
    pump(0.3) { false }
    let visible = gallery.loadMetrics.visibleCount
    check(attempts == visible && cache.count == visible, "a presentation holds the background fill back (\(attempts) of \(rows.count))")
    let gate = Gate()
    held = gate
    paused = false
    gallery.scheduleSoon()
    pump { gate.waiting }
    paused = true
    gallery.stopPrefetch()
    gate.open()
    pump(0.3) { false }
    check(attempts == visible + 1 && cache.count == visible, "a presentation stops the running background cover (\(attempts), \(cache.count))")
    paused = false
    gallery.scheduleSoon()
    pump { cache.count == rows.count }
    check(cache.count == rows.count && attempts == rows.count + 1, "the fill goes on after the presentation (\(cache.count), \(attempts))")
    gallery.reset()

    // Rows scrolled into view need both slots: the running background capture gives up its own.
    try? FileManager.default.removeItem(at: root)
    let scrolled = Gate()
    var order: [String] = []
    held = nil
    paused = true
    gallery.render = { item in
        order.append(item.target.slug)
        if let held { await held.wait() }
        return HomeCover(image: fixtureImage(0.8), author: nil)
    }
    gallery.reload()
    // The reset kept the finished covers in memory for their unchanged version.
    pump { gallery.loadMetrics.visibleDone != nil }
    let filling = order.count
    held = scrolled
    paused = false
    gallery.scheduleSoon()
    pump { scrolled.waiting }
    gallery.table.scrollRowToVisible(gallery.table.numberOfRows - 1)
    pump(5) { order.count == filling + 3 }
    let shown = gallery.table.rows(in: gallery.table.visibleRect)
    let onScreen = gallery.entries.indices.filter { shown.contains($0) }.compactMap { gallery.entries[$0].item?.target.slug }
    check(order.count == filling + 3 && Array(order.suffix(2)) == Array(onScreen.prefix(2)), "visible rows take both slots from a background cover (\(order))")
    scrolled.open()
    pump { cache.count >= rows.count - visible }
    gallery.reset()
    withExtendedLifetime((window, hidden.window)) {}
}

/// The network changes a stored row while its cover renders: a refused customer leaves the screen at
/// once and its late cover never returns to the disk; a cover of a replaced version is neither shown
/// nor stored. Then a rename, a deletion and a 401 reach the stored catalog. Every step is held at a
/// gate, so the order never depends on a delay.
@MainActor func checkLateCovers(_ root: URL) {
    try? FileManager.default.removeItem(at: root)
    let suite = "dev.remarp.check.late." + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let oldBody = Data(#"[{"slug":"brief","title":"고객 브리핑","entry":"index.html","updatedAt":"2026-12-06T00:00:00Z"}]"#.utf8)
    let newBody = Data(#"[{"slug":"brief","title":"고객 브리핑","entry":"index.html","updatedAt":"2026-12-09T00:00:00Z"}]"#.utf8)
    let old = try! HomePublication.decode(oldBody, customer: "acme", base: fixtureBase)[0]
    let new = try! HomePublication.decode(newBody, customer: "acme", base: fixtureBase)[0]
    let open = try! HomePublication.decode(Data(#"[{"slug":"open","title":"공개","entry":"index.html","updatedAt":"2026-12-01T00:00:00Z"}]"#.utf8),
                                           customer: nil, base: fixtureBase)
    let accounts = HomeAccountCache(base: fixtureBase, root: root)
    for refused in [true, false] {
        // The stored catalog of the last launch, without a cover yet.
        accounts.open("late", grants: []).saveCustomer("acme", body: oldBody)
        let frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let gallery = HomeGallery(frame: frame)
        gallery.disclosureDefaults = UserDefaults(suiteName: suite)!
        window.contentView = gallery
        gallery.layoutSubtreeIfNeeded()
        let list = HomeServerList()
        list.accountCache = accounts
        gallery.serverList = list
        let network = Gate(), finish = Gate(), capture = Gate()
        var rendered: [String] = []
        var lateDone = false
        gallery.render = { item in
            rendered.append(item.target.slug + "@" + (item.updatedAt ?? "-"))
            if item == old {
                await capture.wait()
                lateDone = true
            }
            return HomeCover(image: fixtureImage(0.3), author: nil)
        }
        gallery.fetch = { append, events in
            await network.wait()
            append(open)
            if refused {
                events(.refused("acme"))
            } else {
                events(.loaded("acme", newBody))
                append([new])
            }
            await finish.wait()
            events(.directory(refused ? [] : ["acme"]))
            return !refused
        }
        list.accountChanged(.signedIn(IdClaims(sub: "late", name: "Fixture", email: "", groups: [], exp: Date().addingTimeInterval(3600))))
        gallery.reload()
        pump { capture.waiting && network.waiting }
        check(capture.waiting && network.waiting, "a stored customer row's cover renders while the network is held (\(rendered))")
        network.open()
        pump { finish.waiting }
        if refused {
            check(finish.waiting && gallery.loadMetrics.complete == nil && !gallery.rows.contains { $0.target.customer != nil }
                  && gallery.memoryCover(for: old) == nil && list.store?.customerRows("acme") == nil,
                  "a refused customer leaves the screen and the disk before the load ends")
        }
        capture.open()
        pump { lateDone && gallery.memoryCover(for: open[0])?.image != nil && (refused || gallery.memoryCover(for: new)?.version == new.updatedAt) }
        check(lateDone && gallery.memoryCover(for: open[0])?.image != nil, "the late cover finishes and the public one renders (\(rendered))")
        finish.open()
        pump { gallery.loadMetrics.complete != nil }
        check(gallery.rows.contains { $0.target.customer != nil } == !refused, "the finished load shows only the customers it may read")
        if refused {
            check(list.store?.covers.count == 0 && gallery.memoryCover(for: old) == nil,
                  "a cover that finishes after its customer was refused does not return to the disk or the screen")
        } else {
            check(gallery.memoryCover(for: new)?.version == new.updatedAt && rendered.contains("brief@2026-12-09T00:00:00Z")
                  && list.store?.covers.cover(for: old) == nil && list.store?.covers.cover(for: new)?.image != nil,
                  "a cover of a replaced version is dropped and the new version renders and is stored (\(rendered))")
            // The next load shows the stored rows first: they follow a rename and a deletion.
            let stalled = Gate()
            gallery.fetch = { _, _ in
                await stalled.wait()
                return true
            }
            func shownFirst() -> [String] { gallery.rows.filter { $0.target.customer != nil }.map(\.title) }
            let deck = PublishDirectory.Deck(slug: "brief", customer: "acme", title: new.title, headRev: 1, owned: true, editable: true, takenDown: nil)
            gallery.rename(deck, to: "새 제목")
            gallery.reload()
            check(shownFirst() == ["새 제목"] && list.store?.customerRows("acme")?.first?.updatedAt == new.updatedAt,
                  "a renamed customer deck keeps its new title on the next load (\(shownFirst()))")
            gallery.remove(deck)
            gallery.reload()
            check(shownFirst().isEmpty && list.store?.customerRows("acme")?.isEmpty == true && list.store?.covers.count == 0,
                  "a deleted customer deck does not come back from the stored catalog")
            stalled.open()
            // A 401 for the customer lists removes every stored one, and nothing of them stays shown.
            list.store?.saveCustomer("acme", body: newBody)
            gallery.fetch = { _, _ in throw AccountError.server(401) }
            gallery.reload()
            check(shownFirst() == [new.title], "the stored customer row shows before the server answers")
            pump { list.store?.customerCatalogs().isEmpty == true }
            check(list.store?.customerCatalogs().isEmpty == true && gallery.rows.isEmpty, "a 401 removes every stored customer list")
        }
        gallery.reset()
        accounts.removeAll()
        withExtendedLifetime(window) {}
    }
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
