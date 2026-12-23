/* Injected by the Mac app into the deck views of a presentation (audience and next slide),
 * never into the editor preview. It adds no bridge to native code.
 *
 * Stage mode: the audience window is a native borderless full-screen window, so the deck's
 * Fullscreen API never engages and its `:root:fullscreen` rules (which hide deck chrome such
 * as the sidebar tab and hidden-slide badges) never match. Stage mode copies those rules onto
 * `html.remarp-stage` and toggles that class.
 *
 * cue() and notes() reuse the deck's own presenter logic so the Mac presenter window matches
 * the HTML presenter view: the step cue under the arrows and the rich notes with ↓ marks.
 */
(function () {
  'use strict';
  if (window.__remarpPresenter) return;

  var FULLSCREEN = /(:root|html)(?::fullscreen|:-webkit-full-screen)/g;
  var seen = new WeakSet();

  function mirror(owner) {
    var rules;
    try { rules = owner.cssRules; } catch (e) { return; } // a sheet the page cannot read
    if (!rules) return;
    var added = [];
    for (var i = 0; i < rules.length; i++) {
      var rule = rules[i];
      if (typeof rule.selectorText === 'string') {
        FULLSCREEN.lastIndex = 0;
        if (FULLSCREEN.test(rule.selectorText)) added.push(rule.cssText.replace(FULLSCREEN, '$1.remarp-stage'));
      } else if (rule.cssRules) {
        mirror(rule); // @media, @supports
      }
    }
    added.forEach(function (text) {
      try { owner.insertRule(text, owner.cssRules.length); } catch (e) { /* a selector this engine rejects */ }
    });
  }

  function scan() {
    var sheets = document.styleSheets;
    for (var i = 0; i < sheets.length; i++) {
      if (!seen.has(sheets[i])) { seen.add(sheets[i]); mirror(sheets[i]); }
    }
  }

  // An element with id="deck" also makes `deck` defined; only the Remarp runtime has showSlide.
  function framework() { return typeof deck !== 'undefined' && deck && typeof deck.showSlide === 'function' ? deck : null; } // eslint-disable-line no-undef

  // Chrome with no fullscreen rule of its own: the keyboard hint strip.
  var chrome = document.createElement('style');
  chrome.textContent = 'html.remarp-stage .nav-hint { display: none !important; }';
  (document.head || document.documentElement).appendChild(chrome);

  var staged = false;
  function stage(value) {
    staged = value === undefined ? !staged : !!value;
    scan();
    document.documentElement.classList.toggle('remarp-stage', staged);
    var fw = framework();
    if (fw && staged && fw.hideSidebar) fw.hideSidebar();
    if (fw && fw.updateDeckScale) fw.updateDeckScale();
    return staged;
  }

  // Decks may add stylesheets after load (workshop assets inject <link> from script).
  document.addEventListener('load', function (e) {
    if (e.target && e.target.sheet) scan();
  }, true);
  if (document.head) new MutationObserver(scan).observe(document.head, { childList: true });

  // Only counts enter the deck. Private cards and notes stay in the native app.
  var counts = [], cueIndex = -1, cueStep = 0;
  function setCueCounts(values) {
    counts = values;
    resetCue();
  }
  function resetCue() {
    cueIndex = -1;
    cueStep = 0;
  }
  function extraSteps(api) {
    var i = api.currentSlide;
    if (cueIndex !== i) { cueIndex = i; cueStep = 0; }
    var count = counts[i];
    if (!(count > 1)) return 0;
    if (typeof api.getStepInfo === 'function') {
      var info = api.getStepInfo();
      return info && info.kind === 'none' ? count - 1 : 0;
    }
    return api.hasNoSteps && api.hasNoSteps() ? count - 1 : 0;
  }
  function navigate(api, action) {
    if (!counts.length) return api.handleNavigationAction(action);
    var limit = extraSteps(api);
    if (limit && action === 'down' && cueStep < limit) { cueStep++; return; }
    if (limit && action === 'up' && cueStep > 0) { cueStep--; return; }
    api.handleNavigationAction(action);
    if (api.currentSlide !== cueIndex) cueStep = 0;
  }
  function cue() {
    if (counts.length) {
      var api = window.__remarpApi();
      var limit = api && extraSteps(api);
      if (limit) {
        return { step: cueStep, more: cueStep < limit,
                 text: '발표 큐 ' + (cueStep + 1) + '/' + (limit + 1) +
                       (cueStep < limit ? ' · ↓ 다음 큐' : ' · ↓ 다음 슬라이드') };
      }
    }
    var fw = framework();
    if (!fw) return null;
    var lang = document.documentElement.lang || '';
    if (fw.getStepInfo && typeof stepCueText === 'function') { // eslint-disable-line no-undef
      var info = fw.getStepInfo();
      return { text: stepCueText(info, lang), more: !!(info && info.more && info.kind !== 'none'), // eslint-disable-line no-undef
               step: info && Number.isFinite(info.cur) ? info.cur : (info && info.kind === 'none' ? 0 : null) };
    }
    // Older framework builds: the same reading as the workshop presenter-notes cueFor().
    var ko = /^ko/i.test(lang), i = fw.currentSlide;
    var fr = fw.fragmentState && fw.fragmentState[i];
    if (fr && fr.fragments && fr.fragments.length && fr.currentIndex < fr.fragments.length - 1) {
      var at = (fr.currentIndex + 1) + '/' + fr.fragments.length;
      return { more: true, step: fr.currentIndex + 1, text: ko ? '→ 다음 항목 있음 (' + at + ')' : '→ more items (' + at + ')' };
    }
    var act = fw.slideActions && fw.slideActions[i];
    if (act && typeof act.state === 'function') {
      var st = null;
      try { st = act.state(); } catch (e) { st = null; }
      if (st && st.total >= 1) {
        if (st.cur < st.total) {
          return { more: true, step: st.cur, text: ko ? '↓ 다음 단계 있음 (지금 ' + st.cur + '/' + st.total + ')'
                                        : '↓ more steps (now ' + st.cur + '/' + st.total + ')' };
        }
        return { more: false, step: st.total, text: ko ? '✓ 마지막 단계 (' + st.total + '/' + st.total + '), 누르면 다음 슬라이드'
                                       : '✓ last step (' + st.total + '/' + st.total + '), the next press moves on' };
      }
    } else if (act && act.down) {
      return { more: true, step: null, text: ko ? '↓ 이 장에 단계가 있음' : '↓ this slide has steps' };
    }
    var done = fr && fr.fragments && fr.fragments.length ? fr.currentIndex + 1 : 0;
    return { more: false, step: done, text: ko ? '✓ 단계 없음, 누르면 다음 슬라이드' : '✓ no steps, the next press moves on' };
  }

  /* The phone's keyword card. Only presenter markup counts: <template class="card"> (never
   * rendered) or an element marked data-remarp-card. A layout .card belongs to the audience, shown
   * or hidden by tabs, fragments, [hidden] or CSS, and never reaches the phone.
   * A card with data-step="n" is the cue for step n (↓ presses on this slide). A card without it is
   * the slide's: its ↓-separated phrases go one per step and the last one stays.
   * Returns the step's own card, else the slide card's phrase, else the latest earlier step card;
   * null when no card applies, so the phone shows the notes. Never throws. */
  function deckSlide(index) {
    var fw = framework();
    if (fw) return fw.slides ? fw.slides[index] || null : null; // the array currentSlide indexes
    return window.__remarpSlideAt ? window.__remarpSlideAt(index) || null : null;
  }
  function cardText(value) {
    return String(value || '').split('\n').map(function (line) { return line.replace(/\s+/g, ' ').trim(); })
      .filter(Boolean).join('\n');
  }
  function phoneCard(index, step) {
    try {
      var slide = deckSlide(index);
      if (!slide || !slide.querySelectorAll) return null;
      var at = Number.isInteger(step) && step > 0 ? step : 0;
      var exact = '', own = null, prior = '', priorStep = -1;
      Array.prototype.forEach.call(slide.querySelectorAll('template.card, [data-remarp-card]'), function (el) {
        var raw = (el.content || el).textContent;
        if (!el.hasAttribute('data-step')) {
          if (own === null && cardText(raw)) own = raw;
          return;
        }
        var n = Number(el.getAttribute('data-step'));
        var value = cardText(raw);
        if (!value || !Number.isInteger(n) || n < 0) return;
        if (n === at && !exact) exact = value;
        if (n < at && n > priorStep) { prior = value; priorStep = n; }
      });
      if (exact) return exact;
      if (own !== null) {
        var pieces = own.split('↓').map(cardText);
        for (var i = Math.min(at, pieces.length - 1); i >= 0; i--) if (pieces[i]) return pieces[i];
      }
      return prior || null;
    } catch (e) {
      return null;
    }
  }

  // The deck's renderer escapes the note text first, then adds its own markup.
  function notes(text) {
    var PV = window.PresenterView || (typeof PresenterView !== 'undefined' ? PresenterView : null); // eslint-disable-line no-undef
    if (!text || !PV || !PV.prototype || typeof PV.prototype.renderRichNotes !== 'function') return null;
    try {
      var fw = framework();
      var html = PV.prototype.renderRichNotes.call((fw && fw.presenterView) || { framework: fw }, text);
      return typeof html === 'string' ? html : null;
    } catch (e) {
      return null;
    }
  }

  /* Pen: the presenter draws on the slide preview and the deck's own DeckPen controller
   * inks the audience slide. x and y arrive as 0..1 of this view's viewport (the preview is a
   * snapshot of it); the pen model wants 0..1 of the slide box. */
  var PEN_SIZES = { 1: 4, 2: 8, 3: 16 };
  function penController() { return (window.DeckPen && window.DeckPen.controller) || null; }
  function penState(c) {
    return { active: !!c.active, mode: c.model.mode, color: c.model.effectiveColor(),
             palette: (window.DeckPen.PALETTE || []).slice() };
  }
  function announce(c) { c.setLens(c.lens.x, c.lens.y, false); } // notifies listeners and redraws
  function slidePoint(c, fx, fy) {
    var deckEl = c.deckElement ? c.deckElement() : null;
    if (!deckEl) return null;
    var r = deckEl.getBoundingClientRect();
    if (!(r.width > 0 && r.height > 0)) return null;
    return { x: (fx * window.innerWidth - r.left) / r.width, y: (fy * window.innerHeight - r.top) / r.height,
             aspect: r.width / r.height };
  }
  function pen(action, a, b) {
    var c = penController();
    // No deck pen once the page has loaded: the app uses its own. Still loading: try again.
    if (!c) return document.readyState === 'complete' ? { none: true } : null;
    var m = c.model, slide = c.currentSlide();
    switch (action) {
      case 'mode':
        m.end(); m.setMode(a);
        if (c.active) announce(c); else c.setActive(true);
        break;
      case 'color': m.setColor(a); announce(c); break;
      case 'clear': m.end(); m.clear(slide); c.redraw(); break;
      case 'off': c.setActive(false); break;
      case 'down': case 'move': case 'up': {
        if (!c.active) break;
        var p = slidePoint(c, a, b);
        if (!p) break;
        if (m.mode === 'magnifier') { c.setLens(p.x, p.y, action !== 'up'); break; }
        if (action === 'up') m.end();
        else if (m.mode === 'eraser') m.eraseAt(slide, p.x, p.y, (PEN_SIZES[m.size] || 8) * 2 / 1080, p.aspect);
        else if (action === 'down') m.begin(slide, p.x, p.y);
        else m.extend(p.x, p.y);
        c.redraw(); c.schedule();
        break;
      }
    }
    return penState(c);
  }

  /* The next-slide preview is a live deck, so a jump the presenter makes in it (slide list,
   * search, sidebar, Home and End, a page's own keys) would move the preview alone. preview()
   * keeps such a jump for the app, which reads it with takeJump() and moves the audience.
   * follow() is the app's own move of the preview. Only a real click or key press counts: a
   * deck that advances by itself never drives the audience. */
  var INPUT = /^(click|key|mouse|pointer|touch)/;
  var JUMP_MS = 1500; // how long after the input a page may start to move
  var blocks = null;  // the block pages of a combined viewer
  var previewing = false, jump = null, touched = null, followed = 0, shown = -1;
  function preview() {
    if (previewing) return;
    previewing = true;
    (blocks || [{ page: window, offset: 0 }]).forEach(function (block) {
      var page = block.page;
      page.addEventListener('click', touch, true);
      page.addEventListener('keydown', touch, true);
      var fw = page.__remarpApi && page.__remarpApi();
      if (!fw || typeof fw.goTo !== 'function') return;
      var goTo = fw.goTo;
      fw.goTo = function (index) {
        var e = page.event;
        if (!e || !e.isTrusted || !INPUT.test(e.type)) return goTo.call(fw, index);
        jump = block.offset + index;
      };
    });
  }
  // A page that moves without goTo is noticed by its slide changing after the input.
  function touch(e) {
    if (!e.isTrusted) return;
    var api = window.__remarpApi();
    if (!api) return;
    // Just after follow() the page may still be on its way to the slide the app asked for.
    var at = Date.now() - followed < 300 ? shown : api.currentSlide;
    if (touched && touched.at !== at) return; // already moving
    var control = e.target.closest && e.target.closest('a, button, input, [role], [onclick]');
    touched = { at: at, time: Date.now(), turn: e.type === 'click' && !control, seen: null };
  }
  function takeJump() {
    var to = jump;
    jump = null;
    if (to !== null) { touched = null; return to; }
    var api = window.__remarpApi();
    if (!touched || !api) return null;
    var at = api.currentSlide;
    if (at === touched.at) {
      if (Date.now() - touched.time > JUMP_MS) touched = null;
      return null;
    }
    if (at !== touched.seen) { touched.seen = at; return null; } // still scrolling, perhaps
    // A click that only turns the page means the slide that was clicked, not the one after it.
    to = touched.turn && at === touched.at + 1 ? touched.at : at;
    touched = null;
    return to;
  }
  function follow(api, index) {
    jump = touched = null;
    followed = Date.now();
    shown = index;
    api.showSlide(index, false);
  }

  // The native app resolves access before loading a viewer or a local block index.
  // Its keyword cards stay off. Its notes reach the app through speaker() alone: the presenter
  // window shows them and a paired phone gets them, never the audience page.
  async function prepareViewer(links) {
    window.__remarpPresenter.phoneCard = () => null;
    // Read from the running page, so a note has the index the runtime gives its slide.
    function describe(page, api, slides) {
      const authored = api.presenterNotes; // 1-based: text, or { text, timing }
      return Array.from(slides, (slide, i) => {
        const row = page.__remarpDescribe(slide, i);
        if (authored) {
          const note = authored[i + 1];
          row.notes = String((note && typeof note === 'object' ? note.text || note.notes : note) || '').trim();
        }
        return row;
      });
    }
    function preparePage(page) {
      const doc = page.document;
      if (doc.querySelector('#gate-form, input[type=password]')) throw Error('Customer authentication required');
      const slides = doc.querySelectorAll('body .slide-deck .slide, html[data-rp-web-slides="1"] body > section');
      if (!slides.length) throw Error('Missing slides');
      const style = doc.createElement('style');
      style.textContent = 'aside.notes,.presenter-notes,.speaker-notes,[data-remarp-card]{display:none!important}';
      doc.head.appendChild(style);
      let api = page.__remarpApi();
      if (!api && slides.length === 1) {
        api = { currentSlide: 0, totalSlides: 1, nextVisibleIndex: (from, step) => from + step === 0 ? 0 : -1,
                showSlide() {}, hideSidebar() {}, handleNavigationAction() {} };
        page.__remarpApi = () => api;
      }
      if (!api || api.totalSlides !== slides.length || typeof api.handleNavigationAction !== 'function' ||
          typeof api.nextVisibleIndex !== 'function') throw Error('Unsupported viewer');
      page.__remarpPresenter.speaker = () => describe(page, api, slides);
      api.showSlide(Math.max(0, api.nextVisibleIndex(-1, 1)), false); // not a hidden first slide
      page.__remarpPresenter.stage(true);
      return api;
    }
    if (!links.length) return [preparePage(window).totalSlides];

    // Keep each block's runtime, styles and relative assets in its original document.
    // Swift has checked the links and permits only these frame destinations.
    document.body.replaceChildren();
    blocks = await Promise.all(links.map(src => new Promise((resolve, reject) => {
      const frame = document.createElement('iframe');
      frame.setAttribute('data-remarp-local-block', '');
      frame.style.cssText = 'position:fixed;inset:0;width:100%;height:100%;border:0;visibility:hidden';
      frame.onload = () => {
        try {
          const page = frame.contentWindow;
          if (page.location.href.split('#')[0] !== src) throw Error('Block changed address');
          resolve({frame, page, api: preparePage(page)});
        } catch (error) { reject(error); }
      };
      frame.src = src;
      document.body.appendChild(frame);
    })));
    let total = 0;
    let active = blocks[0];
    for (const block of blocks) {
      block.offset = total;
      total += block.api.totalSlides;
    }
    function showSlide(index) {
      const target = blocks.find(b => index >= b.offset && index < b.offset + b.api.totalSlides);
      if (!target) return;
      active.frame.style.visibility = 'hidden';
      active = target;
      active.frame.style.visibility = 'visible';
      active.api.showSlide(index - active.offset, false);
    }
    function nextVisibleIndex(index, direction) {
      const step = direction > 0 ? 1 : -1;
      // Block by block: one whose remaining slides are all hidden is passed over.
      for (let i = step > 0 ? 0 : blocks.length - 1; blocks[i]; i += step) {
        const { api, offset } = blocks[i];
        const from = Math.min(Math.max(index - offset, -1), api.totalSlides);
        const local = api.nextVisibleIndex(from, step);
        if (local >= 0) return offset + local;
      }
      return -1;
    }
    const combined = {
      get totalSlides() { return total; },
      get currentSlide() { return active.offset + active.api.currentSlide; },
      get transitioning() { return active.api.transitioning; },
      hideSidebar() { active.api.hideSidebar(); },
      showSlide, nextVisibleIndex,
      handleNavigationAction(action) {
        const direction = action === 'next' || action === 'down' ? 1 : -1;
        const api = active.api;
        if (api.nextVisibleIndex(api.currentSlide, direction) >= 0 || api.transitioning) {
          return api.handleNavigationAction(action);
        }
        // The framework calls next/prev only after it exhausts a slide's steps.
        const method = direction > 0 ? 'next' : 'prev';
        const move = () => showSlide(nextVisibleIndex(combined.currentSlide, direction));
        const original = api[method];
        if (!original) return move();
        api[method] = move;
        try { api.handleNavigationAction(action); } finally { api[method] = original; }
      }
    };
    window.__remarpApi = () => combined;
    window.__remarpPresenter.cue = () => active.page.__remarpPresenter.cue();
    window.__remarpPresenter.stage = value => active.page.__remarpPresenter.stage(value);
    window.__remarpPresenter.notes = text => active.page.__remarpPresenter.notes(text);
    window.__remarpPresenter.speaker = () => blocks.flatMap(block => block.page.__remarpPresenter.speaker());
    showSlide(Math.max(0, nextVisibleIndex(-1, 1)));
    return blocks.map(block => block.api.totalSlides);
  }

  window.__remarpPresenter = {
    prepareViewer, stage: stage, cue: cue, notes: notes, pen: pen, phoneCard: phoneCard,
    resetCue: resetCue, setCueCounts: setCueCounts, navigate: navigate,
    preview: preview, takeJump: takeJump, follow: follow
  };
})();
