# Remarp Mac: Animation Suggestion Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** While viewing a slide in the Remarp Mac app, the user picks an animation technique and
writes a free-form request. The app then either (a) asks the configured Claude/Codex/Kiro CLI
for a rewritten slide that follows that technique's authoring contract, or (b) copies a Claude
Code hand-off for requests too heavy for a one-shot CLI call.

**Architecture:** A new `app/techniques.py` owns the technique catalog. It extracts each
technique's contract from the plugin's own reference files: fence-aware heading sections or
whole files, bundled into the app by `build.sh`. The Rust core gains three pieces in
`agents.rs`:
- `animate`, which builds the prompt, runs the CLI with a per-technique timeout, strips an
  enclosing fence and splits off a `:::notes` block through a new `compile.py split-notes`.
- `handoff`, which formats the Claude Code text and a single-line `<!-- issue: -->` comment.
- the `run_cli` refactor shared with the existing `suggest`.

The Swift layer is thin: a new inspector button, one dialog, two reviews (body, then notes)
and the clipboard.

**Tech Stack:** Python 3 (stdlib), Rust (`remarp_core`, serde_json, regex), Swift/AppKit
(macOS 13), the reactive-presentation compiler (`remarp_to_slides.py`).

**Spec:** None. The design was agreed in conversation on 2026-12-11 and is summarized here.
Scope is items 1, 2 and 5 of that design, plus the minimum of item 4 that correctness forces
(see Task 3). Item 3, rendered side-by-side variants, is a later plan.

## Global Constraints

- Base: `origin/main` at `4d48b989` or later. Branch `feat/remarp-mac-animation-suggest` from it.
  Open PR #346 also edits `MainWindowController.swift`: merge #346 first, or rebase Task 4 onto it.
- User-facing app copy is Korean, as in the rest of the app. Code comments, README and commit
  messages are English.
- Technique ids, exactly: `auto`, `fragments`, `canvas`, `line-art`, `sketch`, `smil`.
- Swift labels, in this order: `AI에게 맡기기`, `순차 공개`, `캔버스 단계`, `라인 아트 장면`,
  `스케치 다이어그램`, `SMIL 흐름도`.
- Timeouts: 180 s (the existing `TIMEOUT`) for `fragments` and `canvas`; 360 s for `auto`,
  `line-art`, `sketch` and `smil`.
- Every contract is at most 64 KiB (65 536 bytes) of UTF-8. `auto` is about 55 KB with the catalog
  below (41 KB measured on `4d48b989`, plus the two templates). Kiro receives the prompt as its last argv; macOS `ARG_MAX` is 1 MiB.
- Provider flags stay exactly as in `agents.rs` today: tools off for Claude, read-only sandbox
  for Codex, `--trust-tools=` for Kiro, run in an empty temporary folder.
- The existing `agent` op and its request fields are unchanged. The existing cases of `CoreCheck`,
  `EditFlowCheck` and `core/tests/agents.rs` pass unchanged (Tasks 3 and 4 only add cases).
- Every new dialog goes through the `Dialogs.answer` test hook.
- Swift cannot be built on Linux. Tasks 4 and 5 end with a Mac gate: `scripts/check.sh` and
  `scripts/build.sh`, run by the user, before merge.

## Facts this design rests on (checked on `4d48b989`)

- A slide `body` from `compile.py build` keeps its directive lines (`@fit: off`) and its
  `:::script` block. Only `:::notes` is split off (checked with
  `line-art-scene/templates/scene-example.remarp.md`).
- `Library::save` writes only to the working copy (`private.sources` in the generation's
  `data.json`). Nothing writes back to the imported original, and `원본에서 새로고침` rebuilds
  from the original. **So an `<!-- issue: -->` inserted by the app would never reach the file
  that `/slide-fix` reads.** Item 5 is therefore a clipboard hand-off that names the original
  file, not an in-app insertion.
- `Library::save` appends the notes as `:::notes` after the body. A body that already contains
  `:::notes` would hold two notes blocks, so `animate` must split the reply.
