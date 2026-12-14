/**
 * Presenter View - Dual window slide presentation with notes, timer, and sync
 * Press 'N' to open presenter view (handled by SlideFramework)
 * Draggable splitters between slides/notes and current/next slide
 * Copies main document stylesheets for faithful slide preview rendering
 */
/**
 * Presenter step cue text: what the next Down press will do on the current slide.
 * Pure: info comes from SlideFramework.getStepInfo, lang from the deck's <html lang>.
 */
function stepCueText(info, lang) {
  const ko = typeof lang === 'string' && lang.toLowerCase().startsWith('ko');
  const T = ko ? {
    more: (c, t) => `↓ 다음 단계 있음 (지금 ${c}/${t})`,
    last: (t) => `✓ 마지막 단계 (${t}/${t}), 누르면 다음 슬라이드`,
    none: '✓ 단계 없음, 누르면 다음 슬라이드',
    items: (c, t) => `→ 다음 항목 있음 (${c}/${t})`,
    has: '↓ 이 장에 단계가 있음'
  } : {
    more: (c, t) => `↓ more steps (now ${c}/${t})`,
    last: (t) => `✓ last step (${t}/${t}), the next press moves on`,
    none: '✓ no steps, the next press moves on',
    items: (c, t) => `→ more items (${c}/${t})`,
    has: '↓ this slide has steps'
  };
  if (!info || info.kind === 'none') return T.none;
  const known = Number.isFinite(info.cur) && Number.isFinite(info.total);
  if (info.kind === 'fragment') {
    return info.more ? T.items(info.cur, info.total) : T.last(info.total);
  }
  if (!known) return T.has;
  return info.more ? T.more(info.cur, info.total) : T.last(info.total);
}

class PresenterView {
  constructor(framework) {
    this.framework = framework;
    this.presenterWindow = null;
    this.channel = new BroadcastChannel('slide-sync');
    this.startTime = null;
    this.timerInterval = null;
    this.windowId = 'main';
    this.fragmentObserver = null;
    this.fragmentRenderTimer = null;
    this._pen = null;
    this._noteEdit = null;
    this._cueHandler = null;
    this.setupSync();
  }

  setupSync() {
    this.channel.onmessage = (e) => {
      if (e.data.type === 'goto' && e.data.source !== this.windowId) {
        this.framework.showSlide(e.data.index, true);
        if (this.presenterWindow && !this.presenterWindow.closed) {
          this.updatePresenterView();
        }
      }
    };
  }

  broadcastSlideChange(index) {
    this.channel.postMessage({
      type: 'goto',
      index: index,
      source: this.windowId
    });
  }

  open() {
    if (this.presenterWindow && !this.presenterWindow.closed) {
      this.presenterWindow.focus();
      return;
    }
    // A window closed without pagehide still holds a surface: drop it first.
    this._destroyPen();

    const html = this.createPresenterHTML();
    const win = window.open('', 'presenter', 'width=1200,height=800');
    if (!win) {
      // Pop-up blocked: say so instead of failing silently on win.document.
      const ko = (document.documentElement.lang || '').toLowerCase().startsWith('ko');
      window.alert(ko
        ? '브라우저가 발표자 창 팝업을 차단했습니다. 주소창의 팝업 차단 아이콘에서 이 사이트를 허용한 뒤 N을 다시 누르세요.'
        : 'The browser blocked the presenter window pop-up. Allow pop-ups for this site, then press N again.');
      return;
    }
    this.presenterWindow = win;
    this.presenterWindow.document.write(html);
    this.presenterWindow.document.close();

    const presenterRoot = this.presenterWindow.document.documentElement;
    presenterRoot.lang = document.documentElement.lang;
    presenterRoot.className = document.documentElement.className;
    // Module-scoped CSS (e.g. detail terms) keys off this attribute; keep the preview identical.
    const modules = document.documentElement.getAttribute('data-rp-modules');
    if (modules !== null) presenterRoot.setAttribute('data-rp-modules', modules);
    presenterRoot.style.setProperty(
      'font-size',
      getComputedStyle(document.documentElement).fontSize,
      'important'
    );

    if (!this.startTime) {
      this.startTime = Date.now();
    }

    // Expose scale update callback for presenter window's splitter script
    window.__pvScaleUpdate = () => this._updateAllScales();

    this.setupPresenterControls();
    this._attachStepCue();
    this._attachPen();
    this.startTimer();

    // Defer first render to allow presenter window layout to calculate
    setTimeout(() => this.updatePresenterView(), 300);
  }

  _collectStyleSheets() {
    let sheets = '';
    document.querySelectorAll('link[rel="stylesheet"]').forEach(link => {
      sheets += `<link rel="stylesheet" href="${link.href}">\n`;
    });
    document.querySelectorAll('style').forEach(style => {
      sheets += `<style>${style.textContent}</style>\n`;
    });
    return sheets;
  }

  // Pen canvas and badge styles. A deck that links deck-pen.css already has
  // them copied by _collectStyleSheets; otherwise link the file next to deck-pen.js.
  _penStyleSheet() {
    const pen = window.DeckPen;
    if (!pen || !pen.controller || !pen.cssHref) return '';
    if (document.querySelector('link[rel="stylesheet"][href*="deck-pen.css"]')) return '';
    const inline = Array.from(document.querySelectorAll('style'))
      .some(style => style.textContent.indexOf('.rp-pen-canvas') >= 0);
    return inline ? '' : `<link rel="stylesheet" href="${pen.cssHref}">\n`;
  }

