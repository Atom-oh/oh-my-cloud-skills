import AppKit
import WebKit

/// What an offscreen browser saw of the bundle about to be published: how many of its slides show,
/// and how many uncaught script errors the page raised. Counts only, never an error's text, which
/// could quote a file name or the deck's content.
struct PublishRenderResult: Equatable {
    /// False when the page could not be measured: it did not load, or not within the time limit.
    var measured: Bool
    /// "timeout" or "load" when not measured.
    var reason: String?
    var total = 0
    var visible = 0
    /// 0-based numbers of the first slides that did not show.
    var hidden: [Int] = []
    var errors = 0
    var brokenImages = 0

    static func unmeasured(_ reason: String) -> PublishRenderResult { PublishRenderResult(measured: false, reason: reason) }

    /// The `render` field of the core's `publish_check` request.
    var request: [String: Any] {
        guard measured else { return ["measured": false, "reason": reason ?? "load"] }
        return ["measured": true, "total": total, "visible": visible, "hidden": Array(hidden.prefix(8)),
                "errors": errors, "broken_images": brokenImages]
    }
}

/// Opens the audience folder's `index.html` from the core's loopback server in a hidden window,
/// as a viewer's browser would, and walks its slides through the deck's own runtime (or the app's
/// adapter for other HTML decks, the same one that listed the draft's slides). A slide counts as
/// shown when it is laid out (not `display: none`, not `visibility: hidden`, a nonzero box) and has
/// text or media in it. Opacity is ignored: WebKit holds entry fades in a window it has not painted.
/// The page gets no handler for native code; navigation stays inside the deck's folder.
@MainActor final class PublishRender: NSObject, WKNavigationDelegate {
    /// The whole measurement, loading included. Past it the result is not measured, never a pass.
    static var budget: TimeInterval = 15
    /// Scripts that build or scale the deck after load.
    static let settle: UInt64 = 600_000_000
    /// A compiler index of block pages is measured block by block, at most this many.
    static let blockLimit = 50

    private let root: URL
    private var finished = false
    private var failed = false

    private init(root: URL) {
        self.root = root
        super.init()
    }

    static func measure(folder: URL) async -> PublishRenderResult {
        let entry = folder.appendingPathComponent("index.html")
        guard let text = try? await CoreBridge.call("address", ["entry": entry.path]) as? String,
              let address = URL(string: text) else { return .unmeasured("load") }
        let renderer = PublishRender(root: DeckView.folder(of: address))
        return await renderer.run(address, deadline: Date().addingTimeInterval(budget))
    }

    // Uncaught errors and rejected promises, from the first script on. Resource load failures
    // (a plain Event, not an ErrorEvent) are the static check's to report. A ResizeObserver loop
    // notice is the browser's, not the deck's.
    static let errorWatch = """
    (() => {
      let count = 0;
      Object.defineProperty(window, '__remarpCheckErrors', { value: () => count });
      addEventListener('error', e => {
        if (e instanceof ErrorEvent && !/ResizeObserver loop/.test(String(e.message))) count++;
      }, true);
      addEventListener('unhandledrejection', () => { count++; });
    })();
    """

    // Called with `budget` (milliseconds left). Returns {timeout}, {blocks}, or the counts.
    static let probe = """
    const end = performance.now() + budget;
    const MEDIA = 'img,canvas,svg,video,picture,iframe,object,embed';
    const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
    const errors = () => (typeof window.__remarpCheckErrors === 'function' ? window.__remarpCheckErrors() : 0);
    function laidOut(el) {
      const r = el.getBoundingClientRect();
      if (!(r.width >= 1 && r.height >= 1)) return false;
      const cs = getComputedStyle(el);
      return cs.display !== 'none' && cs.visibility !== 'hidden';
    }
    function shows(el) {
      if (!el || !el.isConnected || !laidOut(el)) return false;
      if ((el.innerText || '').trim()) return true;
      return Array.from(el.querySelectorAll(MEDIA)).some(laidOut);
    }
    const broken = new Set();
    function images() {
      for (const img of document.images) {
        if (img.getAttribute('src') && img.complete && img.naturalWidth === 0) broken.add(img);
      }
    }
    let api = null;
    try {
      api = typeof __remarpApi === 'function' ? __remarpApi()
        : (typeof deck !== 'undefined' && deck && typeof deck.showSlide === 'function' ? deck : null);
    } catch (e) { api = null; }
    if (api && typeof api.showSlide === 'function') {
      let total = Number(api.totalSlides);
      if (!Number.isFinite(total)) total = api.slides ? api.slides.length : 0;
      total = Math.min(Math.max(0, Math.floor(total)), 1000);
      const at = i => (typeof window.__remarpSlideAt === 'function' ? window.__remarpSlideAt(i) : (api.slides || [])[i]);
      let visible = 0;
      const hidden = [];
      // Up to 30 ms per slide (150 ms more for one not shown yet), less for a long deck, so that
      // the walk takes at most about half the budget.
      const step = Math.min(30, Math.max(0, (budget * 0.4) / Math.max(total, 1)));
      const retry = Math.min(150, step * 5);
      for (let i = 0; i < total; i++) {
        if (performance.now() > end) return { timeout: true };
        try { if (api.hideSidebar) api.hideSidebar(); api.showSlide(i, false); } catch (e) {}
        await pause(step);
        if (!shows(at(i))) await pause(retry);
        if (shows(at(i))) visible++; else if (hidden.length < 8) hidden.push(i);
        images();
      }
      try { api.showSlide(0, false); } catch (e) {}
      return { total, visible, hidden, errors: errors(), broken: broken.size };
    }
    // No runtime: a compiler index of block pages, measured page by page.
    const folder = new URL('.', location.href).href;
    let blocks = [];
    const manifest = document.getElementById('remarp-local-blocks');
    try {
      if (manifest) blocks = JSON.parse(manifest.textContent).map(row => new URL(row.path, location.href).href);
    } catch (e) { blocks = []; }
    if (!blocks.length) {
      blocks = Array.from(document.querySelectorAll('a.block-card[href], a.block-link[href]'), a => a.href)
        .filter(href => href.startsWith(folder) && /\\.html?$/i.test(new URL(href).pathname));
    }
    blocks = Array.from(new Set(blocks.map(href => href.split('#')[0])));
    if (blocks.length) return { blocks, errors: errors() };
    // Slides the page marks but nothing drives, or the page itself as one screen.
    images();
    const marked = Array.from(document.querySelectorAll('.slide')).filter(el => !el.parentElement || !el.parentElement.closest('.slide'));
    if (marked.length) {
      const hidden = [];
      marked.forEach((el, i) => { if (!shows(el) && hidden.length < 8) hidden.push(i); });
      return { total: marked.length, visible: marked.filter(shows).length, hidden, errors: errors(), broken: broken.size };
    }
    return { total: 1, visible: document.body && shows(document.body) ? 1 : 0, hidden: [], errors: errors(), broken: broken.size };
    """

