# tests/structure/test-remarp-ids.sh (sourced by run-all.sh, no shebang or exit)
# Remarp deck format v1: fill and repair data-rp-id values.
if RP_IDS_OUTPUT=$(python3 tests/structure/remarp_ids_test.py 2>&1); then
  pass "remarp ids fill and repair"
else
  fail "remarp ids fill and repair" "$RP_IDS_OUTPUT"
fi
