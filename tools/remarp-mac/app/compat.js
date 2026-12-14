/* Injected by the Mac app into every deck view. A Remarp deck has its own runtime `deck`; any
 * other single-page HTML deck gets an adapter with the same members the app calls. The adapter
 * never moves slides itself: it presses the keys the page already handles and jumps through the
 * page's #n address, so the page's own state (counter, click steps) stays right.
 *
 * Globals: only __remarpApi() (the Remarp `deck`, the adapter, or null) and __remarpProbe().
 */
(function () {
  'use strict';
  if (window.__remarpApi) return;

  var PREFERRED = ['slide', 'sl', 'section'];
  var KEYS = { ArrowRight: 39, ArrowLeft: 37, Home: 36 };
  var staticGroup = false;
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

  /* The slide group: siblings sharing a class token (or `section` elements), exactly one of them
   * shown, and the shown one covering at least half of the page's largest visible box. */
  function detect() {
    staticGroup = false;
    var all = document.body ? document.body.getElementsByTagName('*') : [];
    var largest = 0, i, j, k;
    for (i = 0; i < all.length; i++) {
      var a = area(all[i]);
      if (a > largest && shown(all[i])) largest = a;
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
        var on = members.filter(shown);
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
    var stack = document.querySelectorAll('main > section, body > section, .slides > section, .slide, [data-slide]');
    if (stack.length < 2 || !Array.prototype.every.call(stack, function (el) {
      return el.parentNode === stack[0].parentNode && shown(el);
    })) return null;
    staticGroup = true;
    return Array.from(stack);
  }

  function slides() {
    if (group && group.length && document.contains(group[0])) return group;
    group = null;
    var now = Date.now();
    if (now - lastMiss < 1000) return null;
    group = detect();
    if (!group) { lastMiss = now; return null; }
    var on = group.filter(shown)[0];
    settled = Math.max(0, group.indexOf(on));
    // The page marks its current slide with a class; reading that class is immune to fades and
    // to transitions WebKit pauses in a window nobody sees.
    marker = [].slice.call(on.classList).filter(function (name) {
      return group.every(function (el) { return el === on || !el.classList.contains(name); });
    });
    return group;
  }

  function current() {
    var g = slides();
    if (!g) return -1;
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
    if (staticGroup) {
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
    if (staticGroup) {
      settled = i;
      g.forEach(function (el, j) { el.style.setProperty('display', j === i ? '' : 'none', 'important'); });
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
    [].slice.call(box.querySelectorAll('br')).forEach(function (br) { br.replaceWith('\n'); });
    [].slice.call(box.querySelectorAll('p,li,div,h1,h2,h3,h4,h5,h6,tr,blockquote,pre'))
      .forEach(function (el) { el.append('\n'); });
    return box.textContent;
  }
  function tidy(value) {
    return String(value || '').split('\n').map(function (l) { return l.replace(/\s+/g, ' ').trim(); })
      .join('\n').replace(/\n{3,}/g, '\n\n').trim();
  }
  function notesOf(slide) {
    var aside = slide.querySelector('aside.notes');
    if (aside) return tidy(aside.textContent);
    var tpl = slide.querySelector('template.notes-src, template.notes');
    if (tpl) return tidy(text(tpl));
    var data = slide.getAttribute('data-notes') || (slide.querySelector('[data-notes]') || {}).dataset;
    if (typeof data === 'string') return tidy(data);
    if (data && data.notes) return tidy(data.notes);
    var other = slide.querySelector('.notes');
    return other ? tidy(other.textContent) : '';
  }
  function titleOf(slide, i) {
    var t = slide.getAttribute('data-title');
    if (!t) { var h = slide.querySelector('h1,h2,h3'); t = h ? h.textContent : ''; }
    t = tidy(t).replace(/\n/g, ' ');
    return t || '슬라이드 ' + (i + 1);
  }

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

  function makeAdapter() {
    var api = {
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

  /* For the app's offscreen check before opening: the slides, after one press of next proved
   * that the page moves (a slide with click steps may need several presses). */
  window.__remarpProbe = function () {
    return new Promise(function (resolve) {
      if (remarp()) return resolve(null);
      var api = window.__remarpApi();
      var found = api && api.describe();
      if (!found || found.length < 2) return resolve(null);
      // On the last slide (an address like #20) next has nowhere to go: test with previous.
      var start = current(), tries = 0, key = start >= found.length - 1 ? 'ArrowLeft' : 'ArrowRight';
      (function attempt() {
        press(key);
        setTimeout(function () {
          if (current() !== start) { press('Home'); return resolve({ slides: found }); }
          if (++tries >= 10) return resolve(null);
          attempt();
        }, 150);
      })();
    });
  };
})();
