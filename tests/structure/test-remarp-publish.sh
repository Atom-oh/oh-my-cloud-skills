# tests/structure/test-remarp-publish.sh (sourced by run-all.sh, no shebang or exit)
# remarp-publish skill helper, and the real remarp CLI against a loopback fake platform.
if RP_PUBLISH_OUTPUT=$(python3 tests/structure/remarp_publish_test.py 2>&1); then
  if grep -q "SKIPPED-E2E" <<< "$RP_PUBLISH_OUTPUT"; then
    pass "remarp-publish helper # SKIP remarp CLI source unavailable (unit checks passed)"
  else
    pass "remarp-publish helper and CLI end-to-end"
  fi
else
  fail "remarp-publish helper" "$RP_PUBLISH_OUTPUT"
fi
