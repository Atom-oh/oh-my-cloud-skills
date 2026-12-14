"""Fill and repair data-rp-id values in a Remarp v1 deck by splicing text, never re-serialising.

Adds an ID to every edit unit that lacks one, replaces malformed IDs, and resolves duplicates
using the previous version of the deck (`base`). Everything inside <template> is left alone.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path
from typing import Dict, List, Optional, Set, Tuple

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rp_html  # noqa: E402

_ATTR = re.compile(r'''([^\s"'<>/=]+)(?:\s*=\s*("[^"]*"|'[^']*'|[^\s"'>]+))?''')


class AmbiguousDuplicate(Exception):
    def __init__(self, id: str, candidates: List[str]):
        super().__init__(f"data-rp-id {id!r} is used {len(candidates)} times and base does not decide")
        self.id = id
        self.candidates = candidates


def _id_attr_span(text: str, el: rp_html.Element) -> Tuple[int, int]:
    """Span of the first `data-rp-id` attribute (name through value) inside el's start tag."""
    j = el.start + 1
    while j < el.insert_at and text[j] not in " \t\n\r\f/>":
        j += 1
    pos = j
    while pos < el.insert_at:
        m = _ATTR.search(text, pos, el.insert_at)
        if not m:
            break
        if m.group(1).lower() == "data-rp-id":
            return m.start(), m.end()
        pos = m.end()
    raise ValueError("data-rp-id attribute not found")


def _blanked(text: str, els: List[rp_html.Element], i: int) -> str:
    """els[i]'s source with every real data-rp-id attribute in its subtree set to "".

    Only attributes the scanner saw are blanked: ID-looking text in content stays.
    """
    el = els[i]
    end = el.end if el.end is not None else len(text)
    spans = []
    for e in els[i:]:                                # document order: the subtree is a prefix
        if e.start >= end:
            break
        if "data-rp-id" in e.attrs:
            spans.append(_id_attr_span(text, e))
    out, last = [], el.start
    for s, t in spans:
        out.append(text[last:s])
        out.append('data-rp-id=""')
        last = t
    out.append(text[last:end])
    return "".join(out)


def _in_template(els: List[rp_html.Element], i: int) -> bool:
    p = els[i].parent
    while p is not None:
        if els[p].tag == "template":
            return True
        p = els[p].parent
    return False


def _has_ancestor_in(els: List[rp_html.Element], i: int, group: Set[int]) -> bool:
    p = els[i].parent
    while p is not None:
        if p in group:
            return True
        p = els[p].parent
    return False


def _candidate(text: str, el: rp_html.Element) -> str:
    line = text.count("\n", 0, el.start) + 1
    return f"line {line}: <{el.tag}>"


def fill_ids(text: str, contract: dict, base: Optional[str] = None) -> Tuple[str, List[str]]:
    """Return (new text, changes). Raises AmbiguousDuplicate when a duplicate cannot be decided."""
    els = rp_html.scan(text)
    id_re = re.compile(contract["idPattern"])
    live = [i for i in range(len(els)) if not _in_template(els, i)]
    taken: Set[str] = {e.id for e in els if e.id}
    renumber: Set[int] = set()
    by_id: Dict[str, List[int]] = {}
    for i in live:
        e = els[i]
        if "data-rp-id" not in e.attrs:
            continue
        if e.id is None or not id_re.fullmatch(e.id):
            renumber.add(i)
        else:
            by_id.setdefault(e.id, []).append(i)

    base_els = rp_html.scan(base) if base is not None else []
    copies: Set[int] = set()                         # elements renumbered as losing duplicates
    for rid, idxs in sorted(by_id.items(), key=lambda kv: kv[1][0]):
        if len(idxs) < 2:
            continue
        # Outer elements come first, so a copied subtree is already in `copies` when its
        # children's IDs are decided: those children are copies too, not candidates.
        inside = [i for i in idxs if _has_ancestor_in(els, i, copies)]
        cands = [i for i in idxs if i not in inside]
        if len(cands) > 1:
            wanted = {_blanked(base, base_els, j) for j, b in enumerate(base_els) if b.id == rid}
            keep = [i for i in cands if _blanked(text, els, i) in wanted]
            if len(keep) != 1:
                raise AmbiguousDuplicate(rid, [_candidate(text, els[i]) for i in cands])
            cands = keep
        losers = [i for i in idxs if i not in cands]
        copies.update(losers)
        renumber.update(losers)

    edits: List[Tuple[int, int, str, int, str]] = []  # (pos, delete end, insert, element, change)
    for i in live:
        e = els[i]
        if i in renumber:
            s, t = _id_attr_span(text, e)
            new = rp_html.new_id(taken)
            taken.add(new)
            edits.append((s, t, f'data-rp-id="{new}"', i, f"renumbered {e.id or ''} -> {new}"))
        elif "data-rp-id" not in e.attrs and rp_html.is_edit_unit(e, contract):
            new = rp_html.new_id(taken)
            taken.add(new)
            edits.append((e.insert_at, e.insert_at, f' data-rp-id="{new}"', i, f"added {new}"))
    edits.sort(key=lambda x: x[0])
    changes = [x[4] for x in edits]
    out = text
    for s, t, ins, _, _ in reversed(edits):
        out = out[:s] + ins + out[t:]
    return out, changes
