# Remarp for Mac Rewrite Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rewrite the Remarp Mac app as a Keynote-style AppKit app (sidebar of thumbnails, stage, notes, collapsible inspector) on a Rust core linked into the app, with Python used only to run the plugin's compiler, keeping every current feature.

**Architecture:** Swift/AppKit UI built in code under `app/Sources/`. A Rust crate in `core/` builds a static library the app links; Swift calls it through a C function that takes and returns JSON. The core owns the library of working copies, resource rules, built-HTML import, AI CLI adapters and an in-process loopback server, and runs `app/compile.py` as a short-lived subprocess to compile. Presenter mode, pen and notes-follow are ported from the baseline.

**Tech Stack:** Swift 5 language mode (swiftc, no Xcode project), AppKit, WebKit; Rust 2021 edition (stable, `cargo`), crate type `staticlib`; Python 3.9+ only for `app/compile.py` with the vendored PyYAML and the plugin's Remarp compiler.

**Spec:** `docs/superpowers/specs/2026-12-01-remarp-mac-rewrite-design.md`

## Global Constraints

- Minimum macOS 13.0; Swift with `xcrun swiftc -swift-version 5 -target "${arch}-apple-macosx13.0"`; Rust with `MACOSX_DEPLOYMENT_TARGET=13.0` for the host target (`aarch64-apple-darwin` or `x86_64-apple-darwin`).
- Rust dependencies limited to: `serde`, `serde_json`, `base64`, `sha2`, `regex`, `uuid`, `libc`, and one HTML tokenizer (`lol_html` or `tl`). No async runtime and no HTTP client crates; the loopback server uses `std::net`.
- Bundle identifier `studio.reactive.presenter`; `CFBundleShortVersionString` `0.2.0`.
- Deck HTML never gets a script message handler or any other path to native code.
- No Python process stays resident. `compile.py` runs per build with a 120 s timeout.
- Library root `~/Library/Application Support/remarp/`, overridable with `REMARP_LIBRARY`. The old `Reactive Studio` library is not read or changed.
- `python3 -B -m unittest discover -s tests` run in `tools/remarp-mac` passes with no `PYTHONPATH`; `cargo test --manifest-path core/Cargo.toml` passes; the release workflow runs both.
- `tools/remarp-mac/scripts/package-release.sh` keeps producing `build/release/remarp-macos-<arch>.zip` and the VSIX.
- UI copy stays Korean, as in the current app. Code comments and docs are English.
- System font, system colours and `controlAccentColor`; no hard-coded chrome colours. Light and dark appearance both work.
- A skipped check prints `SKIP` and is never reported as passed.
- Commits: the repository's `.claude/hooks/secret-scan.sh` needs a `grep` with `-P` first on `PATH` (GNU grep at `/opt/homebrew/opt/grep/libexec/gnubin`), and it allows one commit per shell command.

## Review Focus

1. `compile.py` hangs, crashes or prints junk (bad deck, missing Python): the call fails with a readable error within the timeout, the previous generation stays, and the UI never freezes; a Rust panic comes back as an error, not an abort. → Task 2 timeout and panic tests.
2. Unsaved edits when the user picks another slide, imports another deck or quits: they are saved first, or the user explicitly discards them. → Task 10 `EditBuffer` checks.
3. Opening another deck while thumbnails of a large deck are still rendering: the old queue stops and no old image lands in the new sidebar. → Task 8 cancellation check.
4. A remembered window frame on a display that is now unplugged: the window comes back on the main screen. → Task 7 `repairedFrame` check.
5. A presentation-only deck: Edit is disabled and a save request is refused by the core. → Task 4 (save refused) and Task 10 (inspector state check).

---

## File Structure

