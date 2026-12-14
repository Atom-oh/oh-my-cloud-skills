# Presenting HTML Decks Not Built by Remarp — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Remarp Mac app opens and presents single-page HTML decks that reactive-presentation did not build, from a local file or a URL, without changing the original.

**Architecture:** An injected adapter (`app/compat.js`) finds a deck's slide group in WebKit and drives the deck's own keys and `#n` address. The app reaches either the Remarp runtime `deck` or that adapter through one JS accessor, `__remarpApi()`. A local import stages a not-yet-current generation; the app probes the staged copy offscreen and then commits it with the probed slides, or discards it. A URL is probed at its address.

**Tech Stack:** Rust core (`tools/remarp-mac/core`), Swift/AppKit + WebKit app (`tools/remarp-mac/app/Sources`), plain ES5 JavaScript injected scripts.

**Spec:** `docs/superpowers/specs/2026-12-11-remarp-mac-foreign-html-decks-design.md`

## Global Constraints

- The original file is only read; nothing is written next to it or into it.
- A Remarp deck behaves exactly as before. The adapter is used only when `typeof deck === 'undefined' || typeof deck.showSlide !== 'function'`.
- The adapter never assigns a page global other than `window.__remarpApi`, `window.__remarpProbe` and its own private state.
- Copies stay offline under the existing `POLICY`. Remote font links are stripped; any other remote resource refuses the import with its address.
- User-facing copy, verbatim:
  - refusal: `이 HTML에서 슬라이드를 찾지 못해 발표할 수 없습니다.`
  - notice: `Remarp로 만든 HTML이 아니라 발표 전용으로 열었습니다. 슬라이드 N장을 찾았습니다.` (N = slide count)
- JavaScript stays ES5 (`var`, `function`), like `presenter.js`.
- Paths below are relative to `tools/remarp-mac/` unless they start with `docs/` or `CHANGELOG.md`.

## Review Focus

