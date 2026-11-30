#!/usr/bin/env bash
# Fan out configured cells across supplied prompts; production uses one FULL prompt.
# Codex receives the prompt as an argument and the diff on stdin.
# Each cell has a shared total deadline, bounded retries and isolated output.
set -uo pipefail
DIFF="$(realpath "$1" 2>/dev/null)" \
  || { echo "run-panel.sh: realpath failed to resolve diff path: $1" >&2; exit 1; }
LENSES_DIR="$2"; WORK="$3"
# Guard roots before removal/path construction and reject a silent empty prompt set.
[ -n "$LENSES_DIR" ] || { echo "run-panel.sh: lenses_dir (\$2) must not be empty" >&2; exit 1; }
[ -n "$WORK" ] || { echo "run-panel.sh: workdir (\$3) must not be empty" >&2; exit 1; }
# Cell commands change cwd: normalize work paths and fail if preparation fails.
mkdir -p "$WORK" || { echo "run-panel.sh: failed to create workdir: $WORK" >&2; exit 1; }
WORK="$(realpath "$WORK")" \
  || { echo "run-panel.sh: realpath failed to resolve workdir: $WORK" >&2; exit 1; }
T="${PANEL_TIMEOUT:-300}"
RETRIES="${PANEL_RETRIES:-3}"
CELL_BUDGET_MAX=2147483647
for budget_value in "$T" "$RETRIES"; do
  [[ "$budget_value" =~ ^[1-9][0-9]{0,9}$ ]] && [ "$budget_value" -le "$CELL_BUDGET_MAX" ] \
    || { echo "run-panel.sh: budget values PANEL_TIMEOUT/PANEL_RETRIES must be integers in 1..2147483647 without leading zeros" >&2; exit 1; }
done
[ "$T" -le "$((CELL_BUDGET_MAX / RETRIES))" ] \
  || { echo "run-panel.sh: total cell budget exceeds 2147483647 seconds" >&2; exit 1; }
CELL_BUDGET=$((T * RETRIES))
DIR="$(cd "$(dirname "$0")" && pwd)"; . "$DIR/lib.sh"
FORMAT_INSTRUCTIONS="$(python3 "$(review_format_path)" instructions)" || exit 1
ensure_slots "$WORK"
SLOT="$WORK/slot"; RESP="$WORK/responded.txt"; : > "$RESP"
rm -f "$WORK/provider-failure.flag"
: > "$WORK/expected.txt" || exit 1
# Reusing a workdir must not carry old coverage/truncation evidence into a new run.
rm -f "$WORK/coverage-severe.flag"
# Load the validated configured roster, not a hardcoded model list. A configuration
# error is not an intentionally disabled cell; check subprocess status explicitly.
CFG="$DIR/panel_config.py"
# Anchor configuration at this repository, with the documented test override.
# An arbitrary caller cwd must not silently ignore .claude/pr-review.local.json.
REPO_ROOT="${PR_REVIEW_CONFIG_ROOT:-$DIR/../..}"
# Configuration status: 0 enabled, 1 disabled, other values are errors.
python3 "$CFG" codex-enabled --root "$REPO_ROOT"; CODEX_RC=$?
case "$CODEX_RC" in
  0) CODEX_ENABLED=1 ;;
  1) CODEX_ENABLED=0 ;;
  *) echo "run-panel.sh: panel_config.py codex-enabled failed (exit $CODEX_RC; malformed/wrong-shape config?) — refusing to run" >&2
     exit 1 ;;
esac

# Expected tags come from enabled cells. Reject an empty roster.
ALL_TAGS=()
[ "$CODEX_ENABLED" = 1 ] && ALL_TAGS+=(codex)
if [ "${#ALL_TAGS[@]}" -eq 0 ]; then
  echo "run-panel.sh: panel has zero enabled cells (codex disabled) — refusing an empty-panel PASS" >&2
  exit 1
fi

