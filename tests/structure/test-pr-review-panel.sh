#!/bin/bash
# Exercise run-panel.sh and synthesize.sh Codex-only panel behavior with local stubs.
# Review-cell retry and transport coverage also lives in tests/pr-review/test-run-panel.sh.
# The failure-mode runbook is docs/runbooks/pr-review-panel.md.
PANEL="scripts/pr-review/run-panel.sh"
SYNTH="scripts/pr-review/synthesize.sh"

assert_bash_syntax "$PANEL" "run-panel.sh valid bash"
assert_bash_syntax "$SYNTH" "synthesize.sh valid bash"
assert_file_exists "docs/runbooks/pr-review-panel.md" "runbook for the panel failure modes exists"

PANEL_SRC=$(grep -v '^\s*#' "$PANEL")
assert_grep_no_match '(?i)kiro' "$PANEL_SRC" "run-panel.sh carries no Kiro handling"
assert_grep_no_match '(?i)kiro' "$(grep -v '^\s*#' "$SYNTH")" "synthesize.sh carries no Kiro banner or notice"
assert_eq "no" "$([ -e scripts/pr-review/agents/pr-review-notools.json ] && echo yes || echo no)" \
    "the Kiro no-tools agent file is gone"
assert_grep_match 'coverage collapsed to ≤1 vendor' "$PANEL_SRC" \
    "run-panel.sh keeps the coverage-collapse diagnostic"

if command -v timeout >/dev/null 2>&1; then
    T_STUB=$(mktemp -d)
    cat > "$T_STUB/codex" <<'EOF'
#!/bin/bash
cat > /dev/null; echo "no findings"
EOF
    chmod +x "$T_STUB/codex"
    mkdir -p "$T_STUB/lenses" && echo "lens" > "$T_STUB/lenses/L2.txt"
    printf 'diff --git a/x b/x\n+x\n' > "$T_STUB/diff.txt"
    run_panel() {
        PATH="$T_STUB:$PATH" PANEL_TIMEOUT=30 PANEL_RETRIES=3 \
            bash "$PANEL" "$T_STUB/diff.txt" "$T_STUB/lenses" "$T_STUB/work" 2>&1 || true
    }

    # A healthy run counts the single Codex cell and leaves no flags.
    PANEL_OUT=$(run_panel)
    assert_grep_match 'Panel responded \(1 / 1 cells\)' "$PANEL_OUT" "healthy Codex cell is counted"
    HEALTHY_FLAGS=$(find "$T_STUB/work" -maxdepth 1 -name '*.flag' | wc -l | tr -d ' ')
    assert_eq "0" "$HEALTHY_FLAGS" "healthy run leaves no flags"
    assert_eq "codex/L2" "$(cat "$T_STUB/work/expected.txt")" "expected roster is the Codex cell only"

    # GitHub Actions runs the same Codex-only roster.
    PANEL_OUT=$(GITHUB_ACTIONS=true run_panel)
    assert_grep_match 'Panel responded \(1 / 1 cells\)' "$PANEL_OUT" "Codex cell runs under GITHUB_ACTIONS"

    # Account-limit exhaustion is terminal: no retry, severe coverage, diagnostic flag.
    cat > "$T_STUB/codex" <<'EOF'
#!/bin/bash
cat > /dev/null
printf 'attempt\n' >> "$0.quota-attempts"
echo "Error: insufficient credits for this request" >&2
exit 0
EOF
    PANEL_OUT=$(run_panel)
    assert_eq "1" "$(wc -l < "$T_STUB/codex.quota-attempts" | tr -d ' ')" "account-limit exhaustion is not retried"
    assert_file_exists "$T_STUB/work/provider-failure.flag" "account-limit exhaustion leaves provider-failure.flag"
    assert_file_exists "$T_STUB/work/coverage-severe.flag" "account-limit exhaustion forces coverage-severe"
    assert_grep_match 'coverage collapsed to ≤1 vendor \(codex dead=1\)' "$PANEL_OUT" \
        "a dead Codex cell reports the coverage collapse"
    assert_grep_match 'Panel responded \(0 / 1 cells\)' "$PANEL_OUT" "discarded response is not counted"

    # A generic service-quota error can be transient; do not classify its type alone.
    cat > "$T_STUB/codex" <<'EOF'
#!/bin/bash
cat > /dev/null
printf 'attempt\n' >> "$0.transient-attempts"
if [ "$(wc -l < "$0.transient-attempts")" -eq 1 ]; then
    printf '%s\n' 'ServiceQuotaExceededException: temporary concurrency quota exceeded; retry later.' >&2
    exit 1