```
tools/remarp-mac/
  core/                    # Rust crate "remarp_core", crate-type ["staticlib", "rlib"]
    Cargo.toml
    include/remarp_core.h  # char *remarp_call(const char *json); void remarp_free(char *)
    src/lib.rs             # C ABI, JSON dispatch, panic catching, run_python
    src/library.rs         # working copies, generations, leases, recent, save, delete
    src/build.rs           # staging, compile.py call, resource walk, CSP, sizes CSS, commit
    src/htmldeck.rs        # built-HTML import: source lookup, slides and notes from HTML
    src/agents.rs          # Claude/Codex/Kiro CLI adapters
    src/server.rs          # loopback HTTP server for deck files
    tests/                 # cargo integration tests using ../tests/example.remarp.md
  app/
    compile.py             # compile a staged tree; extract notes; splice notes (plugin compiler)
    presenter.js           # unchanged injected presentation script
    Info.plist
    Sources/
      App/        main.swift, AppDelegate.swift, MainMenu.swift
      Core/       Models.swift, CoreBridge.swift, DeckStore.swift, Settings.swift
      Web/        DeckView.swift, NotesView.swift
      Main/       MainWindowController.swift, WindowFrames.swift, Toolbar.swift, StatusBar.swift,
                  EmptyStateView.swift, SidebarViewController.swift, ThumbnailRenderer.swift,
                  StageViewController.swift, Fit.swift, NotesPaneController.swift,
                  InspectorViewController.swift, EditBuffer.swift, ImportController.swift
      Presenter/  PresentationController.swift, PenPad.swift, SessionClock.swift
  tests/
    test_compile.py, example.remarp.md
    swift/ ClockCheck.swift, LayoutCheck/main.swift, CoreCheck/main.swift, PresenterCheck.swift,
           ThumbCheck/main.swift, ScreenshotCheck/main.swift
  scripts/ build.sh, check.sh, package-release.sh
```

Deleted: `app/workspace.py`, `app/render.py`, `app/local_host.py`, `app/*.swift` at top level, `service/`, every `tests/test_*.py` except `test_compile.py`, `tests/check_browser.py`, `tests/PresenterCheck.swift` (moved), `tests/presenter-layout/` (moved), `tests/ClockCheck.swift` (moved), and `Build and Run.command` if it references removed paths.

**Core call contract (all tasks):** request `{"op": str, ...}`; reply `{"ok": true, "result": any}` or `{"ok": false, "error": str}`. Ops: `ping`; `serve` → base URL `http://127.0.0.1:<port>/<nonce>`; `address {entry}` → deck URL; `recent`; `import {path}`; `open {id}`; `save {id, generation, index, body, notes, size, all}`; `delete {id}`; `agent {provider, executable, model, instruction, text, target}`. Deck result: `id, title, generation, entry, slides[{title, body, notes, file, span, eol}], sizes, editable, version, notice`. A stale generation gives the error `작업본이 변경되었습니다. 다시 열어 확인하세요.`

---

### Task 1: compile.py on the plugin compiler

**Files:**
- Create: `app/compile.py`, `tests/test_compile.py`

**Interfaces:**
- Produces: `python3 -B app/compile.py build <staged-source-dir> <output-dir> [<entry.md>]` prints one JSON line `{"html": "<file in output>", "slides": [{title, body, notes, file, span, eol}]}` and exits 0; validation reports go to stderr; a failed build exits 1 with `{"error": str}`. Notes go only into the slide list (the audience HTML gets none), with the same `safe` checks on theme and archify references as the baseline `render.build`.
- Produces: `python3 -B app/compile.py splice-notes` reads `{"source": str, "notes": str}` on stdin and prints `{"source": str}`: the slide source with its `:::notes` block replaced, added or removed, using the compiler's fence masking and `NOTES_PATTERN`/`LEGACY_NOTES_PATTERN`.

