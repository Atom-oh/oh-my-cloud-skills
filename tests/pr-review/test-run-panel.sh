#!/usr/bin/env bash
# Unit tests for run-panel.sh (lens x model matrix; Codex is the only reviewer cell).
# Supports the harness (sourced by run-all.sh) and standalone use. Real CLIs are replaced
# by PATH stubs to cover: (a) full response (b) one lens failing (c) all cells failing
# (d) no lens files (e) codex disabled via config (f) coverage collapse when codex is dead
# (h) skip-diagnostic stderr is scrubbed (i) realpath failure fails fast (j) a reused
# $WORK does not carry stale flags/slots (k) empty-argument guards (l) relative workdir
# (m) stale retired-cell config is ignored (n) malformed config fails closed (p) repo-root
# override is honored from another cwd (r) exit status counts (t) no arithmetic noise
# (u) shipped defaults.
# Note: the harness sources this file under set -euo pipefail, so every path that can
# exit non-zero is wrapped in `if` — a bare call would abort the whole suite early.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$(cd "$HERE/../../scripts/pr-review" && pwd)/run-panel.sh"
# The shipped defaults (codex only) are the roster under test.
unset PR_REVIEW_DEFAULTS_PATH

# Standalone runs lack the harness's pass/fail: define fallbacks and track the exit code.
if ! declare -F pass >/dev/null 2>&1; then
  _t_fail=0
  pass() { echo "  OK $1"; }
  fail() { echo "  FAIL $1 -> ${2:-}"; _t_fail=1; }
fi

mkfake() { # $1 binname, $2 exitcode, $3 marker. On success echo marker + stdin (the diff)
  cat > "$BIN/$1" <<EOF
#!/usr/bin/env bash
if [ "$2" -eq 0 ]; then echo "$3"; cat; else exit $2; fi
EOF
  chmod +x "$BIN/$1"
}
mkfake_args() { # like mkfake but also echoes ARGV, so the prompt (lens text) is observable
  cat > "$BIN/$1" <<EOF
#!/usr/bin/env bash
if [ "$2" -eq 0 ]; then echo "$3"; for a in "\$@"; do printf '%s\n' "\$a"; done; cat; else exit $2; fi
EOF
  chmod +x "$BIN/$1"
}
# 2 lenses (L2/L3) x codex = 2 cells — enough to catch matrix regressions.
setup() { WORK=$(mktemp -d); BIN=$(mktemp -d); export PATH="$BIN:$PATH"
  echo "diff --git a b" > "$WORK/diff.txt"
  mkdir -p "$WORK/lenses"
  echo "review L2 only" > "$WORK/lenses/L2.txt"
  echo "review L3 only" > "$WORK/lenses/L3.txt"; }

# (a) Full response: 2 lenses x codex = 2 cells. Codex receives the diff on stdin and its
# own lens prompt in argv (no cross-lens leak).
setup; mkfake_args codex 0 "codex-finding"
if ! "$SCRIPT" "$WORK/diff.txt" "$WORK/lenses" "$WORK" >/dev/null 2>&1; then
  fail "run-panel (a) script exits 0 on a normal run" "exited non-zero"
fi
allok=1; diffok=1; lensok=1
for lens in L2 L3; do
  [ -s "$WORK/slot/codex-$lens.md" ] || allok=0
  grep -q "diff --git" "$WORK/slot/codex-$lens.md" 2>/dev/null || diffok=0
  grep -q "review $lens only" "$WORK/slot/codex-$lens.md" 2>/dev/null || lensok=0
done
[ "$allok" = 1 ] && pass "run-panel (a) both cells filled (2 lenses x codex)" \
  || fail "run-panel (a) both cells filled (2 lenses x codex)" "a cell is empty"
[ "$diffok" = 1 ] && pass "run-panel (a) codex receives diff via stdin" \
  || fail "run-panel (a) codex receives diff via stdin" "codex cell missing diff content"
[ "$lensok" = 1 ] && pass "run-panel (a) each cell got its own lens prompt (no cross-lens leak)" \
  || fail "run-panel (a) each cell got its own lens prompt (no cross-lens leak)" "lens prompt mismatch"
[ "$(wc -l < "$WORK/responded.txt" 2>/dev/null || echo 0)" = 2 ] \
  && pass "run-panel (a) responded=2" || fail "run-panel (a) responded=2" "responded != 2"
