"""Span-preserving HTML scanner for Remarp v1 decks, plus the format's edit-unit and ID rules.

`scan` reports exact str indexes so tools can edit a deck by splicing text, never by
re-serialising a parsed tree. Stage 1B's Rust edit core checks itself against this scanner
through tests/fixtures/remarp-v1/spans/ (UTF-8 byte offsets).

Tree rules, which the Rust core must match:
- Elements are listed in document order of their start tags; `parent` indexes that list.
- An end tag closes the nearest open element with the same name. Elements still open above
  it get `end=None` (an implied close, e.g. `<span>a</div>`). An end tag with no open
  match is ignored.
- A start tag in P_CLOSERS (the HTML spec's "close a p element" set: div, section, ul, h1,
  p, table, ...) closes the nearest open `p` when no SCOPE_BOUNDARY element (button, td,
  th, table, template, svg, math, ...) sits above it. That `p` and everything still open
  above it get `end=None` and leave the stack, so the closing tag's element becomes the
  p's sibling, and a later `</p>` is unmatched and ignored: `<p>a<div>b</div>c</p>` gives
  p.end None, never the later `</p>`. Breakout tags inside svg/math are not modelled.
- Void elements and any start tag ending in `/>` have no content: `end == start_tag_end`.
  Browsers honour `/>` only on void and svg/math elements, so check_deck rejects it on an
  edit unit (UNIT_UNCLOSED); the scanner keeps it self-closing for svg and `insert_at`.
- `script`, `style`, `textarea` and `title` hold raw text up to `</name` followed by
  whitespace, `/` or `>` (any case), and then the next `>`. With no such complete end tag
  before EOF (`<script>x</script` included) the raw text runs to EOF and `end=None`.
- Comments follow the tokenizer: `<!--` then `>` or `->` closes at once (`<!-->`,
  `<!--->`); otherwise the comment ends at the first `-->` or `--!>`, or runs to EOF.
  `<!...>` and `<?...>` are skipped to the next `>`.
- Tag and attribute names are lower-cased; attribute values are raw source text (entities
  are not decoded); a valueless attribute is None; the first of duplicate attributes wins.
- `excluded` is True below an EXCLUDED_CONTAINERS element. That list is fixed for format 1
  and equals contract.json `excludedContainers` (a test asserts it); it is not read from
  the contract at run time.
"""
from __future__ import annotations

import json
import re
import secrets
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, List, Optional, Set

VOID = frozenset(("area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta",
                  "source", "track", "wbr"))
RAW_TEXT = frozenset(("script", "style", "textarea", "title"))
P_CLOSERS = frozenset(("address", "article", "aside", "blockquote", "center", "details", "dialog",
                       "dir", "div", "dl", "fieldset", "figcaption", "figure", "footer", "header",
                       "hgroup", "main", "menu", "nav", "ol", "p", "search", "section", "summary",
                       "ul", "h1", "h2", "h3", "h4", "h5", "h6", "pre", "listing", "form", "li",
                       "dd", "dt", "plaintext", "table", "hr", "xmp"))
SCOPE_BOUNDARY = frozenset(("applet", "button", "caption", "html", "marquee", "object", "table",
                            "td", "th", "template", "svg", "math"))
# Format 1, fixed: equals contract.json "excludedContainers" (tag, or tag.class / .class).
EXCLUDED_CONTAINERS = ("aside.notes", "script", "style", "svg", "canvas", "template", ".rp-detail-store")
_SPACE = " \t\n\r\f"
_NAME_END = _SPACE + "/>"
_ID_ALPHABET = "abcdefghijklmnopqrstuvwxyz0123456789"


@dataclass
class Element:
    tag: str
    attrs: Dict[str, Optional[str]]
    id: Optional[str]
    start: int
    insert_at: int
    start_tag_end: int
    end: Optional[int] = None
    parent: Optional[int] = None
    excluded: bool = False

    @property
    def classes(self) -> List[str]:
        return (self.attrs.get("class") or "").split()


