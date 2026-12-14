/**
 * Reactive Presentation - Slide Navigation Framework
 * Keyboard (←→, Space, F, Esc) + button navigation, progress bar, slide transitions
 */
const EYE_SVG = '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M1 12s4-7 11-7 11 7 11 7-4 7-11 7S1 12 1 12z"/><circle cx="12" cy="12" r="3"/></svg>';
const EYE_OFF_SVG = '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M17.94 17.94A10.9 10.9 0 0 1 12 19C5 19 1 12 1 12a18.5 18.5 0 0 1 5.06-5.94M9.9 4.24A9.1 9.1 0 0 1 12 4c7 0 11 8 11 8a18.5 18.5 0 0 1-2.16 3.19M1 1l22 22"/></svg>';

// v4: configured by <meta name="rp:*"> and <html data-rp-modules>, read in init().
// remarp-start.js constructs the one instance in <head> and runs init() once the DOM is parsed.
const RP_MODULES = ['detail', 'nav', 'pen'];

class SlideFramework {
  constructor() {
    this.currentSlide = 0;
    this.slides = [];
    this.totalSlides = 0;
    this.transitioning = false;
    this.initialized = false;
    this.footer = null;
    this.header = null;
    this.logoSrc = null;
    // Logo shown on dark slides (white/light logo). Falls back to logoSrc when unset.
    this.logoDarkSrc = null;
    this.presenterNotes = {};
    this.presenterView = null;
    // Remarp.onSlide registrations keyed by slide element (an array each, in registration
    // order), so they follow the slide when it moves.
    this.slideScripts = new WeakMap();
    this.enteredSlide = null;
    // #toc table of contents and timeline.
    this.toc = null;
    this.tocOpen = false;
    this.tocReturnFocus = null;
    // Registered at construction, before any module's window listener.
    this.bindTocKeys();
    this.pagination = false;
    this.modules = new Set();
    // Pen mode options (deck-pen.js).
    this.pen = { fadeMs: 3000, audienceBadge: true };
    // Fragment system
    this.fragmentState = {};  // { slideIndex: { fragments: [], currentIndex: -1 } }
    // Overview mode
    this.overviewMode = false;
    // Sidebar
    this.sidebarEnabled = true;
    this.sidebarVisible = false;
    this.sidebarWasVisible = false; // track state across fullscreen
    this.sidebar = null;
    // Custom key mappings
    this.keyMappings = {};
    // Runtime hide overrides keyed by slide id: { [id]: true|false }. Beats data-hidden.
    this.hiddenOverrides = {};
    // Presenter-edited speaker notes keyed by slide id: { [id]: string }. Beats the authored note.
    this.noteOverrides = {};
  }

  // <meta name="rp:<name>" content>, or null when absent.
  readMeta(name) {
    const el = document.querySelector('meta[name="rp:' + name + '"]');
    return el ? el.getAttribute('content') : null;
  }

