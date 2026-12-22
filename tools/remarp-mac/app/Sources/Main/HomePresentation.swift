import AppKit
import WebKit

/// Prepare the actual audience and next-slide pages off screen. Keep the navigation
/// delegate and any temporary customer snapshot for the lifetime of the show.
@MainActor final class HomePresentation: NSObject, WKNavigationDelegate {
    let selection: HomePublication
    private(set) var denied = false
    private(set) var transferMessage: String?
    private var viewer: PublicationViewer?
    private var loading: Task<Void, Never>?
    private var item: HomePublication { viewer?.item ?? selection }
    private var controller: PresentationController?
    private var translation: LiveTranslation?
    private var blocks: [URL]?
    private var slideCounts: [Int]?
    private var timeout: Task<Void, Never>?
    var onReady: ((PresentationController) -> Void)?
    var onFailure: (() -> Void)?

    init(_ item: HomePublication) { selection = item }

    func prepare(loadViewer: (@MainActor (HomePublication, Bool) async throws -> PublicationViewer)?,
                 translation: LiveTranslation? = nil, finish: @escaping () -> Void) {
        self.translation = translation
        guard selection.target.customer != nil else {
            prepare(store: .nonPersistent(), finish: finish)
            return
        }
        guard let loadViewer else { onFailure?(); return }
        let selected = selection
        loading = Task { [weak self] in
            do {
                let snapshot = try await loadViewer(selected, false)
                guard let self, !Task.isCancelled else { return }
                self.viewer = snapshot
                self.prepare(store: .nonPersistent(), finish: finish)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.transferMessage = (error as? Publisher.TransferError)?.localizedDescription ?? (error as? CoreError)?.localizedDescription
                let failure = error as? AccountError
                self.denied = failure == .server(403) || failure == .server(404)
                self.onFailure?()
            }
        }
    }

    private func prepare(store: WKWebsiteDataStore, finish: @escaping () -> Void) {
        guard !store.isPersistent, permits(item.viewer) else { onFailure?(); return }
        let show = PresentationController(entry: item.viewer, address: item.viewer, slides: [],
                                          viewerStore: store, translation: translation, finish: finish)
        controller = show
        show.box.editButton.isEnabled = false
        show.box.controls.isHidden = true
        for view in [show.player, show.next] {
            view.navigationDelegate = self
            view.frame = NSRect(x: 0, y: 0, width: 1280, height: 720)
        }
        timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { return }
            self?.onFailure?()
        }
        show.player.load(URLRequest(url: item.viewer, timeoutInterval: 15))
    }

    /// The notes stay in the app: the presenter window and a paired phone show them, never the
    /// audience page. A deck whose notes cannot be read is still presented, without them.
    private func readNotes(from view: DeckView, into show: PresentationController, count: Int) {
        view.callAsyncJavaScript("return window.__remarpPresenter.speaker()", arguments: [:], in: nil, in: .page) { [weak self, weak show] result in
            guard let self, let show, self.controller === show else { return }
            show.slides = Self.speakerSlides(try? result.get(), count: count)
            show.next.load(URLRequest(url: self.item.viewer, timeoutInterval: 15))
        }
    }

    /// One row per slide the viewer counted, within a total text budget (as ForeignProbe keeps), or
    /// none: a partial list would put notes on the wrong slides.
    static func speakerSlides(_ value: Any?, count: Int) -> [Slide] {
        guard let rows = value as? [[String: Any]], rows.count == count else { return [] }
        var budget = 8 << 20
        var slides: [Slide] = []
        for row in rows {
            guard let title = row["title"] as? String, let notes = row["notes"] as? String else { return [] }
            budget -= title.utf8.count + notes.utf8.count
            guard budget >= 0 else { return [] }
            slides.append(Slide(title: title, body: "", notes: notes))
        }
        return slides
    }

    func releaseViews() {
        loading?.cancel()
        timeout?.cancel()
        onReady = nil
        onFailure = nil
        defer { viewer = nil }
        guard let show = controller else { return }
        controller = nil
        for view in [show.player, show.next] {
            view.navigationDelegate = nil
            view.stopLoading()
            view.loadHTMLString("", baseURL: nil)
        }
    }

    private func permits(_ url: URL) -> Bool {
        guard url.scheme == "https" || (url.scheme == "http" && url.host == "127.0.0.1"),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              DeckView.isInside(url, root: item.root),
              let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath else { return false }
        let encoded = path.lowercased()
        return !["%2f", "%5c", "%25", "%2e"].contains { encoded.contains($0) }
    }

    private func allowed(_ url: URL?, main: Bool) -> Bool {
        guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        parts.fragment = nil
        guard let page = parts.url else { return false }
        return main ? page == item.viewer : blocks?.contains(page) == true
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let frame = action.targetFrame, action.request.httpMethod == "GET",
              allowed(action.request.url, main: frame.isMainFrame) else { decisionHandler(.cancel); return }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard allowed(response.response.url, main: response.isForMainFrame),
              (response.response as? HTTPURLResponse)?.statusCode == 200,
              response.response.mimeType == "text/html", (webView as? DeckView)?.preparedViewer == nil else {
            decisionHandler(.cancel)
            onFailure?()
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { onFailure?() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { onFailure?() }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onFailure?() }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let view = webView as? DeckView, view.preparedViewer == nil, let show = controller else { return }
        let discover = """
        (() => {
          if (document.querySelector('#gate-form, input[type=password]')) return null;
          if (document.querySelector('body .slide-deck .slide, html[data-rp-web-slides="1"] body > section')) return [];
          return Array.from(document.querySelectorAll('a.block-card[href], .block-card a.block-link[href]'), a => a.href);
        })()
        """
        view.evaluateJavaScript(discover) { [weak self, weak view, weak show] value, _ in
            guard let self, let view, let show, self.controller === show else { return }
            guard let links = value as? [String] else { self.onFailure?(); return }
            let urls = links.compactMap { URL(string: $0) }
            guard urls.count == links.count, urls.allSatisfy(self.permits),
                  !urls.contains(self.item.viewer), self.blocks == nil || self.blocks == urls else {
                self.onFailure?()
                return
            }
            self.blocks = urls
            view.callAsyncJavaScript("return await window.__remarpPresenter.prepareViewer(links)",
                                     arguments: ["links": links], in: nil, in: .page) { [weak self, weak view, weak show] result in
                guard let self, let view, let show, self.controller === show else { return }
                guard case .success(let value) = result, let counts = value as? [Int],
                      !counts.isEmpty, counts.allSatisfy({ $0 > 0 }), self.slideCounts == nil || self.slideCounts == counts else {
                    self.onFailure?()
                    return
                }
                view.preparedViewer = self.item.viewer
                if view === show.player {
                    self.slideCounts = counts
                    self.readNotes(from: view, into: show, count: counts.reduce(0, &+))
                } else {
                    self.timeout?.cancel()
                    self.onReady?(show)
                }
            }
        }
    }
}
