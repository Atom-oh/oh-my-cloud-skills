#!/usr/bin/env python3
"""
measure_deck.py — Tier 2 measured gate for reactive-presentation HTML decks.

Playwright-rendered geometry checks that no static linter can do. This is the
half of the old remarp `validate` promise that never actually existed: the
compiler's CANVAS_OVERLAP only saw DSL-declared coordinates on canvas slides;
this measures every slide's real layout.

Checks per slide (per viewport, per theme, per canvas step):
  OVERFLOW      descendant rect escapes the .slide box / clipped container scrolls
  OVERLAP       painted sibling boxes intersect
  CLIPPED_TEXT  overflow:hidden element whose content exceeds its box
  LOW_CONTRAST  computed text/background contrast < 4.5 (WARN)
  RATIO_DRIFT   content scale does not follow the deck box across aspect ratios
  BROKEN_IMAGE  img.naturalWidth === 0
  CONSOLE       page errors / failed requests
  UNDERFILL     content fills < 55% of .slide-body height (WARN; cover/title/section/closing exempt)
  MIN_FONT      effective text size (font-size x CSS zoom) < 22px WARN, < 18px FAIL
  FIT_OVERFLOW  slide carries data-fit-overflow — content does not fit even at the minimum fit scale
  SENTENCE_RUNON multiple sentences in one text block wrap across 3 or more lines (WARN)
  STEP_MARKS    a slide's notes carry a different number of "↓" than the Down presses the slide
                really takes (WARN; counted once per deck on a fresh page, by pressing;
                a slide that cannot be opened for counting, or that only hidden slides
                follow, is skipped silently; a press that throws is a WARN
                "counting stopped at slide N: <error>" and counting goes on)
  DECK_OFFSCREEN the scaled .slide-deck box is not fully inside the viewport (checked with the
                sidebar as the deck loads it, and hidden) — part of every slide is cut off

UNDERFILL / MIN_FONT / FIT_OVERFLOW / SENTENCE_RUNON are measured once per slide (canvas step 0)
after `ReactiveFit.fitSlide(slide, {force:true})` and de-duplicated across
viewports/themes — the fit engine works on the fixed canvas, so repeats are noise.

On a v1 deck (data-rp-format="1") each slide is entered through the framework (deck.goTo),
so its Remarp.onSlide `enter` runs, and each Down press its `steps.down` consumes while the
slide stays current is measured as a further step, up to --max-steps. Old-format decks keep
the CSS-class activation and `slide.__canvasStep` stepping.

Usage:
    python3 measure_deck.py <deck-dir-or-html> [--json] [--screenshots DIR]
        [--viewports 1920x1080,1280x720,3840x2160] [--themes light,dark]
        [--max-steps 30] [--slides 3,7]

Exit 0 = no FAIL findings, 1 = FAIL findings, 2 = usage error.
Requires: pip install 'playwright>=1.40' && playwright install chromium
"""
import argparse
import json
import sys
import urllib.parse
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rp_html  # noqa: E402
import rp_serve  # noqa: E402

# --- page-side helpers -------------------------------------------------------

# Freeze motion so rects are stable; reveal all fragments (hidden fragments
# have opacity 0 but still occupy layout in some patterns — measuring the
# fully-revealed state is the presentation-final state).
_PREPARE_JS = """
() => {
  const style = document.createElement('style');
  style.textContent = `
    *, *::before, *::after { transition: none !important; animation: none !important; }
    .progress-bar, .slide-counter, .nav-hint, .slide-sidebar { display: none !important; }
    .rp-overlay-ui { display:none !important } .rp-detail { text-decoration:none !important } .rp-detail::after { visibility:hidden !important }
  `;
  document.head.appendChild(style);
  document.body.classList.remove('sidebar-visible');
  document.querySelectorAll('.fragment').forEach(el => el.classList.add('visible'));
  return document.querySelectorAll('.slide-deck .slide').length;
}
"""

_SHOW_SLIDE_JS = """
(idx) => {
  const slides = document.querySelectorAll('.slide-deck .slide');
  slides.forEach((el, i) => {
    el.classList.remove('entering', 'leaving');
    if (i === idx) {
      el.classList.add('active');
      el.style.display = 'flex';
      el.style.opacity = '1';
      el.style.visibility = 'visible';
    } else {
      el.classList.remove('active');
      el.style.display = 'none';
    }
  });
  const h = slides[idx] ? slides[idx].querySelector('h1, h2, h3') : null;
  return h ? h.textContent.trim().slice(0, 60) : '';
}
"""