  createPresenterHTML() {
    const styleSheets = this._collectStyleSheets() + this._penStyleSheet();
    const baseHref = window.location.href.split('#')[0];

    return `<!DOCTYPE html>
<html><head>
<meta charset="UTF-8">
<base href="${baseHref}">
<title>Presenter View - ${document.title}</title>
${styleSheets}
<style>
  /* === Presenter chrome tokens ===
     The presenter chrome is a fixed dark surface whatever the deck theme, so its text
     colors are scoped here instead of reading the copied deck tokens (the light theme's
     --text-secondary is a dark grey meant for white slides). */
  :root {
    --pv-text-muted: #9ba1b8;  /* 7.4:1 on the #0f0f1a nav */
    --pv-on-accent: #1a1a2e;   /* dark text on the orange step-mark badge, 5.7:1 */
  }

  /* === Override theme.css globals for presenter window === */
  body {
    background: #1a1a2e !important;
    color: #e8eaf0 !important;
    height: 100vh !important;
    width: auto !important;
    display: flex !important;
    flex-direction: column !important;
    overflow: hidden !important;
    user-select: none !important;
    align-items: stretch !important;
    justify-content: stretch !important;
    margin: 0 !important;
  }

  /* === Presenter UI === */
  .presenter-topbar,
  .presenter-notes,
  .presenter-nav {
    font-family: 'Pretendard Variable', Pretendard, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif;
    font-size: 16px;
  }
  .presenter-topbar {
    display: flex;
    justify-content: space-between;
    align-items: center;
    padding: 8px 20px;
    background: #0f0f1a;
    border-bottom: 1px solid #2d3250;
    flex-shrink: 0;
  }
  .presenter-timer {
    font-family: 'JetBrains Mono', monospace;
    font-size: 24px;
    color: var(--accent, #ec7211);
  }
  .presenter-counter {
    font-family: 'JetBrains Mono', monospace;
    font-size: 17.6px;
    color: #9ba1b8;
  }
  .presenter-title {
    font-size: 16px;
    color: #6b7194;
    max-width: 400px;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .presenter-content {
    flex: 1;
    display: flex;
    flex-direction: column;
    overflow: hidden;
    min-height: 0;
  }

  .presenter-slides {
    display: flex;
    overflow: hidden;
    min-height: 80px;
  }
  .presenter-current {
    position: relative;
    background: #0f1117;
    overflow: hidden;
    min-width: 100px;
  }
  .presenter-next {
    position: relative;
    background: #0a0a12;
    overflow: hidden;
    min-width: 60px;
  }
  .slide-label {
    position: absolute;
    top: 6px;
    left: 10px;
    font-size: 11.2px;
    color: #6b7194;
    background: rgba(15, 17, 23, 0.9);
    padding: 2px 8px;
    border-radius: 4px;
    z-index: 10;
  }
  .slide-preview {
    width: 100%;
    height: 100%;
    overflow: hidden;
    position: relative;
  }

  /* === Slide preview scaler === */
  .slide-scaler {
    position: absolute;
    top: 0;
    left: 0;
    transform-origin: top left;
    overflow: hidden;
    background: var(--bg-primary, #0f1117);
    border-radius: 4px;
  }
  .slide-scaler .slide-deck {
    width: 100% !important;
    height: 100% !important;
    max-width: none !important;
    max-height: none !important;
    position: relative !important;
    overflow: hidden !important;
    margin: 0 !important;
  }
  .slide-scaler .slide {
    display: flex !important;
    opacity: 1 !important;
    position: absolute !important;
    inset: 0 !important;
    animation: none !important;
    transition: none !important;
  }
  /* Hide framework chrome in previews */
  .slide-scaler .progress-bar,
  .slide-scaler .slide-counter,
  .slide-scaler .slide-footer,
  .slide-scaler .slide-logo,
  .slide-scaler .nav-hint {
    display: none !important;
  }
  .slide-scaler .rp-detail {
    text-decoration: none !important;
  }
  .slide-scaler .rp-detail::after {
    visibility: hidden !important;
  }

  /* === Splitters === */
  .splitter-v {
    width: 6px;
    background: #2d3250;
    cursor: col-resize;
    flex-shrink: 0;
    position: relative;
    transition: background 150ms;
  }
  .splitter-v:hover, .splitter-v.dragging {
    background: var(--accent, #ec7211);
  }
  .splitter-v::after {
    content: '';
    position: absolute;
    top: 50%;
    left: 1px;
    width: 4px;
    height: 32px;
    transform: translateY(-50%);
    border-left: 1px solid #6b7194;
    border-right: 1px solid #6b7194;
  }

  .splitter-h {
    height: 6px;
    background: #2d3250;
    cursor: row-resize;
    flex-shrink: 0;
    position: relative;
    transition: background 150ms;
  }
  .splitter-h:hover, .splitter-h.dragging {
    background: var(--accent, #ec7211);
  }
  .splitter-h::after {
    content: '';
    position: absolute;
    left: 50%;
    top: 1px;
    height: 4px;
    width: 32px;
    transform: translateX(-50%);
    border-top: 1px solid #6b7194;
    border-bottom: 1px solid #6b7194;
  }

  /* === Notes === */
  .presenter-notes {
    overflow-y: auto;
    padding: 14px 24px;
    background: #0f0f1a;
    min-height: 80px;
  }
  .presenter-notes h3 {
    font-size: 12.8px;
    color: #6b7194;
    margin-bottom: 8px;
    text-transform: uppercase;
    letter-spacing: 0.05em;
  }
  .presenter-notes .notes-header {
    display: flex;
    align-items: center;
    gap: 12px;
    margin-bottom: 8px;
  }
  .presenter-notes .timing-badge {
    display: inline-flex;
    align-items: center;
    gap: 4px;
    padding: 4px 10px;
    background: var(--accent-subtle, rgba(236, 114, 17, 0.15));
    border: 1px solid var(--accent, #ec7211);
    border-radius: 12px;
    font-size: 12px;
    color: var(--accent, #ec7211);
    font-family: 'JetBrains Mono', monospace;
  }
  .presenter-notes .notes-content {
    font-size: 20.8px;
    line-height: 1.7;
    color: #dde0e8;
    word-break: keep-all;
  }
  .presenter-notes .notes-content p { margin: 0.5em 0; }
  .presenter-notes .notes-content ul, .presenter-notes .notes-content ol {
    margin: 0.5em 0;
    padding-left: 1.5em;
  }
  .presenter-notes .notes-content li { margin: 0.3em 0; }
  .presenter-notes .notes-content .rp-step-mark {
    display: inline-block;
    background: var(--accent, #ec7211);
    color: var(--pv-on-accent);
    font-weight: 700;
    padding: 0 0.35em;
    border-radius: 0.3em;
    line-height: 1.3;
  }
  .presenter-notes .notes-content strong { color: #fff; font-weight: 600; }
  .presenter-notes .notes-content code {
    background: var(--accent-subtle, rgba(236, 114, 17, 0.15));
    padding: 2px 6px;
    border-radius: 4px;
    font-family: 'JetBrains Mono', monospace;
    font-size: 0.9em;
  }

  /* === Notes editing === */
  .presenter-notes .notes-header .notes-spacer { flex: 1; }
  .presenter-notes .notes-edited {
    padding: 2px 8px;
    border: 1px solid #6b7194;
    border-radius: 10px;
    font-size: 11.5px;
    color: #9aa0c0;
  }
  .presenter-notes .notes-header button {
    padding: 3px 12px;
    border: 1px solid #2d3250;
    border-radius: 6px;
    background: #232740;
    color: #e8eaf0;
    cursor: pointer;
    font-size: 12px;
  }
  .presenter-notes .notes-header button:hover {
    background: var(--accent-subtle, rgba(236, 114, 17, 0.15));
    border-color: var(--accent, #ec7211);
  }
  .presenter-notes .notes-header [hidden] { display: none; }
  .presenter-notes .notes-content { cursor: text; }
  .presenter-notes .notes-editor {
    box-sizing: border-box;
    width: 100%;
    min-height: 12em;
    padding: 10px 12px;
    border: 1px solid var(--accent, #ec7211);
    border-radius: 6px;
    background: #14142a;
    color: #dde0e8;
    font: inherit;
    font-size: 18px;
    line-height: 1.6;
    resize: vertical;
  }

  /* === Cue Markers === */
  .cue-markers {
    display: flex;
    gap: 8px;
    margin-bottom: 12px;
    flex-wrap: wrap;
  }
  .cue-marker {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    padding: 6px 12px;
    border-radius: 6px;
    font-size: 12.8px;
    font-weight: 500;
  }
  .cue-marker.demo {
    background: rgba(116, 185, 255, 0.15);
    color: #74b9ff;
    border: 1px solid rgba(116, 185, 255, 0.3);
  }
  .cue-marker.pause {
    background: rgba(253, 203, 110, 0.15);
    color: #fdcb6e;
    border: 1px solid rgba(253, 203, 110, 0.3);
  }
  .cue-marker.question {
    background: rgba(0, 184, 148, 0.15);
    color: #00b894;
    border: 1px solid rgba(0, 184, 148, 0.3);
  }
  .cue-marker.transition {
    background: var(--accent-subtle, rgba(236, 114, 17, 0.15));
    color: var(--accent, #ec7211);
    border: 1px solid var(--accent, #ec7211);
  }

  /* === Nav === */
  .presenter-nav {
    display: flex;
    justify-content: center;
    gap: 12px;
    flex-wrap: wrap;
    padding: 8px;
    background: #0f0f1a;
    border-top: 1px solid #2d3250;
    flex-shrink: 0;
  }
  #p-step-cue {
    flex: 0 0 100%;
    text-align: center;
    font-size: 13.6px;
    color: var(--pv-text-muted);
    min-height: 1.4em;
  }
  #p-step-cue[data-more="1"] {
    color: var(--accent, #ec7211);
    font-weight: 600;
  }
  .presenter-nav button {
    padding: 6px 20px;
    border: 1px solid #2d3250;
    border-radius: 6px;
    background: #232740;
    color: #e8eaf0;
    cursor: pointer;
    font-size: 13.6px;
    transition: all 150ms ease;
  }
  .presenter-nav button:hover {
    background: var(--accent-subtle, rgba(236, 114, 17, 0.15));
    border-color: var(--accent, #ec7211);
  }
  .end-message {
    display: flex;
    align-items: center;
    justify-content: center;
    height: 100%;
    color: #6b7194;
    font-style: italic;
  }

  .drag-overlay {
    display: none;
    position: fixed;
    inset: 0;
    z-index: 9999;
  }
  .drag-overlay.active { display: block; }
</style>
</head><body>

<div class="presenter-topbar">
  <span class="presenter-title" id="p-title"></span>
  <span class="presenter-timer" id="p-timer">00:00:00</span>
  <span class="presenter-counter" id="p-counter"></span>
</div>

<div class="presenter-content" id="p-content">
  <div class="presenter-slides" id="p-slides">
    <div class="presenter-current" id="p-current-wrap">
      <span class="slide-label">Current Slide</span>
      <div class="slide-preview" id="p-current"></div>
    </div>
    <div class="splitter-v" id="splitter-v"></div>
    <div class="presenter-next" id="p-next-wrap">
      <span class="slide-label">Next Slide</span>
      <div class="slide-preview" id="p-next"></div>
    </div>
  </div>
  <div class="splitter-h" id="splitter-h"></div>
  <div class="presenter-notes" id="p-notes-wrap">
    <div class="notes-header">
      <h3>Speaker Notes</h3>
      <span class="timing-badge" id="p-timing" style="display:none;">
        <span>Target:</span>
        <span id="p-timing-value">0 min</span>
      </span>
      <span class="notes-spacer"></span>
      <span class="notes-edited" id="p-note-edited" hidden>Edited</span>
      <button id="p-note-reset" hidden>Reset to original</button>
      <button id="p-note-edit" aria-pressed="false" title="Edit notes (double-click the notes). Ctrl+Enter saves, Esc cancels.">Edit notes</button>
    </div>
    <div class="cue-markers" id="p-cues"></div>
    <div class="notes-content" id="p-notes">No notes for this slide.</div>
  </div>
</div>

<div class="presenter-nav">
  <button id="p-prev">&larr; Previous</button>
  <button id="p-hide-btn" aria-pressed="false">Hide slide</button>
  <button id="p-next-btn">Next &rarr;</button>
  <div id="p-step-cue" role="status" data-more="0"></div>
</div>

<div class="drag-overlay" id="drag-overlay"></div>

<script>
(function() {
  var overlay = document.getElementById('drag-overlay');

  // --- Horizontal splitter (slides vs notes) ---
  var hSplitter = document.getElementById('splitter-h');
  var content = document.getElementById('p-content');
  var slidesRow = document.getElementById('p-slides');
  var notesWrap = document.getElementById('p-notes-wrap');

  var hRatio = parseFloat(localStorage.getItem('pv-h-ratio') || '0.55');
  applyHRatio(hRatio);

  function applyHRatio(r) {
    r = Math.max(0.15, Math.min(0.85, r));
    slidesRow.style.flex = '0 0 ' + (r * 100) + '%';
    notesWrap.style.flex = '1 1 0%';
  }

  var hDragging = false;
  hSplitter.addEventListener('mousedown', function(e) {
    e.preventDefault();
    hDragging = true;
    hSplitter.classList.add('dragging');
    overlay.classList.add('active');
    overlay.style.cursor = 'row-resize';
  });

  // --- Vertical splitter (current vs next) ---
  var vSplitter = document.getElementById('splitter-v');
  var currentWrap = document.getElementById('p-current-wrap');
  var nextWrap = document.getElementById('p-next-wrap');

  var vRatio = parseFloat(localStorage.getItem('pv-v-ratio') || '0.55');
  applyVRatio(vRatio);

  function applyVRatio(r) {
    r = Math.max(0.2, Math.min(0.85, r));
    currentWrap.style.flex = '0 0 ' + (r * 100) + '%';
    nextWrap.style.flex = '1 1 0%';
  }

  var vDragging = false;
  vSplitter.addEventListener('mousedown', function(e) {
    e.preventDefault();
    vDragging = true;
    vSplitter.classList.add('dragging');
    overlay.classList.add('active');
    overlay.style.cursor = 'col-resize';
  });

  // --- Shared mousemove / mouseup ---
  document.addEventListener('mousemove', function(e) {
    if (hDragging) {
      var rect = content.getBoundingClientRect();
      var y = e.clientY - rect.top;
      hRatio = y / rect.height;
      applyHRatio(hRatio);
    }
    if (vDragging) {
      var rect = slidesRow.getBoundingClientRect();
      var x = e.clientX - rect.left;
      vRatio = x / rect.width;
      applyVRatio(vRatio);
    }
  });

  document.addEventListener('mouseup', function() {
    if (hDragging) {
      hDragging = false;
      hSplitter.classList.remove('dragging');
      localStorage.setItem('pv-h-ratio', String(Math.max(0.15, Math.min(0.85, hRatio))));
    }
    if (vDragging) {
      vDragging = false;
      vSplitter.classList.remove('dragging');
      localStorage.setItem('pv-v-ratio', String(Math.max(0.2, Math.min(0.85, vRatio))));
    }
    overlay.classList.remove('active');
    overlay.style.cursor = '';
    // Notify opener to recalculate preview scales after splitter drag
    try { window.opener && window.opener.__pvScaleUpdate && window.opener.__pvScaleUpdate(); } catch(e) {}
  });
})();
</script>
</body></html>`;
  }

