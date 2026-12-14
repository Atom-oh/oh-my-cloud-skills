if python3 -I tests/pr-review/test-order-diff.py; then
  pass "review classifies maintained source, documentation and checked generated copies"
else
  fail "review classifies maintained source, documentation and checked generated copies"
fi
