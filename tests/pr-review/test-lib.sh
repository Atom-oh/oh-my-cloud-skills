#!/usr/bin/env bash
# Unit tests for lib.sh's scrub_secrets(), run by run-all.sh (sourced) or standalone.
# The L1 pre-check log passes through it before a log or PR comment can show it, so
# common credential formats must be redacted and ordinary text must pass unchanged.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$(cd "$HERE/../../scripts/pr-review" && pwd)/lib.sh"

if ! declare -F pass >/dev/null 2>&1; then
  _t_fail=0
  pass() { echo "  OK $1"; }
  fail() { echo "  FAIL $1 -> ${2:-}"; _t_fail=1; }
fi

# shellcheck source=../../scripts/pr-review/lib.sh
. "$LIB"

check_redacted() {  # $1 label, $2 input line, $3 pattern that must NOT survive
  local label="$1" input="$2" leaked_pattern="$3"
  local out
  out="$(printf '%s\n' "$input" | scrub_secrets)"
  if printf '%s' "$out" | grep -qF "$leaked_pattern"; then
    fail "scrub_secrets redacts $label" "leaked: $out"
  else
    pass "scrub_secrets redacts $label"
  fi
}

check_redacted "AWS access key id" "AKIAABCDEFGHIJKLMNOP" "AKIAABCDEFGHIJKLMNOP"
check_redacted "AWS ASIA temp key" "ASIAABCDEFGHIJKLMNOP" "ASIAABCDEFGHIJKLMNOP"
check_redacted "GitHub PAT" "ghp_abcdefghijklmnopqrstuvwxyz1234" "ghp_abcdefghijklmnopqrstuvwxyz1234"
check_redacted "Slack token" "xoxb-1234567890-abcdefghij" "xoxb-1234567890-abcdefghij"
check_redacted "OpenAI/Anthropic key" "sk-proj-abcdefghijklmnopqrstuvwxyz" "sk-proj-abcdefghijklmnopqrstuvwxyz"
check_redacted "Google API key" "AIzaSyABCDEFGHIJKLMNOPQRSTUVWXYZ1234" "AIzaSyABCDEFGHIJKLMNOPQRSTUVWXYZ1234"
check_redacted "JWT (EKS Pod Identity token format)" \
  "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U" \
  "dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"
check_redacted "generic quoted secret (double quotes)" 'api_key = "abcdefghijklmnop"' "abcdefghijklmnop"
check_redacted "generic quoted secret (single quotes, case-insensitive)" \
  "PASSWORD = 'supersecretvalue123'" "supersecretvalue123"
# Unquoted key=value, the env-file form of a real credential file (ADR-011 M2).
check_redacted "unquoted AWS secret access key" \
  "AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY" \
  "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
check_redacted "unquoted generic token" "TOKEN=abcdefghijklmnop1234" "abcdefghijklmnop1234"

# A PEM block spans lines: a line-oriented scan would redact only the header and leak the key.
PEM_OUT="$(printf -- '-----BEGIN RSA PRIVATE KEY-----\nMIIEpAIBAAKCAQEA1c7+9z5Cn3fJsecretbase64body\nAnotherLineOfSecretBase64Content\n-----END RSA PRIVATE KEY-----\n' | scrub_secrets)"
if printf '%s' "$PEM_OUT" | grep -qF "secretbase64body"; then
  fail "scrub_secrets redacts the full PEM body, not just the header" "leaked: $PEM_OUT"
else
  pass "scrub_secrets redacts the full PEM body, not just the header"
fi

# A PEM block without its END line swallows the rest of the output (fail-safe, not a leak);
# the scrubber must say so instead of dropping the remaining text silently.
UNTERM_OUT="$(printf -- '-----BEGIN RSA PRIVATE KEY-----\nMIIEpAIBsecretbase64body\nfinding after the truncated PEM block\n' | scrub_secrets)"
printf '%s' "$UNTERM_OUT" | grep -qF "REDACTED-UNTERMINATED-PEM-BLOCK" \
  && pass "scrub_secrets flags an unterminated PEM block instead of silently swallowing the rest" \
  || fail "scrub_secrets flags an unterminated PEM block instead of silently swallowing the rest" "got: $UNTERM_OUT"

# False-positive guards: ordinary text and code expressions pass unchanged.
PLAIN="this diff adds a helper function and fixes a typo in the README"
OUT="$(printf '%s\n' "$PLAIN" | scrub_secrets)"
[ "$OUT" = "$PLAIN" ] && pass "scrub_secrets leaves ordinary text untouched" \
  || fail "scrub_secrets leaves ordinary text untouched" "got: $OUT"

CODE_EXPR="secret = get_secret()"
OUT2="$(printf '%s\n' "$CODE_EXPR" | scrub_secrets)"
[ "$OUT2" = "$CODE_EXPR" ] && pass "scrub_secrets does not false-positive on a bare identifier/call" \
  || fail "scrub_secrets does not false-positive on a bare identifier/call" "got: $OUT2"

SHORT_TOKEN='token = "short"'
OUT3="$(printf '%s\n' "$SHORT_TOKEN" | scrub_secrets)"
[ "$OUT3" = "$SHORT_TOKEN" ] && pass "scrub_secrets does not false-positive on a short quoted value" \
  || fail "scrub_secrets does not false-positive on a short quoted value" "got: $OUT3"

# The `sk-` pattern needs a left boundary, or "risk-assessment-..." would be redacted.
RISK_TEXT="this is a risk-assessment-management-system review"
OUT4="$(printf '%s\n' "$RISK_TEXT" | scrub_secrets)"
[ "$OUT4" = "$RISK_TEXT" ] && pass "scrub_secrets does not false-positive on 'risk-...' (sk- left-boundary)" \
  || fail "scrub_secrets does not false-positive on 'risk-...' (sk- left-boundary)" "got: $OUT4"

# Standalone exit code (skipped under the harness, where _t_fail is undefined).
if [ "${_t_fail+set}" = set ]; then
  [ "$_t_fail" = 0 ] && echo "PASS: test-lib" || exit 1
fi