  setupPresenterControls() {
    const win = this.presenterWindow;
    const doc = win.document;

    doc.getElementById('p-prev').onclick = () => {
      this.framework.prev();
      this.broadcastSlideChange(this.framework.currentSlide);
      this.updatePresenterView();
    };

    doc.getElementById('p-hide-btn').onclick = () => {
      this.framework.toggleHidden();
      this.updatePresenterView();
    };

    // Notes editing. mousedown must not blur the textarea, or the click would
    // find it already committed.
    const noteEditBtn = doc.getElementById('p-note-edit');
    const noteResetBtn = doc.getElementById('p-note-reset');
    [noteEditBtn, noteResetBtn].forEach(btn => btn.addEventListener('mousedown', (e) => e.preventDefault()));
    noteEditBtn.onclick = () => {
      if (this._noteEdit) this._commitNoteEdit();
      else this._beginNoteEdit();
    };
    noteResetBtn.onclick = () => this._resetNote();
    doc.getElementById('p-notes').addEventListener('dblclick', () => this._beginNoteEdit());

    doc.getElementById('p-next-btn').onclick = () => {
      this.framework.next();
      this.broadcastSlideChange(this.framework.currentSlide);
      this.updatePresenterView();
    };

    doc.addEventListener('keydown', (e) => {
      const tag = e.target && e.target.tagName;
      if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' ||
          (e.target && e.target.isContentEditable)) return;

      const action = this.framework.getKeyAction(e.key, e.code);
      switch (action) {
        case 'next':
        case 'prev':
        case 'down':
        case 'up':
        case 'first':
        case 'last':
          e.preventDefault();
          // Remote steps do not pass through the deck's overlay key listeners.
          // Dismiss blocking panels without moving focus out of this window.
          if (window.DeckOverlay) {
            window.DeckOverlay.closeSearch(false);
            window.DeckOverlay.closeDetail(false);
          }
          this.framework.handleNavigationAction(action);
          // Steps may change the current slide without triggering showSlide().
          this.updatePresenterView();
          break;
        case 'theme':
          if (e.repeat || e.ctrlKey || e.metaKey || e.altKey) break;
          e.preventDefault();
          this.framework.toggleTheme();
          this.updatePresenterView();
          break;
        case 'hide':
          if (e.repeat || e.ctrlKey || e.metaKey || e.altKey) break;
          e.preventDefault();
          this.framework.toggleHidden();
          this.updatePresenterView();
          break;
      }
    });