# Re-run the fit engine on the slide we just forced visible. _SHOW_SLIDE_JS
# bypasses SlideFramework.showSlide(), so the cached data-fit-scale may be
# stale (or absent); force recomputation so density rules see the final zoom.
_FIT_JS = """
(idx) => {
  const s = document.querySelectorAll('.slide-deck .slide')[idx];
  if (!s || !window.ReactiveFit) return null;
  return window.ReactiveFit.fitSlide(s, { force: true });
}
"""

# Density pass over the active slide (once per slide, canvas step 0).
# Returns a list of finding dicts like _MEASURE_JS.
_DENSITY_JS = r"""
() => {
  const slide = document.querySelector('.slide-deck .slide.active');
  if (!slide) return [];
  const findings = [];

  const sel = (el) => {
    let s = el.tagName.toLowerCase();
    if (el.id) return s + '#' + el.id;
    if (el.classList.length) s += '.' + [...el.classList].slice(0, 2).join('.');
    return s;
  };
  const shown = (el) => {
    const cs = getComputedStyle(el);
    if (cs.display === 'none' || cs.visibility === 'hidden') return false;
    const r = el.getBoundingClientRect();
    return r.width > 1 && r.height > 1;
  };
  const inTemplate = (el) => el.tagName === 'TEMPLATE' || !!el.closest('template');

  // --- FIT_OVERFLOW: the fit engine hit MIN scale and content still spills ---
  if (slide.hasAttribute('data-fit-overflow')) {
    findings.push({ rule: 'FIT_OVERFLOW', severity: 'FAIL', el: sel(slide),
      message: 'content does not fit even at the minimum fit scale — split the slide' });
  }

  const body = slide.querySelector('.slide-body');

  // --- UNDERFILL: content occupies too little of the body height ---
  const exempt = !slide.querySelector('.slide-header') ||
    slide.matches('.title-slide, .cover-slide, .section-slide, .closing-slide') || !body;
  if (!exempt) {
    const bodyRect = body.getBoundingClientRect();
    let top = Infinity, bottom = -Infinity;
    for (const el of body.querySelectorAll('*')) {
      if (inTemplate(el) || !shown(el)) continue;
      const r = el.getBoundingClientRect();
      if (r.top < top) top = r.top;
      if (r.bottom > bottom) bottom = r.bottom;
    }
    if (bodyRect.height > 0) {
      // A body with no shown content is 0% full, not exempt.
      const ratio = bottom > top ? (bottom - top) / bodyRect.height : 0;
      if (ratio < 0.55) {
        findings.push({ rule: 'UNDERFILL', severity: 'WARN', el: sel(body),
          message: 'content fills ' + Math.round(ratio * 100) +
            '% of the slide-body height (< 55%) — enlarge, add content, or merge slides' });
      }
    }
  }

  // --- MIN_FONT: effective text size = computed font-size x CSS zoom ---
  const fallbackZoom = parseFloat(slide.dataset.fitScale || '1') || 1;
  let count = 0, smallest = null, smallestPx = Infinity;
  for (const el of slide.querySelectorAll('*')) {
    if (inTemplate(el) || el.closest('svg')) continue;
    let hasText = false;
    for (const n of el.childNodes) {
      if (n.nodeType === 3 && n.textContent.trim()) { hasText = true; break; }
    }
    if (!hasText || !shown(el)) continue;
    const zoom = typeof el.currentCSSZoom === 'number' ? el.currentCSSZoom : fallbackZoom;
    const px = parseFloat(getComputedStyle(el).fontSize) * zoom;
    if (!(px < 22)) continue;
    count++;
    if (px < smallestPx) { smallestPx = px; smallest = el; }
  }
  if (smallest) {
    findings.push({ rule: 'MIN_FONT', severity: smallestPx < 18 ? 'FAIL' : 'WARN',
      el: sel(smallest),
      message: count + ' text element(s) below 22px (11pt); smallest ' +
        smallestPx.toFixed(1) + 'px (' + (smallestPx / 2).toFixed(1) + 'pt)' });
  }

  // --- SENTENCE_RUNON: multiple sentences in one leaf block span 3+ lines ---
  const blockDisplays = new Set([
    'block', 'flex', 'grid', 'flow-root', 'list-item', 'table', 'table-row',
    'table-cell'
  ]);
  const candidates = slide.querySelectorAll(
    'p, li, td, .card-desc, .on-surface-muted, .callout > div');
  for (const el of candidates) {
    if (inTemplate(el) || !shown(el)) continue;
    const hasBlockChild = [...el.querySelectorAll('*')].some(
      child => blockDisplays.has(getComputedStyle(child).display));
    if (hasBlockChild) continue;

    const text = el.textContent;
    const boundaries = [...text.matchAll(/[.?!]\s+(?=\S)/g)];
    if (boundaries.length < 1) continue;

    const rects = [];
    const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
    let node;
    while ((node = walker.nextNode())) {
      if (!node.textContent.trim()) continue;
      const parent = node.parentElement;
      if (!parent || inTemplate(parent) || !shown(parent)) continue;
      const range = document.createRange();
      range.selectNodeContents(node);
      for (const rect of range.getClientRects()) {
        if (rect.width > 0 && rect.height > 0) rects.push(rect);
      }
    }
    if (!rects.length) continue;

    const heights = rects.map(rect => rect.height).sort((a, b) => a - b);
    const lineHeight = heights[Math.floor(heights.length / 2)];
    const lineTolerance = Math.max(1, lineHeight / 2);
    const lineTops = [];
    for (const rect of rects.sort((a, b) => a.top - b.top)) {
      const roundedTop = Math.round(rect.top * 2) / 2;
      if (!lineTops.some(top => Math.abs(top - roundedTop) <= lineTolerance)) {
        lineTops.push(roundedTop);
      }
    }
    if (lineTops.length < 3) continue;

    findings.push({ rule: 'SENTENCE_RUNON', severity: 'WARN', el: sel(el),
      message: 'multiple sentences in one text block wrap across 3 or more lines; split into separate lines or move the reason to :::detail' });
  }

  return findings;
}
"""