def _excluding(tag: str, classes: List[str]) -> bool:
    """True for the EXCLUDED_CONTAINERS, whose descendants are never edit units."""
    for sel in EXCLUDED_CONTAINERS:
        want_tag, _, want_cls = sel.partition(".")
        if (not want_tag or want_tag == tag) and (not want_cls or want_cls in classes):
            return True
    return False


def _parse_start_tag(text: str, i: int):
    """Parse the start tag whose `<` is at i. Returns (tag, attrs, insert_at, start_tag_end, self_closing)."""
    n = len(text)
    j = i + 1
    while j < n and text[j] not in _NAME_END:
        j += 1
    tag = text[i + 1:j].lower()
    attrs: Dict[str, Optional[str]] = {}
    while True:
        while j < n and text[j] in _SPACE:
            j += 1
        if j >= n:
            return tag, attrs, n, n, False
        c = text[j]
        if c == ">":
            return tag, attrs, j, j + 1, False
        if c == "/":
            if j + 1 < n and text[j + 1] == ">":
                return tag, attrs, j, j + 2, True
            j += 1
            continue
        k = j + 1                                  # attribute name: a leading "=" is part of it
        while k < n and text[k] not in _NAME_END and text[k] != "=":
            k += 1
        name = text[j:k].lower()
        j = k
        while j < n and text[j] in _SPACE:
            j += 1
        value: Optional[str] = None
        if j < n and text[j] == "=":
            j += 1
            while j < n and text[j] in _SPACE:
                j += 1
            if j < n and text[j] in "\"'":
                q = text[j]
                close = text.find(q, j + 1)
                if close < 0:
                    close = n
                value = text[j + 1:close]
                j = close + 1
            else:
                k = j
                while k < n and text[k] not in _SPACE and text[k] != ">":
                    k += 1
                value = text[j:k]
                j = k
        if name not in attrs:
            attrs[name] = value


_RAW_CLOSE = {t: re.compile(r"</" + t + r"(?=[ \t\n\r\f/>])", re.I) for t in RAW_TEXT}
_COMMENT_END = re.compile(r"--!?>")


def scan(text: str) -> List[Element]:
    """Every element of `text` in document order, with exact str indexes (see module doc)."""
    out: List[Element] = []
    stack: List[int] = []
    n = len(text)
    i = 0
    while True:
        i = text.find("<", i)
        if i < 0 or i + 1 >= n:
            break
        c = text[i + 1]
        if text.startswith("<!--", i):
            if text.startswith(">", i + 4):
                i += 5
            elif text.startswith("->", i + 4):
                i += 6
            else:
                m = _COMMENT_END.search(text, i + 4)
                i = n if m is None else m.end()
            continue
        if c in "!?":
            close = text.find(">", i + 2)
            i = n if close < 0 else close + 1
            continue
        if c == "/":
            if i + 2 < n and text[i + 2].isascii() and text[i + 2].isalpha():
                j = i + 2
                while j < n and text[j] not in _NAME_END:
                    j += 1
                name = text[i + 2:j].lower()
                close = text.find(">", j)
                tag_end = n if close < 0 else close + 1
                for depth in range(len(stack) - 1, -1, -1):
                    if out[stack[depth]].tag == name:
                        out[stack[depth]].end = tag_end
                        del stack[depth:]            # elements above it stay end=None
                        break
                i = tag_end
            else:
                i += 1
            continue
        if not (c.isascii() and c.isalpha()):
            i += 1
            continue
        tag, attrs, insert_at, start_tag_end, self_closing = _parse_start_tag(text, i)
        if tag in P_CLOSERS:
            for depth in range(len(stack) - 1, -1, -1):
                top = out[stack[depth]].tag
                if top == "p":
                    del stack[depth:]                # the p and all above it: implied close, end=None
                    break
                if top in SCOPE_BOUNDARY:
                    break
        parent = stack[-1] if stack else None
        excluded = parent is not None and (out[parent].excluded or _excluding(out[parent].tag, out[parent].classes))
        el = Element(tag=tag, attrs=attrs, id=attrs.get("data-rp-id"), start=i, insert_at=insert_at,
                     start_tag_end=start_tag_end, parent=parent, excluded=excluded)
        out.append(el)
        idx = len(out) - 1
        i = start_tag_end
        if self_closing or tag in VOID:
            el.end = start_tag_end
            continue
        if tag in RAW_TEXT:
            m = _RAW_CLOSE[tag].search(text, i)
            gt = -1 if m is None else text.find(">", m.end())
            if gt < 0:
                i = n                                 # unterminated: raw text runs to EOF, end stays None
                continue
            el.end = gt + 1
            i = el.end
            continue
        stack.append(idx)
    return out


