# Remarp deck format v1, stage 1A: format, framework v4, serving, checker, IDs

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A hand-written v1 deck serves locally from a shared framework v4, presents with every overlay module, and passes the checker and the measured gate. A v1 deck is one `index.html` with stable IDs, in-slide notes and block markers.

**Architecture:**
- **Framework v4.** New module sources live under the skill's `framework/src/`. They are copied from `assets/`, changed for v1, and concatenated by a build script into `framework/4.0/`.
- **Serving.** One Python module answers `_fw/<ver>/<file>` with the edge's strict path match. `remarp_deck.py serve`, `measure_deck.py` and stage 1B's parity tool all use it.
- **Checking.** `check_deck.py` and `measure_deck.py` gain a v1 branch keyed on `data-rp-format="1"`.
- **IDs.** `remarp_deck.py ids` fills and repairs IDs through a span-preserving scanner (`rp_html.py`). Stage 1B's Rust edit core checks itself against that scanner using a shared fixture corpus.

**Tech Stack:** Python 3.9+ stdlib (scripts and tests). Playwright with Chromium for browser tests, which skip when absent as `tests/structure/reactive_*_test.py` do. Vanilla JS and CSS.

**Spec:** `docs/superpowers/specs/2026-12-11-remarp-html-source-design.md` (stage 1, including its scope note). Stage 1B (`2026-12-11-remarp-v1-stage1b-convert-edit.md`) consumes this plan's interfaces.

**Revision:** 2026-12-11. Two independent reviews (Codex and Claude) checked the first draft against the code. Their blockers are folded into the constraints and tests below.

## Global Constraints

`RP/` means `plugins/aws-content-plugin/skills/reactive-presentation/`.

**Unchanged:**
- `RP/assets/`, `RP/scripts/remarp_to_slides.py` and every existing `tests/structure/reactive_*` suite stay byte-identical. Old-format decks and the compiler use them until stage 6.
- On old-format decks, `check_deck.py` and `measure_deck.py` behave exactly as before, and their `RULE_IDS` stay as they are. The v1 rules go in a new `V1_RULE_IDS` tuple.

**Python:**
- New scripts run on Python 3.9, the Mac app's floor (`tools/remarp-mac/README.md:107`). Every new `.py` starts with `from __future__ import annotations` and uses only the stdlib. The one exception is Pillow, in stage 1B's parity tool.
- A script that imports a sibling module first runs `sys.path.insert(0, str(Path(__file__).resolve().parent))`. Three suites load the scripts by path through `importlib`: `check_deck_notes_test.py`, `measure_step_marks_test.py` and `measure_runon_test.py`. They are the regression check for every task that touches `check_deck.py` or `measure_deck.py`.
- Files are read and written without changing their line endings: `open(p, encoding="utf-8", newline="")`. Offsets in shared fixtures are UTF-8 byte offsets.

**Framework build:**
- Sources live in `RP/framework/src/`. `RP/scripts/build_framework.py` writes `RP/framework/4.0/`, and that output is committed.
- `build_framework.py --check` exits 1 when the committed output differs from a fresh build.
- `4.0` may change until stage 2 publishes it. After that it is write-once, and fixes ship as `4.1`.

**Document shape:** `<html lang="…" data-rp-format="1" data-rp-fw="<ver>">`, where `<ver>` matches `^[0-9]+\.[0-9]+$`. The head carries `<meta name="generator" content="remarp">`.

**Head:** the `V1_HEAD` rule checks the live framework elements and their order: an active `_fw` theme stylesheet link, a classic synchronous `_fw` remarp.js, any `deck.js` after it in `<head>` and also classic and synchronous, `data-rp-modules` tokens within the contract's `modules`, a non-empty `<html lang>`, and catalog meta formats (`rp:duration`, `rp:level` integers; `rp:date` `YYYY-MM-DD`).
- `_fw/<ver>/theme.css` comes before `theme/theme-override.css` and `deck.css`, when those exist.
- `_fw/<ver>/remarp.js` comes before `deck.js`. Neither has `defer`, `async` or `type="module"`.
- Other head elements may sit anywhere: inline `<style>`, GA4 or other third-party scripts, other meta.
- Every `_fw/` reference uses the `data-rp-fw` version and is the relative `_fw/…`, never `/_fw/` or `./_fw/`.
- `rp:` config meta may sit anywhere in `<head>`, because the framework reads it at `DOMContentLoaded` (see Startup).

**Configuration:** these replace the `new SlideFramework({…})` options.

| Source | Meaning |
|---|---|
| `<meta name="rp:footer">` | Footer text |
| `rp:header` | Header text. v4 treats it exactly as today's framework treats `header`. |
| `rp:logo`, `rp:logo-dark` | Paths relative to the deck |
| `rp:pagination` | `true` or `false`; default `false` |
| `rp:sidebar` | Default `true` |
| `rp:pen` | Default `true` |
| `rp:keys` | The JSON object that today's `window.__remarpKeys` holds |
| `<html data-rp-modules>` | A space-separated subset of `detail nav pen` |

- `detail` or `nav` implies `overlay`. Each named module is gated at its registration, so `pen` alone gives the pen and nothing else.
- When `data-rp-modules` is missing, none of the three modules load. Quiz, presenter, animation utils and fit are always on.

**Catalog meta:** `<title>`, `rp:description`, `rp:duration` (integer minutes), `rp:level` (integer) and `rp:date` (`YYYY-MM-DD`). There is no `rp:tags`.

**Blocks:**
- Markup: `<div class="rp-block" data-rp-block="<name>" data-rp-title="<text>" data-rp-minutes="<int>">`, where `<name>` matches `^[0-9]{2}-[a-z0-9-]+$`.
- A block is a direct child of `.slide-deck`, and every slide is a direct child of a block. CSS: `.rp-block { display: contents; }`.
- Overlay code that needs a slide's block reads it from `slide.closest('.rp-block')`. It falls back to the slide's own `data-block` and `data-block-title`.

**Slides:** an element with class `slide` that is a direct child of `.rp-block`: `<section>` in new decks, `<div>` in converted decks.

**IDs:**
- `data-rp-id` matches `^[a-z][a-z0-9]{3,5}$` and is unique in the document. The leading letter keeps an ID from ever looking like a `#<number>` address.
- Generation: 4 random characters, up to 64 tries; then 5; then 6. The source is a CSPRNG: `secrets` in Python, `uuid` v4 bytes in Rust.

**Edit units:** each carries `data-rp-id`.
- Every slide.
- The tags `h1`-`h6`, `p`, `li`, `td`, `th`, `figcaption`, `blockquote`, `dt` and `dd`.
- Any element whose class list contains `card`.
- Any element with `data-rp-part` or `data-rp-list`. A list container needs an ID because the edit core addresses lists by it. A `.rp-block` is addressed as `block:<name>` instead.
- Nothing inside `aside.notes`, `script`, `style`, `svg`, `canvas`, `template` or `.rp-detail-store` is an edit unit.
- An edit unit needs an explicit end tag. An implied close, such as `<p>a<p>b`, is `UNIT_UNCLOSED`.