# One measurement pass over the active slide. Returns a list of finding dicts.
_MEASURE_JS = r"""
() => {
  const slide = document.querySelector('.slide-deck .slide.active');
  if (!slide) return [];
  const findings = [];
  const sRect = slide.getBoundingClientRect();
  const TOL = 2; // px tolerance for AA rounding

  const sel = (el) => {
    let s = el.tagName.toLowerCase();
    if (el.id) return s + '#' + el.id;
    if (el.classList.length) s += '.' + [...el.classList].slice(0, 2).join('.');
    return s;
  };
  const visible = (el) => {
    const cs = getComputedStyle(el);
    if (cs.display === 'none' || cs.visibility === 'hidden' || parseFloat(cs.opacity) === 0) return false;
    const r = el.getBoundingClientRect();
    return r.width > 1 && r.height > 1;
  };

  const els = [...slide.querySelectorAll('*')].filter(el =>
    !(el.tagName === 'TEMPLATE' || el.closest('template')) && visible(el));

  // --- OVERFLOW: descendant escapes the slide box ---
  for (const el of els) {
    const r = el.getBoundingClientRect();
    // position:fixed chrome (framework footer etc.) is deck-level, skip
    if (getComputedStyle(el).position === 'fixed') continue;
    const out = Math.max(sRect.left - r.left, r.right - sRect.right,
                         sRect.top - r.top, r.bottom - sRect.bottom);
    if (out > TOL + 4) {
      findings.push({ rule: 'OVERFLOW', severity: 'FAIL', el: sel(el),
        message: `escapes slide box by ${Math.round(out)}px` });
    }
  }

  // --- OVERFLOW (scroll form): clipped container with more content than box ---
  // --- CLIPPED_TEXT: same, but horizontally on text elements ---
  for (const el of els) {
    const cs = getComputedStyle(el);
    const clipsY = ['hidden', 'clip'].includes(cs.overflowY);
    const clipsX = ['hidden', 'clip'].includes(cs.overflowX);
    const scrollable = ['auto', 'scroll'].includes(cs.overflowY);
    if (clipsY && el.scrollHeight > el.clientHeight + TOL + 6) {
      findings.push({ rule: 'CLIPPED_TEXT', severity: 'FAIL', el: sel(el),
        message: `vertically clipped: content ${el.scrollHeight}px in ${el.clientHeight}px box` });
    }
    if (clipsX && el.scrollWidth > el.clientWidth + TOL + 6) {
      findings.push({ rule: 'CLIPPED_TEXT', severity: 'FAIL', el: sel(el),
        message: `horizontally clipped: content ${el.scrollWidth}px in ${el.clientWidth}px box` });
    }
    // scrollable code blocks are a sanctioned pattern — but a slide body that
    // scrolls means the slide doesn't fit: WARN
    if (scrollable && el.classList.contains('slide-body') &&
        el.scrollHeight > el.clientHeight + TOL) {
      findings.push({ rule: 'OVERFLOW', severity: 'WARN', el: sel(el),
        message: 'slide-body scrolls — content exceeds the slide' });
    }
  }

  // --- OVERLAP: painted siblings intersect ---
  const painted = (el) => {
    const cs = getComputedStyle(el);
    const bg = cs.backgroundColor;
    const hasBg = bg && bg !== 'rgba(0, 0, 0, 0)' && bg !== 'transparent';
    const hasBorder = ['Top','Right','Bottom','Left'].some(
      side => parseFloat(cs['border' + side + 'Width']) > 0 &&
              cs['border' + side + 'Style'] !== 'none');
    return hasBg || hasBorder || cs.boxShadow !== 'none';
  };
  const byParent = new Map();
  for (const el of els) {
    if (!painted(el)) continue;
    const p = el.parentElement;
    if (!byParent.has(p)) byParent.set(p, []);
    byParent.get(p).push(el);
  }
  for (const group of byParent.values()) {
    for (let i = 0; i < group.length; i++) {
      for (let j = i + 1; j < group.length; j++) {
        const a = group[i].getBoundingClientRect();
        const b = group[j].getBoundingClientRect();
        const ix = Math.min(a.right, b.right) - Math.max(a.left, b.left);
        const iy = Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top);
        // require a real 2-D bite, not an edge kiss or an intentional badge
        if (ix > 8 && iy > 8 && !(group[i].contains(group[j]) || group[j].contains(group[i]))) {
          const area = ix * iy;
          const aArea = a.width * a.height, bArea = b.width * b.height;
          if (area > 0.15 * Math.min(aArea, bArea)) {
            findings.push({ rule: 'OVERLAP', severity: 'FAIL',
              el: sel(group[i]) + ' × ' + sel(group[j]),
              message: `painted siblings overlap ${Math.round(ix)}×${Math.round(iy)}px` });
          }
        }
      }
    }
  }

  // --- LOW_CONTRAST ---
  const parseColor = (rgb) => {
    const m = rgb.match(/rgba?\(([\d.]+),\s*([\d.]+),\s*([\d.]+)(?:,\s*([\d.]+))?\)/);
    if (!m) return null;
    return { r: +m[1], g: +m[2], b: +m[3], a: m[4] === undefined ? 1 : +m[4] };
  };
  const lumOf = (c) => {
    const f = (v) => { v /= 255;
      return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); };
    return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b);
  };
  const lum = (rgb) => {
    const c = parseColor(rgb);
    return c && c.a > 0 ? lumOf(c) : null;
  };
  // Effective background: composite semi-transparent layers over ancestors
  // (a 10% tint over a dark surface is dark, not the tint's own hue).
  const effBg = (el) => {
    const layers = [];
    for (let n = el; n; n = n.parentElement) {
      const c = parseColor(getComputedStyle(n).backgroundColor);
      if (c && c.a > 0) {
        layers.push(c);
        if (c.a >= 1) break;
      }
    }
    let base = { r: 255, g: 255, b: 255 }; // page default light
    for (const c of layers.reverse()) {
      base = { r: c.r * c.a + base.r * (1 - c.a),
               g: c.g * c.a + base.g * (1 - c.a),
               b: c.b * c.a + base.b * (1 - c.a) };
    }
    return lumOf(base);
  };
  const seenContrast = new Set();
  for (const el of els) {
    if (!el.childNodes.length) continue;
    const hasText = [...el.childNodes].some(
      n => n.nodeType === 3 && n.textContent.trim().length > 3);
    if (!hasText) continue;
    const cs = getComputedStyle(el);
    const fg = lum(cs.color);
    if (fg === null) continue;
    const bg = effBg(el);
    const ratio = (Math.max(fg, bg) + 0.05) / (Math.min(fg, bg) + 0.05);
    const px = parseFloat(cs.fontSize);
    // WCAG large text: >= 24px, or bold >= 18.66px (14pt)
    const bold = parseInt(cs.fontWeight, 10) >= 600;
    const large = px >= 24 || (bold && px >= 18.66);
    const threshold = large ? 3.0 : 4.5;
    if (ratio < threshold) {
      const key = sel(el) + '|' + Math.round(ratio * 10);
      if (!seenContrast.has(key)) {
        seenContrast.add(key);
        findings.push({ rule: 'LOW_CONTRAST', severity: 'WARN', el: sel(el),
          message: `contrast ${ratio.toFixed(1)} < ${threshold}` });
      }
    }
  }

  // --- BROKEN_IMAGE ---
  for (const img of slide.querySelectorAll('img')) {
    if (img.complete && img.naturalWidth === 0) {
      findings.push({ rule: 'BROKEN_IMAGE', severity: 'FAIL', el: sel(img),
        message: (img.getAttribute('src') || '') + ' failed to load' });
    }
  }

  return findings;
}
"""