    private func run(_ address: URL, deadline: Date) async -> PublishRenderResult {
        let frame = NSRect(x: 0, y: 0, width: 1280, height: 720)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.userContentController.addUserScript(
            WKUserScript(source: Self.errorWatch, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if let script = compatScript {
            config.userContentController.addUserScript(
                WKUserScript(source: "if (window === top) {\n" + script + "\n}", injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        let view = WKWebView(frame: frame, configuration: config)
        view.navigationDelegate = self
        window.contentView = view
        window.orderFrontRegardless()
        defer {
            view.stopLoading()
            view.navigationDelegate = nil
            window.orderOut(nil)
            window.contentView = nil
        }

        var result = PublishRenderResult(measured: true)
        var pages = [address]
        var hub = true
        while !pages.isEmpty {
            let page = pages.removeFirst()
            guard await load(view, page, deadline: deadline) else { return .unmeasured(failed ? "load" : "timeout") }
            try? await Task.sleep(nanoseconds: Self.settle)
            let left = max(0, deadline.timeIntervalSinceNow) * 1000
            guard left > 0, let reply = await evaluate(view, Self.probe, ["budget": left], deadline: deadline) else {
                return .unmeasured(Date() >= deadline ? "timeout" : "load")
            }
            if reply["timeout"] as? Bool == true { return .unmeasured("timeout") }
            result.errors += reply["errors"] as? Int ?? 0
            if hub, let blocks = reply["blocks"] as? [String] {
                // Only the index page may name blocks, and only pages inside the deck's folder.
                let links = blocks.compactMap(URL.init(string:)).filter { DeckView.isInside($0, root: root) }
                guard !links.isEmpty, links.count == blocks.count, links.count <= Self.blockLimit else {
                    return .unmeasured("load")
                }
                pages = links
                hub = false
                continue
            }
            hub = false
            let total = reply["total"] as? Int ?? 0
            let hidden = (reply["hidden"] as? [Int] ?? []).map { $0 + result.total }
            result.hidden.append(contentsOf: hidden.prefix(max(0, 8 - result.hidden.count)))
            result.total += total
            result.visible += min(reply["visible"] as? Int ?? 0, total)
            result.brokenImages += reply["broken"] as? Int ?? 0
        }
        return result
    }

    /// Load `url` and wait for its document to finish, fail or run out of time.
    private func load(_ view: WKWebView, _ url: URL, deadline: Date) async -> Bool {
        finished = false
        failed = false
        view.load(URLRequest(url: url, timeoutInterval: max(1, deadline.timeIntervalSinceNow)))
        while !finished, !failed, Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return finished && !failed
    }

    /// The probe's reply, or nil when it threw, returned something else or did not answer in time
    /// (a page stuck in a loop never answers; the window is torn down regardless).
    private func evaluate(_ view: WKWebView, _ script: String, _ arguments: [String: Any], deadline: Date) async -> [String: Any]? {
        await withCheckedContinuation { (done: CheckedContinuation<[String: Any]?, Never>) in
            var resumed = false
            let finish = { (value: [String: Any]?) in
                guard !resumed else { return }
                resumed = true
                done.resume(returning: value)
            }
            view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { result in
                if case .success(let value) = result { finish(value as? [String: Any]) } else { finish(nil) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.1, deadline.timeIntervalSinceNow)) { finish(nil) }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, DeckView.isInside(url, root: root) || url.absoluteString == "about:blank" else {
            // A page that leaves its folder is not the page being published.
            if action.targetFrame?.isMainFrame == true { failed = true }
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode != 200 {
            failed = true
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    // A fragment change (Remarp writes #n) has no new document; only a provisional load resets.
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { finished = false }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed = true }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed = true
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed = true }
}