  readConfig() {
    const flag = (name, fallback) => {
      const v = (this.readMeta(name) || '').trim().toLowerCase();
      return v === 'true' ? true : (v === 'false' ? false : fallback);
    };
    this.footer = this.readMeta('footer') || null;
    // Stored only: the framework has never rendered a header option.
    this.header = this.readMeta('header') || null;
    this.logoSrc = this.readMeta('logo') || null;
    this.logoDarkSrc = this.readMeta('logo-dark') || null;
    this.pagination = flag('pagination', false);
    this.sidebarEnabled = flag('sidebar', true);
    const keys = this.readMeta('keys');
    if (keys) {
      try {
        const parsed = JSON.parse(keys);
        if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) this.keyMappings = parsed;
      } catch (e) { console.warn('rp:keys is not a JSON object'); }
    } else if (window.__remarpKeys && typeof window.__remarpKeys === 'object') {
      this.keyMappings = window.__remarpKeys;
    }
    const named = (document.documentElement.getAttribute('data-rp-modules') || '').split(/\s+/);
    this.modules = new Set(RP_MODULES.filter(name => named.indexOf(name) >= 0));
    if (!flag('pen', true)) this.modules.delete('pen');
  }

  // Speaker notes: <aside class="notes"> (v1), else <template class="notes">. Keys are 1-based.
  harvestNotes() {
    this.slides.forEach((slide, idx) => {
      const aside = slide.querySelector(':scope > aside.notes');
      const tpl = aside ? null : slide.querySelector('template.notes');
      const source = aside || tpl;
      if (!source) return;
      const text = aside ? this.noteText(aside) : tpl.content.textContent.trim();
      if (!text) return;
      const timing = source.dataset.timing || null;
      this.presenterNotes[idx + 1] = timing ? { text: text, timing: timing } : text;
    });
  }

  // aside.notes as text: a newline at each p and li boundary and at br, runs collapsed.
  // A note without p, li or br is exactly textContent.trim().
  noteText(aside) {
    if (!aside.querySelector('p, li, br')) return aside.textContent.trim();
    let out = '';
    const walk = node => node.childNodes.forEach(n => {
      if (n.nodeType === Node.TEXT_NODE) { out += n.data; return; }
      if (n.nodeType !== Node.ELEMENT_NODE) return;
      if (n.tagName === 'BR') { out += '\n'; return; }
      const block = n.tagName === 'P' || n.tagName === 'LI';
      if (block) out += '\n';
      walk(n);
      if (block) out += '\n';
    });
    walk(aside);
    return out.replace(/[ \t]*\n\s*/g, '\n').trim();
  }

  init() {
    if (this.initialized) return;
    this.initialized = true;
    if (typeof window.refreshThemeColors === 'function') window.refreshThemeColors();
    this.slides = Array.from(document.querySelectorAll(
      '.slide-deck > .slide, .slide-deck > .rp-block > .slide'));
    this.totalSlides = this.slides.length;
    if (this.totalSlides === 0) return;

    this.readConfig();
    // Before createSidebar() copies slide markup.
    this.harvestNotes();
    if (window.Remarp && typeof window.Remarp._takePending === 'function') {
      window.Remarp._takePending().forEach(r => this.bindSlideScript(r.target, r.handlers));
    }

    // Read theme config
    if (window.__remarpTheme) {
      if (!this.footer && window.__remarpTheme.footer) this.footer = window.__remarpTheme.footer;
      if (window.__remarpTheme.pagination !== undefined) this.pagination = window.__remarpTheme.pagination;
    }

    this.loadHiddenOverrides();
    this.loadNoteOverrides();
    this.loadTheme();
    this.createProgressBar();
    if (!this.pagination) this.createSlideCounter();
    this.createNavHint();
    if (this.pagination) this.createSlideNumber();
    this.createRefContainer();
    if (this.sidebarEnabled) {
      this.createSidebar();
      // The stored theme was applied before the thumbnails existed.
      this.applyTheme(this.isDarkTheme());
      this.bindSidebarFullscreen();
      if (!document.fullscreenElement) {
        this.showSidebar();
      }
    }
    // The overlay drops every module not named; with none named it binds nothing.
    if (window.DeckOverlay) window.DeckOverlay.init(this, this.modules);
    this.bindEscapeLock();
    this.bindKeys();
    this.bindTouch();
    this.bindStepClicks();
    const address = this.resolveAddress();
    // Without an address, never open on a hidden slide. A supplied address that did not
    // resolve opens slide 1, as its warning says, even when slide 1 is hidden.
    if (!address.supplied && this.isHidden(this.currentSlide)) {
      const first = this.nextVisibleIndex(-1, 1);
      if (first !== -1) this.currentSlide = first;
    }
    this.bindDeckScale();
    if (this.footer) this.createFooter();
    if (this.logoSrc) this.createLogo();
    this.positionNavHint();
    this.initFragments(this.currentSlide);
    this.applyHiddenState();
    // Before showSlide, which would otherwise replace #toc with the slide number.
    if (address.toc) this.openToc();
    this.showSlide(this.currentSlide, false);
    if (window.ReactiveFit) {
      window.ReactiveFit.fitAll();
      if (document.fonts && document.fonts.ready) {
        document.fonts.ready.then(() => window.ReactiveFit.fitAll({ force: true }));
      }
    }
  }

  // Fragment system methods
  initFragments(slideIndex) {
    const slide = this.slides[slideIndex];
    if (!slide) return;

    const fragments = Array.from(slide.querySelectorAll('.fragment'));
    // Sort by data-fragment-index if present, otherwise use DOM order
    fragments.sort((a, b) => {
      const aIdx = parseInt(a.dataset.fragmentIndex, 10) || 0;
      const bIdx = parseInt(b.dataset.fragmentIndex, 10) || 0;
      return aIdx - bIdx;
    });

    this.fragmentState[slideIndex] = {
      fragments: fragments,
      currentIndex: -1
    };
  }

  revealNextFragment() {
    const state = this.fragmentState[this.currentSlide];
    if (!state || state.fragments.length === 0) return false;

    if (state.currentIndex < state.fragments.length - 1) {
      state.currentIndex++;
      const fragment = state.fragments[state.currentIndex];
      const targetIndex = fragment.dataset.fragmentIndex;
      fragment.classList.add('visible');
      // Reveal all fragments sharing the same index
      while (state.currentIndex + 1 < state.fragments.length) {
        const next = state.fragments[state.currentIndex + 1];
        if (next.dataset.fragmentIndex === targetIndex) {
          state.currentIndex++;
          next.classList.add('visible');
        } else { break; }
      }
      this._emitStepChange(this.currentSlide);
      return true; // Fragment revealed, don't advance slide
    }
    return false; // All fragments revealed, can advance slide
  }

  revealPrevFragment() {
    const state = this.fragmentState[this.currentSlide];
    if (!state || state.fragments.length === 0) return false;

    if (state.currentIndex >= 0) {
      const fragment = state.fragments[state.currentIndex];
      const targetIndex = fragment.dataset.fragmentIndex;
      fragment.classList.remove('visible');
      // Hide all fragments sharing the same index (backwards)
      while (state.currentIndex - 1 >= 0) {
        const prev = state.fragments[state.currentIndex - 1];
        if (prev.dataset.fragmentIndex === targetIndex) {
          state.currentIndex--;
          prev.classList.remove('visible');
        } else { break; }
      }
      state.currentIndex--;
      this._emitStepChange(this.currentSlide);
      return true; // Fragment hidden, don't go back slide
    }
    return false; // No fragments to hide, can go back slide
  }

  resetFragments(slideIndex) {
    const state = this.fragmentState[slideIndex];
    if (!state) return;

    state.fragments.forEach(f => f.classList.remove('visible'));
    state.currentIndex = -1;
  }

  hasUnrevealedFragments() {
    const state = this.fragmentState[this.currentSlide];
    if (!state || state.fragments.length === 0) return false;
    return state.currentIndex < state.fragments.length - 1;
  }

  // Overview mode methods
  toggleOverview() {
    this.overviewMode = !this.overviewMode;
    const deck = this.getDeck();
    if (!deck) return;

    if (this.overviewMode) {
      deck.classList.add('overview-mode');
      this.slides.forEach((slide, idx) => {
        slide.classList.add('overview-visible');
        slide.classList.toggle('current', idx === this.currentSlide);
        slide.onclick = () => {
          this.goTo(idx);
          this.toggleOverview();
        };
      });
    } else {
      deck.classList.remove('overview-mode');
      this.slides.forEach(slide => {
        slide.classList.remove('overview-visible', 'current');
        slide.onclick = null;
      });
      this.showSlide(this.currentSlide, false);
      this.updateDeckScale(); // overview is height:auto — rescale to the restored canvas
    }
  }

  // Sidebar methods
  createSidebar() {
    const sidebar = document.createElement('div');
    sidebar.className = 'slide-sidebar';

    this.slides.forEach((slide, idx) => {
      const thumb = document.createElement('div');
      thumb.className = 'sidebar-thumb';
      thumb.dataset.index = idx;

      const content = document.createElement('div');
      content.className = 'sidebar-thumb-content';
      content.innerHTML = slide.innerHTML;
      // The clone sits BEFORE the deck (sidebar is prepended to body), so duplicated ids
      // would make getElementById() return the thumbnail copy instead of the live slide.
      // Edit IDs too: a lookup by data-rp-id must find the live slide's element only.
      content.querySelectorAll('[id], [data-rp-id]').forEach(el => {
        el.removeAttribute('id');
        el.removeAttribute('data-rp-id');
      });
      // Emptied, not removed, so the copy keeps the live slide's child structure.
      content.querySelectorAll('aside.notes').forEach(aside => { aside.textContent = ''; });
      // Carry the slide's theme scope so a dark slide renders dark in its thumbnail too.
      ['theme-dark', 'theme-light'].forEach(c => {
        if (slide.classList.contains(c)) content.classList.add(c);
      });

      // Calculate scale after layout: thumbWidth / 1920
      // Use a fixed approximation; actual width is ~196px (220 - 2*10 padding - 2*2 border)
      const thumbWidth = 196;
      const scale = thumbWidth / 1920;
      content.style.transform = `scale(${scale})`;

      const number = document.createElement('span');
      number.className = 'sidebar-thumb-number';
      number.textContent = idx + 1;

      // Eye toggle: hide/unhide this slide from sequential navigation.
      const eye = document.createElement('button');
      eye.type = 'button';
      eye.className = 'sidebar-thumb-hide';
      eye.addEventListener('click', (ev) => {
        ev.stopPropagation(); // do not also navigate to the slide
        this.toggleHidden(idx);
      });

      thumb.appendChild(content);
      thumb.appendChild(number);
      thumb.appendChild(eye);
      thumb.addEventListener('click', () => this.goTo(idx));
      sidebar.appendChild(thumb);
    });

    document.body.prepend(sidebar);
    this.sidebar = sidebar;
  }

  toggleSidebar() {
    if (this.sidebarVisible) {
      this.hideSidebar();
    } else {
      this.showSidebar();
    }
  }

  showSidebar() {
    if (!this.sidebar) return;
    document.body.classList.add('sidebar-visible');
    this.sidebarVisible = true;
    this.updateSidebarHighlight(this.currentSlide);
    this.updateDeckScale();
  }

  hideSidebar() {
    if (!this.sidebar) return;
    document.body.classList.remove('sidebar-visible');
    this.sidebarVisible = false;
    this.updateDeckScale();
  }

  updateSidebarHighlight(index) {
    if (!this.sidebar) return;
    const thumbs = this.sidebar.querySelectorAll('.sidebar-thumb');
    thumbs.forEach(t => t.classList.remove('active'));
    if (thumbs[index]) {
      thumbs[index].classList.add('active');
      thumbs[index].scrollIntoView({ block: 'nearest', behavior: 'smooth' });
    }
  }

  bindSidebarFullscreen() {
    document.addEventListener('fullscreenchange', () => {
      if (document.fullscreenElement) {
        // Entering fullscreen — remember state and hide
        this.sidebarWasVisible = this.sidebarVisible;
        this.hideSidebar();
      } else {
        // Exiting fullscreen — restore previous state
        if (this.sidebarWasVisible) {
          this.showSidebar();
        }
      }
    });
  }

  // While the page is fullscreen through the Fullscreen API, ask the browser to
  // deliver Escape to the page (Chromium Keyboard Lock) so pen mode and overview
  // can consume it before the browser leaves fullscreen. Browsers without the
  // API behave as before. Holding Esc still exits fullscreen at the browser level.
  bindEscapeLock() {
    if (this.escapeLockBound) return;
    this.escapeLockBound = true;
    const kb = () => {
      try { return navigator.keyboard || null; } catch (e) { return null; }
    };
    const unlock = () => {
      try {
        const k = kb();
        if (k && typeof k.unlock === 'function') k.unlock();
      } catch (e) { /* unlock is best effort */ }
    };
    document.addEventListener('fullscreenchange', () => {
      if (!document.fullscreenElement) { unlock(); return; }
      try {
        const k = kb();
        if (k && typeof k.lock === 'function') {
          const p = k.lock(['Escape']);
          if (p && typeof p.catch === 'function') p.catch(() => {});
        }
      } catch (e) { /* lock is best effort */ }
    });
    window.addEventListener('pagehide', unlock);
  }

  // Get action for a key (supports custom mappings)
  // Korean, Japanese and other non-Latin input methods report the composed character
  // (KeyN -> 'ㅜ') or 'Process' instead of the letter, so N/T/F/G/S/H did nothing.
  // Fall back to the physical key only then; Latin layouts (Dvorak, AZERTY) keep their letters.
  getKeyAction(key, code) {
    const action = this.lookupKeyAction(key);
    if (action || !code) return action;
    const m = /^Key([A-Z])$/.exec(code);
    const nonLatin = key === 'Process' || key === 'Unidentified' || /[^\x00-\x7F]/.test(key || '');
    return m && nonLatin ? this.lookupKeyAction(m[1].toLowerCase()) : null;
  }

  lookupKeyAction(key) {
    // Check custom mappings first
    if (this.keyMappings[key]) {
      return this.keyMappings[key];
    }
    // Default mappings
    const defaults = {
      'ArrowRight': 'next',
      ' ': 'next',
      'PageDown': 'next',
      'ArrowLeft': 'prev',
      'PageUp': 'prev',
      'ArrowDown': 'down',
      'ArrowUp': 'up',
      'Home': 'first',
      'End': 'last',
      'n': 'presenter',
      'N': 'presenter',
      'f': 'fullscreen',
      'F': 'fullscreen',
      'g': 'overview',
      'G': 'overview',
      's': 'sidebar',
      'S': 'sidebar',
      'h': 'hide',
      'H': 'hide',
      't': 'theme',
      'T': 'theme',
      'Escape': 'escape'
    };
    return defaults[key] || null;
  }

  getDeck() {
    return document.querySelector('.slide-deck');
  }

  // Fixed design-canvas scaling: the deck is a fixed 1920x1080 (ratio-derived)
  // box; scale it as one unit so type, px coordinates and canvases all shrink
  // proportionally. Pairs with the .slide-deck transform in theme.css.
  updateDeckScale() {
    const deck = this.getDeck();
    if (!deck) return;
    const sidebarPad = (this.sidebarVisible && !document.fullscreenElement) ? 220 : 0;
    const availW = window.innerWidth - sidebarPad;
    const availH = window.innerHeight;
    // offsetWidth/Height are layout size, unaffected by the transform itself
    const w = deck.offsetWidth || 1920;
    const h = deck.offsetHeight || 1080;
    deck.style.setProperty('--deck-scale', Math.min(availW / w, availH / h));
  }

  bindDeckScale() {
    this.updateDeckScale();
    window.addEventListener('resize', () => this.updateDeckScale());
    document.addEventListener('fullscreenchange', () => this.updateDeckScale());
  }

  // Framework chrome (logo, footer, slide number, refs) yields only to a full-bleed visual:
  // the slide (or an element in it) carries data-hide-chrome or .full-bleed, or one <img>
  // covers at least FULL_BLEED_AREA of the slide. Inline images — service icons, a diagram
  // or screenshot in a column — keep the chrome. data-keep-chrome on the slide always keeps
  // it. Both rects come from getBoundingClientRect, so the deck transform cancels out of
  // the ratio; the image rect includes the ReactiveFit zoom, i.e. its visual coverage.
  slideHidesChrome(slide) {
    const FULL_BLEED_AREA = 0.6;
    if (slide.hasAttribute('data-keep-chrome')) return false;
    if (slide.matches('.full-bleed, [data-hide-chrome]') ||
        slide.querySelector('.full-bleed, [data-hide-chrome]')) return true;
    const sr = slide.getBoundingClientRect();
    const slideArea = sr.width * sr.height;
    if (!(slideArea > 0)) return false;
    return Array.from(slide.querySelectorAll('img')).some(img => {
      const r = img.getBoundingClientRect();
      const w = Math.min(r.right, sr.right) - Math.max(r.left, sr.left);
      const h = Math.min(r.bottom, sr.bottom) - Math.max(r.top, sr.top);
      return w > 0 && h > 0 && (w * h) / slideArea >= FULL_BLEED_AREA;
    });
  }

  updateFooterVisibility(slide) {
    const deck = this.getDeck() || document.body;
    const logo = deck.querySelector('.slide-logo');
    const footer = deck.querySelector('.slide-footer');
    const hide = this.slideHidesChrome(slide);
    // An image that has not loaded yet may have no box: re-check once it loads.
    slide.querySelectorAll('img').forEach(img => {
      if (img.complete || img.__chromeRecheck) return;
      img.__chromeRecheck = true;
      img.addEventListener('load', () => {
        if (this.slides && this.slides[this.currentSlide] === slide) this.updateFooterVisibility(slide);
      }, { once: true });
    });
    if (logo) {
      logo.style.display = hide ? 'none' : '';
      // Per-slide adaptive logo: dark slides show the light/white logo, light slides
      // show the default (dark) logo. A slide is "dark" when it (or the deck) carries
      // the theme-dark class. Only swaps when a distinct dark logo was supplied.
      if (this.logoDarkSrc) {
        const deckDark = (this.getDeck() || document.body).classList.contains('theme-dark');
        const slideDark = slide.classList.contains('theme-dark') ||
          (deckDark && !slide.classList.contains('theme-light'));
        const want = slideDark ? this.logoDarkSrc : this.logoSrc;
        if (want && logo.getAttribute('src') !== want) logo.src = want;
      }
    }
    if (footer) footer.style.display = hide ? 'none' : '';
    const slideNum = deck.querySelector('.slide-number');
    if (slideNum) slideNum.style.display = hide ? 'none' : '';
    const slideRef = deck.querySelector('.slide-ref');
    if (slideRef) slideRef.style.display = hide ? 'none' : '';
    this.positionNavHint();
  }

  createFooter() {
    const footer = document.createElement('div');
    footer.className = 'slide-footer';
    footer.textContent = this.footer;
    (this.getDeck() || document.body).appendChild(footer);
  }

  createLogo() {
    const logo = document.createElement('img');
    logo.className = 'slide-logo';
    logo.src = this.logoSrc;
    logo.alt = 'Logo';
    logo.addEventListener('load', () => this.positionNavHint());
    (this.getDeck() || document.body).appendChild(logo);
  }

  // Layout x (deck px, scale independent) just right of the visible logo plus a
  // 16px gap, or null when there is no visible logo.
  logoClearLeft() {
    const deck = this.getDeck() || document.body;
    const logo = deck.querySelector('.slide-logo');
    if (!logo || getComputedStyle(logo).display === 'none' || !logo.offsetWidth) return null;
    return logo.offsetLeft + logo.offsetWidth + 16;
  }

  // Footer text starts after the logo. A deck override `.slide-footer { left: Npx }`
  // still wins over the theme default that reads this custom property.
  positionFooter() {
    const footer = (this.getDeck() || document.body).querySelector('.slide-footer');
    if (!footer) return;
    const left = this.logoClearLeft();
    if (left === null) footer.style.removeProperty('--rp-footer-left');
    else footer.style.setProperty('--rp-footer-left', left + 'px');
  }

  positionNavHint() {
    this.positionFooter();
    if (!this.navHint) return;
    const left = this.logoClearLeft();
    if (left === null) this.navHint.style.removeProperty('left');
    else this.navHint.style.left = left + 'px';
  }

  openPresenterView() {
    if (!this.presenterView) {
      this.presenterView = new PresenterView(this);
    }
    this.presenterView.open();
  }

  createProgressBar() {
    const bar = document.createElement('div');
    bar.className = 'progress-bar';
    (this.getDeck() || document.body).appendChild(bar);
    this.progressBar = bar;
  }

  createSlideCounter() {
    const counter = document.createElement('div');
    counter.className = 'slide-counter';
    (this.getDeck() || document.body).appendChild(counter);
    this.counter = counter;
  }

  createNavHint() {
    const hint = document.createElement('div');
    hint.className = 'nav-hint';
    hint.textContent = '← → Space  |  F: Fullscreen  |  N: Presenter  |  G: Overview';
    // Footer occupies the same bottom-left corner — lift the hint above it
    if (this.footer) hint.style.bottom = '2.2rem';
    (this.getDeck() || document.body).appendChild(hint);
    this.navHint = hint;
    // Fade out after 5s
    setTimeout(() => { hint.style.opacity = '0'; }, 5000);
  }

  createSlideNumber() {
    const el = document.createElement('div');
    el.className = 'slide-number';
    (this.getDeck() || document.body).appendChild(el);
    this.slideNumber = el;
  }

  createRefContainer() {
    const el = document.createElement('div');
    el.className = 'slide-ref';
    (this.getDeck() || document.body).appendChild(el);
    this.refContainer = el;
  }

  bindKeys() {
    document.addEventListener('keydown', (e) => {
      // Don't navigate if user is typing in an input
      const tag = e.target && e.target.tagName;
      if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' ||
          (e.target && e.target.isContentEditable) ||
          document.body.classList.contains('rp-search-open')) return;
      if (this.tocOpen) {
        if (e.key === 'Escape' && !e.repeat) {
          e.preventDefault();
          this.closeToc();
        }
        return;
      }

      const action = this.getKeyAction(e.key, e.code);
      if (!action) return;

      switch (action) {
        case 'next':
        case 'prev':
        case 'down':
        case 'up':
        case 'first':
        case 'last':
          e.preventDefault();
          this.handleNavigationAction(action);
          break;
        case 'presenter':
          e.preventDefault();
          this.openPresenterView();
          break;
        case 'fullscreen':
          e.preventDefault();
          this.toggleFullscreen();
          break;
        case 'overview':
          e.preventDefault();
          this.toggleOverview();
          break;
        case 'sidebar':
          e.preventDefault();
          if (!document.fullscreenElement) this.toggleSidebar();
          break;
        case 'theme':
          if (e.repeat || e.ctrlKey || e.metaKey || e.altKey) break;
          e.preventDefault();
          this.toggleTheme();
          break;
        case 'hide':
          if (e.repeat || e.ctrlKey || e.metaKey || e.altKey) break;
          e.preventDefault();
          this.toggleHidden();
          break;
        case 'escape':
          // A held Esc repeats keydown; only the first press acts.
          if (e.repeat) break;
          if (this.overviewMode) {
            this.toggleOverview();
          } else if (document.fullscreenElement) {
            document.exitFullscreen();
          }
          break;
      }
    });
  }

  // Shared by deck and presenter keyboards so steps and fragments stay in sync.
  // A slide-script step changed animation state. If the browser is not delivering frames to this
  // window (it is behind the presenter window), the next frame may not come, so draw now.
  redrawAnimations() {
    if (typeof AnimationLoop !== 'undefined' && AnimationLoop.redrawAll) AnimationLoop.redrawAll();
  }

  // rp:stepchange: a press (or a scene-internal click) changed the step shown on a slide.
  // Scenes that advance themselves call notifyStepChange(); the framework emits it for
  // fragments, tabs/compare, canvas steps and slide-script steps.
  notifyStepChange(index = this.currentSlide) { this._emitStepChange(index); }

  _emitStepChange(index) {
    document.dispatchEvent(new CustomEvent('rp:stepchange', { detail: { index: index } }));
  }

  handleNavigationAction(action) {
    // The open TOC is modal: the presenter window's navigation waits for it to close.
    if (this.tocOpen) return;
    switch (action) {
      case 'next':
        if (this.overviewMode) return;
        if (!this.revealNextFragment()) this.next();
        break;
      case 'prev':
        if (this.overviewMode) return;
        if (!this.revealPrevFragment()) this.prev();
        break;
      case 'down': {
        const slide = this.slides[this.currentSlide];
        const steps = this.slideSteps(slide);
        if (steps && typeof steps.down === 'function') {
          const result = steps.down(slide);
          if (result === false) this.next();
          else { this.redrawAnimations(); this._emitStepChange(this.currentSlide); }
        } else if (!this.cycleInteractive(1)) {
          if (!this.revealNextFragment()) this.next();
        }
        break;
      }
      case 'up': {
        const slide = this.slides[this.currentSlide];
        const steps = this.slideSteps(slide);
        if (steps && typeof steps.up === 'function') {
          const result = steps.up(slide);
          if (result === false) this.prev();
          else { this.redrawAnimations(); this._emitStepChange(this.currentSlide); }
        } else if (!this.cycleInteractive(-1)) {
          if (!this.revealPrevFragment()) this.prev();
        }
        break;
      }
      case 'first': {
        const i = this.nextVisibleIndex(-1, 1);
        this.goTo(i === -1 ? 0 : i);
        break;
      }
      case 'last': {
        const i = this.nextVisibleIndex(this.totalSlides, -1);
        this.goTo(i === -1 ? this.totalSlides - 1 : i);
        break;
      }
    }
  }

  // Tab and compare buttons are framework-owned: any click on one in the current slide
  // (user or the synthetic click from cycleInteractive) is a step change.
  bindStepClicks() {
    document.addEventListener('click', (e) => {
      const t = e.target;
      if (!t || !t.closest) return;
      const btn = t.closest('.tab-btn, .compare-btn');
      const slide = this.slides[this.currentSlide];
      if (btn && slide && slide.contains(btn)) this._emitStepChange(this.currentSlide);
    });
  }

  bindTouch() {
    let startX = 0;
    const deck = document.querySelector('.slide-deck');
    if (!deck) return;

    deck.addEventListener('touchstart', (e) => {
      startX = e.touches[0].clientX;
    }, { passive: true });

    deck.addEventListener('touchend', (e) => {
      const dx = e.changedTouches[0].clientX - startX;
      if (Math.abs(dx) > 50) {
        if (dx < 0) {
          if (!this.revealNextFragment()) this.next();
        } else {
          if (!this.revealPrevFragment()) this.prev();
        }
      }
    }, { passive: true });
  }

  // --- Slide scripts (Remarp.onSlide) -------------------------------------
  // target: a <script> inside the slide, or the slide itself.
  bindSlideScript(target, handlers) {
    const slide = target && target.closest ? target.closest('.slide') : null;
    if (!slide || this.slides.indexOf(slide) < 0) {
      console.warn('Remarp.onSlide: target is not inside a slide');
      return;
    }
    // Registrations compose: every enter/leave runs in order; the first `steps` wins.
    const list = this.slideScripts.get(slide) || [];
    const reg = handlers || {};
    if (reg.steps && list.some(r => r.steps)) {
      console.warn('Remarp.onSlide: this slide already has steps; the later steps are ignored');
    }
    list.push(reg);
    this.slideScripts.set(slide, list);
    // Bound after this slide was entered (a script added at runtime): enter only this one now.
    if (slide === this.enteredSlide) this._runHook(slide, reg, 'enter');
  }

  slideSteps(slide) {
    const list = slide ? this.slideScripts.get(slide) : null;
    const reg = list ? list.find(r => r.steps) : null;
    return reg ? reg.steps : null;
  }

  // A throwing enter/leave is reported but never leaves a slide change half done.
  _runHook(slide, reg, name) {
    if (typeof reg[name] !== 'function') return;
    try { reg[name](slide); } catch (e) {
      if (typeof reportError === 'function') reportError(e); else console.error(e);
    }
  }

  _runSlideHook(slide, name) {
    (slide ? this.slideScripts.get(slide) || [] : []).forEach(reg => this._runHook(slide, reg, name));
  }

  _enterSlide(slide) {
    if (slide === this.enteredSlide) return;
    const left = this.enteredSlide;
    this.enteredSlide = slide;
    if (left) this._runSlideHook(left, 'leave');
    this._runSlideHook(slide, 'enter');
  }

  // TOC rows in source order: one per .rp-block (an empty one has first -1), and for slides
  // outside any .rp-block (converted decks) one per run of their data-block.
  tocRows() {
    const rows = [];
    const deck = this.getDeck();
    if (!deck) return this.blockRuns();
    Array.from(deck.children).forEach(el => {
      if (el.classList.contains('rp-block')) {
        const own = this.slides.filter(s => s.parentElement === el);
        rows.push({ key: el, name: el.dataset.rpBlock || '', title: el.dataset.rpTitle || el.dataset.rpBlock || '',
          minutes: parseInt(el.dataset.rpMinutes, 10),
          first: own.length ? this.slides.indexOf(own[0]) : -1, count: own.length });
      } else if (el.classList.contains('slide')) {
        const index = this.slides.indexOf(el);
        if (index < 0) return;
        const b = this.slideBlock(el);
        const last = rows[rows.length - 1];
        if (last && last.key === b.key && last.first >= 0 && last.first + last.count === index &&
            !(last.key instanceof Element)) { last.count++; return; }
        rows.push(Object.assign(b, { first: index, count: 1 }));
      }
    });
    return rows;
  }

  // --- Addresses -------------------------------------------------------------
  // Block of a slide: its .rp-block wrapper, else the slide's own data-block (converted decks).
  slideBlock(slide) {
    const el = slide.closest('.rp-block');
    if (el) {
      return { key: el, name: el.dataset.rpBlock || '', title: el.dataset.rpTitle || el.dataset.rpBlock || '',
        minutes: parseInt(el.dataset.rpMinutes, 10) };
    }
    const name = slide.dataset.block || '';
    return { key: name || null, name: name, title: slide.dataset.blockTitle || name, minutes: NaN };
  }

  // Consecutive runs of slides per block: { key, name, title, minutes, first, count }.
  blockRuns() {
    const runs = [];
    this.slides.forEach((slide, index) => {
      const b = this.slideBlock(slide);
      const last = runs[runs.length - 1];
      if (last && last.key === b.key) { last.count++; return; }
      runs.push(Object.assign(b, { first: index, count: 1 }));
    });
    return runs;
  }

  // #<n> (1-based), #<data-rp-id>, #toc, ?b=<block> (its first slide), ?b=<block>#<n> (its n-th).
  // ?b= is rewritten once to #<global n>; an unknown block, number or ID opens slide 1 with one warning.
  resolveAddress() {
    const params = new URLSearchParams(window.location.search);
    const blockName = params.get('b');
    let ref = window.location.hash.replace(/^#/, '');
    try { ref = decodeURIComponent(ref); } catch (e) { /* keep it raw: it will not match */ }
    const toc = ref === 'toc';
    if (toc) ref = '';
    let pool = this.slides;
    let known = true;
    if (blockName !== null) {
      pool = this.slides.filter(s => this.slideBlock(s).name === blockName);
      known = pool.length > 0;
    }
    let index = known ? this.slides.indexOf(pool[0]) : 0;
    if (known && ref) {
      if (/^[0-9]+$/.test(ref)) {
        const n = Number(ref);
        known = n >= 1 && n <= pool.length;
        if (known) index = this.slides.indexOf(pool[n - 1]);
      } else {
        index = this.slides.findIndex(s => s.dataset.rpId === ref);
        known = index >= 0;
      }
    }
    if (!known) {
      console.warn('Remarp: unknown address "' + window.location.search + window.location.hash + '", opening slide 1');
      index = 0;
    }
    this.currentSlide = index;
    if (blockName !== null) {
      params.delete('b');
      const query = params.toString();
      const url = window.location.pathname + (query ? '?' + query : '') + '#' + (toc ? 'toc' : index + 1);
      try { history.replaceState(history.state, '', url); } catch (e) { /* opaque origin: keep the URL */ }
    }
    return { supplied: blockName !== null || ref !== '', toc: toc };
  }

  // --- Table of contents and timeline (#toc) --------------------------------
  buildToc() {
    const ko = (document.documentElement.lang || '').toLowerCase().startsWith('ko');
    const mins = m => (ko ? m + '분' : m + ' min');
    const clock = m => Math.floor(m / 60) + ':' + String(m % 60).padStart(2, '0');
    const make = (tag, cls, text) => {
      const el = document.createElement(tag);
      if (cls) el.className = cls;
      if (text !== undefined) el.textContent = text;
      return el;
    };
    const root = make('div', 'rp-toc rp-overlay-ui');
    if (document.documentElement.lang) root.lang = document.documentElement.lang;
    root.setAttribute('role', 'dialog');
    root.setAttribute('aria-modal', 'true');
    root.setAttribute('aria-label', ko ? '목차' : 'Contents');
    const dialog = make('div', 'rp-toc-dialog');
    dialog.appendChild(make('div', 'rp-toc-title', document.title || (ko ? '목차' : 'Contents')));
    const list = make('ol', 'rp-toc-list');
    let start = 0;
    let timed = false;
    this.tocRows().forEach((run, i) => {
      const item = make('li');
      const btn = make('button', 'rp-toc-block');
      btn.type = 'button';
      btn.dataset.index = String(run.first);
      btn.dataset.count = String(run.count);
      // An empty block keeps its title and minutes but has no slide to open.
      if (run.first < 0) btn.disabled = true;
      btn.appendChild(make('span', 'rp-toc-number', String(i + 1).padStart(2, '0')));
      btn.appendChild(make('span', 'rp-toc-block-title', run.title || document.title));
      if (Number.isFinite(run.minutes) && run.minutes >= 0) {
        timed = true;
        btn.appendChild(make('span', 'rp-toc-time', clock(start) + ' - ' + clock(start + run.minutes)));
        btn.appendChild(make('span', 'rp-toc-minutes', mins(run.minutes)));
        start += run.minutes;
      }
      btn.addEventListener('click', () => {
        if (run.first < 0 || this.transitioning) return;
        // Navigate first: showSlide writes the destination hash once (no #<current> entry).
        this.closeToc({ writeHash: false, restoreFocus: false });
        this.goTo(run.first);
      });
      item.appendChild(btn);
      list.appendChild(item);
    });
    dialog.appendChild(list);
    if (timed) dialog.appendChild(make('div', 'rp-toc-total', (ko ? '합계 ' : 'Total ') + mins(start)));
    root.appendChild(dialog);
    root.addEventListener('click', e => { if (e.target === root) this.closeToc(); });
    document.body.appendChild(root);
    window.addEventListener('resize', () => { if (this.tocOpen) this.updateTocScale(); });
    return root;
  }

  // The TOC sizes itself from --text-base and the deck scale, with or without the overlay.
  updateTocScale() {
    const deck = this.getDeck();
    const scale = deck ? parseFloat(getComputedStyle(deck).getPropertyValue('--deck-scale')) : NaN;
    if (this.toc) this.toc.style.setProperty('--rp-toc-scale', String(Number.isFinite(scale) && scale > 0 ? scale : 1));
  }

  // While the TOC is open it owns the keyboard: capture on window runs before every
  // document listener (deck keys, overlay modules). Escape closes, Tab stays inside.
  bindTocKeys() {
    window.addEventListener('keydown', e => {
      if (!this.tocOpen || !this.toc) return;
      const rows = Array.from(this.toc.querySelectorAll('.rp-toc-block:not(:disabled)'));
      const at = rows.indexOf(document.activeElement);
      if (e.key === 'Escape') {
        if (!e.repeat) this.closeToc();
        e.preventDefault();
      } else if (e.key === 'Tab' || e.key === 'ArrowDown' || e.key === 'ArrowUp') {
        e.preventDefault();
        const back = e.key === 'ArrowUp' || (e.key === 'Tab' && e.shiftKey);
        if (rows.length) {
          const next = at < 0 ? (back ? rows.length - 1 : 0) : (at + (back ? -1 : 1) + rows.length) % rows.length;
          rows[next].focus({ preventScroll: true });
        }
      } else if ((e.key === 'Enter' || e.key === ' ') && at < 0) {
        e.preventDefault();
      }
      // Other keys keep browser defaults (reload, address bar) but never reach deck listeners.
      e.stopImmediatePropagation();
    }, true);
  }

  openToc() {
    if (!this.toc) this.toc = this.buildToc();
    const deck = this.getDeck();
    const active = this.slides[this.currentSlide];
    // Same rule as the overlay modules: follow the current slide's theme.
    const dark = !!active && (active.classList.contains('theme-dark') ||
      (!!deck && deck.classList.contains('theme-dark') && !active.classList.contains('theme-light')));
    this.toc.classList.toggle('theme-dark', dark);
    this.toc.classList.toggle('theme-light', !dark);
    let current = null;
    this.toc.querySelectorAll('.rp-toc-block').forEach(btn => {
      const first = Number(btn.dataset.index);
      const count = Number(btn.dataset.count);
      const here = first >= 0 && this.currentSlide >= first && this.currentSlide < first + count;
      btn.classList.toggle('is-current', here);
      if (here) current = btn;
    });
    this.updateTocScale();
    const before = document.activeElement;
    this.tocReturnFocus = before && before !== document.body && !this.toc.contains(before) ? before : null;
    this.tocOpen = true;
    document.body.classList.add('rp-toc-open');
    if (window.location.hash !== '#toc') window.location.hash = 'toc';
    const focus = current || this.toc.querySelector('.rp-toc-block:not(:disabled)');
    if (focus) focus.focus({ preventScroll: true });
  }

  // writeHash: false when a navigation right after writes the destination itself.
  closeToc({ writeHash = true, restoreFocus = true } = {}) {
    if (!this.tocOpen) return;
    this.tocOpen = false;
    document.body.classList.remove('rp-toc-open');
    if (this.toc && this.toc.contains(document.activeElement)) document.activeElement.blur();
    const back = this.tocReturnFocus;
    this.tocReturnFocus = null;
    if (restoreFocus && back && back.isConnected && typeof back.focus === 'function') back.focus({ preventScroll: true });
    if (writeHash) window.location.hash = this.currentSlide + 1;
  }

  showSlide(index, animate = true) {
    if (index < 0 || index >= this.totalSlides) return;
    if (this.transitioning) return;
    if (this.overviewMode) return; // Don't animate in overview mode

    const prevIndex = this.currentSlide;
    const prev = this.slides[prevIndex];
    const next = this.slides[index];

    // Reset fragments on previous slide
    if (prevIndex !== index) {
      this.resetFragments(prevIndex);
    }

    // Initialize fragments for next slide
    if (!this.fragmentState[index]) {
      this.initFragments(index);
    }

    // Get transition type from slide's data-transition attribute
    const transition = next.dataset.transition || 'fade';

    if (animate && prev !== next) {
      this.transitioning = true;
      prev.classList.remove('active');
      prev.classList.add('leaving');

      // Add transition-specific classes
      prev.classList.add(`transition-${transition}-out`);
      next.classList.add('entering');
      next.classList.add(`transition-${transition}-in`);

      setTimeout(() => {
        prev.classList.remove('leaving', `transition-${transition}-out`);
        next.classList.remove('entering', `transition-${transition}-in`);
        next.classList.add('active');
        this.transitioning = false;
        document.dispatchEvent(new CustomEvent('rp:slideshown', { detail: { index: index } }));
      }, 350);
    } else {
      this.slides.forEach(s => s.classList.remove('active'));
      next.classList.add('active');
    }
    // Contract: rp:slidechange always precedes rp:slideshown, and currentSlide is already
    // updated when either fires. Without a transition rp:slideshown is dispatched at the end.
    const shownNow = !(animate && prev !== next);

    if (window.ReactiveFit) window.ReactiveFit.fitSlide(next);

    this.currentSlide = index;
    this.updateProgress();
    if (this.sidebar) this.updateSidebarHighlight(index);
    this.updateFooterVisibility(next);
    this.updateRefs(next);
    this._enterSlide(next);
    // An open table of contents keeps #toc; closing it writes the slide number.
    if (!this.tocOpen) window.location.hash = index + 1;
    document.dispatchEvent(new CustomEvent('rp:slidechange', { detail: { index: index } }));

    // Sync with presenter view
    if (this.presenterView) {
      this.presenterView.broadcastSlideChange(index);
      this.presenterView.updatePresenterView();
    }

    if (shownNow) document.dispatchEvent(new CustomEvent('rp:slideshown', { detail: { index: index } }));
  }

  // Sequential navigation skips hidden slides; goTo() (sidebar, overview,
  // search, #hash) still reaches them. No visible slide ahead: stay put.
  next() {
    const i = this.nextVisibleIndex(this.currentSlide, 1);
    if (i !== -1) this.showSlide(i);
  }
  prev() {
    const i = this.nextVisibleIndex(this.currentSlide, -1);
    if (i !== -1) this.showSlide(i);
  }
  goTo(index) { this.showSlide(index); }

  // --- Dark/light theme toggle (T) -------------------------------------------
  // Flips the deck-level `theme-dark` class. Slides that pin a theme with `@theme`
  // keep it. The choice is a per-viewer convenience stored in localStorage.
  themeStorageKey() { return 'rp-theme:' + window.location.pathname; }

  loadTheme() {
    try {
      const saved = window.localStorage.getItem(this.themeStorageKey());
      if (saved === 'dark' || saved === 'light') this.applyTheme(saved === 'dark');
    } catch (e) { /* storage unavailable: authored theme */ }
  }

  isDarkTheme() {
    const deck = this.getDeck();
    return Boolean(deck && deck.classList.contains('theme-dark'));
  }

  applyTheme(dark) {
    const deck = this.getDeck();
    if (!deck) return;
    deck.classList.toggle('theme-dark', dark);
    // Sidebar thumbnails are clones outside the deck: mirror the deck theme unless
    // the slide pins its own.
    if (this.sidebar) {
      this.sidebar.querySelectorAll('.sidebar-thumb').forEach(thumb => {
        const slide = this.slides[Number(thumb.dataset.index)];
        const content = thumb.querySelector('.sidebar-thumb-content');
        if (!slide || !content) return;
        if (slide.classList.contains('theme-dark') || slide.classList.contains('theme-light')) return;
        content.classList.toggle('theme-dark', dark);
      });
    }
    const current = this.slides[this.currentSlide];
    if (current) this.updateFooterVisibility(current); // dark/light logo swap
    // Re-resolve the canvas palette and let canvases repaint ('remarp:theme-colors').
    if (typeof window.refreshThemeColors === 'function') window.refreshThemeColors();
  }

  toggleTheme() {
    const dark = !this.isDarkTheme();
    this.applyTheme(dark);
    try { window.localStorage.setItem(this.themeStorageKey(), dark ? 'dark' : 'light'); } catch (e) { /* ignore */ }
    document.dispatchEvent(new CustomEvent('rp:themechange', { detail: { dark } }));
    if (this.presenterView) this.presenterView.updatePresenterView();
  }

  // --- Hidden slides -------------------------------------------------------
  // Build-time `data-hidden="true"` (Remarp `@hidden: true`) plus a per-viewer
  // runtime toggle (H key) persisted in localStorage per deck page.
  nextVisibleIndex(from, dir) {
    for (let i = from + dir; i >= 0 && i < this.totalSlides; i += dir) {
      if (!this.isHidden(i)) return i;
    }
    return -1;
  }

  // Key for per-viewer overrides: the slide's ID when it has one, so overrides follow the slide.
  slideId(indexOrSlide) {
    const index = typeof indexOrSlide === 'number' ? indexOrSlide : this.slides.indexOf(indexOrSlide);
    const slide = this.slides[index];
    return (slide && (slide.dataset.rpId || slide.dataset.remarpId)) || String(index);
  }

  isHidden(index) {
    const slide = this.slides[index];
    if (!slide) return false;
    const override = this.hiddenOverrides[this.slideId(index)];
    if (override !== undefined) return override;
    return slide.dataset.hidden === 'true';
  }

  hiddenStorageKey() { return 'rp-hidden:' + window.location.pathname; }

  loadHiddenOverrides() {
    try {
      const raw = window.localStorage.getItem(this.hiddenStorageKey());
      const parsed = raw ? JSON.parse(raw) : {};
      if (parsed && typeof parsed === 'object') {
        Object.keys(parsed).forEach(k => {
          if (typeof parsed[k] === 'boolean') this.hiddenOverrides[k] = parsed[k];
        });
      }
    } catch (e) { /* storage unavailable: build-time state only */ }
  }

  saveHiddenOverrides() {
    try {
      const key = this.hiddenStorageKey();
      if (Object.keys(this.hiddenOverrides).length === 0) window.localStorage.removeItem(key);
      else window.localStorage.setItem(key, JSON.stringify(this.hiddenOverrides));
    } catch (e) { /* ignore */ }
  }

  // --- Editable speaker notes ----------------------------------------------
  // The presenter can rewrite a slide's note in the presenter window. Edits are a
  // per-viewer override kept in localStorage per deck page; the authored note is
  // never modified, and only deviations from it are stored.
  noteStorageKey() { return 'rp-notes:' + window.location.pathname; }

  originalNoteText(index) {
    const data = (this.presenterNotes || {})[index + 1];
    if (typeof data === 'string') return data;
    if (data && typeof data === 'object') return data.text || data.notes || '';
    return '';
  }

  getNoteOverride(index) {
    const id = this.slideId(index);
    return Object.prototype.hasOwnProperty.call(this.noteOverrides, id) ? this.noteOverrides[id] : undefined;
  }

  effectiveNoteText(index) {
    const override = this.getNoteOverride(index);
    return override !== undefined ? override : this.originalNoteText(index);
  }

  loadNoteOverrides() {
    try {
      const raw = window.localStorage.getItem(this.noteStorageKey());
      const parsed = raw ? JSON.parse(raw) : {};
      if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
        Object.keys(parsed).forEach(k => {
          if (typeof parsed[k] === 'string') this.noteOverrides[k] = parsed[k];
        });
      }
    } catch (e) { /* storage unavailable: authored notes only */ }
  }

  saveNoteOverrides() {
    try {
      const key = this.noteStorageKey();
      if (Object.keys(this.noteOverrides).length === 0) window.localStorage.removeItem(key);
      else window.localStorage.setItem(key, JSON.stringify(this.noteOverrides));
    } catch (e) { /* ignore */ }
  }

  // text === null (or text equal to the authored note) clears the override.
  setNoteOverride(index, text) {
    if (!this.slides[index]) return;
    const id = this.slideId(index);
    if (text === null || text === this.originalNoteText(index)) delete this.noteOverrides[id];
    else this.noteOverrides[id] = String(text);
    this.saveNoteOverrides();
    document.dispatchEvent(new CustomEvent('rp:notechange', { detail: { index } }));
  }

  setHidden(index, hidden) {
    const slide = this.slides[index];
    if (!slide) return;
    const id = this.slideId(index);
    // Store only deviations from the authored state.
    if (hidden === (slide.dataset.hidden === 'true')) delete this.hiddenOverrides[id];
    else this.hiddenOverrides[id] = hidden;
    this.saveHiddenOverrides();
    this.applyHiddenState();
    document.dispatchEvent(new CustomEvent('rp:hiddenchange', { detail: { index, hidden } }));
    if (this.presenterView) this.presenterView.updatePresenterView();
  }

  toggleHidden(index) {
    const i = index === undefined ? this.currentSlide : index;
    this.setHidden(i, !this.isHidden(i));
  }

  applyHiddenState() {
    this.slides.forEach((slide, idx) => {
      const hidden = this.isHidden(idx);
      slide.classList.toggle('is-skipped', hidden);
      if (this.sidebar) {
        const thumb = this.sidebar.querySelector('.sidebar-thumb[data-index="' + idx + '"]');
        if (thumb) {
          thumb.classList.toggle('is-skipped', hidden);
          const eye = thumb.querySelector('.sidebar-thumb-hide');
          if (eye) {
            eye.innerHTML = hidden ? EYE_OFF_SVG : EYE_SVG;
            const label = hidden ? 'Show slide ' + (idx + 1) : 'Hide slide ' + (idx + 1);
            eye.setAttribute('aria-label', label);
            eye.setAttribute('aria-pressed', hidden ? 'true' : 'false');
            eye.title = label + ' (H)';
          }
        }
      }
    });
  }

  updateProgress() {
    const pct = ((this.currentSlide + 1) / this.totalSlides) * 100;
    if (this.progressBar) this.progressBar.style.width = pct + '%';
    if (this.counter) this.counter.textContent = `${this.currentSlide + 1} / ${this.totalSlides}`;
    if (this.slideNumber) {
      this.slideNumber.textContent = (this.currentSlide + 1) + ' / ' + this.totalSlides;
    }
  }

  updateRefs(slide) {
    if (!this.refContainer) return;
    const refsData = slide.dataset.refs;
    if (!refsData) { this.refContainer.innerHTML = ''; return; }
    try {
      const refs = JSON.parse(refsData);
      this.refContainer.innerHTML = refs.map(r =>
        '<a href="' + r.url + '" target="_blank" rel="noopener">' + r.label + '</a>'
      ).join(' &middot; ');
    } catch(e) { this.refContainer.innerHTML = ''; }
  }

  toggleFullscreen() {
    if (!document.fullscreenElement) {
      // Fullscreen the document ROOT, not .slide-deck: the UA's !important
      // :fullscreen rules (width/height:100%, transform:none) cannot be
      // overridden by author CSS and would defeat the fixed 1920x1080 canvas
      // + --deck-scale model. With the root fullscreen the deck stays a
      // centered child of body and updateDeckScale() (bound to
      // fullscreenchange) fits it to the screen.
      const root = document.documentElement;
      if (root && root.requestFullscreen) root.requestFullscreen().catch(() => {});
    } else {
      document.exitFullscreen();
    }
  }

  // Single lookup for "how many presses are left on this slide". Follows the order
  // handleNavigationAction('down') really uses: slide-script steps (Remarp.onSlide), then tabs/compare/
  // __canvasStep (cycleInteractive), then fragments. Reports the phase Down acts on now.
  // Read-only: never changes currentSlide or reveals anything.
  getStepInfo(index = this.currentSlide) {
    const none = { kind: 'none', cur: null, total: null, more: false };
    const slide = this.slides[index];
    if (!slide) return none;

    const steps = this.slideSteps(slide);
    if (steps && typeof steps.down === 'function') {
      let st = null;
      if (typeof steps.state === 'function') {
        try { st = steps.state(slide); } catch (e) { st = null; }
      }
      if (st && Number.isFinite(st.cur) && Number.isFinite(st.total) && st.total >= 1) {
        return { kind: 'action', cur: st.cur, total: st.total, more: st.cur < st.total };
      }
      return { kind: 'action', cur: null, total: null, more: true };
    }

    if (slide.__canvasStep) return { kind: 'interactive', cur: null, total: null, more: true };

    const inter = this._interactiveButtons(slide);
    if (inter) {
      // Presses left = btns.length - 1 - activeIdx; activeIdx -1 (compare, none active) takes one more.
      const remaining = inter.btns.length - 1 - inter.activeIdx;
      if (remaining > 0) {
        const cur = Math.max(0, inter.activeIdx);
        return { kind: 'interactive', cur, total: cur + remaining, more: true };
      }
    }
    // Tabs/compare exhausted with no fragments left to reveal: report their last step
    // (the next Down leaves), not "no steps".
    const lastInteractive = inter && inter.btns.length > 1
      ? { kind: 'interactive', cur: inter.btns.length - 1, total: inter.btns.length - 1, more: false }
      : none;

    // Fragments: group like revealNextFragment (equal data-fragment-index reveal together).
    if (!this.fragmentState[index]) this.initFragments(index);
    const fs = this.fragmentState[index];
    if (!fs || fs.fragments.length === 0) return lastInteractive;
    let total = 0;
    let cur = 0;
    fs.fragments.forEach((f, i) => {
      const isStart = i === 0 || f.dataset.fragmentIndex !== fs.fragments[i - 1].dataset.fragmentIndex;
      if (isStart) {
        total++;
        if (i <= fs.currentIndex) cur++;
      }
    });
    return { kind: 'fragment', cur, total, more: cur < total };
  }

  // Tab or compare-toggle buttons of a slide and the active index, shared by cycleInteractive
  // and getStepInfo. Tabs: no active -> 0. Compare: no active -> -1 (first Down clicks button 0).
  _interactiveButtons(slide) {
    // Tabs — detect .tab-bar container first, then fall back to any .tab-btn group
    const tabBar = slide.querySelector('.tab-bar');
    const tabBtns = tabBar
      ? Array.from(tabBar.querySelectorAll('.tab-btn'))
      : Array.from(slide.querySelectorAll('.tab-btn'));
    if (tabBtns.length > 1) {
      // Detect active tab: .active class OR visually highlighted (inline background)
      let activeIdx = tabBtns.findIndex(t => t.classList.contains('active'));
      if (activeIdx < 0) {
        // Self-contained tabs use inline style instead of .active class
        activeIdx = tabBtns.findIndex(t => {
          const bg = (t.style.background || t.style.backgroundColor || '').toLowerCase();
          return bg.includes('#00d4ff') || bg.includes('var(--accent');
        });
      }
      if (activeIdx < 0) activeIdx = 0;
      return { btns: tabBtns, activeIdx };
    }

    const toggle = slide.querySelector('.compare-toggle');
    if (toggle) {
      const btns = Array.from(toggle.querySelectorAll('.compare-btn'));
      return { btns, activeIdx: btns.findIndex(b => b.classList.contains('active')) };
    }
    return null;
  }

  cycleInteractive(direction) {
    const slide = this.slides[this.currentSlide];
    if (!slide) return false;

    // Try canvas/timeline step navigation (registered via __canvasStep)
    if (slide.__canvasStep) {
      const dir = direction > 0 ? 'next' : 'prev';
      const result = slide.__canvasStep(dir);
      if (result !== false) {
        this._emitStepChange(this.currentSlide);
        return true;
      }
      return false;
    }

    // Tabs or compare toggles
    const inter = this._interactiveButtons(slide);
    if (inter) {
      const { btns, activeIdx } = inter;
      const nextIdx = Math.max(0, Math.min(activeIdx + direction, btns.length - 1));
      if (nextIdx !== activeIdx) {
        btns[nextIdx].click(); // the delegated click listener emits rp:stepchange
        return true;
      }
      return false;
    }

    return false;
  }
}

