import AppKit
import WebKit

/// The catalog supplies viewer addresses, never working-copy or management permissions.
struct HomePublication: Equatable {
    let target: PublishTarget
    var title: String
    let root: URL
    let viewer: URL
    // A public entry can have a nested path identical to a customer's viewer URL.
    struct Identity: Hashable {
        let root: URL
        let viewer: URL
    }
    var identity: Identity { Identity(root: root, viewer: viewer) }

    // Display metadata only. It never participates in an address or authorization.
    var revision: Int?
    var updatedAt: String?
    var folderID: String?
    var folderName: String?
    var audience: String { target.customer.map { "고객 전용 · " + $0 } ?? "전체 공개" }

    static func decode(_ data: Data, customer: String?, base: URL) throws -> [HomePublication] {
        guard let entries = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { throw AuthError.malformed }
        var seen = Set<String>()
        return entries.compactMap { row in
            guard let slug = row["slug"] as? String, let title = row["title"] as? String,
                  let entry = row["entry"] as? String, row["takenDown"] as? Bool != true,
                  row["customer"] == nil || row["customer"] as? String == customer,
                  let target = try? PublishTarget(slug: slug, customer: customer),
                  !entry.contains("\\"), !entry.contains("%"), !entry.contains("?"), !entry.contains("#"),
                  !entry.contains(":"), !entry.contains(where: \.isNewline) else { return nil }
            let parts = entry.components(separatedBy: "/")
            guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  seen.insert(slug).inserted else { return nil }
            let address = parts.reduce(target.address(base)) { $0.appendingPathComponent($1) }
            var item = HomePublication(target: target, title: title.isEmpty ? slug : title, root: target.address(base), viewer: address)
            item.revision = (row["headRev"] ?? row["revision"]) as? Int
            item.updatedAt = row["updatedAt"] as? String
            if customer == nil, let id = row["folderId"] as? String, PublishDirectory.Folder.valid(id) {
                item.folderID = id
                if let name = row["folderName"] as? String {
                    item.folderName = (try? PublishDirectory.Folder.parse(["id": id, "name": name]))?.name
                }
            }
            return item
        }
    }
}

/// A temporary loopback generation has no library metadata or recent item. Only the
/// verified object bytes are served, never the API response or signed object URLs.
final class PublicationViewer {
    let item: HomePublication
    let directory: URL
    private let staging: URL
    @MainActor private static var sessionDirectory: URL?

    /// The server allocates a private, leased directory for this process alone.
    @MainActor static func finishSession() {
        guard let sessionDirectory else { return }
        try? FileManager.default.removeItem(at: sessionDirectory)
        self.sessionDirectory = nil
    }

    private init(item: HomePublication, directory: URL, staging: URL) {
        self.item = item
        self.directory = directory
        self.staging = staging
    }

    deinit { try? FileManager.default.removeItem(at: staging) }

    @MainActor static func stage(_ item: HomePublication, entry: String) async throws -> PublicationViewer {
        guard let server = try await CoreBridge.call("viewer_root", [:]) as? [String: String],
              let path = server["root"], let address = server["base"], let base = URL(string: address) else {
            throw CoreError.failed("로컬 재생 서버를 시작하지 못했습니다.")
        }
        let manager = FileManager.default
        let library = URL(fileURLWithPath: path, isDirectory: true)
        sessionDirectory = library
        func identifier() -> String { UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "") }
        let id = identifier(), generation = identifier()
        let staging = library.appendingPathComponent(id, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let directory = staging.appendingPathComponent(generation + "/public", isDirectory: true)
        let root = base.appendingPathComponent(id + "/" + generation, isDirectory: true)
        let local = HomePublication(target: item.target, title: item.title, root: root, viewer: root.appendingPathComponent(entry))
        return PublicationViewer(item: local, directory: directory, staging: staging)
    }
}

struct HomeCover {
    let image: NSImage?
    let author: String?
    var gated = false
    var retryable = false
    /// The catalog `updatedAt` of the row this cover was made for (set by the gallery).
    var version: String?
    /// A public row's cover: account-independent, so a sign-in or an opened deck keeps it.
    var shared = false

    /// Kept across a catalog reset: public, made for a known version, and final.
    var reusable: Bool { shared && version != nil && !gated && !retryable }
}

/// One ephemeral viewer per capture. It receives neither the API token nor browser cookies.
/// Only a recognized first slide may be photographed, never a whole page or a customer gate.
@MainActor final class HomeCoverRenderer: NSObject, WKNavigationDelegate {
    private let root: URL
    private var denied = false
    private var finished = false
    /// Seconds for one page load. A page that takes longer gives no cover and nothing is stored, so
    /// it renders again on every launch: leave room above the slowest decks (about 5 s in the field).
    private let pageTimeout = 12
    private var failed = false

