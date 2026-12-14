"""Framework v4 in a browser: head startup, block wrapper, notes, module gating."""
from __future__ import annotations

import sys
import unittest

sys.dont_write_bytecode = True

from remarp_v4_fixture import PEN_ACTIVE_JS, RP, V4Fixture, deck_variant, with_modules  # noqa: E402


class V4LoadTests(V4Fixture):
    def test_head_start_initializes_once(self):
        p = self.open()
        self.assertEqual(p.evaluate("document.querySelectorAll('.slide-deck .slide').length"), 5)
        self.assertEqual(p.evaluate("document.querySelectorAll('.slide-footer').length"), 1)
        self.assertEqual(p.evaluate("[Remarp.version, deck === Remarp.deck]"), ["4.0", True])
        self.assertEqual(self.errors, [])

    def test_navigation_through_wrapper(self):
        p = self.open()
        self.press(p, "ArrowRight")
        self.press(p, "ArrowRight")
        self.assertEqual(self.active(p), 2)

    def test_agenda_groups_by_block(self):
        p = self.open()
        p.hover("#rp-agenda-hotzone")
        p.wait_for_selector("#rp-agenda", state="visible")
        titles = p.locator("#rp-agenda .rp-agenda-block-title").all_inner_texts()
        self.assertEqual(len(titles), 2)

    def test_detail_term_opens_on_live_slide(self):
        p = self.open("index.html#3")
        p.click(".slide.active .rp-detail[data-detail]")
        p.wait_for_selector("#rp-detail-panel", state="visible")

    def test_notes_hidden_unsearchable_and_absent_from_copies(self):
        p = self.open()
        self.assertTrue(p.evaluate("[...document.querySelectorAll('.slide-deck aside.notes')].every(a => getComputedStyle(a).display === 'none')"))
        self.assertFalse(p.evaluate("[...document.querySelectorAll('.slide-sidebar .sidebar-thumb-content')].some(e => e.textContent.includes('notesonlyword'))"))
        self.open_search(p, "notesonlyword")
        self.assertEqual(p.locator("#rp-search-results .rp-search-row").count(), 0)
        # Deviation from the brief: close search first, or End and n go to the search input.
        p.keyboard.press("Escape")
        p.wait_for_function("() => !document.body.classList.contains('rp-search-open')")
        self.press(p, "End")                       # the last slide carries notesonlyword
        self.assertEqual(self.active(p), 4)
        w = self.open_presenter(p)
        self.assertFalse(w.evaluate("[...document.querySelectorAll('.slide-preview')].some(e => e.textContent.includes('notesonlyword'))"))
        self.assertEqual(w.evaluate("document.querySelector('.slide-preview .slide').children.length"),
                         p.evaluate("document.querySelector('.slide.active').children.length"))   # paths stay aligned

    def test_notes_reach_framework(self):
        notes = self.open().evaluate("deck.presenterNotes")
        self.assertEqual([notes[str(n)].count("↓") for n in range(1, 6)], [0, 0, 2, 2, 0])   # one per Down press

    def test_modules_are_gated_one_by_one(self):
        for mods, nav, detail, pen in [("", False, False, False), ("pen", False, False, True),
                                       ("nav", True, False, False), ("detail", False, True, False)]:
            p = self.open(deck_dir=with_modules(mods))
            self.assertEqual(p.evaluate(f"[!!document.querySelector('#rp-agenda-hotzone'), !!document.querySelector('#rp-detail-panel'), {PEN_ACTIVE_JS}]"), [nav, detail, pen], mods)

    def test_size_token_beats_role_rules(self):
        p = self.open("index.html#2")
        before, after, want = p.evaluate("""() => {
          const el = document.querySelector('.slide.active .card p');
          const probe = document.createElement('span');
          probe.style.fontSize = 'var(--text-lg)';
          el.parentElement.appendChild(probe);
          const before = getComputedStyle(el).fontSize;
          el.classList.add('rp-size-lg');
          return [before, getComputedStyle(el).fontSize, getComputedStyle(probe).fontSize];
        }""")
        self.assertNotEqual(before, want)
        self.assertEqual(after, want)

    def test_sidebar_copies_drop_edit_ids(self):
        p = self.open()
        self.assertEqual(p.evaluate("document.querySelectorAll('[data-rp-id=\"h2aa\"]').length"), 1)
        self.assertEqual(p.evaluate("document.querySelectorAll('.slide-sidebar [data-rp-id]').length"), 0)

    def test_notes_keep_paragraph_and_line_breaks(self):
        d = deck_variant(lambda t: t.replace(
            '<aside class="notes">이 슬라이드에서는',
            '<aside class="notes"><p>a</p><p>b</p><ul>\n  <li>c</li>\n</ul>d<br>e<em>f</em></aside><aside hidden>이 슬라이드에서는', 1))
        p = self.open(deck_dir=d)
        self.assertEqual(p.evaluate("deck.presenterNotes[1]"), "a\nb\nc\nd\nef")
        plain = p.evaluate("document.querySelectorAll('.slide-deck aside.notes')[1].textContent.trim()")
        self.assertEqual(p.evaluate("deck.presenterNotes[2]"), plain)       # a tag-free note is textContent.trim()

    def test_detail_terms_look_live_only_with_the_module(self):
        cursor = "getComputedStyle(document.querySelector('.slide-deck .rp-detail[data-detail]')).cursor"
        deco = "getComputedStyle(document.querySelector('.slide-deck .rp-detail[data-detail]')).textDecorationLine"
        on = self.open("index.html#3")
        self.assertEqual([on.evaluate(cursor), on.evaluate(deco)], ["pointer", "underline"])
        off = self.open("index.html#3", deck_dir=with_modules("nav pen"))
        self.assertNotEqual(off.evaluate(cursor), "pointer")
        self.assertEqual(off.evaluate(deco), "none")

    def test_meta_config(self):
        self.assertEqual(self.open().evaluate("document.querySelector('.slide-footer').textContent.trim()"), "Fixture footer")

    def test_open_url_loads_old_deck_and_plain_page(self):
        from remarp_v1_check_test import assemble_example
        old = assemble_example(RP, self.tmp_root / "old-deck")
        p = self.open_url(self.serve(old) + "index.html")
        self.wait_deck(p)
        self.assertEqual(p.evaluate("[typeof window.deck, deck.slides.length > 0]"), ["undefined", True])
        plain = self.tmp_root / "plain"
        plain.mkdir()
        (plain / "post.css").write_text("h1 { margin: 0; }", encoding="utf-8")
        (plain / "post.html").write_text('<!DOCTYPE html><html lang="ko"><head><title>글</title>'
                                         '<link rel="stylesheet" href="post.css"></head><body><h1>글</h1></body></html>',
                                         encoding="utf-8")
        p = self.open_url(self.serve(plain) + "post.html")
        self.assertEqual(p.evaluate("document.styleSheets.length"), 1)


if __name__ == "__main__":
    result = unittest.main(exit=False, verbosity=2).result
    if result.skipped and result.testsRun <= len(result.skipped):
        print("SKIPPED-ALL")
    sys.exit(0 if result.wasSuccessful() else 1)