shopt -s nullglob
LENS_FILES=("$LENSES_DIR"/*.txt)
shopt -u nullglob
if [ "${#LENS_FILES[@]}" -eq 0 ]; then
  echo "run-panel.sh: no *.txt lens files found in $LENSES_DIR" >&2
  exit 1
fi
if [ "${ROLE_REVIEW:-0}" = 1 ]; then
  if [ "${#LENS_FILES[@]}" -ne 1 ] || [ "$(basename "${LENS_FILES[0]}")" != FULL.txt ]; then
    echo "Specialist mode requires exactly one complete FULL prompt, not a repeated lens matrix." >&2
    exit 1
  fi
  python3 "$DIR/specialist_roles.py" manifest "$CODEX_ENABLED" > "$WORK/role-assignments.json" || exit 1
  if ! python3 "$DIR/specialist_roles.py" gate "$DIFF" "$WORK/role-assignments.json" \
      2> "$WORK/role-coverage-error.txt"; then
    : > "$WORK/coverage-severe.flag"
  fi
fi
for lens_file in "${LENS_FILES[@]}"; do
  for tag in "${ALL_TAGS[@]}"; do
    printf '%s/%s\n' "$tag" "$(basename "$lens_file" .txt)"
  done
done > "$WORK/expected.txt" || exit 1

# Each cell shares the former worst-case budget across at most RETRIES attempts.
# Read Bash SECONDS without resetting it; never launch timeout with zero seconds.
#   try_panel <slot> <err> <launcher> <args...>
# Reject terminal provider diagnostics before accepting a plausible reply.
try_panel() {
  local slot="$1" err="$2" launcher="$3"; shift 3
  local a remaining rc=1 deadline=$((SECONDS + CELL_BUDGET))
  for ((a=1; a<=RETRIES; a++)); do
    remaining=$((deadline - SECONDS))
    if [ "$remaining" -le 0 ]; then
      rc=124
      echo "[timeout] $(basename "$slot" .md) exhausted ${CELL_BUDGET}s cell budget" >&2
      break
    fi
    [ "$a" -gt 1 ] && echo "[retry $((a - 1))/$RETRIES] $(basename "$slot" .md)" >&2
    "$launcher" "$remaining" "$@" > "$slot" 2>"$err" < "$DIFF" && rc=0 || rc=$?
    local diagnostic
    diagnostic="$(provider_diagnostic "$err")" || diagnostic=$'diagnostic_read_error\tDiagnostic parser failed'
    if [ -n "$diagnostic" ]; then
      : > "$slot"; rc=1
      if provider_diagnostic_terminal "$diagnostic"; then
        printf '%s\n' "$diagnostic" | scrub_secrets > "$slot.provider-failure"
        cp "$slot.provider-failure" "$WORK/provider-failure.flag"
        : > "$WORK/coverage-severe.flag"
        break
      fi
    fi
    if [ -s "$slot" ] && [ "$rc" -eq 0 ]; then
      if accept_review_slot "$slot"; then break; fi
      rc=1
    fi
  done
  echo "$rc" > "$slot.rc"
}

launch_codex() {
  local limit="$1"; shift
  timeout --kill-after=5s "$limit" "$@"
}

for lens_file in "${LENS_FILES[@]}"; do
  lens="$(basename "$lens_file" .txt)"
  LENS_PROMPT="$(cat "$lens_file")"
  CODEX_PROMPT="$LENS_PROMPT"
  if [ "${ROLE_REVIEW:-0}" = 1 ] && [ "$CODEX_ENABLED" = 1 ]; then
    CODEX_PROMPT="$(python3 "$DIR/specialist_roles.py" prompt codex "$lens_file")" || exit 1
  fi
  CODEX_PROMPT+=$'\n\n'"$FORMAT_INSTRUCTIONS"

  # Codex uses the runner configuration.
  if [ "$CODEX_ENABLED" = 1 ] && command -v codex >/dev/null 2>&1; then
    ( try_panel "$SLOT/codex-$lens.md" "$SLOT/codex-$lens.err" \
        launch_codex codex exec -s read-only --skip-git-repo-check "$CODEX_PROMPT" ) &
  else echo "[skip] codex/$lens (disabled or binary absent)" >&2; : > "$SLOT/codex-$lens.md"; fi
done

wait

# Reuse the expected tags already computed from validated configuration.

# Aggregate the same cell/prompt pairs used for dispatch.
for lens_file in "${LENS_FILES[@]}"; do
  lens="$(basename "$lens_file" .txt)"
  [ "$CODEX_ENABLED" = 1 ] && record_result "$SLOT/codex-$lens.md" "codex/$lens" "$RESP"
done
echo "Panel responded ($(wc -l < "$RESP") / $(( ${#ALL_TAGS[@]} * ${#LENS_FILES[@]} )) cells): $(tr '\n' ' ' < "$RESP")"
if [ "${ROLE_REVIEW:-0}" = 1 ] && ! cmp -s <(LC_ALL=C sort "$WORK/expected.txt") <(LC_ALL=C sort "$RESP"); then
  echo "Required specialist coverage is incomplete." >> "$WORK/role-coverage-error.txt"
  : > "$WORK/coverage-severe.flag"
fi

# Record failed coverage. The semantic gate also checks every expected cell/prompt.
: > "$WORK/degraded-models.txt"
for model_tag in "${ALL_TAGS[@]}"; do
  # grep prints 0 and exits 1 on no match; do not append a second fallback zero.
  row_count="$(grep -c "^${model_tag}/" "$RESP" 2>/dev/null)"
  if [ "${row_count:-0}" -eq 0 ]; then
    echo "::warning::model '$model_tag' produced zero responses across all ${#LENS_FILES[@]} lenses — coverage degraded" >&2
    echo "$model_tag" >> "$WORK/degraded-models.txt"
  fi
done

# Record loss of independent reviewer coverage; the semantic gate rejects it.
# Codex is the only reviewer vendor, so its loss leaves no cross-vendor check.
CODEX_DEAD=0
if [ "$CODEX_ENABLED" = 1 ] && grep -qx "codex" "$WORK/degraded-models.txt" 2>/dev/null; then
  CODEX_DEAD=1
fi
if [ "$CODEX_DEAD" = 1 ]; then
  echo "::error::coverage collapsed to ≤1 vendor (codex dead=$CODEX_DEAD) — no cross-vendor check remains; synthesize.sh surfaces this as a banner (ADR-016: no longer forces VERDICT)" >&2
  : > "$WORK/coverage-severe.flag"
fi

# Expose only scrubbed bounded diagnostics for empty slots.
for e in "$SLOT"/*.err; do
  [ -s "$e" ] || continue
  b="$(basename "$e" .err)"
  [ -s "$SLOT/$b.md" ] && continue   # A successful response needs no failure diagnostic.
  echo "--- [$b] skipped; stderr (last 25 lines, scrubbed) ---" >&2
  tail -25 "$e" | scrub_secrets >&2
done
