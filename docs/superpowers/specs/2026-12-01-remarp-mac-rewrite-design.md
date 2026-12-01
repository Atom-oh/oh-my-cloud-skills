# Remarp for Mac: rewrite of the app

Date: 2026-12-01. Status: draft for review. Scope: `tools/remarp-mac`.

## Intent

Remarp for Mac is where a presenter opens a deck, checks it, makes small fixes and presents
it, the way PowerPoint's normal view and presenter view work together. Presenting is the
main job; editing supports it.

The current app works but looks unfinished: a fixed 1160 × 792 window on a 2560 × 1440
display, a letterboxed preview, an empty source box for decks opened from HTML, a 70 px
notes box, deck chrome inside the preview, one flat row of eleven equal buttons and no
slide list. The user asked for a full rewrite of the app code; the existing Swift and Python
app code may be discarded.

## Goals

- A main window in the style the user picked (option A, "macOS default, like Keynote"):
  unified toolbar, translucent sidebar of slide thumbnails, the slide filling the stage at
  its aspect ratio, speaker notes under it, an editing inspector on the right that is
  collapsed by default. System font, system colours and accent, light and dark appearance.
- The window opens large (about 85 % of the screen's visible frame the first time) and
  remembers its frame and every divider position.
- Every feature that exists today keeps working (list below).
- A structure that the cloud sharing design
  (`2026-12-01-remarp-cloud-sharing-design.md`) can plug into without another rewrite.

## Non-goals

- Cloud sharing itself. That design has its own plan; this rewrite only leaves room for it.
- Rich WYSIWYG slide editing, adding, deleting or reordering slides.
- An Xcode project, SwiftUI, or a raised minimum macOS version (stays macOS 13).
- Migrating working copies from the old library. Decks are re-imported from their sources.

## Anti-goals (a failure even if it works)

- The window looks like a web page or a developer tool again: custom-drawn chrome, hard-coded
  colours that ignore dark mode, uneven spacing, unlabeled controls.
- Deck HTML gains any way to call native code.
- A presenter-mode feature regresses: two screens, timer, notes that follow ↓, step cue,
  pen, dividers, stage mode.

## What stays as it is

- The Remarp compiler in `plugins/aws-content-plugin/skills/reactive-presentation/scripts`
  (Python). The app calls it; it is not part of the rewrite.
- `app/presenter.js`, the script injected into presentation deck views: stage mode, rich
  notes, step cue and step number, pen bridge. It moves with the new app unchanged unless a
  feature needs more from it.
- The release entry points used by `.github/workflows/remarp-release.yml`:
  `python3 -B -m unittest discover -s tests` run in `tools/remarp-mac`, and
  `tools/remarp-mac/scripts/package-release.sh` producing
  `build/release/remarp-macos-<arch>.zip` and the VSIX.
- Build with `swiftc` from `scripts/build.sh`, the vendored PyYAML and compiler copy, an ad hoc
  signature, and the bundle identifier `studio.reactive.presenter`.

## What is removed

- Key-based sharing: `service/server.py`, its tests, and the app's URL open, publish and
  download dialogs. The cloud sharing design replaces it. Until that ships the app has no
  sharing (decided with the user).

## Features to rebuild

Behaviour, not code, carries over. The current tests describe most of it and are ported as
acceptance tests.

| Area | Behaviour |
|---|---|
| Import | A Remarp `.md`, a block project folder, or a built Remarp HTML. For HTML, find the `remarp-source` file in the HTML's folder or the one above; build it if found; otherwise open the HTML for presenting only, with its notes from `presenterNotes`, and say why. Reject other HTML. |
| Build | Compile with the plugin compiler into an immutable generation: audience bundle with notes stripped, CSP added, remote web-font imports dropped, every other resource local or rejected; a private editor map with sources, assets, sizes and notes. Keep one previous generation while a view may still read it. |
| Edit | Change one slide's source span and its notes; per-slide or whole-deck body text size (10–96 px); revert; save before switching slides or quitting. Notes cannot contain block or slide separators. |
| AI suggestion | Claude, Codex or Kiro CLI with tools off or read-only, run in an empty temporary folder with a timeout; the suggestion is reviewed before it is applied. |
| Library | Working copies under Application Support; recent list; reopen the last deck at launch. |
| Preview | The deck served from a loopback server with a random path and a Host check; non-persistent web data; navigation kept inside the deck. |
| Presenter | Audience window on the external display, presenter window on the built-in one, swap, re-arrange on display changes, presenter-off mode, timer with pause that counts sleep, current snapshot and next preview with a divider between them, notes below with a divider, notes rendered by the deck with ↓ marks and following the step, step cue, note size A−/A+ and ⌘−/⌘+, stage mode on by default with F/⌘F, pen bar and keys (O, I, U, Y, C, Esc), keys → Space PgDn ← PgUp ↑ ↓ P Esc. |

## Main window

```
┌ ● ● ●  [＋ Import ▾] [Recent ▾]   Deck title · 25 slides       [Edit] [Presenter ▾] [▶ Present] ┐
├────────────┬───────────────────────────────────────────────────┬──────────────────┤
│ SLIDES     │                                                   │ (Edit inspector, │
│ 1 ▣        │             slide, 16:9, fills the stage          │  collapsed by    │
│ 2 ▣        │                                                   │  default)        │
│ 3 ▣        ├───────────────────────────────────────────────────┤ Source           │
│ …          │ SPEAKER NOTES                     A− 20px A+      │ Notes            │
│            │ rich notes, ↓ marks                               │ Text size        │
├────────────┴───────────────────────────────────────────────────┴──────────────────┤
│ [Presentation only]  v0 · saved                                              1 / 25 │
└──────────────────────────────────────────────────────────────────────────────────────┘
```

- Window: `NSSplitViewController` with a sidebar item (source-list material), the stage and
  notes in a vertical split, and an inspector item that collapses. Unified toolbar
  (`NSToolbar`) with standard items; the window title shows the deck name and slide count.
- Sidebar: slide thumbnails with numbers, the current one ringed in the accent colour, arrow
  keys move the selection. Thumbnails are snapshots of each slide at its first step, made
  off screen after a build and cached per generation.
- Stage: the slide sits at its own aspect ratio on a neutral background with a soft shadow,
  no letterbox inside the slide view. Deck chrome is hidden (stage mode). Clicking a
  thumbnail shows that slide.
- Notes pane: the deck's own notes rendering, as in presenter mode, with its own size control.
- Inspector: source of the selected slide (monospaced), notes, text size and scope, Save,
  Revert, AI suggestion. For a presentation-only deck the Edit button is disabled and its
  tooltip says how to open the source instead.
- Status bar: a pill for the deck state (Presentation only, Editable), version and save
  state, slide position.
- Menu bar: File (Import…, Open Recent, Close), Edit (standard), View (Show Sidebar, Show
  Inspector, note size), Play (Present ⌘⌥P, Presenter on/off), Window, Help.
- Empty state: a centred panel with Import and Recent, and a line on what can be opened.

## Structure

- Swift, AppKit, built in code. Files grouped by role: app and menus; library and store;
  worker client; main window (sidebar, stage, notes, inspector, toolbar, status); presenter
  (controller, audience window, presenter window, pen pad, clock); shared web views (deck
  view with the injected script, notes view with scripts off).
- A `DeckStore` protocol with a local implementation. The cloud sharing work adds a cloud
  implementation and the account and share UI against it.
- Rust core (revised 2026-12-01, user preference for Rust over Python for resource use): a
  Rust library (`core/`, built as a static library and linked into the app) owns the
  library of working copies, generations and leases, the resource walk, CSP and font-import
  rules, built-HTML import, the AI CLI adapters and the loopback server for deck files. The
  app calls it in process through a small C interface that takes and returns JSON. No
  Python process stays resident.
- Python only compiles. `app/compile.py` is a thin wrapper around the plugin compiler: it
  builds a staged source tree into audience HTML plus the editor map, and splices a notes
  block into a slide's source with the compiler's own fence and notes rules. The Rust core
  runs it as a short-lived subprocess on import and save (about 0.3 s and 40 MB peak for
  the example deck, measured 2026-12-01) with a timeout. The compiler stays the plugin's
  single implementation.
- The new library lives under `Application Support/remarp/`. The old `Reactive Studio`
  library is left untouched.

## Testing

- Rust: the import, build, save, asset, HTML-import and agent tests ported to `cargo test`.
- Python: tests for `compile.py` (compile output, notes extraction, notes splice); the
  service tests are deleted with the service.
- Swift checks compiled and run by `scripts/build.sh`: the session clock, the presenter
  window layout and pen strokes, and the WebKit check of stage mode, notes, step cue and pen
  against a compiled deck.
- A screenshot check renders the main window with the example deck in light and dark
  appearance for review.

## Calls made after the builder check

These were settled by the author; the user may still change them.

- **Baseline.** The behaviour to keep is the current working tree on
  `feat/remarp-release-tools` (HTML import, presenter fixes, pen, notes follow), which the
  user tried. It is committed before the rewrite starts so the rewrite has a clean base.
- **What moves to Rust.** The rules proven in `render.py` and `workspace.py` (CSP, resource
  walk, remote font imports, HTML slide and notes reading, generations, leases, save
  splicing by UTF-16 span) are ported to Rust with their tests as `cargo test` cases. What
  needs the compiler's parser (compiling, notes extraction from the editor map, the notes
  splice) stays in `app/compile.py`. The library layout may change freely; keep immutable
  generations, one previous generation, and a read lease while a presentation reads one.