# Reference metrics for RATIO_DRIFT: deck box + the rendered size of the first
# heading. If the deck scales as one canvas, headingHeight / deckHeight is
# invariant across viewports; the vh-font bug makes it drift.
_RATIO_PROBE_JS = """
() => {
  const deck = document.querySelector('.slide-deck');
  const h = document.querySelector('.slide-deck .slide.active h1, .slide-deck .slide.active h2');
  if (!deck) return null;
  const d = deck.getBoundingClientRect();
  const r = { deckW: d.width, deckH: d.height, headingH: null };
  if (h) r.headingH = h.getBoundingClientRect().height;
  return r;
}
"""

# Viewport containment of the scaled deck. Every other rule measures relative to the
# slide, so a deck pushed partly off-screen (e.g. auto margins defeating body's
# centering on a viewport shorter than 1080px) passes them all. `hide` first hides the
# sidebar through the framework (so --deck-scale is recomputed), else just reports.
_DECK_VIEW_JS = """
(hide) => {
  const d = document.querySelector('.slide-deck');
  if (!d) return null;
  if (hide) {
    try {
      if (typeof deck !== 'undefined' && deck && typeof deck.hideSidebar === 'function') deck.hideSidebar();
    } catch (e) { /* best effort */ }
    document.body.classList.remove('sidebar-visible');
  }
  const r = d.getBoundingClientRect();
  return { left: r.left, top: r.top, right: r.right, bottom: r.bottom,
           vw: window.innerWidth, vh: window.innerHeight,
           sidebar: document.body.classList.contains('sidebar-visible') };
}
"""


