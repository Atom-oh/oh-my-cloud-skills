# Remarp deck format v1, stage 1B: converter, screen parity, assets, edit core, authoring trial

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:**
- Turn an existing built deck into v1, with a report of what could not be moved.
- Prove the result looks the same, slide by slide and step by step.
- Patch v1 files by ID from the Mac app's Rust core.
- Record whether Claude can author and edit v1 files at an acceptable token cost.

**Architecture:**
- `remarp_deck.py convert` reads the merged `index.html`, the block files, `toc.html`, `_presentation.md` and the block frontmatter. It writes a v1 deck folder plus a separate report.
- `compare_screens.py` serves both decks through `rp_serve.DeckServer` (stage 1A), drives them with real key events, and compares each captured state.
- The Rust core gains a byte-span scanner, checked against the same fixture corpus as the Python scanner, and six edit operations behind a new `deck_edit` op.
- The last two tasks are local runs on the pilot and the authoring trial. Nothing is published.

**Tech Stack:**
- Python 3.9+ stdlib, plus Pillow (parity only) and PyYAML (converter, optional).
- Playwright.
- Rust 2021 in `tools/remarp-mac/core`, using only the crates already in `Cargo.toml`.
- The `claude` CLI, for the trial.

**Spec:** `docs/superpowers/specs/2026-12-11-remarp-html-source-design.md` (stage 1, including its scope note). **Depends on** `docs/superpowers/plans/2026-12-11-remarp-v1-stage1a-format.md`, which must be complete. Its Global Constraints apply here unchanged.

**Revision:** 2026-12-11, after the Codex and Claude reviews.

## Global Constraints

Everything in stage 1A's Global Constraints applies here, plus the following.

**Scripts:**
- **Inside a slide, scripts stay in place.** An inline `<script>` that is a descendant of a slide keeps its position and gains `data-rp-legacy`; its slide gains `data-rp-scripted`. The pilot's agenda script (`multi-region-architecture/index.html:79`) finds its slide through `document.currentScript.closest('.slide')`, which only works in place.
- **Outside a slide, scripts move to the end of `<body>`.** These are the scripts between slides or after `.slide-deck`. They keep their order, gain `data-rp-legacy`, and are preceded by `<script data-rp-legacy>refreshThemeColors()</script>`, so canvas code that runs at load reads the deck's theme colours.
- **Slides that tail scripts reach are marked.** When an out-of-slide script names an element `id` in `getElementById('<id>')` or `querySelector('#<id>')`, the slide holding that element gains `data-rp-scripted`.
- **Deferred inputs are report errors** (spec scope note):
  - a kept script matching stage 1A's `NUMBERED_API` or `INDEX_COMPARE`;
  - two or more out-of-slide scripts whose whitespace-collapsed text is identical (a repeated shared script);
  - any reference to `common/line-art-scene/`.

**The config script** is the one containing `new SlideFramework(`. It is removed, and every key of its object literal maps through this table:

| Old key | New place |
|---|---|
| `footer` | `rp:footer` |
| `header` | `rp:header` |
| `logoSrc` | `rp:logo` |
| `logoDarkSrc` | `rp:logo-dark` |
| `pagination` | `rp:pagination` |
| `sidebar` | `rp:sidebar` |
| `pen` | Report **error** (v4 has no pen options object; `rp:pen` is only an on/off flag) |
| `presenterNotes` | The notes below |
| `onSlideChange` | Dropped when its body is empty (`{}` or whitespace); otherwise a report **error** |

- Any other key is a report **error**.
- Any other code in the config script (anything beyond the `presenterNotes` declaration, the `new SlideFramework({…})` call and `window.__remarpKeys = {…}`) is a report **error**, for example `deck.registerSlideAction(6, …)` in the same script.
- `window.__remarpKeys = {…}` in the same script becomes `rp:keys`. `window.__remarpTheme` scripts in the head are kept as they are.

**Notes:**
- The effective note is what today's runtime shows. An explicit `presenterNotes[N]` wins over the slide's `template.notes` (`slide-framework.js:61-70`).
- A `{text, timing}` value becomes text plus `data-timing`.
- The note is written as the slide's last child, as `<aside class="notes">` holding the trimmed text, HTML-escaped (`&`, `<`, `>`).
- Any existing `template.notes` in the slide is removed once its text has been used, so a slide never carries two notes.
- Round-trip comparisons trim both sides.

**Slides:** keep their original tag. Every `data-remarp-id` attribute (`sN`, `sN-header`, `sN-body`) is removed. The report notes that viewer overrides stored under the old `data-remarp-id` keys (hidden slides, presenter-edited notes) do not carry over to the new IDs.