- [ ] **Step 1: Write `tests/test_compile.py`**: `test_build_strips_notes_from_html` (build `tests/example.remarp.md`; slide 0 notes `발표자 전용 메모 🕒`; the output HTML does not contain them), `test_build_failure_is_json_on_exit_1` (a theme `source` of `../x` fails with an `error` key), `test_splice_replaces_existing_notes`, `test_splice_ignores_notes_inside_code_fence`.
- [ ] **Step 2: Run** `python3 -B -m unittest tests.test_compile -v`. Expected: FAIL, no `app/compile.py`.
- [ ] **Step 3: Implement** `app/compile.py` from the compile and notes parts of the baseline `render.build` and `workspace.run` (`save`).
- [ ] **Step 4: Run** the test again. Expected: PASS.
- [ ] **Step 5: Commit** `feat(remarp-mac): add the compile-only Python helper`.

### Task 2: Rust crate, C interface and build integration

**Files:**
- Create: `core/Cargo.toml`, `core/include/remarp_core.h`, `core/src/lib.rs`, `core/tests/abi.rs`
- Modify: `scripts/build.sh`, `.github/workflows/remarp-release.yml`

**Interfaces:**
- Produces: `#[no_mangle] pub extern "C" fn remarp_call(request: *const c_char) -> *mut c_char` and `remarp_free(*mut c_char)`; `pub fn call(request: &str) -> String` (safe entry used by tests). Every op runs inside `std::panic::catch_unwind`; a panic becomes `{"ok": false, "error": "내부 오류: <message>"}`.
- Produces: `pub(crate) fn run_python(args: &[&str], stdin: Option<&str>, timeout: Duration) -> Result<String, String>` that finds Python like the baseline (`REACTIVE_PYTHON`, `/opt/homebrew/bin/python3`, `/usr/local/bin/python3`, `/usr/bin/python3`), kills the child on timeout, and returns only the last stdout line.

- [ ] **Step 1: Write `core/tests/abi.rs`**: `ping` returns `ok`; an unknown op and invalid JSON return `ok: false`; a test-only op `__panic` returns `내부 오류`; `run_python` running a script that sleeps 5 s with a 1 s timeout errors in under 2 s.
- [ ] **Step 2: Run** `cargo test --manifest-path core/Cargo.toml`. Expected: FAIL (crate empty).
- [ ] **Step 3: Implement**, and make `scripts/build.sh` run `cargo build --release --manifest-path core/Cargo.toml` with `MACOSX_DEPLOYMENT_TARGET=13.0`, then link `core/target/release/libremarp_core.a` with `-import-objc-header core/include/remarp_core.h`. Add a `cargo test` step to the build job in `remarp-release.yml` before packaging.
- [ ] **Step 4: Run** `cargo test` and `scripts/build.sh`. Expected: tests PASS, build exits 0.
- [ ] **Step 5: Commit** `feat(remarp-mac): add the Rust core crate and link it into the app`.

### Task 3: Library and build in Rust

**Files:**
- Create: `core/src/library.rs`, `core/src/build.rs`, `core/tests/library.rs`, `core/tests/build.rs`
- Delete: `app/workspace.py`, `app/render.py`, `service/`, and every `tests/test_*.py` except `test_compile.py`

**Interfaces:**
- Consumes: Task 1 `compile.py build|splice-notes`, Task 2 `run_python`.
- Produces: ops `import` (md file or folder), `open`, `save`, `recent`, `delete` per the call contract. Layout per working copy: `<root>/<id>/head.json`, `<root>/<id>/<gen>/data.json`, `<root>/<id>/<gen>/public/`. One previous generation is kept; others are removed only when an exclusive non-blocking `flock` on their `data.json` succeeds. Resource rules from the baseline `render.resource_files`: walk HTML, CSS, SVG and JS references; reject remote and absolute references with `오프라인 재생을 위해 리소스를 프로젝트 안에 저장하세요: <ref>`; reject missing ones with `리소스를 찾을 수 없습니다: <ref>`; strip `REMOTE_IMPORT` lines from `common/theme.css`; inject the baseline `POLICY` CSP and the sizes CSS; sizes are integers 10…96 keyed `all` or a slide index.