- The compiler's issue regex is single-line: `<!--\s*issue:\s*(.+?)\s*-->`.
- `CoreBridge` sends only `op == "agent"` to the concurrent agent queue. Other ops share the
  serial library queue.

## Review Focus

1. **A reply wrapped in a code fence** (` ```markdown … ``` `), which CLIs often return, must
   come out as the bare body. A fence inside the body (a code sample) must survive. Task 3
   pins both.
2. **A reply whose `:::notes` block holds `---` or a nested `:::` line** must not reach save as
   a body with an embedded notes block. Splitting uses the compiler's own rules, and save's
   existing notes check reports the rest. Task 1 (`split-notes`) and Task 3 pin it.
3. **A request containing a newline or `-->`** must still yield one issue comment that the
   compiler extracts and the build strips. Task 2 pins it against the real compiler.
4. **A plugin reference heading that is renamed or moved** must fail a test and the bundle
   check. It must not silently send an empty contract. Task 1 (`check`) and Task 5 pin it.
5. **A long `animate` call** must not block saving, switching slides or the library queue.
   Task 4 pins it with the existing "ping answers during an AI call" pattern.

Known limitations, not covered in this plan:
- A line-art host id can collide with one on another slide. The prompt asks for
  `scene-s<N>`, which is unique unless the deck already uses that id.
- `↓` marks are only as right as the model's revised notes. The user reviews them in the
  second dialog, and nothing counts steps until the variants plan renders candidates.

---

### Task 1: Technique catalog and `split-notes`

**Files:**
- Create: `tools/remarp-mac/app/techniques.py`
- Modify: `tools/remarp-mac/app/compile.py`: add a `split-notes` command; update the module docstring.
- Test: `tools/remarp-mac/tests/test_techniques.py`, `tools/remarp-mac/tests/test_compile.py` (new class `SplitNotes`)

**Interfaces:**
- Produces:
  - `techniques.py contract <id>` prints `{"contract": str}`; an unknown id prints `{"error": str}` and exits 1.
  - `techniques.py check` prints `{"ok": true, "sizes": {id: bytes}}`, or `{"error": str}` and exits 1.
  - `techniques.py bundle <vendor-dir>` copies every catalogued file to its vendor path and prints `{"files": [vendor-relative paths]}`.
  - `compile.py split-notes` reads stdin `{"source": str}` and prints `{"body": str, "notes": str}`. It reuses the existing `split_notes(compiler, raw)`.

**Catalog.** Each entry is (skill, file, heading or `None` for the whole file):

| id | parts | marker the contract must contain |
|---|---|---|
| `fragments` | `reactive-presentation/references/remarp-format-guide.md` § `Element Animations (Fragments)` | `{.click}` |
| `canvas` | same file § `Canvas DSL` | `:::canvas` |
| `line-art` | `line-art-scene/references/slide-embedding.md`, `scene-spec.md`, `motion.md`, `line-art-scene/templates/scene-example.remarp.md` (a complete working slide) | `flowscene.js` |
| `sketch` | `sketch-diagram/references/slide-embedding.md`, `recipes.md`, `sketch-diagram/templates/sketch-opener.html` (the only place the `sk-*` CSS is defined) | `sk-wrap` |
| `smil` | `animated-diagram/references/smil-animation-guide.md`, plus the app-owned note `SMIL_NOTE` | `<animate` |
| `auto` | the five above, each under a `## Technique: <id>` header | all five markers |

Every contract ends with `reactive-presentation/references/step-guidance.md` §
`3. Down marks in the speaker notes`, whose marker is `↓`.

`SMIL_NOTE` is fixed copy, because the animated-diagram skill has no slide-embedding page:
`"Embed the <svg> inside a :::html block with blank lines around it. Put its CSS in a <style>
element inside the same block. Use theme variables (var(--...)), never hex colours."`

**Resolution.** Files are looked up the way `compile.py` looks up the compiler:
- `APP_ROOT/vendor/<dir>/<rest>`, where `reactive-presentation` maps to `remarp` and every
  other skill keeps its name.