**Head:** rebuilt in this order.
1. `meta charset`, then `meta viewport` if present.
2. `generator`, `<title>`, and the `rp:` catalog and config meta.
3. `_fw/4.0/theme.css`, then `theme/theme-override.css` (only if the original linked `common/pptx-theme/theme-override.css`), then `deck.css` (only if the original linked `common/theme-override.css`; an unlinked file is listed in the report under `files.unlinked` and not copied).
4. The original head's other elements, in their original order.
5. `_fw/4.0/remarp.js`.

**Paths:**
- In attribute values and CSS `url()` of every copied HTML and CSS file, each resolved relative to that file:
  - `common/pptx-theme/` becomes `theme/`.
  - `common/aws-icons/` becomes `assets/aws-icons/`.
- Non-slide pages are frozen, and conversion does not migrate them. These are HTML files other than `index.html`, the block files and `toc.html` that load framework files from `common/`.
  - The framework files they load are copied to `legacy-common/` with their relative paths, and the page's references point there.
  - Each such page becomes a report `fill` item: "switch to `_fw` after a screen comparison".
- Any remaining `common/` reference is a report **error**.

**Files:**
- Copied from the input: everything except `common/`, `*.md`, the block HTML files and `toc.html`.
- Copied from `common/`:
  - `pptx-theme/` to `theme/`.
  - `aws-icons/` to `assets/aws-icons/`.
  - The linked `theme-override.css` to `deck.css`.

**Stubs:**
- Each block file `NN-name.html` becomes `<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="rp:stub" content="1"><meta http-equiv="refresh" content="0; url=index.html?b=NN-name"><script>location.replace('index.html?b=NN-name'+location.hash)</script></head><body><a href="index.html?b=NN-name">index.html</a></body></html>`.
- `toc.html` becomes the same stub with the target `index.html#toc`, and without `location.hash`.

**Block boundaries:**
- **Order and names.** Block files are the deck's `NN-*.html` files, in sorted filename order (the compiler's order, `remarp_to_slides.py:279`). `data-rp-block` is the file stem.
- **Matching against the merged file.** Each block file's sequence of slide signatures must match the next run of the merged file's slides. A signature is the slide's text content with tags stripped, whitespace collapsed, and `data-remarp-id` ignored. A mismatch, or a different total, stops conversion with an error.
- **TOC-only decks.** When `index.html` has no slides (a TOC-only deck, like `eks-observability-ops`), the slides and notes are taken from the block files in order.
- **Metadata, in precedence order:**
  1. `_presentation.md` `blocks[i]`, matched to a file by name: `name` equals the stem, or equals the stem without its `NN-` prefix.
  2. That block file's own frontmatter (`title`, `duration`).
  3. Its `toc.html` card text, for the title only.
- Missing values become `fill` items, written as `data-rp-title="?"` and `data-rp-minutes="0"`.
- Catalog meta comes from `_presentation.md`. Each missing field is a `fill` item.
- YAML is read with PyYAML. Without it, every value that needs YAML becomes a `fill` item. The compiler's fallback parser is not used.

**Automatic lists** (never inside excluded containers):
- A container whose element children are 2 or more cards, and nothing else, gets `data-rp-list`; each card gets `data-rp-part="card"`. When that container is `.slide-body` itself, the cards are first wrapped in a new `<div class="columns" data-rp-list>` inside it, because fit wraps `.slide-body`'s children in `.fit-box` at runtime and 1A's `LIST_CHILD` rejects a list on `.slide-body`.
- A `ul` or `ol` whose element children are only `li` gets the same, with part `item`.
- A `tbody` whose element children are only `tr` gets the same, with part `row`. A `table` without a `tbody` first gets an explicit `<tbody>` around its `tr` children (the browser inserts one anyway, which would leave the rows outside the marked list).