- [ ] **Step 1: Port the tests** from the baseline `tests/test_workspace.py` (local edit, notes-only save, CRLF and emoji kept by UTF-16 span splicing, size scopes, a missing resource keeps the previous generation, stale generation conflict) and `tests/test_resources.py` (dynamically loaded scene resources) into `core/tests/library.rs` and `core/tests/build.rs`, with a temp `REMARP_LIBRARY`. Add `recent_is_newest_first_and_survives_moved_source`.
- [ ] **Step 2: Run** `cargo test`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement** `library.rs` and `build.rs`.
- [ ] **Step 4: Run** `cargo test` and `python3 -B -m unittest discover -s tests`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(remarp-mac): port the library and build rules to Rust`.

### Task 4: HTML import, agents and the loopback server in Rust

**Files:**
- Create: `core/src/htmldeck.rs`, `core/src/agents.rs`, `core/src/server.rs`, `core/tests/htmldeck.rs`, `core/tests/agents.rs`, `core/tests/server.rs`
- Delete: `app/local_host.py`

**Interfaces:**
- Produces: `import` of a `.html`/`.htm` file follows the baseline `import_html`: reject non-Remarp HTML with `Remarp로 만든 HTML이 아닙니다. Remarp 원본(.md)이나 빌드한 Remarp HTML을 선택하세요.`; look for `remarp-source` in the HTML's folder and its parent; import that source when found and buildable, otherwise package the HTML as presentation-only with titles and `presenterNotes` and set `notice` to the baseline text. `save` on such a deck fails with `발표 전용 덱입니다. 원본을 가져오면 편집할 수 있습니다.`
- Produces: `agent` op with the baseline arguments per provider (Claude `--print --tools ""`, Codex `exec --sandbox read-only --skip-git-repo-check --output-last-message`, Kiro `chat --no-interactive --trust-tools= --wrap never`), an empty temporary working folder and a 180 s timeout.
- Produces: `serve` starts once and returns `http://127.0.0.1:<port>/<nonce>` (48 hex characters); `address {entry}` maps an entry to `<base>/<id>/<gen>/index.html`. The server requires `Host` to be `127.0.0.1:<port>`, serves only files under `<root>/<id>/<gen>/public/`, rejects `..`, dot-names and backslashes, and sets `Content-Type` by extension.

- [ ] **Step 1: Port the tests** from the baseline `tests/test_html_import.py` (all five cases, building the fixture HTML with the plugin compiler through `run_python`) and `tests/test_agents.py` (fake executables), and add server tests: a file inside `public/` returns 200; `..`, a wrong nonce, a dot file and a wrong `Host` return 403 or 404.
- [ ] **Step 2: Run** `cargo test`. Expected: FAIL.
- [ ] **Step 3: Implement** the three modules.
- [ ] **Step 4: Run** `cargo test`. Expected: PASS. Then import each of the six workshop HTML files used in the baseline session through `call` and check each opens presentation-only with notes on every slide (local check, not in CI).
- [ ] **Step 5: Commit** `feat(remarp-mac): port HTML import, agents and the deck server to Rust`.

### Task 5: App skeleton and core bridge

**Files:**
- Create: `app/Sources/App/main.swift`, `AppDelegate.swift`, `MainMenu.swift`; `app/Sources/Core/Models.swift`, `CoreBridge.swift`, `DeckStore.swift`, `Settings.swift`
- Create: `tests/swift/CoreCheck/main.swift`; move `tests/ClockCheck.swift` to `tests/swift/ClockCheck.swift`
- Create: `scripts/check.sh`; Modify: `scripts/build.sh`, `app/Info.plist`
- Delete: `app/main.swift`, `app/Native.swift` (their parts reappear in later tasks)