// ReactiveFit — PPT-style autofit of .slide-body content via CSS `zoom`.
// Measured Chromium facts (standardized `zoom`) this code relies on:
//  - offsetHeight/scrollWidth/clientWidth of the zoomed element are reported in its
//    OWN unzoomed coordinates. The visual height inside the parent is therefore
//    `box.offsetHeight * z`, and horizontal overflow is `box.scrollWidth > box.clientWidth`
//    (clientWidth shrinks to containerWidth / z while scrollWidth stays in content units).
//  - getBoundingClientRect() would include zoom AND the outer deck transform, so it is
//    not used for the fit test.
//  - rem/px lengths scale with zoom; percentage widths do not.
(function () {
  // 0.82, not 0.8: the 22px caption floor times MIN must stay >= 18px (MIN_FONT FAIL).
  const MIN = 0.82;
  const MAX = 1.35;
  const TARGET = 0.94;
  const STYLE_ID = 'reactive-fit-style';
  // .mermaid renders its SVG asynchronously after the fit pass, so like canvas it is
  // left at its authored size rather than fitted against the raw diagram source.
  const SKIP_SELECTOR = 'canvas, iframe, .archify, .archify-diagram, .mermaid';

  function ensureStyle() {
    if (document.getElementById(STYLE_ID)) return;
    const style = document.createElement('style');
    style.id = STYLE_ID;
    // Forcing fragments visible for measurement must not leave transforms mid-transition.
    style.textContent = '.fit-measuring *, .fit-measuring *::before, .fit-measuring *::after { transition: none !important; }';
    document.head.appendChild(style);
  }

  function resolveMode(slideEl, deck) {
    let mode = slideEl.dataset.fit || (deck && deck.dataset.fit) || 'auto';
    mode = String(mode).trim().toLowerCase();
    return (mode === 'shrink' || mode === 'off') ? mode : 'auto';
  }

  function fitSlide(slideEl, opts) {
    opts = opts || {};
    // 1. Only real slides, never while the deck is in overview mode.
    if (!slideEl || !slideEl.classList || !slideEl.classList.contains('slide')) return null;
    const deck = slideEl.closest('.slide-deck');
    if (deck && deck.classList.contains('overview-mode')) return null;

    // 2. Cover/title/thank-you slides have no body and are left alone.
    const body = slideEl.querySelector('.slide-body');
    if (!body) return null;

    // 3. Mode: slide -> deck -> auto.
    const mode = resolveMode(slideEl, deck);

    // 4. Off, or pixel-exact content (canvas/iframe/archify): never zoom, never wrap.
    if (mode === 'off' || slideEl.querySelector(SKIP_SELECTOR)) {
      const existing = body.querySelector(':scope > .fit-box');
      if (existing) existing.style.zoom = '';
      delete slideEl.dataset.fitScale;
      slideEl.removeAttribute('data-fit-overflow');
      return null;
    }

    // 5. Cached result.
    const cached = slideEl.dataset.fitScale;
    if (!opts.force && cached !== undefined && cached !== '') return parseFloat(cached);

    // 6. Make a display:none slide measurable (hidden, but laid out).
    let restoreStyle = false;
    let savedDisplay = '';
    let savedVisibility = '';
    if (slideEl.getClientRects().length === 0) {
      restoreStyle = true;
      savedDisplay = slideEl.style.display;
      savedVisibility = slideEl.style.visibility;
      slideEl.style.display = 'flex';
      slideEl.style.visibility = 'hidden';
    }

    try {
      // 7. Wrap the body children once so there is a single measurable, zoomable box.
      let box = body.querySelector(':scope > .fit-box');
      if (!box) {
        box = document.createElement('div');
        box.className = 'fit-box';
        while (body.firstChild) box.appendChild(body.firstChild);
        body.appendChild(box);
      }

      // 7b. An image without intrinsic dimensions has no box until it loads; re-fit the
      //     slide (grow or shrink) once it does, so the cached scale reflects the image.
      box.querySelectorAll('img').forEach(img => {
        if (img.complete || img.__fitRecheck) return;
        img.__fitRecheck = true;
        const refit = () => { try { fitSlide(slideEl, { force: true }); } catch (e) { /* keep deck usable */ } };
        img.addEventListener('load', refit, { once: true });
        img.addEventListener('error', refit, { once: true });
      });

      // 8. Disable transitions while measuring.
      slideEl.classList.add('fit-measuring');
      ensureStyle();

      // 9. Measure the final layout: force hidden fragments visible.
      const forced = Array.from(slideEl.querySelectorAll('.fragment:not(.visible)'));
      forced.forEach(f => f.classList.add('visible'));

      let z = 1;
      let overflow = false;
      try {
        // 10. body.clientHeight is unzoomed (body itself is not zoomed), so it is the
        //     real available height; compare against the box's visual height.
        //     clientHeight includes the body's padding, which the box cannot use.
        const bs = getComputedStyle(body);
        const inner = body.clientHeight - (parseFloat(bs.paddingTop) || 0) - (parseFloat(bs.paddingBottom) || 0);
        const avail = inner * TARGET;
        //     Width is checked on both levels: content overflowing the box, and the box
        //     itself against the body. A shrink-to-fit box (e.g. a body with centred
        //     row flex) never overflows internally, so only the second test catches it.
        const innerW = body.clientWidth - (parseFloat(bs.paddingLeft) || 0) - (parseFloat(bs.paddingRight) || 0);
        const fits = (zoom) => {
          box.style.zoom = String(zoom);
          return box.offsetHeight * zoom <= avail &&
            box.offsetWidth * zoom <= innerW + 1 &&
            box.scrollWidth <= box.clientWidth + 1;
        };

        // 11. Upper bound by mode; shrinkOnly never regrows past the cached value.
        let hi = mode === 'shrink' ? 1 : MAX;
        if (opts.shrinkOnly && cached !== undefined && cached !== '') {
          const c = parseFloat(cached);
          if (!isNaN(c)) hi = Math.min(hi, c);
        }

        if (avail <= 0) {
          z = 1;
        } else if (fits(hi)) {
          z = hi;
        } else if (!fits(MIN)) {
          z = MIN;
          overflow = true;
        } else {
          let lo = MIN; // fits
          let h = hi;   // does not fit
          for (let i = 0; i < 6; i++) {
            const mid = (lo + h) / 2;
            if (fits(mid)) lo = mid; else h = mid;
          }
          z = lo;
        }
        // Floor: never round up past a value that was measured to fit.
        z = Math.floor(z * 1000) / 1000;

        // 12. Apply and restore fragment state.
        box.style.zoom = String(z);
      } finally {
        forced.forEach(f => f.classList.remove('visible'));
        void box.offsetHeight; // reflow before transitions come back
        slideEl.classList.remove('fit-measuring');
      }

      // 13. Publish the result.
      slideEl.dataset.fitScale = String(z);
      if (overflow) slideEl.setAttribute('data-fit-overflow', '');
      else slideEl.removeAttribute('data-fit-overflow');
      return z;
    } finally {
      if (restoreStyle) {
        slideEl.style.display = savedDisplay;
        slideEl.style.visibility = savedVisibility;
      }
    }
  }

  function fitAll(opts) {
    document.querySelectorAll('.slide-deck .slide').forEach(slide => {
      try { fitSlide(slide, opts); } catch (e) { /* one bad slide must not stop the rest */ }
    });
  }

  window.ReactiveFit = { MIN, MAX, TARGET, fitSlide, fitAll };
})();