def _deck_view_findings(box, block, vp):
    """DECK_OFFSCREEN finding (or none) for one _DECK_VIEW_JS result."""
    if not box:
        return []
    out = max(-box['left'], -box['top'], box['right'] - box['vw'], box['bottom'] - box['vh'])
    if out <= 2:
        return []
    edges = [name for name, v in (('left', -box['left']), ('top', -box['top']),
                                  ('right', box['right'] - box['vw']),
                                  ('bottom', box['bottom'] - box['vh'])) if v > 2]
    state = 'sidebar on' if box['sidebar'] else 'sidebar off'
    return [dict(rule='DECK_OFFSCREEN', severity='FAIL', file=block, slide=None,
                 el='.slide-deck', viewport=vp, theme=None, step=None,
                 message=(f"deck box extends {round(out)}px past the viewport "
                          f"({'/'.join(edges)}, {state}) — part of every slide is cut off"))]


# v1 decks (data-rp-format="1"): enter slide `idx` through the framework so Remarp.onSlide
# `enter` runs, then reveal its fragments as _PREPARE_JS does. Counts rp:stepchange events in
# window.__rpMeasureSteps. Returns whether the slide has onSlide steps (a `steps.down`).
_V1_ENTER_JS = """
async (idx) => {
  const idle = async () => {
    for (let t = 0; t < 100 && deck.transitioning; t++) await new Promise(r => setTimeout(r, 50));
  };
  if (!window.__rpMeasureHooked) {
    window.__rpMeasureHooked = true;
    window.__rpMeasureSteps = 0;
    document.addEventListener('rp:stepchange', () => { window.__rpMeasureSteps++; });
  }
  await idle();
  deck.goTo(idx);
  await idle();
  const slide = deck.slides[idx];
  if (slide) slide.querySelectorAll('.fragment').forEach(el => el.classList.add('visible'));
  const steps = slide && typeof deck.slideSteps === 'function' ? deck.slideSteps(slide) : null;
  return deck.currentSlide === idx && !!(steps && typeof steps.down === 'function');
}
"""

_V1_STEP_STATE_JS = "() => [deck.currentSlide, window.__rpMeasureSteps || 0, !!deck.transitioning]"


def _v1_step_down(page, index):
    """Press Down on v1 slide `index`; True when a step was consumed and the slide stayed current."""
    _cur, before, _t = page.evaluate(_V1_STEP_STATE_JS)
    page.keyboard.press('ArrowDown')
    page.wait_for_function("() => !deck.transitioning")
    page.wait_for_timeout(60)
    cur, after, _t = page.evaluate(_V1_STEP_STATE_JS)
    return cur == index and after > before


_STEP_JS = """
(dir) => {
  const slide = document.querySelector('.slide-deck .slide.active');
  if (!slide || typeof slide.__canvasStep !== 'function') return false;
  return slide.__canvasStep(dir) !== false;
}
"""


# --- STEP_MARKS: real Down presses versus the "↓" marks in the notes -----------

STEP_PRESS_CAP = 40

