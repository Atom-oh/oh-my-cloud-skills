#!/usr/bin/env bash
# Tests for scripts/pr-review/panel_config.py — pr-review panel membership.
# Mirrors tests/structure/test-co-agent-config.sh's style (sourced by run-all.sh; uses the
# harness's exported assert_* helpers — not standalone-runnable, same as that file).

CFG="scripts/pr-review/panel_config.py"
DEF="scripts/pr-review/pr-review.defaults.json"
# Always test against the shipped defaults unless a case sets its own override.
unset PR_REVIEW_DEFAULTS_PATH

assert_file_exists "$CFG" "panel_config.py exists"
assert_file_executable "$CFG" "panel_config.py is executable"
assert_json_valid "$DEF" "pr-review.defaults.json is valid JSON"

R=$(mktemp -d "${TMPDIR:-/tmp}/prreviewcfg.XXXXXX")

# (a) shipped defaults: codex only, enabled
SHOW=$(python3 "$CFG" show --root "$R" 2>&1)
assert_grep_match 'codex +True' "$SHOW" "shipped defaults: codex is enabled"
assert_grep_no_match 'kiro' "$SHOW" "shipped defaults: no Kiro cell is listed"
python3 "$CFG" codex-enabled --root "$R" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "0" "$RC" "codex-enabled exits 0 by default"

# (b) the kiro-cells command is gone
python3 "$CFG" kiro-cells --root "$R" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "2" "$RC" "kiro-cells is no longer a command (usage, exit 2)"

# (c) disabling codex flips codex-enabled's exit code
python3 "$CFG" set codex enabled false --root "$R" >/dev/null 2>&1
python3 "$CFG" codex-enabled --root "$R" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "1" "$RC" "codex-enabled exits 1 after set codex enabled false"

# (d) unknown cell name is rejected
python3 "$CFG" set nope enabled true --root "$R" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "2" "$RC" "set rejects an unknown cell name"

# (e) invalid enabled value is rejected
python3 "$CFG" set codex enabled maybe --root "$R" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "2" "$RC" "set rejects a non-boolean enabled value"

# (f) codex has no model knob
python3 "$CFG" set codex model gpt-5.5 --root "$R" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "2" "$RC" "set codex model is rejected (codex has no model knob)"

# (f2) retired Kiro cells cannot be configured any more
for cell in kiro-opus kiro-gpt kiro-glm; do
  python3 "$CFG" set "$cell" enabled false --root "$R" >/dev/null 2>&1 && RC=0 || RC=$?
  assert_eq "2" "$RC" "set $cell enabled false is rejected (retired cell)"
done
ERR_RETIRED_SET=$(python3 "$CFG" set kiro-opus enabled false --root "$R" 2>&1 >/dev/null || true)
assert_contains "$ERR_RETIRED_SET" "retired cell" "set on a retired cell explains it is retired"

# (g) a malformed local override fails CLOSED on the gate path (codex-enabled) that
# run-panel.sh actually consumes -- a JSON typo silently falling back to "everything
# enabled" would silently defeat the documented disable mechanism. `show`/`set` stay
# lenient (operator-facing repair tools).
R3=$(mktemp -d "${TMPDIR:-/tmp}/prreviewcfg.XXXXXX")
mkdir -p "$R3/.claude"
echo "{not valid json" > "$R3/.claude/pr-review.local.json"
python3 "$CFG" codex-enabled --root "$R3" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "2" "$RC" "codex-enabled fails closed (exit 2, distinct from disabled=1) on a malformed local override"
CELLS_G=$(python3 "$CFG" show --root "$R3" 2>/dev/null)
assert_contains "$CELLS_G" "codex" "show stays lenient on a malformed override (falls back to defaults, doesn't crash)"

# (g2) wrong-shape-but-valid-JSON override (panel isn't an object) also fails closed
R4=$(mktemp -d "${TMPDIR:-/tmp}/prreviewcfg.XXXXXX")
mkdir -p "$R4/.claude"
echo '{"panel": "not-an-object"}' > "$R4/.claude/pr-review.local.json"
python3 "$CFG" codex-enabled --root "$R4" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "2" "$RC" "codex-enabled fails closed on a wrong-shape override (panel isn't an object)"

# (g3) set can still repair a malformed override instead of being locked out by it
python3 "$CFG" set codex enabled false --root "$R3" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "0" "$RC" "set succeeds against a malformed override (repairs it rather than refusing)"
python3 "$CFG" codex-enabled --root "$R3" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "1" "$RC" "set's repair replaced the malformed override -- codex-enabled now reads it (disabled)"

# (h) $PR_REVIEW_CONFIG_ROOT env is honored when --root is omitted
PR_REVIEW_CONFIG_ROOT="$R" python3 "$CFG" codex-enabled >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "1" "$RC" "\$PR_REVIEW_CONFIG_ROOT is honored when --root is omitted (codex disabled in \$R)"

# (i) a JSON string "false" (not boolean) must fail closed, not stay enabled
R5=$(mktemp -d "${TMPDIR:-/tmp}/prreviewcfg.XXXXXX")
mkdir -p "$R5/.claude"
echo '{"panel": {"codex": {"enabled": "false"}}}' > "$R5/.claude/pr-review.local.json"
python3 "$CFG" codex-enabled --root "$R5" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "2" "$RC" "codex-enabled fails closed when enabled is a JSON string instead of a boolean"

