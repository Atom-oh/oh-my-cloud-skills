#!/usr/bin/env python3
"""
check_deck.py — Tier 1 static gate for hand-authored reactive-presentation HTML decks.

Remarp source validation cannot inspect rendered HTML or explicitly hand-authored
legacy decks. This complementary output check catches: a missing framework script (deck loads
as a wall of text), a <canvas> nobody wires up (blank slide), a quiz with no correct
answer, presenter notes that don't exist, raw hex colors that bypass the theme, and a
forked common/ copy that drifts from the skill assets. This script is the static half
of the pair — measure_deck.py (Tier 2, same directory) does the Playwright-rendered
geometry checks that need a browser.

Contract/wiring/asset breakage is FAIL; design-system drift is WARN and never blocks.

A file whose <html> carries data-rp-format="1" is a v1 deck and is checked by
check_deck_v1.py instead (V1_RULE_IDS plus the content rules on its slides). A file
carrying <meta name="rp:stub"> is a redirect left at an old URL and is skipped.

Usage:
    python3 check_deck.py <deck-dir-or-html> [--json] [--skill-assets DIR] [--fw-root DIR]

Exit 0 = no FAIL findings, 1 = FAIL findings, 2 = usage error.
Stdlib only — no browser, no network, no third-party deps.
"""
import argparse
import hashlib
import html as html_mod
import json
import re
import sys
from html.parser import HTMLParser
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check_deck_v1  # noqa: E402
import rp_html  # noqa: E402
import rp_serve  # noqa: E402

FRAMEWORK_SCRIPTS = ('animation-utils.js', 'slide-framework.js',
                     'quiz-component.js', 'presenter-view.js')

# Referenced by future tests — keep exactly.
RULE_IDS = ('NO_THEME_CSS', 'MISSING_SCRIPT', 'FRAMEWORK_COUNT', 'MISSING_NOTES',
            'SHORT_NOTES', 'PRESENTER_KEYS', 'QUIZ_NO_ANSWER', 'CANVAS_WIRING',
            'FRAGMENT_GAPS', 'RAW_HEX', 'RAW_RGBA', 'INLINE_STYLE', 'OFF_SCALE',
            'PX_FONT', 'TITLE_LENGTH', 'BROKEN_REF', 'THEME_DUP', 'STALE_COMMON',
            'MISSING_OVERLAY', 'NOTE_OPERATING_INSTRUCTION', 'NOTE_MARK_IN_META')
# Format-v1 decks: these plus check_deck_v1.REUSED_RULE_IDS.
V1_RULE_IDS = check_deck_v1.V1_RULE_IDS

# Speaker notes narrate; the step cue (↓) tells the presenter when to advance, so a
# note must not tell the presenter to operate the deck. See references/step-guidance.md.
# Add a phrase only with a false-positive test in tests/structure/check_deck_notes_test.py.
OPERATING_PHRASES = tuple(re.compile(p, re.I) for p in (
    r'아래\s*화살표', r'화살표를\s*눌', r'눌러\s*볼게요', r'버튼을\s*누르',
    r'장면을\s*누를\s*때마다',
    # Key-press instructions: "↓ 키를 눌러가며", "↑↓ 키로", "방향 키를 눌러". Only
    # navigation keys: "Enter 키를 눌러 배포합니다" narrates a demo and stays clean.
    r'[↑↓←→]\s*키\s*(?:를|로)',
    r'(?:방향|화살표|스페이스|space|page\s*down)\s*키를\s*눌',
    r'press\s+the\s+down\s+arrow', r'click\s+the\s+next\s+button',
    r'press\s+down\b'))
META_TAG_RE = re.compile(r'\[(?:요약|출처|약어)\]')
# A tag line opens a meta layer; the bullet lines right under it (-, * or • after
# optional whitespace) belong to it until a blank or non-bullet line. Same rule as
# PresenterView.renderRichNotes in assets/presenter-view.js.
META_BULLET_RE = re.compile(r'\s*[-*\u2022]')
BRACE_SPAN_RE = re.compile(r'\{[^{}\n]*\}')
MARK = '\u2193'


_JS_SIMPLE_ESCAPES = {'n': '\n', 't': '\t', 'r': '\r', 'b': '\b', 'f': '\f', 'v': '\v'}
_JS_UNICODE_ESCAPE_RE = re.compile(r'\{([0-9a-fA-F]{1,6})\}|([0-9a-fA-F]{4})')