    doc.getElementById('p-title').textContent = document.title;

    // Clicks in the current-slide preview run on the live slide in the deck
    // window. #p-current persists across renders (only its children are
    // replaced), so one delegated listener is enough. #p-next stays inert.
    const current = doc.getElementById('p-current');
    current.addEventListener('click', (e) => this._forwardPreviewClick(e));
    current.addEventListener('pointerdown', () => { this._previewPointerDown = true; });
    // The release may land anywhere in the presenter window; blur covers a
    // release that never reaches it.
    doc.addEventListener('pointerup', () => this._releasePreviewPointer());
    doc.addEventListener('pointercancel', () => this._releasePreviewPointer());
    win.addEventListener('blur', () => this._releasePreviewPointer());

    // Recalculate scales on presenter window resize
    win.addEventListener('resize', () => this._updateAllScales());
    // Closing the presenter window drops its pen surface; the ink stays in the deck.
    win.addEventListener('pagehide', () => {
      if (this.presenterWindow === win) {
        this._commitNoteEdit();
        this._destroyPen();
        this._detachStepCue();
      }
    });
  }

  // The cue lives in the presenter window but its triggers are document events in
  // this (deck) window, so the listeners are tracked and removed explicitly.
  _attachStepCue() {
    this._detachStepCue();
    const handler = () => {
      if (!this.presenterWindow || this.presenterWindow.closed) {
        this._detachStepCue();
        return;
      }
      this._renderStepCue(this.presenterWindow.document);
    };
    this._cueHandler = handler;
    ['rp:slidechange', 'rp:slideshown', 'rp:stepchange'].forEach(
      (name) => document.addEventListener(name, handler));
  }

  _detachStepCue() {
    if (!this._cueHandler) return;
    const handler = this._cueHandler;
    this._cueHandler = null;
    ['rp:slidechange', 'rp:slideshown', 'rp:stepchange'].forEach(
      (name) => document.removeEventListener(name, handler));
  }

  _renderStepCue(doc) {
    const box = doc && doc.getElementById('p-step-cue');
    if (!box) return;
    let info = null;
    try {
      info = this.framework.getStepInfo();
    } catch (e) {
      info = { kind: 'action', cur: null, total: null, more: true };
    }
    let text;
    try {
      text = stepCueText(info, document.documentElement.lang);
    } catch (e) {
      text = stepCueText({ kind: 'action', cur: null, total: null, more: true }, 'en');
    }
    box.textContent = text;
    box.setAttribute('data-more', info && info.more && info.kind !== 'none' ? '1' : '0');
  }

  // Pen surface over the scaled current-slide preview. The canvas, the badge and
  // the magnifier lens (inserted by attachSurface after the canvas) are siblings
  // of #p-current, which _renderSlidePreview empties on every update.
  // isPrimary binds the pen keys on this window in the capture phase, so they
  // run once, before the document-level navigation handler below.
  _attachPen() {
    const pen = window.DeckPen;
    if (!pen || !pen.controller || !pen.attachSurface) return;
    const doc = this.presenterWindow.document;
    const wrap = doc.getElementById('p-current-wrap');
    const controller = pen.controller;

    const canvas = doc.createElement('canvas');
    canvas.id = 'rp-pen-canvas';
    canvas.className = 'rp-overlay-ui rp-pen-canvas';
    canvas.setAttribute('aria-hidden', 'true');
    wrap.appendChild(canvas);

    const badgeEl = doc.createElement('div');
    badgeEl.id = 'rp-pen-badge';
    if (document.documentElement.lang) badgeEl.lang = document.documentElement.lang;
    wrap.appendChild(badgeEl);
    const badge = pen.buildBadge(badgeEl);

    const placeBadge = () => {
      const r = this._penRect();
      badgeEl.style.left = `${r.left}px`;
      badgeEl.style.top = `${r.top}px`;
    };
    // The presenter always sees the badge; audienceBadge only hides the deck one.
    const syncBadge = () => {
      badge.update(controller.active);
      placeBadge();
    };

    const surface = pen.attachSurface({
      doc: doc,
      canvas: canvas,
      getRect: () => this._penRect(),
      isPrimary: true,
      isInert: () => !(this._penRect().width > 0)
    });
    const unsubscribe = controller.onChange(syncBadge);
    syncBadge();

    this._pen = {
      redraw: () => {
        surface.redraw();
        placeBadge();
      },
      destroy: () => {
        unsubscribe();
        surface.destroy();
        canvas.remove();
        badgeEl.remove();
      }
    };
  }

  _destroyPen() {
    if (!this._pen) return;
    const pen = this._pen;
    this._pen = null;
    pen.destroy();
  }

  // Viewport rectangle (presenter window pixels) of the scaled slide inside
  // #p-current, from the same fit as _applyScale.
  _penRect() {
    const win = this.presenterWindow;
    const container = win && !win.closed && win.document.getElementById('p-current');
    if (!container) return { left: 0, top: 0, width: 0, height: 0 };
    const r = container.getBoundingClientRect();
    if (!(r.width > 0 && r.height > 0)) return { left: r.left, top: r.top, width: 0, height: 0 };
    const fit = this._fit(r.width, r.height);
    return {
      left: r.left + fit.offsetX,
      top: r.top + fit.offsetY,
      width: fit.width,
      height: fit.height
    };
  }

  // Forward a click on the clone in #p-current to the same element of the live
  // current slide. Links are not followed and disabled controls are skipped;
  // in pen mode the pen canvas owns the pointer, so nothing is forwarded.
  _forwardPreviewClick(e) {
    const container = e.currentTarget;
    const target = e.target;
    const cloneSlide = container && container.querySelector(
      ':scope > .slide-scaler > .slide-deck > .slide, :scope > .slide-scaler > .slide-deck > .rp-block > .slide');
    if (!cloneSlide || !target || target.nodeType !== 1 || !cloneSlide.contains(target)) return;
    e.preventDefault();
    const pen = window.DeckPen;
    if (pen && pen.controller && pen.controller.active) return;
    const anchor = target.closest('a[href]');
    if (anchor && cloneSlide.contains(anchor)) return;

    // The preview must show the current live slide; a press that outlived a
    // slide change (the re-render waits for the release) forwards nothing.
    const liveSlide = this.framework.slides[this.framework.currentSlide];
    if (!liveSlide || this._previewSource !== liveSlide) return;
    const live = this._livePathTarget(liveSlide, cloneSlide, target);
    if (!live || live.closest(':disabled')) return;
    if (typeof live.click === 'function') {
      live.click();
    } else {
      // SVG elements have no click(); dispatch an equivalent event.
      live.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, view: window }));
    }
  }

  // Replacing the pressed node between press and release makes the browser
  // drop the click (Chromium fires none), so while a pointer is down on
  // #p-current its re-render waits and runs once after the release, after
  // the click has been dispatched.
  _releasePreviewPointer() {
    if (!this._previewPointerDown) return;
    this._previewPointerDown = false;
    if (!this._deferredPreview) return;
    setTimeout(() => {
      const args = this._deferredPreview;
      this._deferredPreview = null;
      if (!args || this._previewPointerDown) {
        if (args) this._deferredPreview = args;
        return;
      }
      if (!this.presenterWindow || this.presenterWindow.closed) return;
      // The click may have navigated and re-rendered the preview already; a
      // render deferred for another slide would repaint the previous one.
      if (args.slide !== this.framework.slides[this.framework.currentSlide]) return;
      const container = this.presenterWindow.document.getElementById('p-current');
      if (container === args.container) this._renderSlidePreview(args.doc, container, args.slide, args.revealAll);
    }, 0);
  }

  // The element of liveSlide at the same child-index path as target inside
  // cloneSlide, or null when the structure differs.
  _livePathTarget(liveSlide, cloneSlide, target) {
    if (!liveSlide || !cloneSlide || !target) return null;
    const path = [];
    let node = target;
    while (node && node !== cloneSlide) {
      const parent = node.parentElement;
      if (!parent) return null;
      path.push(Array.prototype.indexOf.call(parent.children, node));
      node = parent;
    }
    if (node !== cloneSlide) return null;
    let live = liveSlide;
    let clone = cloneSlide;
    for (let i = path.length - 1; i >= 0; i--) {
      clone = clone.children[path[i]];
      live = live.children[path[i]];
      if (!live || !clone || live.tagName !== clone.tagName) return null;
    }
    return live;
  }

  updatePresenterView() {
    if (!this.presenterWindow || this.presenterWindow.closed) return;

    const doc = this.presenterWindow.document;
    const idx = this.framework.currentSlide;
    const slides = this.framework.slides;

    doc.getElementById('p-counter').textContent = `${idx + 1} / ${this.framework.totalSlides}`;
    this._renderStepCue(doc);

    // Current slide
    const currentEl = doc.getElementById('p-current');
    this._renderSlidePreview(doc, currentEl, slides[idx], false);
    this._observeCurrentSlide(slides[idx]);

    const hideBtn = doc.getElementById('p-hide-btn');
    if (hideBtn) {
      const hidden = this.framework.isHidden(idx);
      hideBtn.textContent = hidden ? 'Show slide' : 'Hide slide';
      hideBtn.setAttribute('aria-pressed', hidden ? 'true' : 'false');
    }

    // Next slide: the one Next will actually land on (hidden slides are skipped).
    const nextEl = doc.getElementById('p-next');
    const nextIdx = this.framework.nextVisibleIndex(idx, 1);
    if (nextIdx !== -1) {
      this._renderSlidePreview(doc, nextEl, slides[nextIdx], true);
    } else {
      nextEl.innerHTML = '<div class="end-message">End of presentation</div>';
    }

    // Notes, cues, and timing
    this.updateNotes(doc, idx);
  }

  updateNotes(doc, slideIndex) {
    const noteKey = slideIndex + 1;
    const notesData = (this.framework.presenterNotes || {})[noteKey];
    const notesEl = doc.getElementById('p-notes');
    const cuesEl = doc.getElementById('p-cues');
    const timingEl = doc.getElementById('p-timing');
    const timingValueEl = doc.getElementById('p-timing-value');

    // An edit started on another slide is saved to that slide before this one renders.
    if (this._noteEdit && this._noteEdit.index !== slideIndex) this._commitNoteEdit(false);

    // Handle notes - can be string or object { text, cues, timing }
    let notesText = 'No notes for this slide.';
    let cues = [];
    let timing = null;

    if (typeof notesData === 'string') {
      notesText = notesData;
    } else if (notesData && typeof notesData === 'object') {
      notesText = notesData.text || notesData.notes || 'No notes for this slide.';
      cues = notesData.cues || [];
      timing = notesData.timing || null;
    }

    // Also check slide element for data-cues and data-timing attributes
    const slide = this.framework.slides[slideIndex];
    if (slide) {
      const dataCues = slide.dataset.cues;
      const dataTiming = slide.dataset.timing;
      if (dataCues) {
        try {
          cues = JSON.parse(dataCues);
        } catch (e) { /* ignore parsing errors */ }
      }
      if (dataTiming) {
        timing = dataTiming;
      }
    }

    // Presenter edits replace the authored text (cues and timing stay authored).
    const override = this.framework.getNoteOverride(slideIndex);
    if (override !== undefined) notesText = override;

    // Render rich notes as HTML. An open editor on this slide is never replaced.
    if (!this._noteEdit) notesEl.innerHTML = this.renderRichNotes(notesText);
    this._syncNoteControls(doc, slideIndex);

    // Render cue markers
    this.renderCueMarkers(cuesEl, cues);

    // Render timing badge
    if (timing) {
      timingEl.style.display = 'inline-flex';
      timingValueEl.textContent = timing;
    } else {
      timingEl.style.display = 'none';
    }
  }

  _syncNoteControls(doc, slideIndex) {
    const overridden = this.framework.getNoteOverride(slideIndex) !== undefined;
    const editing = Boolean(this._noteEdit);
    const edited = doc.getElementById('p-note-edited');
    const reset = doc.getElementById('p-note-reset');
    const editBtn = doc.getElementById('p-note-edit');
    if (edited) edited.hidden = !overridden;
    if (reset) reset.hidden = !overridden;
    if (editBtn) {
      editBtn.textContent = editing ? 'Save notes' : 'Edit notes';
      editBtn.setAttribute('aria-pressed', editing ? 'true' : 'false');
    }
  }

  _beginNoteEdit() {
    if (this._noteEdit || !this.presenterWindow || this.presenterWindow.closed) return;
    const doc = this.presenterWindow.document;
    const index = this.framework.currentSlide;
    const notesEl = doc.getElementById('p-notes');

    const textarea = doc.createElement('textarea');
    textarea.className = 'notes-editor';
    textarea.value = this.framework.effectiveNoteText(index);
    textarea.setAttribute('aria-label', 'Speaker notes');
    textarea.spellcheck = false;
    textarea.addEventListener('keydown', (e) => {
      if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) {
        e.preventDefault();
        e.stopPropagation();
        this._commitNoteEdit();
      } else if (e.key === 'Escape') {
        e.preventDefault();
        e.stopPropagation();
        this._cancelNoteEdit();
      }
    });
    // A commit/cancel clears _noteEdit first, so the blur fired while the
    // textarea is removed finds nothing to do.
    textarea.addEventListener('blur', () => {
      if (this._noteEdit && this._noteEdit.textarea === textarea) this._commitNoteEdit();
    });

    this._noteEdit = { index: index, textarea: textarea };
    notesEl.innerHTML = '';
    notesEl.appendChild(textarea);
    this._syncNoteControls(doc, index);
    textarea.focus();
  }

  // rerender=false lets updateNotes (which is mid-render) do the drawing itself.
  _commitNoteEdit(rerender = true) {
    const edit = this._noteEdit;
    if (!edit) return;
    this._noteEdit = null;
    this.framework.setNoteOverride(edit.index, edit.textarea.value);
    if (rerender) this._rerenderNotes(edit.index);
  }

  _cancelNoteEdit() {
    const edit = this._noteEdit;
    if (!edit) return;
    this._noteEdit = null;
    this._rerenderNotes(edit.index);
  }

  _resetNote() {
    const index = this._noteEdit ? this._noteEdit.index : this.framework.currentSlide;
    this._noteEdit = null;
    this.framework.setNoteOverride(index, null);
    this._rerenderNotes(index);
  }

  _rerenderNotes(index) {
    if (!this.presenterWindow || this.presenterWindow.closed) return;
    this.updateNotes(this.presenterWindow.document, index);
  }

  renderRichNotes(text) {
    if (!text) return 'No notes for this slide.';

    // Convert markdown-like formatting to HTML. Escape first; the step-mark badge is
    // added after the escape so note text can never inject markup.
    const korean = /^ko/i.test((document.documentElement.lang || ''));
    const badge = `<span class="rp-step-mark" title="${korean ? '여기서 ↓' : 'press ↓ here'}">↓</span>`;
    // Meta layer: a [요약]/[출처]/[약어] line plus the bullet lines (-, * or • after
    // optional whitespace) right under it, up to a blank or non-bullet line, is not
    // script text. Same rule as check_deck.py NOTE_MARK_IN_META (step-guidance.md §3).
    let metaLayer = false;
    const escaped = text
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .split('\n')
      .map((line) => {
        if (/\[(요약|출처|약어)\]/.test(line)) { metaLayer = true; return line; }
        if (metaLayer && /^\s*[-*•]/.test(line)) return line;
        metaLayer = false;
        // A {...} marker span keeps a plain arrow; a ↓ after its closing } is script.
        return line.split(/(\{[^}]*\})/).map((part) => (
          part.startsWith('{') && part.endsWith('}') ? part : part.replace(/↓/g, badge)
        )).join('');
      })
      .join('\n');
    let html = escaped
      // Bold
      .replace(/\*\*(.+?)\*\*/g, '<strong>$1</strong>')
      // Inline code
      .replace(/`([^`]+)`/g, '<code>$1</code>')
      // Line breaks
      .replace(/\n/g, '<br>');

    // Handle bullet lists (lines starting with - or *)
    html = html.replace(/(<br>|^)([-*]\s)(.+?)(?=<br>[-*]\s|<br>[^-*]|$)/g, (match, br, bullet, content) => {
      return `${br}<li>${content}</li>`;
    });

    // Wrap consecutive <li> items in <ul>
    html = html.replace(/(<li>.*?<\/li>)+/g, '<ul>$&</ul>');

    return html;
  }

  renderCueMarkers(container, cues) {
    container.innerHTML = '';
    if (!cues || !Array.isArray(cues) || cues.length === 0) return;

    const cueIcons = {
      demo: { icon: '🎬', label: 'Demo' },
      pause: { icon: '⏸', label: 'Pause' },
      question: { icon: '❓', label: 'Question' },
      transition: { icon: '🔄', label: 'Transition' }
    };

    cues.forEach(cue => {
      const type = cue.type || cue;
      const label = cue.label || cueIcons[type]?.label || type;
      const icon = cueIcons[type]?.icon || '📌';

      const marker = document.createElement('div');
      marker.className = `cue-marker ${type}`;
      marker.innerHTML = `<span>${icon}</span><span>${label}</span>`;
      container.appendChild(marker);
    });
  }

  _canvasSize() {
    const liveDeck = this.framework.getDeck();
    const style = liveDeck ? getComputedStyle(liveDeck) : null;
    const computedRatioW = parseFloat(style?.getPropertyValue('--slide-ratio-w'));
    const computedRatioH = parseFloat(style?.getPropertyValue('--slide-ratio-h'));
    const ratioW = computedRatioW > 0 ? computedRatioW : 16;
    const ratioH = computedRatioH > 0 ? computedRatioH : 9;
    const h = 1080;
    return { w: Math.round(h * ratioW / ratioH), h: h };
  }

  _renderSlidePreview(doc, container, sourceSlide, revealAll) {
    if (container.id === 'p-current' && this._previewPointerDown) {
      this._deferredPreview = { doc: doc, container: container, slide: sourceSlide, revealAll: revealAll };
      return;
    }
    container.innerHTML = '';

    const canvas = this._canvasSize();
    const scaler = doc.createElement('div');
    scaler.className = 'slide-scaler';
    scaler.style.width = `${canvas.w}px`;
    scaler.style.height = `${canvas.h}px`;

    const deck = doc.createElement('div');
    const liveDeck = sourceSlide.closest('.slide-deck') || this.framework.getDeck();
    if (liveDeck) {
      deck.className = Array.from(liveDeck.classList)
        .filter(name => name !== 'overview-mode')
        .join(' ');
      if (liveDeck.hasAttribute('data-fit')) {
        deck.setAttribute('data-fit', liveDeck.getAttribute('data-fit'));
      }
      if (liveDeck.hasAttribute('lang')) {
        deck.lang = liveDeck.lang;
      }
    } else {
      deck.className = 'slide-deck';
    }

    const clone = sourceSlide.cloneNode(true);
    clone.className = sourceSlide.className;
    Array.from(clone.classList).forEach(className => {
      if (className === 'leaving' ||
          className === 'entering' ||
          className.startsWith('transition-')) {
        clone.classList.remove(className);
      }
    });
    clone.classList.add('active');
    // Emptied, not removed: _livePathTarget maps clicks back by child-index paths.
    clone.querySelectorAll('aside.notes').forEach(aside => { aside.textContent = ''; });
    if (revealAll) {
      clone.querySelectorAll('.fragment').forEach(fragment => {
        fragment.classList.add('visible');
      });
    }

    deck.appendChild(clone);
    scaler.appendChild(deck);
    container.appendChild(scaler);

    // Calculate centered scale to fit container
    const rect = container.getBoundingClientRect();
    if (rect.width > 0 && rect.height > 0) {
      this._applyScale(scaler, rect.width, rect.height);
    }
    if (container.id === 'p-current') {
      this._previewSource = sourceSlide;
      this._lastPreviewRender = Date.now();
      if (this._pen) this._pen.redraw();
    }
  }

  // Centred fit of the deck canvas into a container: scale, size and offset.
  _fit(containerW, containerH) {
    const canvas = this._canvasSize();
    const scale = Math.min(containerW / canvas.w, containerH / canvas.h);
    const width = canvas.w * scale;
    const height = canvas.h * scale;
    return {
      scale: scale,
      width: width,
      height: height,
      offsetX: (containerW - width) / 2,
      offsetY: (containerH - height) / 2
    };
  }

  _applyScale(scaler, containerW, containerH) {
    const fit = this._fit(containerW, containerH);
    scaler.style.transform = `translate(${fit.offsetX}px, ${fit.offsetY}px) scale(${fit.scale})`;
  }

  _observeCurrentSlide(slide) {
    if (this.fragmentObserver) {
      this.fragmentObserver.disconnect();
    }
    clearTimeout(this.fragmentRenderTimer);
    this.fragmentRenderTimer = null;
    if (!slide) return;

    // Any change in the live slide (classes, style, text, children) re-renders
    // the preview, coalesced to at most one render per 100 ms: the first
    // mutation schedules a render 50 to 100 ms out and later mutations wait for
    // it. Only the live slide is observed, never the clone, so a render cannot
    // trigger itself.
    this.fragmentObserver = new MutationObserver(() => {
      if (this.fragmentRenderTimer) return;
      const sinceLast = Date.now() - (this._lastPreviewRender || 0);
      const delay = Math.min(100, Math.max(50, 100 - sinceLast));
      this.fragmentRenderTimer = setTimeout(() => {
        this.fragmentRenderTimer = null;
        if (!this.presenterWindow || this.presenterWindow.closed) return;
        const currentEl = this.presenterWindow.document.getElementById('p-current');
        if (currentEl && slide === this.framework.slides[this.framework.currentSlide]) {
          this._renderSlidePreview(this.presenterWindow.document, currentEl, slide, false);
        }
      }, delay);
    });
    this.fragmentObserver.observe(slide, {
      attributes: true,
      childList: true,
      characterData: true,
      subtree: true
    });
  }

  _updateAllScales() {
    if (!this.presenterWindow || this.presenterWindow.closed) return;
    const doc = this.presenterWindow.document;

    doc.querySelectorAll('.slide-preview').forEach(container => {
      const scaler = container.querySelector('.slide-scaler');
      if (!scaler) return;
      const rect = container.getBoundingClientRect();
      if (rect.width > 0 && rect.height > 0) {
        this._applyScale(scaler, rect.width, rect.height);
      }
    });
    if (this._pen) this._pen.redraw();
  }

  startTimer() {
    if (this.timerInterval) return;

    this.timerInterval = setInterval(() => {
      if (!this.presenterWindow || this.presenterWindow.closed) {
        clearInterval(this.timerInterval);
        this.timerInterval = null;
        this._destroyPen();
        this._detachStepCue();
        return;
      }
      const elapsed = Date.now() - this.startTime;
      const el = this.presenterWindow.document.getElementById('p-timer');
      if (el) el.textContent = this.formatTime(elapsed);
    }, 1000);
  }

  formatTime(ms) {
    const s = Math.floor(ms / 1000);
    const h = Math.floor(s / 3600);
    const m = Math.floor((s % 3600) / 60);
    const sec = s % 60;
    return `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}:${String(sec).padStart(2, '0')}`;
  }

  destroy() {
    if (this.fragmentObserver) {
      this.fragmentObserver.disconnect();
      this.fragmentObserver = null;
    }
    clearTimeout(this.fragmentRenderTimer);
    this.fragmentRenderTimer = null;
    if (this.timerInterval) {
      clearInterval(this.timerInterval);
      this.timerInterval = null;
    }
    this._destroyPen();
    this._detachStepCue();
    if (this.presenterWindow && !this.presenterWindow.closed) {
      this.presenterWindow.close();
    }
    this.channel.close();
  }
}