    init(_ publication: HomePublication) {
        root = publication.root
        super.init()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard action.targetFrame?.isMainFrame == true, let url = action.request.url,
              DeckView.isInside(url, root: root), url.user == nil, url.password == nil,
              !url.path.contains("\\"), !url.path.contains("%"),
              !url.path.components(separatedBy: "/").contains("..") else {
            if action.targetFrame?.isMainFrame == true { failed = true }
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if let http = response.response as? HTTPURLResponse, http.statusCode != 200 {
            denied = [401, 403].contains(http.statusCode)
            failed = true
        }
        decisionHandler(failed ? .cancel : .allow)
    }

    // Remarp updates location.hash on showSlide. A fragment change has no new document
    // and no matching didFinish, so only a provisional page load invalidates readiness.
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { finished = false }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed = true }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed = true }

    static func capture(_ item: HomePublication, store: WKWebsiteDataStore? = nil, html: String? = nil) async throws -> HomeCover {
        let renderer = HomeCoverRenderer(item)
        defer { withExtendedLifetime(renderer) {} }
        return try await renderer.render(item.viewer, store: store, html: html)
    }

    private func render(_ address: URL, store: WKWebsiteDataStore?, html: String?) async throws -> HomeCover {
        let frame = NSRect(x: 0, y: 0, width: 1280, height: 720)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store ?? .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: frame, configuration: config)
        view.navigationDelegate = self
        window.contentView = view
        window.orderFrontRegardless()
        defer {
            view.stopLoading()
            window.orderOut(nil)
            window.contentView = nil
        }
        if let html { view.loadHTMLString(html, baseURL: address) }
        else { view.load(URLRequest(url: address, timeoutInterval: TimeInterval(pageTimeout))) }

        var author: String?
        for page in 0...1 {
            for _ in 0..<(pageTimeout * 10) where !finished && !failed { try await Task.sleep(nanoseconds: 100_000_000) }
            if denied { return HomeCover(image: nil, author: nil, gated: true) }
            guard finished, !failed else { throw URLError(.cannotLoadFromNetwork) }
            try await Task.sleep(nanoseconds: 350_000_000)
            let script = """
            (() => {
              if (document.querySelector('#gate-form, input[type=password]')) return {gated: true};
              const author = document.head.querySelector('meta[name="author" i]')?.content || '';
              let first = document.querySelector('body .slide-deck .slide, html[data-rp-web-slides="1"] body > section');
              if (!first) return {author, next: document.querySelector('a.block-card[href], .block-card a.block-link[href]')?.href || ''};
              if (typeof deck !== 'undefined' && typeof deck.showSlide === 'function') {
                deck.hideSidebar?.();
                // The cover is the first slide an audience sees, never a hidden one.
                const at = Math.max(0, deck.nextVisibleIndex?.(-1, 1) ?? 0);
                deck.showSlide(at, false);
                first = deck.slides?.[at] ?? first;
              }
              document.querySelectorAll('aside.notes, .presenter-notes, .speaker-notes').forEach(node => node.remove());
              first.scrollIntoView({block: 'start', behavior: 'instant'});
              return {author};
            })()
            """
            guard let result = try await view.evaluateJavaScript(script) as? [String: Any] else { break }
            if result["gated"] as? Bool == true { return HomeCover(image: nil, author: nil, gated: true) }
            if author == nil, let raw = result["author"] as? String {
                let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { author = name }
            }
            if page == 0, let link = result["next"] as? String, let url = URL(string: link),
               DeckView.isInside(url, root: root) {
                finished = false
                view.load(URLRequest(url: url, timeoutInterval: TimeInterval(pageTimeout)))
                continue
            }
            guard result["next"] == nil else { break }
            try await Task.sleep(nanoseconds: 350_000_000)
            let measure = """
            (() => {
              if (document.querySelector('#gate-form, input[type=password]')) return [];
              const first = document.querySelector('body .slide-deck .slide, html[data-rp-web-slides="1"] body > section');
              if (!first || !first.contains(document.elementFromPoint(innerWidth/2, innerHeight/2))) return [];
              const r = first.getBoundingClientRect();
              return [r.x, r.y, r.width, r.height];
            })()
            """
            guard let rect = try await view.evaluateJavaScript(measure) as? [Double], rect.count == 4,
                  finished, !failed else { break }
            let area = NSRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3]).intersection(frame)
            guard area.width >= 320, area.height >= 180 else { break }
            let snapshot = WKSnapshotConfiguration()
            snapshot.rect = area
            snapshot.snapshotWidth = 640
            let image = try await view.takeSnapshot(configuration: snapshot)
            guard finished, !failed else { break }
            return HomeCover(image: image, author: author)
        }
        return HomeCover(image: nil, author: nil)
    }
}