**Other rules:**
- `<html>` gets `data-rp-legacy-style` whenever 1A's style rules (`INLINE_STYLE`, `RAW_HEX`, `RAW_RGBA`, `DOC_GET_BY_ID`) would flag the output anywhere they look: any `style` attribute, the head's inline `<style>`, and any copied deck CSS. Compute it by running those rules on the converted text, not by a separate heuristic.
- An edit unit `p` containing a block-level start tag (1A's implied-close `UNIT_UNCLOSED`) is a report **error** listing each location; the converter does not restructure it.
- `data-rp-modules` lists those of `deck-detail.js`, `deck-nav.js` and `deck-pen.js` that the original loaded.
- NUL characters are removed and counted.
- IDs are assigned last, by `rp_ids.fill_ids(text, contract)`.
- The output must pass `check_deck.py` with no FAIL.

**Report:** JSON at `--report`, never inside the output folder. Keys:
- `errors` and `fill`: lists of `{where, message}`.
- `counts`: `{slides, edit_units, ids_added, lists, style_locked, scripted_slides, text_editable_units, nul_removed}`.
- `files`: `{copied, moved, stubs, frozen_pages, unlinked}`.
- `targets`: one row per slide, `{index, id, title, text_editable_units, cards_in_lists, scripted}`.

Exit codes: 0 when `errors` is empty, 1 otherwise (the output is still written), 2 on bad usage.

**Screen parity:**
- **Setup.** Viewport 1920x1080. Each capture is the `.slide-deck` element.
- **Freezing.** Motion is frozen by a new module constant `measure_deck.FREEZE_CSS`. It holds only the transition and animation freeze lifted from `_PREPARE_JS`; `_PREPARE_JS` keeps its behaviour. Fragments are not revealed. The sidebar is hidden with `deck.hideSidebar()`, as `_DECK_VIEW_JS(true)` does.
- **Driving.** Both decks are driven by real `ArrowDown` key events, waiting for `!deck.transitioning` and two animation frames before each capture.
  - Each slide is opened with `deck.goTo(i)`. Captures are taken at step 0, then after each press while the slide index stays the same, up to `--max-steps` (default 30).
  - A press that changes the slide ends that slide.
  - On the last slide, a press that changes nothing ends it.
  - Reaching the cap is outcome `cap`.
- **Comparison.** The two decks' step counts and outcomes must match.
  - A pixel differs when its largest channel difference is over 24.
  - A capture fails when more than 0.1% of its pixels differ (`--threshold 0.001`).

**Edit core:**
- **Addressing.** Elements are addressed by `data-rp-id`; lists by the container's `data-rp-id`, or `block:<name>`.
- **`before`** is the lowercase hex SHA-256 of the target's outer bytes `[start, end)`. For `add`, the target is the list container.
- **`set_text` fragment grammar.** The new value, and the current inner content it replaces, may contain:
  - text, with entities written as `&amp;`, `&lt;`, `&gt;`, `&quot;` or `&#NNN;`;
  - `<b> <strong> <em> <i> <code>` without attributes, properly nested and closed;
  - `<br>`.

  If the current content uses anything else, the result is `has_markup`. If the new value does, it is `bad_fragment`, and the input is unchanged. The value is stored as given, with no re-escaping.
- **`set_token`** is refused with `style_locked` when the element has a `style` attribute.
- **`duplicate`** applies to slides only. It is refused with `scripted` when the slide contains `<script` or carries `data-rp-scripted`. The copy gets new IDs for every `data-rp-id` inside it.
- **Whitespace.** A moved, deleted or duplicated element carries the whitespace run before it. An added part copies the whitespace before its reference sibling.
- **Error codes:** `not_found`, `stale`, `not_editable`, `has_markup`, `bad_fragment`, `style_locked`, `scripted`, `not_in_list`, `unknown_part`, `bad_index`, `unclosed`, `unknown_token`, `last_slide`. The reply error string is `"<code>: <Korean message>"`.
- **Crates.** Request JSON is parsed from `serde_json::Value` by hand, because there is no `serde` derive, and the hash is hex-encoded with `format!("{:02x}")`. `remarp_core::python::run` returns only the last stdout line, so checker runs use `python::run_process` and parse the full stdout.

## Review Focus

1. **A slide-local script after conversion.** The agenda pattern (`currentScript.closest('.slide')`, then `slide.__canvasStep`) must step through the same states as the original. Tasks 1, 2 and 3 cover it with a fixture slide and a parity check at an intermediate step.
2. **Swapped equal-sized blocks.** Metadata in a different order from the files, with equal slide counts. Task 2 runs a reversed-metadata fixture.
3. **Note precedence and timing.** An object note, a timed note, and a template note conflicting with an object note. Task 2 compares the effective notes before and after conversion in the browser.
4. **Multi-byte neighbours and CRLF in the Rust core.** Task 5 runs the shared span corpus through Rust and asserts exact output bytes.
5. **A stale `before` after another edit.** The second edit on the same element is `stale`; one on an untouched element still applies. Task 5 covers both.

---

### Task 1: Old-format fixture built by today's compiler

**Files:**
- Create: `tests/fixtures/remarp-v1/old-src/` containing `_presentation.md`, `01-a.md` and `02-b.md`, with 2 blocks of 3 and 2 slides.
- Create: `tests/structure/remarp_old_fixture.py`
- Test: `tests/structure/remarp_old_fixture_test.py`

The fixture holds:
- `common/pptx-theme/theme-override.css`, linked, with one `url(images/logo.png)`.
- A service icon referenced through its public deck path, `common/aws-icons/services/<a real bundled name>.svg`.
- An agenda-style slide whose in-slide script uses `document.currentScript.closest('.slide')` and installs `slide.__canvasStep` with 3 states.
- A calculator slide driven by a tail script that uses `getElementById`.
- A canvas slide whose tail script draws at load time with theme colours.
- Notes with `\n`, quotes, `↓`, `[1min]` and an emoji. One timed note (`{timing: …}` in Remarp syntax). One slide with both an explicit note and a `template.notes`, if the compiler can produce that; if it cannot, `build_old_deck` patches the built HTML and says so in a comment.
- One slide with `style="color:#ff0000"`, and one card grid of 3 cards.
- A nested page `blog/post.html` that loads `../common/theme.css`.
- `keys:` in the frontmatter, so the compiler writes `window.__remarpKeys`.

**Interfaces:**
- Produces `build_old_deck(tmp: Path) -> Path`. It runs `RP/scripts/remarp_to_slides.py build` on a copy of `old-src/` and returns the built deck folder.

- [ ] **Step 1: Write the failing test.** It asserts:
  - `index.html`, `01-a.html`, `02-b.html` and `toc.html` exist.
  - The merged file has 5 slides.
  - `const presenterNotes`, `new SlideFramework(` and `window.__remarpKeys` each appear once.
  - `blog/post.html` exists.
- [ ] **Step 2: Run it and confirm it fails.**
- [ ] **Step 3: Write the sources and `build_old_deck`.** Use the syntax in `RP/references/remarp-format-guide.md`.
- [ ] **Step 4: Run it and confirm it passes.**
- [ ] **Step 5: Commit** with `git commit -m "test(reactive-presentation): old-format fixture deck for conversion"`.

### Task 2: `remarp_deck.py convert`

**Files:**
- Create: `RP/scripts/rp_convert.py`
- Modify: `RP/scripts/remarp_deck.py` (add `convert`)
- Test: `tests/structure/remarp_convert_test.py`, `tests/structure/remarp_convert_browser_test.py`, `tests/structure/test-remarp-convert.sh`

**Interfaces:**
- Consumes:
  - `rp_html`, `rp_ids.fill_ids` and `load_contract` (stage 1A).
  - `check_deck._decode_js_string` and `js_object_end`, imported.
  - `build_old_deck` (Task 1) and `V4Fixture` (stage 1A).
- Produces:
  - `convert(src: Path, out: Path, fw_ver: str = "4.0") -> dict` and `class ConvertError(Exception)`.
  - CLI: `python3 remarp_deck.py convert <deck-dir> -o <out-dir> --report <file.json>`. Exit 2 when `out` is not empty or the report path is inside `out`.

- [ ] **Step 1: Write the failing tests.**

```python
class ConvertTests(unittest.TestCase):
    def setUp(self):
        self.old = build_old_deck(tmp()); self.out = tmp() / "v1"; self.rep = convert(self.old, self.out)
        self.html = (self.out / "index.html").read_text(encoding="utf-8")
    def test_report_and_counts(self):
        self.assertEqual(self.rep["errors"], [])
        c = self.rep["counts"]; self.assertEqual(c["slides"], 5); self.assertGreaterEqual(c["lists"], 2)
        self.assertEqual(c["scripted_slides"], 3)                 # agenda (in-slide), calculator and canvas (tail)
        self.assertEqual(len(self.rep["targets"]), 5)
    def test_checker_passes(self): self.assertEqual(fail_rules(self.out), [])
    def test_in_slide_script_stays_in_its_slide(self):
        agenda = slide_html(self.html, AGENDA_INDEX)
        self.assertIn("document.currentScript.closest('.slide')", agenda); self.assertIn("data-rp-legacy", agenda)
    def test_tail_scripts_moved_after_theme_refresh(self):
        tail = after_deck(self.html)
        self.assertLess(tail.index("refreshThemeColors()"), tail.index("getElementById"))
    def test_config_mapped(self):
        self.assertIn('<meta name="rp:keys"', self.html); self.assertNotIn("new SlideFramework(", self.html)
        self.assertNotIn("data-remarp-id", self.html); self.assertNotIn("common/", self.html)
    def test_blocks_and_stubs(self):
        self.assertEqual(re.findall(r'data-rp-block="([^"]+)"', self.html), ["01-a", "02-b"])
        self.assertIn("index.html?b=02-b", (self.out / "02-b.html").read_text(encoding="utf-8"))
        self.assertIn("index.html#toc", (self.out / "toc.html").read_text(encoding="utf-8"))
    def test_reversed_metadata_with_equal_counts_keeps_titles_on_the_right_blocks(self):
        old = build_old_deck(tmp(), equal_blocks=True, reverse_metadata=True)
        html = (convert_to_tmp(old) / "index.html").read_text(encoding="utf-8")
        self.assertEqual(block_titles(html), {"01-a": TITLE_A, "02-b": TITLE_B})
    def test_signature_mismatch_stops(self):
        drop_last_slide(self.old / "02-b.html")
        with self.assertRaises(ConvertError): convert(self.old, tmp() / "x")
    def test_deferred_inputs_are_errors(self):
        for patch in (append_tail("deck.registerSlideAction(2, {down(){}});"),
                      append_tail_twice("window.__rpTips = 1;"),
                      add_img("common/line-art-scene/ink.js")):
            old = build_old_deck(tmp()); patch(old)
            self.assertTrue(convert(old, tmp() / "y")["errors"])
    def test_frozen_nested_page(self):
        self.assertTrue((self.out / "legacy-common/theme.css").is_file())
        self.assertIn("../legacy-common/theme.css", (self.out / "blog/post.html").read_text(encoding="utf-8"))
        self.assertEqual(self.rep["files"]["frozen_pages"], ["blog/post.html"])
    def test_toc_only_deck(self):
        old = build_old_deck(tmp()); make_toc_only(old)        # index.html becomes a TOC page without slides
        self.assertEqual(convert(old, tmp() / "t")["counts"]["slides"], 5)
    def test_report_outside_output(self):
        out = tmp() / "z"
        self.assertEqual(run_cli("convert", self.old, "-o", out, "--report", out / "r.json").returncode, 2)
class ConvertBrowserTests(V4Fixture):        # remarp_convert_browser_test.py; skips without Playwright
    def setUp(self):
        super().setUp(); self.old = build_old_deck(tmp()); self.out = tmp() / "v1"; convert(self.old, self.out)
    def test_effective_notes_round_trip(self):
        def notes(url): return self.open_url(url).evaluate("JSON.stringify(Object.fromEntries(Object.entries(deck.presenterNotes).map(([k, v]) => [k, typeof v === 'string' ? v.trim() : {text: v.text.trim(), timing: v.timing}])))")
        self.assertEqual(notes(self.serve(self.old) + "index.html"), notes(self.serve(self.out) + "index.html"))
    def test_block_stub_opens_block_relative_slide(self):
        p = self.open_url(self.serve(self.out) + "02-b.html#2"); self.assertEqual(self.active(p), 4)
    def test_nested_page_loads_its_css(self):
        p = self.open_url(self.serve(self.out) + "blog/post.html")
        self.assertTrue(p.evaluate("[...document.styleSheets].some(s => s.href && s.href.endsWith('legacy-common/theme.css') && s.cssRules.length > 0)"))
```

`test_tail_scripts_moved_after_theme_refresh` uses `after_deck(html)`, which returns the text after the closing tag of `.slide-deck`, found with `rp_html`.

- [ ] **Step 2: Run the tests and confirm they fail.**
- [ ] **Step 3: Implement `rp_convert.py` and the subcommand** to this plan's Global Constraints.
- [ ] **Step 4: Run them, plus the checker suites.** Run: `python3 tests/structure/remarp_convert_test.py && python3 tests/structure/remarp_convert_browser_test.py && python3 tests/structure/remarp_v1_check_test.py`. Expected: OK.
- [ ] **Step 5: Sync the packages and commit** with `git commit -m "feat(reactive-presentation): convert built decks to format v1 with a report"`.

### Task 3: `compare_screens.py`

**Files:**
- Create: `RP/scripts/compare_screens.py`
- Modify: `RP/scripts/measure_deck.py`: add the `FREEZE_CSS` constant and use it inside `_PREPARE_JS`. `_PREPARE_JS`'s behaviour does not change.
- Test: `tests/structure/compare_screens_test.py`, `tests/structure/test-compare-screens.sh`

**Interfaces:**
- `compare(old: Path, new: Path, out: Path, viewport=(1920, 1080), theme=None, threshold=0.001, max_steps=30, slides=None) -> dict` returns:
  - `{"slides": [{"index", "steps_old", "steps_new", "outcome_old", "outcome_new", "captures": [{"step", "ratio", "ok"}]}], "ok": bool, "errors": [...]}`.
  - On failure it writes `old-<i>-<s>.png`, `new-<i>-<s>.png` and `diff-<i>-<s>.png`.
  - It always writes `summary.json`.
- CLI: `python3 compare_screens.py <old-deck> <new-deck> --out DIR [--threshold] [--max-steps] [--theme light|dark] [--slides 3,7]`. Exit 0 when `ok`, otherwise 1.

- [ ] **Step 1: Write the failing tests.** They skip without Playwright.

```python
class CompareTests(unittest.TestCase):
    def setUp(self): self.old = build_old_deck(tmp()); self.new = tmp() / "v1"; convert(self.old, self.new)
    def test_converted_fixture_matches_at_every_step(self):
        r = compare(self.old, self.new, tmp() / "c")
        self.assertTrue(r["ok"], json.dumps(r, ensure_ascii=False)[:2000]); self.assertEqual(r["errors"], [])
        agenda = r["slides"][AGENDA_INDEX]; self.assertEqual(agenda["steps_old"], 3); self.assertEqual(agenda["steps_new"], 3)
    def test_block_of_colour_fails_only_that_slide(self):
        inject_css(self.new, f'[data-rp-id="{slide_id(self.new, 2)}"] .slide-body::after {{ content:""; position:absolute; left:0; top:0; width:400px; height:400px; background:#ff00ff; }}')
        r = compare(self.old, self.new, tmp() / "c")
        bad = sorted({s["index"] for s in r["slides"] if not all(c["ok"] for c in s["captures"])})
        self.assertEqual(bad, [2])
    def test_difference_at_an_intermediate_step_is_caught(self):
        break_agenda_second_state(self.new)          # the 2nd state's class change is removed in the converted copy
        r = compare(self.old, self.new, tmp() / "c")
        caps = r["slides"][AGENDA_INDEX]["captures"]
        self.assertTrue(caps[0]["ok"]); self.assertFalse(all(c["ok"] for c in caps[1:]))
```

- [ ] **Step 2: Run them and confirm they fail.**
- [ ] **Step 3: Implement.** Compare with Pillow's `ImageChops.difference` and each pixel's largest channel against 24.
- [ ] **Step 4: Run them, plus the measure regression suites** (`measure_runon_test.py` and `measure_step_marks_test.py`).
- [ ] **Step 5: Sync the packages and commit** with `git commit -m "feat(reactive-presentation): compare deck screens slide by slide and step by step"`.

### Task 4: `remarp_deck.py assets`

**Files:**
- Create: `RP/scripts/rp_assets.py`
- Modify: `RP/scripts/remarp_deck.py` (add `assets`)
- Test: `tests/structure/remarp_assets_test.py`, `tests/structure/test-remarp-assets.sh`

**Interfaces:**
- `CATEGORY_DIRS: Dict[str, str]` is the compiler's mapping from category alias to library directory, for example `services` to `Architecture-Service-Icons_07312025`. It is copied once from `remarp_to_slides.py:5085-5161`. A test asserts it equals the compiler's table while the compiler exists.
- `copy_icons(deck: Path, icon_root: Path = RP/"icons") -> List[str]`.
  - Scans `index.html` and `deck.css` for `assets/aws-icons/<category>/<file>`.
  - Finds each file by name under `icon_root/CATEGORY_DIRS[category]` with `rglob`, as the compiler does.
  - Resolved sources must stay inside `icon_root`, and targets inside `deck/assets/aws-icons/`.
  - Copies only missing files and returns the copied paths.
  - An unresolved reference is an error.
- `install_theme(deck: Path, extracted: Path) -> None` copies the output of `extract_pptx_theme.py` into `deck/theme/`.
- CLI: `python3 remarp_deck.py assets <deck-dir> [--icons] [--theme <extracted-dir>]`. Exit 1 on any unresolved icon, naming it.

- [ ] **Step 1: Write the failing tests.**
  - A real bundled service icon, referenced by its public path `assets/aws-icons/services/<name>.svg`, is copied.
  - A second run copies nothing.
  - A bad name exits 1 and names the path.
  - `../` in a reference is refused.
  - `--theme` installs `theme-override.css`.
  - `CATEGORY_DIRS` equals the compiler's table.
- [ ] **Step 2: Run the tests and confirm they fail.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run the tests and confirm they pass.**
- [ ] **Step 5: Sync the packages and commit** with `git commit -m "feat(reactive-presentation): copy referenced icons and a PPTX theme into a v1 deck"`.

### Task 5: Rust edit core

**Files:**
- Create in `tools/remarp-mac/core/src/deckedit/`:
  - `mod.rs`: types, `apply`, request parsing.
  - `scan.rs`: the byte-span scanner.
  - `ops.rs`: the six operations.
  - `fragment.rs`: the `set_text` grammar.
  - `ids.rs`: ID generation.
- Modify: `tools/remarp-mac/core/src/lib.rs`: add `pub mod deckedit;` and a `"deck_edit"` dispatch arm.
- Test: `tools/remarp-mac/core/tests/deckedit.rs`

**Interfaces:**
- Consumes:
  - `tests/fixtures/remarp-v1/spans/{input.html,expected.json}`
  - `tests/fixtures/remarp-v1/basic/`
  - `RP/framework/4.0/{contract.json,parts.html}`
  - `check_deck.py`, run through `remarp_core::python::run_process`
- Produces:
  - `pub fn scan(text: &str) -> Vec<Element>`, where `Element { tag, id, start, insert_at, start_tag_end, end: Option<usize>, parent: Option<usize>, excluded, attrs }`. Offsets are in bytes.
  - `pub enum Edit { SetText { id, before, html }, SetToken { id, before, group, value: Option<String> }, Move { id, before, to: usize }, Add { list, before, part, at: usize }, Delete { id, before }, Duplicate { id, before } }`.
  - `pub fn edit_from_json(v: &Value) -> Result<Edit, EditError>`.
  - `pub fn apply(text: &str, edit: &Edit, contract: &Value, parts: &str) -> Result<Applied, EditError>`, returning `Applied { text, new_ids }`.
  - `pub fn outer_hash(text: &str, id: &str) -> Option<String>`.
  - FFI: `{"op":"deck_edit","text":…,"edit":{"op":"set_text","id":…,"before":…,"html":…},"contract":{…},"parts":"…"}` returns `{"text":…,"new_ids":[…]}`.

- [ ] **Step 1: Write the failing tests.** Every test asserts concrete values.
  - **`scanner_matches_python_corpus`:** `scan(input)` filtered to elements with IDs equals `expected.json`, field by field.
  - **`set_text_replaces_inner_and_nothing_else`:** on `h2aa`, `html = "새 <b>제목</b> &amp; 끝"`.
    - The output equals `prefix + "새 <b>제목</b> &amp; 끝" + suffix`, where `prefix` and `suffix` are the original bytes outside the inner span.
    - The output differs from the input.
  - **`set_text_refusals`:**
    - The unit holding the `rp-detail` term gives `has_markup`.
    - `html = "<b class=x>a</b>"` gives `bad_fragment`.
    - In both cases the error leaves no output, and the input string is untouched.
  - **`stale_then_independent`:** compute hashes for `h2aa` and `h2bb` on the original.
    - Apply `set_text` to `h2aa`.
    - Then `set_text` with the old `h2aa` hash on the new text gives `stale`.
    - `set_text` with the `h2bb` hash on the new text succeeds.
  - **`set_token_rules`:**
    - `text-blue` to `text-red` in group `colour` leaves exactly one colour class.
    - `value: None` removes it.
    - An unknown class gives `unknown_token`.
    - An element with a `style` attribute gives `style_locked`.
  - **`move_add_delete_on_card_list`:**
    - Moving card 0 to index 2 gives the order `[c1, c2, c0]`, and every byte outside the list is unchanged.
    - Adding `card` at 1 gives 4 cards. `new_ids` has 3 entries (card, `h3`, `p`), each matching the pattern, and every ID in the file is unique.
    - Deleting the added card gives the original bytes back.
  - **`add_row_matches_columns`:** the new `tr` has as many `td` as the first row, and each has a new ID.
  - **`duplicate_rules`:**
    - Duplicating the script slide gives `scripted`.
    - Duplicating slide 0 puts the copy right after it, every ID in the copy is new, and the slide count is 6.
  - **`delete_last_slide_refused`:** deleting slides down to one, then the last one, gives `last_slide`.
  - **`crlf_korean_emoji_survive`:** on the span corpus, `set_text` on the unit after the emoji gives exact expected bytes, CRLF included.
  - **`results_pass_the_checker`:** for each successful operation above, write the output into a copy of `basic/` and run `python3 check_deck.py <copy> --json --fw-root RP/framework` with `run_process`. The exit code is 0 and the parsed JSON has no FAIL.
  - **`ffi_round_trip`:**
    - Serialize a valid `set_text` request, call `remarp_core::call`, parse the reply: `ok` is `true` and `result.text` contains the new heading.
    - The same request with `before` set to 64 zeros gives `ok` `false`, with an error starting `stale:`.
    - An unknown edit op gives an error starting `bad_index:` or `not_found:`, whichever the implementation defines; pin it in the test.
- [ ] **Step 2: Run them and confirm they fail.** Run: `cargo test --manifest-path tools/remarp-mac/core/Cargo.toml --test deckedit > "$TMPDIR/deckedit.log" 2>&1; grep -E "^test result|error\[" "$TMPDIR/deckedit.log"`. Expected: a compile error.
- [ ] **Step 3: Implement `deckedit`.** It follows the same scanner rules as `rp_html.scan`, working on bytes.
- [ ] **Step 4: Run the whole crate.** Run: `cargo test --manifest-path tools/remarp-mac/core/Cargo.toml > "$TMPDIR/core.log" 2>&1; grep -E "^test result|FAILED|panicked" "$TMPDIR/core.log"`. Expected: every `test result: ok`.
- [ ] **Step 5: Commit** with `git commit -m "feat(remarp-mac): patch v1 deck files by element ID in the core"`.

### Task 6: Pilot conversion and parity, run locally (no publish)

**Files:**
- Create: `docs/reference/2026-12-11-remarp-v1-pilot-local-run.md`. It records the commit SHAs, the commands, the report counts, errors and fill items, the parity summary, and the edit-core results.
- The record contains no URLs, account data or deck content beyond slide numbers, IDs and rule names.

`$SCRATCH` is a scratch directory outside both repositories, never `/tmp`.

- [ ] **Step 1: Copy the pilot.** Run: `git -C <reactive_presentation checkout> fetch && git -C <reactive_presentation checkout> archive origin/main multi-region-architecture | tar -x -C "$SCRATCH" && mv "$SCRATCH/multi-region-architecture" "$SCRATCH/pilot-old"`. Record the commit.
- [ ] **Step 2: Convert.** Run: `python3 RP/scripts/remarp_deck.py convert "$SCRATCH/pilot-old" -o "$SCRATCH/pilot-v1" --report "$SCRATCH/pilot-report.json"`.
  - Expected: exit 0, or 1 with errors.
  - Any converter fix gets a failing test in Task 2's suite before the fix lands.
- [ ] **Step 3: Check.** Run: `python3 RP/scripts/check_deck.py "$SCRATCH/pilot-v1" --json > "$SCRATCH/pilot-check.json"`. Expected: no FAIL.
- [ ] **Step 4: Compare screens.** Run: `python3 RP/scripts/compare_screens.py "$SCRATCH/pilot-old" "$SCRATCH/pilot-v1" --out "$SCRATCH/pilot-cmp" --theme dark`.
  - Expected: exit 0. Record every failure and its cause.
  - A deck over the threshold is not ready for stage 3.
- [ ] **Step 5: Run the edit core on the pilot.**
  - Pick from `targets` the first slide with `cards_in_lists >= 2` and `scripted == false`.
  - Apply one `set_text`, one `move` within its list and one `set_token`, through a throwaway `cargo run --example` that is not committed.
  - Re-run the checker and record the results.
- [ ] **Step 6: Write the record and commit** with `git commit -m "docs(remarp): pilot local conversion and parity run"`.

### Task 7: Authoring trial

**Files:**
- Create: `docs/reference/2026-12-11-remarp-v1-authoring-trial.md`

**Method** (fixed before any run, as the spec requires):
- **Runs.**
  - Every run is `claude -p --safe-mode --strict-mcp-config --output-format stream-json --verbose --no-session-persistence --permission-mode acceptEdits --model <model>`.
  - `--safe-mode` disables CLAUDE.md, skills, installed plugins, hooks and MCP servers while keeping normal auth, so the content plugin's write hooks cannot steer the run.
  - Do not use `--bare`: it reads auth only from `ANTHROPIC_API_KEY` or an `apiKeyHelper`, and this host signs in with OAuth.
  - Before Run A, a smoke run confirms that auth works and that the init event lists no plugins or MCP servers.
  - The model is recorded.
  - Each run starts a new session in its own folder, initialized with `git init` and an initial commit.
  - The prompt names `RP/references/deck-format-v1.md` (copied into the folder) and the target file. The author omits `data-rp-id`s; after each prompt the harness (not the model) runs `remarp_deck.py ids <folder>` and then the checks, and records the `ids` changes. The model's tokens therefore measure authoring only.
- **Tokens.** Record `input_tokens`, `cache_creation_input_tokens`, `cache_read_input_tokens` and `output_tokens` from the final `result` event. Keep the stream, so the tool calls show how the file was read.
- **Baseline.** A no-op run ("reply OK") in an empty folder. The bounds apply to each run's numbers minus the baseline.
- **Run A, a new deck: 4 prompts, each a new session on the same folder.**
  1. Skeleton: head, 3 empty blocks and a cover slide.
  2. Prompts 2 to 4 each add one block of 4 slides.
  - After each prompt, `check_deck.py` shows no FAIL. The outer bytes of every earlier block, saved before the prompt, are byte-identical after it.
- **Run B, an edit to the pilot: 1 prompt on a copy of `pilot-v1`.** Take the slide chosen in Task 6 Step 5, by its ID. The prompt asks to change its heading and its second card's text.
  - After it, every byte outside that slide's span is identical, and `check_deck.py` shows no FAIL.
- **Pass bounds.**
  - Run A passes when all 4 steps pass their checks.
  - Run B passes when:
    - output tokens are at most 3,900 (1.5x the measured 2.6K);
    - uncached plus cache-created input is at most 60,000;
    - the stream shows the file read by ranges or search, not whole.
  - If either run fails, the format gets a per-block authoring answer before stage 6 (spec, stage 1). The record says which run failed.

- [ ] **Step 1: Write the record's Method section, with these bounds, before any run.**
- [ ] **Step 2: Run the baseline and Run A, then record each step's tokens and checks.**
- [ ] **Step 3: Run B, then record its tokens, the bytes outside the slide span, the tool calls and the checker result.**
- [ ] **Step 4: Record the outcome against the bounds and commit** with `git commit -m "docs(remarp): v1 authoring trial"`.

## Rulings recorded for this plan

- **Deferred converter inputs fail closed** (spec scope note, 2026-12-11). These are the number-keyed rewrite, the shared-script dedupe, `line-art-scene` and non-slide page migration. If this ruling is wrong, the cost is one more converter task before stage 6. It cannot cause a silent bad conversion.
- **Slide-local scripts stay in place; only out-of-slide scripts move.** This is the lowest-risk choice for parity.
- **`set_text` covers only units with simple inline markup.** Units with `rp-detail` terms, links, images or SVG are not text-editable on screen in stage 5. The report's `text_editable_units` shows the coverage.
- **Trial records live in `docs/reference/`.** This follows the dated-evidence pattern of `docs/reference/2026-11-14-remarp-code-server-review.md`.
