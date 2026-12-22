/* Injected by the Mac app into every deck view. A Remarp deck has its own runtime `deck`; any
 * other single-page HTML deck gets an adapter with the same members the app calls. The adapter
 * never moves slides itself: it presses the keys the page already handles and jumps through the
 * page's #n address, so the page's own state (counter, click steps) stays right.
 *
 * A page without a slide group that scrolls (a single-page document) is presented in scroll mode:
 * its top-level blocks (sections, or the children of its main column) are the slides, moving is
 * scrolling the block to the top, and nothing on the page is hidden or restyled.
 *
 * Globals: __remarpApi() (the Remarp `deck`, the adapter, or null), __remarpProbe(),
 * __remarpPages() (draft conversion) and __remarpFrames() (where each shown slide is, for the
 * app's native pen).
 */
(function () {
  'use strict';
  if (window.__remarpApi) return;

  var PREFERRED = ['slide', 'sl', 'section'];
  var KEYS = { ArrowRight: 39, ArrowLeft: 37, Home: 36 };
  var staticGroup = false;
  var scrollMode = false;  // the slides are blocks of a scrolling page
  var group = null;        // the slide elements, in order
  var marker = [];         // class tokens only the shown slide had when found (on, active)
  var settled = 0;         // the last index with exactly one slide shown
  var lastMiss = 0;        // when detection last found nothing (it is not cheap)
  var adapter = null;

  function remarp() {
    try {
      // An element with id="deck" also makes `deck` defined; only the runtime has showSlide.
      return typeof deck !== 'undefined' && deck && typeof deck.showSlide === 'function' ? deck : null; // eslint-disable-line no-undef
    } catch (e) {
      return null;
    }
  }

  function shown(el) {
    var r = el.getBoundingClientRect();
    if (!(r.width > 0 && r.height > 0)) return false;
    var cs = getComputedStyle(el);
    return cs.display !== 'none' && cs.visibility !== 'hidden' && parseFloat(cs.opacity) > 0;
  }
  // Laid out at all (not display:none, not zero-size): unlike opacity, a transition never pauses it.
  function present(el) {
    var r = el.getBoundingClientRect();
    return r.width > 0 && r.height > 0 && getComputedStyle(el).display !== 'none';
  }
  function area(el) { var r = el.getBoundingClientRect(); return r.width * r.height; }
  // Shown but for its opacity: a slide whose entry animation starts at opacity 0 (WebKit holds
  // animations in a window it has not painted yet, such as the app's offscreen probe).
  function placed(el) { return present(el) && getComputedStyle(el).visibility !== 'hidden'; }
  function onOf(members) {
    var on = members.filter(shown);
    return on.length === 1 ? on : members.filter(placed);
  }

  /* The slide group: siblings sharing a class token (or `section` elements), exactly one of them
   * shown, and the shown one covering at least half of the page's largest visible box. */
  function fixed(el) {
    var pos = getComputedStyle(el).position;
    return pos === 'fixed' || pos === 'sticky';
  }
  function scrolls(el) {
    var oy = getComputedStyle(el).overflowY;
    return (oy === 'auto' || oy === 'scroll') && el.scrollHeight > el.clientHeight + 1;
  }
  /* A scrolling page's blocks: the children of its main column (single-child wrappers are
   * stepped through) at least 160 px high (a quarter of a view under 640 px), or else its
   * outermost sections. Short windows lower the threshold to a quarter of their height.
   * The README describes when the count can differ from the probe. */
  function scrollBlocks() {
    if (!document.body) return null;
    var doc = document.documentElement;
    var scroller = doc.scrollHeight > innerHeight * 1.2 || document.body.scrollHeight > innerHeight * 1.2;
    var min = Math.min(160, innerHeight / 4);
    var tall = function (el) {
      return present(el) && !fixed(el) && el.getBoundingClientRect().height >= min &&
        !/^(SCRIPT|STYLE|TEMPLATE|NAV|ASIDE|DIALOG)$/.test(el.tagName);
    };
    var root = document.querySelector('main') || document.body;
    for (var depth = 0; depth < 6; depth++) {
      var kids = [].filter.call(root.children, function (el) { return present(el) && !fixed(el); });
      if (kids.length !== 1) break;
      root = kids[0];
    }
    var blocks = [].filter.call(root.children, tall);
    if (blocks.length < 2) {
      blocks = [].filter.call(document.querySelectorAll('section, article'), function (el) {
        return tall(el) && !(el.parentElement && el.parentElement.closest('section, article'));
      });
    }
    if (blocks.length < 2) return null;
    // An inner column that scrolls (scroll-snap pages) counts like a scrolling window.
    for (var n = blocks[0].parentElement; n && !scroller; n = n.parentElement) if (scrolls(n)) scroller = true;
    if (!scroller) return null;
    return blocks;
  }

  function detect() {
    staticGroup = false;
    scrollMode = false;
    if (document.documentElement.hasAttribute('data-remarp-web-draft')) {
      var draft = Array.from(document.querySelectorAll('.slide-deck > .slide[data-remarp-id]'));
      if (draft.length) { staticGroup = true; return draft; }
    }
    var all = document.body ? document.body.getElementsByTagName('*') : [];
    var largest = 0, i, j, k;
    for (i = 0; i < all.length; i++) {
      var a = area(all[i]);
      if (a > largest && shown(all[i])) largest = a;
    }
    // Only a page whose every box is still at opacity 0 (fading in) is measured by layout alone.
    if (!largest) {
      for (i = 0; i < all.length; i++) if (placed(all[i])) largest = Math.max(largest, area(all[i]));
    }
    if (!largest) return null;
    var best = null;
    var parents = [document.body].concat([].slice.call(all));
    for (i = 0; i < parents.length; i++) {
      var kids = parents[i].children;
      if (!kids || kids.length < 2) continue;
      var buckets = {};
      for (j = 0; j < kids.length; j++) {
        var names = [].slice.call(kids[j].classList);
        if (kids[j].tagName === 'SECTION') names.push('section');
        for (k = 0; k < names.length; k++) (buckets[names[k]] = buckets[names[k]] || []).push(kids[j]);
      }
      for (var name in buckets) {
        var members = buckets[name];
        if (members.length < 2) continue;
        var on = onOf(members);
        if (on.length !== 1 || area(on[0]) < largest / 2) continue;
        var rank = PREFERRED.indexOf(name) >= 0 ? 1 : 0;
        if (!best || members.length > best.members.length ||
            (members.length === best.members.length && rank > best.rank)) {
          best = { members: members, rank: rank };
        }
      }
    }
    if (best) return best.members;
    // Explicitly structured, vertically stacked slides also work without a JS runtime.
    // Bare sections of a page are blocks of a scrolling page, presented in scroll mode below.
    function stacked(selector) {
      var stack = document.querySelectorAll(selector);
      return stack.length >= 2 && Array.prototype.every.call(stack, function (el) {
        return el.parentNode === stack[0].parentNode && shown(el);
      }) ? Array.from(stack) : null;
    }
    var stack = stacked('.slides > section, .slide, [data-slide]');
    if (stack) { staticGroup = true; return stack; }
    var blocks = scrollBlocks();
    if (blocks) { scrollMode = true; return blocks; }
    // A page of bare sections that fits on one screen does not scroll: one is shown at a time.
    stack = stacked('main > section, body > section');
    if (stack) { staticGroup = true; return stack; }
    return null;
  }

  function slides() {
    if (group && group.length && document.contains(group[0])) return group;
    group = null;
    var now = Date.now();
    if (now - lastMiss < 1000) return null;
    group = detect();
    if (!group) { lastMiss = now; return null; }
    if (scrollMode) { marker = []; settled = scrollIndex(); return group; }
    var on = onOf(group)[0] || group[0];
    settled = Math.max(0, group.indexOf(on));
    // The page marks its current slide with a class; reading that class is immune to fades and
    // to transitions WebKit pauses in a window nobody sees.
    marker = [].slice.call(on.classList).filter(function (name) {
      return group.every(function (el) { return el === on || !el.classList.contains(name); });
    });
    return group;
  }

  /* The block at the top of the view: the last one whose top is above a third of the screen,
   * or the last block once its column is scrolled to the end (a short last block never reaches
   * the top). */
  // The inner column that scrolls the blocks, or null for the window.
  function scrollerOf() {
    for (var n = group[0].parentElement; n && n !== document.body && n !== document.documentElement; n = n.parentElement) {
      if (scrolls(n)) return n;
    }
    return null;
  }
  function scrolledToEnd(n) {
    if (n) return n.scrollTop > 0 && n.scrollTop + n.clientHeight >= n.scrollHeight - 2;
    var doc = document.scrollingElement || document.documentElement;
    return doc.scrollTop > 0 && doc.scrollTop + innerHeight >= doc.scrollHeight - 2;
  }
  function scrollIndex() {
    var n = scrollerOf();
    if (scrolledToEnd(n)) return group.length - 1;
    // A third of the way down the scroller's own view: an inner column need not start at the top.
    var line = n ? n.getBoundingClientRect().top + n.clientHeight / 3 : innerHeight / 3;
    var at = 0;
    for (var i = 0; i < group.length; i++) {
      if (group[i].getBoundingClientRect().top <= line) at = i;
    }
    return at;
  }

  function current() {
    var g = slides();
    if (!g) return -1;
    if (scrollMode) return (settled = scrollIndex());
    if (staticGroup) return settled;
    var on = [], i;
    if (marker.length) {
      for (i = 0; i < g.length; i++) {
        // A class only one slide carries (s1, cover) is no marker once another slide shows.
        if (!present(g[i])) continue;
        for (var k = 0; k < marker.length; k++) if (g[i].classList.contains(marker[k])) { on.push(i); break; }
      }
      if (on.length === 1) return (settled = on[0]);
      on = [];
    }
    for (i = 0; i < g.length; i++) if (shown(g[i])) on.push(i);
    if (on.length === 1) settled = on[0]; // mid-transition (two shown) keeps the settled slide
    return settled;
  }

  function press(key) {
    if (staticGroup || scrollMode) {
      showSlide(key === 'Home' ? 0 : settled + (key === 'ArrowRight' ? 1 : -1));
      return;
    }
    var e = new KeyboardEvent('keydown', { key: key, code: key, bubbles: true, cancelable: true });
    try {
      Object.defineProperty(e, 'keyCode', { get: function () { return KEYS[key]; } });
      Object.defineProperty(e, 'which', { get: function () { return KEYS[key]; } });
    } catch (err) { /* read-only in this engine: key and code still carry it */ }
    document.dispatchEvent(e);
  }

  /* Jump: the page's #n address first; a page that reads it only at load gets Home and next
   * presses instead, bounded so a page that ignores keys cannot loop. */
  function showSlide(i) {
    var g = slides();
    if (!g) return;
    i = Math.max(0, Math.min(g.length - 1, i | 0));
    if (scrollMode) {
      settled = i;
      // The block's own scrolling column moves (a window, or an inner scroll-snap container).
      try { g[i].scrollIntoView({ block: 'start', inline: 'nearest', behavior: 'instant' }); }
      catch (e) { g[i].scrollIntoView(true); }
      return;
    }
    if (staticGroup) {
      settled = i;
      var draft = document.documentElement.hasAttribute('data-remarp-web-draft');
      g.forEach(function (el, j) {
        if (draft) el.classList.toggle('active', j === i);
        el.style.setProperty('display', j === i ? '' : 'none', 'important');
      });
      window.scrollTo(0, 0);
      return;
    }
    if (current() === i) return;
    try { location.hash = '#' + (i + 1); } catch (e) { /* sandboxed */ }
    setTimeout(function () {
      if (current() === i) return;
      press('Home');
      for (var n = 0; n < 50 * g.length && current() !== i; n++) press('ArrowRight');
    }, 50);
  }

  function text(node) {
    var box = document.createElement('div');
    box.appendChild(node.content ? node.content.cloneNode(true) : node.cloneNode(true));
    box.querySelectorAll('script,style,noscript').forEach(function (el) { el.remove(); });
    [].slice.call(box.querySelectorAll('br')).forEach(function (br) { br.replaceWith('\n'); });
    [].slice.call(box.querySelectorAll('p,li,div,h1,h2,h3,h4,h5,h6,tr,blockquote,pre'))
      .forEach(function (el) { el.append('\n'); });
    return box.textContent;
  }
  function tidy(value) {
    return String(value || '').split('\n').map(function (l) { return l.replace(/\s+/g, ' ').trim(); })
      .join('\n').replace(/\n{3,}/g, '\n\n').trim();
  }
  // Read text nodes only. Never copy a slide's markup, image data, URLs or
  // script/style contents into an assistance request.
  function plainText(root, skip) {
    var lines = [];
    var walk = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    for (var node = walk.nextNode(); node; node = walk.nextNode()) {
      var parent = node.parentElement;
      if (parent && parent.closest(skip)) continue;
      if (node.data.trim()) lines.push(node.data.trim());
    }
    return tidy(lines.join('\n'));
  }
  var nonText = 'script,style,template,noscript,textarea,iframe,object,embed,canvas,svg,math';
  window.__remarpAssistText = function () {
    var api = window.__remarpApi();
    if (!api) return null;
    var rows = [];
    var skip = nonText + ',.notes,.note[hidden],[data-remarp-note],[data-remarp-card],button';
    for (var i = 0; i < api.totalSlides; i++) {
      var slide = window.__remarpSlideAt(i);
      if (!slide) return null;
      var heading = slide.querySelector('h1,h2,h3');
      rows.push({ title: heading ? plainText(heading, skip) : '', text: plainText(slide, skip) });
    }
    return rows;
  };

  function noteText(el) {
    // Keep the original inline spacing of notes imported before assistance existed.
    if (!el.querySelector(nonText)) return tidy(el.textContent);
    var copy = el.cloneNode(true);
    copy.querySelectorAll(nonText).forEach(function (child) { child.remove(); });
    return tidy(copy.textContent);
  }
  function notesOf(slide) {
    var aside = slide.querySelector('aside.notes');
    if (aside) return noteText(aside);
    var tpl = slide.querySelector('template.notes-src, template.notes, template.note');
    if (tpl) return tidy(text(tpl));
    var data = slide.getAttribute('data-notes') || (slide.querySelector('[data-notes]') || {}).dataset;
    if (typeof data === 'string') return tidy(data);
    if (data && data.notes) return tidy(data.notes);
    var other = slide.querySelector('.notes, .note[hidden], .note[data-remarp-note]');
    return other ? noteText(other) : '';
  }
  function titleOf(slide, i) {
    var t = slide.getAttribute('data-title');
    if (!t) { var h = slide.querySelector('h1,h2,h3'); t = h ? h.textContent : ''; }
    t = tidy(t).replace(/\n/g, ' ');
    return t || '슬라이드 ' + (i + 1);
  }
  // One slide's title and note, for a published deck presented from Home (app/presenter.js).
  window.__remarpDescribe = function (slide, i) { return { title: titleOf(slide, i), notes: notesOf(slide) }; };

  // Called explicitly by the native editor. Export plain text and pixels only.
  window.__remarpPages = function () {
    var nodes = remarp() ? Array.from(document.querySelectorAll('.slide[data-remarp-id], .rp-block > .slide[data-rp-id]')) : slides();
    return nodes.map(function (node, index) {
      var copy = node.cloneNode(true);
      copy.querySelectorAll('script,style,template,.notes,aside.notes,button').forEach(function (el) { el.remove(); });
      var pictures = Array.from(node.querySelectorAll('img'));
      if (index === 0) {
        document.querySelectorAll('img.slide-logo, img.logo').forEach(function (logo) {
          if (!logo.closest('.slide')) pictures.push(logo);
        });
      }
      var images = [];
      pictures.forEach(function (image) {
        if (!image.naturalWidth || !image.naturalHeight) return;
        try {
          var canvas = document.createElement('canvas');
          var scale = Math.min(1, 1920 / Math.max(image.naturalWidth, image.naturalHeight));
          canvas.width = Math.max(1, Math.round(image.naturalWidth * scale));
          canvas.height = Math.max(1, Math.round(image.naturalHeight * scale));
          canvas.getContext('2d').drawImage(image, 0, 0, canvas.width, canvas.height);
          images.push(canvas.toDataURL('image/png').split(',')[1]);
        } catch (error) { /* unreadable cross-origin image, reported below */ }
      });
      return { lines: tidy(text(copy)).split('\n'), images: images, skipped: images.length !== pictures.length };
    });
  };

  // The slide element at index i of currentSlide's numbering, for the phone's keyword card:
  // the Remarp runtime's own list, or the slide group detected in imported HTML.
  window.__remarpSlideAt = function (i) {
    var own = remarp();
    var group = own ? own.slides : slides();
    return (group && group[i]) || null;
  };

  function makeAdapter() {
    var api = {
      // A scripted foreign deck owns its key presses, even when it exposes no step counter.
      hasNoSteps: function () { return staticGroup || scrollMode; },
      showSlide: function (i) { showSlide(i); },
      handleNavigationAction: function (a) {
        if (a === 'next' || a === 'down' || a === 'right') press('ArrowRight');
        else if (a === 'prev' || a === 'up' || a === 'left') press('ArrowLeft');
        else if (a === 'first') press('Home');
      },
      nextVisibleIndex: function (i, dir) {
        var g = slides(), j = i + (dir || 1);
        return g && j >= 0 && j < g.length ? j : -1;
      },
      hideSidebar: function () {},
      describe: function () {
        var g = slides();
        if (!g) return null;
        return g.map(function (el, i) { return { title: titleOf(el, i), notes: notesOf(el) }; });
      }
    };
    Object.defineProperty(api, 'currentSlide', { get: current });
    Object.defineProperty(api, 'totalSlides', { get: function () { var g = slides(); return g ? g.length : 0; } });
    return api;
  }

  window.__remarpApi = function () {
    var own = remarp();
    if (own) return own;
    if (!slides()) return null;
    if (!adapter && staticGroup) showSlide(0);
    return adapter || (adapter = makeAdapter());
  };

  /* Text the app may edit in the file: text nodes outside scripts, styles, templates, SVG,
   * MathML and notes, as the core's page reader (core/src/htmlpage.rs) lists them. */
  var OPAQUE = /^(SCRIPT|STYLE|TEMPLATE|NOSCRIPT|TEXTAREA|TITLE|XMP|IFRAME|NOEMBED|NOFRAMES)$/;
  function excluded(el) {
    for (; el && el !== document.body; el = el.parentElement) {
      if (el.namespaceURI !== 'http://www.w3.org/1999/xhtml' || OPAQUE.test(el.tagName)) return true;
      for (var k = 0; k < el.classList.length; k++) {
        var c = el.classList[k];
        if (c === 'notes' || c.indexOf('notes-') === 0) return true;
      }
    }
    return false;
  }
  function trim(t) { return t.replace(/^[\t\n\f\r ]+|[\t\n\f\r ]+$/g, ''); }
  function textNodes() {
    var out = [];
    if (!document.body) return out;
    var walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    for (var n = walk.nextNode(); n; n = walk.nextNode()) {
      if (!trim(n.data) || excluded(n.parentElement)) continue;
      if (out.length === 20000) return null;
      out.push(n);
    }
    return out;
  }
  function slideOf(node, g) {
    for (var i = 0; i < g.length; i++) if (g[i].contains(node)) return i;
    return -1;
  }

  /* For the app's offscreen check before opening: the slides, after one press of next proved
   * that the page moves (a slide with click steps may need several presses). It also reports
   * the page's text nodes as loaded, with their slide, and which of them the page's scripts
   * changed or removed while it moved: the app edits only text the scripts leave alone. */
  window.__remarpProbe = function () {
    return new Promise(function (resolve) {
      var waited = 0;
      (function begin() {
      if (remarp()) return resolve(null);
      lastMiss = 0;
      var api = window.__remarpApi();
      var found = api && api.describe();
      if (!found || found.length < 2) {
        // A page may still be laying out (fonts, a script that builds or scales the deck).
        if ((waited += 250) <= 2000) return setTimeout(begin, 250);
        return resolve(null);
      }
      var g = slides(), nodes = textNodes();
      var seen = (nodes || []).map(function (n) { return { node: n, data: n.data, slide: slideOf(n, g) }; });
      var touched = new Set();
      var watch = new MutationObserver(function (records) {
        records.forEach(function (r) {
          if (r.type === 'characterData') touched.add(r.target);
          [].forEach.call(r.removedNodes || [], function (n) { touched.add(n); });
        });
      });
      if (document.body) watch.observe(document.body, { characterData: true, childList: true, subtree: true });
      function report() {
        watch.takeRecords().forEach(function (r) {
          if (r.type === 'characterData') touched.add(r.target);
          [].forEach.call(r.removedNodes || [], function (n) { touched.add(n); });
        });
        watch.disconnect();
        if (!nodes) return null;
        return seen.map(function (s) {
          var changed = s.node.data !== s.data || !document.contains(s.node) || touched.has(s.node);
          if (!changed) touched.forEach(function (n) { if (n !== s.node && n.contains && n.contains(s.node)) changed = true; });
          return { slide: s.slide, text: trim(s.data), dynamic: changed };
        });
      }
      // On the last slide (an address like #20) next has nowhere to go: test with previous.
      var start = current(), tries = 0, key = start >= found.length - 1 ? 'ArrowLeft' : 'ArrowRight';
      (function attempt() {
        press(key);
        setTimeout(function () {
          if (current() !== start) {
            var texts = report();
            press('Home');
            return resolve({ slides: found, texts: texts, scroll: scrollMode });
          }
          if (++tries >= 10) { watch.disconnect(); return resolve(null); }
          attempt();
        }, 150);
      })();
      })();
    });
  };

  /* Where the shown slides are, in this view's CSS pixels, for the app's native pen: the current
   * slide of a deck, or every block of a scrolling page that is on screen. */
  window.__remarpFrames = function () {
    var own = remarp(), g, cur;
    if (own) {
      g = Array.from(document.querySelectorAll('.slide[data-remarp-id], .rp-block > .slide[data-rp-id]'));
      cur = own.currentSlide;
    } else {
      g = slides();
      cur = g ? current() : -1;
    }
    if (!g || !g.length) return null;
    var rects = [];
    for (var i = 0; i < g.length; i++) {
      if (!scrollMode && i !== cur && (own || !shown(g[i]))) continue;
      var r = g[i].getBoundingClientRect();
      if (!(r.width > 0 && r.height > 0) || r.bottom < 0 || r.top > innerHeight || r.right < 0 || r.left > innerWidth) continue;
      rects.push({ i: i, x: r.left, y: r.top, w: r.width, h: r.height });
    }
    return { current: cur, width: innerWidth, height: innerHeight, scroll: scrollMode, rects: rects };
  };
})();