- Otherwise the checkout, at `APP_ROOT.parents[1]/plugins/aws-content-plugin/skills/<skill>/<rest>`.

**Section extraction.** A section starts at the heading whose text equals the catalogued
heading. It ends at the next heading of the same or a higher level. Lines inside ```` ``` ````
or `~~~` fences are never headings. The format guide has fenced `## Build Process` and
`## Roadmap` samples inside the fragments section.

- [ ] **Step 1: Write the failing tests** in `test_techniques.py`. Each runs the script with `sys.executable -B`, as `test_compile.py`'s `run()` does:
  - `test_every_contract_has_its_markers_and_fits`: for every id, the contract is non-empty, contains its marker(s) and `↓`, and is ≤ 65 536 bytes.
  - `test_fragments_section_runs_past_fenced_headings`: the `fragments` contract contains `Fragment Best Practices` and not `## Canvas DSL`.
  - `test_canvas_section_stops_at_speaker_notes`: the `canvas` contract contains `Step-Based Reveal` and not `## Speaker Notes`.
  - `test_unknown_id_fails`: `contract nope` exits 1 with `"error"` in its JSON.
  - `test_check_passes_on_checkout`: `check` exits 0 and reports a size for all six ids.
  - `test_check_fails_on_a_missing_heading`: copy the catalogued files into a temporary vendor tree with the fragments heading renamed, run `check` against it, and expect exit 1 naming `fragments`. Point the script at the tree by copying `techniques.py` to `<tmp>/app/` and the files to `<tmp>/vendor/...`.
  - `test_bundle_then_contract_from_vendor`: `bundle <tmp>/vendor`, then a copy of `techniques.py` in `<tmp>/app/` returns the same `line-art` contract as the checkout.
- [ ] **Step 2: Write the failing `SplitNotes` tests** in `test_compile.py`:
  - A source with `:::notes\n…↓\n:::` gives the body without the block and the notes text.
  - A source whose fenced code sample contains `:::notes` keeps that sample in the body and gives empty notes.
  - A source without notes gives itself as the body and `""` as the notes.
- [ ] **Step 3: Run them to make sure they fail.** Run `cd tools/remarp-mac && python3 -m unittest tests.test_techniques tests.test_compile -v`. Expect FAIL: missing script and unknown command.
- [ ] **Step 4: Implement `techniques.py` and the `split-notes` command.** Use stdlib only. Errors follow `compile.py`'s convention: stdout carries only JSON, and a failure prints `{"error"}` and exits 1.
- [ ] **Step 5: Run the tests to make sure they pass**, together with the existing suite. Run `cd tools/remarp-mac && python3 -m unittest discover -s tests -p 'test_*.py'`. Expect OK. The six existing skips stay skips.
- [ ] **Step 6: Commit** with `feat(remarp-mac): technique contracts from plugin references and split-notes`.

### Task 2: Claude Code hand-off text

**Files:**
- Modify: `tools/remarp-mac/core/src/agents.rs`
- Modify: `tools/remarp-mac/core/src/lib.rs`: add a `"handoff"` arm to `dispatch`.
- Test: `tools/remarp-mac/core/tests/agents.rs`

**Interfaces:**
- Produces: `pub fn handoff(origin: &str, file: &str, index: usize, title: &str, label: &str, instruction: &str) -> Result<serde_json::Value, String>`, returning `{"issue": String, "text": String}`. `file` is the slide's source file from the build (`slides[i].file`); the source path is `origin/file` when `origin` is a directory, else `origin`.
- Dispatch: `{"op":"handoff","origin","file","index","title","label","instruction"}`.

**Behaviour:**
- `issue` is `<!-- issue: 애니메이션(<label>): <instruction'> -->`. In `instruction'`, every
  whitespace run, newlines included, becomes one space, `-->` becomes `→`, and the ends are
  trimmed.
