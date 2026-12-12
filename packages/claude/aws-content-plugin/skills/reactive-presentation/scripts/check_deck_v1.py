"""check_deck_v1.py — the format-v1 branch of check_deck.py.

A v1 deck is one index.html (`<html data-rp-format="1" data-rp-fw="<ver>">`) with stable
data-rp-id values, `.rp-block` markers and in-slide `<aside class="notes">`. Every rule here
reads the rp_html scanner's elements, so attribute quoting and nesting are seen as the
browser sees them. check_deck.py routes each file here by its data-rp-format.

The old-format content rules run on scanner slide spans with the same IDs, messages and
severities, except the style rules, which are FAIL unless <html data-rp-legacy-style>.
"""
from __future__ import annotations

import html as html_mod
import re
import sys
from pathlib import Path
from typing import Callable, Dict, List, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rp_html  # noqa: E402
import rp_serve  # noqa: E402

V1_RULE_IDS = ('V1_HEAD', 'V1_FW_PIN', 'ID_MISSING', 'ID_DUPLICATE', 'ID_FORMAT', 'UNIT_UNCLOSED',
               'LIST_CHILD', 'UNKNOWN_PART', 'NOTES_SHAPE', 'BLOCK_META', 'NUMBERED_API',
               'INDEX_COMPARE', 'DOC_GET_BY_ID', 'TOKEN_CONFLICT')
# Old-format rules that also run on v1 decks (the text report counts them as checked).
REUSED_RULE_IDS = ('MISSING_NOTES', 'SHORT_NOTES', 'QUIZ_NO_ANSWER', 'CANVAS_WIRING',
                   'FRAGMENT_GAPS', 'RAW_HEX', 'RAW_RGBA', 'INLINE_STYLE', 'OFF_SCALE', 'PX_FONT',
                   'TITLE_LENGTH', 'BROKEN_REF', 'THEME_DUP', 'NOTE_OPERATING_INSTRUCTION',
                   'NOTE_MARK_IN_META')

VER_RE = re.compile(r'[0-9]+\.[0-9]+')
BLOCK_NAME_RE = re.compile(r'[0-9]{2}-[a-z0-9-]+')
DEFAULT_ID_RE = r'^[a-z][a-z0-9]{3,5}$'
FW_REF_RE = re.compile(r'(?:^|/)_fw/')
FW_THEME_RE = re.compile(r'(?:^|/)_fw/[^/]+/theme\.css$')
FW_REMARP_RE = re.compile(r'(?:^|/)_fw/[^/]+/remarp\.js$')
NUMBERED_API_RES = (re.compile(r'\b(registerSlideAction|onSlideChange)\b'),
                    re.compile(r'\bpresenterNotes\s*[:=]'),
                    re.compile(r'new SlideFramework\('),
                    re.compile(r'\bslideActions\s*\['))
INDEX_COMPARE_RE = re.compile(r'\b(index|slideIndex|currentSlide|detail\.index)\s*[!=]==?\s*\d+')
HEX_RE = re.compile(r'(?<![\w&/])#(?:[0-9a-fA-F]{8}|[0-9a-fA-F]{6}|[0-9a-fA-F]{3,4})\b')
COLOUR_FN_RE = re.compile(r'\b(?:rgba?|hsla?)\(', re.I)
CSS_COMMENT_RE = re.compile(r'/\*.*?\*/', re.S)
CLASS_RULE_RE = re.compile(r'^\s*\.([A-Za-z0-9_-]+)\s*\{', re.M)
TAG_RE = re.compile(r'<[^>]+>')
URL_PREFIXES = ('http://', 'https://', '//', 'data:', 'mailto:', '#')


def _collapse(s: str) -> str:
    return ' '.join(html_mod.unescape(s).split())


def _read(p: Path) -> str:
    with open(p, encoding='utf-8', errors='replace', newline='') as f:
        return f.read()


def _local(ref: Optional[str]) -> str:
    """A deck-relative reference without a leading './' (for matching deck.css / deck.js)."""
    ref = ref or ''
    return ref[2:] if ref.startswith('./') else ref