**Lists and parts:**
- `data-rp-list` is a boolean attribute. Every element child of a list carries `data-rp-part` and `data-rp-id`.
- A `.rp-block` is implicitly a list of part `slide`.
- The parts are `card`, `item` (`li`), `row` (`tr`) and `slide`. Their templates live in `framework/<ver>/parts.html` as `<template data-rp-part="<name>">`, with `data-rp-id="@"` placeholders.

**Token classes:** listed in `contract.json`. An element carries at most one class per group.
- `colour`: `text-blue`, `text-green`, `text-orange`, `text-pink`, `text-purple`, `text-red`.
- `size`: `rp-size-sm`, `rp-size-lg`, `rp-size-xl`, which map to `--text-sm`, `--text-lg` and `--text-xl`.
- `emphasis`: `rp-em`, which is `font-weight: 700`.

**Notes:**
- At most one `<aside class="notes">` per slide, as a direct child of the slide.
- Its content is text plus `p`, `br`, `em`, `strong`, `ul`, `ol` and `li`. An optional `data-timing` works as on today's `template.notes`.
- The note is plain text: `p` and `li` boundaries and `br` become line breaks (runs collapsed, trimmed); a note without them is `aside.textContent.trim()`, the shape today's `template.notes` path produces. It is `{text, timing}` when `data-timing` is set.
- `aside.notes` is never rendered (`display: none !important`).
- It is kept out of the Cmd-K search index and out of fit and measurement. In the sidebar thumbnail copy and the presenter preview clone it is **emptied, not removed** (`textContent = ''`), because the presenter maps clicks back to the live slide by child-index paths (`presenter-view.js:944-963`). Removing a node would shift those paths. Cloned scripts are inert and stay where they are.
- The live note still reaches the presenter's notes pane.

**Startup:**
- `remarp.js` runs synchronously in `<head>`. It defines `window.Remarp` and constructs the framework instance at once, so `window.deck` exists for inline scripts.
- The instance's DOM work (`init`) runs on `DOMContentLoaded`, or at once when `document.readyState !== 'loading'`. There is exactly one initialization path. Meta and `data-rp-modules` are read inside `init`.
- Every module that touched the DOM at load time defers that work the same way.
- `animation-utils`' `refreshThemeColors()` runs again at the start of `init`.

**Slide scripts:**
- The API: `Remarp.onSlide(scriptOrSlide, { enter(slide), leave(slide), steps: { down(slide), up(slide), state(slide) } })`.
- Given a `<script>`, it binds to `script.closest('.slide')`. Registrations made before `init` are queued and bound in `init`.
- Handlers are kept in a `WeakMap` keyed by slide element. Every reader of today's `slideActions[index]` reads the `WeakMap` through the current slide element: `handleNavigationAction`, `getStepInfo`, `notifyStepChange` and the presenter's step info.
- `steps.down` and `steps.up` return `false` to fall through to the next or previous slide. Any other return value consumes the step.
- `steps.state` is optional and returns what today's `slideActions[i].state()` returns.
- `slide.__canvasStep`, which converted decks use, keeps working unchanged.
- Removed for decks: the `registerSlideAction` method and the `onSlideChange` and `presenterNotes` options.
- `window.deck` is still the framework instance, for `measure_deck.py`, `export_pptx.py` and the Mac app. `deck.presenterNotes` is filled from the asides in `init`.
- `slideId(slide)` returns `slide.dataset.rpId`, then `dataset.remarpId`, then the index. Hidden-slide and note-edit overrides therefore follow the slide's ID.

**Public API:** `window.Remarp` provides:
- `onSlide`.
- `go(indexOrId)`: a 0-based index or a `data-rp-id`.
- `current()`, which returns `{index, id, block}`.
- `on(event, fn)` for the events `change` and `step`. `change` calls `fn({index, id, block})`.
- `version`, which is `"4.0"`, and `deck`.

**Addresses:**
- `index.html#<n>` (1-based) or `index.html#<id>`.
- `index.html?b=<block>`: that block's first slide.
- `index.html?b=<block>#<n>`: the n-th slide of that block. This is how old per-block URLs counted.
- `index.html#toc`: the table of contents and timeline.
- After resolving `?b=`, the framework calls `history.replaceState` to `index.html#<global n>` and drops `b`, so a reload lands on the same slide.
- An unknown block, number or ID opens slide 1 and logs one `console.warn`.

**Checker patterns:**
- `NUMBERED_API` matches any of: `\b(registerSlideAction|onSlideChange)\b`, `\bpresenterNotes\s*[:=]`, `new SlideFramework\(`, `\bslideActions\s*\[`.
- `INDEX_COMPARE` matches only `\b(index|slideIndex|currentSlide|detail\.index)\s*[!=]==?\s*\d+`. A loop comparison such as `i === 0` is not a finding.

**Styles in v1:**
- The rules read from scanner attributes (any quoting), the deck's inline `<style>`, and `deck.css`. They do not read framework or `theme/` CSS.
- Any `style` attribute is `INLINE_STYLE`. Any raw `#hex`, `rgb(`, `rgba(` or `hsl(` colour is `RAW_HEX` or `RAW_RGBA`.
- These are FAIL for a new deck. They are WARN when `<html>` carries `data-rp-legacy-style`.
- `DOC_GET_BY_ID` (`document.getElementById` in a slide script) is FAIL. It is WARN under `data-rp-legacy-style`, or in a script carrying `data-rp-legacy`.

**Local serving:**
- The whole raw request path is validated first, with the query removed. Validation fails when the path does not percent-decode strictly (a malformed escape, or invalid UTF-8), contains `\`, or contains `%2f`, `%5c` or `%2e` in any case.
- Only after that does the server look at `_fw`. The path's last `_fw` segment must be followed by `<ver>/<file>`.
  - `<ver>` matches `^[0-9]+\.[0-9]+$`.
  - `<file>` is one or more segments matching `^[A-Za-z0-9._-]+$`, joined by single `/`, with no `.` or `..` segment.
  - The resolved file must lie inside `fw_root/<ver>/`.
- A path failing any of these rules is served as an ordinary deck path and never from `fw_root`. An unknown version answers 404.
- The server binds to `127.0.0.1` only.

**Fixtures:**
- Synthetic and kept in this repository. No test reads `reactive_presentation`.
- No em dash (U+2014) or middle dot (U+00B7) in fixture deck text.

**Browser tests:**
- After every key press, wait for `!deck.transitioning` (or poll the active index). Never press keys back to back.
- The presenter opens with `n`. `p` is the laser pointer.
- Wrappers follow `tests/structure/test-reactive-nav.sh`, including its `SKIPPED-ALL` to `# SKIP` handling.