- `text` is fixed copy:

  ```
  <source path>에서 제목이 "<title>"인 슬라이드(앱 기준 <index+1>번) 제목 바로 아래에 다음 주석을 넣고 /slide-fix로 반영해 줘.

  <issue>
  ```

  The app counts slides across the whole deck, block title slides included, so the title leads
  and the number is secondary. An empty title is written as `(제목 없음)`.

- An empty `origin` is `Err(library::NO_ORIGIN)`. An empty `instruction'` is
  `Err("요청을 입력하세요.")`.

- [ ] **Step 1: Write the failing tests:**
  - `handoff_text_names_the_file_slide_and_issue`: `handoff("/d/deck.md", "deck.md", 6, "제목", "라인 아트 장면", "흐름을\n단계로 -->")`. Expect `issue == "<!-- issue: 애니메이션(라인 아트 장면): 흐름을 단계로 → -->"`, `text` starting with `/d/deck.md에서 제목이 "제목"인 슬라이드(앱 기준 7번)`, and `text` ending with `issue`.
  - `a_project_folder_origin_names_the_block_file`: with `origin` set to a temporary directory and `file` set to `02-intro.md`, `text` starts with `<dir>/02-intro.md에서`.
  - `an_untitled_slide_says_so`: `title ""` gives `제목이 "(제목 없음)"인`.
  - `the_issue_survives_the_compiler`: write a one-slide deck (`---`, `## T`, the `issue` line, `- a`) to a temporary folder. Run `remarp_to_slides.py issues <file> --json` through `python::run`, with the compiler path from `common::manifest()`. Expect the output to contain the cleaned instruction. Then `compile.py build` the deck and expect the HTML to have no `issue:`.
  - `handoff_without_origin_or_request_is_refused`: covers both errors.
- [ ] **Step 2: Run them to make sure they fail.** Run `cd tools/remarp-mac/core && cargo test --test agents`. Expect a compile error: `handoff` is not found.
- [ ] **Step 3: Implement `handoff` and its dispatch arm.**
- [ ] **Step 4: Run all core tests to make sure they pass.** Run `cargo test`. Expect every suite `ok`.
- [ ] **Step 5: Commit** with `feat(remarp-mac): Claude Code hand-off text for a slide request`.

### Task 3: `animate`: contract prompt, timeout, fence strip, notes split

**Files:**
- Modify: `tools/remarp-mac/core/src/agents.rs`
- Modify: `tools/remarp-mac/core/src/lib.rs`: add an `"animate"` arm.
- Test: `tools/remarp-mac/core/tests/agents.rs`

**Interfaces:**
- Consumes: `techniques.py contract <id>` and `compile.py split-notes` (Task 1). Both are found
  beside `Library::from_env().compile_py`, via `with_file_name`.
- Produces:
  - `fn run_cli(provider: &str, executable: &str, model: &str, prompt: &str, timeout: Duration) -> Result<String, String>`: today's body of `suggest` from the path check to the empty-reply check. `suggest` becomes a call to it with `TIMEOUT`.
  - `pub fn timeout_for(technique: &str) -> Duration`
  - `pub fn strip_outer_fence(reply: &str) -> &str`: removes one fence only when the whole trimmed reply is a single fenced block.
  - `pub fn animation_prompt(contract: &str, request: &AnimateRequest) -> String`
  - `pub struct AnimateRequest { provider, executable, model, technique, instruction, body, notes, index: usize, previous_title, next_title }` (all `String` except `index`), deserialized from the dispatch request. Missing optional titles default to `""`.
  - `pub fn animate(request: &AnimateRequest, app_dir: &Path) -> Result<serde_json::Value, String>` returns `{"body": String, "notes": String | null}`. `notes` is `null` when the reply has no `:::notes` block or the block equals the current notes after trimming.
- Dispatch: `{"op":"animate", …AnimateRequest fields}`. The `agent` arm is untouched.

**Prompt.** Fixed lead, then the contract, then one JSON line:

