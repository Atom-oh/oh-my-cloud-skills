# tests/structure/test-remarp-v1-check.sh (sourced by run-all.sh, no shebang or exit)
# Remarp deck format v1: the span scanner, check_deck.py's v1 branch (with the old-format
# golden), and measure_deck.py on a v1 directory in a browser.
if RP_V1S_OUTPUT=$(python3 tests/structure/rp_html_test.py 2>&1); then
  pass "remarp v1 span scanner matches the shared spans fixture"
else
  fail "remarp v1 span scanner matches the shared spans fixture" "$RP_V1S_OUTPUT"
fi
if RP_V1K_OUTPUT=$(python3 tests/structure/remarp_v1_check_test.py 2>&1); then
  pass "check_deck.py v1 rules and unchanged old-format output"
else
  fail "check_deck.py v1 rules and unchanged old-format output" "$RP_V1K_OUTPUT"
fi
if RP_V1M_OUTPUT=$(python3 tests/structure/remarp_v1_measure_test.py 2>&1); then
  if grep -q "SKIPPED-ALL" <<< "$RP_V1M_OUTPUT"; then
    pass "measure_deck.py on a v1 deck # SKIP playwright unavailable"
  else
    pass "measure_deck.py on a v1 deck"
  fi
else
  fail "measure_deck.py on a v1 deck" "$RP_V1M_OUTPUT"
fi
RP_V1_EOL=$(git ls-files --eol tests/fixtures/remarp-v1/spans/input.html 2>/dev/null)
assert_contains "$RP_V1_EOL" "attr/-text" "spans/input.html is committed -text so its CRLF survives checkout"