fi
echo "no findings"
EOF
    PANEL_OUT=$(run_panel)
    assert_eq "2" "$(wc -l < "$T_STUB/codex.transient-attempts" | tr -d ' ')" "generic transient quota retries and recovers"
    assert_grep_match 'Panel responded \(1 / 1 cells\)' "$PANEL_OUT" "transient recovery restores coverage"
    TRANSIENT_FLAGS=$(find "$T_STUB/work" -maxdepth 1 -name '*.flag' | wc -l | tr -d ' ')
    assert_eq "0" "$TRANSIENT_FLAGS" "a recovered transient failure leaves no flags"

    # Codex can echo reviewed text to stderr; quoted provider errors must not discard it.
    cat > "$T_STUB/codex" <<'EOF'
#!/bin/bash
cat >&2
echo "no findings"
EOF
    printf 'diff --git a/x b/x\n+Error: insufficient credits for this request\n+Monthly request limit reached\n' > "$T_STUB/diff.txt"
    PANEL_OUT=$(run_panel)
    assert_grep_match 'Panel responded \(1 / 1 cells\)' "$PANEL_OUT" "Codex quoting provider errors remains a successful response"
    QUOTED_FLAGS=$(find "$T_STUB/work" -maxdepth 1 -name '*.flag' | wc -l | tr -d ' ')
    assert_eq "0" "$QUOTED_FLAGS" "quoted provider errors in Codex stderr leave no flags"

    cat > "$T_STUB/codex" <<'EOF'
#!/bin/bash
cat >/dev/null
printf 'attempt\n' >> "$0.attempts"
if [ "$(wc -l < "$0.attempts")" -eq 1 ]; then
    echo "Reviewed code quotes: insufficient credits" >&2
    exit 1
fi
echo "no findings"
EOF
    PANEL_OUT=$(run_panel)
    assert_eq "2" "$(wc -l < "$T_STUB/codex.attempts" | tr -d ' ')" "Codex retries its own failure despite a quoted limit message"
    assert_grep_match 'Panel responded \(1 / 1 cells\)' "$PANEL_OUT" "Codex retry can restore full coverage"

    # A dead Codex cell (no response at all) collapses coverage.
    cat > "$T_STUB/codex" <<'EOF'
#!/bin/bash
cat >/dev/null
exit 1
EOF
    PANEL_OUT=$(PATH="$T_STUB:$PATH" PANEL_TIMEOUT=30 PANEL_RETRIES=1 \
        bash "$PANEL" "$T_STUB/diff.txt" "$T_STUB/lenses" "$T_STUB/work" 2>&1 || true)
    assert_grep_match 'coverage collapsed to ≤1 vendor \(codex dead=1\)' "$PANEL_OUT" "zero Codex responses report the coverage collapse"
    assert_file_exists "$T_STUB/work/coverage-severe.flag" "zero Codex responses force coverage-severe"
    assert_eq "codex" "$(cat "$T_STUB/work/degraded-models.txt")" "the dead cell is recorded as degraded"

    # A stale Kiro entry in a local override is ignored with a warning, not a crash.
    mkdir -p "$T_STUB/stale-config/.claude"
    cat > "$T_STUB/stale-config/.claude/pr-review.local.json" <<'EOF'
{"panel":{"kiro-opus":{"enabled":true,"model":"claude-fixture-opus"},"kiro-glm":{"enabled":false}}}
EOF
    cat > "$T_STUB/codex" <<'EOF'
#!/bin/bash
cat > /dev/null; echo "no findings"
EOF
    PANEL_RC=0
    PANEL_OUT=$(PATH="$T_STUB:$PATH" PR_REVIEW_CONFIG_ROOT="$T_STUB/stale-config" \
        PANEL_TIMEOUT=30 PANEL_RETRIES=1 bash "$PANEL" \
        "$T_STUB/diff.txt" "$T_STUB/lenses" "$T_STUB/work" 2>&1) || PANEL_RC=$?
    assert_eq "0" "$PANEL_RC" "a stale Kiro entry in the local override does not crash the panel"
    assert_grep_match 'panel\.kiro-opus is a retired cell and is ignored' "$PANEL_OUT" "the stale Kiro entry is reported as a warning"
    assert_grep_match 'Panel responded \(1 / 1 cells\)' "$PANEL_OUT" "the Codex cell still reviews with a stale Kiro entry"
    assert_eq "codex/L2" "$(cat "$T_STUB/work/expected.txt")" "a stale Kiro entry adds no expected cell"
    rm -rf "$T_STUB"
else
    pass "run-panel.sh stub behaviour (skipped: timeout(1) not available)"
fi