**Interfaces:**
- Produces, `Models.swift`: `struct Slide: Codable { title, body, notes: String }`; `struct Deck { id, title, generation: String; entry: URL; slides: [Slide]; sizes: [String: Int]; editable: Bool; version: Int; notice: String? }` decoded from the core result; `struct RecentItem { id, title: String; touched: Date }`.
- Produces, `CoreBridge.swift`: `enum CoreBridge { static func call(_ op: String, _ args: [String: Any]) async throws -> Any }` — runs `remarp_call` on one serial background queue, frees the reply with `remarp_free`, throws `CoreError.failed(String)` for `ok: false`.
- Produces, `DeckStore.swift`: `protocol DeckStore { func recent() async throws -> [RecentItem]; func importDeck(at: URL) async throws -> Deck; func open(id: String) async throws -> Deck; func save(_ deck: Deck, index: Int, body: String, notes: String, size: String, allSlides: Bool) async throws -> Deck; func delete(id: String) async throws; func address(for deck: Deck) async throws -> URL }` and `final class LocalDeckStore: DeckStore` over `CoreBridge`. A stale generation surfaces as `DeckStoreError.conflict`.
- Produces, `Settings.swift`: `enum Settings` with `noteSize: Int` (default 20), `lastDeckID: String?`, `agentPath(_ provider:)`, `agentModel(_ provider:)`.

- [ ] **Step 1: Write `tests/swift/CoreCheck/main.swift`** (linked with the core library) that checks: `import` of `tests/example.remarp.md` returns 2 slides; `open` returns the same generation; `save` with an old generation throws `DeckStoreError.conflict`; `address(for:)` returns a `127.0.0.1` URL whose `index.html` answers 200. Prints `PASS` or `FAIL <n>`.
- [ ] **Step 2: Update `scripts/build.sh`** to compile `$(find app/Sources -name '*.swift')`, copy `app/compile.py app/presenter.js` into the bundle, run `tests/swift/ClockCheck.swift` and (from Task 7 on) the layout check; set `CFBundleShortVersionString` to `0.2.0`. Create `scripts/check.sh` that builds and runs `CoreCheck`, then the WebKit checks added later, each printing `PASS`, `FAIL` or `SKIP <reason>`.
- [ ] **Step 3: Run** `scripts/check.sh`. Expected: `CoreCheck` FAILs (types missing).
- [ ] **Step 4: Implement** the Core files and an app skeleton: `main.swift` runs `NSApplication` under `MainActor.assumeIsolated`; `AppDelegate` installs `MainMenu` (File, Edit, View, Play, Window, Help with the items from the spec) and opens an empty window placeholder.
- [ ] **Step 5: Run** `scripts/build.sh` and `scripts/check.sh`. Expected: build exits 0, `Session clock passed`, `CoreCheck PASS`; `ps` shows no Python process while the app idles.
- [ ] **Step 6: Commit** `feat(remarp-mac): add the app skeleton, core bridge and deck store`.

### Task 6: Shared web views

**Files:**
- Create: `app/Sources/Web/DeckView.swift`, `app/Sources/Web/NotesView.swift`
- Move: `tests/PresenterCheck.swift` → `tests/swift/PresenterCheck.swift`

**Interfaces:**
- Produces: `final class DeckView: WKWebView { init(presenting: Bool); var onReady: (() -> Void)?; func open(_ url: URL); func show(slide: Int) }` with the baseline navigation guard and non-persistent data; `presenting` injects `app/presenter.js`. `final class NotesView: WKWebView { func show(_ html: String, size: Int); func resize(_ size: Int); func follow(_ step: Int?, last: Bool); static func escape(_ text: String) -> String }`, scripts off, as in the baseline.

