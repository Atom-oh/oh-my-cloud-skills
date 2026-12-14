/* Remarp framework 4.0. Built by scripts/build_framework.py from framework/src/. Do not edit. */
/* --- remarp-api.js --- */
/**
 * Remarp public API (window.Remarp). First chunk of remarp.js, so slide scripts and
 * later chunks can reach it. remarp-start.js sets Remarp.deck once the instance exists.
 */
(function () {
  'use strict';

  // Slide-script registrations made before SlideFramework.init(); bound to slides in init.
  const pending = [];
  const listeners = { change: [], step: [] };

  function slideAt(index) {
    const fw = api.deck;
    return fw && fw.slides ? fw.slides[index] || null : null;
  }

  function describe(index) {
    const slide = slideAt(index);
    if (!slide) return { index: index, id: null, block: null };
    const block = slide.closest('.rp-block');
    return {
      index: index,
      id: slide.dataset.rpId || null,
      block: (block && block.dataset.rpBlock) || slide.dataset.block || null
    };
  }

  function emit(event, index) {
    const payload = describe(index);
    listeners[event].slice().forEach(fn => {
      try { fn(payload); } catch (e) { console.error(e); }
    });
  }

  const api = {
    version: '4.0',
    deck: null,

    // target: the slide-script's <script> (document.currentScript) or the slide element.
    // handlers: { enter(slide), leave(slide), steps: { down(slide), up(slide), state(slide) } }.
    onSlide(target, handlers) {
      const fw = api.deck;
      if (fw && fw.initialized) fw.bindSlideScript(target, handlers || {});
      else pending.push({ target: target, handlers: handlers || {} });
    },

    // Internal: registrations not yet bound; SlideFramework.init takes them all.
    _takePending() {
      return pending.splice(0, pending.length);
    },

    // A 0-based index or a data-rp-id.
    go(indexOrId) {
      const fw = api.deck;
      if (!fw || !fw.slides) return;
      const index = typeof indexOrId === 'number'
        ? indexOrId
        : fw.slides.findIndex(s => s.dataset.rpId === String(indexOrId));
      if (index >= 0 && index < fw.slides.length) fw.goTo(index);
    },

    current() {
      return describe(api.deck ? api.deck.currentSlide : 0);
    },

    on(event, fn) {
      if (!listeners[event]) throw new Error('Remarp.on: unknown event ' + event);
      if (typeof fn === 'function') listeners[event].push(fn);
    }
  };

  document.addEventListener('rp:slidechange', e => emit('change', e.detail.index));
  document.addEventListener('rp:stepchange', e => emit('step', e.detail.index));

  window.Remarp = api;
})();
;
/* --- animation-utils.js --- */
/**
 * Reactive Presentation - Canvas/SVG Animation Utilities
 */

/* ── Color Helpers ── */
/* Canvas colors follow the active CSS theme (light default / .theme-dark /
   PPTX override) instead of assuming the historical dark palette. Values are
   resolved from the deck's computed custom properties; the literals below are
   only fallbacks for headless/partial contexts. */
/* Nearest theme scope of an element: decks may be light at the root with
   per-slide `.slide.theme-dark` scopes, so a canvas must resolve against its
   own enclosing scope, not the deck root. */
function _themeScopeOf(el) {
  try {
    return (el && el.closest && el.closest('.theme-dark, .theme-light, .preset-paper, .slide-deck'))
      || el || document.querySelector('.slide-deck') || document.documentElement;
  } catch (e) { return document.documentElement; }
}

function _cssColor(name, fallback, scope) {
  try {
    var root = scope ? _themeScopeOf(scope) : (document.querySelector('.slide-deck') || document.documentElement);
    var v = getComputedStyle(root).getPropertyValue(name).trim();
    return v || fallback;
  } catch (e) { return fallback; }
}

/* Colors key → CSS custom property it is resolved from. */
var THEME_COLOR_VARS = {
  bg: '--bg-primary', bgSecond: '--bg-secondary', surface: '--surface', border: '--border',
  accent: '--accent', accentLt: '--accent-light', green: '--green', yellow: '--yellow',
  red: '--red', blue: '--blue', cyan: '--cyan', pink: '--pink', orange: '--orange',
  textPri: '--text-primary', textSec: '--text-secondary', textMuted: '--text-muted'
};

/** Palette resolved at `el`'s nearest theme scope, as a NEW object (global
 *  Colors untouched). Canvas code inside a per-slide `.theme-dark` scope
 *  should draw with `themeColorsFor(canvas)` instead of the deck-level Colors. */
function themeColorsFor(el) {
  var out = Object.assign({}, Colors);
  Object.keys(THEME_COLOR_VARS).forEach(function(k) {
    out[k] = _cssColor(THEME_COLOR_VARS[k], Colors[k], el || undefined);
  });
  return out;
}

const Colors = {
  bg:        '#eaedee',
  bgSecond:  '#f2f3f3',
  surface:   '#f2f3f3',
  border:    '#d0d7dc',
  accent:    '#ec7211',
  accentLt:  '#ec7211',
  green:     '#037f0c',
  yellow:    '#8a5b00',
  red:       '#d91515',
  blue:      '#0972d3',
  cyan:      '#0891b2',
  pink:      '#d13d73',
  orange:    '#ec7211',
  textPri:   '#0f141a',
  textSec:   '#414d5c',
  textMuted: '#7d8998',
};

/** Re-resolve Colors from the live CSS theme (call after theme switches).
 *  Dispatches 'remarp:theme-colors' on document so canvas code can redraw
 *  with the new palette (already-painted static canvases do not repaint
 *  on their own).
 *  Pass a scope element to resolve against its nearest theme scope. */
function refreshThemeColors(scope) {
  Object.keys(THEME_COLOR_VARS).forEach(function(k) {
    Colors[k] = _cssColor(THEME_COLOR_VARS[k], Colors[k], scope);
  });
  if (typeof document !== 'undefined' && typeof CustomEvent === 'function') {
    document.dispatchEvent(new CustomEvent('remarp:theme-colors', { detail: Colors }));
  }
}
// Merge PPTX theme colors if available
if (window.__remarpTheme && window.__remarpTheme.colors) {
  const tc = window.__remarpTheme.colors;
  if (tc.accent1) Colors.pptxAccent1 = tc.accent1;
  if (tc.accent2) Colors.pptxAccent2 = tc.accent2;
  if (tc.accent3) Colors.pptxAccent3 = tc.accent3;
  if (tc.accent4) Colors.pptxAccent4 = tc.accent4;
  if (tc.accent5) Colors.pptxAccent5 = tc.accent5;
  if (tc.accent6) Colors.pptxAccent6 = tc.accent6;
  if (tc.dk1) Colors.pptxDk1 = tc.dk1;
  if (tc.lt1) Colors.pptxLt1 = tc.lt1;
  if (tc.dk2) Colors.pptxDk2 = tc.dk2;
  if (tc.lt2) Colors.pptxLt2 = tc.lt2;
}

if (typeof document !== 'undefined') {
  // Resolve immediately, AFTER the __remarpTheme merge above so the first
  // 'remarp:theme-colors' event already carries the pptx* keys. Head
  // stylesheets are loaded before body-end scripts execute, so canvas setup
  // code that runs next sees themed values.
  refreshThemeColors();
  // v4: SlideFramework.init() re-resolves once the deck root (.slide-deck) exists.
}

/** Color + alpha → rgba(). Handles #rgb, #rrggbb, and rgb()/rgba() inputs;
 *  anything else (named colors, etc.) passes through unchanged. */