if cmp -s <(sort "$WORK/expected.txt") <(sort "$WORK/responded.txt"); then
  pass "run-panel records the complete configured cell matrix for semantic gating"
else
  fail "run-panel records the complete configured cell matrix for semantic gating"
fi
[ -f "$WORK/coverage-severe.flag" ] \
  && fail "run-panel (a) healthy run leaves coverage-severe.flag unset" "flag set" \
  || pass "run-panel (a) healthy run leaves coverage-severe.flag unset"

# (b) Codex fails for one lens only: the other lens still responds, the model is not
# marked degraded (it answered at least once) and coverage is not collapsed. The missing
# cell is caught by the semantic gate via expected.txt vs responded.txt.
setup
cat > "$BIN/codex" <<'EOF'
#!/usr/bin/env bash
if printf '%s\n' "$@" | grep -q "review L3 only"; then exit 1; fi
echo "codex-finding"; cat
EOF
chmod +x "$BIN/codex"
if ! "$SCRIPT" "$WORK/diff.txt" "$WORK/lenses" "$WORK" >/dev/null 2>&1; then
  fail "run-panel (b) script exits 0 even when one cell fails" "exited non-zero"
fi
# (grep -c prints 0 on no match and exits 1; do not append a fallback or it becomes "0\n0".)
[ "$(grep -c '^codex/' "$WORK/responded.txt" 2>/dev/null)" = 1 ] \
  && pass "run-panel (b) codex responded for the healthy lens only" || fail "run-panel (b) codex responded for the healthy lens only" "unexpected responded.txt"
grep -qx "codex/L3" "$WORK/expected.txt" && ! grep -qx "codex/L3" "$WORK/responded.txt" \
  && pass "run-panel (b) the failed cell stays expected but not responded" \
  || fail "run-panel (b) the failed cell stays expected but not responded" "expected/responded mismatch"
[ -s "$WORK/degraded-models.txt" ] \
  && fail "run-panel (b) a partially responding model is not listed as degraded" "$(cat "$WORK/degraded-models.txt")" \
  || pass "run-panel (b) a partially responding model is not listed as degraded"
[ -f "$WORK/coverage-severe.flag" ] \
  && fail "run-panel (b) coverage-severe.flag is NOT set while codex still answers some lens" "flag set" \
  || pass "run-panel (b) coverage-severe.flag is NOT set while codex still answers some lens"

# (c) All cells fail -> responded must be empty.
setup; mkfake codex 1 ""
if ! "$SCRIPT" "$WORK/diff.txt" "$WORK/lenses" "$WORK" >/dev/null 2>&1; then
  fail "run-panel (c) script exits 0 even when all models fail" "exited non-zero"
fi
{ [ -f "$WORK/responded.txt" ] && [ ! -s "$WORK/responded.txt" ]; } \
  && pass "run-panel (c) responded empty" || fail "run-panel (c) responded empty" "responded not empty"