def content_span(text: str, el: Element):
    """(start, end) of an element's content: after its start tag, before its end tag."""
    if el.end is None:
        return el.start_tag_end, len(text)
    if el.end == el.start_tag_end:
        return el.start_tag_end, el.start_tag_end
    close = text.rfind("</", el.start_tag_end, el.end)
    return el.start_tag_end, (el.end if close < 0 else close)


def slides(elements: List[Element]) -> List[Element]:
    """Elements with class `slide` whose parent has class `rp-block`, in document order."""
    return [e for e in elements
            if "slide" in e.classes and e.parent is not None and "rp-block" in elements[e.parent].classes]


def deck_format(elements: List[Element]) -> Optional[str]:
    """The `data-rp-format` of the first <html> element, or None."""
    for e in elements:
        if e.tag == "html":
            return e.attrs.get("data-rp-format")
    return None


def is_stub(elements: List[Element]) -> bool:
    """True when the live <head> carries <meta name="rp:stub">: a redirect left at an old URL.

    Live head: below the <head> element, or, in a file without one, before <body> outside
    any element but <html>. A marker in <template>, a comment, a script or <body> is ignored.
    """
    head = next((i for i, e in enumerate(elements) if e.tag == "head"), None)
    body = next((i for i, e in enumerate(elements) if e.tag == "body"), len(elements))
    for i, e in enumerate(elements):
        if e.tag != "meta" or e.excluded or (e.attrs.get("name") or "").lower() != "rp:stub":
            continue
        if head is None:
            if i < body and (e.parent is None or elements[e.parent].tag == "html"):
                return True
            continue
        p = e.parent
        while p is not None and p != head:
            p = elements[p].parent
        if p == head:
            return True
    return False


def is_edit_unit(el: Element, contract: dict) -> bool:
    """True when el must carry a data-rp-id (format v1 'Edit units')."""
    if el.excluded:
        return False
    if "slide" in el.classes:
        return True
    if el.tag in contract["editUnitTags"]:
        return True
    if any(c in el.classes for c in contract["editUnitClasses"]):
        return True
    return any(a in el.attrs for a in contract["editUnitAttrs"])


def load_contract(fw_root: Path, ver: str) -> dict:
    """The format contract shipped with framework `ver` under fw_root."""
    with open(Path(fw_root) / ver / "contract.json", encoding="utf-8") as f:
        return json.load(f)


def new_id(taken: Set[str]) -> str:
    """A fresh data-rp-id: a letter then 3-5 more characters, 64 tries per length, from a CSPRNG.

    Built from the alphabet, so it always fullmatches the contract idPattern (no `$` check).
    """
    for length in (4, 5, 6):
        for _ in range(64):
            cand = (secrets.choice(_ID_ALPHABET[:26])
                    + "".join(secrets.choice(_ID_ALPHABET) for _ in range(length - 1)))
            if cand not in taken:
                return cand
    raise RuntimeError("no free data-rp-id after 192 tries")