- [ ] **Step 1: Add the PresenterCheck run to `scripts/check.sh`**: import the example deck into a temp library through `CoreBridge` (a small Swift runner), get its address from the core's server, run the check against it; `SKIP` with a reason when the compile or server fails.
- [ ] **Step 2: Port** `DeckView` and `NotesView` from the baseline `app/Native.swift` (followScript, CSS, navigation policy unchanged).
- [ ] **Step 3: Run** `scripts/check.sh`. Expected: `PresenterCheck PASS` (stage mode, rich notes, step cue, pen).
- [ ] **Step 4: Commit** `feat(remarp-mac): port the deck and notes views`.

### Task 7: Main window shell

**Files:**
- Create: `app/Sources/Main/MainWindowController.swift`, `WindowFrames.swift`, `Toolbar.swift`, `StatusBar.swift`, `EmptyStateView.swift`
- Create: `tests/swift/LayoutCheck/main.swift` (replaces `tests/presenter-layout/main.swift`; presenter parts arrive in Task 11)

**Interfaces:**
- Produces, `WindowFrames.swift`: `func initialFrame(visible: NSRect) -> NSRect` (85 % of `visible`, centred, at least 960 × 640); `func repairedFrame(saved: NSRect, screens: [NSRect], main: NSRect) -> NSRect` (unchanged if at least 200 × 120 of it is on some screen, else moved onto `main` and shrunk to fit).
- Produces, `MainWindowController`: `NSSplitViewController` with items `sidebar` (`.sidebar` behaviour, min 140, max 280), `content`, `inspector` (collapsed by default, min 280); frame autosave name `remarp.main`; split autosave `remarp.main.split`; `func show(_ deck: Deck?)` switches between the empty state and the deck UI; `var onPresent: (() -> Void)?`.
- Produces, `Toolbar.swift`: identifiers `import`, `recent`, `title` (deck title and slide count), `flexibleSpace`, `edit`, `presenterMode`, `present`; `NSToolbar` style `.unified`.
- Produces, `StatusBar.swift`: `func update(deck: Deck?, edited: Bool, position: Int)` showing the pill `발표 전용` or `편집 가능`, `v<version> · 저장됨|편집됨`, `n / total`.

- [ ] **Step 1: Write `LayoutCheck`** tests: `initialFrame(visible: 2560×1415)` is about 2176 × 1203 and centred; `repairedFrame` of a frame at x = 3000 with screens `[0,0,2560,1440]` lands inside the main screen; a frame half on screen is unchanged; the controller's inspector item starts collapsed and the sidebar width is within 140…280.
- [ ] **Step 2: Run** `scripts/build.sh` (which runs LayoutCheck). Expected: FAIL, types missing.
- [ ] **Step 3: Implement** the shell. First launch uses `initialFrame` on `NSScreen.main`; later launches restore the autosaved frame through `repairedFrame`. The empty state shows `Remarp 원본, 빌드한 HTML 또는 프로젝트 폴더를 가져오세요.` with Import and Recent buttons.
- [ ] **Step 4: Run** `scripts/build.sh`. Expected: `LayoutCheck PASS`.
- [ ] **Step 5: Commit** `feat(remarp-mac): add the main window shell`.

### Task 8: Sidebar and thumbnails

**Files:**
- Create: `app/Sources/Main/SidebarViewController.swift`, `ThumbnailRenderer.swift`
- Create: `tests/swift/ThumbCheck/main.swift`

**Interfaces:**
- Consumes: `Deck`, `DeckStore.address(for:)`, `DeckView(presenting: true)`.
- Produces: `final class ThumbnailRenderer { init(cache: URL); func render(deck: Deck, address: URL, onImage: @escaping (Int, NSImage) -> Void) -> ThumbnailJob }`, `final class ThumbnailJob { func cancel() }`. Cache: `~/Library/Caches/remarp/<generation>/<index>.png`, width 320. Renders in a borderless window with `alphaValue = 0` at 1280 × 720, one slide at a time: `show(slide:)`, wait for the deck to settle (250 ms), snapshot.
- Produces: `SidebarViewController` (source-list `NSTableView`, numbered rows, placeholder until the image arrives, accent ring on the selection, arrow keys) with `var onSelect: ((Int) -> Void)?` and `func select(_ index: Int)`.