# (d) A lenses_dir without *.txt fails fast (explicit failure, not a zero-size matrix).
setup; rm -f "$WORK/lenses"/*.txt; mkfake codex 0 "codex-finding"
if "$SCRIPT" "$WORK/diff.txt" "$WORK/lenses" "$WORK" >/dev/null 2>&1; then
  fail "run-panel (d) empty lenses_dir fails fast" "should have exited non-zero"
else
  pass "run-panel (d) empty lenses_dir fails fast"
fi

# (e) Disabling codex leaves a zero-cell panel: refuse instead of passing with no review.
setup; mkfake codex 0 "codex-finding"
CFG_ROOT=$(mktemp -d)
python3 scripts/pr-review/panel_config.py set codex enabled false --root "$CFG_ROOT" >/dev/null 2>&1
LOG=$(mktemp)
if PR_REVIEW_CONFIG_ROOT="$CFG_ROOT" "$SCRIPT" "$WORK/diff.txt" "$WORK/lenses" "$WORK" >"$LOG" 2>&1; then
  fail "run-panel (e) a panel with every cell disabled is refused" "exited 0"
else
  pass "run-panel (e) a panel with every cell disabled is refused"
fi
grep -q "zero enabled cells" "$LOG" \
  && pass "run-panel (e) the refusal names the empty roster" \
  || fail "run-panel (e) the refusal names the empty roster" "$(cat "$LOG")"
[ -z "$(ls -A "$WORK/slot" 2>/dev/null)" ] \
  && pass "run-panel (e) no cell ran for the empty roster" \
  || fail "run-panel (e) no cell ran for the empty roster" "slot dir has files"
rm -rf "$CFG_ROOT" "$LOG"

# (f) Coverage collapse: codex is the only reviewer vendor, so when it answers no lens,
# degraded-models.txt records it, a ::warning:: and ::error:: are emitted, and
# coverage-severe.flag is set (synthesize.sh surfaces it to the chair as a banner).
setup; mkfake codex 1 ""
LOG=$(mktemp)
if ! "$SCRIPT" "$WORK/diff.txt" "$WORK/lenses" "$WORK" >"$LOG" 2>&1; then
  fail "run-panel (f) script exits 0 even when a whole model row is empty" "exited non-zero"
fi
[ "$(cat "$WORK/degraded-models.txt" 2>/dev/null)" = "codex" ] \
  && pass "run-panel (f) degraded-models.txt lists codex when it fully fails" \
  || fail "run-panel (f) degraded-models.txt lists codex when it fully fails" "got: $(cat "$WORK/degraded-models.txt" 2>/dev/null)"
grep -q "::warning::model 'codex' produced zero responses" "$LOG" \
  && pass "run-panel (f) emits a ::warning:: for the degraded model" \
  || fail "run-panel (f) emits a ::warning:: for the degraded model" "warning line missing from stderr"
[ -f "$WORK/coverage-severe.flag" ] \
  && pass "run-panel (f) coverage-severe.flag is set when no reviewer vendor survives" \
  || fail "run-panel (f) coverage-severe.flag is set when no reviewer vendor survives" "flag missing"
grep -q "::error::coverage collapsed" "$LOG" \
  && pass "run-panel (f) emits a ::error:: for the severe collapse" \
  || fail "run-panel (f) emits a ::error:: for the severe collapse" "error line missing from stderr"
rm -f "$LOG"

# (r) record_result must also check the exit status: a non-zero exit with non-empty stdout
# (usage/error text) must not be counted as a response.
setup
cat > "$BIN/codex" <<'EOF'
#!/usr/bin/env bash
echo "looks-like-a-finding-but-the-command-actually-failed"
exit 3
EOF
chmod +x "$BIN/codex"
if ! "$SCRIPT" "$WORK/diff.txt" "$WORK/lenses" "$WORK" >/dev/null 2>&1; then
  fail "run-panel (r) script exits 0 when codex exits non-zero with non-empty stdout" "exited non-zero"
fi
grep -qx "codex" "$WORK/degraded-models.txt" 2>/dev/null \
  && pass "run-panel (r) a non-zero exit with non-empty stdout is NOT counted as responded" \
  || fail "run-panel (r) a non-zero exit with non-empty stdout is NOT counted as responded" "codex missing from degraded-models.txt — non-zero exit was miscounted as a response"
grep -q "^codex/" "$WORK/responded.txt" 2>/dev/null \
  && fail "run-panel (r) codex is NOT listed in responded.txt despite the non-zero exit" "codex appeared in responded.txt" \
  || pass "run-panel (r) codex is NOT listed in responded.txt despite the non-zero exit"
[ -s "$WORK/slot/codex-L2.md" ] \
  && fail "run-panel (r) the slot is cleared to empty for a failed (non-zero exit) cell" "slot still has content" \
  || pass "run-panel (r) the slot is cleared to empty for a failed (non-zero exit) cell"

# (h) The skip-diagnostic stderr dump must pass through scrub_secrets: a credential-shaped
# value leaking via stderr into the public CI log needs the same defence as stdout.
setup
# Runtime-constructed fixture key (same convention as tests/hooks/test-secret-patterns.sh):
# a literal AKIA + 16 uppercase chars on disk would trip .claude/hooks/secret-scan.sh, so
# the prefix is split from the body. Reword the fixture rather than weaken the scanner.
AWS_FIXTURE_PREFIX="AKIA"
AWS_FIXTURE_KEY="${AWS_FIXTURE_PREFIX}ABCDEFGHIJKLMNOP"
# Unquoted heredoc delimiter so $AWS_FIXTURE_KEY expands as the fake CLI is written.
cat > "$BIN/codex" <<EOF
#!/usr/bin/env bash
echo "error reading file: $AWS_FIXTURE_KEY found in output" >&2
exit 1
EOF
chmod +x "$BIN/codex"
LOG=$(mktemp)
if ! "$SCRIPT" "$WORK/diff.txt" "$WORK/lenses" "$WORK" >"$LOG" 2>&1; then
  fail "run-panel (h) script exits 0 even when a cell's stderr carries a credential" "exited non-zero"
fi
if grep -q "$AWS_FIXTURE_KEY" "$LOG"; then
  fail "run-panel (h) skip-diagnostic stderr dump is scrubbed" "raw AWS key leaked into the runner log"
else
  pass "run-panel (h) skip-diagnostic stderr dump is scrubbed"
fi
grep -q "REDACTED-AWS-KEY" "$LOG" \
  && pass "run-panel (h) redaction marker present in the runner log" \
  || fail "run-panel (h) redaction marker present in the runner log" "marker missing"
rm -f "$LOG"

# (i) realpath failure is fail-fast: realpath accepts a nonexistent file (it only checks
# the parent), so use a path whose parent directory does not exist.
setup
LOG=$(mktemp)
if "$SCRIPT" "$WORK/no-such-dir/diff.txt" "$WORK/lenses" "$WORK" >"$LOG" 2>&1; then
  fail "run-panel (i) a nonexistent diff path fails closed instead of falling back" "exited 0"
else
  pass "run-panel (i) a nonexistent diff path fails closed instead of falling back"
fi
grep -q "realpath failed" "$LOG" \
  && pass "run-panel (i) failure message names the realpath cause" \
  || fail "run-panel (i) failure message names the realpath cause" "$(cat "$LOG")"
rm -f "$LOG"

# (j) A non-ephemeral runner can reuse $WORK: coverage-severe.flag must be reset at start,
# or one severe collapse would poison every later healthy run. Run (severe, then healthy)
# on the same $WORK.
setup; mkfake codex 1 ""
"$SCRIPT" "$WORK/diff.txt" "$WORK/lenses" "$WORK" >/dev/null 2>&1 || true
if [ ! -f "$WORK/coverage-severe.flag" ]; then
  fail "run-panel (j) setup: first run on \$WORK collapses to severe (codex fully down)" "flag not created — check fixture"
fi
mkfake codex 0 "codex-finding"
if ! "$SCRIPT" "$WORK/diff.txt" "$WORK/lenses" "$WORK" >/dev/null 2>&1; then
  fail "run-panel (j) script exits 0 on the reused-workdir rerun" "exited non-zero"
fi
[ -f "$WORK/coverage-severe.flag" ] \
  && fail "run-panel (j) a stale coverage-severe.flag from a prior severe run does not survive a healthy rerun on the same \$WORK" "flag still present" \
  || pass "run-panel (j) a stale coverage-severe.flag from a prior severe run does not survive a healthy rerun on the same \$WORK"

# The slot directory is also reused: an orphaned cell file from an earlier lens layout
# must not leak into synthesize.sh's "$SLOT"/*.md glob (ensure_slots clears it).
mkdir -p "$WORK/slot"
echo "orphaned finding from a lens no longer in this run" > "$WORK/slot/codex-L9.md"
if ! "$SCRIPT" "$WORK/diff.txt" "$WORK/lenses" "$WORK" >/dev/null 2>&1; then
  fail "run-panel (j) script exits 0 with an orphaned slot file present" "exited non-zero"
fi
[ -f "$WORK/slot/codex-L9.md" ] \
  && fail "run-panel (j) an orphaned slot file from a stale \$WORK is cleared before this run's cells are written" "orphaned file survived ensure_slots" \
  || pass "run-panel (j) an orphaned slot file from a stale \$WORK is cleared before this run's cells are written"

# (k) Empty lenses_dir ($2) / workdir ($3) guards: with ensure_slots doing
# `rm -rf "$1/slot"`, an empty $WORK would become `rm -rf /slot`.
setup
LOG=$(mktemp)
if "$SCRIPT" "$WORK/diff.txt" "" "$WORK" >"$LOG" 2>&1; then
  fail "run-panel (k) empty lenses_dir arg (\$2) fails closed" "exited 0 despite empty \$2"
else
  pass "run-panel (k) empty lenses_dir arg (\$2) fails closed"
fi
rm -f "$LOG"

setup
LOG=$(mktemp)
if "$SCRIPT" "$WORK/diff.txt" "$WORK/lenses" "" >"$LOG" 2>&1; then
  fail "run-panel (k) empty workdir arg (\$3) fails closed" "exited 0 despite empty \$3"
else
  pass "run-panel (k) empty workdir arg (\$3) fails closed"
fi
rm -f "$LOG"

# (l) A relative workdir ($3) must be absolutized by the script, like the diff path,
# because cell commands may change cwd.
BASE=$(mktemp -d); mkdir -p "$BASE/lenses"
echo "diff --git a b" > "$BASE/diff.txt"
echo "review L2 only" > "$BASE/lenses/L2.txt"
BIN=$(mktemp -d); export PATH="$BIN:$PATH"
mkfake codex 0 "codex-finding"
if ! ( cd "$BASE" && "$SCRIPT" "diff.txt" "lenses" "relwork" >/dev/null 2>&1 ); then
  fail "run-panel (l) script exits 0 for the relative-workdir run" "exited non-zero"
fi
if [ -s "$BASE/relwork/slot/codex-L2.md" ]; then
  pass "run-panel (l) a relative workdir arg still resolves correctly"
else
  fail "run-panel (l) a relative workdir arg still resolves correctly" \
    "codex cell missing/empty under the resolved relative workdir"
fi
rm -rf "$BASE" "$BIN"

# (m) A stale entry for a retired cell (Kiro) in the local override is ignored with a
# warning: the panel still runs codex and the retired tags never enter the roster.
setup; mkfake codex 0 "codex-finding"
CFG_ROOT=$(mktemp -d); mkdir -p "$CFG_ROOT/.claude"
echo '{"panel": {"kiro-opus": {"enabled": true, "model": "claude-opus-5.5"}, "kiro-glm": {"enabled": false}}}' \
  > "$CFG_ROOT/.claude/pr-review.local.json"
LOG=$(mktemp)
if ! PR_REVIEW_CONFIG_ROOT="$CFG_ROOT" "$SCRIPT" "$WORK/diff.txt" "$WORK/lenses" "$WORK" >"$LOG" 2>&1; then
  fail "run-panel (m) a stale retired-cell override does not break the run" "exited non-zero: $(cat "$LOG")"
else
  pass "run-panel (m) a stale retired-cell override does not break the run"
fi
grep -q "retired cell" "$LOG" \
  && pass "run-panel (m) the stale retired-cell entry is reported as a warning" \
  || fail "run-panel (m) the stale retired-cell entry is reported as a warning" "warning missing"
[ "$(wc -l < "$WORK/responded.txt" 2>/dev/null || echo 0)" = 2 ] \
  && pass "run-panel (m) responded=2 (codex only; retired cell ignored)" \
  || fail "run-panel (m) responded=2 (codex only; retired cell ignored)" "got $(wc -l < "$WORK/responded.txt" 2>/dev/null)"
if [ "$(wc -l < "$WORK/expected.txt")" = 2 ] && ! grep -q 'kiro' "$WORK/expected.txt"; then
  pass "run-panel (m) the retired cell never enters the expected roster"
else
  fail "run-panel (m) the retired cell never enters the expected roster" "$(cat "$WORK/expected.txt")"
fi
rm -rf "$CFG_ROOT" "$LOG"

# (n) When panel_config.py fails closed on a malformed override, run-panel.sh must exit 1
# immediately rather than proceed with an empty roster ("zero reviews but PASS"); no cell
# may have started.
setup; mkfake codex 0 "codex-finding"
CFG_ROOT=$(mktemp -d); mkdir -p "$CFG_ROOT/.claude"
echo "{not valid json" > "$CFG_ROOT/.claude/pr-review.local.json"
LOG=$(mktemp)
if PR_REVIEW_CONFIG_ROOT="$CFG_ROOT" "$SCRIPT" "$WORK/diff.txt" "$WORK/lenses" "$WORK" >"$LOG" 2>&1; then
  fail "run-panel (n) script exits non-zero when panel_config.py fails closed" "exited 0"
else
  pass "run-panel (n) script exits non-zero when panel_config.py fails closed"
fi
[ ! -e "$WORK/slot" ] || [ -z "$(ls -A "$WORK/slot" 2>/dev/null)" ] \
  && pass "run-panel (n) no cells ran at all — not a partial/silent-empty panel" \
  || fail "run-panel (n) no cells ran at all — not a partial/silent-empty panel" "slot dir has files despite config failure"
rm -rf "$CFG_ROOT" "$LOG"

# (p) run-panel.sh must anchor configuration at the repository, not the caller's cwd:
# otherwise the repo-root .claude/pr-review.local.json would be silently ignored when
# invoked from elsewhere. The real file is backed up and restored (trap armed before the
# mutation so an interrupted run cannot leave the test override behind).
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
REAL_LOCAL="$REPO_ROOT/.claude/pr-review.local.json"
REAL_LOCAL_BACKUP=""
if [ -f "$REAL_LOCAL" ]; then
  REAL_LOCAL_BACKUP=$(mktemp)
  cp "$REAL_LOCAL" "$REAL_LOCAL_BACKUP"
fi
_restore_real_local() {
  if [ -n "$REAL_LOCAL_BACKUP" ]; then
    mv "$REAL_LOCAL_BACKUP" "$REAL_LOCAL"
  else
    rm -f "$REAL_LOCAL"
  fi
}
trap _restore_real_local EXIT INT TERM
mkdir -p "$REPO_ROOT/.claude"
echo '{"panel": {"codex": {"enabled": false}}}' > "$REAL_LOCAL"
setup; mkfake codex 0 "codex-finding"
ELSEWHERE=$(mktemp -d)
LOG=$(mktemp)
if ( cd "$ELSEWHERE" && env -u PR_REVIEW_CONFIG_ROOT "$SCRIPT" "$WORK/diff.txt" "$WORK/lenses" "$WORK" >"$LOG" 2>&1 ); then
  fail "run-panel (p) repo-root .claude/pr-review.local.json is honored even when cwd is elsewhere" "panel ran despite the override disabling codex"
else
  grep -q "zero enabled cells" "$LOG" \
    && pass "run-panel (p) repo-root .claude/pr-review.local.json is honored even when cwd is elsewhere" \
    || fail "run-panel (p) repo-root .claude/pr-review.local.json is honored even when cwd is elsewhere" "unexpected failure: $(cat "$LOG")"
fi
_restore_real_local
trap - EXIT INT TERM
rm -rf "$ELSEWHERE" "$LOG"

# (t) Regression guard: no arithmetic-comparison noise on a healthy run (a `|| echo 0`
# fallback after grep -c would yield "0\n0" and an "integer expression expected" error).
setup; mkfake codex 0 "codex-finding"
LOG=$(mktemp)
if ! "$SCRIPT" "$WORK/diff.txt" "$WORK/lenses" "$WORK" >"$LOG" 2>&1; then
  fail "run-panel (t) script exits 0 on a fully healthy run" "exited non-zero"
fi
grep -q "integer expression expected" "$LOG" \
  && fail "run-panel (t) no 'integer expression expected' noise on a healthy run" "$(cat "$LOG")" \
  || pass "run-panel (t) no 'integer expression expected' noise on a healthy run"
rm -f "$LOG"

# (u) The shipped defaults list codex alone: the expected roster has no other tag and a
# healthy run neither degrades nor flags coverage.
setup; mkfake codex 0 "codex-finding"
if "$SCRIPT" "$WORK/diff.txt" "$WORK/lenses" "$WORK" >/dev/null 2>&1; then
  pass "run-panel (u) shipped defaults: the panel exits 0"
else
  fail "run-panel (u) shipped defaults: the panel exits 0" "exited non-zero"
fi
[ "$(grep -c '^codex/' "$WORK/responded.txt" 2>/dev/null)" = 2 ] \
  && pass "run-panel (u) shipped defaults: codex answered for both lenses" \
  || fail "run-panel (u) shipped defaults: codex answered for both lenses" "codex cell(s) missing"
if [ "$(grep -vc '^codex/' "$WORK/expected.txt")" = 0 ]; then
  pass "run-panel (u) shipped defaults: the expected roster lists codex only"
else
  fail "run-panel (u) shipped defaults: the expected roster lists codex only" "$(cat "$WORK/expected.txt")"
fi

# standalone exit code (_t_fail is undefined under the harness, so this is skipped there)
if [ "${_t_fail+set}" = set ]; then
  [ "$_t_fail" = 0 ] && echo "PASS: test-run-panel" || exit 1
fi
