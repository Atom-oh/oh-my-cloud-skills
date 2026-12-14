# tests/structure/test-remarp-v4.sh (sourced by run-all.sh, no shebang or exit)
# Framework v4: committed build output, then head startup, blocks, notes, module gating,
# slide scripts, addresses and the TOC in a browser.
if RP_V4B_OUTPUT=$(python3 tests/structure/remarp_v4_build_test.py 2>&1); then
  pass "remarp framework v4 build is current"
else
  fail "remarp framework v4 build is current" "$RP_V4B_OUTPUT"
fi
if RP_V4_OUTPUT=$(python3 tests/structure/remarp_v4_test.py 2>&1); then
  if grep -q "SKIPPED-ALL" <<< "$RP_V4_OUTPUT"; then
    pass "remarp framework v4 in a browser # SKIP playwright unavailable"
  else
    pass "remarp framework v4 in a browser"
  fi
else
  fail "remarp framework v4 in a browser" "$RP_V4_OUTPUT"
fi
if RP_V4A_OUTPUT=$(python3 tests/structure/remarp_v4_api_test.py 2>&1); then
  if grep -q "SKIPPED-ALL" <<< "$RP_V4A_OUTPUT"; then
    pass "remarp framework v4 slide scripts, addresses and TOC # SKIP playwright unavailable"
  else
    pass "remarp framework v4 slide scripts, addresses and TOC"
  fi
else
  fail "remarp framework v4 slide scripts, addresses and TOC" "$RP_V4A_OUTPUT"
fi
if command -v node >/dev/null 2>&1; then
  RP_V4_JS_CHECK="fail"
  node --check "plugins/aws-content-plugin/skills/reactive-presentation/framework/4.0/remarp.js" >/dev/null 2>&1 && RP_V4_JS_CHECK="ok"
  assert_eq "ok" "$RP_V4_JS_CHECK" "framework/4.0/remarp.js passes node --check"
fi
