#!/usr/bin/env python3
"""Split a pinned PR diff into one complete patch per file for the Claude review.

Usage: prepare_patches.py --diff RAW --out DIR --base SHA --head SHA

The review reads every listed patch with its own file tools, so no line cap applies. Maintained
source comes first, then documentation (the order_diff.py classes). Generated copies (`packages/`,
`plugins/*/.codex-plugin/`) are listed but not written: the Codex package validation job checks them.
Lockfiles, binaries and build output are listed as filtered. The diff is data: it is never executed.
"""

import argparse
import json
from pathlib import Path
import re
import runpy

ORDER = runpy.run_path(str(Path(__file__).with_name("order_diff.py")))
FILTERED = re.compile(r"(^|/)(package-lock\.json|pnpm-lock\.yaml|yarn\.lock)$|(^|/)(node_modules|dist|out)/"
                      r"|\.(pptx|png|jpg|jpeg|gif|pdf|vsix)$")


def main():
    parser = argparse.ArgumentParser(description="Split a pinned PR diff into per-file review patches.")
    for name in ("--diff", "--out", "--base", "--head"):
        parser.add_argument(name, required=True)
    args = parser.parse_args()
    text = Path(args.diff).read_bytes().decode("utf-8", "surrogateescape")
    _, chunks = ORDER["split_chunks"](ORDER["LINES"].findall(text))
    reviewed, generated, filtered = ([], []), [], []
    for path, lines in chunks:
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
