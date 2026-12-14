#!/usr/bin/env python3
"""Remarp v1 deck tooling entry point.

  remarp_deck.py serve <deck-dir> [--port N] [--fw-root DIR]
  remarp_deck.py ids <deck-dir> [--base FILE] [--check] [--fw-root DIR]
"""
from __future__ import annotations

import argparse
import os
import re
import stat
import sys
import tempfile
import time
from pathlib import Path
from typing import Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rp_html  # noqa: E402
import rp_ids  # noqa: E402
import rp_serve  # noqa: E402


def cmd_serve(args: argparse.Namespace) -> int:
    deck = Path(args.deck_dir)
    if not deck.is_dir():
        print(f"error: not a directory: {deck}", file=sys.stderr)
        return 2
    with rp_serve.DeckServer(deck, fw_root=args.fw_root, port=args.port) as srv:
        print(f"Serving {deck} at {srv.url} (Ctrl-C to stop)", flush=True)
        try:
            while True:
                time.sleep(3600)
        except KeyboardInterrupt:
            pass
    return 0


VER_RE = re.compile(r"[0-9]+\.[0-9]+")


def _read_text(path: Path, what: str) -> Optional[str]:
    """File text with line endings kept, or None after printing why it cannot be read."""
    try:
        with open(path, encoding="utf-8", newline="") as f:
            return f.read()
    except UnicodeDecodeError as e:
        print(f"error: {what} {path} is not UTF-8: {e}", file=sys.stderr)
    except OSError as e:
        print(f"error: cannot read {what} {path}: {e.strerror or e}", file=sys.stderr)
    return None


def _write_atomically(path: Path, text: str) -> None:
    """Replace path with text through a sibling temp file, keeping the file mode."""
    mode = stat.S_IMODE(os.stat(path).st_mode)
    fd, tmp = tempfile.mkstemp(prefix="." + path.name + ".", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as f:
            f.write(text)
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def cmd_ids(args: argparse.Namespace) -> int:
    index = Path(args.deck_dir) / "index.html"
    if not index.is_file():
        print(f"error: no index.html in {args.deck_dir}", file=sys.stderr)
        return 2
    text = _read_text(index, "deck")
    if text is None:
        return 2
    ver = next((e.attrs.get("data-rp-fw") for e in rp_html.scan(text) if e.tag == "html"), None)
    if not ver:
        print("error: <html> has no data-rp-fw", file=sys.stderr)
        return 2
    if not VER_RE.fullmatch(ver):
        print(f"error: <html data-rp-fw={ver!r}> must be <major>.<minor>", file=sys.stderr)
        return 2
    try:
        contract = rp_html.load_contract(args.fw_root, ver)
    except (OSError, ValueError) as e:
        print(f"error: cannot load contract for framework {ver}: {e}", file=sys.stderr)
        return 2
    base = None
    if args.base:
        base = _read_text(args.base, "--base")
        if base is None:
            return 2
    try:
        out, changes = rp_ids.fill_ids(text, contract, base=base)
    except rp_ids.AmbiguousDuplicate as e:
        print(f"error: {e}", file=sys.stderr)
        for c in e.candidates:
            print(f"  candidate {c}")
        if args.base:
            print("the supplied --base was inconclusive: it matches none or several of the candidates")
        else:
            print("pass --base <previous index.html> to decide which one keeps the ID")
        print(f"or delete data-rp-id=\"{e.id}\" from the copy that should get a new ID and run ids again")
        return 3
    for c in changes:
        print(c)
    if not changes:
        return 0
    if args.check:
        return 1
    _write_atomically(index, out)
    return 0


def build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(prog="remarp_deck.py")
    sub = ap.add_subparsers(dest="command", required=True)
    sp = sub.add_parser("serve", help="serve a deck with the shared _fw path")
    sp.add_argument("deck_dir")
    sp.add_argument("--port", type=int, default=0)
    sp.add_argument("--fw-root", type=Path, default=rp_serve.DEFAULT_FW_ROOT)
    sp.set_defaults(func=cmd_serve)
    ip = sub.add_parser("ids", help="add missing data-rp-id values and repair duplicates")
    ip.add_argument("deck_dir")
    ip.add_argument("--base", type=Path, help="previous index.html, decides which duplicate keeps its ID")
    ip.add_argument("--check", action="store_true", help="exit 1 when changes are needed, write nothing")
    ip.add_argument("--fw-root", type=Path, default=rp_serve.DEFAULT_FW_ROOT)
    ip.set_defaults(func=cmd_ids)
    return ap


def main(argv=None) -> int:
    args = build_parser().parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
