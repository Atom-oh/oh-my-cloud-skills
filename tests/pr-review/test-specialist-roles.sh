#!/usr/bin/env bash
# Supports the shared harness and the standalone command documented in the guide.
if ! declare -F pass >/dev/null; then
  pass() { echo "ok - $1"; }
  fail() { echo "not ok - $1" >&2; exit 1; }
fi
if python3 tests/pr-review/test-specialist-roles.py; then
  pass "the Codex specialist retains complete input and the single-family risk gap is reported"
else
  fail "the Codex specialist retains complete input and the single-family risk gap is reported"
fi
