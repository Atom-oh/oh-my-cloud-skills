#!/usr/bin/env python3
"""Split a pinned PR diff into one complete patch per file for the Claude review.

Usage: prepare_patches.py --diff RAW --out DIR --base SHA --head SHA

The review reads every listed patch with its own file tools, so no line cap applies. Maintained
source comes first, then documentation (the order_diff.py classes). Generated copies (`packages/`,
`plugins/*/.codex-plugin/`, the built Remarp framework) are listed but not written: the Codex package
validation job checks them.
Lockfiles, binaries and build output are listed as filtered. The diff is data: it is never executed.

A file's path comes from its `diff --git` header. With `--no-renames` both sides name the same path,
so the header is split where its two halves are equal; a path that itself contains ` b/` therefore
cannot pose as a generated copy. A header whose halves differ, or that cannot be split, fails closed:
the file is reviewed.
"""

import argparse
import json
from pathlib import Path
import re
import runpy

ORDER = runpy.run_path(str(Path(__file__).with_name("order_diff.py")))
FILTERED = re.compile(r"(^|/)(package-lock\.json|pnpm-lock\.yaml|yarn\.lock)$|(^|/)(node_modules|dist|out)/"
                      r"|\.(pptx|png|jpg|jpeg|gif|pdf|vsix)$")


QUOTED = re.compile(r'^diff --git "a/((?:[^"\\]|\\.)*)" "b/((?:[^"\\]|\\.)*)"$')


def header_path(header):
    """(path, trusted): the path both sides of the header name, or the raw header text and False."""
    header = header.rstrip("\n")
    quoted = QUOTED.match(header)
    if quoted:
        return quoted.group(1), quoted.group(1) == quoted.group(2)
    rest = header[len("diff --git a/"):] if header.startswith("diff --git a/") else ""
    half = (len(rest) - 3) // 2
    if half > 0 and rest[half:half + 3] == " b/" and rest[:half] == rest[half + 3:]:
        return rest[:half], True
    return rest or header, False


def main():
    parser = argparse.ArgumentParser(description="Split a pinned PR diff into per-file review patches.")
    for name in ("--diff", "--out", "--base", "--head"):
        parser.add_argument(name, required=True)
    args = parser.parse_args()
    text = Path(args.diff).read_bytes().decode("utf-8", "surrogateescape")
    _, chunks = ORDER["split_chunks"](ORDER["LINES"].findall(text))
    reviewed, generated, filtered = ([], []), [], []
    for _, lines in chunks:
        path, trusted = header_path(lines[0])
        if not trusted:
            reviewed[0].append((path, lines))
            continue
        if FILTERED.search(path):
            filtered.append(path)
            continue
        kind = ORDER["classify"](path)
        if kind == 2:
            generated.append(path)
        else:
            reviewed[kind].append((path, lines))
    out = Path(args.out)
    (out / "patches").mkdir(parents=True, exist_ok=True)
    files = []
    for number, (path, lines) in enumerate(reviewed[0] + reviewed[1]):
        patch = f"patches/{number:04d}.diff"
        (out / patch).write_bytes("".join(lines).encode("utf-8", "surrogateescape"))
        files.append({"path": path, "patch": patch, "lines": len(lines)})
    index = {"base_sha": args.base, "head_sha": args.head, "files": files,
             "generated": generated, "filtered": filtered}
    (out / "index.json").write_text(json.dumps(index, indent=2) + "\n")
    print(f"{len(files)} patches ({sum(f['lines'] for f in files)} lines), "
          f"{len(generated)} generated, {len(filtered)} filtered")


if __name__ == "__main__":
    main()