# Presses Down on slide `i` while it stays current (the press that leaves is not
# counted). goTo and the leaving press start a transition that ignores navigation,
# so wait for it to finish before and after. One press beyond the cap is tried, so
# only a slide that still has not left after cap+1 presses is reported as capped
# (it then counts `cap`); a slide taking exactly `cap` presses is not. A slide that
# goTo could not open (stuck transition, overview mode) is `unmeasurable`; a slide
# with only hidden slides after it is the real end of the deck (`end`). A press that
# throws is returned as `error` so the pass can report it and go on.
_COUNT_PRESSES_JS = """
async ([i, cap]) => {
  const idle = async () => {
    for (let t = 0; t < 100 && deck.transitioning; t++) await new Promise(r => setTimeout(r, 50));
  };
  if (typeof deck.nextVisibleIndex === 'function' && deck.nextVisibleIndex(i, 1) === -1) return { end: true };
  await idle();
  deck.goTo(i);
  await idle();
  if (deck.currentSlide !== i || deck.overviewMode || deck.transitioning) return { unmeasurable: true };
  let n = 0;
  try {
    while (n <= cap) {
      deck.handleNavigationAction('down');
      if (deck.currentSlide !== i) break;
      n++;
    }
  } catch (e) {
    await idle();
    return { error: String(e && e.message !== undefined ? (e.name || 'Error') + ': ' + e.message : e) };
  }
  const capped = n > cap;
  await idle();
  const note = (deck.presenterNotes || {})[i + 1];
  const text = typeof note === 'string' ? note
    : (note && typeof note === 'object' ? (note.text || note.notes || '') : '');
  return { presses: capped ? cap : n, capped, marks: (text.match(/↓/g) || []).length };
}
"""


class StepCountError(RuntimeError):
    """Counting one slide failed (a scene's down() threw, or the evaluate failed)."""


def count_slide_presses(page, index, cap=STEP_PRESS_CAP):
    """Count slide `index`: (presses that kept it current, whether the cap was hit,
    "↓" marks in its note), or None when the slide could not be opened or is the
    last visible slide. Raises StepCountError when a press throws."""
    r = page.evaluate(_COUNT_PRESSES_JS, [index, cap])
    if r.get('unmeasurable') or r.get('end'):
        return None
    if 'error' in r:
        raise StepCountError(r['error'])
    return r['presses'], r['capped'], r['marks']


def _has_deck(page):
    try:
        return page.evaluate("() => typeof deck === 'object' && deck !== null") is True
    except Exception:
        return False


def check_step_marks(page, block):
    """STEP_MARKS findings for every slide but the last (the page must be freshly loaded).

    A slide that could not be opened for counting, or that only hidden slides follow
    (the real end of the deck), produces no finding (the finding severities are
    WARN/FAIL only, so there is no INFO to report it with). A slide whose counting
    fails is a WARN ("counting stopped at slide N: <error>") and the pass goes on.
    Only a page without a global `deck` (from the start, or after navigating away)
    ends the pass silently.
    """
    findings = []
    try:
        total = page.evaluate("() => deck.totalSlides")
    except Exception:  # no `deck`: nothing to count
        return []
    if not isinstance(total, int):
        return []
    for i in range(total - 1):
        try:
            r = count_slide_presses(page, i)
        except Exception as exc:
            reason = (str(exc).strip().splitlines() or [type(exc).__name__])[0][:200]
            findings.append(dict(rule='STEP_MARKS', severity='WARN', file=block, slide=i + 1,
                                 message=f'counting stopped at slide {i + 1}: {reason}'))
            if not isinstance(exc, StepCountError) and not _has_deck(page):
                break
            continue
        if r is None:
            continue
        presses, capped, marks = r
        if marks != presses or capped:
            msg = f'notes carry {marks} "↓" but the slide takes {presses} presses'
            if capped:
                msg += f' (stopped at the {STEP_PRESS_CAP}-press cap)'
            findings.append(dict(rule='STEP_MARKS', severity='WARN', file=block,
                                 slide=i + 1, message=msg))
    return findings


def discover(target: Path):
    if target.is_file():
        return target.parent, [target.name]
    blocks = []
    for f in sorted(target.glob('*.html')):
        if f.name == 'toc.html':
            continue
        text = f.read_text(encoding='utf-8', errors='ignore')
        elements = rp_html.scan(text)
        if rp_html.is_stub(elements):
            continue  # a redirect left at an old per-block URL
        if 'new SlideFramework(' in text or rp_html.deck_format(elements) == '1':
            blocks.append(f.name)
    return target, blocks


