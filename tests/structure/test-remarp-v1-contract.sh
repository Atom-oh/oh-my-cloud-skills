# tests/structure/test-remarp-v1-contract.sh (sourced by run-all.sh, no shebang or exit)
# Remarp deck format v1: contract.json, parts.html and the basic fixture deck. No browser needed.
if RP_V1C_OUTPUT=$(python3 tests/structure/remarp_v1_contract_test.py 2>&1); then
  pass "remarp v1 contract and fixture"
else
  fail "remarp v1 contract and fixture" "$RP_V1C_OUTPUT"
fi