// Tab component helper. Groups each bar's sibling .tab-content panels into one
// .tab-panels stack (theme.css puts them in a single grid cell), so the stack is as tall
// as the tallest panel and switching tabs never moves the bar or re-centers the slide.
// Runs on DOMContentLoaded before SlideFramework.init(), i.e. before the first fit.
// The self-contained .tab-set pattern (authoring-rules.md: inline onclick toggling the
// hidden attribute on sibling .tc panels) gets the same stack; its handler still finds
// the panels because it searches the parent's descendants.
function stackTabSetPanels() {
  document.querySelectorAll('.tab-set').forEach(set => {
    const container = set.parentElement;
    if (!container || container.querySelector(':scope > .tab-panels')) return;
    const panels = Array.from(container.children).filter(c => c.classList.contains('tc'));
    if (panels.length < 2) return;
    const stack = document.createElement('div');
    stack.className = 'tab-panels';
    container.insertBefore(stack, panels[0]);
    panels.forEach(p => stack.appendChild(p));
  });
}

function initTabs() {
  stackTabSetPanels();
  document.querySelectorAll('.tab-bar').forEach(bar => {
    const tabs = bar.querySelectorAll('.tab-btn');
    const container = bar.parentElement;
    if (container && !container.querySelector(':scope > .tab-panels')) {
      const panels = Array.from(container.children).filter(c => c.classList.contains('tab-content'));
      if (panels.length > 1) {
        const stack = document.createElement('div');
        stack.className = 'tab-panels';
        container.insertBefore(stack, panels[0]);
        panels.forEach(p => stack.appendChild(p));
      }
    }
    tabs.forEach(tab => {
      tab.addEventListener('click', () => {
        const target = tab.dataset.tab;
        tabs.forEach(t => t.classList.remove('active'));
        tab.classList.add('active');
        container.querySelectorAll('.tab-content').forEach(c => {
          c.classList.toggle('active', c.dataset.tab === target);
        });
        const s = tab.closest('.slide');
        if (s && window.ReactiveFit) window.ReactiveFit.fitSlide(s, { force: true, shrinkOnly: true });
      });
    });
  });
}

