#!/usr/bin/env python3
"""Turn the Claude review's structured output into the gate result and the PR comment.

Usage: render_review.py --index INDEX --out COMMENT --model MODEL [--execution-file FILE] [--l1-output FILE]
Environment: CLAUDE_OUTCOME, REVIEW_HEAD, GITHUB_OUTPUT.

The structured output is read from the action's execution file (its last `result` message), not
from the `structured_output` step output: a long review exceeds the 128 KiB limit on one
environment string, which would fail the step that receives it.

The verdict is computed here, not taken from the model: ERROR unless the review names REVIEW_HEAD,
the review step and its result message both report success, and the execution file shows a successful result for Read calls covering every
line of every listed patch; BLOCKED for any CRITICAL or MAJOR finding (or an L1 failure);
PASSED otherwise. The comment keeps the contract pr-autofix and pr-dash parse: the marker first,
one `**Status: ...**` line, `### CRITICAL|MAJOR|MINOR` sections and the `Triggered by commit` footer.
Model text is scrubbed of credential-shaped strings and this job's credential values, and flattened
to single lines so it cannot open fences, headings or status lines.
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


# The patterns of lib.sh's scrub_secrets, which the former chair publisher applied.
KEYWORDS = r"api[_-]?key|aws_secret_access_key|aws_access_key_id|access[_-]?token|client[_-]?secret|secret|passwd|password|token"
SECRETS = [
    (re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----.*?(?:-----END [A-Z ]*PRIVATE KEY-----|\Z)", re.S),
     "[REDACTED-PRIVATE-KEY]"),
    (re.compile(r"A(?:KIA|SIA)[0-9A-Z]{16}"), "[REDACTED-AWS-KEY]"),
    (re.compile(r"gh[pousr]_[A-Za-z0-9]{30,}"), "[REDACTED-GH-TOKEN]"),
    (re.compile(r"github_pat_[A-Za-z0-9_]{30,}"), "[REDACTED-GH-TOKEN]"),
    (re.compile(r"xox[abprs]-[A-Za-z0-9-]{10,}"), "[REDACTED-SLACK-TOKEN]"),
    (re.compile(r"(^|[^A-Za-z0-9_])sk-(?:proj-|ant-)?[A-Za-z0-9_-]{20,}"), r"\1[REDACTED-API-KEY]"),
    (re.compile(r"AIza[0-9A-Za-z_-]{30,}"), "[REDACTED-GOOGLE-KEY]"),
    (re.compile(r"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"), "[REDACTED-JWT]"),
    (re.compile(rf"""(({KEYWORDS})['"]?\s*[:=]\s*['"])[^'"]{{8,}}(['"])""", re.I), r"\1[REDACTED]\3"),
    (re.compile(rf"((^|[^A-Za-z0-9_])({KEYWORDS})\s*[:=]\s*)[A-Za-z0-9/+_-]{{16,}}", re.I), r"\1[REDACTED]"),
]
# Credentials present in the review job's environment, redacted by exact value.
CREDENTIAL_ENV = ("AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "AWS_SESSION_TOKEN", "AWS_BEARER_TOKEN_BEDROCK",
                  "ACTIONS_RUNTIME_TOKEN", "ACTIONS_ID_TOKEN_REQUEST_TOKEN", "GITHUB_TOKEN", "GH_TOKEN")


def scrub(text):
    """Redact credential-shaped text and this job's credential values; keep @names from pinging."""
    for name in CREDENTIAL_ENV:
        value = os.environ.get(name, "")
        if len(value) >= 8:
            text = text.replace(value, f"[REDACTED-{name}]")
    for pattern, replacement in SECRETS:
        text = pattern.sub(replacement, text)
    return re.sub(r"@(?=[A-Za-z0-9])", "@​", text)


def flat(text, limit=ITEM_LIMIT):
    """One line of scrubbed plain text: no newlines, fences or leading markdown control characters."""
    text = re.sub(r"\s+", " ", scrub(str(text))).strip()
    text = re.sub(r"`{3,}|~{3,}", lambda m: m.group(0)[0] * 2, text)
    text = text.replace(MARKER, "").replace("**Status:", "Status:")
    if len(text) > limit:
        text = text[:limit] + " … (truncated)"
    return text.lstrip("#>|-+* ") or "(empty)"


READ_DEFAULT_LIMIT = 2000


def load_messages(path):
    """The execution file's messages, or an empty list."""
    try:
        messages = json.loads(Path(path).read_text())
    except (OSError, TypeError, ValueError):
        return []
    return [m for m in messages if isinstance(m, dict)] if isinstance(messages, list) else []


def result_message(messages):
    """The last result message, or an empty dict."""
    results = [m for m in messages if m.get("type") == "result"]
    return results[-1] if results else {}


def blocks(messages, role):
    for message in messages:
        if message.get("type") == role:
            content = (message.get("message") or {}).get("content")
            yield from (b for b in content if isinstance(b, dict)) if isinstance(content, list) else ()


def unread_patches(messages, files):
    """Listed files whose patch lines were not all returned by successful Read calls.

    A Read counts only when a tool_result answers its id without is_error: a request with no
    recorded result, a failed one, or a block without an id covers nothing.
    """
    succeeded = {b.get("tool_use_id") for b in blocks(messages, "user")
                 if b.get("type") == "tool_result" and b.get("is_error") is not True} - {None}
    ranges = {}
    for b in blocks(messages, "assistant"):
        arguments = b.get("input") or {}
        if b.get("type") != "tool_use" or b.get("name") != "Read" or b.get("id") not in succeeded:
            continue
        path = str(arguments.get("file_path", ""))
        offset, limit = arguments.get("offset") or 1, arguments.get("limit") or READ_DEFAULT_LIMIT
        if isinstance(offset, int) and isinstance(limit, int):
            ranges.setdefault(path, []).append((offset, offset + limit - 1))
    missing = []
    for entry in files:
        suffix = "/.pr-review/" + entry.get("patch", "")
        spans = sorted(span for path, found in ranges.items() if path.endswith(suffix) for span in found)
        covered = 0
        for start, end in spans:
            if start > covered + 1:
                break
            covered = max(covered, end)
        if covered < entry.get("lines", 1):
            missing.append(entry.get("path", "?"))
    return missing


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


def section(name, items, limit=ITEM_LIMIT, count=None):
    """A severity section with at most `count` items of at most `limit` characters each."""
    shown = items if count is None else items[:count]
    lines = [f"### {name}"]
    lines += [f"{n}. {flat(item, limit)}" for n, item in enumerate(shown, 1)] or (
        ["None."] if not items else [])
    if len(items) > len(shown):
        lines.append(f"_{len(items) - len(shown)} more {name.lower()} findings omitted for length; "
                     "the workflow run log has the gate result._")
    return "\n".join(lines)


# Progressively shorter layouts: (summary chars, blocker item chars, blocker count, minor item chars,
# minor count); None keeps every item. Blockers keep one line each for as long as possible, so
# pr-dash's per-section counts stay right; the last layout lists no items, only counts, and always fits.
LAYOUTS = [(8000, ITEM_LIMIT, None, ITEM_LIMIT, None), (8000, ITEM_LIMIT, None, 500, 20),
           (8000, ITEM_LIMIT, None, 500, 5), (2000, 1000, None, 300, 0), (1000, 300, None, 0, 0),
           (0, 80, None, 0, 0), (0, 0, 0, 0, 0)]


def build(result, reason, review, cells, index, head, l1_text):
    footer = f"_Triggered by commit `{head}` · workflow: `.github/workflows/pr-review.yml`_"
    files, generated = len(index.get("files", [])), len(index.get("generated", []))

    def compose(summary_limit, blocker_limit, blocker_count, minor_limit, minor_count):
        parts = [MARKER, "## AI Code Review (Claude Code Action)", "",
                 f"_Cells (model): {cells}_",
                 f"_Coverage: {files} per-file patches; {generated} generated copies left to Codex package validation._",
                 "", BADGES[result], reason, ""]
        if l1_text is not None:
            parts += ["## L1 pre-check", "", "The model review did not run.", "",
                      "\n".join("    " + line for line in l1_text.splitlines()[:200]), ""]
        if review is not None:
            summary = flat(review.get("summary", ""), summary_limit) if summary_limit else \
                "_Omitted for length._"
            parts += ["## Summary", summary, "", "## Issues",
                      section("CRITICAL", review["critical"], blocker_limit, blocker_count),
                      section("MAJOR", review["major"], blocker_limit, blocker_count),
                      section("MINOR", review["minor"], minor_limit, minor_count), ""]
        parts += ["---", footer]
        return "\n".join(parts) + "\n"

    for layout in LAYOUTS:
        body = compose(*layout)
        if len(body.encode()) <= LIMIT:
            break
    return body


def main():
    parser = argparse.ArgumentParser(description="Render the Claude review gate and comment.")
    parser.add_argument("--index", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--model", required=True)
    parser.add_argument("--execution-file")
    parser.add_argument("--l1-output")
    parser.add_argument("--l1-infrastructure", action="store_true",
                        help="L1 failed before its validators started (fetch/archive)")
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
        l1_text = scrub(Path(args.l1_output).read_text(errors="replace")) or "(no precheck output captured)"
        if args.l1_infrastructure:
            result, reason = "error", "L1 infrastructure failed before validation started (fetch/archive)."
        else:
            result, reason = "fail", "L1 validation failed: manifest, version or source-inventory errors."
    elif index.get("head_sha") != head:
        result, reason = "error", "the per-file patch index is missing or names another HEAD"
    else:
        messages = load_messages(args.execution_file) if args.execution_file else []
        final = result_message(messages)
        review, reason = parse(final.get("structured_output"), head, len(index["files"]))
        unread = unread_patches(messages, index["files"]) if review is not None else []
        outcome = os.environ.get("CLAUDE_OUTCOME", "") or "unknown"
        if review is not None and unread:
            review, reason = None, (f"coverage is incomplete: the Read calls did not return every line of "
                                    f"{len(unread)} patches ({flat(', '.join(unread[:20]), 2000)})")
        elif review is not None and (outcome != "success" or final.get("subtype") != "success"
                                     or final.get("is_error") is True):
            review, reason = None, ("the review run did not finish successfully, so its output is not "
                                    f"trusted (result: {flat(final.get('subtype') or 'none', 100)})")
        if review is None:
            result = "error"
            if outcome != "success":
                reason += f" (review step outcome: {flat(outcome, 100)})"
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
