"""Framework v4 in a browser: Remarp.onSlide steps, ID-keyed overrides, addresses, TOC."""
from __future__ import annotations

import sys
import unittest

sys.dont_write_bytecode = True

from remarp_v4_fixture import PEN_ACTIVE_JS, V4Fixture, deck_variant, move_step_slide, with_modules  # noqa: E402


class V4ApiTests(V4Fixture):
    def step_id(self, p):
        return p.evaluate("document.querySelector('[data-rp-block=\"02-detail\"] > .slide').dataset.rpId")

    def test_steps_consume_then_fall_through(self):
        p = self.open("index.html#4"); sid = self.step_id(p)
        self.press(p, "ArrowDown"); self.press(p, "ArrowDown")
        self.assertEqual(p.evaluate(f"document.querySelector('[data-rp-id=\"{sid}\"]').dataset.step"), "2")
        self.press(p, "ArrowDown"); self.assertEqual(self.active(p), 4)

    def test_steps_and_overrides_follow_the_slide_after_reorder(self):
        d = self.deck_copy(); move_step_slide(d, to_index=0)       # bytes moved in index.html; one server for the whole test
        p = self.open(deck_dir=d); sid = p.evaluate("document.querySelector('.slide').dataset.rpId")
        self.press(p, "ArrowDown"); self.assertEqual(p.evaluate("document.querySelector('.slide').dataset.step"), "1")
        # Deviation from the brief: wait out go()'s transition, or showSlide drops the key press.
        p.evaluate("Remarp.go(1)"); p.wait_for_function("() => !deck.transitioning")
        self.press(p, "ArrowDown"); self.assertEqual(self.active(p), 2)   # old slide 0: no steps, no fragments
        p.evaluate(f"HIDE_BY_ID('{sid}')")
        move_step_slide(d, to_index=4); p.reload()                 # same origin and path, so localStorage carries over
        p.wait_for_function("() => window.deck && deck.slides.length > 0 && !deck.transitioning")
        self.assertTrue(p.evaluate(f"IS_HIDDEN_BY_ID('{sid}')"))
        self.assertEqual(p.evaluate("deck.slides.findIndex(s => s.dataset.rpId === '%s')" % sid), 4)

    def test_addresses_and_reload(self):
        self.assertEqual(self.active(self.open("index.html#3")), 2)
        last = self.open().evaluate("[...document.querySelectorAll('.slide')].pop().dataset.rpId")
        self.assertEqual(self.active(self.open(f"index.html#{last}")), 4)
        self.assertEqual(self.active(self.open("index.html?b=02-detail")), 3)
        p = self.open("index.html?b=02-detail#2"); self.assertEqual(self.active(p), 4)
        self.assertTrue(p.url.endswith("index.html#5")); p.reload(); self.assertEqual(self.active(p), 4)

    def test_unknown_address(self):
        p = self.open("index.html?b=99-nope#7"); self.assertEqual(self.active(p), 0); self.assertEqual(len(self.warnings), 1)

    def test_toc_and_timeline(self):
        p = self.open("index.html#toc")
        self.assertEqual(p.locator(".rp-toc .rp-toc-block").all_inner_texts().__len__(), 2)
        self.assertIn("10분", p.locator(".rp-toc .rp-toc-block").first.inner_text())
        self.assertIn("25", p.locator(".rp-toc .rp-toc-total").inner_text())

    def test_current_and_change_event(self):
        p = self.open(); p.evaluate("window.__c=[]; Remarp.on('change', e => __c.push(e))"); self.press(p, "ArrowRight")
        self.assertEqual(p.evaluate("[__c[0].index, __c[0].block]"), [1, "01-intro"])

    def test_presenter_runs_clean_on_scripted_slide(self):
        p = self.open("index.html#4"); w = self.open_presenter(p); w.wait_for_timeout(500)
        self.assertEqual(self.errors + self.presenter_errors, [])

    def test_presenter_preview_keeps_detail_term_style(self):
        p = self.open("index.html#3"); w = self.open_presenter(p)
        w.wait_for_selector("#p-current .rp-detail", state="attached")
        # Detail-term CSS is scoped to html[data-rp-modules~="detail"]; the popup root must carry it.
        self.assertEqual(w.evaluate("document.documentElement.getAttribute('data-rp-modules')"),
                         p.evaluate("document.documentElement.getAttribute('data-rp-modules')"))

    # --- additions beyond the brief -------------------------------------------
    def test_step_state_reaches_step_info_and_events(self):
        d = deck_variant(lambda t: t.replace(
            "  steps: {\n    down(slide) {",
            "  steps: {\n    state(slide) { return { cur: Number(slide.dataset.step || '0'), total: 2 }; },\n"
            "    down(slide) {", 1))
        p = self.open("index.html#4", deck_dir=d)
        p.evaluate("window.__s=[]; Remarp.on('step', e => __s.push(e.id))")
        self.assertEqual(p.evaluate("deck.getStepInfo()"), {"kind": "action", "cur": 0, "total": 2, "more": True})
        self.press(p, "ArrowDown"); self.press(p, "ArrowDown")
        self.assertEqual(p.evaluate("deck.getStepInfo()"), {"kind": "action", "cur": 2, "total": 2, "more": False})
        self.assertEqual(p.evaluate("__s"), ["s1dd", "s1dd"])
        self.press(p, "ArrowUp"); self.press(p, "ArrowUp"); self.press(p, "ArrowUp")
        self.assertEqual(self.active(p), 2)                                     # up falls through at step 0

    def test_enter_and_leave(self):
        d = deck_variant(lambda t: t.replace(
            "  enter(slide) {",
            "  leave(slide) { (window.__l = window.__l || []).push(slide.dataset.rpId); },\n  enter(slide) {\n"
            "    (window.__e = window.__e || []).push(slide.dataset.rpId);", 1))
        p = self.open("index.html#4", deck_dir=d)
        self.assertEqual(p.evaluate("[window.__e, window.__l || []]"), [["s1dd"], []])
        self.press(p, "ArrowRight")
        self.assertEqual(p.evaluate("[window.__e, window.__l]"), [["s1dd"], ["s1dd"]])

    def test_onslide_after_init_binds_at_once(self):
        p = self.open("index.html#1")
        p.evaluate("""Remarp.onSlide(document.querySelector('[data-rp-id="s0aa"]'), {
          steps: { down(s) { if (s.dataset.n) return false; s.dataset.n = '1'; } } })""")
        self.press(p, "ArrowDown"); self.assertEqual(self.active(p), 0)
        self.press(p, "ArrowDown"); self.assertEqual(self.active(p), 1)

    def test_slide_id_prefers_rp_id(self):
        p = self.open()
        self.assertEqual(p.evaluate("[deck.slideId(0), deck.slideId(4)]"), ["s0aa", "s1ee"])
        self.assertEqual(p.evaluate("typeof deck.slideActions"), "undefined")

    def test_toc_closes_and_goes_to_block(self):
        p = self.open("index.html#toc")
        self.assertEqual(len(self.warnings), 0)
        self.assertTrue(p.url.endswith("index.html#toc"))                      # a reload reopens it
        p.locator(".rp-toc .rp-toc-block").nth(1).click()
        p.wait_for_function("() => !deck.transitioning && !document.body.classList.contains('rp-toc-open')")
        self.assertEqual(self.active(p), 3)
        self.assertTrue(p.url.endswith("index.html#4"))

    def test_toc_without_modules(self):
        p = self.open("index.html#toc", deck_dir=with_modules(""))
        self.assertEqual(p.locator(".rp-toc .rp-toc-block").count(), 2)
        self.assertTrue(p.evaluate("document.body.classList.contains('rp-toc-open')"))
        self.press(p, "Escape"); self.assertFalse(p.evaluate("document.body.classList.contains('rp-toc-open')"))

    def test_deck_exists_for_inline_script_at_parse_time(self):
        d = deck_variant(lambda t: t.replace(
            '<div class="slide-deck">',
            '<script>window.__atParse = [!!window.deck, window.deck === Remarp.deck, '
            'document.readyState, document.querySelectorAll(".slide").length];</script>\n'
            '<div class="slide-deck">', 1))
        p = self.open(deck_dir=d)
        self.assertEqual(p.evaluate("window.__atParse"), [True, True, "loading", 0])

    # --- final review: composition, TOC modality, addresses -----------------------
    def test_onslide_registrations_compose(self):
        def edit(t):
            t = t.replace("  enter(slide) {",
                          "  leave(slide) { window.__l.push('a'); },\n  enter(slide) {\n    window.__e.push('a');", 1)
            return t.replace("});</script>\n    </section>",
                             "});</script>\n      <script>Remarp.onSlide(document.currentScript, {\n"
                             "  enter(slide) { window.__e.push('b'); }, leave(slide) { window.__l.push('b'); },\n"
                             "  steps: { down(slide) { window.__e.push('second-down'); } }\n});</script>\n    </section>", 1)
        d = deck_variant(lambda t: edit(t).replace('<div class="slide-deck">',
                                                   '<script>window.__e = []; window.__l = [];</script>\n<div class="slide-deck">', 1))
        p = self.open("index.html#4", deck_dir=d)
        self.assertEqual(p.evaluate("window.__e"), ["a", "b"])
        self.assertEqual(len([w for w in self.warnings if "steps" in w]), 1, self.warnings)
        self.press(p, "ArrowDown"); self.press(p, "ArrowDown")
        self.assertEqual(p.evaluate("[deck.currentSlide, document.querySelector('[data-rp-id=\"s1dd\"]').dataset.step]"), [3, "2"])
        self.press(p, "ArrowDown"); self.assertEqual(self.active(p), 4)
        self.assertEqual(p.evaluate("[window.__e, window.__l]"), [["a", "b"], ["a", "b"]])

    def test_late_registration_enters_only_itself(self):
        p = self.open("index.html#1")
        p.evaluate("""() => { window.__x = []; const s = document.querySelector('[data-rp-id="s0aa"]');
          Remarp.onSlide(s, { enter() { __x.push('x'); } }); Remarp.onSlide(s, { enter() { __x.push('y'); } }); }""")
        self.assertEqual(p.evaluate("window.__x"), ["x", "y"])

    def test_invalid_address_with_hidden_first_slide_opens_slide_1(self):
        d = deck_variant(lambda t: t.replace('<section class="slide" data-rp-id="s0aa">',
                                             '<section class="slide" data-rp-id="s0aa" data-hidden="true">', 1))
        p = self.open("index.html#missing", deck_dir=d)
        self.assertEqual(self.active(p), 0)
        self.assertEqual(len(self.warnings), 1)
        self.assertEqual(self.active(self.open(deck_dir=d)), 1)          # no address: skip the hidden slide

    def test_toc_lists_empty_blocks(self):
        d = deck_variant(lambda t: t.replace("  </div>\n</div>\n</body>",
                                             '  </div>\n  <div class="rp-block" data-rp-block="03-empty" '
                                             'data-rp-title="빈 블록" data-rp-minutes="5"></div>\n</div>\n</body>', 1))
        p = self.open("index.html#toc", deck_dir=d)
        rows = p.locator(".rp-toc .rp-toc-block")
        self.assertEqual(rows.count(), 3)
        self.assertIn("빈 블록", rows.nth(2).inner_text())
        self.assertIn("5분", rows.nth(2).inner_text())
        self.assertIn("0:25 - 0:30", rows.nth(2).inner_text())
        self.assertIn("30", p.locator(".rp-toc .rp-toc-total").inner_text())
        self.assertTrue(rows.nth(2).is_disabled())
        rows.nth(2).click(force=True)
        p.wait_for_timeout(200)
        self.assertTrue(p.evaluate("document.body.classList.contains('rp-toc-open')"))

    def test_toc_owns_focus_and_keys(self):
        p = self.open("index.html#toc")
        inside = "() => !!document.activeElement && !!document.activeElement.closest('.rp-toc')"
        self.assertTrue(p.evaluate(inside))
        for key in ("Tab", "Tab", "Tab", "Shift+Tab", "Shift+Tab", "Shift+Tab"):
            p.keyboard.press(key); p.wait_for_timeout(50)
            self.assertTrue(p.evaluate(inside), key)
        p.keyboard.press("Meta+K"); p.wait_for_timeout(150)
        p.keyboard.press("Control+K"); p.wait_for_timeout(150)
        self.assertFalse(p.evaluate("document.body.classList.contains('rp-search-open')"))
        self.press(p, "ArrowRight"); self.press(p, "End")
        p.evaluate("deck.handleNavigationAction('next')"); p.wait_for_function("() => !deck.transitioning")
        self.assertEqual(self.active(p), 0)
        self.assertTrue(p.evaluate("document.body.classList.contains('rp-toc-open')"))

    def test_toc_leaves_browser_keys_alone(self):
        p = self.open("index.html#toc")
        js = ("([key, ctrl]) => { const e = new KeyboardEvent('keydown', {key, ctrlKey: ctrl, metaKey: ctrl, "
              "bubbles: true, cancelable: true}); document.activeElement.dispatchEvent(e); return e.defaultPrevented; }")
        for key, ctrl in (("F5", False), ("r", True), ("l", True)):
            self.assertFalse(p.evaluate(js, [key, ctrl]), key)
        for key in ("Tab", "ArrowDown", "Escape"):
            p.evaluate("deck.openToc()")
            self.assertTrue(p.evaluate(js, [key, False]), key)

    def test_toc_escape_restores_focus(self):
        p = self.open("index.html#3")
        p.evaluate("document.querySelector('.slide.active .rp-detail').focus()")
        p.evaluate("deck.openToc()")
        self.assertTrue(p.evaluate("!!document.activeElement.closest('.rp-toc')"))
        p.keyboard.press("Escape"); p.wait_for_timeout(100)
        self.assertFalse(p.evaluate("document.body.classList.contains('rp-toc-open')"))
        self.assertTrue(p.evaluate("document.activeElement.matches('.slide.active .rp-detail')"))

    def test_toc_row_click_writes_one_history_entry(self):
        p = self.open("index.html#toc")
        before = p.evaluate("history.length")
        p.locator(".rp-toc .rp-toc-block").nth(1).click()
        p.wait_for_function("() => !deck.transitioning && !document.body.classList.contains('rp-toc-open')")
        self.assertEqual(p.evaluate("history.length") - before, 1)
        self.assertTrue(p.url.endswith("index.html#4"))

    def test_toc_font_size_does_not_depend_on_modules(self):
        size = "getComputedStyle(document.querySelector('.rp-toc-block')).fontSize"
        with_mods = self.open("index.html#toc").evaluate(size)
        without = self.open("index.html#toc", deck_dir=with_modules("")).evaluate(size)
        self.assertEqual(with_mods, without)

    def test_pen_meta_false_removes_pen_only(self):
        d = deck_variant(lambda t: t.replace(
            '<meta name="rp:footer"', '<meta name="rp:pen" content="false">\n  <meta name="rp:footer"', 1))
        p = self.open(deck_dir=d)
        self.assertEqual(p.evaluate(f"[!!document.querySelector('#rp-agenda-hotzone'), !!document.querySelector('#rp-detail-panel'), {PEN_ACTIVE_JS}]"),
                         [True, True, False])


if __name__ == "__main__":
    result = unittest.main(exit=False, verbosity=2).result
    if result.skipped and result.testsRun <= len(result.skipped):
        print("SKIPPED-ALL")
    sys.exit(0 if result.wasSuccessful() else 1)