// Checklist helper with expand/collapse for detail blocks
function initChecklists() {
  document.querySelectorAll('.checklist li').forEach(item => {
    item.addEventListener('click', (e) => {
      // Don't toggle if clicking inside the detail block
      if (e.target.closest('.checklist-detail')) return;
      item.classList.toggle('checked');
      // Expand/collapse detail block if present
      const detail = item.querySelector('.checklist-detail');
      if (detail) {
        // The detail adds or removes height after the slide was fitted: re-fit
        // shrink-only on expand (never scroll), fully once it has collapsed again.
        const slide = item.closest('.slide');
        if (item.classList.contains('checked')) {
          detail.style.display = 'block';
          detail.style.maxHeight = detail.scrollHeight + 'px';
          if (slide && window.ReactiveFit) window.ReactiveFit.fitSlide(slide, { force: true, shrinkOnly: true });
        } else {
          detail.style.maxHeight = '0';
          setTimeout(() => {
            detail.style.display = 'none';
            if (slide && window.ReactiveFit) window.ReactiveFit.fitSlide(slide, { force: true });
          }, 300);
        }
      }
    });
  });
}

// Compare toggle helper (supports side-by-side and toggle modes)
function initCompareToggles() {
  document.querySelectorAll('.compare-toggle').forEach(toggle => {
    const btns = toggle.querySelectorAll('.compare-btn');
    const container = toggle.parentElement;
    const isSideBySide = container.dataset.compareMode === 'side-by-side';

    btns.forEach(btn => {
      btn.addEventListener('click', () => {
        const target = btn.dataset.compare;
        btns.forEach(b => b.classList.remove('active'));
        btn.classList.add('active');

        if (isSideBySide) {
          // Side-by-side: both panels stay visible, highlight selected
          container.querySelectorAll('.compare-content').forEach(c => {
            c.classList.remove('compare-highlight');
            if (c.dataset.compare === target) {
              c.classList.add('compare-highlight');
            }
          });
        } else {
          // Toggle mode: show only selected panel
          container.querySelectorAll('.compare-content').forEach(c => {
            c.classList.toggle('active', c.dataset.compare === target);
          });
        }
        const s = btn.closest('.slide');
        if (s && window.ReactiveFit) window.ReactiveFit.fitSlide(s, { force: true, shrinkOnly: true });
      });
    });
  });
}

// Auto-init once the DOM is parsed; runs before SlideFramework.init() (remarp-start.js comes later).
(function () {
  const run = () => {
    initTabs();
    initChecklists();
    initCompareToggles();
  };
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', run);
  else run();
})();