- [ ] **Step 1: Write `ThumbCheck`**: render the example deck, expect 2 images within 10 s, a second render of the same generation comes from the cache without a web view load, and a job cancelled after the first image delivers no further `onImage` calls.
- [ ] **Step 2: Add it to `scripts/check.sh` and run.** Expected: FAIL.
- [ ] **Step 3: Implement** both classes.
- [ ] **Step 4: Run** `scripts/check.sh`. Expected: `ThumbCheck PASS`.
- [ ] **Step 5: Commit** `feat(remarp-mac): add the slide sidebar with cached thumbnails`.

### Task 9: Stage and notes pane

**Files:**
- Create: `app/Sources/Main/StageViewController.swift`, `Fit.swift`, `NotesPaneController.swift`
- Modify: `tests/swift/LayoutCheck/main.swift`

**Interfaces:**
- Produces, `Fit.swift`: `func fitted(aspect: CGSize, in bounds: NSRect, inset: CGFloat) -> NSRect`.
- Produces: `StageViewController { func load(_ deck: Deck, address: URL); func show(slide: Int) }` — a `DeckView(presenting: true)` sized by `fitted(aspect: 16×9, in:, inset: 24)` on `windowBackgroundColor`, with a soft shadow, stage mode on after load. `NotesPaneController { func show(notes: String, renderWith: DeckView) }` with A−/A+ bound to `Settings.noteSize` and the `noteSizes` steps `[14, 16, 18, 20, 24, 28, 32, 40, 48, 56]`.