```
Rewrite one Remarp slide so it presents its content with the technique below.
Return the slide body as Remarp Markdown, without enclosing code fences. Keep the slide's title and directives unless the technique requires a directive.
If the number of steps changes, end with a :::notes block holding the revised speaker notes, one ↓ per step.
Name any scene or diagram host element scene-s<N>, where N is slide_number.
Use theme variables (var(--...)) for colours, never hex values.
<contract>
…
</contract>
{"technique":…,"instruction":…,"slide_number":index+1,"slide":body,"notes":…,"previous_title":…,"next_title":…}
```

- [ ] **Step 1: Write the failing tests.** Extend the fake-CLI pattern with a second script that writes its stdin or last argv to a file beside itself, then prints a canned reply.
  - `animate_sends_the_contract_and_the_slide`: for each provider, the captured prompt contains `{.click}`, `<contract>`, the body text and `"slide_number":3` for `index: 2`, `technique: "fragments"`.
  - `a_fenced_reply_with_notes_is_split`: the reply ```` ```markdown\n## T\n\n- a {.click}\n\n:::notes\n하나↓\n:::\n``` ```` gives `body` without the fence or notes and `notes == "하나↓"`.
  - `a_code_sample_inside_the_body_survives`: a reply with an inner fenced block and no outer fence comes back unchanged and with `notes` null.
  - `unchanged_notes_come_back_null`.
  - `timeouts_by_technique`: `fragments` and `canvas` → 180 s; the other four → 360 s.
  - `an_unknown_technique_is_refused_before_the_cli_runs`: the fake CLI's capture file does not exist afterwards.
  - The existing three tests pass unchanged.
- [ ] **Step 2: Run them to make sure they fail.** Run `cargo test --test agents`. Expect a compile error: `animate` is not found.
- [ ] **Step 3: Implement.** Refactor `run_cli` first and run the existing tests green. Then add `animate`.
- [ ] **Step 4: Run all core tests to make sure they pass.** Run `cargo test`. Expect every suite `ok`.
- [ ] **Step 5: Commit** with `feat(remarp-mac): animation suggestions that follow a technique contract`.

### Task 4: App: technique picker, two reviews, hand-off to the clipboard

**Files:**
- Modify: `tools/remarp-mac/app/Sources/Core/CoreBridge.swift`: route `animate` to `agentQueue` as well.
- Modify: `tools/remarp-mac/app/Sources/Core/Models.swift`: add `var file: String = ""` to `Slide`, decoded from the slide JSON the core already returns, and `""` when absent.
- Modify: `tools/remarp-mac/app/Sources/Main/Dialogs.swift`: add `AnimationRequest` and `animation(...)`.
- Modify: `tools/remarp-mac/app/Sources/Main/InspectorViewController.swift`: add an `애니메이션…` button and `onAnimate`.
- Modify: `tools/remarp-mac/app/Sources/Main/MainWindowController.swift`: add `animate(with:)` and `apply(_:body:notes:)`.
- Test: `tools/remarp-mac/tests/swift/EditFlowCheck/main.swift`

**Interfaces:**
- Consumes: the `animate` and `handoff` ops (Tasks 2 and 3).
- Produces:
  - `struct AnimationRequest { let technique: String; let label: String; let instruction: String; let handoff: Bool }`
  - `static func animation(_ title: String, techniques: [(id: String, label: String)]) -> AnimationRequest?`: a popup, an instruction field, and the buttons `제안 받기`, `Claude Code로 넘기기` and `취소`. While `answer` is set, it returns `animationAnswer`, or nil when `answer(title)` is false.
  - `static var animationAnswer: AnimationRequest?`, a test hook beside `answer`.
  - `func apply(_ target: SuggestionTarget, body: String, notes: String?) -> Bool`, with the same deck, generation and index guard as `apply(_:text:)`.

**Flow** of `animate(with provider: String)`:
0. Use the same guard as `suggest`: return when `inspector.buffer` is nil or `suggesting` is
   true. Set `suggesting` and `activity` for the CLI call. The `애니메이션…` button follows
   `suggestButton`'s enabled rule.
