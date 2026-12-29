# tests/structure/test-remarp-theme-library.sh   (sourced by run-all.sh — no shebang, no exit)
# Named private theme library, themed toc.html, cover/ending classes, STATIC_HTML scope.
if RP_THEME_OUTPUT=$(python3 tests/structure/remarp_theme_library_test.py 2>&1); then
  pass "Remarp named theme library and theme fixes"
else
  fail "Remarp named theme library and theme fixes" "$RP_THEME_OUTPUT"
fi