**Packages:** a task that changes files under `plugins/` runs `python3 scripts/sync-codex-plugins.py` and then `--check`. The synchroniser picks up new directories such as `framework/` without changes.

**Hooks:** the plugin's Edit hook on `reactive-presentation/scripts/*` and `references/*` starts `eval-skill-behavior.py` in the background on each edit. Its output is not a task result and may be ignored.

**Docs and commits:** documentation is in English. The commit trailer is `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **The block wrapper.** These sites assume a slide's parent is `.slide-deck`:
   - `deck-overlay.js:42-48`, where `liveTerm` requires `slide.parentElement === deck`.
   - `deck-overlay.js:82-83`, including its `deck.children[...]` fallback.
   - `deck-nav.js:94-104`, which groups by block from slide data.
   - `deck-detail.js:69/183/199` and `presenter-view.js:897`.

   Task 3 tests the agenda groups, the detail panel and the presenter preview through the wrapper.
2. **`aside` is rendered; `template` is not.** Three places hide notes today and would let an aside through:
   - The search walker (`deck-nav.js:50`) excludes `template` generically.
   - The sidebar copies with `innerHTML` (`slide-framework.js:239`).
   - The presenter copies with `cloneNode` (`presenter-view.js:1245`).

   Task 3 asserts `notesonlyword` appears in none of the three.
3. **Head startup.** `init()` registering a `DOMContentLoaded` listener during that event's dispatch never runs. Meta parsed after the script is not readable at load. Task 3 asserts exactly one initialization and one set of controls.
4. **Positional leftovers.** The hash writer (`slide-framework.js:791`), `slideId()` (`:875`), and the readers of `slideActions[index]`. Task 4 moves a slide, reloads, and checks that its steps, address and hidden override follow its ID.
5. **The `_fw` boundary.** Malformed bytes before `_fw`, a query string, and sentinel files in both roots that show which root answered. Task 2 covers these.

---

### Task 1: Format contract, parts, reference doc and fixture deck

**Files:**
- Create: `RP/framework/src/contract.json`
- Create: `RP/framework/src/parts.html`
- Create: `RP/references/deck-format-v1.md`. It holds the Global Constraints above written for authors, plus the `index.html` example from the spec.
- Create: `tests/fixtures/remarp-v1/basic/index.html`, `basic/deck.css`, `basic/assets/pixel.svg`
- Test: `tests/structure/remarp_v1_contract_test.py`, `tests/structure/test-remarp-v1-contract.sh`

**Interfaces:**
- Produces `contract.json`, which has exactly these keys:
  - `format` (`1`), `idPattern`, `idLengths` (`[4,5,6]`).
  - `editUnitTags`, `editUnitClasses` (`["card"]`), `editUnitAttrs` (`["data-rp-part","data-rp-list"]`).
  - `excludedContainers` (`["aside.notes","script","style","svg","canvas","template",".rp-detail-store"]`).
  - `parts` (`["card","item","row","slide"]`), `tokens`, `modules` (`["detail","nav","pen"]`) and `noteTags`.
- Produces the fixture deck. Its head carries `rp:footer` set to `Fixture footer`, the catalog meta, `data-rp-modules="detail nav pen"`, and the exact head tags from Global Constraints.
- The fixture's content must keep `check_deck.py` clean:
  - Every note is 150 or more characters.
  - Every `h2` is 28 or fewer characters.
  - No note matches `OPERATING_PHRASES` (`check_deck.py:43-51`).
  - No `<style>` shadows a `theme.css` selector.

| Slide (index) | Block | Contents |
|---|---|---|
| 0 | `01-intro` (minutes `10`) | `<h2 data-rp-id="h2aa">`. The first `</p>` in the file closes this slide's body `<p data-rp-id=…>`. One `<p class="text-blue" …>`. |
| 1 | `01-intro` | `<h2 data-rp-id="h2bb">`. A `data-rp-list` grid of 3 cards, each written `class="card" data-rp-part="card" data-rp-id="…"`. A note containing `↓`. |
| 2 | `01-intro` | Two fragments. An `rp-detail` term with its `.rp-detail-store`. |
| 3 | `02-detail` (minutes `15`) | An inline `<script>Remarp.onSlide(document.currentScript, { enter(slide) { slide.querySelector(…) … }, steps: { down(slide) {…}, up(slide) {…} } })</script>` with 2 steps. The script sets `slide.dataset.step` to the number of steps consumed. |
| 4 | `02-detail` | A table whose `tbody` is a `data-rp-list` of `row` parts. A note containing `notesonlyword`. |

Tests read IDs by selector (the first card, the last slide, the step slide) instead of hard-coding them.

- [ ] **Step 1: Write the failing test.**

```python
class ContractTests(unittest.TestCase):
    def test_contract_keys_and_values(self):
        c = load(FW_SRC / "contract.json")
        self.assertEqual(c["idPattern"], "^[a-z][a-z0-9]{3,5}$")
        self.assertEqual(c["parts"], ["card", "item", "row", "slide"])
        self.assertEqual(c["tokens"]["size"], ["rp-size-sm", "rp-size-lg", "rp-size-xl"])
        self.assertEqual(c["editUnitAttrs"], ["data-rp-part", "data-rp-list"])
    def test_every_colour_token_exists_in_theme(self):
        css = (ASSETS / "theme.css").read_text(encoding="utf-8")
        for cls in load(FW_SRC / "contract.json")["tokens"]["colour"]:
            self.assertRegex(css, r"\." + re.escape(cls) + r"\b")
    def test_parts_file_has_one_template_per_part(self):
        names = re.findall(r'<template data-rp-part="([a-z]+)">', (FW_SRC / "parts.html").read_text(encoding="utf-8"))
        self.assertEqual(sorted(names), ["card", "item", "row", "slide"])
    def test_fixture_slide_table(self):
        t = (FIXTURE / "index.html").read_text(encoding="utf-8")
        self.assertEqual(re.findall(r'data-rp-block="([^"]+)"', t), ["01-intro", "02-detail"])
        self.assertIn('data-rp-minutes="10"', t); self.assertIn('class="card" data-rp-part="card" data-rp-id=', t)
        self.assertNotIn("—", t); self.assertNotIn("·", t)