function withAlpha(color, alpha) {
  var c = String(color).trim();
  var m8 = /^#([0-9a-f]{6})[0-9a-f]{2}$/i.exec(c);
  if (m8) c = '#' + m8[1];  // #rrggbbaa → drop embedded alpha, ours wins
  var m3 = /^#([0-9a-f])([0-9a-f])([0-9a-f])$/i.exec(c);
  if (m3) c = '#' + m3[1] + m3[1] + m3[2] + m3[2] + m3[3] + m3[3];
  var m6 = /^#([0-9a-f]{6})$/i.exec(c);
  if (m6) {
    var n = parseInt(m6[1], 16);
    return 'rgba(' + (n >> 16 & 255) + ',' + (n >> 8 & 255) + ',' + (n & 255) + ',' + alpha + ')';
  }
  var mrgb = /^rgba?\(\s*(\d+)[\s,]+(\d+)[\s,]+(\d+)/i.exec(c);
  if (mrgb) return 'rgba(' + mrgb[1] + ',' + mrgb[2] + ',' + mrgb[3] + ',' + alpha + ')';
  return color;
}

/** Resolve color reference - supports 'theme-accent1' style refs */
function resolveColor(ref) {
  if (typeof ref !== 'string') return ref;
  if (ref.startsWith('theme-')) {
    const key = 'pptx' + ref.slice(6).charAt(0).toUpperCase() + ref.slice(7);
    return Colors[key] || Colors.accent;
  }
  return Colors[ref] || ref;
}

/* ── Canvas Setup ── */
function setupCanvas(canvasId, width, height) {
  const canvas = document.getElementById(canvasId);
  if (!canvas) return null;
  const dpr = window.devicePixelRatio || 1;
  canvas.width = width * dpr;
  canvas.height = height * dpr;
  canvas.style.width = '100%';
  canvas.style.maxWidth = width + 'px';
  canvas.style.height = 'auto';
  canvas.style.aspectRatio = width + '/' + height;
  const ctx = canvas.getContext('2d');
  ctx.scale(dpr, dpr);
  return { canvas, ctx, width, height };
}

/* ── Drawing Primitives ── */
function drawRoundRect(ctx, x, y, w, h, r, fill, stroke) {
  ctx.beginPath();
  ctx.moveTo(x + r, y);
  ctx.lineTo(x + w - r, y);
  ctx.quadraticCurveTo(x + w, y, x + w, y + r);
  ctx.lineTo(x + w, y + h - r);
  ctx.quadraticCurveTo(x + w, y + h, x + w - r, y + h);
  ctx.lineTo(x + r, y + h);
  ctx.quadraticCurveTo(x, y + h, x, y + h - r);
  ctx.lineTo(x, y + r);
  ctx.quadraticCurveTo(x, y, x + r, y);
  ctx.closePath();
  if (fill) { ctx.fillStyle = fill; ctx.fill(); }
  if (stroke) { ctx.strokeStyle = stroke; ctx.lineWidth = 1.5; ctx.stroke(); }
}

function drawBox(ctx, x, y, w, h, label, color, textColor) {
  drawRoundRect(ctx, x, y, w, h, 8, color + '22', color);
  ctx.fillStyle = textColor || Colors.textPri;
  ctx.font = '600 13px Pretendard, sans-serif';
  ctx.textAlign = 'center';
  ctx.textBaseline = 'middle';

  // Word wrap for long labels
  const words = label.split(' ');
  const maxWidth = w - 12;
  let lines = [];
  let currentLine = words[0];

  for (let i = 1; i < words.length; i++) {
    const test = currentLine + ' ' + words[i];
    if (ctx.measureText(test).width < maxWidth) {
      currentLine = test;
    } else {
      lines.push(currentLine);
      currentLine = words[i];
    }
  }
  lines.push(currentLine);

  const lineHeight = 16;
  const startY = y + h / 2 - (lines.length - 1) * lineHeight / 2;
  lines.forEach((line, i) => {
    ctx.fillText(line, x + w / 2, startY + i * lineHeight);
  });
}

function drawArrow(ctx, x1, y1, x2, y2, color, dashed, showHead) {
  if (showHead === undefined) showHead = true;
  ctx.beginPath();
  if (dashed) ctx.setLineDash([6, 4]);
  else ctx.setLineDash([]);
  ctx.strokeStyle = color || Colors.accent;
  ctx.lineWidth = 2;
  ctx.moveTo(x1, y1);
  ctx.lineTo(x2, y2);
  ctx.stroke();
  ctx.setLineDash([]);

  // Arrowhead (skip when showHead is false, e.g. first segment of a routed arrow)
  if (!showHead) return;
  const angle = Math.atan2(y2 - y1, x2 - x1);
  const headLen = 10;
  ctx.beginPath();
  ctx.fillStyle = color || Colors.accent;
  ctx.moveTo(x2, y2);
  ctx.lineTo(x2 - headLen * Math.cos(angle - Math.PI / 6), y2 - headLen * Math.sin(angle - Math.PI / 6));
  ctx.lineTo(x2 - headLen * Math.cos(angle + Math.PI / 6), y2 - headLen * Math.sin(angle + Math.PI / 6));
  ctx.closePath();
  ctx.fill();
}

function drawOrthogonalArrow(ctx, points, color, dashed) {
  if (!points || points.length < 2) return;
  ctx.beginPath();
  if (dashed) ctx.setLineDash([6, 4]);
  else ctx.setLineDash([]);
  ctx.strokeStyle = color || Colors.accent;
  ctx.lineWidth = 2;
  ctx.moveTo(points[0].x, points[0].y);
  for (let i = 1; i < points.length; i++) {
    ctx.lineTo(points[i].x, points[i].y);
  }
  ctx.stroke();
  ctx.setLineDash([]);

  // Arrowhead on last segment
  const last = points[points.length - 1];
  const prev = points[points.length - 2];
  const angle = Math.atan2(last.y - prev.y, last.x - prev.x);
  const headLen = 10;
  ctx.beginPath();
  ctx.fillStyle = color || Colors.accent;
  ctx.moveTo(last.x, last.y);
  ctx.lineTo(last.x - headLen * Math.cos(angle - Math.PI / 6), last.y - headLen * Math.sin(angle - Math.PI / 6));
  ctx.lineTo(last.x - headLen * Math.cos(angle + Math.PI / 6), last.y - headLen * Math.sin(angle + Math.PI / 6));
  ctx.closePath();
  ctx.fill();
}

function drawCircle(ctx, x, y, r, fill, stroke) {
  ctx.beginPath();
  ctx.arc(x, y, r, 0, Math.PI * 2);
  if (fill) { ctx.fillStyle = fill; ctx.fill(); }
  if (stroke) { ctx.strokeStyle = stroke; ctx.lineWidth = 2; ctx.stroke(); }
}

function drawText(ctx, text, x, y, opts = {}) {
  ctx.fillStyle = opts.color || Colors.textPri;
  ctx.font = (opts.weight || '400') + ' ' + (opts.size || 13) + 'px ' + (opts.font || 'Pretendard, sans-serif');
  ctx.textAlign = opts.align || 'center';
  ctx.textBaseline = opts.baseline || 'middle';
  ctx.fillText(text, x, y);
}

/* ── Animation Loop Manager ── */
// Draws on requestAnimationFrame, with two guards for a window the browser has stopped
// painting (for example the deck window while the presenter window has focus):
//  - drawNow() draws once on demand; SlideFramework calls AnimationLoop.redrawAll() right
//    after a slide action (the Up/Down step keys) so a step shows without waiting for a frame.
//  - a 100 ms fallback timer keeps drawing while no frame has arrived for FALLBACK_AFTER_MS.
// The elapsed time handed to drawFn is always measured from start(), never accumulated per frame.
class AnimationLoop {
  constructor(drawFn) {
    this.drawFn = drawFn;
    this.running = false;
    this.rafId = null;
    this.timerId = null;
    this.startTime = 0;
    this.lastFrameAt = 0;
    this.fallbackDraws = 0;   // draws made by the fallback timer (0 while frames keep arriving)
  }

  start() {
    if (this.running) return;
    this.running = true;
    this.startTime = performance.now();
    this.lastFrameAt = this.startTime;
    AnimationLoop.active.add(this);
    const loop = (now) => {
      if (!this.running) return;
      this.lastFrameAt = performance.now();
      const elapsed = (now - this.startTime) / 1000;
      this.drawFn(elapsed);
      this.rafId = requestAnimationFrame(loop);
    };
    this.rafId = requestAnimationFrame(loop);
    this.timerId = setInterval(() => {
      if (this.running && performance.now() - this.lastFrameAt > AnimationLoop.FALLBACK_AFTER_MS) {
        this.fallbackDraws++;
        this.drawNow();
      }
    }, AnimationLoop.FALLBACK_TICK_MS);
  }

  // One immediate draw, independent of the frame callback. No-op when stopped.
  drawNow() {
    if (!this.running) return;
    this.drawFn((performance.now() - this.startTime) / 1000);
  }

  stop() {
    this.running = false;
    AnimationLoop.active.delete(this);
    if (this.rafId) cancelAnimationFrame(this.rafId);
    if (this.timerId) clearInterval(this.timerId);
    this.rafId = null;
    this.timerId = null;
  }

  restart() {
    this.stop();
    this.start();
  }

  // Draw every running loop once (a step key just changed state the next frame would show).
  static redrawAll() {
    Array.from(AnimationLoop.active).forEach(l => l.drawNow());
  }
}
AnimationLoop.active = new Set();
AnimationLoop.FALLBACK_AFTER_MS = 150;
AnimationLoop.FALLBACK_TICK_MS = 100;

/* ── Timeline Animation ── */
class TimelineAnimation {
  constructor(steps, duration) {
    this.steps = steps; // [{at: 0.1, action: fn}, ...]
    this.duration = duration;
    this.progress = 0;
    this.speed = 1;
    this.playing = false;
    this.executedSteps = new Set();
    this.currentStep = -1;
  }

  play()  { this.playing = true; }
  pause() { this.playing = false; }
  reset() {
    this.progress = 0;
    this.playing = false;
    this.executedSteps.clear();
  }
  setSpeed(s) { this.speed = s; }

  // Manual step control — for ↑↓ keyboard navigation
  goToStep(stepIndex) {
    if (stepIndex < 0 || stepIndex >= this.steps.length) return;
    this.currentStep = stepIndex;
    this.progress = this.steps[stepIndex].at;
    this.executedSteps.clear();
    for (let i = 0; i <= stepIndex; i++) this.executedSteps.add(i);
    this.steps[stepIndex].action();
  }

  nextStep() {
    const next = (this.currentStep ?? -1) + 1;
    if (next < this.steps.length) this.goToStep(next);
  }

  prevStep() {
    const prev = (this.currentStep ?? 0) - 1;
    if (prev >= 0) this.goToStep(prev);
  }

  update(dt) {
    if (!this.playing) return;
    this.progress = Math.min(1, this.progress + (dt * this.speed) / this.duration);
    this.steps.forEach((step, i) => {
      if (this.progress >= step.at && !this.executedSteps.has(i)) {
        this.executedSteps.add(i);
        step.action();
      }
    });
    if (this.progress >= 1) this.playing = false;
  }
}

/* ── Particle System (for decorative effects) ── */
class ParticleSystem {
  constructor(count, bounds) {
    this.particles = [];
    for (let i = 0; i < count; i++) {
      this.particles.push({
        x: Math.random() * bounds.w,
        y: Math.random() * bounds.h,
        vx: (Math.random() - 0.5) * 0.5,
        vy: (Math.random() - 0.5) * 0.5,
        r: Math.random() * 2 + 1,
        alpha: Math.random() * 0.3 + 0.1,
      });
    }
    this.bounds = bounds;
  }

  update() {
    this.particles.forEach(p => {
      p.x += p.vx;
      p.y += p.vy;
      if (p.x < 0) p.x = this.bounds.w;
      if (p.x > this.bounds.w) p.x = 0;
      if (p.y < 0) p.y = this.bounds.h;
      if (p.y > this.bounds.h) p.y = 0;
    });
  }

  draw(ctx) {
    this.particles.forEach(p => {
      ctx.beginPath();
      ctx.arc(p.x, p.y, p.r, 0, Math.PI * 2);
      ctx.fillStyle = withAlpha(Colors.accent, p.alpha);
      ctx.fill();
    });
  }
}

/* ── Easing Functions ── */
const Ease = {
  linear: t => t,
  inOut: t => t < 0.5 ? 2 * t * t : -1 + (4 - 2 * t) * t,
  out: t => t * (2 - t),
  in: t => t * t,
  elastic: t => {
    if (t === 0 || t === 1) return t;
    return Math.pow(2, -10 * t) * Math.sin((t - 0.075) * (2 * Math.PI) / 0.3) + 1;
  },
  bounce: t => {
    if (t < 1 / 2.75) return 7.5625 * t * t;
    if (t < 2 / 2.75) return 7.5625 * (t -= 1.5 / 2.75) * t + 0.75;
    if (t < 2.5 / 2.75) return 7.5625 * (t -= 2.25 / 2.75) * t + 0.9375;
    return 7.5625 * (t -= 2.625 / 2.75) * t + 0.984375;
  }
};

/* ── Value Interpolation ── */
function lerp(a, b, t) { return a + (b - a) * t; }
function clamp(v, min, max) { return Math.max(min, Math.min(max, v)); }

/* ── Canvas DSL Renderer ── */

/**
 * Draw a labeled group border (for grouping elements)
 * @param {CanvasRenderingContext2D} ctx
 * @param {number} x - X position
 * @param {number} y - Y position
 * @param {number} w - Width
 * @param {number} h - Height
 * @param {string} label - Group label
 * @param {string} color - Border color
 */
function drawGroup(ctx, x, y, w, h, label, color) {
  const borderColor = color || Colors.border;
  ctx.strokeStyle = borderColor;
  ctx.lineWidth = 2;
  ctx.setLineDash([6, 4]);
  ctx.strokeRect(x, y, w, h);
  ctx.setLineDash([]);

  if (label) {
    // Set the label font BEFORE measuring: measureText uses the current ctx.font, so the
    // background chip was sized with whatever font the previous draw call left behind.
    ctx.font = '500 12px Pretendard, sans-serif';
    ctx.fillStyle = Colors.bgSecond;
    const textWidth = ctx.measureText(label).width + 12;
    ctx.fillRect(x + 10, y - 10, textWidth, 20);
    ctx.fillStyle = color || Colors.textSec;
    ctx.textAlign = 'left';
    ctx.textBaseline = 'middle';
    ctx.fillText(label, x + 16, y);
  }
}

/**
 * Draw an icon/image on canvas
 * @param {CanvasRenderingContext2D} ctx
 * @param {HTMLImageElement|string} src - Image element or URL
 * @param {number} x - X position (center)
 * @param {number} y - Y position (center)
 * @param {number} size - Icon size
 * @param {function} [onLoad] - Callback when image loads (if src is URL)
 */
function drawIcon(ctx, src, x, y, size, onLoad) {
  const drawImage = (img) => {
    const halfSize = size / 2;
    ctx.drawImage(img, x - halfSize, y - halfSize, size, size);
  };

  if (src instanceof HTMLImageElement) {
    if (src.complete) {
      drawImage(src);
    } else {
      src.onload = () => {
        drawImage(src);
        if (onLoad) onLoad();
      };
    }
  } else if (typeof src === 'string') {
    const img = new Image();
    img.onload = () => {
      drawImage(img);
      if (onLoad) onLoad();
    };
    img.src = src;
  }
}

/** Draw a Kubernetes pod circle with status color */
function drawPod(ctx, x, y, size, status, label) {
  const statusColors = {
    running: Colors.green, pending: Colors.yellow, failed: Colors.red,
    terminating: Colors.textMuted, creating: Colors.cyan
  };
  const color = statusColors[status] || Colors.accent;
  ctx.beginPath();
  ctx.arc(x, y, size / 2, 0, Math.PI * 2);
  ctx.fillStyle = color;
  ctx.fill();
  ctx.strokeStyle = 'rgba(255,255,255,0.3)';
  ctx.lineWidth = 1;
  ctx.stroke();
  if (label) {
    ctx.fillStyle = Colors.textPri;
    ctx.font = Math.max(8, size / 3) + 'px ' + (getComputedStyle(document.documentElement).getPropertyValue('--font-mono') || 'monospace');
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillText(label, x, y);
  }
}

/** Draw a Kubernetes node box with pod grid */
function drawNode(ctx, x, y, w, h, name, pods, maxPods, opts) {
  opts = opts || {};
  const borderColor = opts.borderColor || Colors.accent;
  const bgColor = opts.bgColor || 'rgba(255,255,255,0.05)';

  // Node box
  ctx.fillStyle = bgColor;
  ctx.strokeStyle = borderColor;
  ctx.lineWidth = 2;
  roundRect(ctx, x, y, w, h, 8);
  ctx.fill();
  ctx.stroke();

  // Node name
  ctx.fillStyle = Colors.textPri;
  ctx.font = 'bold 12px ' + (getComputedStyle(document.documentElement).getPropertyValue('--font-sans') || 'sans-serif');
  ctx.textAlign = 'left';
  ctx.textBaseline = 'top';
  ctx.fillText(name, x + 8, y + 6);

  // Pod grid
  const podSize = 10;
  const padding = 4;
  const cols = Math.floor((w - 16) / (podSize + padding));
  const startX = x + 8;
  const startY = y + 24;

  for (var i = 0; i < maxPods; i++) {
    var col = i % cols;
    var row = Math.floor(i / cols);
    var px = startX + col * (podSize + padding);
    var py = startY + row * (podSize + padding);
    var status = i < pods ? 'running' : 'pending';
    if (i >= pods) {
      // Empty slot
      ctx.beginPath();
      ctx.arc(px + podSize / 2, py + podSize / 2, podSize / 2, 0, Math.PI * 2);
      ctx.strokeStyle = 'rgba(255,255,255,0.15)';
      ctx.lineWidth = 1;
      ctx.stroke();
    } else {
      drawPod(ctx, px + podSize / 2, py + podSize / 2, podSize, status);
    }
  }
}

/** Draw a Kubernetes cluster boundary */
function drawCluster(ctx, x, y, w, h, name) {
  ctx.setLineDash([6, 4]);
  ctx.strokeStyle = Colors.cyan;
  ctx.lineWidth = 2;
  roundRect(ctx, x, y, w, h, 12);
  ctx.stroke();
  ctx.setLineDash([]);

  // Cluster label
  ctx.fillStyle = Colors.cyan;
  ctx.font = 'bold 13px ' + (getComputedStyle(document.documentElement).getPropertyValue('--font-sans') || 'sans-serif');
  ctx.textAlign = 'left';
  ctx.textBaseline = 'top';
  ctx.fillText(name, x + 12, y + 8);
}

/** Helper for rounded rectangles */
function roundRect(ctx, x, y, w, h, r) {
  ctx.beginPath();
  ctx.moveTo(x + r, y);
  ctx.lineTo(x + w - r, y);
  ctx.quadraticCurveTo(x + w, y, x + w, y + r);
  ctx.lineTo(x + w, y + h - r);
  ctx.quadraticCurveTo(x + w, y + h, x + w - r, y + h);
  ctx.lineTo(x + r, y + h);
  ctx.quadraticCurveTo(x, y + h, x, y + h - r);
  ctx.lineTo(x, y + r);
  ctx.quadraticCurveTo(x, y, x + r, y);
  ctx.closePath();
}

/** Canvas animation presets for common visualization patterns */
const CanvasPresets = {
  /** EKS pod scaling visualization */
  'eks-pod-scaling': function(ctx, config, step, w, h) {
    ctx.clearRect(0, 0, w, h);
    var clusters = config.clusters || [];
    var steps = config.steps || [];

    // Find current step config
    var currentStep = null;
    for (var i = 0; i < steps.length; i++) {
      if (steps[i].step <= step) currentStep = steps[i];
    }

    clusters.forEach(function(cluster, ci) {
      var cx = cluster.x || 40;
      var cy = cluster.y || 30;
      var cw = cluster.width || (w - 80);
      var ch = cluster.height || (h - 60);
      drawCluster(ctx, cx, cy, cw, ch, cluster.name || 'EKS Cluster');

      var nodes = cluster.nodes || [];
      var nodeW = Math.min(180, (cw - 40) / Math.max(nodes.length, 1) - 10);
      var nodeH = ch - 60;

      nodes.forEach(function(node, ni) {
        var nx = cx + 20 + ni * (nodeW + 10);
        var ny = cy + 30;
        var pods = node.pods || 2;

        // Apply step mutations
        if (currentStep && currentStep.node === ni) {
          if (currentStep.action === 'scale-out' || currentStep.action === 'scale-up') {
            pods = currentStep.to || pods;
          } else if (currentStep.action === 'scale-in' || currentStep.action === 'scale-down') {
            pods = currentStep.to || pods;
          }
        }

        drawNode(ctx, nx, ny, nodeW, nodeH, node.name || ('Node ' + (ni + 1)), pods, node.max || 8);
      });
    });

    // Step label
    if (currentStep && currentStep.label) {
      ctx.fillStyle = Colors.accent;
      ctx.font = 'bold 14px ' + (getComputedStyle(document.documentElement).getPropertyValue('--font-sans') || 'sans-serif');
      ctx.textAlign = 'center';
      ctx.fillText(currentStep.label, w / 2, h - 12);
    }
  },

  /** EKS node scaling visualization */
  'eks-node-scaling': function(ctx, config, step, w, h) {
    ctx.clearRect(0, 0, w, h);
    var clusters = config.clusters || [];
    var steps = config.steps || [];

    var currentStep = null;
    for (var i = 0; i < steps.length; i++) {
      if (steps[i].step <= step) currentStep = steps[i];
    }

    var visibleNodes = 1;
    if (currentStep && currentStep.to !== undefined) {
      visibleNodes = currentStep.to;
    } else if (clusters[0] && clusters[0].nodes) {
      visibleNodes = clusters[0].nodes.length;
    }

    clusters.forEach(function(cluster) {
      var cx = cluster.x || 40;
      var cy = cluster.y || 30;
      var cw = cluster.width || (w - 80);
      var ch = cluster.height || (h - 60);
      drawCluster(ctx, cx, cy, cw, ch, cluster.name || 'EKS Cluster');

      var nodes = cluster.nodes || [];
      var nodeW = Math.min(180, (cw - 40) / Math.max(nodes.length, 1) - 10);
      var nodeH = ch - 60;

      for (var ni = 0; ni < Math.min(visibleNodes, nodes.length); ni++) {
        var node = nodes[ni];
        var nx = cx + 20 + ni * (nodeW + 10);
        var ny = cy + 30;
        drawNode(ctx, nx, ny, nodeW, nodeH, node.name || ('Node ' + (ni + 1)), node.pods || 2, node.max || 8);
      }
    });

    if (currentStep && currentStep.label) {
      ctx.fillStyle = Colors.accent;
      ctx.font = 'bold 14px ' + (getComputedStyle(document.documentElement).getPropertyValue('--font-sans') || 'sans-serif');
      ctx.textAlign = 'center';
      ctx.fillText(currentStep.label, w / 2, h - 12);
    }
  },

  /** Traffic flow between services */
  'traffic-flow': function(ctx, config, step, w, h) {
    ctx.clearRect(0, 0, w, h);
    var services = config.services || [];
    var flows = config.flows || [];

    // Draw services
    var svcW = 100, svcH = 50;
    services.forEach(function(svc, i) {
      var sx = svc.x || (80 + i * 160);
      var sy = svc.y || (h / 2 - svcH / 2);
      var color = resolveColor(svc.color || 'accent');
      drawBox(ctx, sx, sy, svcW, svcH, svc.name, color);
      svc._cx = sx + svcW / 2;
      svc._cy = sy + svcH / 2;
      svc._right = sx + svcW;
      svc._left = sx;
    });

    // Draw flows up to current step
    flows.forEach(function(flow) {
      if (flow.step && flow.step > step) return;
      var from = services.find(function(s) { return s.name === flow.from; });
      var to = services.find(function(s) { return s.name === flow.to; });
      if (from && to) {
        var color = resolveColor(flow.color || 'accent');
        drawArrow(ctx, from._right, from._cy, to._left, to._cy, color, flow.dashed);
        if (flow.label) {
          ctx.fillStyle = Colors.textSec;
          ctx.font = '11px ' + (getComputedStyle(document.documentElement).getPropertyValue('--font-mono') || 'monospace');
          ctx.textAlign = 'center';
          ctx.fillText(flow.label, (from._right + to._left) / 2, from._cy - 12);
        }
      }
    });
  },

  /** Rolling update visualization */
  'rolling-update': function(ctx, config, step, w, h) {
    ctx.clearRect(0, 0, w, h);
    var totalPods = config.totalPods || 6;
    var updatedCount = Math.min(step, totalPods);
    var podSize = 28;
    var gap = 12;
    var startX = (w - (totalPods * (podSize + gap) - gap)) / 2;
    var cy = h / 2;

    for (var i = 0; i < totalPods; i++) {
      var px = startX + i * (podSize + gap);
      var isUpdated = i < updatedCount;
      drawPod(ctx, px + podSize / 2, cy, podSize, isUpdated ? 'running' : 'pending', isUpdated ? 'v2' : 'v1');
    }

    // Progress label
    ctx.fillStyle = Colors.textSec;
    ctx.font = '13px ' + (getComputedStyle(document.documentElement).getPropertyValue('--font-sans') || 'sans-serif');
    ctx.textAlign = 'center';
    ctx.fillText(updatedCount + '/' + totalPods + ' pods updated', w / 2, cy + podSize + 20);
  },

  /** Failover visualization */
  'failover': function(ctx, config, step, w, h) {
    ctx.clearRect(0, 0, w, h);
    var primary = config.primary || { name: 'Primary', x: w * 0.25 };
    var standby = config.standby || { name: 'Standby', x: w * 0.75 };
    var failedOver = step >= (config.failoverStep || 2);

    var boxW = 140, boxH = 60;
    var cy = h / 2 - boxH / 2;

    // Primary
    var pColor = failedOver ? Colors.red : Colors.green;
    drawBox(ctx, (primary.x || w * 0.25) - boxW / 2, cy, boxW, boxH, primary.name || 'Primary', pColor);

    // Standby
    var sColor = failedOver ? Colors.green : Colors.textMuted;
    drawBox(ctx, (standby.x || w * 0.75) - boxW / 2, cy, boxW, boxH, standby.name || 'Standby', sColor);

    // Arrow indicating active
    var activeX = failedOver ? (standby.x || w * 0.75) : (primary.x || w * 0.25);
    ctx.fillStyle = Colors.accent;
    ctx.font = 'bold 14px ' + (getComputedStyle(document.documentElement).getPropertyValue('--font-sans') || 'sans-serif');
    ctx.textAlign = 'center';
    ctx.fillText(failedOver ? '← Failover Complete' : 'Active ↓', activeX, cy - 16);

    // Status
    ctx.fillStyle = Colors.textSec;
    ctx.font = '12px ' + (getComputedStyle(document.documentElement).getPropertyValue('--font-sans') || 'sans-serif');
    ctx.textAlign = 'center';
    ctx.fillText(failedOver ? 'Traffic redirected to standby' : 'Normal operation', w / 2, h - 20);
  }
};

/**
 * Render Canvas DSL data structure
 * @param {string} canvasId - Canvas element ID
 * @param {Array} dslData - Array of DSL elements
 * @param {number} currentStep - Current reveal step (elements with step > currentStep are hidden)
 * @param {Object} [options] - Render options
 * @returns {Object} - { ctx, redraw } for further manipulation
 */
function renderCanvasDSL(canvasId, dslData, currentStep, options = {}) {
  const canvas = document.getElementById(canvasId);
  if (!canvas) return null;

  const ctx = canvas.getContext('2d');
  const dpr = window.devicePixelRatio || 1;
  const baseWidth = options.width || 960;
  const baseHeight = options.height || 400;

  // Setup canvas with DPR scaling
  canvas.width = baseWidth * dpr;
  canvas.height = baseHeight * dpr;
  canvas.style.width = '100%';
  canvas.style.maxWidth = baseWidth + 'px';
  canvas.style.height = 'auto';
  ctx.scale(dpr, dpr);

  // Track loaded images for redraw
  const loadedImages = {};
  let pendingImages = 0;

  function render() {
    ctx.clearRect(0, 0, baseWidth, baseHeight);

    // Sort by layer/z-index if specified
    const sortedElements = [...dslData].sort((a, b) => (a.layer || 0) - (b.layer || 0));

    sortedElements.forEach(el => {
      // Skip elements not yet revealed
      if (el.step !== undefined && el.step > currentStep) return;

      // Calculate opacity for fade-in effect
      const stepDiff = currentStep - (el.step || 0);
      const opacity = el.step !== undefined ? Math.min(1, stepDiff + 1) : 1;
      ctx.globalAlpha = opacity;

      const x = el.x || 0;
      const y = el.y || 0;
      const w = el.width || el.w || 100;
      const h = el.height || el.h || 60;
      const color = el.color || Colors.accent;
      const label = el.label || el.text || '';

      switch (el.type) {
        case 'box':
          drawBox(ctx, x, y, w, h, label, color, el.textColor);
          break;

        case 'circle':
          drawCircle(ctx, x, y, el.radius || w / 2, color + '22', color);
          if (label) {
            drawText(ctx, label, x, y, { color: el.textColor || Colors.textPri, size: 12 });
          }
          break;

        case 'arrow':
          drawArrow(ctx, el.x1 || x, el.y1 || y, el.x2, el.y2, color, el.dashed);
          if (label) {
            const midX = ((el.x1 || x) + el.x2) / 2;
            const midY = ((el.y1 || y) + el.y2) / 2;
            drawText(ctx, label, midX, midY - 12, { color: Colors.textSec, size: 11 });
          }
          break;

        case 'group':
          drawGroup(ctx, x, y, w, h, label, color);
          break;

        case 'icon':
          if (el.src) {
            if (loadedImages[el.src]) {
              drawIcon(ctx, loadedImages[el.src], x, y, el.size || 48);
            } else {
              pendingImages++;
              const img = new Image();
              img.onload = () => {
                loadedImages[el.src] = img;
                pendingImages--;
                if (pendingImages === 0) render(); // Redraw when all images loaded
              };
              img.onerror = () => {
                pendingImages--;
              };
              img.src = el.src;
            }
          }
          break;

        case 'text':
          drawText(ctx, label, x, y, {
            color: color,
            size: el.size || 13,
            weight: el.weight || '400',
            align: el.align || 'center',
            baseline: el.baseline || 'middle'
          });
          break;

        case 'line':
          ctx.beginPath();
          ctx.strokeStyle = color;
          ctx.lineWidth = el.lineWidth || 2;
          if (el.dashed) ctx.setLineDash([6, 4]);
          ctx.moveTo(el.x1 || x, el.y1 || y);
          ctx.lineTo(el.x2, el.y2);
          ctx.stroke();
          ctx.setLineDash([]);
          break;

        case 'rect':
          drawRoundRect(ctx, x, y, w, h, el.radius || 4, el.fill || color + '22', el.stroke || color);
          break;
      }

      ctx.globalAlpha = 1;
    });
  }

  render();

  return {
    ctx,
    redraw: render,
    setStep: (step) => {
      currentStep = step;
      render();
    }
  };
}
;
/* --- deck-overlay.js --- */
/**
 * Reactive Presentation shared overlay core.
 * Optional navigation and detail modules register before framework initialization.
 */
(function() {
  'use strict';

  let framework = null;
  let deck = null;
  let uiScale = 1;
  let suppressedFocusTerm = null;
  const modules = {};
  const overlayRoots = [];
  const navigationKeys = new Set([
    'ArrowRight', 'ArrowLeft', 'ArrowUp', 'ArrowDown', ' ',
    'PageUp', 'PageDown', 'Home', 'End'
  ]);

  function call(name, method, ...args) {
    const module = modules[name];
    if (module && module[method]) return module[method](...args);
  }

  function registeredModules() {
    return Object.values(modules).sort((a, b) => a.priority - b.priority);
  }

  function register(name, module) {
    modules[name] = module;
  }

  function isTypingTarget(target) {
    if (!target) return false;
    const tag = target.tagName;
    return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' ||
      target.isContentEditable;
  }

  function isOverview() {
    return Boolean(deck && deck.classList.contains('overview-mode'));
  }

  function liveTerm(target) {
    const term = target && target.closest ? target.closest('.rp-detail') : null;
    if (!term || !deck || !deck.contains(term)) return null;
    const slide = term.closest('.slide');
    // v4 slides sit inside a .rp-block wrapper; the sidebar copies live outside the deck.
    return slide && slide.closest('.slide-deck') === deck ? term : null;
  }

  function normalizeText(value) {
    return String(value || '').replace(/\s+/g, ' ').trim();
  }

  function restoreFocusWithoutTooltip(target) {
    if (!target || !target.isConnected || !target.focus) return;
    suppressedFocusTerm = liveTerm(target);
    target.focus();
    suppressedFocusTerm = null;
  }

  function makeOverlay(tag, id) {
    const el = document.createElement(tag);
    el.id = id;
    el.className = 'rp-overlay-ui';
    if (document.documentElement.lang) el.lang = document.documentElement.lang;
    document.body.appendChild(el);
    overlayRoots.push(el);
    return el;
  }

  function updateOverlayScale() {
    if (!deck) return;
    const rawScale = parseFloat(getComputedStyle(deck).getPropertyValue('--deck-scale'));
    uiScale = Number.isFinite(rawScale) && rawScale > 0 ? rawScale : 1;
    const rootFont = parseFloat(getComputedStyle(document.documentElement).fontSize) || 16;
    document.documentElement.style.setProperty('--rp-ui-scale', String(uiScale));
    document.documentElement.style.setProperty('--rp-ui-rem', (rootFont * uiScale) + 'px');
  }

  function applyOverlayTheme() {
    if (!deck) return;
    const active = deck.querySelector(':scope > .slide.active, :scope > .rp-block > .slide.active') ||
      (framework ? framework.slides[framework.currentSlide] : null);
    const deckDark = deck.classList.contains('theme-dark');
    const dark = active && (active.classList.contains('theme-dark') ||
      (deckDark && !active.classList.contains('theme-light')));
    overlayRoots.forEach(root => {
      root.classList.toggle('theme-dark', Boolean(dark));
      root.classList.toggle('theme-light', !dark);
    });
  }

  function handleGlobalKeydown(event) {
    if (event.isComposing || event.keyCode === 229) return;
    if (navigationKeys.has(event.key)) call('detail', 'hideTooltip');
    registeredModules().some(module => module.keydown && module.keydown(event));
  }

  // enabled: names from <html data-rp-modules>; modules not named are dropped unused.
  function init(instance, enabled) {
    if (framework) return;
    framework = instance;
    if (enabled) {
      Object.keys(modules).forEach(name => {
        if (!enabled.has(name)) delete modules[name];
      });
    }
    if (!Object.keys(modules).length) return;
    deck = document.querySelector('.slide-deck');
    if (!deck) return;

    registeredModules().forEach(module => module.init(instance, deck));
    updateOverlayScale();
    document.addEventListener('keydown', handleGlobalKeydown);
    document.addEventListener('rp:slidechange', () => {
      registeredModules().forEach(module => {
        if (module.slideChange) module.slideChange();
      });
      applyOverlayTheme();
    });
    const stateObserver = new MutationObserver(records => {
      let termsChanged = false;
      let scaleChanged = false;
      records.forEach(record => {
        if (record.attributeName === 'class') termsChanged = true;
        if (record.target === deck && record.attributeName === 'style') scaleChanged = true;
      });
      if (scaleChanged) updateOverlayScale();
      if (termsChanged) {
        call('detail', 'updateAllTermStates');
        if (isOverview()) {
          call('nav', 'closeAgenda');
          call('nav', 'closeSearch');
          call('detail', 'closeDetail', false);
          call('detail', 'hideTooltip');
        }
      }
    });
    stateObserver.observe(deck, {
      attributes: true,
      attributeFilter: ['class', 'style'],
      subtree: true
    });
    window.addEventListener('resize', () => requestAnimationFrame(updateOverlayScale));
    document.addEventListener('fullscreenchange', () => requestAnimationFrame(updateOverlayScale));
    requestAnimationFrame(updateOverlayScale);
    applyOverlayTheme();
  }

  window.DeckOverlay = {
    init: init,
    register: register,
    openSearch: (...args) => call('nav', 'openSearch', ...args),
    closeSearch: (...args) => call('nav', 'closeSearch', ...args),
    openDetail: (...args) => call('detail', 'openDetail', ...args),
    closeDetail: (...args) => call('detail', 'closeDetail', ...args),
    buildIndex: () => call('nav', 'buildIndex') || [],
    detailOpener: () => call('detail', 'detailOpener') || null,
    blockAgendaUnderPointer: () => call('nav', 'blockAgendaUnderPointer'),
    normalizeText: normalizeText,
    liveTerm: liveTerm,
    isOverview: isOverview,
    isTypingTarget: isTypingTarget,
    navigationKeys: navigationKeys,
    makeOverlay: makeOverlay,
    uiScale: () => uiScale,
    restoreFocusWithoutTooltip: restoreFocusWithoutTooltip,
    isSuppressedFocusTerm: term => term === suppressedFocusTerm
  };
})();
;
/* --- deck-detail.js --- */
/**
 * Reactive Presentation tooltips and detail panels.
 * Overlay roots stay outside slide content.
 */
(function() {
  'use strict';

  const overlay = window.DeckOverlay;
  if (!overlay) return;
  const { liveTerm, isOverview, makeOverlay, navigationKeys,
    restoreFocusWithoutTooltip } = overlay;
  const LIVE_DETAIL_TERMS = ':scope > .slide .rp-detail[data-detail], ' +
    ':scope > .rp-block > .slide .rp-detail[data-detail]';
  let deck = null;
  let touchTerm = null;
  let tooltipTerm = null;
  let detailOpener = null;
  let ignoreMouseUntil = 0;
  let tooltipHideTimer = null;
  let dismissedPointerPosition = null;
  let pointerPosition = null;

  function isDismissedPointer(event) {
    // Mouse events discard the subpixel precision retained by pointer events.
    return dismissedPointerPosition && Math.trunc(event.clientX) === dismissedPointerPosition.x &&
      Math.trunc(event.clientY) === dismissedPointerPosition.y;
  }

  function tooltipIsBlocked() {
    return isOverview() || document.body.matches('.rp-detail-open, .rp-search-open, .rp-agenda-open');
  }

  function cancelTooltipHide() {
    clearTimeout(tooltipHideTimer);
    tooltipHideTimer = null;
  }

  function scheduleTooltipHide() {
    cancelTooltipHide();
    if (!tooltipTerm) return;
    tooltipHideTimer = setTimeout(() => {
      tooltipHideTimer = null;
      const tooltip = document.getElementById('rp-tooltip');
      if (tooltipTerm && (tooltipTerm.contains(document.activeElement) ||
          tooltipTerm.matches(':hover') || (tooltip && tooltip.matches(':hover')))) return;
      hideTooltip();
    }, 200);
  }

  function termIsAvailable(term) {
    // fade-out fragments are the reverse case: visible until revealed, hidden after.
    return Boolean(term && liveTerm(term) && !isOverview() &&
      !term.closest('.fragment:not(.visible):not(.fade-out), .fragment.fade-out.visible'));
  }

  function updateTermState(term) {
    const available = termIsAvailable(term);
    term.setAttribute('tabindex', available ? '0' : '-1');
    if (term.dataset.detail) {
      term.setAttribute('role', 'button');
      term.setAttribute('aria-haspopup', 'dialog');
      term.setAttribute('aria-controls', 'rp-detail-panel');
      if (!term.hasAttribute('aria-expanded')) term.setAttribute('aria-expanded', 'false');
    }
    if (!available && tooltipTerm === term) hideTooltip();
    if (!available && detailOpener === term) closeDetail(false);
  }

  function updateAllTermStates() {
    if (!deck) return;
    deck.querySelectorAll(':scope > .slide .rp-detail, :scope > .rp-block > .slide .rp-detail')
      .forEach(updateTermState);
  }

  function createTooltip() {
    const tooltip = makeOverlay('div', 'rp-tooltip');
    tooltip.setAttribute('role', 'tooltip');
    tooltip.setAttribute('aria-hidden', 'true');
    tooltip.addEventListener('mouseenter', cancelTooltipHide);
    tooltip.addEventListener('mouseleave', scheduleTooltipHide);
  }

  function showTooltip(term) {
    const tooltip = document.getElementById('rp-tooltip');
    const tip = term && term.dataset.tip;
    if (!tooltip || !tip || !termIsAvailable(term) || tooltipIsBlocked()) return;
    cancelTooltipHide();
    if (tooltipTerm && tooltipTerm !== term) {
      const ids = (tooltipTerm.getAttribute('aria-describedby') || '')
        .split(/\s+/).filter(id => id && id !== tooltip.id);
      if (ids.length) tooltipTerm.setAttribute('aria-describedby', ids.join(' '));
      else tooltipTerm.removeAttribute('aria-describedby');
    }
    tooltipTerm = term;
    const describedBy = new Set(
      (term.getAttribute('aria-describedby') || '').split(/\s+/).filter(Boolean)
    );
    describedBy.add(tooltip.id);
    term.setAttribute('aria-describedby', Array.from(describedBy).join(' '));
    tooltip.textContent = tip;
    tooltip.setAttribute('aria-hidden', 'false');
    tooltip.classList.add('is-visible');

    const anchor = term.getBoundingClientRect();
    const box = tooltip.getBoundingClientRect();
    const gap = 12 * overlay.uiScale();
    const left = Math.max(gap, Math.min(
      anchor.left + anchor.width / 2 - box.width / 2,
      window.innerWidth - box.width - gap
    ));
    let top = anchor.top - box.height - gap;
    const below = top < gap;
    if (below) top = anchor.bottom + gap;
    tooltip.style.left = left + 'px';
    tooltip.style.top = top + 'px';
    tooltip.dataset.placement = below ? 'below' : 'above';
    // Bridge only the horizontal overlap with the trigger, not nearby controls.
    const bridgeLeft = Math.max(anchor.left, left);
    tooltip.style.setProperty('--rp-tooltip-gap', gap + 'px');
    tooltip.style.setProperty('--rp-tooltip-bridge-left', (bridgeLeft - left) + 'px');
    tooltip.style.setProperty('--rp-tooltip-bridge-width',
      Math.max(0, Math.min(anchor.right, left + box.width) - bridgeLeft) + 'px');
  }

  function hideTooltip() {
    cancelTooltipHide();
    const tooltip = document.getElementById('rp-tooltip');
    if (!tooltip) return;
    if (tooltipTerm) {
      // Closing an overlay can synthesize mouseover without a pointer move.
      // Ignore that stationary pointer even if focus had shown a different term.
      dismissedPointerPosition = pointerPosition;
      const ids = (tooltipTerm.getAttribute('aria-describedby') || '')
        .split(/\s+/).filter(id => id && id !== tooltip.id);
      if (ids.length) tooltipTerm.setAttribute('aria-describedby', ids.join(' '));
      else tooltipTerm.removeAttribute('aria-describedby');
    }
    tooltipTerm = null;
    tooltip.classList.remove('is-visible');
    tooltip.setAttribute('aria-hidden', 'true');
    touchTerm = null;
  }

  function createDetailPanel() {
    const panel = makeOverlay('aside', 'rp-detail-panel');
    panel.setAttribute('role', 'dialog');
    panel.setAttribute('aria-modal', 'false');
    panel.setAttribute('tabindex', '-1');

    const header = document.createElement('header');
    header.className = 'rp-detail-header';
    const title = document.createElement('h2');
    title.className = 'rp-detail-title';
    const close = document.createElement('button');
    close.type = 'button';
    close.className = 'rp-detail-close';
    close.setAttribute('aria-label', 'Close details');
    close.textContent = 'Close';
    header.append(title, close);

    const body = document.createElement('div');
    body.className = 'rp-detail-body';
    panel.append(header, body);
    close.addEventListener('click', closeDetail);
  }

  function openDetail(slideEl, id, opener) {
    if (!slideEl || !id) return;
    const activeTerm = liveTerm(document.activeElement);
    const candidate = opener ||
      (activeTerm && activeTerm.dataset.detail === String(id) ? activeTerm : null) ||
      Array.from(slideEl.querySelectorAll('.rp-detail[data-detail]'))
        .find(term => term.dataset.detail === String(id));
    if (!termIsAvailable(candidate)) return;
    const section = Array.from(
      slideEl.querySelectorAll('.rp-detail-store section[data-detail-id]')
    ).find(el => el.dataset.detailId === String(id));
    if (!section) return;

    const panel = document.getElementById('rp-detail-panel');
    const title = panel.querySelector('.rp-detail-title');
    const body = panel.querySelector('.rp-detail-body');
    title.textContent = section.dataset.title || '';
    body.replaceChildren(...Array.from(section.childNodes, node => node.cloneNode(true)));
    panel.setAttribute('aria-label', title.textContent || 'Slide details');
    deck.querySelectorAll(LIVE_DETAIL_TERMS).forEach(term => {
      term.setAttribute('aria-expanded', term === candidate ? 'true' : 'false');
    });
    detailOpener = candidate;
    document.body.classList.add('rp-detail-open');
    hideTooltip();
    const close = panel.querySelector('.rp-detail-close');
    setTimeout(() => {
      if (document.body.classList.contains('rp-detail-open')) (close || panel).focus();
    }, 50);
  }

  function closeDetail(restoreFocus = true) {
    const wasOpen = document.body.classList.contains('rp-detail-open');
    document.body.classList.remove('rp-detail-open');
    if (deck) {
      deck.querySelectorAll(LIVE_DETAIL_TERMS)
        .forEach(term => term.setAttribute('aria-expanded', 'false'));
    }
    const opener = detailOpener;
    detailOpener = null;
    if (wasOpen) overlay.blockAgendaUnderPointer();
    if (wasOpen && restoreFocus && termIsAvailable(opener)) {
      restoreFocusWithoutTooltip(opener);
    }
  }

  function bindDetailEvents() {
    document.addEventListener('pointermove', event => {
      pointerPosition = { x: Math.trunc(event.clientX), y: Math.trunc(event.clientY) };
      if (!isDismissedPointer(event)) dismissedPointerPosition = null;
    });
    document.addEventListener('pointerout', event => {
      if (event.relatedTarget) return;
      pointerPosition = null;
      dismissedPointerPosition = null;
    });
    deck.addEventListener('mouseover', event => {
      if (Date.now() < ignoreMouseUntil) return;
      const term = liveTerm(event.target);
      if (!term || isDismissedPointer(event) || term.contains(event.relatedTarget)) return;
      if (termIsAvailable(term)) showTooltip(term);
    });
    deck.addEventListener('mouseout', event => {
      const term = liveTerm(event.target);
      if (!term || term !== tooltipTerm || term.contains(event.relatedTarget)) return;
      scheduleTooltipHide();
    });
    deck.addEventListener('focusin', event => {
      const term = liveTerm(event.target);
      if (term && overlay.isSuppressedFocusTerm(term)) {
        hideTooltip();
        return;
      }
      if (termIsAvailable(term)) showTooltip(term);
    });
    deck.addEventListener('focusout', event => {
      const term = liveTerm(event.target);
      if (!term || term !== tooltipTerm || term.contains(event.relatedTarget)) return;
      scheduleTooltipHide();
    });
    deck.addEventListener('pointerdown', event => {
      const term = liveTerm(event.target);
      if (!termIsAvailable(term) || term.dataset.detail || event.pointerType !== 'touch') return;
      ignoreMouseUntil = Date.now() + 500;
      if (touchTerm === term && document.getElementById('rp-tooltip').classList.contains('is-visible')) {
        hideTooltip();
      } else {
        touchTerm = term;
        showTooltip(term);
        touchTerm = term;
      }
    });
    deck.addEventListener('click', event => {
      const term = liveTerm(event.target);
      if (!termIsAvailable(term) || !term.dataset.detail) return;
      openDetail(term.closest('.slide'), term.dataset.detail, term);
    });
    deck.addEventListener('keydown', event => {
      const term = liveTerm(event.target);
      if (!termIsAvailable(term) || !term.dataset.detail) return;
      if (event.key !== 'Enter' && event.key !== ' ') return;
      event.preventDefault();
      event.stopPropagation();
      openDetail(term.closest('.slide'), term.dataset.detail, term);
    });

    document.addEventListener('pointerdown', event => {
      if (!document.body.classList.contains('rp-detail-open')) return;
      const panel = document.getElementById('rp-detail-panel');
      if (!panel.contains(event.target) && !liveTerm(event.target)) closeDetail();
    });
  }

  function handleKeydown(event) {
    const detailOpen = document.body.classList.contains('rp-detail-open');
    if (event.key === 'Escape' && (detailOpen || tooltipTerm)) {
      event.preventDefault();
      event.stopImmediatePropagation();
      if (detailOpen) closeDetail();
      hideTooltip();
      return true;
    }
    if (!detailOpen) return false;
    const panel = document.getElementById('rp-detail-panel');
    if ((event.key === ' ' || event.key === 'Enter') && panel && panel.contains(event.target)) {
      // Let a focused panel control activate natively instead of advancing the deck.
      event.stopImmediatePropagation();
      return true;
    }
    if (navigationKeys.has(event.key)) closeDetail();
    return false;
  }

  function init(instance, slideDeck) {
    deck = slideDeck;
    document.querySelectorAll('.slide-sidebar .rp-detail').forEach(term => {
      term.setAttribute('tabindex', '-1');
    });
    createTooltip();
    createDetailPanel();
    updateAllTermStates();
    bindDetailEvents();
    new MutationObserver(() => {
      if (tooltipIsBlocked()) hideTooltip();
    }).observe(document.body, { attributes: true, attributeFilter: ['class'] });
  }

  overlay.register('detail', {
    priority: 1,
    init: init,
    keydown: handleKeydown,
    slideChange: () => {
      closeDetail();
      hideTooltip();
    },
    updateAllTermStates: updateAllTermStates,
    hideTooltip: hideTooltip,
    openDetail: openDetail,
    closeDetail: closeDetail,
    detailOpener: () => termIsAvailable(detailOpener) ? detailOpener : null
  });
})();
;
/* --- deck-nav.js --- */
/**
 * Reactive Presentation agenda and search.
 * Overlay roots stay outside slide content.
 */
(function() {
  'use strict';

  const overlay = window.DeckOverlay;
  if (!overlay) return;
  const { normalizeText, isOverview, isTypingTarget, makeOverlay,
    restoreFocusWithoutTooltip } = overlay;
  let framework = null;
  let searchIndex = [];
  let agendaCloseTimer = null;
  let selectedResult = 0;
  let previousFocus = null;
  let agendaHotzoneBlocked = false;
  let pointerX = null;
  let pointerY = null;

  function pointerIsInAgendaHotzone() {
    const hotzone = document.getElementById('rp-agenda-hotzone');
    if (!hotzone || pointerX === null || pointerY === null) return false;
    const rect = hotzone.getBoundingClientRect();
    return pointerX >= rect.left && pointerX <= rect.right &&
      pointerY >= rect.top && pointerY <= rect.bottom;
  }

  function blockAgendaUnderPointer() {
    agendaHotzoneBlocked = pointerIsInAgendaHotzone();
  }

  function slideTitle(slide, index) {
    const heading = slide.querySelector('h1, h2');
    return normalizeText(heading ? heading.textContent : '') || 'Slide ' + (index + 1);
  }

  function visibleSlideText(slide) {
    const values = [];
    const heading = slide.querySelector('h1, h2');
    const walker = document.createTreeWalker(slide, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT, {
      acceptNode: node => {
        if (node.nodeType === Node.ELEMENT_NODE) {
          return node.tagName === 'BR' ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP;
        }
        const parent = node.parentElement;
        // Whitespace-only nodes stay: they separate adjacent inline words.
        if (!parent || !node.nodeValue) return NodeFilter.FILTER_REJECT;
        if (heading && heading.contains(parent)) return NodeFilter.FILTER_REJECT;
        if (parent.closest('style, script, template, .rp-detail-store, aside.notes')) {
          return NodeFilter.FILTER_REJECT;
        }
        return NodeFilter.FILTER_ACCEPT;
      }
    });
    // Inline-split words (e.g. <wbr>, <strong>) stay joined; only a block boundary
    // or a <br> between two text nodes becomes a space.
    let previousBlock = null;
    while (walker.nextNode()) {
      const node = walker.currentNode;
      if (node.nodeType === Node.ELEMENT_NODE) {
        values.push(' ');
        continue;
      }
      const block = nearestBlock(node.parentElement, slide);
      if (previousBlock && block !== previousBlock) values.push(' ');
      values.push(node.nodeValue);
      previousBlock = block;
    }
    return normalizeText(values.join(''));
  }

  function nearestBlock(element, stop) {
    let current = element;
    while (current && current !== stop &&
        getComputedStyle(current).display.startsWith('inline')) {
      current = current.parentElement;
    }
    return current || stop;
  }

  function detailSlideText(slide) {
    const values = [];
    slide.querySelectorAll('.rp-detail-store section').forEach(section => {
      values.push(section.dataset.title || '');
      values.push(section.dataset.text || section.textContent || '');
    });
    slide.querySelectorAll('.rp-detail[data-tip]').forEach(term => {
      values.push(term.dataset.tip || '');
    });
    return normalizeText(values.join(' '));
  }

  function buildIndex() {
    const slides = Array.from(document.querySelectorAll(
      '.slide-deck > .slide, .slide-deck > .rp-block > .slide'));
    searchIndex = slides.map((slide, index) => {
      const block = slide.closest('.rp-block');
      return {
        index: index,
        block: (block && block.dataset.rpBlock) || slide.dataset.block || '__deck__',
        blockTitle: normalizeText((block && block.dataset.rpTitle) || slide.dataset.blockTitle) ||
          document.title,
        title: slideTitle(slide, index),
        text: visibleSlideText(slide),
        detailText: detailSlideText(slide)
      };
    });
    return searchIndex;
  }

  function createAgenda() {
    const hotzone = makeOverlay('div', 'rp-agenda-hotzone');
    // Pointer-only hover target; keyboard users reach slides through search.
    hotzone.setAttribute('aria-hidden', 'true');

    const agenda = makeOverlay('nav', 'rp-agenda');
    agenda.setAttribute('aria-label', 'Slide agenda');

    const groups = [];
    searchIndex.forEach(item => {
      let group = groups[groups.length - 1];
      if (!group || group.key !== item.block) {
        group = { key: item.block, title: item.blockTitle, slides: [] };
        groups.push(group);
      }
      group.slides.push(item);
    });

    groups.forEach(group => {
      const block = document.createElement('section');
      block.className = 'rp-agenda-block';

      const header = document.createElement('button');
      header.type = 'button';
      header.className = 'rp-agenda-block-title';
      header.dataset.goto = group.slides[0].index;
      header.textContent = group.title;
      block.appendChild(header);

      const rows = document.createElement('div');
      rows.className = 'rp-agenda-slides';
      group.slides.forEach(item => {
        const row = document.createElement('button');
        row.type = 'button';
        row.className = 'rp-agenda-row';
        row.dataset.goto = item.index;

        const number = document.createElement('span');
        number.className = 'rp-agenda-number';
        number.textContent = String(item.index + 1);
        const title = document.createElement('span');
        title.className = 'rp-agenda-title';
        title.textContent = item.title;
        row.append(number, title);
        rows.appendChild(row);
      });
      block.appendChild(rows);
      agenda.appendChild(block);
    });

    const open = () => {
      if (agendaHotzoneBlocked || isOverview() ||
          document.body.classList.contains('rp-detail-open') ||
          document.body.classList.contains('rp-search-open')) return;
      clearTimeout(agendaCloseTimer);
      updateAgenda();
      document.body.classList.add('rp-agenda-open');
    };
    const scheduleClose = () => {
      clearTimeout(agendaCloseTimer);
      agendaCloseTimer = setTimeout(closeAgenda, 300);
    };

    hotzone.addEventListener('mouseenter', open);
    hotzone.addEventListener('mouseleave', () => {
      agendaHotzoneBlocked = false;
      scheduleClose();
    });
    agenda.addEventListener('mouseenter', () => clearTimeout(agendaCloseTimer));
    agenda.addEventListener('mouseleave', scheduleClose);
    agenda.addEventListener('click', event => {
      const target = event.target.closest('[data-goto]');
      if (!target) return;
      closeAgenda();
      framework.goTo(Number(target.dataset.goto));
    });
  }

  function closeAgenda() {
    clearTimeout(agendaCloseTimer);
    document.body.classList.remove('rp-agenda-open');
  }

  function updateAgenda() {
    const agenda = document.getElementById('rp-agenda');
    if (!agenda || !framework) return;
    agenda.querySelectorAll('.rp-agenda-row').forEach(row => {
      row.classList.toggle('is-current', Number(row.dataset.goto) === framework.currentSlide);
    });
    agenda.querySelectorAll('.rp-agenda-block').forEach(block => {
      block.classList.toggle('is-current-block',
        Boolean(block.querySelector('.rp-agenda-row.is-current')));
    });
  }

  function appendHighlightedText(container, text, query) {
    const source = normalizeText(text);
    const lower = source.toLocaleLowerCase();
    const needle = query.toLocaleLowerCase();
    let matchAt = -1;
    if (lower.length !== source.length) {
      for (let i = 0; i + query.length <= source.length; i += 1) {
        if (source.substr(i, query.length).toLocaleLowerCase() === needle) {
          matchAt = i;
          break;
        }
      }
    } else {
      matchAt = lower.indexOf(needle);
    }
    if (matchAt < 0) {
      container.textContent = source;
      return;
    }

    const start = Math.max(0, matchAt - 42);
    const end = Math.min(source.length, matchAt + query.length + 68);
    if (start > 0) container.appendChild(document.createTextNode('...'));
    container.appendChild(document.createTextNode(source.slice(start, matchAt)));
    const mark = document.createElement('mark');
    mark.textContent = source.slice(matchAt, matchAt + query.length);
    container.appendChild(mark);
    container.appendChild(document.createTextNode(source.slice(matchAt + query.length, end)));
    if (end < source.length) container.appendChild(document.createTextNode('...'));
  }

  function matchingResults(query) {
    const needle = query.toLocaleLowerCase();
    return searchIndex.map(item => {
      const titleHit = item.title.toLocaleLowerCase().includes(needle);
      const textHit = item.text.toLocaleLowerCase().includes(needle);
      const detailHit = item.detailText.toLocaleLowerCase().includes(needle);
      if (!titleHit && !textHit && !detailHit) return null;
      return {
        item: item,
        rank: titleHit ? 0 : (textHit ? 1 : 2),
        source: titleHit ? item.title : (textHit ? item.text : item.detailText)
      };
    }).filter(Boolean).sort((a, b) =>
      a.rank - b.rank || a.item.index - b.item.index
    ).slice(0, 20);
  }

  function updateSearchSelection(index, scroll = true) {
    const rows = Array.from(document.querySelectorAll('#rp-search-results .rp-search-row'));
    const input = document.getElementById('rp-search-input');
    if (!rows.length) {
      selectedResult = 0;
      if (input) input.removeAttribute('aria-activedescendant');
      return;
    }

    selectedResult = Math.max(0, Math.min(index, rows.length - 1));
    rows.forEach((row, rowIndex) => {
      const selected = rowIndex === selectedResult;
      row.classList.toggle('is-selected', selected);
      row.setAttribute('aria-selected', selected ? 'true' : 'false');
    });
    if (input) input.setAttribute('aria-activedescendant', rows[selectedResult].id);
    if (scroll) rows[selectedResult].scrollIntoView({ block: 'nearest' });
  }

  function renderSearch() {
    const input = document.getElementById('rp-search-input');
    const resultsEl = document.getElementById('rp-search-results');
    if (!input || !resultsEl) return;
    const query = input.value.trim();
    resultsEl.replaceChildren();
    selectedResult = 0;
    if (!query) {
      input.removeAttribute('aria-activedescendant');
      return;
    }

    const results = matchingResults(query);
    results.forEach((result, index) => {
      const row = document.createElement('button');
      row.type = 'button';
      row.className = 'rp-search-row';
      row.id = 'rp-search-option-' + result.item.index;
      row.dataset.goto = result.item.index;
      row.setAttribute('role', 'option');
      row.setAttribute('aria-selected', 'false');
      row.tabIndex = -1;

      const meta = document.createElement('span');
      meta.className = 'rp-search-meta';
      meta.textContent = result.item.blockTitle + ' / ' + (result.item.index + 1);
      const title = document.createElement('strong');
      title.className = 'rp-search-title';
      title.textContent = result.item.title;
      const separator = document.createElement('span');
      separator.className = 'rp-search-separator';
      separator.textContent = '. ';
      separator.style.position = 'absolute';
      separator.style.width = '1px';
      separator.style.height = '1px';
      separator.style.padding = '0';
      separator.style.margin = '-1px';
      separator.style.overflow = 'hidden';
      separator.style.clipPath = 'inset(50%)';
      separator.style.whiteSpace = 'nowrap';
      separator.style.border = '0';
      const snippet = document.createElement('span');
      snippet.className = 'rp-search-snippet';
      appendHighlightedText(snippet, result.source, query);
      row.append(meta, title, separator, snippet);
      resultsEl.appendChild(row);
    });
    updateSearchSelection(0, false);
  }

  function moveSearchSelection(delta) {
    const rows = Array.from(document.querySelectorAll('#rp-search-results .rp-search-row'));
    if (!rows.length) return;
    updateSearchSelection((selectedResult + delta + rows.length) % rows.length);
  }

  function activateSearchSelection() {
    const rows = document.querySelectorAll('#rp-search-results .rp-search-row');
    const row = rows[selectedResult];
    if (!row) return;
    const index = Number(row.dataset.goto);
    closeSearch(false);
    framework.goTo(index);
  }

  function createSearch() {
    const root = makeOverlay('div', 'rp-search');
    root.setAttribute('role', 'dialog');
    root.setAttribute('aria-modal', 'true');
    root.setAttribute('aria-label', 'Search slides');

    const dialog = document.createElement('div');
    dialog.className = 'rp-search-dialog';
    const input = document.createElement('input');
    input.id = 'rp-search-input';
    input.type = 'search';
    input.autocomplete = 'off';
    input.placeholder = 'Search slides';
    input.setAttribute('role', 'combobox');
    input.setAttribute('aria-expanded', 'false');
    input.setAttribute('aria-controls', 'rp-search-results');
    input.setAttribute('aria-autocomplete', 'list');
    const results = document.createElement('div');
    results.id = 'rp-search-results';
    results.setAttribute('role', 'listbox');
    dialog.append(input, results);
    root.appendChild(dialog);

    input.addEventListener('input', renderSearch);
    results.addEventListener('mouseover', event => {
      const row = event.target.closest('.rp-search-row');
      if (!row) return;
      const rows = Array.from(results.querySelectorAll('.rp-search-row'));
      updateSearchSelection(rows.indexOf(row), false);
    });
    results.addEventListener('click', event => {
      const row = event.target.closest('.rp-search-row');
      if (!row) return;
      closeSearch(false);
      framework.goTo(Number(row.dataset.goto));
    });
    root.addEventListener('pointerdown', event => {
      if (event.target === root) closeSearch();
    });
  }

  function openSearch() {
    if (isOverview()) return;
    const input = document.getElementById('rp-search-input');
    if (!input) return;
    previousFocus = document.body.classList.contains('rp-detail-open') &&
      overlay.detailOpener() ? overlay.detailOpener() : document.activeElement;
    closeAgenda();
    overlay.closeDetail(false);
    document.body.classList.add('rp-search-open');
    input.setAttribute('aria-expanded', 'true');
    input.value = '';
    renderSearch();
    input.focus();
  }

  function closeSearch(restoreFocus = true) {
    if (!document.body.classList.contains('rp-search-open')) return;
    document.body.classList.remove('rp-search-open');
    const input = document.getElementById('rp-search-input');
    if (input) {
      input.setAttribute('aria-expanded', 'false');
      input.removeAttribute('aria-activedescendant');
    }
    blockAgendaUnderPointer();
    if (restoreFocus) restoreFocusWithoutTooltip(previousFocus);
    previousFocus = null;
  }

  function handleKeydown(event) {
    if (document.body.classList.contains('rp-search-open')) {
      if (event.key === 'Escape') {
        event.preventDefault();
        event.stopImmediatePropagation();
        closeSearch();
      } else if (event.key === 'ArrowDown') {
        event.preventDefault();
        moveSearchSelection(1);
      } else if (event.key === 'ArrowUp') {
        event.preventDefault();
        moveSearchSelection(-1);
      } else if (event.key === 'Enter') {
        event.preventDefault();
        activateSearchSelection();
      } else if (event.key === 'Tab') {
        // aria-modal: keep focus in the dialog; the input is its only tab stop.
        event.preventDefault();
        const input = document.getElementById('rp-search-input');
        if (input) input.focus();
      }
      return true;
    }

    if (isTypingTarget(event.target) || isOverview()) return false;
    const searchShortcut = (event.metaKey || event.ctrlKey) &&
      (event.key.toLocaleLowerCase() === 'k' ||
       (event.code === 'KeyK' && /[^\x00-\x7F]|^Process$/.test(event.key)));
    if (searchShortcut || event.key === '/') {
      event.preventDefault();
      openSearch();
      return true;
    }
    return false;
  }

  function init(instance) {
    framework = instance;
    buildIndex();
    createAgenda();
    createSearch();
    document.addEventListener('pointermove', event => {
      pointerX = event.clientX;
      pointerY = event.clientY;
      if (agendaHotzoneBlocked && !pointerIsInAgendaHotzone()) {
        agendaHotzoneBlocked = false;
      }
    });
    document.addEventListener('pointerdown', event => {
      pointerX = event.clientX;
      pointerY = event.clientY;
    }, true);
    updateAgenda();
  }

  overlay.register('nav', {
    priority: 0,
    init: init,
    keydown: handleKeydown,
    slideChange: updateAgenda,
    openSearch: openSearch,
    closeSearch: closeSearch,
    closeAgenda: closeAgenda,
    buildIndex: buildIndex,
    blockAgendaUnderPointer: blockAgendaUnderPointer
  });
})();
;
/* --- deck-pen.js --- */
/* deck-pen.js - pen mode ink model, canvas renderer, cursor helper and the
 * deck-window controller (overlay module 'pen'). No DOM access at load time.
 * Coordinates are 0..1 of the slide box. */
(function () {
  'use strict';

  var MODES = ['laser', 'pen', 'highlighter', 'eraser', 'magnifier'];
  var ZOOMS = [2, 3, 4];
  var SIZES = { 1: 4, 2: 8, 3: 16 };
  var PALETTE = ['#e53935', '#fdd835', '#43a047', '#1e88e5', '#ffffff', '#000000'];
  var HIGHLIGHTER_ALPHA = 0.35;
  var HIGHLIGHTER_WIDTH_FACTOR = 3;
  var DEFAULT_COLORS = { laser: 0, pen: 0, highlighter: 1 };
  var BASE_WIDTH = 1920;

  function createModel(opts) {
    opts = opts || {};
    var fadeMs = opts.fadeMs == null ? 3000 : opts.fadeMs;
    var now = opts.now || function () { return Date.now(); };
    var bySlide = {};
    var current = null;
    // One chosen colour per drawing mode; the eraser and magnifier have none and
    // show the last drawing mode's.
    var colors = { laser: DEFAULT_COLORS.laser, pen: DEFAULT_COLORS.pen, highlighter: DEFAULT_COLORS.highlighter };
    var lastDrawMode = 'laser';
    var nextId = 1;

    // Eraser and magnifier draw nothing and have no colour of their own.
    function drawsInk(name) {
      return name !== 'eraser' && name !== 'magnifier';
    }

    function list(slide) {
      return bySlide[slide] || (bySlide[slide] = []);
    }

    function alive(stroke, t) {
      for (var i = 0; i < stroke.points.length; i++) {
        if (1 - (t - stroke.points[i].t) / fadeMs > 0) return true;
      }
      return false;
    }

    // Remove expired laser strokes so the model does not grow without bound.
    function prune(slide) {
      var t = now();
      var kept = list(slide).filter(function (s) {
        return s === current || s.mode !== 'laser' || alive(s, t);
      });
      bySlide[slide] = kept;
      return kept;
    }

    var model = {
      mode: 'laser',
      size: 2,
      // Magnifier zoom factor, a setting separate from the pen size.
      zoom: 2,
      // Read-only view of the colour the current mode uses.
      get colorIndex() { return this.effectiveColor(); },

      setMode: function (name) {
        if (MODES.indexOf(name) < 0) return;
        this.mode = name;
        if (drawsInk(name)) lastDrawMode = name;
      },
      setZoom: function (n) {
        if (ZOOMS.indexOf(n) >= 0) this.zoom = n;
      },
      setSize: function (n) {
        if (Object.prototype.hasOwnProperty.call(SIZES, n)) this.size = Number(n);
      },
      setColor: function (i) {
        if (!drawsInk(this.mode)) return;
        if (typeof i === 'number' && i % 1 === 0 && i >= 0 && i < PALETTE.length) {
          colors[this.mode] = i;
        }
      },

      // Palette index the current mode draws with (each drawing mode keeps its own).
      effectiveColor: function () {
        return colors[drawsInk(this.mode) ? this.mode : lastDrawMode];
      },

      // Returns the new stroke id, or null in eraser or magnifier mode (no stroke
      // is created).
      begin: function (slide, x, y) {
        if (!drawsInk(this.mode)) return null;
        var color = this.effectiveColor();
        current = {
          id: nextId++, slide: slide, mode: this.mode, size: this.size,
          colorIndex: color, points: [{ x: x, y: y, t: now() }]
        };
        list(slide).push(current);
        return current.id;
      },
      extend: function (x, y) {
        if (current) current.points.push({ x: x, y: y, t: now() });
      },
      end: function () {
        current = null;
      },

      // radius is in normalized units. Without aspect it applies per axis, so the
      // hit area is an ellipse on a non-square slide. With aspect (width / height)
      // x distances are scaled by it and radius is a fraction of the slide height,
      // which makes the hit area a circle in pixels.
      eraseAt: function (slide, x, y, radius, aspect) {
        var r = radius == null ? 0.02 : radius;
        var k = aspect > 0 ? aspect : 1;
        var removed = 0;
        bySlide[slide] = list(slide).filter(function (s) {
          if (s.mode === 'laser') return true;
          var hit = false;
          var pts = s.points;
          if (pts.length === 1) {
            hit = dist(x * k, y, pts[0].x * k, pts[0].y, pts[0].x * k, pts[0].y) <= r;
          }
          for (var i = 1; i < pts.length && !hit; i++) {
            hit = dist(x * k, y, pts[i - 1].x * k, pts[i - 1].y, pts[i].x * k, pts[i].y) <= r;
          }
          if (hit) removed++;
          return !hit;
        });
        return removed;
      },

      clear: function (slide) {
        bySlide[slide] = [];
      },

      showSlide: function (slide) {
        Object.keys(bySlide).forEach(function (k) {
          bySlide[k] = bySlide[k].filter(function (s) { return s.mode !== 'laser'; });
        });
        list(slide);
      },

      visible: function (slide) {
        var t = now();
        var out = [];
        prune(slide).forEach(function (s) {
          var pts = [];
          s.points.forEach(function (p) {
            var a = s.mode === 'laser' ? 1 - (t - p.t) / fadeMs : 1;
            if (a > 0) pts.push({ x: p.x, y: p.y, alpha: a });
          });
          if (pts.length) {
            out.push({ mode: s.mode, size: s.size, colorIndex: s.colorIndex, points: pts });
          }
        });
        return out;
      },

      animating: function (slide) {
        if (current) return true;
        var t = now();
        return list(slide).some(function (s) {
          return s.mode === 'laser' && alive(s, t);
        });
      }
    };
    return model;
  }

  // Distance from (px, py) to the segment (ax, ay)-(bx, by), normalized units.
  function dist(px, py, ax, ay, bx, by) {
    var dx = bx - ax;
    var dy = by - ay;
    var len2 = dx * dx + dy * dy;
    var u = len2 === 0 ? 0 : ((px - ax) * dx + (py - ay) * dy) / len2;
    u = Math.max(0, Math.min(1, u));
    var cx = ax + u * dx;
    var cy = ay + u * dy;
    return Math.sqrt((px - cx) * (px - cx) + (py - cy) * (py - cy));
  }

  function render(ctx, width, height, strokes) {
    ctx.clearRect(0, 0, width, height);
    (strokes || []).forEach(function (s) {
      var w = SIZES[s.size] * width / BASE_WIDTH;
      if (s.mode === 'highlighter') w *= HIGHLIGHTER_WIDTH_FACTOR;
      ctx.lineCap = 'round';
      ctx.lineJoin = 'round';
      ctx.lineWidth = w;
      ctx.strokeStyle = PALETTE[s.colorIndex];
      var pts = s.points;
      if (s.mode === 'laser') {
        ctx.globalAlpha = pts.length ? pts[0].alpha : 1;
        if (pts.length === 1) segment(ctx, pts[0], pts[0], width, height);
        for (var i = 1; i < pts.length; i++) {
          ctx.globalAlpha = pts[i].alpha;
          segment(ctx, pts[i - 1], pts[i], width, height);
        }
      } else {
        ctx.globalAlpha = s.mode === 'highlighter' ? HIGHLIGHTER_ALPHA : 1;
        ctx.beginPath();
        ctx.moveTo(pts[0].x * width, pts[0].y * height);
        if (pts.length === 1) ctx.lineTo(pts[0].x * width, pts[0].y * height);
        for (var j = 1; j < pts.length; j++) {
          ctx.lineTo(pts[j].x * width, pts[j].y * height);
        }
        ctx.stroke();
      }
      ctx.globalAlpha = 1;
    });
  }

  function segment(ctx, a, b, width, height) {
    ctx.beginPath();
    ctx.moveTo(a.x * width, a.y * height);
    ctx.lineTo(b.x * width, b.y * height);
    ctx.stroke();
  }

  // CSS cursor value: a pen tip tinted with the palette colour, hotspot at the tip.
  function cursorFor(colorIndex, size) {
    var color = PALETTE[colorIndex] || PALETTE[0];
    var r = 2 + (SIZES[size] || SIZES[2]) / 4;
    var svg = '<svg xmlns="http://www.w3.org/2000/svg" width="32" height="32" viewBox="0 0 32 32">'
      + '<path d="M2 30 L6 20 L22 4 L28 10 L12 26 Z" fill="' + color + '" stroke="#333333" stroke-width="1.5" stroke-linejoin="round"/>'
      + '<circle cx="2" cy="30" r="' + r + '" fill="' + color + '" stroke="#333333" stroke-width="1"/>'
      + '</svg>';
    return 'url("data:image/svg+xml,' + encodeURIComponent(svg) + '") 2 30, crosshair';
  }

  // Lens diameter as a fraction of the slide height.
  var LENS_DIAMETER = 0.28;

  // Magnifier lens placement. rect is the slide box (viewport pixels), x/y the
  // pointer in 0..1 slide coordinates, canvasW/H the design canvas (1080 high).
  // left/top/size place the circle, clamped fully inside rect; tx/ty/scale
  // place the clone (origin top left) so the pointer's slide point sits at the
  // lens centre, even when the clamp moves the lens off the pointer.
  function lensGeometry(o) {
    var r = o.rect;
    var size = o.diameter > 0 ? o.diameter : r.height * LENS_DIAMETER;
    size = Math.max(0, Math.min(size, r.width, r.height));
    var px = r.left + o.x * r.width;
    var py = r.top + o.y * r.height;
    var left = Math.max(r.left, Math.min(r.left + r.width - size, px - size / 2));
    var top = Math.max(r.top, Math.min(r.top + r.height - size, py - size / 2));
    var scale = o.zoom * r.width / o.canvasW;
    return {
      left: left,
      top: top,
      size: size,
      tx: size / 2 - scale * o.x * o.canvasW,
      ty: size / 2 - scale * o.y * o.canvasH,
      scale: scale
    };
  }

  // --- DOM controller -------------------------------------------------------
  // Everything below touches the DOM only when called, never at load time.

  var MODE_LABELS = {
    laser: 'Laser', pen: 'Pen', highlighter: 'Highlighter', eraser: 'Eraser', magnifier: 'Magnifier'
  };
  var SIZE_LABELS = { 1: 'thin', 2: 'medium', 3: 'thick' };
  var MODE_CODES = { KeyP: 'laser', KeyO: 'pen', KeyI: 'highlighter', KeyU: 'eraser', KeyY: 'magnifier' };
  var BASE_HEIGHT = 1080;
  // Eraser radius in design pixels (1080-high slide) is the stroke width times this.
  var ERASER_FACTOR = 2;

  var surfaces = [];
  // deck-pen.css next to this script, for windows that must load it themselves.
  var cssHref = null;
  if (typeof document !== 'undefined' && document.currentScript && document.currentScript.src) {
    var src = document.currentScript.src;
    if (/deck-pen\.js(\?[^#]*)?(#.*)?$/.test(src)) {
      cssHref = src.replace(/deck-pen\.js(\?[^#]*)?(#.*)?$/, 'deck-pen.css');
    }
  }

  function isTypingTarget(target) {
    if (!target) return false;
    var tag = target.tagName;
    return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' ||
      Boolean(target.isContentEditable);
  }

  function consume(event) {
    event.preventDefault();
    event.stopImmediatePropagation();
  }

  // The single controller shared by every surface (deck window, presenter preview).
  function createController(opts) {
    var model = createModel({ fadeMs: opts.fadeMs });
    var getSlide = opts.getSlide;
    var getSlideElement = opts.getSlideElement || function () { return null; };
    var getDeck = opts.getDeck || function () { return null; };
    var listeners = [];

    function emit() {
      listeners.slice().forEach(function (fn) { fn(controller); });
    }

    function redrawAll() {
      surfaces.forEach(function (s) { s.redraw(); });
    }

    // Each surface runs its own loop on its own window's requestAnimationFrame,
    // so a throttled deck window does not delay presenter frames (and back).
    function schedule() {
      surfaces.forEach(function (s) { s.schedule(); });
    }

    // A loop keeps running only while a pointer is down or laser ink is fading.
    function needsFrames() {
      return surfaces.some(function (s) { return s.isDrawing(); }) ||
        model.animating(getSlide());
    }

    function stopDrawing() {
      model.end();
      surfaces.forEach(function (s) { s.cancel(); });
    }

    function hideLens() {
      controller.lens.visible = false;
    }

    // Lens position in 0..1 slide coordinates; drawing it is left to the surfaces.
    function setLens(x, y, visible) {
      var lens = controller.lens;
      if (typeof x === 'number' && isFinite(x)) lens.x = Math.max(0, Math.min(1, x));
      if (typeof y === 'number' && isFinite(y)) lens.y = Math.max(0, Math.min(1, y));
      lens.visible = Boolean(visible);
      emit();
      schedule();
    }

    function setActive(on) {
      on = Boolean(on);
      if (on === controller.active) return;
      if (!on) {
        stopDrawing();
        hideLens();
      }
      controller.active = on;
      emit();
      schedule();
    }

    function selectMode(mode, toggles) {
      if (toggles && controller.active && model.mode === mode) {
        setActive(false);
        return;
      }
      model.end();
      if (!controller.active || model.mode !== mode) hideLens();
      model.setMode(mode);
      if (controller.active) emit();
      else setActive(true);
    }

    function keyAction(code) {
      if (MODE_CODES[code]) {
        return function () { selectMode(MODE_CODES[code], code === 'KeyP'); };
      }
      if (code === 'KeyC') {
        return function () {
          model.end();
          model.clear(getSlide());
          redrawAll();
        };
      }
      var digit = /^Digit([1-9])$/.exec(code || '');
      if (digit) {
        var n = Number(digit[1]);
        // In magnifier mode 1-3 pick the zoom and 4-9 do nothing (still consumed).
        return function () {
          if (model.mode === 'magnifier') {
            if (n > 3) return;
            model.setZoom(n + 1);
          } else if (n <= 3) {
            model.setSize(n);
          } else {
            model.setColor(n - 4);
          }
          emit();
        };
      }
      return null;
    }

    var controller = {
      model: model,
      active: false,
      lens: { x: 0.5, y: 0.5, visible: false },
      setLens: setLens,
      onChange: function (fn) {
        listeners.push(fn);
        return function () {
          var i = listeners.indexOf(fn);
          if (i >= 0) listeners.splice(i, 1);
        };
      },
      togglePen: function () { setActive(!controller.active); },
      setActive: setActive,
      // Consumes (preventDefault + stopImmediatePropagation) and returns true for
      // plain keys of the pen key map and for plain Esc while pen mode is on.
      handleKey: function (event) {
        if (isTypingTarget(event.target)) return false;
        if (event.ctrlKey || event.metaKey) return false;
        // Pen keys are plain keys (no modifier), matched by physical key position
        // (event.code) and before the IME guard so they also work while a Korean or
        // Japanese IME is active (Chromium reports keyCode 229 for those letters).
        // Alt/Shift chords are left to the browser and OS.
        if (!event.altKey && !event.shiftKey) {
          var action = keyAction(event.code);
          if (action) {
            consume(event);
            if (!event.repeat) action();
            return true;
          }
        }
        if (event.isComposing || event.keyCode === 229) return false;
        if (event.key === 'Escape' && controller.active) {
          consume(event);
          // Held Esc: act once, so the repeats neither re-run this nor reach the
          // framework's fullscreen exit.
          if (!event.repeat) setActive(false);
          return true;
        }
        return false;
      },
      showSlide: function (slide) {
        stopDrawing();
        // A new slide hides the lens until the pointer moves again.
        hideLens();
        model.showSlide(slide);
        redrawAll();
      },
      currentSlide: function () { return getSlide(); },
      // Live element of the active slide and the live deck (the lens source).
      slideElement: function () { return getSlideElement(); },
      deckElement: function () { return getDeck(); },
      // Design canvas: 1080 high, width from the deck's ratio variables (the
      // same maths as PresenterView._canvasSize).
      canvasSize: function () {
        var deck = getDeck();
        var style = deck ? deck.ownerDocument.defaultView.getComputedStyle(deck) : null;
        var rw = style ? parseFloat(style.getPropertyValue('--slide-ratio-w')) : NaN;
        var rh = style ? parseFloat(style.getPropertyValue('--slide-ratio-h')) : NaN;
        if (!(rw > 0)) rw = 16;
        if (!(rh > 0)) rh = 9;
        return { w: Math.round(BASE_HEIGHT * rw / rh), h: BASE_HEIGHT };
      },
      redraw: redrawAll,
      schedule: schedule,
      needsFrames: needsFrames,
      surfaceCount: function () { return surfaces.length; }
    };
    return controller;
  }

  // Binds a canvas in any window to the shared controller. getRect() returns the
  // slide box in that window's viewport pixels. isPrimary also binds the keys.
  // Optional isInert() makes the canvas pointer-inert and refuse strokes while
  // it returns true (the deck window passes overview mode).
  function attachSurface(o) {
    var controller = api.controller;
    if (!controller) throw new Error('DeckPen controller is not initialised');
    var doc = o.doc;
    var win = doc.defaultView;
    var canvas = o.canvas;
    var ctx = canvas.getContext('2d');
    var pointerId = null;
    var frameId = null;
    var model = controller.model;

    function layout() {
      var r = o.getRect();
      canvas.style.left = r.left + 'px';
      canvas.style.top = r.top + 'px';
      canvas.style.width = r.width + 'px';
      canvas.style.height = r.height + 'px';
      var dpr = win.devicePixelRatio || 1;
      var w = Math.max(1, Math.round(r.width * dpr));
      var h = Math.max(1, Math.round(r.height * dpr));
      if (canvas.width !== w) canvas.width = w;
      if (canvas.height !== h) canvas.height = h;
    }

    function inert() {
      return Boolean(o.isInert && o.isInert());
    }

    function redraw() {
      sync();
      layout();
      render(ctx, canvas.width, canvas.height, model.visible(controller.currentSlide()));
      updateLens();
    }

    // --- Magnifier lens ------------------------------------------------
    // One lens per surface, created lazily next to the canvas in this
    // surface's document: div.rp-overlay-ui.rp-lens, inert, aria-hidden and
    // pointer-events none, never inside .slide. It holds a clone of the active
    // slide at design size, scaled so the pointer's slide point is at its
    // centre, plus a copy of this surface's pen canvas so ink is magnified too.
    // The clone is re-made on show, slide change, class changes in the active
    // slide (debounced) and resize, never per frame.
    // Limits of a DOM clone: canvas bitmaps are not cloned, so each source
    // canvas is copied with drawImage on this surface's frames while the lens
    // is visible (WebGL canvases only if their buffer is preserved). Iframes
    // are cloned as plain elements and reload; videos show their poster or
    // first frame and do not play. The clone has no ids, so SVG url(#id) and
    // <use href> resolve document-wide: against the live slide in the deck
    // window and against the current-slide preview (which keeps ids) in the
    // presenter window; a target outside the slide is missing there.
    var lens = null;
    var lensShown = false;
    var lensDirty = true;
    var lensTimer = null;
    var lensMaxTimer = null;
    var lensObserver = null;

    function lensWanted() {
      if (!magnifying() || !controller.lens.visible || inert()) return false;
      var r = o.getRect();
      return r.width > 0 && r.height > 0;
    }

    function buildLens() {
      var el = doc.createElement('div');
      el.className = 'rp-overlay-ui rp-lens';
      el.setAttribute('inert', '');
      el.setAttribute('aria-hidden', 'true');
      el.hidden = true;
      var view = doc.createElement('div');
      view.className = 'rp-lens-view';
      var ink = doc.createElement('canvas');
      ink.className = 'rp-lens-ink';
      el.appendChild(view);
      canvas.parentNode.insertBefore(el, canvas.nextSibling);
      lens = { el: el, view: view, ink: ink, slide: null, size: null, sources: [], copies: [] };
    }

    // No ids, no scripts, no inline handlers, no autoplay, no radio grouping
    // with the live slide (a shared name would uncheck the live input).
    function neutralise(root) {
      var all = [root].concat(Array.prototype.slice.call(root.querySelectorAll('*')));
      all.forEach(function (el) {
        if (el.tagName === 'SCRIPT') {
          if (el.parentNode) el.parentNode.removeChild(el);
          return;
        }
        Array.prototype.slice.call(el.attributes).forEach(function (a) {
          var n = a.name.toLowerCase();
          if (n === 'id' || n === 'autofocus' || n === 'autoplay' || n.indexOf('on') === 0 ||
              (n === 'name' && el.tagName === 'INPUT')) {
            el.removeAttribute(a.name);
          }
        });
      });
    }

    function cloneSlide() {
      var slide = controller.slideElement();
      var size = controller.canvasSize();
      lens.view.textContent = '';
      lens.view.style.width = size.w + 'px';
      lens.view.style.height = size.h + 'px';
      lens.slide = slide;
      lens.size = size;
      lens.sources = [];
      lens.copies = [];
      lensDirty = false;
      if (!slide) return;

      var liveDeck = controller.deckElement();
      var wrap = doc.createElement('div');
      if (liveDeck) {
        wrap.className = Array.prototype.filter.call(liveDeck.classList, function (name) {
          return name !== 'overview-mode';
        }).join(' ');
        if (liveDeck.hasAttribute('data-fit')) wrap.setAttribute('data-fit', liveDeck.getAttribute('data-fit'));
        if (liveDeck.lang) wrap.lang = liveDeck.lang;
      }
      wrap.classList.add('slide-deck');

      var clone = doc.importNode(slide, true);
      neutralise(clone);
      Array.prototype.slice.call(clone.classList).forEach(function (name) {
        if (name === 'leaving' || name === 'entering' || name.indexOf('transition-') === 0) {
          clone.classList.remove(name);
        }
      });
      clone.classList.add('active');
      wrap.appendChild(clone);
      lens.view.appendChild(wrap);
      lens.view.appendChild(lens.ink);
      lens.sources = Array.prototype.slice.call(slide.querySelectorAll('canvas'));
      lens.copies = Array.prototype.slice.call(clone.querySelectorAll('canvas'));
      watchSlide(slide);
    }

    function watchSlide(slide) {
      if (lensObserver) lensObserver.disconnect();
      lensObserver = new MutationObserver(queueReclone);
      lensObserver.observe(slide, { attributes: true, attributeFilter: ['class'], subtree: true });
    }

    // Fragment reveals and other class changes settle 50 ms before one
    // re-clone. Under continuous class churn the max-wait timer still
    // re-clones at most 200 ms after the first pending mutation.
    function reclone() {
      clearTimeout(lensTimer);
      clearTimeout(lensMaxTimer);
      lensTimer = null;
      lensMaxTimer = null;
      lensDirty = true;
      if (lensShown) redraw();
    }

    function queueReclone() {
      clearTimeout(lensTimer);
      lensTimer = setTimeout(reclone, 50);
      if (!lensMaxTimer) lensMaxTimer = setTimeout(reclone, 200);
    }

    function hideLensEl() {
      lensShown = false;
      lensDirty = true;
      clearTimeout(lensTimer);
      clearTimeout(lensMaxTimer);
      lensTimer = null;
      lensMaxTimer = null;
      if (lensObserver) {
        lensObserver.disconnect();
        lensObserver = null;
      }
      if (!lens) return;
      lens.el.hidden = true;
      // Drop the clone so no hidden copy of the slide stays in the document.
      lens.view.textContent = '';
      lens.slide = null;
      lens.sources = [];
      lens.copies = [];
    }

    function copyCanvas(src, dst) {
      if (dst.width !== src.width) dst.width = src.width;
      if (dst.height !== src.height) dst.height = src.height;
      try {
        var g = dst.getContext('2d');
        g.clearRect(0, 0, dst.width, dst.height);
        if (src.width && src.height) g.drawImage(src, 0, 0);
      } catch (e) { /* a canvas that cannot be drawn stays blank in the lens */ }
    }

    function updateLens() {
      if (!lensWanted()) {
        if (lensShown) hideLensEl();
        return;
      }
      if (!lens) buildLens();
      if (!lensShown || lensDirty || controller.slideElement() !== lens.slide) cloneSlide();
      var g = lensGeometry({
        rect: o.getRect(), x: controller.lens.x, y: controller.lens.y, zoom: model.zoom,
        canvasW: lens.size.w, canvasH: lens.size.h
      });
      var st = lens.el.style;
      st.left = g.left + 'px';
      st.top = g.top + 'px';
      st.width = g.size + 'px';
      st.height = g.size + 'px';
      lens.view.style.transform = 'translate(' + g.tx + 'px, ' + g.ty + 'px) scale(' + g.scale + ')';
      lens.el.hidden = false;
      lensShown = true;
      copyCanvas(canvas, lens.ink);
      for (var i = 0; i < lens.sources.length; i++) {
        if (lens.copies[i]) copyCanvas(lens.sources[i], lens.copies[i]);
      }
    }

    // Source canvases may animate, so they are copied every frame while shown.
    function lensNeedsFrames() {
      return lensShown && lens.sources.length > 0;
    }

    // Mode, zoom and visibility changes: hide at once, or draw on the next frame.
    function onLensChange() {
      if (lensShown && !lensWanted()) hideLensEl();
      else if (lensShown || lensWanted()) schedule();
    }

    function onResize() {
      if (lensShown) queueReclone();
    }

    function point(event) {
      var r = o.getRect();
      return {
        x: (event.clientX - r.left) / r.width,
        y: (event.clientY - r.top) / r.height,
        aspect: r.width / r.height
      };
    }

    function apply(event, starting) {
      var p = point(event);
      var slide = controller.currentSlide();
      if (model.mode === 'eraser') {
        var radius = SIZES[model.size] * ERASER_FACTOR / BASE_HEIGHT;
        model.eraseAt(slide, p.x, p.y, radius, p.aspect);
      } else if (starting) {
        model.begin(slide, p.x, p.y);
      } else {
        model.extend(p.x, p.y);
      }
    }

    function sync() {
      var off = inert();
      if (off) finish();
      canvas.classList.toggle('active', controller.active && !off);
      if (model.mode === 'eraser') canvas.style.cursor = 'cell';
      else if (model.mode === 'magnifier') canvas.style.cursor = 'crosshair';
      else canvas.style.cursor = cursorFor(model.effectiveColor(), model.size);
    }

    function magnifying() {
      return controller.active && model.mode === 'magnifier';
    }

    function onDown(event) {
      // Magnifier mode only tracks the pointer: no stroke, no capture.
      if (!controller.active || inert() || pointerId !== null || model.mode === 'magnifier') return;
      if (event.pointerType === 'mouse' && event.button !== 0) return;
      event.preventDefault();
      pointerId = event.pointerId;
      try { canvas.setPointerCapture(pointerId); } catch (e) { /* synthetic pointer */ }
      apply(event, true);
      controller.redraw();
      controller.schedule();
    }

    function onMove(event) {
      if (pointerId === null && magnifying()) {
        if (inert()) return;
        var p = point(event);
        controller.setLens(p.x, p.y, true);
        return;
      }
      if (event.pointerId !== pointerId) return;
      apply(event, false);
    }

    function onLeave() {
      if (magnifying() && controller.lens.visible) controller.setLens(null, null, false);
    }

    function onUp(event) {
      if (event.type === 'pointercancel' && pointerId === null) onLeave();
      if (event.pointerId !== pointerId) return;
      if (event.type === 'pointerup') apply(event, false);
      finish();
      controller.redraw();
      controller.schedule();
    }

    function finish() {
      if (pointerId === null) return;
      var id = pointerId;
      pointerId = null;
      model.end();
      try {
        if (canvas.hasPointerCapture(id)) canvas.releasePointerCapture(id);
      } catch (e) { /* already released */ }
    }

    function onKey(event) { controller.handleKey(event); }

    function frame() {
      frameId = null;
      redraw();
      if (controller.needsFrames() || lensNeedsFrames()) schedule();
    }

    function schedule() {
      if (frameId === null) frameId = win.requestAnimationFrame(frame);
    }

    var surface = {
      redraw: redraw,
      schedule: schedule,
      isDrawing: function () { return pointerId !== null; },
      cancel: finish
    };

    canvas.addEventListener('pointerdown', onDown);
    canvas.addEventListener('pointermove', onMove);
    canvas.addEventListener('pointerup', onUp);
    canvas.addEventListener('pointercancel', onUp);
    canvas.addEventListener('lostpointercapture', onUp);
    canvas.addEventListener('pointerleave', onLeave);
    win.addEventListener('resize', redraw);
    win.addEventListener('resize', onResize);
    if (o.isPrimary) win.addEventListener('keydown', onKey, true);
    var unsubscribe = controller.onChange(sync);
    var unsubscribeLens = controller.onChange(onLensChange);
    surfaces.push(surface);
    sync();
    redraw();

    return {
      redraw: redraw,
      destroy: function () {
        finish();
        if (frameId !== null) {
          try { win.cancelAnimationFrame(frameId); } catch (e) { /* window closed */ }
          frameId = null;
        }
        canvas.removeEventListener('pointerdown', onDown);
        canvas.removeEventListener('pointermove', onMove);
        canvas.removeEventListener('pointerup', onUp);
        canvas.removeEventListener('pointercancel', onUp);
        canvas.removeEventListener('lostpointercapture', onUp);
        canvas.removeEventListener('pointerleave', onLeave);
        win.removeEventListener('resize', redraw);
        win.removeEventListener('resize', onResize);
        if (o.isPrimary) win.removeEventListener('keydown', onKey, true);
        unsubscribe();
        unsubscribeLens();
        hideLensEl();
        if (lens && lens.el.parentNode) lens.el.parentNode.removeChild(lens.el);
        lens = null;
        var i = surfaces.indexOf(surface);
        if (i >= 0) surfaces.splice(i, 1);
      }
    };
  }

  // Turns el (in any document) into the mode badge; update(show) refreshes it
  // from the shared controller.
  function buildBadge(el) {
    var doc = el.ownerDocument;
    el.classList.add('rp-overlay-ui', 'rp-pen-badge');
    el.setAttribute('role', 'status');
    el.setAttribute('aria-live', 'polite');
    el.hidden = true;
    var swatch = doc.createElement('span');
    swatch.className = 'rp-pen-swatch';
    swatch.setAttribute('aria-hidden', 'true');
    var label = doc.createElement('span');
    label.className = 'rp-pen-label';
    el.appendChild(swatch);
    el.appendChild(label);
    return {
      el: el,
      update: function (show) {
        var model = api.controller.model;
        el.hidden = !show;
        el.setAttribute('data-mode', model.mode);
        var magnifier = model.mode === 'magnifier';
        label.textContent = magnifier
          ? MODE_LABELS.magnifier + ' ' + model.zoom + 'x'
          : MODE_LABELS[model.mode] + ', ' + SIZE_LABELS[model.size];
        swatch.hidden = model.mode === 'eraser';
        // The magnifier shows a neutral swatch (theme colour) instead of ink.
        swatch.classList.toggle('rp-pen-swatch-neutral', magnifier);
        swatch.style.backgroundColor = magnifier ? '' : PALETTE[model.effectiveColor()];
      }
    };
  }

  // Deck window: body-level canvas over the deck box plus the mode badge.
  function initDeck(framework, deck) {
    if (api.controller) return;
    var overlay = window.DeckOverlay;
    var penOpts = framework.pen || {};
    var controller = createController({
      fadeMs: penOpts.fadeMs,
      getSlide: function () { return framework.currentSlide; },
      getSlideElement: function () { return framework.slides[framework.currentSlide] || null; },
      getDeck: function () { return deck; }
    });
    api.controller = controller;

    var canvas = overlay.makeOverlay('canvas', 'rp-pen-canvas');
    canvas.classList.add('rp-pen-canvas');
    canvas.setAttribute('aria-hidden', 'true');

    var badge = overlay.makeOverlay('div', 'rp-pen-badge');
    var badgeUi = buildBadge(badge);

    function deckRect() { return deck.getBoundingClientRect(); }

    function placeBadge() {
      var r = deckRect();
      badge.style.left = r.left + 'px';
      badge.style.top = r.top + 'px';
    }

    function syncBadge() {
      badgeUi.update(controller.active && penOpts.audienceBadge !== false);
      placeBadge();
    }

    var surface = attachSurface({
      doc: document, canvas: canvas, getRect: deckRect, isPrimary: true,
      isInert: function () { return deck.classList.contains('overview-mode'); }
    });
    controller.onChange(syncBadge);
    syncBadge();
    // The deck scale lives in the deck's inline style; overview mode in its class.
    new MutationObserver(function () {
      surface.redraw();
      placeBadge();
    }).observe(deck, { attributes: true, attributeFilter: ['style', 'class'] });
    window.addEventListener('resize', placeBadge);
  }

  var api = {
    MODES: MODES, SIZES: SIZES, ZOOMS: ZOOMS, PALETTE: PALETTE,
    HIGHLIGHTER_ALPHA: HIGHLIGHTER_ALPHA,
    HIGHLIGHTER_WIDTH_FACTOR: HIGHLIGHTER_WIDTH_FACTOR,
    createModel: createModel, render: render, cursorFor: cursorFor,
    lensGeometry: lensGeometry, LENS_DIAMETER: LENS_DIAMETER,
    attachSurface: attachSurface, buildBadge: buildBadge,
    cssHref: cssHref,
    controller: null
  };
  if (typeof window !== 'undefined') {
    window.DeckPen = window.DeckPen || api;
    if (window.DeckPen === api && window.DeckOverlay) {
      window.DeckOverlay.register('pen', {
        priority: 0,
        init: initDeck,
        slideChange: function () {
          if (api.controller) api.controller.showSlide(api.controller.currentSlide());
        }
      });
    }
  }
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})();
;
/* --- slide-framework.js --- */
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
;
/* --- quiz-component.js --- */
/**
 * Reactive Presentation - Interactive Quiz Component
 *
 * Usage:
 *   <div class="quiz" data-quiz="q1">
 *     <div class="quiz-question">Question text?</div>
 *     <div class="quiz-options">
 *       <button class="quiz-option" data-correct="false">A) Wrong</button>
 *       <button class="quiz-option" data-correct="true">B) Right</button>
 *       <button class="quiz-option" data-correct="false">C) Wrong</button>
 *     </div>
 *     <div class="quiz-feedback"></div>
 *   </div>
 */

class QuizManager {
  constructor() {
    this.quizzes = new Map();
    if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', () => this.init());
    else this.init();
  }

  init() {
    document.querySelectorAll('.quiz').forEach(quiz => {
      const id = quiz.dataset.quiz;
      const options = quiz.querySelectorAll('.quiz-option');
      // Right/wrong must never be conveyed by colour alone (WCAG 1.4.1): a quiz authored
      // without a .quiz-feedback element gets one, so the text result always appears.
      let feedback = quiz.querySelector('.quiz-feedback');
      if (!feedback) {
        feedback = document.createElement('div');
        feedback.className = 'quiz-feedback';
        quiz.appendChild(feedback);
      }
      if (!feedback.hasAttribute('aria-live')) feedback.setAttribute('aria-live', 'polite');
      const state = { answered: false, correct: false };
      this.quizzes.set(id, state);

      options.forEach(opt => {
        opt.addEventListener('click', () => {
          if (state.answered) return;
          state.answered = true;
          const isCorrect = opt.dataset.correct === 'true';
          state.correct = isCorrect;

          // Mark all options
          options.forEach(o => {
            o.classList.add('disabled');
            if (o.dataset.correct === 'true' && isCorrect) {
              o.classList.add('correct');
            } else if (o === opt && !isCorrect) {
              o.classList.add('wrong');
            }
          });

          // Show feedback
          if (feedback) {
            const explanation = opt.dataset.explain || quiz.dataset.explain || '';
            if (isCorrect) {
              feedback.innerHTML = `<div class="quiz-result correct">
                <span class="quiz-icon" aria-hidden="true">&#10003;</span> 정답입니다!
                ${explanation ? `<div class="quiz-explain">${explanation}</div>` : ''}
              </div>`;
            } else {
              feedback.innerHTML = `<div class="quiz-result wrong">
                <span class="quiz-icon" aria-hidden="true">&#215;</span> 오답입니다. 다시 생각해보세요.
                ${explanation ? `<div class="quiz-explain">${explanation}</div>` : ''}
              </div>`;
            }
            feedback.classList.add('show');
            // The feedback adds height after the slide was fitted; re-fit shrink-only so
            // the revealed text never pushes the slide into a scroll.
            const slide = quiz.closest('.slide');
            if (slide && window.ReactiveFit) {
              window.ReactiveFit.fitSlide(slide, { force: true, shrinkOnly: true });
            }
          }

          // Wrong answer: allow retry after brief feedback
          if (!isCorrect) {
            setTimeout(() => {
              state.answered = false;
              state.correct = false;
              options.forEach(o => {
                o.classList.remove('disabled', 'correct');
                // Keep wrong class on selected option briefly visible, then remove
                if (o === opt) {
                  o.classList.add('wrong-fade');
                  setTimeout(() => o.classList.remove('wrong', 'wrong-fade'), 300);
                } else {
                  o.classList.remove('wrong');
                }
              });
              if (feedback) {
                feedback.classList.remove('show');
                // Feedback is gone again: re-fit fully so the retry is not left at the
                // reduced zoom the shrink-only pass applied.
                const retrySlide = quiz.closest('.slide');
                if (retrySlide && window.ReactiveFit) {
                  window.ReactiveFit.fitSlide(retrySlide, { force: true });
                }
              }
            }, 1500);
          }
        });
      });
    });
  }

  reset(quizId) {
    const quiz = document.querySelector(`.quiz[data-quiz="${quizId}"]`);
    if (!quiz) return;
    const state = this.quizzes.get(quizId);
    if (state) { state.answered = false; state.correct = false; }
    quiz.querySelectorAll('.quiz-option').forEach(o => {
      o.classList.remove('disabled', 'correct', 'wrong');
    });
    const fb = quiz.querySelector('.quiz-feedback');
    if (fb) { fb.innerHTML = ''; fb.classList.remove('show'); }
  }

  resetAll() {
    this.quizzes.forEach((_, id) => this.reset(id));
  }

  getScore() {
    let total = 0, correct = 0;
    this.quizzes.forEach(s => {
      if (s.answered) { total++; if (s.correct) correct++; }
    });
    return { total, correct, pct: total ? Math.round(correct / total * 100) : 0 };
  }
}

// Singleton
const quizManager = new QuizManager();

/* ── Quiz Styles (injected) ── */
(function injectQuizStyles() {
  const style = document.createElement('style');
  style.textContent = `
    .quiz {
      background: var(--bg-card);
      border: 1px solid var(--border);
      border-radius: 12px;
      padding: 20px;
      margin: 8px 0;
    }
    .quiz-question {
      font-size: 1.05rem;
      font-weight: 600;
      color: var(--text-primary);
      margin-bottom: 14px;
      line-height: 1.5;
    }
    .quiz-options {
      display: flex;
      flex-direction: column;
      gap: 8px;
    }
    .quiz-option {
      display: block;
      width: 100%;
      padding: 12px 16px;
      border: 1px solid var(--border);
      border-radius: 10px;
      background: var(--bg-tertiary);
      color: var(--text-secondary);
      font-family: var(--font-main);
      font-size: .95rem;
      text-align: left;
      cursor: pointer;
      transition: all 200ms ease;
    }
    .quiz-option:hover:not(.disabled) {
      border-color: var(--accent);
      background: var(--surface);
      color: var(--text-primary);
    }
    .quiz-option.disabled {
      cursor: default;
      opacity: .7;
    }
    .quiz-option.correct {
      border-color: var(--green) !important;
      background: var(--green-bg) !important;
      color: var(--green) !important;
      opacity: 1 !important;
    }
    .quiz-option.wrong {
      border-color: var(--red) !important;
      background: var(--red-bg) !important;
      color: var(--red) !important;
      opacity: 1 !important;
    }
    .quiz-option.wrong-fade {
      transition: all 300ms ease-out;
      opacity: 0.5 !important;
    }
    .quiz-feedback {
      overflow: hidden;
      max-height: 0;
      transition: max-height 300ms ease;
    }
    .quiz-feedback.show {
      max-height: 200px;
      margin-top: 12px;
    }
    .quiz-result {
      padding: 12px 16px;
      border-radius: 10px;
      font-size: .95rem;
      display: flex;
      flex-wrap: wrap;
      align-items: baseline;
      gap: 8px;
    }
    .quiz-result.correct {
      background: var(--green-bg);
      color: var(--green);
    }
    .quiz-result.wrong {
      background: var(--red-bg);
      color: var(--red);
    }
    .quiz-icon {
      font-size: 1.2rem;
      font-weight: 700;
      flex-shrink: 0;
    }
    .quiz-explain {
      flex-basis: 100%;   /* explanation on its own line under the result */
      margin-top: 6px;
      font-size: var(--fs-caption, .917rem);
      color: var(--text-secondary);
    }

    /* Summary score card */
    .quiz-summary {
      text-align: center;
      padding: 20px;
      background: var(--bg-card);
      border: 1px solid var(--border);
      border-radius: 12px;
    }
    .quiz-score {
      font-size: 2.5rem;
      font-weight: 700;
      font-family: var(--font-mono);
      color: var(--accent-light);
    }
    .quiz-score-label {
      font-size: var(--fs-caption, .917rem);
      color: var(--text-muted);
      margin-top: 4px;
    }
  `;
  document.head.appendChild(style);
})();
;
/* --- presenter-view.js --- */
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
;
/* --- remarp-start.js --- */
/**
 * Last chunk of remarp.js: construct the one framework instance while <head> runs,
 * so inline slide scripts see window.deck, then run init() once the DOM is parsed.
 */
(function () {
  'use strict';
  const instance = new SlideFramework();
  window.deck = instance;
  window.Remarp.deck = instance;
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', () => instance.init());
  } else {
    instance.init();
  }
})();