def _decode_js_escapes(body):
    """Decode the escapes of a JS/JSON string body (the text between the quotes).

    remarp_to_slides.py writes notes with json.dumps (ensure_ascii), so a built deck
    carries `\\u2193` and `\\uXXXX` Korean; the note lint must see the real characters.
    Handles \\uXXXX (surrogate pairs joined), \\u{...}, \\xHH, the one-letter escapes,
    line continuations and any other escaped character as itself.
    """
    out, i, n = [], 0, len(body)
    while i < n:
        c = body[i]
        if c != '\\' or i + 1 == n:
            out.append(c)
            i += 1
            continue
        e = body[i + 1]
        i += 2
        if e == 'u':
            m = _JS_UNICODE_ESCAPE_RE.match(body, i)
            code = int(m.group(1) or m.group(2), 16) if m else None
            if code is not None and code <= 0x10FFFF:
                out.append(chr(code))
                i = m.end()
            else:
                out.append(e)
        elif e == 'x' and re.match(r'[0-9a-fA-F]{2}', body[i:i + 2]):
            out.append(chr(int(body[i:i + 2], 16)))
            i += 2
        elif e in _JS_SIMPLE_ESCAPES:
            out.append(_JS_SIMPLE_ESCAPES[e])
        elif e == '0' and not body[i:i + 1].isdigit():
            out.append('\0')
        elif e in '\r\n\u2028\u2029':  # line continuation
            if e == '\r' and body[i:i + 1] == '\n':
                i += 1
        else:
            out.append(e)
    text = ''.join(out)
    # \uD83D\uDE00 decoded one unit at a time: join surrogate pairs into one character.
    return text.encode('utf-16-le', 'surrogatepass').decode('utf-16-le', 'surrogatepass')


def _decode_js_string(literal):
    """Decode one quoted JS string literal ("...", '...' or `...`); unquoted text is
    decoded as a bare body."""
    if len(literal) >= 2 and literal[0] in '\'"`' and literal[-1] == literal[0]:
        literal = literal[1:-1]
    return _decode_js_escapes(literal)


def lint_note_text(text):
    """Lint one slide's RAW note text (line structure kept); return (rule, message) pairs.

    NOTE_OPERATING_INSTRUCTION: the script tells the presenter how to operate the deck.
    NOTE_MARK_IN_META: a ↓ cue in a [요약]/[출처]/[약어] meta layer (the tag line plus
    the bullet lines under it) or inside a {...} marker span; a ↓ after a sentence in
    script text, including right after a closing }, is the intended use and is not
    flagged. One pair per rule.
    """
    out = []
    hits = [m.group(0) for pat in OPERATING_PHRASES for m in [pat.search(text)] if m]
    if hits:
        out.append(('NOTE_OPERATING_INSTRUCTION',
                    'note tells the presenter how to operate the deck ('
                    + ', '.join(f'"{h}"' for h in hits)
                    + '); narrate the content and let the step cue carry the advance'))
    kinds = []
    layer = None  # the tag of the open meta layer, or None in script text
    for line in text.splitlines():
        tag = META_TAG_RE.search(line)
        if tag:
            layer = tag.group(0)
        elif layer and not META_BULLET_RE.match(line):
            layer = None
        if MARK not in line:
            continue
        if layer and layer not in kinds:
            kinds.append(layer)
        in_span = any(MARK in m.group(0) for m in BRACE_SPAN_RE.finditer(line))
        if in_span and '{...}' not in kinds:
            kinds.append('{...}')
    if kinds:
        out.append(('NOTE_MARK_IN_META',
                    '\u2193 sits in a meta line (' + ', '.join(kinds)
                    + '); put the cue after a script sentence instead'))
    return out