def measure(deck_dir: Path, blocks, viewports, themes, max_steps, shots_dir,
            only_slides=None):
    from playwright.sync_api import sync_playwright
    import os

    findings = []
    ratio_probes = {}  # (block, slide, theme) -> [(vw, vh, deckW, deckH, headingH)]
    # v1 files enter slides through the framework and measure each onSlide step;
    # old-format files keep the CSS-class activation and __canvasStep below.
    v1_blocks = set()
    for block in blocks:
        try:
            text = (deck_dir / block).read_text(encoding='utf-8', errors='ignore')
        except OSError:
            continue
        if rp_html.deck_format(rp_html.scan(text)) == '1':
            v1_blocks.add(block)

    with rp_serve.DeckServer(deck_dir) as srv:
        base_url = srv.url.rstrip('/')
        with sync_playwright() as p:
            kw = {}
            if os.environ.get('CHROMIUM_PATH'):
                kw['executable_path'] = os.environ['CHROMIUM_PATH']
            browser = p.chromium.launch(**kw)
            for vw, vh in viewports:
                page = browser.new_page(viewport={'width': vw, 'height': vh})
                console_errs, failed_reqs = [], []
                page.on('pageerror', lambda e: console_errs.append(str(e)))
                page.on('console',
                        lambda m: console_errs.append(m.text) if m.type == 'error' else None)
                page.on('requestfailed',
                        lambda r: failed_reqs.append(r.url) if not r.url.startswith('data:') else None)

                for block in blocks:
                    if (vw, vh) == viewports[0]:
                        # Pressing mutates the page, and _PREPARE_JS reveals every
                        # fragment: count on its own fresh load, once per block.
                        # Snapshot BEFORE the load: the theme pass below reloads the
                        # page and records its load-time errors itself.
                        keep = (len(console_errs), len(failed_reqs))
                        page.goto(f"{base_url}/{urllib.parse.quote(block)}",
                                  wait_until='networkidle')
                        page.evaluate("() => document.fonts.ready.then(() => true)")
                        page.wait_for_timeout(400)
                        findings.extend(f for f in check_step_marks(page, block)
                                        if not only_slides or f['slide'] in only_slides)
                        # The counting load is not part of the measured page.
                        del console_errs[keep[0]:], failed_reqs[keep[1]:]
                    for theme in themes:
                        page.goto(f"{base_url}/{urllib.parse.quote(block)}",
                                  wait_until='networkidle')
                        page.evaluate("() => document.fonts.ready.then(() => true)")
                        page.wait_for_timeout(400)
                        if theme == 'dark':
                            page.evaluate(
                                "() => document.querySelector('.slide-deck')"
                                ".classList.add('theme-dark')")
                        if theme == themes[0]:
                            findings.extend(_deck_view_findings(
                                page.evaluate(_DECK_VIEW_JS, False), block, f"{vw}x{vh}"))
                        n = page.evaluate(_PREPARE_JS)
                        # Every theme reloads the page, so the sidebar must be hidden
                        # (and --deck-scale recomputed) each time; report it once.
                        hidden_view = page.evaluate(_DECK_VIEW_JS, True)
                        if theme == themes[0]:
                            findings.extend(_deck_view_findings(
                                hidden_view, block, f"{vw}x{vh}"))
                        page.wait_for_timeout(200)

                        for i in range(n):
                            if only_slides and (i + 1) not in only_slides:
                                continue
                            v1_steps = False
                            if block in v1_blocks:
                                v1_steps = page.evaluate(_V1_ENTER_JS, i)
                            title = page.evaluate(_SHOW_SLIDE_JS, i)
                            page.evaluate(_FIT_JS, i)
                            page.wait_for_timeout(60)

                            probe = page.evaluate(_RATIO_PROBE_JS)
                            if probe:
                                key = (block, i + 1, theme)
                                ratio_probes.setdefault(key, []).append(
                                    (vw, vh, probe['deckW'], probe['deckH'],
                                     probe['headingH']))

                            # step through canvas states, measuring each
                            step = 0
                            while True:
                                for f in page.evaluate(_MEASURE_JS):
                                    f.update(file=block, slide=i + 1, title=title,
                                             viewport=f"{vw}x{vh}", theme=theme,
                                             step=step or None)
                                    findings.append(f)
                                if step == 0:
                                    for f in page.evaluate(_DENSITY_JS):
                                        f.update(file=block, slide=i + 1, title=title,
                                                 viewport=f"{vw}x{vh}", theme=theme,
                                                 step=None)
                                        findings.append(f)
                                if shots_dir and step == 0:
                                    out = (shots_dir /
                                           f"{Path(block).stem}-s{i+1:02d}-{vw}x{vh}-{theme}.png")
                                    page.locator('.slide-deck').screenshot(path=str(out))
                                step += 1
                                if step > max_steps:
                                    break
                                if v1_steps:
                                    if not _v1_step_down(page, i):
                                        break
                                elif not page.evaluate(_STEP_JS, 'next'):
                                    break

                for e in console_errs[:10]:
                    findings.append(dict(rule='CONSOLE', severity='WARN', file=block,
                                         slide=None, el=None, viewport=f"{vw}x{vh}",
                                         theme=None, step=None, message=e[:200]))
                for u in sorted(set(failed_reqs))[:10]:
                    # Local asset failures break the deck; external ones
                    # (analytics, CDNs) are network noise in headless — WARN.
                    local = u.startswith(base_url) or u.startswith('file:')
                    findings.append(dict(rule='FAILED_REQUEST',
                                         severity='FAIL' if local else 'WARN',
                                         file=block, slide=None, el=None,
                                         viewport=f"{vw}x{vh}", theme=None, step=None,
                                         message=u[:200]))
                page.close()
            browser.close()

    # --- density rules: one finding per (file, slide, rule, severity) ---
    # Geometry is identical across viewports/themes on the fixed canvas, so
    # Repeated density findings are noise. Keep the first.
    _DENSITY_RULES = {'UNDERFILL', 'MIN_FONT', 'FIT_OVERFLOW', 'SENTENCE_RUNON'}
    seen = set()
    deduped = []
    for f in findings:
        if f['rule'] in _DENSITY_RULES:
            key = (f['file'], f['slide'], f['rule'], f['severity'])
            if key in seen:
                continue
            seen.add(key)
        deduped.append(f)
    findings = deduped

    # --- RATIO_DRIFT: content scale must follow the deck box ---
    for (block, slide, theme), rows in ratio_probes.items():
        rows = [r for r in rows if r[4]]  # need a heading
        if len(rows) < 2:
            continue
        fracs = [(hh / dh, f"{vw}x{vh}") for vw, vh, dw, dh, hh in rows]
        base, base_vp = fracs[0]
        for frac, vp in fracs[1:]:
            drift = abs(frac - base) / base if base else 0
            if drift > 0.12:
                findings.append(dict(
                    rule='RATIO_DRIFT', severity='FAIL', file=block, slide=slide,
                    el='h1/h2', viewport=f"{base_vp} vs {vp}", theme=theme, step=None,
                    message=(f"heading/deck height ratio drifts {drift*100:.0f}% "
                             f"between viewports — type does not scale with the deck "
                             f"(vh-font vs letterboxed box)")))
                break
    return findings


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[1])
    ap.add_argument('target')
    ap.add_argument('--json', action='store_true')
    ap.add_argument('--screenshots', metavar='DIR')
    ap.add_argument('--viewports', default='1920x1080,1280x720,960x1080',
                    help='comma list of WxH; include a width-constrained one '
                         'for ratio checks (default adds 960x1080)')
    ap.add_argument('--themes', default='light,dark')
    ap.add_argument('--max-steps', type=int, default=30)
    ap.add_argument('--slides', help='comma list of 1-based slide numbers to limit to')
    args = ap.parse_args()

    target = Path(args.target)
    if not target.exists():
        print(f"error: {target} not found", file=sys.stderr)
        return 2
    deck_dir, blocks = discover(target)
    if not blocks:
        print(f"error: no SlideFramework decks found in {target}", file=sys.stderr)
        return 2

    viewports = []
    for spec in args.viewports.split(','):
        w, _, h = spec.strip().partition('x')
        viewports.append((int(w), int(h)))
    themes = [t.strip() for t in args.themes.split(',') if t.strip()]
    only_slides = ({int(s) for s in args.slides.split(',')} if args.slides else None)
    shots = None
    if args.screenshots:
        shots = Path(args.screenshots)
        shots.mkdir(parents=True, exist_ok=True)

    findings = measure(deck_dir, blocks, viewports, themes, args.max_steps, shots,
                       only_slides)

    fails = [f for f in findings if f['severity'] == 'FAIL']
    warns = [f for f in findings if f['severity'] == 'WARN']

    if args.json:
        print(json.dumps(findings, ensure_ascii=False, indent=1))
    else:
        for f in findings:
            loc = f"{f['file']}#{f['slide']}" if f.get('slide') else f['file']
            extra = ' '.join(x for x in (f.get('viewport'), f.get('theme'),
                                         f'step{f["step"]}' if f.get('step') else None) if x)
            print(f"{f['severity']:4}  {f['rule']:15} {loc:30} [{extra}] "
                  f"{f.get('el') or ''} — {f['message']}")
        print(f"\n{len(fails)} FAIL, {len(warns)} WARN "
              f"({len(blocks)} file(s), {len(viewports)} viewport(s), "
              f"{len(themes)} theme(s))")
    return 1 if fails else 0


if __name__ == '__main__':
    sys.exit(main())