- **Processes.** One app process. The Rust core runs the loopback server on a background
  thread and runs `compile.py` only while building. The library root stays overridable for
  tests through `REMARP_LIBRARY`. `python3 -B -m unittest discover -s tests` keeps testing
  `compile.py`; `cargo test` in `core/` tests the Rust core, and the release workflow runs
  both.
- **Checks in the release gate.** `scripts/build.sh` runs the clock check and the presenter
  layout check (AppKit only, no network). The WebKit deck check needs a compiled deck and a
  loopback server, so it runs from `scripts/check.sh` locally and is not part of the release
  gate. A skipped check is reported as skipped, never as passed.
- **Library and recent list.** A working copy is the imported sources and assets plus saved
  edits, independent of the original file. Recent items are keyed by working-copy id, so
  moving or deleting the original does not break them. Launch reopens the last working copy.
- **`DeckStore`.** Async; covers list, import, open, save with the base generation (a stale
  base is a conflict), revert, delete. The cloud work adds publish, versions and shares in
  its own protocol on top, without changing these calls. "v0" in the status bar is the
  published version; local saves show "Saved" or "Edited".
- **Window placement.** First launch: 85 % of the main screen's visible frame, centred. A
  saved frame that no longer fits any screen is moved and shrunk onto the main screen.