```

- [ ] **Step 2: Run it and confirm it fails.** Run: `python3 tests/structure/remarp_v1_contract_test.py`. Expected: FAIL, because `contract.json` is not found.
- [ ] **Step 3: Write the contract, `parts.html`, the reference doc and the fixture.** The part templates:
  - `card`: `<div class="card" data-rp-part="card" data-rp-id="@"><h3 data-rp-id="@">제목</h3><p data-rp-id="@">내용</p></div>`
  - `item`: `<li data-rp-part="item" data-rp-id="@">항목</li>`
  - `row`: a `tr` with one `<td data-rp-id="@">`. The edit core repeats the cell to the table's column count.
  - `slide`: a `section.slide` with a header `h2`, an empty `slide-body` and an empty `aside.notes`.
- [ ] **Step 4: Run it and confirm it passes.**
- [ ] **Step 5: Add the `.sh` wrapper, sync the packages, commit.** Commit message: `feat(reactive-presentation): deck format v1 contract and fixture`.

### Task 2: Local `_fw` serving shared by every tool

**Files:**
- Create: `RP/scripts/rp_serve.py`
- Create: `RP/scripts/remarp_deck.py`, the subcommand entry point. This task adds `serve`.
- Modify: `RP/scripts/measure_deck.py:580-600`. Replace its private `QuietHandler` with `rp_serve.DeckServer`.
- Test: `tests/structure/remarp_serve_test.py`, `tests/structure/test-remarp-serve.sh`

**Interfaces:**
- `rp_serve.match_fw_path(raw_path: str) -> Optional[Tuple[str, str]]` returns `(ver, file)`.
- `class DeckServer(deck_dir: Path, fw_root: Path = DEFAULT_FW_ROOT, port: int = 0)` is a context manager. Its `.url` is `http://127.0.0.1:<port>/`.
- `DEFAULT_FW_ROOT = Path(__file__).resolve().parent.parent / "framework"`.
- CLI: `python3 remarp_deck.py serve <deck-dir> [--port N] [--fw-root DIR]`.

- [ ] **Step 1: Write the failing tests.**

```python
ACCEPT = [("x/_fw/4.0/remarp.js", ("4.0", "remarp.js")),
          ("/deck/_fw/4.0/line-art-scene/ink.js", ("4.0", "line-art-scene/ink.js")),
          ("/a/_fw/b/_fw/4.10/theme.css", ("4.10", "theme.css")),
          ("/d/_fw/4.0/remarp.js?v=1", ("4.0", "remarp.js"))]
REJECT = ["/_fw/4/remarp.js", "/_fw/4.0/../secret", "/_fw/4.0/./a.js", "/_fw/4.0/a//b.js",
          "/_fw/4.0/a%2fb.js", "/_fw/4.0/%2e%2e/x", "/_fw/4.0/a%5Cb", "/_fw/4.0/a\\b",
          "/_fw/4.0/%E0%A4%A", "/_fw/v4.0/a.js", "/_fw/4.0/", "/_fw/4.0/a b.js",
          "/x%2e%2e/_fw/4.0/remarp.js", "/bad%ZZ/_fw/4.0/remarp.js", "/%C3%28/_fw/4.0/remarp.js",
          "/a\\b/_fw/4.0/remarp.js"]
class MatchTests(unittest.TestCase):
    def test_accepts(self):
        for raw, want in ACCEPT: self.assertEqual(match_fw_path(raw), want, raw)
    def test_rejects(self):
        for raw in REJECT: self.assertIsNone(match_fw_path(raw), raw)
class ServerTests(unittest.TestCase):
    # fw_root/4.0/remarp.js = b"//FW-ROOT"; deck/_fw/4.0/remarp.js = b"//DECK-COPY" (a decoy in the deck)
    def test_fw_answers_from_fw_root(self):
        with DeckServer(deck, fw_root=fw) as s:
            self.assertEqual(get(s.url + "_fw/4.0/remarp.js"), (200, b"//FW-ROOT"))
            self.assertEqual(get(s.url + "sub/_fw/4.0/remarp.js"), (200, b"//FW-ROOT"))
    def test_rejected_path_never_reads_fw_root(self):
        with DeckServer(deck, fw_root=fw) as s:
            code, body = get(s.url + "x%2e%2e/_fw/4.0/remarp.js")
            self.assertNotEqual(body, b"//FW-ROOT")
    def test_unknown_version_and_deck_files(self):
        with DeckServer(deck, fw_root=fw) as s:
            self.assertEqual(get(s.url + "_fw/9.9/remarp.js")[0], 404)
            self.assertEqual(get(s.url + "assets/pixel.svg")[0], 200)
    def test_binds_loopback_only(self):
        with DeckServer(deck, fw_root=fw) as s: self.assertTrue(s.url.startswith("http://127.0.0.1:"))
```

- [ ] **Step 2: Run the tests and confirm they fail.** Run: `python3 tests/structure/remarp_serve_test.py`. Expected: `ModuleNotFoundError: rp_serve`.
- [ ] **Step 3: Implement `rp_serve.py` and `serve`, and switch `measure_deck.py` to `DeckServer`.**
  - Server: `ThreadingHTTPServer` with a quiet `SimpleHTTPRequestHandler` subclass whose `directory` is `deck_dir`.
  - Decoding: `urllib.parse.unquote(raw, errors="strict")`, after a regex check that every `%` starts a valid escape.
  - Containment: `resolved.relative_to(fw_root / ver)`.
  - `measure_deck.py`'s output does not change.
- [ ] **Step 4: Run the tests and the three regression suites.** Run: `python3 tests/structure/remarp_serve_test.py && python3 tests/structure/measure_runon_test.py && python3 tests/structure/measure_step_marks_test.py && python3 tests/structure/check_deck_notes_test.py`. Expected: OK.
- [ ] **Step 5: Sync the packages and commit.** Commit message: `feat(reactive-presentation): serve decks with the shared framework path`.

### Task 3: Framework v4: build, head startup, block wrapper, notes, module gating

**Files:**
- Create: `RP/framework/src/`. Copy these from `RP/assets/`, then edit them:
  - JS: `animation-utils`, `deck-overlay`, `deck-detail`, `deck-nav`, `deck-pen`, `slide-framework`, `quiz-component`, `presenter-view`, `export-utils`, `slide-renderer`.
  - CSS: `design-tokens`, `theme`, `deck-overlay`, `deck-detail`, `deck-nav`, `deck-pen`.
- Create: `RP/framework/src/v4.css`, with the `.rp-block`, `aside.notes`, `rp-size-*` and `rp-em` rules.
- Create: `RP/framework/src/remarp-start.js`, the tail chunk that constructs the instance.
- Create: `RP/framework/src/remarp-api.js`. In this task it provides `version`, `deck`, a queued `onSlide` that only stores registrations, `go`, `current` and `on`.
- Create: `RP/scripts/build_framework.py` and `RP/framework/4.0/`.
- Test:
  - `tests/structure/remarp_v4_build_test.py`: plain `unittest`, no browser.
  - `tests/structure/remarp_v4_fixture.py` and `tests/structure/remarp_v4_test.py`: browser.
  - `tests/structure/test-remarp-v4.sh`.

