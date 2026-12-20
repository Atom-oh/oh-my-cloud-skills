import AppKit
import WebKit

/// The platform's viewer owns the entire authentication flow. Only a successful viewer load
/// passes its transient data store to the selected customer's cover renderer.
@MainActor final class HomeCustomerGate: NSObject, WKNavigationDelegate {
    private let viewer: URL
    private let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 530, height: 480),
                                 styleMask: [.titled], backing: .buffered, defer: false)
    private let store = WKWebsiteDataStore.nonPersistent()
    private let hint = HomeTheme.label("", color: HomeTheme.textSecondary)
    let web: WKWebView
    private var completion: ((WKWebsiteDataStore?) -> Void)?
    private var navigationID = 0

    init(item: HomePublication) {
        viewer = item.viewer
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        web.navigationDelegate = self
        sheet.isReleasedWhenClosed = false
        sheet.appearance = NSAppearance(named: .aqua)
        hint.stringValue = item.audience + " · " + (viewer.host ?? "")
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let cancel = NSButton(title: "취소", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        let bar = NSStackView(views: [hint, NSView(), cancel])
        let content = NSView()
        sheet.contentView = content
        for view in [web, bar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            bar.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            web.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 12),
            web.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
    }

    func present(in parent: NSWindow, completion: @escaping (WKWebsiteDataStore?) -> Void) {
        guard viewer.scheme == "https" || (viewer.scheme == "http" && viewer.host == "127.0.0.1") else {
            completion(nil)
            return
        }
        self.completion = completion
        parent.beginSheet(sheet)
        web.load(URLRequest(url: viewer, timeoutInterval: 15))
    }

    @objc func cancel() { finish(nil) }

    private func finish(_ result: WKWebsiteDataStore?) {
        guard let completion else { return }
        self.completion = nil
        web.navigationDelegate = nil
        web.stopLoading()
        sheet.sheetParent?.endSheet(sheet)
        completion(result)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let allowed = action.targetFrame?.isMainFrame == true && action.request.url == viewer
        decisionHandler(allowed ? .allow : .cancel)
        if !allowed && action.targetFrame?.isMainFrame == true { failure() }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let allowed = response.response.url == viewer && (response.response as? HTTPURLResponse)?.statusCode == 200
        decisionHandler(allowed ? .allow : .cancel)
        if !allowed { failure() }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        navigationID += 1
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let current = navigationID
        let script = """
        (() => {
          if (document.querySelector('#gate-form, input[type=password]')) return 'gate';
          const selector = 'body .slide-deck .slide, html[data-rp-web-slides="1"] body > section, a.block-card[href], .block-card a.block-link[href]';
          return document.querySelector(selector) ? 'viewer' : 'error';
        })()
        """
        web.evaluateJavaScript(script) { [weak self] result, _ in
            guard let self, self.navigationID == current, self.completion != nil else { return }
            switch result as? String {
            case "gate": break
            case "viewer": self.finish(self.store)
            default: self.failure()
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failure() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failure() }

    private func failure() {
        hint.stringValue = "고객 인증을 확인할 수 없습니다. 취소 후 다시 시도하세요."
        hint.textColor = HomeTheme.textError
    }
}
