#!/usr/bin/env python3
"""pr-review lens×model matrix configuration — which models sit in the panel.

Mirrors the layered-config pattern from
plugins/co-agent/skills/co-agent/scripts/co_agent_config.py, scoped down to what
pr-review actually needs. Unlike co-agent (which runs on developer machines across many
repos and needs a personal ~/.claude/co-agent.user.json layer), pr-review only runs in
this repo's CI — there is no "current user" to have a personal layer, so this is a
2-layer config, not 3:

  pr-review.defaults.json              (committed, next to this script)      ← base
  <repo>/.claude/pr-review.local.json  (gitignored, this repo only)           ← override

Cells: codex only (provider settings stay in runner config). The former kiro-opus/
kiro-gpt/kiro-glm cells are retired: a stale entry for one of them in either layer is
ignored with a warning. Disabling a cell removes it from the expected roster.
ROLE_REVIEW=1 assigns one specialist per enabled cell; legacy mode retains the lens
matrix.

Usage:
  panel_config.py show [--root DIR]                     # effective config table
  panel_config.py set <cell> enabled <true|false> [--root DIR]
  panel_config.py codex-enabled [--root DIR]             # exit 0 if codex is enabled, 1 if not
Add --root DIR to target a repo other than the cwd, or set $PR_REVIEW_CONFIG_ROOT
(test isolation — same purpose as co-agent's $CO_AGENT_USER_CONFIG).
"""
import sys
import os
import json
import copy

ALL_CELLS = ("codex",)
# Cells that existed in earlier rosters and were retired. Entries for them are dropped
# (with a warning) instead of tripping the unknown-cell check, so an old local override
# cannot break the panel.
RETIRED_CELLS = ("kiro-opus", "kiro-gpt", "kiro-glm")
BOOL_WORDS = ("true", "false", "1", "0", "yes", "no")
# $PR_REVIEW_DEFAULTS_PATH is a test-only override (same purpose as $PR_REVIEW_CONFIG_ROOT)
# -- lets tests point at a temporary broken-defaults fixture without touching the real,
# committed pr-review.defaults.json.
DEFAULTS_PATH = os.environ.get("PR_REVIEW_DEFAULTS_PATH") or os.path.join(
    os.path.dirname(os.path.abspath(__file__)), "pr-review.defaults.json"
)


class ConfigError(Exception):
    """Local override file exists but is unreadable, invalid JSON, or the wrong shape."""


def resolve_root(root_arg):
    return root_arg or os.environ.get("PR_REVIEW_CONFIG_ROOT") or os.getcwd()


def local_path(root):
    return os.path.join(root, ".claude", "pr-review.local.json")


def load_defaults():
    with open(DEFAULTS_PATH, encoding="utf-8") as f:
        d = json.load(f)
    d.pop("_comment", None)
    return d


def deep_merge(base, over):
    out = copy.deepcopy(base)
    for k, v in over.items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = deep_merge(out[k], v)
        else:
            out[k] = v
    return out


def drop_retired_cells(cfg, source):
    """Remove entries for retired cells from cfg["panel"] in place, warning once per entry.
    A non-dict `panel` is left for validate_shape() to reject."""
    panel = cfg.get("panel") if isinstance(cfg, dict) else None
    if not isinstance(panel, dict):
        return cfg
    for cell in RETIRED_CELLS:
        if cell in panel:
            del panel[cell]
            print(f"⚠️  {source}: panel.{cell} is a retired cell and is ignored", file=sys.stderr)
    return cfg