1. A deck that listens for keys only on a focused element ignores the synthetic keys. The self-test must refuse it, not open it frozen. Covered in Task 2: `keys-ignored.html` is refused.
2. While a fade transition runs, two slides are visible at once. `currentSlide` must keep the last index it settled on, not jump to -1 or 0. Covered in Task 2: `fade.html`.
3. A deck that moves by itself (a click on the Toss deck's stage halves) must be followed by the sidebar and the notes. Covered in Task 5: a page-initiated move is followed.
4. A large single-file deck (the AWS deck, 4.3 MB with inline `data:` images) must import without the scan rejecting `data:` URIs. Covered in Task 1: a `data:` image fixture imports.
5. A page-level `<div id="deck">` must not switch the adapter off or fool the readiness check. Covered in Task 2 (`id-deck.html`) and Task 3 (readiness).

---

### Task 1: Core — foreign packaging and a probe stage/commit/discard

**Files:**
- Modify: `core/src/build.rs` (`with_policy`)
- Modify: `core/src/htmldeck.rs` (add `foreign_package`)
- Modify: `core/src/library.rs` (`import_html`, new `stage_probe`, `commit_probe`, `discard_probe`)
- Modify: `core/src/lib.rs` (dispatch `commit_probe`, `discard_probe`)
- Test: `core/tests/htmldeck.rs`, `core/tests/build.rs`

**Interfaces:**
- Produces: `htmldeck::foreign_package(path: &Path, text: &str) -> Result<Files, String>`.
- Produces: `import` / `reload` of a non-Remarp HTML file returns `{"probe": {"id": String, "generation": String, "entry": String}}` instead of a deck. `entry` is the absolute path of `<folder>/<generation>/public/index.html`, which the existing `address` op turns into a URL. A reload stages into its existing working copy and leaves `head.json` unchanged.
- Produces: op `commit_probe {id, generation, slides: [{title, notes}]}` → the deck view (same JSON as `open`) with `editable: false` and `notice` set to the notice copy.
- Produces: op `discard_probe {id, generation}` → `null`. It removes the generation, and also the working-copy folder when the folder has no `head.json` (a fresh import).
- The pending meta (title, origin) is kept in `<generation>/pending.json` between stage and commit; commit deletes it.

- [ ] **Step 1: Write the failing tests.** Replace `html_not_made_by_remarp_is_refused` in `core/tests/htmldeck.rs` with:
  - `foreign_html_stages_a_probe_and_leaves_the_original`: import `page.html` (two `<div class="slide">` and a local `img/a.png`). Assert the result has `probe.id`, `probe.generation` and `probe.entry`, that `entry` exists and ends in `public/index.html`, that `public/img/a.png` was copied, that `head.json` is absent, and that the original's bytes are unchanged.
  - `commit_probe_makes_a_presenting_only_deck`: stage, then `commit_probe` with two slides. Assert `editable == false`, the slide titles and notes, and `notice == "Remarp로 만든 HTML이 아니라 발표 전용으로 열었습니다. 슬라이드 2장을 찾았습니다."`. Assert `pending.json` is gone.
  - `discard_probe_of_a_fresh_import_leaves_nothing`: stage, discard, and assert the working-copy folder is gone and `recent()` is unchanged.
  - `reload_of_a_foreign_copy_keeps_the_current_generation_until_commit`: commit once, then `reload` returns a probe with a new generation while `open(id)` still returns the old one.
  - `foreign_copy_strips_remote_fonts_and_refuses_remote_scripts`: a Google Fonts `<link>` is absent from the staged page; `<script src="https://cdn.example/x.js">` errors with a message containing `https://cdn.example/x.js`.
  - `foreign_copy_keeps_inline_data_images`: an `<img src="data:image/png;base64,…">` imports.
  
  In `core/tests/build.rs`, add `policy_goes_into_any_head_tag`: `with_policy("<html><head lang=\"ko\"><title>t</title></head></html>")` and `with_policy("<html><body>x</body></html>")` both contain `Content-Security-Policy` exactly once.
- [ ] **Step 2: Run them.** Run: `cargo test -q --manifest-path core/Cargo.toml`. Expected: the new tests FAIL (refused as not Remarp; policy missing).
- [ ] **Step 3: Implement.**
  - `with_policy` inserts the `<meta http-equiv="Content-Security-Policy" content="{POLICY}">` tag right after the first `<head\b[^>]*>` match. With no head tag, it inserts `<head>` and the meta after `<html\b[^>]*>`, or at the start when there is no `<html>` tag either.
  - `foreign_package` applies `strip_remote_font_links`, then `with_policy`, then `resource_files(folder, folder, &page, false)`.
  - `import_html` calls `stage_probe(path, existing)` for non-Remarp text.
  - `stage_probe` writes the files the way `commit_generation` writes `public/`, under a new generation name in the target folder, without touching `head.json`. It writes `pending.json` holding the meta that `target()` returns. A failure removes what it created.
  - `commit_probe` writes `data.json` (`{"private": null, "slides": …}`), applies `pending.json` as the meta, sets `gen`/`hash`, writes `head.json`, prunes old generations as `commit_generation` does, and returns `view()` plus `notice`. Reuse `commit_generation`'s pruning by extracting it into a private `prune(folder, generation, previous)` helper. Take `Lock::exclusive(folder/lock)` in commit and discard, as `reload` does.
- [ ] **Step 4: Run the tests.** Run: `cargo test -q --manifest-path core/Cargo.toml`. Expected: all PASS.
- [ ] **Step 5: Commit.** `git commit -m "feat(remarp-mac): stage foreign HTML decks for a probe before committing"`

### Task 2: The adapter `app/compat.js`, its fixtures and ForeignDeckCheck

**Files:**
- Create: `app/compat.js`
- Create: `tests/fixtures/foreign/` containing:
  - `on-aside.html`: `#deck` with `.slide.on`, `aside.notes`, keydown on `window`, `hashchange`;
  - `on-no-hashchange.html`: `.sl.on`, keydown on `document`, hash read only at load, Enter/Backspace keys, no notes;
  - `active-steps.html`: `.slide.active`, `template.notes-src` holding HTML, `data-step` builds, `hashchange`, `img/dot.png`;
  - `id-deck.html`: a copy of `on-aside.html` that names the slides' parent `<div id="deck">`;
  - `widgets-only.html`: one slide with a 5-tab widget, only one tab shown;
  - `keys-ignored.html`: slides whose page listens only on a focused `<input>`;
  - `fade.html`: `.slide.on`, where a 300 ms opacity transition leaves two slides visible;
  - `img/dot.png`.
- Create: `tests/swift/ForeignDeckCheck/main.swift`
- Modify: `app/Sources/Web/DeckView.swift` (inject `compat.js` in every `DeckView`)
- Modify: `scripts/check.sh` (export `REMARP_COMPAT_JS`, copy fixtures into the site, run ForeignDeckCheck)
- Modify: `scripts/build.sh:42` (bundle `app/compat.js`)

**Interfaces:**
- Produces (JS):
  - `window.__remarpApi()` returns the Remarp `deck` when `typeof deck.showSlide === 'function'`. Otherwise it returns the adapter when a slide group exists, otherwise `null`.
  - The adapter has: `totalSlides`, `currentSlide` (getters); `showSlide(i, animate)`; `handleNavigationAction(a)` (`next`/`down` press next, `prev`/`up` press previous); `nextVisibleIndex(i, dir)`; `hideSidebar()` (no-op); `describe()` → `[{title, notes}]`.
- Produces (JS): `window.__remarpProbe()` returns a Promise of `{slides: [{title, notes}]}` or `null`. It runs `describe()` and the spec's self-test (at most 4 presses, waiting 150 ms after each), then restores slide 0.
- Produces (Swift): `let compatScript: String?` in `DeckView.swift`, loaded like `presenterScript` (env `REMARP_COMPAT_JS`, else bundle `app/compat.js`). It is added at `.atDocumentEnd`, main frame only, to every `DeckView`.

- [ ] **Step 1: Write the fixtures and ForeignDeckCheck.** The check loads each fixture from the check site (`<site>/foreign/…`) in a `DeckView` inside an offscreen 1280×720 window (the `ThumbnailRenderer.snapshot` setup), then asserts:
  - `on-aside.html`: `describe()` has 3 titles from `h1`/`h2` and the notes text; `showSlide(2)` makes `currentSlide == 2`; `next` then `prev` return to the same index; `__remarpProbe()` is non-null.
  - `on-no-hashchange.html`: `showSlide(2)` lands on 2 through the key fallback; notes are empty strings.
  - `active-steps.html`: the first `next` keeps `currentSlide == 0` and turns a `data-step` element on; later presses reach slide 1; notes are the template's text without markup; the image loads (`naturalWidth > 0`).
  - `id-deck.html`: `__remarpApi()` is the adapter (has `describe`), not the element.
  - `widgets-only.html` and `keys-ignored.html`: `__remarpProbe()` resolves to `null`.
  - `fade.html`: reading `currentSlide` 100 ms after `next` gives either the old or the new index, never -1, and 400 ms later gives the new one.
  - The compiled Remarp site deck (`<site>/deck/`): `__remarpApi() === deck`.
- [ ] **Step 2: Run it.** Run: `./scripts/check.sh`. Expected: `ForeignDeckCheck FAIL` (no `__remarpApi`).
- [ ] **Step 3: Implement `compat.js` and the injection.** Implement the slide-group rule, the self-test and the moves exactly as the spec's section 1 states.
  - Next/previous: `keydown` with key `ArrowRight` (code `ArrowRight`, keyCode 39) or `ArrowLeft` (keyCode 37), dispatched on `document` with `bubbles: true`.
  - Jump: set `location.hash`, wait 50 ms, then the fallback: press `Home` (keyCode 36), then next, at most 50 presses per slide.
  - `currentSlide`: return the last settled index while the count of shown members is not exactly one.
  - Bundle `compat.js` in `build.sh` next to `presenter.js`.
- [ ] **Step 4: Run it.** Run: `./scripts/check.sh`. Expected: every check PASS, ForeignDeckCheck included (RehearsalCheck/PresenterDeck may SKIP).
- [ ] **Step 5: Commit.** `git commit -m "feat(remarp-mac): add an adapter that drives HTML decks not built by Remarp"`

### Task 3: Route every app call through `__remarpApi()`

**Files:**
- Create: `app/Sources/Web/DeckJS.swift`
- Modify: every JS string that names `deck.` in:
  - `app/Sources/Web/DeckView.swift` (`show`, `didFinish`);
  - `app/Sources/Presenter/PresentationController.swift` (`start`, `navigate`, `tick`);
  - `app/Sources/Main/MainWindowController.swift` (`followStage`, `step`);
  - and any other the build finds with `grep -rn "deck\.\(showSlide\|hideSidebar\|currentSlide\|totalSlides\|nextVisibleIndex\|handleNavigationAction\)" app/Sources`.

**Interfaces:**
- Produces: `enum DeckJS { static let api = "__remarpApi()"; static let ready = "typeof __remarpApi === 'function' && __remarpApi() !== null" }`. Call sites write `\(DeckJS.api).showSlide(…)`, and so on. The `typeof deck !== 'undefined' &&` guards become `\(DeckJS.ready) &&`.
- Consumes: `__remarpApi` from Task 2.

- [ ] **Step 1: Add a failing assertion to ForeignDeckCheck.** For `on-aside.html` and `id-deck.html`, `DeckView.onReady` fires (not `onFail`), and `DeckView.show(slide: 1)` makes the adapter's `currentSlide == 1`.
- [ ] **Step 2: Run it.** Run: `./scripts/check.sh`. Expected: ForeignDeckCheck FAIL (`onFail`, "Remarp 덱을 불러오지 못했습니다").
- [ ] **Step 3: Implement `DeckJS` and replace the call sites.** The `didFinish` readiness check uses `DeckJS.ready`. The failure message stays as it is.
- [ ] **Step 4: Run it.** Run: `./scripts/check.sh && ./scripts/build.sh`. Expected: all PASS; every existing Remarp check unchanged.
- [ ] **Step 5: Commit.** `git commit -m "refactor(remarp-mac): reach the deck through one accessor"`

### Task 4: Opening — the offscreen probe, local import, reload and URL

**Files:**
- Create: `app/Sources/Web/ForeignProbe.swift`
- Modify: `app/Sources/Core/DeckStore.swift` (`LocalDeckStore.importDeck`, `reload`)
- Modify: `app/Sources/Core/URLInspector.swift` (accept non-Remarp HTML)
- Modify: `tests/swift/RemoteCheck/main.swift:50-51` (`plain.html` now fails with the refusal copy)
- Test: `tests/swift/ForeignDeckCheck/main.swift`

**Interfaces:**
- Produces: `@MainActor enum ForeignProbe { static func slides(at url: URL, timeout: TimeInterval = 20) async -> [Slide]? }`. It loads `url` in an offscreen `DeckView` (Task 2's window setup), awaits `onReady`/`onFail`/timeout, then `callAsyncJavaScript("return await window.__remarpProbe()")`. It returns nil on failure, timeout or `null`.
- Produces: `LocalDeckStore` handles a core result with `probe`: it gets the `address` for `probe.entry`, runs `ForeignProbe.slides`, then calls `commit_probe` (and returns that `Deck`) or `discard_probe` and throws `CoreError.failed("이 HTML에서 슬라이드를 찾지 못해 발표할 수 없습니다.")`.
- Produces: `URLInspector.inspect` sets `result.deck` with the probed slides when `page["remarp"] == false` and the probe succeeds. When the probe fails, it appends the refusal copy to `errors`.

- [ ] **Step 1: Add the failing open checks to ForeignDeckCheck**, driven through `ImportController` and `MainWindowController`, as `NotesEditCheck` does:
  - opening `tests/fixtures/foreign/on-aside.html` (copied to a temp folder first) gives a deck with 3 slides and `editable == false`. The notice alert title "발표 전용으로 열었습니다" is captured, and the temp original's bytes are unchanged.
  - opening `widgets-only.html` captures "가져오지 못했습니다" with the refusal copy, and the library's `recent()` count is unchanged.
  - `URLInspector.inspect(<site>/foreign/active-steps.html)` has no errors and 3 slides. `inspect(<site>/plain.html)` has the refusal copy in `errors`.
  - `opener.reload()` on the opened foreign copy keeps 3 slides and reports no error.
- [ ] **Step 2: Run it.** Run: `./scripts/check.sh`. Expected: ForeignDeckCheck FAIL (import refused as not Remarp). RemoteCheck FAIL on the updated `plain.html` assertion.
- [ ] **Step 3: Implement `ForeignProbe`, the store changes and the inspector change.** The inspector keeps every existing check before the probe and its info lines after it. It adds no slide-count info of its own beyond the existing `슬라이드 N장, 노트가 있는 장 M장` line.
- [ ] **Step 4: Run it.** Run: `./scripts/check.sh`. Expected: all PASS.
- [ ] **Step 5: Commit.** `git commit -m "feat(remarp-mac): open HTML decks not built by Remarp from a file or a URL"`

### Task 5: Presenting a foreign deck, docs and changelog

**Files:**
- Test: `tests/swift/ForeignDeckCheck/main.swift`
- Modify: `README.md` (`tools/remarp-mac/README.md`: what opens and what does not)
- Modify: `CHANGELOG.md` (repo root, Unreleased → Added)

**Interfaces:**
- Consumes: Tasks 2–4. No new production interface is expected. Any fix this task's tests need goes in the file the failure points to.

- [ ] **Step 1: Add the presenting checks** for an opened `active-steps.html`:
  - `await main.step("next")` keeps `main.position == 0` (a step). Pressing until the slide changes gives `main.position == 1`, and the notes pane shows slide 1's notes.
  - A page-initiated move (`evaluateJavaScript` dispatching the page's own next key) is followed by `main.position` within 2 s.
  - A `PresentationController` started on the deck reports `slideIndex` 0, then 1 after enough `advance()` calls, and its next view shows slide `slideIndex + 1`.
  - The pen action returns no state (`__remarpPresenter.pen('mode','pen')` is `null`).
  - Editing slide 0's note through `main.editNote(0, "고친 노트")` stores a `NoteOverrides` entry, and the notes pane shows it; the staged page is unchanged.
  - With `REMARP_FOREIGN_DECKS` set, the check opens each listed deck and prints its slide and notes counts (used by Step 4).
- [ ] **Step 2: Run it.** Run: `./scripts/check.sh`. Expected: PASS if Tasks 2–4 already cover these; fix whatever fails at its source, then rerun.
- [ ] **Step 3: Write the docs.** README: a short section "HTML decks not made with Remarp" covering what is detected, that they are presenting-only, that the pen is unavailable, that the deck's own chrome stays visible, and the remote-resource rule. CHANGELOG: one Added entry.
- [ ] **Step 4: Manual acceptance on the user's decks.** Open `~/Downloads/AWS-Context-First-Call-Deck-v2.0.html`, `~/Downloads/toss-securities-reinvent2026-deck.html` and `https://d1ltd6favhuuo5.cloudfront.net/` in the built app or through ForeignDeckCheck with `REMARP_FOREIGN_DECKS` (a colon-separated list). For each, record the slide count, whether next/prev/jump work, and the notes count. These files are never copied into the repository.
- [ ] **Step 5: Run the full validation and commit.** Run: `cargo test -q --manifest-path core/Cargo.toml && python3 -B -m unittest discover -s tests && ./scripts/build.sh && ./scripts/check.sh`. Expected: all PASS. Commit: `git commit -m "docs(remarp-mac): document presenting HTML decks not built by Remarp"`