def discover(target: Path):
    """Return (deck_dir, [deck filenames], [skipped filenames]).

    Same detection as measure_deck.py's discover(): top-level *.html only, toc.html
    excluded by name, an rp:stub file skipped, and a file with neither
    `new SlideFramework(` nor <html data-rp-format="1"> is a hub/index page rather
    than a deck. An explicitly named file is always checked so FRAMEWORK_COUNT can
    legitimately fire on it.
    """
    if target.is_file():
        return target.parent, [target.name], []
    blocks, skipped = [], []
    for f in sorted(target.glob('*.html')):
        if f.name == 'toc.html':
            skipped.append(f.name)
            continue
        text = f.read_text(encoding='utf-8', errors='ignore')
        elements = rp_html.scan(text)
        is_deck = (not rp_html.is_stub(elements)
                   and ('new SlideFramework(' in text or rp_html.deck_format(elements) == '1'))
        (blocks if is_deck else skipped).append(f.name)
    return target, blocks, skipped


def read_v1(path: Path):
    """The file's text, line endings kept, when it is a format-v1 deck; else None."""
    with open(path, encoding='utf-8', errors='replace', newline='') as f:
        text = f.read()
    return text if rp_html.deck_format(rp_html.scan(text)) == '1' else None


class SlideFinder(HTMLParser):
    """Records (start, end) char offsets of each top-level .slide div inside .slide-deck.

    Depth-tracking rather than regex: slides contain nested <div>s (slide-header,
    slide-body), so the matching </div> cannot be found by pattern alone.
    """

    def __init__(self, text):
        super().__init__(convert_charrefs=False)
        self.text = text
        # line_starts[i] = char offset where line i+1 begins; getpos() is 1-based line
        # plus a 0-based column, so abs = line_starts[lineno - 1] + col.
        self.line_starts = [0]
        for i, ch in enumerate(text):
            if ch == "\n":
                self.line_starts.append(i + 1)
        self.div_depth = 0
        self.deck_depth = None   # div_depth at which .slide-deck opened
        self.open_slide = None   # (start_offset, depth_at_open)
        self.spans = []          # [(start, end)] in document order

    def _abs(self):
        lineno, col = self.getpos()
        return self.line_starts[lineno - 1] + col

    def handle_starttag(self, tag, attrs):
        if tag != "div":
            return
        classes = (dict(attrs).get("class") or "").split()
        start = self._abs()
        self.div_depth += 1
        if "slide-deck" in classes and self.deck_depth is None:
            self.deck_depth = self.div_depth
        elif (self.deck_depth is not None
              and self.div_depth == self.deck_depth + 1
              and self.open_slide is None
              and "slide" in classes):
            self.open_slide = (start, self.div_depth)

    def handle_endtag(self, tag):
        if tag != "div":
            return
        end = self._abs() + len("</div>")
        if self.open_slide is not None and self.div_depth == self.open_slide[1]:
            self.spans.append((self.open_slide[0], end))
            self.open_slide = None
        if self.deck_depth is not None and self.div_depth == self.deck_depth:
            self.deck_depth = None
        self.div_depth = max(0, self.div_depth - 1)


def find_slides(text):
    """Slide spans via SlideFinder; documented regex fallback when it finds none."""
    finder = SlideFinder(text)
    try:
        finder.feed(text)
        finder.close()
    except Exception:
        pass
    spans = finder.spans
    if not spans and re.search(r'<div[^>]*class="[^"]*\bslide\b', text):
        starts = [m.start() for m in
                  re.finditer(r'<div[^>]*class="[^"]*\bslide\b', text)]
        spans = []
        for i, s in enumerate(starts):
            if i + 1 < len(starts):
                e = starts[i + 1]
            else:
                m = re.search(r'</div>\s*<script', text[s:])
                e = s + m.start() + len('</div>') if m else len(text)
            spans.append((s, e))
    return spans


def slide_of(pos, spans):
    """1-based slide number whose span contains char offset pos, else None."""
    for i, (s, e) in enumerate(spans):
        if s <= pos < e:
            return i + 1
    return None


def js_object_end(text, open_idx):
    """Index just past the `}` closing the JS object whose `{` is at open_idx.

    Brace-depth scan that skips string literals ('/"/`, honoring \\ escapes) and
    // line comments — note text contains braces and the reference deck has
    `// ── Block 1` comments inside the object. None if unterminated.
    """
    depth, i, n = 0, open_idx, len(text)
    while i < n:
        ch = text[i]
        if ch in ('"', "'", '`'):
            i += 1
            while i < n:
                if text[i] == '\\':
                    i += 2
                    continue
                if text[i] == ch:
                    break
                i += 1
        elif ch == '/' and i + 1 < n and text[i + 1] == '/':
            while i < n and text[i] != '\n':
                i += 1
            continue
        elif ch == '{':
            depth += 1
        elif ch == '}':
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    return None