def validate_shape(cfg):
    """Raise AttributeError if `cfg["panel"]` (or any per-cell entry) is the wrong shape, or
    if a value inside it is the wrong type/invalid. deep_merge happily assigns a wrong-shape
    or wrong-type value (e.g. override == {"panel": "x"}, or {"enabled": "false"} — a JSON
    *string*, truthy in Python, silently defeating the disable) without erroring itself; the
    failure would otherwise only show up later, downstream, in a caller's `.get()`/truthiness
    check. Surfacing every check here, right after the merge, is what lets
    `effective(strict=True)` catch all of it in one place instead of every consumer needing
    its own defensive re-check (18th review MAJOR L3-1/L4-2 — valid-JSON wrong-type values
    were fail-open even though malformed JSON was already fail-closed)."""
    # Same fail-open family as the cell/key typo checks below, one level higher: a
    # top-level typo (e.g. "panle" for "panel") merges in as a brand-new key nobody reads,
    # leaving the correctly-spelled "panel" untouched at its defaults (20th review MAJOR-1).
    unknown_top = set(cfg) - {"panel"}
    if unknown_top:
        raise AttributeError(f"unknown top-level key(s): {sorted(unknown_top)}")
    panel = cfg.get("panel")
    if not isinstance(panel, dict):
        raise AttributeError(f"'panel' must be an object, got {type(panel).__name__}")
    # A known cell missing entirely (e.g. its line deleted while hand-editing
    # defaults.json -- the most natural typo for "remove one flaky model") is invisible to
    # every check below, since they all iterate `panel.items()`; an absent cell would read
    # as enabled-by-default downstream instead of failing closed (22nd review MAJOR -- the
    # silent-coverage-shrink family, this time via a missing *entry* rather than a wrong
    # name/value/root).
    missing = set(ALL_CELLS) - set(panel)
    if missing:
        raise AttributeError(f"panel is missing known cell(s): {sorted(missing)}")
    for cell, val in panel.items():
        # A typo'd cell name (e.g. "codx" for "codex") or key (e.g. "enabeld" for
        # "enabled") merges in as a brand-new, never-consulted key — every consumer reads
        # the *correct* name, still at its default, so the override is a silent no-op. An
        # operator who hand-edited this believing they'd disabled a cell for a sensitive
        # diff would have that diff still sent to the "disabled" model (19th review MAJOR
        # -- same fail-open family as the enabled/model type checks below, just one level
        # up: catching a wrong *name* instead of a wrong *value*).
        if cell not in ALL_CELLS:
            raise AttributeError(f"panel.{cell} is not a known cell (expected one of {ALL_CELLS})")
        if not isinstance(val, dict):
            raise AttributeError(f"panel.{cell} must be an object, got {type(val).__name__}")
        unknown_keys = set(val) - {"enabled", "model"}
        if unknown_keys:
            raise AttributeError(f"panel.{cell} has unknown key(s): {sorted(unknown_keys)}")
        if "enabled" in val and not isinstance(val["enabled"], bool):
            raise AttributeError(
                f"panel.{cell}.enabled must be a JSON boolean, got {val['enabled']!r}"
            )


def effective(root, strict=False):
    """Load defaults + local override. `strict=True` raises ConfigError instead of
    warning-and-falling-back on a malformed/wrong-shape override — this file doubles as
    the documented mechanism for disabling a reviewer on a sensitive diff, so silently
    ignoring a broken override (e.g. a JSON typo) would silently undo that security control.
    The codex-enabled path that run-panel.sh actually consumes uses strict=True;
    show/set stay lenient (warn-and-fall-back) since they're operator-facing inspection/
    repair tools, not the gate itself.

    defaults.json itself is validated unconditionally (not gated by `strict`) — it's the
    committed file ("Configuration and bounds" in docs/ci-pr-review.md, the path that takes
    effect in CI, since the gitignored local override never survives a real run there). If
    it's ever wrong-shape/wrong-type, that's a repo-integrity bug, not a runtime override
    problem, and there's no sensible "ignore and fall back to defaults" recovery when
    defaults itself is what's broken — every caller should fail loud (21st review MAJOR
    L3-1: the local-override path was already fail-closed on this since round 18, but
    defaults.json's own values were never checked at all)."""
    cfg = drop_retired_cells(load_defaults(), DEFAULTS_PATH)
    try:
        validate_shape(cfg)
    except AttributeError as e:
        raise ConfigError(f"{DEFAULTS_PATH}: wrong-shape/wrong-type defaults ({e})") from e
    lp = local_path(root)
    if os.path.isfile(lp):
        try:
            with open(lp, encoding="utf-8") as f:
                override = json.load(f)
        except (json.JSONDecodeError, OSError) as e:
            if strict:
                raise ConfigError(f"{lp}: malformed override ({e})") from e
            print(f"⚠️  {lp}: malformed override ignored ({e})", file=sys.stderr)
            return cfg
        try:
            cfg = deep_merge(cfg, override)
            drop_retired_cells(cfg, lp)
            validate_shape(cfg)
        except AttributeError as e:
            # e.g. override is a top-level list (deep_merge's .items() itself fails), or
            # override == {"panel": "x"} (deep_merge assigns it fine — non-dict `v` just
            # overwrites the key — and it's validate_shape() that catches it here).
            if strict:
                raise ConfigError(f"{lp}: wrong-shape override ({e})") from e
            print(f"⚠️  {lp}: wrong-shape override ignored ({e})", file=sys.stderr)
            return drop_retired_cells(load_defaults(), DEFAULTS_PATH)
    return cfg


