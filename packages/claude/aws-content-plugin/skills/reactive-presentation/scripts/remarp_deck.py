#!/usr/bin/env python3
"""Remarp v1 deck tooling entry point.

  remarp_deck.py serve <deck-dir> [--port N] [--fw-root DIR]
"""
from __future__ import annotations

import argparse
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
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


def build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(prog="remarp_deck.py")
    sub = ap.add_subparsers(dest="command", required=True)
    sp = sub.add_parser("serve", help="serve a deck with the shared _fw path")
    sp.add_argument("deck_dir")
    sp.add_argument("--port", type=int, default=0)
    sp.add_argument("--fw-root", type=Path, default=rp_serve.DEFAULT_FW_ROOT)
    sp.set_defaults(func=cmd_serve)
    return ap


def main(argv=None) -> int:
    args = build_parser().parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
