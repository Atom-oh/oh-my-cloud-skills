# tests/structure/test-remarp-serve.sh (sourced by run-all.sh, no shebang or exit)
# Remarp deck format v1: local _fw/<ver>/ serving shared by every tool. No browser needed.
if RP_SERVE_OUTPUT=$(python3 tests/structure/remarp_serve_test.py 2>&1); then
  pass "remarp local _fw serving"
else
  fail "remarp local _fw serving" "$RP_SERVE_OUTPUT"
fi
