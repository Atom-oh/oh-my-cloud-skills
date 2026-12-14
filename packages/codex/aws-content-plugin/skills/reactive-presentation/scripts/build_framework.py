#!/usr/bin/env python3
"""Build framework/<ver>/ from framework/src/: remarp.js, theme.css and plain copies.

remarp.js concatenates the JS sources in JS_ORDER as one classic script, so their
top-level names (SlideFramework, Colors, setupCanvas, ...) stay global as before.
theme.css hoists the remote font @imports, inlines design-tokens.css in place of its
@import, then appends theme, the overlay CSS and v4.css.

    build_framework.py [--version 4.0] [--check]

--check builds in memory and exits 1 when the committed output differs.
"""
from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path
from typing import Dict

RP = Path(__file__).resolve().parent.parent
SRC = RP / "framework" / "src"
FW = RP / "framework"

JS_ORDER = ("remarp-api.js", "animation-utils.js", "deck-overlay.js", "deck-detail.js",
            "deck-nav.js", "deck-pen.js", "slide-framework.js", "quiz-component.js",
            "presenter-view.js", "remarp-start.js")
CSS_AFTER_THEME = ("deck-overlay.css", "deck-detail.css", "deck-nav.css", "deck-pen.css", "v4.css")
COPIES = ("export-utils.js", "slide-renderer.js", "contract.json", "parts.html")
VERSION_TOKEN = "__RP_FW_VERSION__"
_VER = re.compile(r"[0-9]+\.[0-9]+")
_AT_IMPORT = re.compile(r"\s*@import[\s(]")
_IMPORT = re.compile(r"""^@import url\(['"]?([^'")]+)['"]?\);[ \t]*\r?\n?""", re.M)


def read(path: Path) -> str:
    with open(path, encoding="utf-8", newline="") as f:
        return f.read()


def banner(version: str) -> str:
    return (f"/* Remarp framework {version}. Built by scripts/build_framework.py from "
            "framework/src/. Do not edit. */\n")


def chunk(name: str, text: str) -> str:
    return f"/* --- {name} --- */\n{text if text.endswith(chr(10)) else text + chr(10)}"


def build_js(version: str) -> str:
    parts = []
    for name in JS_ORDER:
        text = read(SRC / name)
        if name == "remarp-api.js":
            if text.count(VERSION_TOKEN) != 1:
                raise SystemExit(f"{name}: expected one {VERSION_TOKEN}")
            text = text.replace(VERSION_TOKEN, version)
        parts.append(chunk(name, text))
    # The ';' between chunks keeps one ending in an expression from absorbing the next.
    return banner(version) + ";\n".join(parts)


def _no_imports(name: str, text: str) -> str:
    if any(_AT_IMPORT.match(ln) for ln in text.splitlines()):
        raise SystemExit(f"{name}: @import is only supported in theme.css")
    return text


def build_css(version: str) -> str:
    theme = read(SRC / "theme.css")
    remote, local = [], []
    for m in _IMPORT.finditer(theme):
        url = m.group(1)
        (remote if re.match(r"https?://", url) else local).append(url)
    if local != ["design-tokens.css"]:
        raise SystemExit(f"theme.css: unexpected local @imports {local}")
    theme_body = _IMPORT.sub("", theme)
    stray = [ln for ln in theme_body.splitlines() if _AT_IMPORT.match(ln)]
    if stray:
        raise SystemExit(f"theme.css: unparsed @import {stray}")
    out = [banner(version)]
    out.extend(f"@import url('{url}');\n" for url in remote)
    out.append(chunk("design-tokens.css", _no_imports("design-tokens.css", read(SRC / "design-tokens.css"))))
    out.append(chunk("theme.css", theme_body))
    for name in CSS_AFTER_THEME:
        out.append(chunk(name, _no_imports(name, read(SRC / name))))
    return "".join(out)


def build(version: str) -> Dict[str, bytes]:
    files = {"remarp.js": build_js(version).encode("utf-8"),
             "theme.css": build_css(version).encode("utf-8")}
    for name in COPIES:
        files[name] = (SRC / name).read_bytes()
    return files


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--version", default="4.0")
    ap.add_argument("--check", action="store_true", help="exit 1 when framework/<ver>/ is stale")
    args = ap.parse_args(argv)
    if not _VER.fullmatch(args.version):
        ap.error("--version must look like 4.0")
    out_dir = FW / args.version
    files = build(args.version)
    if args.check:
        stale = sorted(n for n, data in files.items()
                       if not (out_dir / n).is_file() or (out_dir / n).read_bytes() != data)
        extra = sorted(p.name for p in out_dir.iterdir() if p.name not in files) if out_dir.is_dir() else []
        for n in stale:
            print(f"stale: {out_dir / n}")
        for n in extra:
            print(f"not built by this script: {out_dir / n}")
        if stale or extra:
            print("run: python3 scripts/build_framework.py" +
                  ("" if args.version == "4.0" else f" --version {args.version}"))
            return 1
        return 0
    out_dir.mkdir(parents=True, exist_ok=True)
    for n, data in files.items():
        (out_dir / n).write_bytes(data)
    print(f"built {out_dir} ({len(files)} files)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
