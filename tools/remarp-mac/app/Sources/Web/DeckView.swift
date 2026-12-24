import AppKit
import WebKit

/// The presentation script (app/presenter.js): from the bundle, or `REMARP_PRESENTER_JS` in checks.
let presenterScript: String? = {
    let override = ProcessInfo.processInfo.environment["REMARP_PRESENTER_JS"].map(URL.init(fileURLWithPath:))
    let bundled = Bundle.main.resourceURL?.appendingPathComponent("app/presenter.js")
    return [override, bundled].compactMap { $0 }.lazy.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.first
}()

/// The adapter for HTML decks not built by Remarp (app/compat.js): from the bundle, or
/// `REMARP_COMPAT_JS` in checks. Every deck view gets it; a Remarp deck keeps its own `deck`.
let compatScript: String? = {
    let override = ProcessInfo.processInfo.environment["REMARP_COMPAT_JS"].map(URL.init(fileURLWithPath:))
    let bundled = Bundle.main.resourceURL?.appendingPathComponent("app/compat.js")
    return [override, bundled].compactMap { $0 }.lazy.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.first
}()

/// A deck served by the core's loopback server. Deck HTML never receives a handler for calling
/// native code; navigation stays inside the deck's folder. `presenting` injects presenter.js
/// (stage mode, rich notes, step cue, pen).
final class DeckView: WKWebView, WKNavigationDelegate {
    private(set) var root: URL?
    var onReady: (() -> Void)?
    /// The page could not be loaded (network, TLS, missing page, refused navigation).
    var onFail: ((String) -> Void)?

    /// Whether `url` lies in `root`'s folder on the same scheme, host and port. A deck at the host
    /// root has the folder "/". `URL.path` drops a trailing slash, so a directory address
    /// (https://host/decks/a/) is compared with its slash restored and counts as its own folder.
    static func isInside(_ url: URL, root: URL) -> Bool {
        let folder = root.standardized.path.hasSuffix("/") ? root.standardized.path : root.standardized.path + "/"
        let path = url.standardized.path
        let compared = url.hasDirectoryPath && !path.hasSuffix("/") ? path + "/" : path
        return url.scheme == root.scheme && url.host == root.host && url.port == root.port &&
            compared.hasPrefix(folder)
    }

    /// `editing` (the main window's stage only) adds the edit picker (EditPick) in its own content
    /// world, which the deck's scripts cannot reach.
    init(presenting: Bool = false, editing: Bool = false, viewerStore: WKWebsiteDataStore? = nil) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = viewerStore ?? .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        // A local block index uses the same per-frame runtime as the catalog viewer.
        let localFrame = """
        if (window === top || (location.hostname === '127.0.0.1' &&
            window.frameElement?.hasAttribute('data-remarp-local-block')))
        """
        let prefix = viewerStore == nil ? localFrame : ""
        if let script = compatScript {
            config.userContentController.addUserScript(
                WKUserScript(source: prefix + "{\n" + script + "\n}", injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        }
        if presenting, let script = presenterScript {
            config.userContentController.addUserScript(
                WKUserScript(source: prefix + "{\n" + script + "\n}", injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        }
        if editing {
            config.userContentController.addUserScript(
                WKUserScript(source: EditPick.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: EditPick.world))
        }
        super.init(frame: .zero, configuration: config)
        navigationDelegate = self
        setValue(false, forKey: "drawsBackground")
    }
    required init?(coder: NSCoder) { fatalError("DeckView is built in code") }

    // Drops go to the main window, which opens decks and links; the view must not navigate.
    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}


    /// The folder in-deck navigation stays inside. A page address ending in "/" is its own
    /// folder; dropping its last component would widen navigation to the parent folder.
    static func folder(of url: URL) -> URL {
        url.hasDirectoryPath ? url : url.deletingLastPathComponent()
    }

    // A catalog viewer is validated in both presentation views before either window is shown.
    var preparedViewer: URL?

    /// The page `open` asked for last, until it has finished or failed. A page opened before it can
    /// still report in the meantime; that report is not about this one.
    private var opening: WKNavigation?
    private var opened = 0
    private func isOutdated(_ navigation: WKNavigation?) -> Bool { opening != nil && navigation !== opening }

    func open(_ url: URL) {
        if preparedViewer == url {
            onReady?()
            return
        }
        root = Self.folder(of: url)
        opened += 1
        opening = load(URLRequest(url: url))
    }

    /// Show a slide without animation and without the deck's own sidebar.
    func show(slide index: Int) {
        evaluateJavaScript("\(DeckJS.ready) && (\(DeckJS.api).hideSidebar(), \(DeckJS.api).showSlide(\(index), false))")
    }

    /// WebKit reports some failures (a refused connection, a blocked port) as a finished load of an
    /// empty page, so a load only counts as ready when the deck's framework is there.
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !isOutdated(navigation) else { return }
        opening = nil
        let page = opened
        let ready = """
        const manifest = location.hostname === '127.0.0.1' && document.getElementById('remarp-local-blocks');
        if (!manifest) return \(DeckJS.ready);
        const rows = JSON.parse(manifest.textContent);
        const root = new URL('.', location.href).href;
        const links = rows.map(row => new URL(row.path, root).href);
        if (!links.length || links.some(link => !link.startsWith(root))) return false;
        const counts = await window.__remarpPresenter.prepareViewer(links);
        return counts.length === rows.length && counts.every((count, i) => count === rows[i].count);
        """
        webView.callAsyncJavaScript(ready, arguments: [:], in: nil, in: .page) { [weak self] result in
            guard let self = self, self.opened == page else { return }
            if case .success(let value) = result, value as? Bool == true {
                self.onReady?()
            } else {
                self.onFail?("Remarp 덱을 불러오지 못했습니다. 주소와 네트워크를 확인하세요.")
            }
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard !isOutdated(navigation) else { return }
        opening = nil
        onFail?(error.localizedDescription)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard !isOutdated(navigation) else { return }
        opening = nil
        onFail?(error.localizedDescription)
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        // A deck page that answers with an error status is a failed load, not a blank deck.
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            decisionHandler(.cancel)
            onFail?("페이지가 응답하지 않습니다 (HTTP \(http.statusCode)).")
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, let root = root else { decisionHandler(.cancel); return }
        decisionHandler(Self.isInside(url, root: root) || url.absoluteString == "about:blank" ? .allow : .cancel)
    }
}
