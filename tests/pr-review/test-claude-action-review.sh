if python3 -I tests/pr-review/test-claude-action-review.py; then
  pass "Claude Code Action review: complete per-file patches, computed verdict and comment contract"
else
  fail "Claude Code Action review: complete per-file patches, computed verdict and comment contract"
fi