- **Thumbnails.** A slide at its first step, before any ↓ or →. Made from a hidden but real
  window (so Canvas and scenes render), queued one slide at a time after each build, shown as
  numbered placeholders until ready. Target: all slides of a 25-slide deck within about five
  seconds on an Apple silicon Mac.
- **Presentation-only decks.** Slide titles and notes come from the HTML (`html_slides`), as
  the import does today; thumbnails and the notes pane work the same as for editable decks;
  the inspector and AI suggestion are disabled.
- **AI providers.** Claude, Codex and Kiro, as the current app has them; executable path and
  model are set per provider in Settings.
- **Version.** `CFBundleShortVersionString` becomes 0.2.0; the release tag scheme stays.

## Left to the builder

- Exact spacing, sizes and SF Symbols, within the macOS look the user picked.
- How thumbnails are queued and cached.
- The worker's message names and error shapes.
- Splitting files and naming types.

## Approaches considered

Core language (revised 2026-12-01 after the user preferred Rust to Python for resource use):

1. Rust core linked into the app, Python only for compiling (picked). No resident Python;
   one compiler, shared with the plugin.
2. Port the compiler to Rust as well. No Python at run time, but a second compiler of about
   7,200 lines to keep in step with the plugin, with drift in output.
3. Swift core, Python only for compiling. Simplest build, but not the user's preferred
   language and no gain in resources over option 1.

Window and UI:

1. AppKit standard components, rewritten from scratch (picked). Matches option A with
   system parts, keeps macOS 13 and the existing build and release path.
2. SwiftUI for the main window. Least layout code, but a bridge to the AppKit presenter and
   web views, and the inspector needs macOS 14.
3. HTML and CSS chrome in a web view. Closest to the mockup, but feels like a web page and
   needs a native bridge from web content, against the app's rule.