**Interfaces:**
- `framework/4.0/remarp.js` is the concatenation of, in order: `remarp-api.js` (so `Remarp` exists first), animation-utils, deck-overlay, deck-detail, deck-nav, deck-pen, slide-framework, quiz-component, presenter-view, `remarp-start.js` (constructs the instance).
- `framework/4.0/theme.css` is built in this order:
  1. The remote font `@import`s.
  2. design-tokens, inlined in place of its `@import`.
  3. theme.
  4. The overlay CSS files.
  5. `v4.css`.
- `framework/4.0/` also gets copies of `export-utils.js` and `slide-renderer.js` as they are, and of `contract.json` and `parts.html` from `src/`.
- CLI: `build_framework.py [--version 4.0] [--check]`.
- `remarp_v4_fixture.V4Fixture(unittest.TestCase)` provides:
  - `serve(deck_dir) -> url`.
  - `open(path="index.html", deck_dir=None) -> Page` and `open_url(url) -> Page`.
  - `active(page) -> int`.
  - `press(page, key)`, which waits for the transition.
  - `open_search(page, text)`, copied from `reactive_overlay_fixture.py`.
  - `open_presenter(page) -> Page`, which presses `n` inside `page.expect_popup()` and attaches error listeners.
  - `errors`, `warnings` and `presenter_errors`.

  By default it serves a temp copy of `basic/` with `fw_root=RP/framework`.

- [ ] **Step 1: Write the failing tests.**

```python
class BuildTests(unittest.TestCase):                    # remarp_v4_build_test.py, no browser
    def test_build_is_current(self): self.assertEqual(run_py(BUILD, "--check").returncode, 0)
    def test_artifacts_in_both_packages(self):
        for host in ("claude", "codex"):
            base = ROOT / f"packages/{host}/aws-content-plugin/skills/reactive-presentation/framework/4.0"
            for f in ("remarp.js", "theme.css", "contract.json", "parts.html"): self.assertTrue((base / f).is_file(), base / f)
class V4LoadTests(V4Fixture):
    def test_head_start_initializes_once(self):
        p = self.open()
        self.assertEqual(p.evaluate("document.querySelectorAll('.slide-deck .slide').length"), 5)
        self.assertEqual(p.evaluate("document.querySelectorAll('.slide-footer').length"), 1)
        self.assertEqual(p.evaluate("[Remarp.version, deck === Remarp.deck]"), ["4.0", True])
        self.assertEqual(self.errors, [])
    def test_navigation_through_wrapper(self):
        p = self.open()
        self.press(p, "ArrowRight"); self.press(p, "ArrowRight")
        self.assertEqual(self.active(p), 2)
    def test_agenda_groups_by_block(self):
        p = self.open(); p.hover("#rp-agenda-hotzone"); p.wait_for_selector("#rp-agenda", state="visible")
        titles = p.locator("#rp-agenda .rp-agenda-block-title").all_inner_texts()
        self.assertEqual(len(titles), 2)
    def test_detail_term_opens_on_live_slide(self):
        p = self.open("index.html#3")
        p.click(".slide.active .rp-detail[data-detail]"); p.wait_for_selector("#rp-detail-panel", state="visible")
    def test_notes_hidden_unsearchable_and_absent_from_copies(self):
        p = self.open()
        self.assertTrue(p.evaluate("[...document.querySelectorAll('.slide-deck aside.notes')].every(a => getComputedStyle(a).display === 'none')"))
        self.assertFalse(p.evaluate("[...document.querySelectorAll('.slide-sidebar .sidebar-thumb-content')].some(e => e.textContent.includes('notesonlyword'))"))
        self.open_search(p, "notesonlyword"); self.assertEqual(p.locator("#rp-search-results .rp-search-row").count(), 0)
        self.press(p, "End")                       # the last slide carries notesonlyword
        w = self.open_presenter(p)
        self.assertFalse(w.evaluate("[...document.querySelectorAll('.slide-preview')].some(e => e.textContent.includes('notesonlyword'))"))
        self.assertEqual(w.evaluate("document.querySelector('.slide-preview .slide').children.length"),
                         p.evaluate("document.querySelector('.slide.active').children.length"))   # paths stay aligned
    def test_notes_reach_framework(self):
        self.assertIn("↓", self.open().evaluate("deck.presenterNotes[2]"))
    def test_modules_are_gated_one_by_one(self):
        for mods, nav, detail, pen in [("", False, False, False), ("pen", False, False, True),
                                       ("nav", True, False, False), ("detail", False, True, False)]:
            p = self.open(deck_dir=with_modules(mods))
            self.assertEqual(p.evaluate("[!!document.querySelector('#rp-agenda-hotzone'), !!document.querySelector('#rp-detail-panel'), PEN_ACTIVE_JS]"), [nav, detail, pen], mods)
    def test_meta_config(self):
        self.assertEqual(self.open().evaluate("document.querySelector('.slide-footer').textContent.trim()"), "Fixture footer")
```