def _collapse(s):
    return ' '.join(html_mod.unescape(s).split())


def check_file(deck_dir, name, skill_selectors, findings):
    """Run every Tier 1 rule over one deck file, appending finding dicts."""
    text = (deck_dir / name).read_text(encoding='utf-8', errors='replace')

    def add(severity, rule, message, slide=None):
        findings.append({'file': name, 'slide': slide, 'severity': severity,
                         'rule': rule, 'message': message})

    spans = find_slides(text)
    n_slides = len(spans)

    # --- CONTRACT wiring: a deck missing these loads but renders broken ---
    if not re.search(r'<link[^>]*href="[^"]*theme\.css"', text):
        add('FAIL', 'NO_THEME_CSS',
            'no <link href="...theme.css"> — the deck renders unstyled')
    for script in FRAMEWORK_SCRIPTS:
        if not re.search(r'<script[^>]*src="[^"]*' + re.escape(script) + '"', text):
            add('FAIL', 'MISSING_SCRIPT',
                f'{script} is not referenced by any <script src=...>')
    n_fw = text.count('new SlideFramework(')
    if n_fw != 1:
        add('FAIL', 'FRAMEWORK_COUNT',
            f'new SlideFramework( appears {n_fw} time(s), expected exactly 1')
    if re.search(r'class=["\'][^"\']*\brp-detail\b', text):
        missing_overlay = []
        for asset in ('deck-overlay', 'deck-detail'):
            if not re.search(
                    r'<script[^>]*src="[^"]*' + re.escape(asset) + r'\.js"', text):
                missing_overlay.append(asset + '.js')
            if not re.search(
                    r'<link[^>]*href="[^"]*' + re.escape(asset) + r'\.css"', text):
                missing_overlay.append(asset + '.css')
        if missing_overlay:
            add('WARN', 'MISSING_OVERLAY',
                f'detail terms require overlay assets: {", ".join(missing_overlay)}')

    # --- NOTES: <template class="notes"> per slide OR a presenterNotes object.
    # Both real shapes must be accepted: a top-level `const presenterNotes = {` and
    # an inline `presenterNotes: {` inside the SlideFramework options — one form
    # appears in each reference deck, so accepting only one false-positives an
    # entire known-good deck.
    tmpl_notes = {}
    for m in re.finditer(
            r'<template\b[^>]*class="[^"]*\bnotes\b[^"]*"[^>]*>(.*?)</template>',
            text, re.S):
        sl = slide_of(m.start(), spans)
        if sl is not None and sl not in tmpl_notes:
            tmpl_notes[sl] = m.group(1)
    notes_block, note_keys = None, set()
    m = re.search(r'(?:const\s+presenterNotes\s*=\s*|presenterNotes\s*:\s*)\{', text)
    if m:
        end = js_object_end(text, m.end() - 1)
        if end is not None:
            notes_block = text[m.end() - 1:end]
            # Line-anchored: every note value is one physical line (newlines in
            # notes are \n escapes), so digits in prose can't look like keys.
            note_keys = {int(k) for k in
                         re.findall(r'^[ \t]*(\d+)\s*:', notes_block, re.M)}
    missing = []
    for i in range(1, n_slides + 1):
        texts = []
        raws = []  # un-collapsed note text: the note lint needs the line structure
        if i in tmpl_notes:
            raws.append(html_mod.unescape(re.sub(r'<[^>]+>', '', tmpl_notes[i])))
            texts.append(_collapse(re.sub(r'<[^>]+>', '', tmpl_notes[i])))
        if i in note_keys and notes_block:
            lm = re.search(r'^[ \t]*' + str(i) + r'\s*:\s*(.*)$', notes_block, re.M)
            if lm:
                v = lm.group(1).strip().rstrip(',').strip()
                is_obj = v.startswith('{')
                if len(v) >= 2 and v[0] in '\'"`' and v[-1] == v[0]:
                    v = v[1:-1]
                # Length checks keep measuring the escaped source text (as before).
                texts.append(_collapse(v))
                # The lint reads the decoded string: values are one physical line whose
                # escapes (\\n, \\uXXXX from json.dumps) carry the real text.
                if is_obj:
                    # object form {text|notes: "...", timing: n}: lint the string only
                    om = re.search(r'\b(?:text|notes)\s*:\s*(["\'`])((?:\\.|(?!\1).)*)\1', v)
                    if om:
                        raws.append(html_mod.unescape(_decode_js_escapes(om.group(2))))
                else:
                    raws.append(html_mod.unescape(_decode_js_escapes(v)))
        seen_rules = set()  # one finding per slide per rule
        for raw in raws:
            for rule, msg in lint_note_text(raw):
                if rule not in seen_rules:
                    seen_rules.add(rule)
                    add('WARN', rule, msg, slide=i)
        if not texts:
            missing.append(i)
            add('WARN', 'MISSING_NOTES',
                'no <template class="notes"> and no presenterNotes key', slide=i)
        else:
            longest = max(texts, key=len)
            if len(longest) < 150:
                add('WARN', 'SHORT_NOTES',
                    f'notes are {len(longest)} chars (<150)', slide=i)
    if missing:
        shown = ', '.join(str(x) for x in missing[:15]) + \
                ('…' if len(missing) > 15 else '')
        add('WARN', 'PRESENTER_KEYS',
            f'notes cover {n_slides - len(missing)}/{n_slides} slides; '
            f'missing: {shown}')

    # --- QUIZ_NO_ANSWER: a quiz with no data-correct="true" can never grade ---
    quiz_tags = list(re.finditer(r'<[a-zA-Z][^>]*\bdata-quiz\b[^>]*>', text))
    for idx, qm in enumerate(quiz_tags):
        sl = slide_of(qm.start(), spans)
        ends = [len(text)]
        if idx + 1 < len(quiz_tags):
            ends.append(quiz_tags[idx + 1].start())
        if sl is not None:
            ends.append(spans[sl - 1][1])
        if 'data-correct="true"' not in text[qm.start():min(ends)]:
            add('FAIL', 'QUIZ_NO_ANSWER',
                'data-quiz element contains no data-correct="true"', slide=sl)

    # --- CANVAS_WIRING: an unwired canvas renders a blank slide. Three real
    # idioms must all count as a reference — getElementById('X'),
    # querySelector('#X'), and a bare 'X' string arg to a helper like
    # initCanvas('agent-canvas', ...). Strip <canvas> tags first so the id
    # attribute never counts as its own reference.
    stripped = re.sub(r'<canvas\b[^>]*>', '', text)
    for cm in re.finditer(r'<canvas\b[^>]*?\bid="([^"]+)"[^>]*>', text):
        cid = cm.group(1)
        if not (f"'{cid}'" in stripped or f'"{cid}"' in stripped
                or f'#{cid}' in stripped):
            add('FAIL', 'CANVAS_WIRING',
                f'<canvas id="{cid}"> id is never referenced elsewhere in the file',
                slide=slide_of(cm.start(), spans))

    # --- FRAGMENT_GAPS: a gap means a fragment step never advances ---
    for i, (s, e) in enumerate(spans):
        vals = {int(v) for v in
                re.findall(r'data-fragment-index="(\d+)"', text[s:e])}
        if vals and sorted(vals) != list(range(min(vals), min(vals) + len(vals))):
            add('WARN', 'FRAGMENT_GAPS',
                f'fragment indices not contiguous: {sorted(vals)}', slide=i + 1)

    # --- Design lint (WARN) over the deck's own text only, never common/.
    # RAW_HEX/RAW_RGBA/OFF_SCALE/PX_FONT aggregate ONE finding per file with a
    # count + up to 5 samples — a real deck has hundreds of matches and one
    # finding each would bury every FAIL in the report.
    style_blocks = re.findall(r'<style[^>]*>(.*?)</style>', text, re.S)
    style_attrs = re.findall(r'style="([^"]*)"', text)
    hex_n, hex_smp, rgba_n, rgba_smp = 0, [], 0, []
    for surf in style_blocks + style_attrs:
        for decl in re.split(r'[;{}]', surf):
            d = decl.strip()
            if not d:
                continue
            if re.search(r'#[0-9a-fA-F]{3,8}\b', d) and 'var(--pptx-' not in d:
                hex_n += 1
                if len(hex_smp) < 5:
                    hex_smp.append(d[:60])
            n_rgba = len(re.findall(r'rgba?\(', d))
            if n_rgba and 'var(' not in d:
                rgba_n += n_rgba
                if len(rgba_smp) < 5:
                    rgba_smp.append(d[:60])
    if hex_n:
        add('WARN', 'RAW_HEX',
            f'{hex_n} declaration(s) use raw hex outside var(--pptx- fallback; '
            f'e.g. {"; ".join(hex_smp)}')
    if rgba_n:
        add('WARN', 'RAW_RGBA',
            f'{rgba_n} raw rgb()/rgba() outside var(); e.g. {"; ".join(rgba_smp)}')

    per_slide = {}
    for sm in re.finditer(r'style="([^"]*)"', text):
        if re.search(r'\b(?:color|background|padding|margin|font-size)\b',
                     sm.group(1)):
            sl = slide_of(sm.start(), spans)
            per_slide[sl] = per_slide.get(sl, 0) + 1
    for sl in sorted(per_slide, key=lambda x: (x is not None, x or 0)):
        add('WARN', 'INLINE_STYLE',
            f'{per_slide[sl]} inline style attribute(s) set '
            f'color/background/padding/margin/font-size', slide=sl)

    off_n, off_smp, pxf_n, pxf_smp = 0, [], 0, []
    for blk in style_blocks:
        for lm in re.finditer(r'([\d.]+)(px|rem)', blk):
            try:
                v = float(lm.group(1))
            except ValueError:
                continue
            if v == 0 or (lm.group(2) == 'px' and (v <= 3 or v == 9999)):
                continue
            px = v if lm.group(2) == 'px' else v * 16
            r = px % 4
            if min(r, 4 - r) > 0.01:
                off_n += 1
                if len(off_smp) < 5:
                    off_smp.append(lm.group(0))
        for fm in re.finditer(r'font-size\s*:\s*[\d.]+px', blk):
            pxf_n += 1
            if len(pxf_smp) < 5:
                pxf_smp.append(fm.group(0))
    if off_n:
        add('WARN', 'OFF_SCALE',
            f'{off_n} length(s) off the 4px grid; e.g. {", ".join(off_smp)}')
    if pxf_n:
        add('WARN', 'PX_FONT',
            f'{pxf_n} px font-size(s) — the framework scale is rem-based; '
            f'e.g. {", ".join(pxf_smp)}')

    # --- TITLE_LENGTH: long titles wrap and push the slide body off-canvas ---
    for i, (s, e) in enumerate(spans):
        tm = re.search(r'<h2[^>]*>(.*?)</h2>', text[s:e], re.S)
        if tm:
            title = _collapse(re.sub(r'<[^>]+>', '', tm.group(1)))
            if len(title) > 28:
                add('WARN', 'TITLE_LENGTH',
                    f'title is {len(title)} chars (>28): "{title}"', slide=i + 1)

    # --- BROKEN_REF: relative refs must resolve on disk, deduplicated.
    # ../favicon.png resolving above the deck dir is legitimate — resolve it.
    seen_missing = set()
    for rm in re.finditer(r'(?:src|href)="([^"]+)"', text):
        ref = rm.group(1)
        if ref.startswith(('http://', 'https://', '//', 'data:', 'mailto:', '#')):
            continue
        path_part = html_mod.unescape(ref.split('#')[0].split('?')[0])
        if not path_part or path_part in seen_missing:
            continue
        try:
            exists = (deck_dir / path_part).exists()
        except OSError:
            exists = False
        if not exists:
            seen_missing.add(path_part)
            add('FAIL', 'BROKEN_REF', f'referenced path not found: {path_part}')

    # --- THEME_DUP: deck-local shadows of theme.css class rules drift apart ---
    if skill_selectors:
        local = set()
        for blk in style_blocks:
            local |= set(re.findall(r'^\s*\.([A-Za-z0-9_-]+)\s*\{', blk, re.M))
        shadowed = sorted(local & skill_selectors)
        if shadowed:
            names = ', '.join(shadowed[:15]) + ('…' if len(shadowed) > 15 else '')
            add('WARN', 'THEME_DUP',
                f'{len(shadowed)} class selector(s) already defined in the '
                f"skill's theme.css: {names} — generalize the rule into "
                f'theme.css instead of shadowing it locally')


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[1])
    ap.add_argument('target')
    ap.add_argument('--json', action='store_true')
    ap.add_argument('--skill-assets', metavar='DIR',
                    default=str(Path(__file__).resolve().parent.parent / 'assets'))
    ap.add_argument('--fw-root', metavar='DIR', default=str(rp_serve.DEFAULT_FW_ROOT),
                    help='framework root that answers _fw/<ver>/ (v1 decks)')
    args = ap.parse_args()

    target = Path(args.target)
    if not target.exists():
        print(f"error: {target} not found", file=sys.stderr)
        return 2
    deck_dir, blocks, skipped = discover(target)
    if not blocks:
        print(f"error: no SlideFramework decks found in {target}", file=sys.stderr)
        return 2

    skill_css = Path(args.skill_assets) / 'theme.css'
    skill_selectors = set()
    try:
        skill_selectors = set(re.findall(
            r'^\s*\.([A-Za-z0-9_-]+)\s*\{',
            skill_css.read_text(encoding='utf-8', errors='replace'), re.M))
    except OSError:
        pass  # THEME_DUP skips silently when the assets theme.css is unreadable

    findings = []
    v1_files = set()
    for name in blocks:
        try:
            v1_text = read_v1(deck_dir / name)
            if v1_text is None:
                check_file(deck_dir, name, skill_selectors, findings)
            else:
                v1_files.add(name)
                check_deck_v1.check_file(deck_dir, name, v1_text, Path(args.fw_root),
                                         lint_note_text, findings)
        except Exception as exc:  # a malformed deck degrades, never tracebacks
            findings.append({'file': name, 'slide': None, 'severity': 'FAIL',
                             'rule': 'CHECK_ERROR',
                             'message': f'checker crashed on this file: {exc}'})

    # STALE_COMMON: at most once per deck DIRECTORY, not per html file; v1 decks
    # have no common/ copy (they load _fw/<ver>/).
    old_blocks = [b for b in blocks if b not in v1_files]
    common_css = deck_dir / 'common' / 'theme.css'
    if old_blocks and common_css.is_file() and skill_css.is_file():
        try:
            if (hashlib.sha256(common_css.read_bytes()).hexdigest()
                    != hashlib.sha256(skill_css.read_bytes()).hexdigest()):
                findings.append({
                    'file': old_blocks[0], 'slide': None, 'severity': 'WARN',
                    'rule': 'STALE_COMMON',
                    'message': 'common/theme.css differs from the skill assets '
                               'theme.css (sha256) — the deck carries a forked/'
                               'stale framework copy; re-sync from skill assets'})
        except OSError:
            pass

    fails = [f for f in findings if f['severity'] == 'FAIL']
    warns = [f for f in findings if f['severity'] == 'WARN']

    if args.json:
        # Nothing else on stdout so it pipes into `python3 -m json.tool`.
        # ensure_ascii=False matters: deck titles and notes are Korean.
        print(json.dumps(findings, ensure_ascii=False, indent=2))
        return 1 if fails else 0

    for name in blocks:
        rows = [f for f in findings if f['file'] == name]
        present = {f['rule'] for f in rows}
        rule_ids = (V1_RULE_IDS + check_deck_v1.REUSED_RULE_IDS if name in v1_files
                    else RULE_IDS)
        n_ok = sum(1 for r in rule_ids if r not in present)
        n_warn = sum(1 for f in rows if f['severity'] == 'WARN')
        n_fail = len(rows) - n_warn
        print(f"=== {name} ===")
        print(f"  OK {n_ok} | WARN {n_warn} | FAIL {n_fail}")
        rows.sort(key=lambda f: (0 if f['severity'] == 'FAIL' else 1,
                                 f['slide'] is not None, f['slide'] or 0))
        for f in rows:
            loc = f"slide {f['slide']}" if f['slide'] else ""
            print(f"  {f['severity']:4}  {f['rule']:15} {loc:10} {f['message']}")
    tail = f"\n{len(fails)} FAIL, {len(warns)} WARN ({len(blocks)} deck file(s)"
    if skipped:
        tail += f"; skipped: {', '.join(skipped)}"
    print(tail + ")")
    return 1 if fails else 0


if __name__ == '__main__':
    sys.exit(main())