def _declaration_values(css: str) -> List[str]:
    """The value side of every `prop: value` declaration in a stylesheet or style attribute."""
    out = []
    for piece in re.split(r'[;{}]', CSS_COMMENT_RE.sub('', css)):
        if ':' in piece:
            out.append(piece.split(':', 1)[1].strip())
    return out


def _samples(rows: List[str]) -> str:
    return '; '.join(rows[:5])


def check_file(deck_dir: Path, name: str, text: str, fw_root: Path,
               lint_note_text: Callable[[str], list], findings: List[dict]) -> None:
    """Run every v1 rule over one deck file's text, appending check_deck finding dicts."""

    def add(severity, rule, message, slide=None):
        findings.append({'file': name, 'slide': slide, 'severity': severity,
                         'rule': rule, 'message': message})

    els = rp_html.scan(text)
    children: Dict[int, List[int]] = {i: [] for i in range(len(els))}
    for i, e in enumerate(els):
        if e.parent is not None:
            children[e.parent].append(i)
    slide_ids = {id(e) for e in rp_html.slides(els)}
    slide_idx = [i for i, e in enumerate(els) if id(e) in slide_ids]
    slide_num = {i: n for n, i in enumerate(slide_idx, 1)}

    def ancestors(i):
        p = els[i].parent
        while p is not None:
            yield p
            p = els[p].parent

    def slide_of(i):
        if i in slide_num:
            return slide_num[i]
        return next((slide_num[a] for a in ancestors(i) if a in slide_num), None)

    def descendants(i):
        # Document order with a stack: an element's descendants are the run right after it.
        out = []
        for j in range(i + 1, len(els)):
            if i not in ancestors(j):
                break
            out.append(j)
        return out

    def inner(e):
        return text[slice(*rp_html.content_span(text, e))]

    def is_notes(e):
        return e.tag == 'aside' and 'notes' in e.classes

    html_el = next((e for e in els if e.tag == 'html'), None)
    hattrs = html_el.attrs if html_el else {}
    style_sev = 'WARN' if 'data-rp-legacy-style' in hattrs else 'FAIL'
    deck_css_path = deck_dir / 'deck.css'
    deck_css = _read(deck_css_path) if deck_css_path.is_file() else None
    deck_js = None
    if any(e.tag == 'script' and _local(e.attrs.get('src')) == 'deck.js' for e in els):
        if (deck_dir / 'deck.js').is_file():
            deck_js = _read(deck_dir / 'deck.js')

    # --- V1_FW_PIN: one framework version, addressed as relative _fw/<ver>/ ---
    ver = hattrs.get('data-rp-fw')
    ver_ok = bool(ver) and VER_RE.fullmatch(ver) is not None
    if not ver_ok:
        add('FAIL', 'V1_FW_PIN', f'<html data-rp-fw> must be "<major>.<minor>", got {ver!r}')
    for i, e in enumerate(els):
        for attr in ('src', 'href'):
            ref = e.attrs.get(attr)
            if not ref or not FW_REF_RE.search(ref):
                continue
            m = re.match(r'_fw/([^/]+)/', ref)
            if not m:
                add('FAIL', 'V1_FW_PIN', f'{attr}="{ref}": framework references are the relative '
                                         f'"_fw/<ver>/...", never "/_fw/" or "./_fw/"', slide_of(i))
            elif ver_ok and m.group(1) != ver:
                add('FAIL', 'V1_FW_PIN', f'{attr}="{ref}" does not use the pinned framework '
                                         f'data-rp-fw="{ver}"', slide_of(i))
    contract = None
    if ver_ok:
        try:
            contract = rp_html.load_contract(fw_root, ver)
        except (OSError, ValueError):
            add('FAIL', 'V1_FW_PIN', f'framework {ver} has no readable contract.json under {fw_root}')

    # --- V1_HEAD: framework CSS and JS in <head>, in order, and synchronous ---
    head = next((i for i, e in enumerate(els) if e.tag == 'head'), None)

    def in_head(i):
        return head is not None and head in ancestors(i)

    if not any(e.tag == 'meta' and (e.attrs.get('name') or '').lower() == 'generator'
               and (e.attrs.get('content') or '').strip().lower() == 'remarp'
               and in_head(i) for i, e in enumerate(els)):
        add('FAIL', 'V1_HEAD', '<head> has no <meta name="generator" content="remarp">')
    links = [(i, e.attrs.get('href') or '') for i, e in enumerate(els) if e.tag == 'link']
    scripts_src = [(i, e) for i, e in enumerate(els) if e.tag == 'script' and e.attrs.get('src')]
    theme = next((i for i, h in links if FW_THEME_RE.search(h)), None)
    remarp = next((i for i, e in scripts_src if FW_REMARP_RE.search(e.attrs['src'])), None)
    if theme is None:
        add('FAIL', 'V1_HEAD', 'no <link href="_fw/<ver>/theme.css">')
    elif not in_head(theme):
        add('FAIL', 'V1_HEAD', '_fw/<ver>/theme.css must be linked in <head>')
    if remarp is None:
        add('FAIL', 'V1_HEAD', 'no <script src="_fw/<ver>/remarp.js">')
    elif not in_head(remarp):
        add('FAIL', 'V1_HEAD', '_fw/<ver>/remarp.js must load in <head>')
    for i, h in links:
        if _local(h) in ('theme/theme-override.css', 'deck.css') and theme is not None and i < theme:
            add('FAIL', 'V1_HEAD', f'{_local(h)} is linked before _fw/<ver>/theme.css')
    for i, e in scripts_src:
        src = e.attrs['src']
        is_deck_js = _local(src) == 'deck.js'
        if is_deck_js and remarp is not None and i < remarp:
            add('FAIL', 'V1_HEAD', 'deck.js loads before _fw/<ver>/remarp.js')
        if i == remarp or is_deck_js:
            bad = [a for a in ('defer', 'async') if a in e.attrs]
            if (e.attrs.get('type') or '').strip().lower() == 'module':
                bad.append('type="module"')
            if bad:
                add('FAIL', 'V1_HEAD', f'<script src="{src}"> must run synchronously; drop {", ".join(bad)}')

    # --- IDs and edit units ---
    id_re = re.compile(contract['idPattern'] if contract else DEFAULT_ID_RE)
    seen = set()
    for i, e in enumerate(els):
        unit = contract is not None and rp_html.is_edit_unit(e, contract)
        # IDs are unique in the whole document; only <template> placeholders ("@") are exempt.
        if 'data-rp-id' in e.attrs and not any(els[a].tag == 'template' for a in ancestors(i)):
            rid = e.attrs['data-rp-id'] or ''
            if not id_re.fullmatch(rid):
                add('FAIL', 'ID_FORMAT', f'<{e.tag} data-rp-id="{rid}"> does not match {id_re.pattern}',
                    slide_of(i))
            elif rid in seen:
                add('FAIL', 'ID_DUPLICATE', f'data-rp-id="{rid}" is used more than once', slide_of(i))
            seen.add(rid)
        elif unit:
            add('FAIL', 'ID_MISSING', f'<{e.tag}> is an edit unit without data-rp-id', slide_of(i))
        # Browsers ignore "/>" on HTML elements, so a self-closed unit stays open.
        self_closed = (text[e.insert_at:e.insert_at + 1] == '/' and e.tag not in rp_html.VOID
                       and not any(els[a].tag in ('svg', 'math') for a in [i, *ancestors(i)]))
        if unit and (e.end is None or self_closed):
            add('FAIL', 'UNIT_UNCLOSED', f'<{e.tag} data-rp-id="{e.id or ""}"> has no explicit end tag',
                slide_of(i))

    # --- LIST_CHILD / UNKNOWN_PART ---
    parts = set(contract['parts']) if contract else None
    for i, e in enumerate(els):
        if e.excluded:
            continue
        if 'data-rp-list' in e.attrs:
            for c in children[i]:
                missing = [a for a in ('data-rp-part', 'data-rp-id') if a not in els[c].attrs]
                if missing:
                    add('FAIL', 'LIST_CHILD', f'<{els[c].tag}> in list "{e.id or e.tag}" lacks '
                                              f'{" and ".join(missing)}', slide_of(c))
        if parts is not None and 'data-rp-part' in e.attrs and e.attrs['data-rp-part'] not in parts:
            add('FAIL', 'UNKNOWN_PART', f'data-rp-part="{e.attrs["data-rp-part"]}" is not one of '
                                        f'{", ".join(sorted(parts))}', slide_of(i))

    # --- NOTES_SHAPE: at most one aside.notes per slide, a direct child, simple markup ---
    note_tags = set(contract['noteTags']) if contract else None
    for i, e in enumerate(els):
        if is_notes(e) and not e.excluded and e.parent not in slide_num:
            add('FAIL', 'NOTES_SHAPE', '<aside class="notes"> must be a direct child of a slide',
                slide_of(i))
    notes_of: Dict[int, int] = {}
    for si in slide_idx:
        asides = [c for c in children[si] if is_notes(els[c])]
        if len(asides) > 1:
            add('FAIL', 'NOTES_SHAPE', f'{len(asides)} <aside class="notes"> in one slide; at most one',
                slide_num[si])
        if asides:
            notes_of[si] = asides[0]
        for a in asides:
            bad = sorted({els[d].tag for d in descendants(a)} - (note_tags or set()))
            if note_tags is not None and bad:
                add('FAIL', 'NOTES_SHAPE', f'notes may hold only {", ".join(sorted(note_tags))}; '
                                           f'found {", ".join(bad)}', slide_num[si])

    # --- BLOCK_META: .slide-deck > .rp-block[name,title,minutes] > .slide ---
    if not any('slide-deck' in e.classes for e in els):
        add('FAIL', 'BLOCK_META', 'no .slide-deck element')
    blocks = [i for i, e in enumerate(els) if 'rp-block' in e.classes and not e.excluded]
    if not blocks:
        add('FAIL', 'BLOCK_META', 'no .rp-block: every slide belongs to a block')
    block_names = set()
    for b in blocks:
        e = els[b]
        bname = e.attrs.get('data-rp-block')
        label = bname or '?'
        if e.parent is None or 'slide-deck' not in els[e.parent].classes:
            add('FAIL', 'BLOCK_META', f'block "{label}" is not a direct child of .slide-deck')
        if not bname or not BLOCK_NAME_RE.fullmatch(bname):
            add('FAIL', 'BLOCK_META', f'data-rp-block="{bname or ""}" must match NN-name '
                                      f'({BLOCK_NAME_RE.pattern})')
        elif bname in block_names:
            add('FAIL', 'BLOCK_META', f'data-rp-block="{bname}" is used by more than one block')
        block_names.add(bname)
        if not (e.attrs.get('data-rp-title') or '').strip():
            add('FAIL', 'BLOCK_META', f'block "{label}" has no data-rp-title')
        minutes = e.attrs.get('data-rp-minutes') or ''
        if not re.fullmatch(r'[0-9]+', minutes):
            add('FAIL', 'BLOCK_META', f'block "{label}": data-rp-minutes="{minutes}" must be a whole number')
        for c in children[b]:
            if 'slide' not in els[c].classes:
                add('FAIL', 'BLOCK_META', f'<{els[c].tag}> inside block "{label}": a block holds only slides')
    for i, e in enumerate(els):
        if 'slide' in e.classes and not e.excluded and i not in slide_num:
            add('FAIL', 'BLOCK_META', f'<{e.tag} class="slide"> is not a direct child of a .rp-block')

    # --- Slide scripts: no numbered APIs, no index comparisons, no document lookups ---
    script_bodies = []
    for i, e in enumerate(els):
        if e.tag == 'script' and 'src' not in e.attrs and not any(els[a].tag == 'template' for a in ancestors(i)):
            script_bodies.append((i, e, inner(e)))
    if deck_js is not None:
        script_bodies.append((None, None, deck_js))
    for i, e, body in script_bodies:
        sl = None if i is None else slide_of(i)
        where = 'deck.js: ' if i is None else ''
        hits = [m.group(0) for pat in NUMBERED_API_RES for m in [pat.search(body)] if m]
        if hits:
            add('FAIL', 'NUMBERED_API', f'{where}numbered slide API ({", ".join(hits)}); use '
                                        f'Remarp.onSlide(document.currentScript, {{...}})', sl)
        m = INDEX_COMPARE_RE.search(body)
        if m:
            add('FAIL', 'INDEX_COMPARE', f'{where}"{m.group(0)}" compares a slide position; key on the '
                                         f'slide element or its data-rp-id', sl)
        if sl is not None and 'document.getElementById' in body:
            legacy = style_sev == 'WARN' or 'data-rp-legacy' in e.attrs
            add('WARN' if legacy else 'FAIL', 'DOC_GET_BY_ID',
                'document.getElementById in a slide script; use slide.querySelector', sl)

    # --- TOKEN_CONFLICT: at most one class per token group ---
    groups = contract['tokens'] if contract else {}
    for i, e in enumerate(els):
        cls = e.classes
        for group, names in groups.items():
            hit = [c for c in dict.fromkeys(cls) if c in names]
            if len(hit) > 1:
                add('FAIL', 'TOKEN_CONFLICT', f'<{e.tag}> mixes {group} tokens: {" ".join(hit)}', slide_of(i))

    # --- Notes content: MISSING_NOTES / SHORT_NOTES / note lint, read from aside.notes ---
    for si in slide_idx:
        n = slide_num[si]
        if si not in notes_of:
            add('WARN', 'MISSING_NOTES', 'no <aside class="notes">', slide=n)
            continue
        stripped = TAG_RE.sub('', inner(els[notes_of[si]]))
        for rule, msg in lint_note_text(html_mod.unescape(stripped)):
            add('WARN', rule, msg, slide=n)
        note = _collapse(stripped)
        if len(note) < 150:
            add('WARN', 'SHORT_NOTES', f'notes are {len(note)} chars (<150)', slide=n)

    # --- QUIZ_NO_ANSWER ---
    for i, e in enumerate(els):
        if 'data-quiz' in e.attrs and not any(els[d].attrs.get('data-correct') == 'true'
                                              for d in descendants(i)):
            add('FAIL', 'QUIZ_NO_ANSWER', 'data-quiz element contains no data-correct="true"', slide_of(i))

    # --- CANVAS_WIRING: the id must be referenced outside its own <canvas> tag ---
    canvases = [(i, e) for i, e in enumerate(els) if e.tag == 'canvas']
    stripped_doc, last = [], 0
    for _i, e in canvases:
        stripped_doc.append(text[last:e.start])
        last = e.start_tag_end
    stripped_doc.append(text[last:])
    haystack = ''.join(stripped_doc) + (deck_js or '')
    for i, e in canvases:
        cid = e.attrs.get('id')
        if cid and not (f"'{cid}'" in haystack or f'"{cid}"' in haystack or f'#{cid}' in haystack):
            add('FAIL', 'CANVAS_WIRING', f'<canvas id="{cid}"> id is never referenced elsewhere in the file',
                slide_of(i))

    # --- FRAGMENT_GAPS / TITLE_LENGTH per slide ---
    for si in slide_idx:
        n = slide_num[si]
        desc = descendants(si)
        vals = {int(v) for v in (els[d].attrs.get('data-fragment-index') or '' for d in desc) if v.isdigit()}
        if vals and sorted(vals) != list(range(min(vals), min(vals) + len(vals))):
            add('WARN', 'FRAGMENT_GAPS', f'fragment indices not contiguous: {sorted(vals)}', slide=n)
        h2 = next((els[d] for d in desc if els[d].tag == 'h2' and not els[d].excluded), None)
        if h2 is not None:
            title = _collapse(TAG_RE.sub('', inner(h2)))
            if len(title) > 28:
                add('WARN', 'TITLE_LENGTH', f'title is {len(title)} chars (>28): "{title}"', slide=n)

    # --- Styles: style attributes, inline <style> and deck.css; never framework or theme/ CSS ---
    per_slide: Dict[Optional[int], int] = {}
    surfaces = []
    for i, e in enumerate(els):
        if 'style' in e.attrs:
            per_slide[slide_of(i)] = per_slide.get(slide_of(i), 0) + 1
            surfaces.append(('style attribute', e.attrs['style'] or ''))
    style_blocks = [inner(e) for e in els if e.tag == 'style']
    surfaces += [('<style>', b) for b in style_blocks]
    sheets = style_blocks + ([deck_css] if deck_css is not None else [])
    if deck_css is not None:
        surfaces.append(('deck.css', deck_css))
    hex_rows, fn_rows = [], []
    for where, css in surfaces:
        for value in _declaration_values(css):
            hex_rows += [f'{where}: {value[:60]}'] * len(HEX_RE.findall(value))
            fn_rows += [f'{where}: {value[:60]}'] * len(COLOUR_FN_RE.findall(value))
    if hex_rows:
        add(style_sev, 'RAW_HEX', f'{len(hex_rows)} raw hex colour(s); use theme tokens or token classes; '
                                  f'e.g. {_samples(hex_rows)}')
    if fn_rows:
        add(style_sev, 'RAW_RGBA', f'{len(fn_rows)} raw rgb()/rgba()/hsl() colour(s); use theme tokens; '
                                   f'e.g. {_samples(fn_rows)}')
    for sl in sorted(per_slide, key=lambda x: (x is not None, x or 0)):
        add(style_sev, 'INLINE_STYLE', f'{per_slide[sl]} style attribute(s); use token classes or deck.css',
            slide=sl)

    off_n, off_smp, pxf_n, pxf_smp = 0, [], 0, []
    for blk in sheets:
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
                off_smp.append(lm.group(0))
        for fm in re.finditer(r'font-size\s*:\s*[\d.]+px', blk):
            pxf_n += 1
            pxf_smp.append(fm.group(0))
    if off_n:
        add('WARN', 'OFF_SCALE', f'{off_n} length(s) off the 4px grid; e.g. {", ".join(off_smp[:5])}')
    if pxf_n:
        add('WARN', 'PX_FONT', f'{pxf_n} px font-size(s) — the framework scale is rem-based; '
                               f'e.g. {", ".join(pxf_smp[:5])}')

    # --- BROKEN_REF: deck refs resolve under the deck, _fw/ refs under fw_root as served ---
    seen_missing = set()
    for e in els:
        for attr in ('src', 'href'):
            ref = e.attrs.get(attr)
            if not ref or ref.startswith(URL_PREFIXES):
                continue
            path_part = html_mod.unescape(ref.split('#')[0].split('?')[0])
            if not path_part or path_part in seen_missing:
                continue
            fw = rp_serve.match_fw_path(path_part)
            try:
                exists = (rp_serve._resolve_fw_file(fw_root, *fw) is not None if fw
                          else (deck_dir / path_part).exists())
            except OSError:
                exists = False
            if not exists:
                seen_missing.add(path_part)
                add('FAIL', 'BROKEN_REF', f'referenced path not found: {path_part}')

    # --- THEME_DUP: deck-local shadows of the pinned framework theme's class rules ---
    fw_selectors = set()
    if ver_ok:
        try:
            fw_selectors = set(CLASS_RULE_RE.findall(_read(fw_root / ver / 'theme.css')))
        except OSError:
            pass
    local = set()
    for blk in sheets:
        local |= set(CLASS_RULE_RE.findall(blk))
    shadowed = sorted(local & fw_selectors)
    if shadowed:
        names = ', '.join(shadowed[:15]) + ('…' if len(shadowed) > 15 else '')
        add('WARN', 'THEME_DUP', f"{len(shadowed)} class selector(s) already defined in the framework's "
                                 f'theme.css: {names} — generalize the rule into the framework instead '
                                 f'of shadowing it locally')
