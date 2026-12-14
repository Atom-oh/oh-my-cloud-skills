#!/usr/bin/env python3
"""Turn the Claude review's structured output into the gate result and the PR comment.

Usage: render_review.py --index INDEX --out COMMENT --model MODEL [--execution-file FILE] [--l1-output FILE]
Environment: CLAUDE_OUTCOME, REVIEW_HEAD, GITHUB_OUTPUT.

The structured output is read from the action's execution file (its last `result` message), not
from the `structured_output` step output: a long review exceeds the 128 KiB limit on one
environment string, which would fail the step that receives it.

The verdict is computed here, not taken from the model: ERROR unless the review covered every
listed patch at REVIEW_HEAD, BLOCKED for any CRITICAL or MAJOR finding (or an L1 failure),
PASSED otherwise. The comment keeps the contract pr-autofix and pr-dash parse: the marker first,
one `**Status: ...**` line, `### CRITICAL|MAJOR|MINOR` sections and the `Triggered by commit` footer.
Model text is flattened to single lines so it cannot open fences, headings or status lines.
"""

import argparse
import json
import os
from pathlib import Path
import re

MARKER = "<!-- oh-my-cloud-skills-pr-review -->"
LIMIT = 60000
ITEM_LIMIT = 4000
BADGES = {"pass": "**Status: PASSED** — No blocking issues found",
          "fail": "**Status: BLOCKED** — CRITICAL/MAJOR issues must be resolved before merge",
          "error": "**Status: ERROR** — review evidence is incomplete; inspect the reason below before retrying"}


def flat(text, limit=ITEM_LIMIT):
    """One line of plain text: no newlines, fences or leading markdown control characters."""
    text = re.sub(r"\s+", " ", str(text)).strip()
    text = re.sub(r"`{3,}|~{3,}", lambda m: m.group(0)[0] * 2, text)
    text = text.replace(MARKER, "").replace("**Status:", "Status:")
    if len(text) > limit:
        text = text[:limit] + " … (truncated)"
    return text.lstrip("#>|-+* ") or "(empty)"


def structured_output(path):
    """The last result message's structured output from the execution file, or None."""
    try:
        messages = json.loads(Path(path).read_text())
    except (OSError, TypeError, ValueError):
        return None
    if not isinstance(messages, list):
        return None
    results = [m for m in messages if isinstance(m, dict) and m.get("type") == "result"]
    return results[-1].get("structured_output") if results else None


def parse(data, head, expected):
    """Return (review, "") for a complete review of this HEAD, else (None, reason)."""
    if data is None:
        return None, "the review step returned no structured output"
    if not isinstance(data, dict):
        return None, "the structured output is not an object"
    for key in ("critical", "major", "minor"):
        if not isinstance(data.get(key), list):
            return None, f"the structured output has no `{key}` list"
    if data.get("reviewed_head_sha") != head:
        return None, "the review does not name this HEAD"
    if data.get("review_complete") is not True or data.get("reviewed_patches") != expected:
        gaps = flat(data.get("coverage_gaps") or "none given", 1000)
        return None, (f"coverage is incomplete: {data.get('reviewed_patches')} of {expected} patches "
                      f"reviewed (gaps: {gaps})")
    return data, ""


def section(name, items, limit=ITEM_LIMIT):
    lines = [f"### {name}"]
    lines += [f"{n}. {flat(item, limit)}" for n, item in enumerate(items, 1)] or ["None."]
    return "\n".join(lines)


def build(result, reason, review, cells, index, head, l1_text):
    footer = f"_Triggered by commit `{head}` · workflow: `.github/workflows/pr-review.yml`_"
    files, generated = len(index.get("files", [])), len(index.get("generated", []))

    def compose(minor_limit):
        parts = [MARKER, "## AI Code Review (Claude Code Action)", "",
                 f"_Cells (model): {cells}_",
                 f"_Coverage: {files} per-file patches; {generated} generated copies left to Codex package validation._",
                 "", BADGES[result], reason, ""]
        if l1_text is not None:
            parts += ["## L1 validation", "", "The model review did not run.", "",
                      "\n".join("    " + line for line in l1_text.splitlines()[:200]), ""]
        if review is not None:
            minor = review["minor"]
            parts += ["## Summary", flat(review.get("summary", ""), 8000), "", "## Issues",
                      section("CRITICAL", review["critical"]), section("MAJOR", review["major"])]
            if minor_limit is None:
                parts.append(section("MINOR", minor))
            else:
                parts.append(section("MINOR", minor[:minor_limit], 500)
                             + (f"\n\n_{len(minor) - minor_limit} more minor findings omitted for length._"
                                if len(minor) > minor_limit else ""))
            parts.append("")
        parts += ["---", footer]
        return "\n".join(parts) + "\n"

    body = compose(None)
    for limit in (20, 5, 0):
        if len(body.encode()) <= LIMIT:
            break
        body = compose(limit)
    return body


def main():
    parser = argparse.ArgumentParser(description="Render the Claude review gate and comment.")
    parser.add_argument("--index", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--model", required=True)
    parser.add_argument("--execution-file")
    parser.add_argument("--l1-output")
    args = parser.parse_args()
    head = os.environ.get("REVIEW_HEAD", "")
    if not re.fullmatch(r"[0-9a-f]{40}", head):
        raise SystemExit("REVIEW_HEAD must be a full commit SHA")
    try:
        index = json.loads(Path(args.index).read_text())
    except (OSError, ValueError):
        index = {}
    review, l1_text = None, None
    if args.l1_output:
        l1_text = Path(args.l1_output).read_text(errors="replace") or "(no precheck output captured)"
        result, reason = "fail", "L1 validation failed: manifest, version or source-inventory errors."
    elif index.get("head_sha") != head:
        result, reason = "error", "the per-file patch index is missing or names another HEAD"
    else:
        review, reason = parse(structured_output(args.execution_file), head, len(index["files"]))
        if review is None:
            result = "error"
            if os.environ.get("CLAUDE_OUTCOME", "") != "success":
                reason += f" (review step outcome: {os.environ.get('CLAUDE_OUTCOME') or 'unknown'})"
        elif review["critical"] or review["major"]:
            result, reason = "fail", (f"{len(review['critical'])} CRITICAL and {len(review['major'])} "
                                      "MAJOR findings")
        else:
            result, reason = "pass", f"{len(review['minor'])} MINOR findings; none blocking"
    body = build(result, reason, review, f"claude-code-action/{args.model}", index, head, l1_text)
    Path(args.out).write_text(body)
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        output.write(f"result={result}\n")
    print(f"result={result}: {reason}")


if __name__ == "__main__":
    main()