- [ ] **Step 1: Add LayoutCheck cases**: `fitted(16×9, in 1000×800, inset 24)` is 952 × 535.5, centred; in 400×800 it is 352 × 198; the stage/notes split restores a set divider position.
- [ ] **Step 2: Run** `scripts/build.sh`. Expected: FAIL.
- [ ] **Step 3: Implement**; the notes pane renders through `__remarpPresenter.notes(text)` in the stage's deck view, falling back to `NotesView.escape`.
- [ ] **Step 4: Run** `scripts/build.sh`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(remarp-mac): add the stage and the notes pane`.

### Task 10: Inspector and editing

**Files:**
- Create: `app/Sources/Main/InspectorViewController.swift`, `EditBuffer.swift`
- Modify: `tests/swift/LayoutCheck/main.swift`

**Interfaces:**
- Produces, `EditBuffer.swift`: `struct EditBuffer { init(deck: Deck, index: Int); var body, notes, size: String; var allSlides: Bool; var isEdited: Bool; func validationError() -> String? }` (`size` empty or an integer 10…96, else `글자 크기는 10~96px 사이의 정수입니다.`).
- Produces: `InspectorViewController { var buffer: EditBuffer?; var onSave: ((EditBuffer) async -> Void)?; func setEnabled(_ editable: Bool) }` with Source (monospaced), Notes, text size field and scope popup (`이 슬라이드`, `전체 덱`), `저장`, `되돌리기`, provider popup (`Claude`, `Codex`, `Kiro`), `설정` (per-provider `CLI 절대 경로` and `모델 (선택)`, stored through `Settings.agentPath`/`agentModel`) and `수정 제안`.
- Produces, `MainWindowController`: `func saveIfNeeded() async -> Bool` called before slide change, import, recent open and quit; on a failed save it asks `저장하지 않고 계속할까요?`.

- [ ] **Step 1: Add LayoutCheck cases**: a buffer built from a deck is not edited; changing notes makes it edited; size `"9"` and `"abc"` give the validation message, `""` and `"30"` none; the inspector of a deck with `editable == false` has Save and Suggest disabled and its toolbar Edit item disabled with the tooltip `발표 전용 덱입니다. 원본(.md)이나 프로젝트 폴더를 가져오면 편집할 수 있습니다.`
- [ ] **Step 2: Run** `scripts/build.sh`. Expected: FAIL.
- [ ] **Step 3: Implement**; AI suggestion goes through the core `agent` op and shows the review dialog before applying.
- [ ] **Step 4: Run** `scripts/build.sh`, `cargo test` and the Python suite. Expected: PASS.
- [ ] **Step 5: Commit** `feat(remarp-mac): add the editing inspector`.

### Task 11: Presenter port

**Files:**
- Create: `app/Sources/Presenter/PresentationController.swift`, `PenPad.swift`, `SessionClock.swift`
- Delete: `app/Presentation.swift`, `app/PenPad.swift`, `app/SessionClock.swift`, `tests/presenter-layout/`
- Modify: `tests/swift/LayoutCheck/main.swift`

**Interfaces:**
- Consumes: `DeckView`, `NotesView`, `Settings`, `Slide`.
- Produces: `PresentationController(entry: URL, address: URL, slides: [Slide], finish: @escaping () -> Void)` with `presenterEnabled: Bool`, `start()`, `stop()`, and the baseline behaviour (screens, keys, timer, cue, notes follow, pen, dividers with autosave names `remarp.presenter.split` and `remarp.presenter.previews`).

- [ ] **Step 1: Move the presenter cases** from the baseline `tests/presenter-layout/main.swift` into LayoutCheck against `PresentationController` (both dividers, pen strokes, notes follow fixture).
- [ ] **Step 2: Run** `scripts/build.sh`. Expected: FAIL.
- [ ] **Step 3: Port** the baseline presenter code into the new files and wire Present (toolbar, `⌘⌥P`) and the presenter-mode popup (`자동 발표자 모드`, `전체 화면만`); after a session ends, the editor's note size follows `Settings.noteSize`.
- [ ] **Step 4: Run** `scripts/build.sh` and `scripts/check.sh`. Expected: LayoutCheck, PresenterCheck PASS.
- [ ] **Step 5: Commit** `feat(remarp-mac): port presenter mode`.

### Task 12: Import, recent, launch and cleanup

**Files:**
- Create: `app/Sources/Main/ImportController.swift`; `tests/swift/ScreenshotCheck/main.swift`
- Modify: `README.md` (tools/remarp-mac), root `README.md` line 300 if its wording changes, `scripts/package-release.sh` only if a path changed
- Delete: remaining top-level `app/*.swift`, `tests/check_browser.py`, and `Build and Run.command` if it points at removed paths

**Interfaces:**
- Produces: `ImportController { func runImportPanel() async; func openRecent(id: String) async }` — panel accepts files and folders with the message `Remarp Markdown, 빌드한 Remarp HTML 또는 블록 프로젝트 폴더를 선택하세요.`; a deck `notice` is shown as `발표 전용으로 열었습니다` with the notice text. The Recent toolbar menu and File ▸ Open Recent list `recent()`; launch reopens `Settings.lastDeckID` if it still exists.

- [ ] **Step 1: Write `ScreenshotCheck`**: open the example deck in the main window at 1600 × 1000, save PNGs for `NSAppearance.aqua` and `.darkAqua` to `build/screenshots/`, and print their paths; add it to `scripts/check.sh`.
- [ ] **Step 2: Implement** `ImportController`, recent menus and launch restore; remove the dead files.
- [ ] **Step 3: Run** the Python suite, `cargo test`, `scripts/build.sh`, `scripts/check.sh` and `scripts/package-release.sh`. Expected: all PASS; the release ZIP and VSIX exist; the two screenshots exist. Open both screenshots and compare against option A (sidebar, stage, notes, collapsed inspector, system colours).
- [ ] **Step 4: Rewrite `tools/remarp-mac/README.md`** for the new app: features, keys, checks, the library path and that key-based sharing was removed.
- [ ] **Step 5: Commit** `feat(remarp-mac): finish import, recent and launch; update docs`.