# (j) a typo'd cell name merges in as a never-read key, a silent no-op -- must fail closed
R7=$(mktemp -d "${TMPDIR:-/tmp}/prreviewcfg.XXXXXX")
mkdir -p "$R7/.claude"
echo '{"panel": {"codx": {"enabled": false}}}' > "$R7/.claude/pr-review.local.json"
python3 "$CFG" codex-enabled --root "$R7" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "2" "$RC" "codex-enabled fails closed on a typo'd/unknown cell name"

# (k) a typo'd key within a known cell fails closed
R8=$(mktemp -d "${TMPDIR:-/tmp}/prreviewcfg.XXXXXX")
mkdir -p "$R8/.claude"
echo '{"panel": {"codex": {"enabeld": false}}}' > "$R8/.claude/pr-review.local.json"
python3 "$CFG" codex-enabled --root "$R8" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "2" "$RC" "codex-enabled fails closed on a typo'd/unknown key within a known cell"

# (l) a typo'd top-level key fails closed
R9=$(mktemp -d "${TMPDIR:-/tmp}/prreviewcfg.XXXXXX")
mkdir -p "$R9/.claude"
echo '{"panle": {"codex": {"enabled": false}}}' > "$R9/.claude/pr-review.local.json"
python3 "$CFG" codex-enabled --root "$R9" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "2" "$RC" "codex-enabled fails closed on a typo'd/unknown top-level key"

# (m) defaults.json itself is validated: a wrong-type value fails closed with no local override
BROKEN_DEFAULTS=$(mktemp "${TMPDIR:-/tmp}/prreview-defaults.XXXXXX.json")
cat > "$BROKEN_DEFAULTS" <<'EOF'
{
  "panel": {
    "codex": { "enabled": "false" }
  }
}
EOF
R10=$(mktemp -d "${TMPDIR:-/tmp}/prreviewcfg.XXXXXX")
PR_REVIEW_DEFAULTS_PATH="$BROKEN_DEFAULTS" python3 "$CFG" codex-enabled --root "$R10" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "2" "$RC" "codex-enabled fails closed when defaults.json itself has a wrong-type value"
PR_REVIEW_DEFAULTS_PATH="$BROKEN_DEFAULTS" python3 "$CFG" show --root "$R10" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "1" "$RC" "show also fails closed (clean message, not a raw traceback) on broken defaults.json"
rm -rf "$BROKEN_DEFAULTS" "$R10"

# (n) a known cell missing entirely from defaults.json fails closed
MISSING_CELL_DEFAULTS=$(mktemp "${TMPDIR:-/tmp}/prreview-defaults.XXXXXX.json")
echo '{"panel": {}}' > "$MISSING_CELL_DEFAULTS"
R11=$(mktemp -d "${TMPDIR:-/tmp}/prreviewcfg.XXXXXX")
PR_REVIEW_DEFAULTS_PATH="$MISSING_CELL_DEFAULTS" python3 "$CFG" codex-enabled --root "$R11" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "2" "$RC" "codex-enabled fails closed when codex is missing entirely from defaults.json"
rm -rf "$MISSING_CELL_DEFAULTS" "$R11"

# (o) a stale retired-cell (Kiro) entry in the local override is ignored with a warning,
# never a crash, and does not alter codex's state.
R12=$(mktemp -d "${TMPDIR:-/tmp}/prreviewcfg.XXXXXX")
mkdir -p "$R12/.claude"
cat > "$R12/.claude/pr-review.local.json" <<'EOF'
{"panel": {"kiro-opus": {"enabled": true, "model": "claude-opus-5.5"},
           "kiro-gpt": {"enabled": false},
           "kiro-glm": {"enabled": true, "model": ""}}}
EOF
ERR_O=$(python3 "$CFG" codex-enabled --root "$R12" 2>&1 >/dev/null); python3 "$CFG" codex-enabled --root "$R12" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "0" "$RC" "codex-enabled ignores stale retired-cell entries (still enabled, no crash)"
for cell in kiro-opus kiro-gpt kiro-glm; do
  assert_contains "$ERR_O" "panel.$cell is a retired cell and is ignored" "stale $cell entry produces a 'retired cell' warning"
done
SHOW_O=$(python3 "$CFG" show --root "$R12" 2>/dev/null); RC=$?
assert_eq "0" "$RC" "show tolerates stale retired-cell entries"
assert_grep_no_match 'kiro' "$SHOW_O" "show does not list retired cells"
# a stale entry combined with a real override still honors the real override
echo '{"panel": {"kiro-opus": {"enabled": true}, "codex": {"enabled": false}}}' > "$R12/.claude/pr-review.local.json"
python3 "$CFG" codex-enabled --root "$R12" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "1" "$RC" "a stale retired-cell entry does not mask a real codex disable"
# a retired cell alongside a genuine typo still fails closed
echo '{"panel": {"kiro-opus": {"enabled": true}, "codx": {"enabled": false}}}' > "$R12/.claude/pr-review.local.json"
python3 "$CFG" codex-enabled --root "$R12" >/dev/null 2>&1 && RC=0 || RC=$?
assert_eq "2" "$RC" "a retired cell next to a real typo still fails closed"

rm -rf "$R" "$R3" "$R4" "$R5" "$R7" "$R8" "$R9" "$R12"