Notes for `test_modules_are_gated_one_by_one`:
- `with_modules(mods)` writes a copy of the fixture with `data-rp-modules` set to `mods`.
- `deck-detail.js:296-309` creates the detail panel at init, so its presence alone shows the module registered.
- `deck-pen.js:930` always defines `window.DeckPen`, so its existence proves nothing. `PEN_ACTIVE_JS` asserts on the pen controller itself: read `deck-pen.js:900-942` and test whether the overlay registered the pen module (for example, that pressing the pen shortcut adds the pen's canvas to the page).

- [ ] **Step 2: Run the tests and confirm they fail.** Run: `python3 tests/structure/remarp_v4_build_test.py; python3 tests/structure/remarp_v4_test.py`. Expected: FAIL.
- [ ] **Step 3: Copy the sources, make these v4 edits, and write the build.**
  - **Startup** as in Global Constraints. The instance is constructed by a small tail chunk, `framework/src/remarp-start.js`, concatenated last, after `presenter-view`. It cannot be constructed in `remarp-api.js`, which comes first: `class SlideFramework` is not defined yet there, and the call would throw a TDZ `ReferenceError`. The tail chunk runs `init` once by the `readyState` rule. Delete `registerSlideAction` and the `presenterNotes` and `onSlideChange` options. Read the `rp:` meta in `init`.
  - **Wrapper:**
    - `deck-overlay.js:42-48`: `liveTerm` accepts `slide.closest('.slide-deck') === deck`.
    - `deck-overlay.js:82-83`: match `:scope > .slide.active, :scope > .rp-block > .slide.active`. The fallback uses `deck.slides[deck.currentSlide]`.
    - The selectors at `deck-nav.js:95`, `deck-detail.js:69/183/199` and `presenter-view.js:897` also accept `> .rp-block > .slide`.
    - `deck-nav.js` `buildIndex` reads the block from `slide.closest('.rp-block')` first.
  - **Notes:**
    - The harvest reads `aside.notes` and keeps the `template.notes` branch.
    - The search walker at `deck-nav.js:50` also rejects `aside.notes`.
    - The sidebar copy (`slide-framework.js:239`) and the presenter clone (`presenter-view.js:1245`) empty every `aside.notes` in the copy and remove nothing, so child-index paths stay aligned.
  - **Modules:** `deck-detail`, `deck-nav` and `deck-pen` each register only when named in `data-rp-modules`. The overlay registers when `detail` or `nav` is named.
  - **Colours:** `refreshThemeColors()` runs at the start of `init`.
- [ ] **Step 4: Build and run the tests.** Run: `python3 RP/scripts/build_framework.py && python3 scripts/sync-codex-plugins.py && python3 tests/structure/remarp_v4_build_test.py && python3 tests/structure/remarp_v4_test.py`. Expected: OK.
- [ ] **Step 5: Confirm `assets/` is untouched, check the sync, commit.**
  - Run: `git diff --quiet origin/main -- RP/assets && echo unchanged`.
  - Run: `python3 scripts/sync-codex-plugins.py --check`.
  - Commit message: `feat(reactive-presentation): framework v4 built from shared sources`.

### Task 4: Slide scripts, step dispatch, addresses, ID-keyed overrides, table of contents

**Files:**
- Modify: `RP/framework/src/remarp-api.js`: binding and `steps`.
- Modify: `RP/framework/src/slide-framework.js`: the `WeakMap` readers, routing, `replaceState`, `slideId`, and the TOC and timeline overlay.
- Rebuild: `RP/framework/4.0/`.
- Test: `tests/structure/remarp_v4_api_test.py`, added to `test-remarp-v4.sh`.

**Interfaces:**
- Consumes: `V4Fixture` from Task 3.
- Produces:
  - The `Remarp` API, the addresses and `slideId` as given in Global Constraints.
  - The TOC overlay `.rp-toc`. It has one `.rp-toc-block` per block, showing the block title and `<minutes>분`, and a `.rp-toc-total` showing the sum.

- [ ] **Step 1: Write the failing tests.**

```python
class V4ApiTests(V4Fixture):
    def step_id(self, p): return p.evaluate("document.querySelector('[data-rp-block=\"02-detail\"] > .slide').dataset.rpId")
    def test_steps_consume_then_fall_through(self):
        p = self.open("index.html#4"); sid = self.step_id(p)
        self.press(p, "ArrowDown"); self.press(p, "ArrowDown")
        self.assertEqual(p.evaluate(f"document.querySelector('[data-rp-id=\"{sid}\"]').dataset.step"), "2")
        self.press(p, "ArrowDown"); self.assertEqual(self.active(p), 4)
    def test_steps_and_overrides_follow_the_slide_after_reorder(self):
        d = self.deck_copy(); move_step_slide(d, to_index=0)       # bytes moved in index.html; one server for the whole test
        p = self.open(deck_dir=d); sid = p.evaluate("document.querySelector('.slide').dataset.rpId")
        self.press(p, "ArrowDown"); self.assertEqual(p.evaluate("document.querySelector('.slide').dataset.step"), "1")
        p.evaluate("Remarp.go(1)"); self.press(p, "ArrowDown"); self.assertEqual(self.active(p), 2)   # old slide 0: no steps, no fragments
        p.evaluate(f"HIDE_BY_ID('{sid}')")
        move_step_slide(d, to_index=4); p.reload()                 # same origin and path, so localStorage carries over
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
```

Notes on the tests:
- `HIDE_BY_ID` and `IS_HIDDEN_BY_ID` are small JS helpers in the fixture that call the framework's existing hidden-slide methods (`slide-framework.js:875-880`; read the real method names). The hidden key is `'rp-hidden:' + location.pathname`, which is why the test keeps one server and one path.
- `move_step_slide` rewrites `index.html` in place in the served copy, not in the DOM, so the reload proves the persisted keys.
- `V4Fixture.deck_copy()` returns a fresh temp copy of `basic/`; `open(deck_dir=d)` reuses one server per directory.

- [ ] **Step 2: Run the tests and confirm they fail.** Run: `python3 tests/structure/remarp_v4_api_test.py`.
- [ ] **Step 3: Implement.**
  - Every read of `slideActions[...]` goes through the current slide's `WeakMap` entry. `getStepInfo` uses `steps.state`.
  - `showSlide` writes `#<global n>`. Resolving `?b=` calls `replaceState` once.
- [ ] **Step 4: Build and run the v4 suites.** Run: `python3 RP/scripts/build_framework.py && python3 scripts/sync-codex-plugins.py && python3 tests/structure/remarp_v4_test.py && python3 tests/structure/remarp_v4_api_test.py`. Expected: OK.
- [ ] **Step 5: Check the sync and commit.** Commit message: `feat(reactive-presentation): Remarp.onSlide, ID-keyed state, block addresses and timeline`.

### Task 5: Span scanner and the v1 branch of the checker and the measured gate

**Files:**
- Create: `RP/scripts/rp_html.py`
- Modify: `RP/scripts/check_deck.py`:
  - `discover` routes by `data-rp-format="1"` and skips `rp:stub` files.
  - Add the v1 contract branch.
  - The content rules run on scanner slide spans.
  - Add `--fw-root DIR` (default `rp_serve.DEFAULT_FW_ROOT`), used by `BROKEN_REF` for `_fw/`.
- Modify: `RP/scripts/measure_deck.py`: `discover` accepts `data-rp-format="1"` and skips stubs.
- Create: `tests/fixtures/remarp-v1/spans/input.html`, `expected.json` and `tests/fixtures/remarp-v1/golden-old-check.json`.
- Test: `tests/structure/rp_html_test.py`, `tests/structure/remarp_v1_check_test.py`, `tests/structure/remarp_v1_measure_test.py` (browser), `tests/structure/test-remarp-v1-check.sh`.

**Interfaces:**
- `rp_html.scan(text: str) -> List[Element]`. `Element` is a dataclass whose fields are all `str` indexes or values:
  - `tag` (lower case), `attrs: Dict[str, Optional[str]]`, `id`.
  - `start`.
  - `insert_at`: the index of the `>` that closes the start tag, or of the `/` in `/>`.
  - `start_tag_end`: the index after `>`.
  - `end`: the index after the close tag, or `None`.
  - `parent: Optional[int]` and `excluded: bool`.
- `rp_html.slides(elements) -> List[Element]` returns the elements with class `slide` whose parent has class `rp-block`.
- `is_edit_unit(el, contract) -> bool`, `load_contract(fw_root: Path, ver: str) -> dict`, `new_id(taken: Set[str]) -> str`.
- `expected.json` is a hand-written list of `{tag, id, start, insert_at, start_tag_end, end}` in UTF-8 bytes, for every element in `input.html` that carries `data-rp-id`.
- `input.html` contains:
  - CRLF line endings, and Korean and emoji text.
  - Single-quoted, unquoted and valueless attributes, and `>` inside a quoted value.
  - `<script>` text containing `</div>`, and a comment containing a tag.
  - Uppercase tags, a `/>` start tag, and one edit unit immediately after another.
- `input.html` is committed with `-text` in `tests/fixtures/remarp-v1/.gitattributes`.
- `V1_RULE_IDS = ('V1_HEAD','V1_FW_PIN','ID_MISSING','ID_DUPLICATE','ID_FORMAT','UNIT_UNCLOSED','LIST_CHILD','UNKNOWN_PART','NOTES_SHAPE','BLOCK_META','NUMBERED_API','INDEX_COMPARE','DOC_GET_BY_ID','TOKEN_CONFLICT')`.

- [ ] **Step 1: Write the failing tests.**

```python
class ScanTests(unittest.TestCase):
    def test_matches_expected_spans(self):
        raw = SPANS_IN.read_bytes(); text = raw.decode("utf-8")
        self.assertIn(b"\r\n", raw)
        got = [to_bytes(text, e) for e in scan(text) if e.id]
        self.assertEqual(got, json.loads(SPANS_OUT.read_text(encoding="utf-8")))
class CheckV1Tests(unittest.TestCase):
    def test_fixture_is_clean(self): self.assertEqual(findings(FIXTURE), [])
    def test_rules(self):
        cases = {
          "ID_MISSING":    ('<h2 data-rp-id="h2aa">', '<h2>'),
          "ID_DUPLICATE":  ('data-rp-id="h2bb"', 'data-rp-id="h2aa"'),
          "ID_FORMAT":     ('data-rp-id="h2aa"', 'data-rp-id="1234"'),
          "UNIT_UNCLOSED": ('</p>', ''),
          "LIST_CHILD":    ('data-rp-part="card" ', ''),
          "UNKNOWN_PART":  ('data-rp-part="card"', 'data-rp-part="hero"'),
          "NOTES_SHAPE":   ('</aside>', '</aside><aside class="notes">x</aside>'),
          "BLOCK_META":    ('data-rp-minutes="10"', 'data-rp-minutes="ten"'),
          "V1_HEAD":       ('<script src="_fw/4.0/remarp.js"></script>', '<script defer src="_fw/4.0/remarp.js"></script>'),
          "V1_FW_PIN":     ('href="_fw/4.0/theme.css"', 'href="_fw/4.1/theme.css"'),
          "NUMBERED_API":  ('Remarp.onSlide(', 'deck.registerSlideAction(3, '),
          "INDEX_COMPARE": ('enter(slide) {', 'enter(slide) { if (currentSlide === 3) {} '),
          "DOC_GET_BY_ID": ('slide.querySelector(', 'document.getElementById('),
          "TOKEN_CONFLICT":('class="text-blue"', 'class="text-blue text-red"'),
          "INLINE_STYLE":  ('class="text-blue"', "class=\"text-blue\" style='color:var(--accent)'"),
          "RAW_RGBA":      ('class="text-blue"', 'class="text-blue" style="color:rgba(0,0,0,.5)"'),
        }
        for rule, (old, new) in cases.items():
            self.assertIn(rule, fail_rules(mutate(FIXTURE, old, new)), rule)
    def test_loop_compare_and_extra_head_elements_are_clean(self):
        d = mutate(FIXTURE, 'enter(slide) {', 'enter(slide) { for (let i = 0; i < 3; i++) { if (i === 0) {} } ')
        d = mutate(d, '<title>', '<style>.x{margin:0}</style><script async src="https://example.com/a.js"></script><title>')
        self.assertEqual(fail_rules(d), [])
    def test_raw_colour_in_deck_css_fails(self):
        self.assertIn("RAW_HEX", fail_rules(mutate_file(FIXTURE, "deck.css", "", ".x { color: #ff0000; }")))
    def test_legacy_downgrades(self):
        d = mutate(FIXTURE, '<html ', '<html data-rp-legacy-style ')
        d = mutate(d, 'class="card" data-rp-part', 'class="card" style="color:#ff0000" data-rp-part')
        d = mutate(d, 'slide.querySelector(', 'document.getElementById(')
        self.assertEqual(fail_rules(d), [])
        self.assertTrue({"INLINE_STYLE", "RAW_HEX", "DOC_GET_BY_ID"} <= set(warn_rules(d)))
    def test_content_rules_see_v1_slides(self):
        d = mutate_re(FIXTURE, r'<h2 data-rp-id="h2bb">.*?</h2>', '<h2 data-rp-id="h2bb">' + "가" * 40 + '</h2>')
        row = [f for f in findings(d) if f["rule"] == "TITLE_LENGTH"]
        self.assertEqual(row[0]["slide"], 2)
    def test_old_format_unchanged(self):
        for deck in (EXAMPLE_ASSEMBLED, EXAMPLE_ASSEMBLED_WITH_KNOWN_FINDING):
            self.assertEqual(run_check(deck, "--json", "--skill-assets", BASE_ASSETS), GOLDEN_OLD[deck.name])
```

Test inputs:
- `BASE_ASSETS` is `origin/main`'s `RP/assets`, extracted with `git archive` into a temp dir. Both the base checker and the new checker get `--skill-assets BASE_ASSETS`.
- `EXAMPLE_ASSEMBLED` is `RP/assets/example-deck` plus `common/`, assembled as its header comment describes (`RP/assets/example-deck/index.html:7`).
- `EXAMPLE_ASSEMBLED_WITH_KNOWN_FINDING` is the same deck with one note shortened so that it triggers `SHORT_NOTES`.
- The golden file stores both outputs. The test also asserts each exit code.
- `mutate` replaces the first match and asserts that the old text exists.
- `mutate_re` replaces the first regex match of the whole `h2bb` element, so the document stays well formed.

```python
class MeasureV1Tests(V4Fixture):                       # remarp_v1_measure_test.py
    def test_measure_runs_on_a_v1_directory(self):
        r = run_py(MEASURE, str(FIXTURE), "--json", "--viewports", "1280x720", "--themes", "light")
        self.assertNotEqual(r.returncode, 2, r.stderr)
        self.assertEqual([f for f in json.loads(r.stdout) if f["severity"] == "FAIL"], [])
```

- [ ] **Step 2: Capture the golden from the base checker, then confirm the new tests fail.**
  - Save `git show origin/main:RP/scripts/check_deck.py` to `$TMPDIR`.
  - Run it with `--skill-assets BASE_ASSETS` on both decks. Save the outputs, with their exit codes, to `golden-old-check.json`.
  - Run the three new test files. Expected: FAIL.
- [ ] **Step 3: Implement the scanner, `expected.json`, the checker branch and the measure discovery.**
  - The scanner is a hand-written tokenizer, not `html.parser`, because it must report exact indexes. It handles comments, `<!DOCTYPE>`, raw-text elements (`script`, `style`, `textarea`, `title`) and void elements. An unmatched start tag gets `end=None`.
  - Write `expected.json` by reading `input.html` by hand. Never generate it by running `scan`.
  - The v1 branch reuses these content rules: `MISSING_NOTES`, `SHORT_NOTES`, `QUIZ_NO_ANSWER`, `CANVAS_WIRING`, `FRAGMENT_GAPS`, `RAW_HEX`, `RAW_RGBA`, `INLINE_STYLE`, `OFF_SCALE`, `PX_FONT`, `TITLE_LENGTH`, `BROKEN_REF`, `THEME_DUP`, `NOTE_OPERATING_INSTRUCTION`, `NOTE_MARK_IN_META`.
  - In the v1 branch those rules run with `rp_html.slides` spans, read notes from `aside.notes`, and apply the v1 style rules above.
  - The v1 branch skips `NO_THEME_CSS`, `MISSING_SCRIPT`, `FRAMEWORK_COUNT`, `PRESENTER_KEYS`, `MISSING_OVERLAY` and `STALE_COMMON`.
- [ ] **Step 4: Run the new tests and the three regression suites.** Run: `python3 tests/structure/rp_html_test.py && python3 tests/structure/remarp_v1_check_test.py && python3 tests/structure/remarp_v1_measure_test.py && python3 tests/structure/check_deck_notes_test.py && python3 tests/structure/measure_runon_test.py && python3 tests/structure/measure_step_marks_test.py`. Expected: OK.
- [ ] **Step 5: Sync, check, commit.** Commit message: `feat(reactive-presentation): check and measure v1 decks`.

### Task 6: `remarp_deck.py ids`, which fills and repairs IDs

**Files:**
- Create: `RP/scripts/rp_ids.py`
- Modify: `RP/scripts/remarp_deck.py` to add `ids`.
- Test: `tests/structure/remarp_ids_test.py`, `tests/structure/test-remarp-ids.sh`

**Interfaces:**
- `fill_ids(text: str, contract: dict, base: Optional[str] = None) -> Tuple[str, List[str]]` returns the new text and a list of changes, such as `"added q7k2"` or `"renumbered h2aa -> q7k2"`. It raises `AmbiguousDuplicate(id, candidates)` when it cannot decide.
- CLI: `python3 remarp_deck.py ids <deck-dir> [--base <file>] [--check]`. Exit codes:
  - 0: nothing to change, or the changes were written.
  - 1: under `--check`, changes are needed.
  - 3: `AmbiguousDuplicate`; the candidates are printed.

- [ ] **Step 1: Write the failing tests.**

```python
class IdsTests(unittest.TestCase):
    def test_inserts_before_the_closing_bracket_only(self):
        for tag, want in [("<p class='a b'>", "<p class='a b' data-rp-id=\"{}\">"),
                          ("<p class=a>", "<p class=a data-rp-id=\"{}\">"),
                          ('<p title="x>y">', '<p title="x>y" data-rp-id="{}">'),
                          ("<P>", '<P data-rp-id="{}">'),
                          ("<p\r\n  class=\"a\">", '<p\r\n  class="a" data-rp-id="{}">')]:
            src = wrap(tag + "한국어 😀</p>")
            out, ch = fill_ids(src, C); new = ch[0].split()[-1]
            self.assertEqual(out, src.replace(tag, want.format(new), 1), tag)
    def test_only_attribute_insertions(self):
        src = FIXTURE_TEXT.replace(' data-rp-id="h2aa"', '', 1)
        out, ch = fill_ids(src, C); self.assertEqual(len(ch), 1); self.assertEqual(strip_ids(out), strip_ids(src))
    def test_line_endings_survive_the_cli(self):
        d = deck_copy_with_crlf_and_missing_id(); run_cli("ids", d)
        self.assertIn(b"\r\n", (d / "index.html").read_bytes())
    def test_duplicate_keeps_occurrence_matching_base(self):
        copied = duplicate_first_card_with_same_id(FIXTURE_TEXT)
        out, ch = fill_ids(copied, C, base=FIXTURE_TEXT)
        self.assertIn(f'data-rp-id="{FIRST_CARD_ID}"', first_card(out)); self.assertTrue(ch[0].startswith(f"renumbered {FIRST_CARD_ID} -> "))
    def test_duplicate_without_base_is_ambiguous(self):
        with self.assertRaises(AmbiguousDuplicate): fill_ids(duplicate_first_card_with_same_id(FIXTURE_TEXT), C)
    def test_cli_check(self):
        self.assertEqual(run_cli("ids", deck_missing_one_id(), "--check").returncode, 1)
        self.assertEqual(run_cli("ids", FIXTURE, "--check").returncode, 0)
```

Which duplicate keeps the ID:
- Compare each occurrence's outer HTML with the base element's outer HTML, with every `data-rp-id` value blanked on both sides. The one that matches keeps the ID.
- If no occurrence matches, or more than one does, raise `AmbiguousDuplicate`.
- Every other occurrence gets a new ID.

- [ ] **Step 2: Run the tests and confirm they fail.**
- [ ] **Step 3: Implement.** Insert ` data-rp-id="<id>"` at `insert_at`. Apply insertions from the end of the text toward the start, so earlier indexes stay valid. Read and write with `newline=""`.
- [ ] **Step 4: Run the tests and the full suite.** Run: `python3 tests/structure/remarp_ids_test.py && bash tests/run-all.sh > "$TMPDIR/run-all.log" 2>&1; grep -E "^# Results|^not ok" "$TMPDIR/run-all.log"`. Expected: `0 failed`. Report any `not ok` that also fails on `origin/main`.
- [ ] **Step 5: Sync the packages, run the host checks, commit.** Run: `python3 scripts/sync-codex-plugins.py --check && python3 scripts/test-plugins.py && python3 scripts/test-codex-plugins.py`. Commit message: `feat(reactive-presentation): fill and repair deck IDs`.

## Rulings recorded for this plan

- **v4 base.** v4 starts from `assets/` (spec amended 2026-12-11). If that is wrong, a deck-only feature found by the pilot's parity check ships in `4.1`.
- **Command location.** The commands live in the skill as `scripts/remarp_deck.py`, and the platform CLI `remarp` gains aliases in stage 2. If that is wrong, the cost is renaming one entry point.
- **Overlay modules are opt-in and gated at registration.** This keeps converted decks looking like their originals.
- **`steps.state` is added to `onSlide`.** The step cue and the presenter keep their step info for v1 slides.
