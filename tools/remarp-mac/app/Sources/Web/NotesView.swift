import AppKit
import WebKit

/// Speaker notes rendered as HTML with page scripts off. Its markup comes from the deck's
/// own renderer, which escapes note text, or from `escape` below.
final class NotesView: WKWebView, WKNavigationDelegate {
    private var loaded = false, step: Int?, last = false, shown: String?
    init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        super.init(frame: .zero, configuration: config)
        navigationDelegate = self
        setValue(false, forKey: "drawsBackground")
    }
    required init?(coder: NSCoder) { fatalError() }

    // Drops go to the main window, which opens decks and links; the view must not navigate.
    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}


    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\n", with: "<br>")
    }
    /// Private notes never enter the slide's JavaScript context.
    func showPrivate(_ text: String, size: Int) {
        let marked = Self.escape(text).replacingOccurrences(of: "↓", with: "<span class=\"rp-step-mark\">↓</span>")
        show(marked, size: size)
    }

    func show(_ body: String, size: Int) {
        let page = """
        <!doctype html><html><head><meta charset="utf-8"><style>
        :root { color-scheme: light dark; }
        body { margin: 10px 14px; font: \(size)px/1.65 -apple-system, "Apple SD Gothic Neo", sans-serif;
               word-break: keep-all; }
        p { margin: .5em 0; } ul, ol { margin: .5em 0; padding-left: 1.4em; } li { margin: .3em 0; }
        code { font: .9em ui-monospace, Menlo, monospace; padding: 1px 5px; border-radius: 4px;
               background: rgba(127,127,127,.18); }
        .rp-step-mark { display: inline-block; background: #ec7211; color: #fff; font-weight: 700;
                        padding: 0 .35em; border-radius: .3em; line-height: 1.3; }
        .empty { opacity: .55; }
        mark.rp-now { background: rgba(255,180,84,.30); color: inherit; border-radius: 3px;
                      box-shadow: 0 0 0 2px rgba(255,180,84,.30); }
        .rp-now-mark { outline: 2px solid #ffb454; outline-offset: 1px; }
        </style></head><body>\(body)</body></html>
        """
        loaded = false; shown = nil
        loadHTMLString(page, baseURL: nil)
    }
    /// Highlight what to say after `step` presses of ↓ on this slide: the text after the
    /// step-th ↓ mark up to the next one, and scroll it to the middle. At the slide's last step
    /// (`last`) everything still unsaid is highlighted, for notes with more ↓ than the slide has
    /// steps. The summary/source layer is never highlighted, wherever it sits. nil clears it.
    func follow(_ step: Int?, last: Bool) {
        self.step = step; self.last = last
        if loaded && shown != key { applyFollow() }
    }
    private var key: String { "\(step.map(String.init) ?? "-")/\(last)" }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true; applyFollow()
    }
    private func applyFollow() {
        shown = key
        evaluateJavaScript(NotesView.followScript + "(\(step.map(String.init) ?? "null"), \(last))")
    }
    private static let followScript = """
    (function (k, last) {
      document.querySelectorAll('mark.rp-now').forEach(function (m) { m.replaceWith.apply(m, Array.from(m.childNodes)); });
      document.querySelectorAll('.rp-now-mark').forEach(function (e) { e.classList.remove('rp-now-mark'); });
      document.body.normalize();
      var marks = Array.from(document.querySelectorAll('.rp-step-mark, .fsi-step-mark'));
      if (k === null || !marks.length) return 0;
      k = Math.max(0, Math.min(k, marks.length));
      var start = k > 0 ? marks[k - 1] : null;
      // The meta layer is skipped below wherever it sits, so it is never an end boundary.
      var end = last ? null : (marks[k] || null);
      var skip = '.rp-step-mark, .fsi-step-mark, .fsi-notes-lead, .fsi-notes-meta';
      // The meta layer is not script text, wherever it sits (the schema puts it first): a line
      // with [요약]/[출처]/[약어] and the bullet lines right under it up to a blank line, as the deck
      // renderer's rule.
      var tag = /\\[(요약|출처|약어)\\]/, bullet = /^\\s*[-*•]/, breaks = { BR: 1, LI: 1, UL: 1, OL: 1, P: 1, DIV: 1 };
      var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT), nodes = [], n;
      var lineStart = true, inMeta = false, metaLine = false;
      while ((n = walker.nextNode())) {
        if (n.nodeType === 1) {
          // A <br> right after another line break is a blank line, which ends the meta layer.
          if (n.tagName === 'BR' && lineStart) inMeta = false;
          if (breaks[n.tagName]) lineStart = true;
          continue;
        }
        if (!n.textContent.trim()) continue;
        if (lineStart) {
          lineStart = false;
          metaLine = tag.test(n.textContent) || (inMeta && (!!n.parentElement.closest('li') || bullet.test(n.textContent)));
          inMeta = metaLine;
        } else if (tag.test(n.textContent)) { metaLine = inMeta = true; }
        // Text in a classed block (lead, meta) is skipped; the next text starts a fresh line.
        if (n.parentElement.closest(skip) && !n.parentElement.closest('.rp-step-mark, .fsi-step-mark')) {
          lineStart = true; inMeta = metaLine = false; continue;
        }
        if (metaLine || n.parentElement.closest(skip)) continue;
        if (start && !(start.compareDocumentPosition(n) & Node.DOCUMENT_POSITION_FOLLOWING)) continue;
        if (end && !(end.compareDocumentPosition(n) & Node.DOCUMENT_POSITION_PRECEDING)) continue;
        nodes.push(n);
      }
      nodes.forEach(function (t) { var m = document.createElement('mark'); m.className = 'rp-now'; t.replaceWith(m); m.appendChild(t); });
      if (start) start.classList.add('rp-now-mark');
      var first = document.querySelector('mark.rp-now') || start;
      if (first) first.scrollIntoView({ block: 'center', behavior: 'smooth' });
      return nodes.length;
    })
    """
    /// Change the text size without reloading, so the reading position stays.
    func resize(_ size: Int) {
        evaluateJavaScript("document.body.style.fontSize='\(size)px'")
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.navigationType == .other ? .allow : .cancel)
    }
}