1. Ask with `Dialogs.animation("애니메이션으로 표현", …)`.
2. On `handoff`:
   - Call `handoff` with the deck's `origin` and the slide's `file`, index, title, label and instruction.
   - Put `text` on `NSPasteboard.general`.
   - Alert `Claude Code에 붙여 넣으세요`. Its message says that after `/slide-fix` finishes,
     원본에서 새로고침 (⌘R) shows the result. When `deck.edited` is true, it adds that edits
     made in this working copy are not in the original.
   - No provider path is required for this branch.
3. On `제안 받기`:
   - Require the provider path, as `suggest` does.
   - Call `animate` with the body, the notes, the index and the neighbouring slides' titles
     (`""` at either end).
   - Review the body (`수정 제안 검토`, `작업본에 적용`). If `notes` is non-null, review it as
     well (`노트 검토 (↓ 단계 표시)`, `노트에도 적용`). Cancelling the notes review applies the
     body alone.
   - Then `apply` and `saveIfNeeded()`.
   - On a moved slide or deck, show the same alert as `suggest`.

- [ ] **Step 1: Extend `EditFlowCheck`.**
  - Add a fake CLI that returns `## 제목\n\n- a {.click}\n\n:::notes\n하나↓\n:::`.
  - Check that `animate` with `animationAnswer = (fragments, …, handoff: false)` leaves the
    buffer's body without `:::notes`, leaves the notes as `하나↓`, and saves.
  - Check that `handoff: true` puts text containing the deck's origin path and `<!-- issue:` on
    the pasteboard, and makes no core `animate` call: the fake CLI's capture file is absent.
  - Check that `ping` answers in under 1 s while a slow fake `animate` runs. Copy the existing
    `agent` case.
- [ ] **Step 2: Implement** the four Swift changes.
- [ ] **Step 3 (Mac gate): run the checks.** Run `tools/remarp-mac/scripts/check.sh` on a Mac. Expect `EditFlowCheck PASS`, `CoreCheck PASS`, and no new FAIL. This cannot be run on Linux. Record the result in the PR.
- [ ] **Step 4: Commit** with `feat(remarp-mac): ask for an animation or hand a slide to Claude Code`.

### Task 5: Bundle the contracts and document the feature

**Files:**
- Modify: `tools/remarp-mac/scripts/build.sh`
- Modify: `tools/remarp-mac/README.md`, the "Editing" section.

**Changes:**
- `build.sh`:
  - Copy `app/techniques.py` with `compile.py` and `presenter.js`.
  - After the vendor copies, run `python3 -B app/techniques.py bundle "$vendor"`.
  - Extend the bundle check with `python3 -B "$dest/Contents/Resources/app/techniques.py" check`.
    A non-zero exit fails the build with `bundle check: technique contracts do not resolve`.
- README: add two sentences after the CLI-revision sentence. The first says that 애니메이션… asks
  the CLI to restyle the slide with a chosen technique and shows the body and the revised notes
  for review. The second says that Claude Code로 넘기기 copies a request for `/slide-fix` that
  names the original file, because the app's edits stay in the working copy.

- [ ] **Step 1: Make the changes.**
- [ ] **Step 2: Check the script syntax on Linux.** Run `bash -n tools/remarp-mac/scripts/build.sh`. Expect no output.
- [ ] **Step 3 (Mac gate): run the build.** Run `tools/remarp-mac/scripts/build.sh` on a Mac. Expect the line `bundle check: … resolve` and no `bundle check:` failure.
- [ ] **Step 4: Commit** with `build(remarp-mac): bundle technique contracts and describe animation requests`.

---

## Verification before the PR

- Run on Linux, from `tools/remarp-mac`:
  - `python3 -m unittest discover -s tests -p 'test_*.py'`
  - `(cd core && cargo test)`
- Run repository-wide, as documented in the root `CLAUDE.md`. These are unaffected but required:
  - `bash tests/run-all.sh`
  - `python3 scripts/test-plugins.py`
- The PR body lists the two Mac gates (Task 4 Step 3 and Task 5 Step 3) as open until the user
  runs them.