def cmd_show(root):
    cfg = effective(root)
    print(f"  {'cell':10} {'enabled':8} model")
    for cell in ALL_CELLS:
        p = cfg["panel"].get(cell, {})
        model = p.get("model") or "n/a"
        print(f"  {cell:10} {str(p.get('enabled', True)):8} {model}")
    return 0


def cmd_set(root, rest):
    if len(rest) == 3 and rest[0] in RETIRED_CELLS:
        print(f"{rest[0]} is a retired cell and cannot be configured", file=sys.stderr)
        return 2
    if len(rest) != 3 or rest[0] not in ALL_CELLS:
        print(f"usage: set <{'|'.join(ALL_CELLS)}> <enabled|model> <value>", file=sys.stderr)
        return 2
    cell, key, val = rest
    lp = local_path(root)
    os.makedirs(os.path.dirname(lp), exist_ok=True)
    local = {}
    if os.path.isfile(lp):
        try:
            with open(lp, encoding="utf-8") as f:
                local = json.load(f)
            if not isinstance(local, dict) or not isinstance(local.get("panel", {}), dict) \
                    or not isinstance(local.get("panel", {}).get(cell, {}), dict):
                raise AttributeError("top level, 'panel', and panel.<cell> must all be objects")
        except (json.JSONDecodeError, OSError, AttributeError) as e:
            # `set` is how an operator FIXES a broken override — refusing to start from
            # a clean slate here would leave them unable to repair it. Warn, don't crash,
            # like effective()'s non-strict path.
            print(f"⚠️  {lp}: unreadable/wrong-shape override replaced ({e})", file=sys.stderr)
            local = {}
    local.setdefault("panel", {}).setdefault(cell, {})

    if key == "enabled":
        if val.lower() not in BOOL_WORDS:
            print("enabled must be true/false", file=sys.stderr)
            return 2
        local["panel"][cell]["enabled"] = val.lower() in ("true", "1", "yes")
    elif key == "model":
        print("codex has no model knob — provider settings remain in runner config", file=sys.stderr)
        return 2
    else:
        print(f"unknown key '{key}' — use enabled|model", file=sys.stderr)
        return 2

    with open(lp, "w", encoding="utf-8") as f:
        json.dump(local, f, indent=2)
        f.write("\n")
    return cmd_show(root)


def cmd_codex_enabled(root):
    # Exit codes: 0 enabled, 1 disabled, 2 config error — kept distinct so run-panel.sh
    # can tell "codex is off on purpose" from "couldn't read the config" (a config error
    # must not be treated like an intentionally disabled cell).
    try:
        cfg = effective(root, strict=True)
    except ConfigError as e:
        print(f"panel_config.py: {e}", file=sys.stderr)
        return 2
    except Exception as e:  # noqa: BLE001 -- anything else (e.g. defaults.json itself broken) must also fail closed.
        print(f"panel_config.py: unexpected error reading config: {e}", file=sys.stderr)
        return 2
    return 0 if cfg["panel"].get("codex", {}).get("enabled", True) else 1


def main(argv):
    root_arg = None
    rest = []
    i = 0
    while i < len(argv):
        if argv[i] == "--root":
            if i + 1 >= len(argv):
                print("--root requires a value", file=sys.stderr)
                return 2
            root_arg = argv[i + 1]
            i += 2
            continue
        rest.append(argv[i])
        i += 1

    root = resolve_root(root_arg)
    # show/set don't call effective(strict=True) themselves (they're the lenient,
    # operator-facing paths), but effective() now validates defaults.json unconditionally
    # regardless of strict -- a broken *defaults* file has no sensible lenient fallback, so
    # it still raises ConfigError. Catch it here once so show/set get the same clean
    # message + exit 1 that codex-enabled already has, instead of a raw
    # traceback.
    try:
        if not rest or rest[0] == "show":
            return cmd_show(root)
        if rest[0] == "set":
            return cmd_set(root, rest[1:])
    except ConfigError as e:
        print(f"panel_config.py: {e}", file=sys.stderr)
        return 1
    if rest[0] == "codex-enabled":
        return cmd_codex_enabled(root)

    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
