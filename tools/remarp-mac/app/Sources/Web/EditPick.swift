import Foundation
import WebKit

/// Picking and live-updating a slide's text on the main window's stage while the inspector is
/// open. The script runs in its own content world: the deck's scripts cannot see or call it, and
/// it changes only the exact text node a row stands for (`Text.data`, never markup), plus, for a
/// typed line break in an element that collapses breaks, the same `data-remarp-breaks` span the
/// core will write around that text. The selection mark is drawn natively over the
/// web view, so nothing of it is in the page, a save, a presentation or a publish.
enum EditPick {
    static let world = WKContentWorld.world(name: "remarp-edit")

    /// Installed at document end in `world`. Every call carries the token of the node list it was
    /// made against; after a reload or a newer list the call is refused (`stale`).
    static let script = #"""
    (function () {
      'use strict';
      if (window.__rpEdit) return;
      var OPAQUE = /^(SCRIPT|STYLE|TEMPLATE|NOSCRIPT|TEXTAREA|TITLE|XMP|IFRAME|NOEMBED|NOFRAMES)$/;
      var SLIDES = '.slide[data-remarp-id], .rp-block > .slide[data-rp-id]';
      var cache = [], saved = [], wraps = [], token = null, listMode = null, listSlide = -1;
      function excluded(el, html) {
        for (; el && el !== document.body; el = el.parentElement) {
          if (OPAQUE.test(el.tagName)) return true;
          if (html && el.namespaceURI !== 'http://www.w3.org/1999/xhtml') return true;
          for (var k = 0; k < el.classList.length; k++) {
            var c = el.classList[k];
            if (c === 'notes' || c.indexOf('notes-') === 0) return true;
          }
        }
        return false;
      }
      function trim(t) { return t.replace(/^[\t\n\f\r ]+|[\t\n\f\r ]+$/g, ''); }
      function box(r) { return { x: r.left, y: r.top, w: r.width, h: r.height }; }
      function rangeOf(n) { var r = document.createRange(); r.selectNodeContents(n); return r; }
      /* Text rects in view coordinates. Older WebKit (macOS 15) reports rects inside an element
         with CSS `zoom` (ReactiveFit's fit-box) divided by the effective zoom; newer WebKit
         includes the zoom. The zoomed box's own width tells which: legacy reports it without its
         zoom. Legacy rects are scaled back by the effective zoom; otherwise nothing changes. */
      function calibrate(n) {
        var same = function (r) { return r; }, zeff = 1, top = null;
        for (var a = n.parentElement; a; a = a.parentElement) {
          var z = parseFloat(getComputedStyle(a).zoom);
          if (z > 0 && Math.abs(z - 1) > 0.001) { zeff *= z; top = a; }
        }
        if (!top || !top.parentElement || !(top.offsetWidth > 0) || !(top.parentElement.offsetWidth > 0)) return same;
        var zTop = parseFloat(getComputedStyle(top).zoom);
        var scale = top.parentElement.getBoundingClientRect().width / top.parentElement.offsetWidth;
        var ratio = top.getBoundingClientRect().width / (top.offsetWidth * scale);
        if (!(ratio > 0) || Math.abs(ratio - zTop) <= Math.abs(ratio - 1)) return same;
        return function (r) {
          return { left: r.left * zeff, top: r.top * zeff, width: r.width * zeff, height: r.height * zeff,
                   right: r.right * zeff, bottom: r.bottom * zeff };
        };
      }
      function rectsOf(n) {
        var fix = calibrate(n), list = rangeOf(n).getClientRects(), out = [];
        for (var i = 0; i < list.length; i++) out.push(fix(list[i]));
        return out;
      }
      function contains(n, x, y) {
        var rects = rectsOf(n);
        for (var i = 0; i < rects.length; i++) {
          var r = rects[i];
          if (x >= r.left - 1 && x <= r.right + 1 && y >= r.top - 1 && y <= r.bottom + 1) return true;
        }
        return false;
      }
      /* Whether the node's element shows line breaks as written (pre, pre-wrap, pre-line, ...). */
      function keepsBreaks(n) {
        var cs = n.parentElement ? getComputedStyle(n.parentElement) : null;
        if (!cs) return false;
        var collapse = cs.whiteSpaceCollapse || '';
        return /pre|break-spaces/.test(cs.whiteSpace || '') || /preserve|break-spaces/.test(collapse);
      }
      /* The span the core writes around an edited text with line breaks (htmledit::BREAKS_OPEN),
         built as elements, with the node's surrounding whitespace kept outside it as in the file. */
      function wrap(i, lead, text, trail) {
        var n = cache[i], span = document.createElement('span');
        span.setAttribute('data-remarp-breaks', '');
        span.setAttribute('style', 'all:unset;white-space:pre-line;text-wrap-mode:inherit');
        var before = lead ? document.createTextNode(lead) : null, after = trail ? document.createTextNode(trail) : null;
        n.parentNode.insertBefore(span, n);
        if (before) span.parentNode.insertBefore(before, span);
        if (after) span.parentNode.insertBefore(after, span.nextSibling);
        span.appendChild(n);
        n.data = text;
        wraps[i] = { span: span, before: before, after: after, lead: lead, trail: trail };
      }
      function unwrap(i) {
        var w = wraps[i], n = cache[i];
        if (!w) return;
        if (w.span.parentNode) w.span.parentNode.insertBefore(n, w.span);
        [w.span, w.before, w.after].forEach(function (x) { if (x && x.parentNode) x.parentNode.removeChild(x); });
        n.data = w.lead + n.data + w.trail;
        wraps[i] = null;
      }
      /* The text is the only content of a line-break span (whitespace around it allowed, as the
         core allows a hand-indented span). */
      function inMarker(n) {
        var p = n.parentElement;
        if (!(p && p.hasAttribute('data-remarp-breaks'))) return false;
        for (var c = p.firstChild; c; c = c.nextSibling) {
          if (c !== n && !(c.nodeType === 3 && !trim(c.data))) return false;
        }
        return true;
      }
      /* One box per line the text occupies, so a wrapped text is outlined line by line and the
         outline never covers neighbouring text on its first or last line. */
      function rectOf(i) {
        var n = cache[i];
        if (!n || !document.contains(n)) return null;
        var out = [], rects = rectsOf(n);
        for (var k = 0; k < rects.length; k++) {
          var r = rects[k];
          if (!(r.width > 0 && r.height > 0)) continue;
          var last = out[out.length - 1];
          if (last && Math.abs(last.y - r.top) < 1 && Math.abs(last.h - r.height) < 1) {
            var right = Math.max(last.x + last.w, r.right);
            last.x = Math.min(last.x, r.left); last.w = right - last.x;
          } else out.push(box(r));
        }
        if (!out.length) {
          var el = n.parentElement;
          if (el) out.push(box(el.getBoundingClientRect()));
        }
        return out;
      }
      window.__rpEdit = {
        /* The text nodes of the shown slide (mode "remarp": its slide element; "html": the whole
           body, whose rows the app aligns over every slide), trimmed as the core lists them. */
        nodes: function (mode, slide, tok) {
          var scope = document.body;
          if (mode !== 'html') scope = document.querySelectorAll(SLIDES)[slide] || null;
          /* Put every node of the old list back as loaded first, so unsaved preview text is not
             taken for the page's own text (the app shows it again after aligning). */
          cache.forEach(function (n, i) {
            if (wraps[i]) unwrap(i);
            if (document.contains(n) && n.data !== saved[i]) n.data = saved[i];
          });
          cache = []; saved = []; wraps = []; token = tok; listMode = mode; listSlide = slide;
          if (!scope) return { texts: [], pre: [] };
          var walk = document.createTreeWalker(scope, NodeFilter.SHOW_TEXT);
          for (var n = walk.nextNode(); n; n = walk.nextNode()) {
            if (!trim(n.data) || excluded(n.parentElement, mode === 'html')) continue;
            if (cache.length === 20000) { cache = []; saved = []; return { texts: null, pre: null, tooMany: true }; }
            cache.push(n);
            saved.push(n.data);
          }
          return { texts: cache.map(function (c) { return trim(c.data); }), pre: cache.map(keepsBreaks) };
        },
        /* The listed text node under a point of the view, in CSS pixels. */
        hit: function (x, y, tok) {
          if (tok !== token) return { stale: true };
          var at = -1, caret = document.caretRangeFromPoint ? document.caretRangeFromPoint(x, y) : null;
          if (caret && caret.startContainer.nodeType === 3) {
            var i = cache.indexOf(caret.startContainer);
            if (i >= 0 && contains(cache[i], x, y)) at = i;
            /* Where rects disagree with the rendering (zoomed content in some WebKit versions),
               WebKit's own hit test still names the element under the point. */
            if (at < 0 && i >= 0) {
              var under = document.elementFromPoint(x, y), own = cache[i].parentElement;
              if (under && own && (under === own || own.contains(under))) at = i;
            }
          }
          for (var j = 0; at < 0 && j < cache.length; j++) {
            if (document.contains(cache[j]) && contains(cache[j], x, y)) at = j;
          }
          return { index: at, rect: at >= 0 ? rectOf(at) : null };
        },
        rect: function (i, tok) { return tok === token ? rectOf(i) : null; },
        /* For checks: the listed texts, the list's token and which slide element it came from. */
        listed: function () {
          var slides = document.querySelectorAll(SLIDES), scope = cache.length ? cache[0].parentElement : null, at = -1;
          for (var k = 0; scope && k < slides.length; k++) if (slides[k].contains(scope)) at = k;
          return { token: token, slide: at, slides: slides.length, texts: cache.map(function (c) { return trim(c.data); }) };
        },
        /* Show `text` in node `i`, keeping the whitespace around it as written (the core trims an
           edit the same way). With `breaks` and a line break in the text, the text goes into the
           span the core will write, so the slide shows the lines as the saved file will. null puts
           the node back exactly as it was loaded. */
        set: function (i, text, tok, breaks, slide) {
          var n = cache[i];
          if (tok !== token || !n || !document.contains(n)) return false;
          /* A Remarp slide's node is written only while it is inside the slide the app edits;
             anything uncertain is refused rather than written to another slide. */
          if (listMode !== 'html') {
            var own = slide === listSlide ? document.querySelectorAll(SLIDES)[slide] : null;
            if (!own || !own.contains(n)) return false;
          }
          var was = saved[i];
          if (text === null) { unwrap(i); if (n.data !== was) n.data = was; return true; }
          var lead = was.match(/^[\t\n\f\r ]*/)[0], trail = was.match(/[\t\n\f\r ]*$/)[0];
          var body = trim(String(text));
          /* As the core decides: only a line break the edit added (more than the loaded text has)
             needs the span; the file's own soft-wrapped source lines stay collapsed. */
          var lines = function (t) { return t.split('\n').length - 1; };
          if (breaks && lines(body) > lines(trim(was)) && (wraps[i] || !inMarker(n))) {
            /* Already in the span this script made (checked first: that span is a marker too),
               or not in one yet. A span from the file needs none: the text just changes. */
            if (wraps[i]) { if (n.data !== body) n.data = body; } else wrap(i, lead, body, trail);
            return true;
          }
          unwrap(i);
          var next = lead + body + trail;
          if (n.data !== next) n.data = next;
          return true;
        }
      };
    })();
    """#

    /// Line endings as the DOM holds them: a page's CRLF text is LF once parsed.
    static func key(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// Pair the DOM's text nodes with the core's rows, in order: the longest common subsequence of
    /// equal texts. Text only on one side (a script's own nodes, a row the page no longer shows) is
    /// left unpaired, so repeated texts are told apart by their place. Returns, per DOM node, the
    /// row it is, or nil. Inputs whose table would exceed `limit` cells pair only texts that occur
    /// exactly once on each side and in the same order.
    static func align(dom: [String], rows: [String], limit: Int = 12_000_000) -> [Int?] {
        let a = dom.map(key), b = rows.map(key)
        var result = [Int?](repeating: nil, count: a.count)
        // Equal ends need no table.
        var head = 0
        while head < a.count, head < b.count, a[head] == b[head] { result[head] = head; head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] {
            result[a.count - 1 - tail] = b.count - 1 - tail
            tail += 1
        }
        let x = Array(a[head..<(a.count - tail)]), y = Array(b[head..<(b.count - tail)])
        if x.isEmpty || y.isEmpty { return result }
        if x.count * y.count > limit {
            var countX: [String: Int] = [:], countY: [String: Int] = [:]
            x.forEach { countX[$0, default: 0] += 1 }
            y.forEach { countY[$0, default: 0] += 1 }
            let at = Dictionary(uniqueKeysWithValues: y.enumerated().filter { countY[$0.element] == 1 }.map { ($0.element, $0.offset) })
            var last = -1
            for (i, t) in x.enumerated() where countX[t] == 1 {
                if let j = at[t], j > last { result[head + i] = head + j; last = j }
            }
            return result
        }
        let m = x.count, n = y.count
        var table = [Int32](repeating: 0, count: (m + 1) * (n + 1))
        for i in stride(from: m - 1, through: 0, by: -1) {
            for j in stride(from: n - 1, through: 0, by: -1) {
                table[i * (n + 1) + j] = x[i] == y[j] ? table[(i + 1) * (n + 1) + j + 1] + 1
                    : max(table[(i + 1) * (n + 1) + j], table[i * (n + 1) + j + 1])
            }
        }
        var i = 0, j = 0
        while i < m, j < n {
            if x[i] == y[j] { result[head + i] = head + j; i += 1; j += 1 }
            else if table[(i + 1) * (n + 1) + j] >= table[i * (n + 1) + j + 1] { i += 1 }
            else { j += 1 }
        }
        return result
    }

    /// The range of the `ordinal`-th occurrence (0-based) of `text` in `source`, for a Markdown
    /// deck, where the slide's text is located in its source by the order it is shown in.
    static func occurrence(of text: String, _ ordinal: Int, in source: String) -> NSRange? {
        let s = source as NSString
        var from = 0, seen = 0
        while from <= s.length {
            let found = s.range(of: text, options: [], range: NSRange(location: from, length: s.length - from))
            if found.location == NSNotFound { return nil }
            if seen == ordinal { return found }
            seen += 1
            from = found.location + max(1, found.length)
        }
        return nil
    }
}
