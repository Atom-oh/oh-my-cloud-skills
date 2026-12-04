# Present from a URL Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Open a published Remarp deck URL in the Mac app, check it, and present it live.

**Architecture:** Swift fetches the page and checks its references with URLSession; the Rust core parses the fetched HTML (`read_html`) with the existing slide, notes and reference parsers. A URL deck is a `Deck` whose address is the remote URL; the main window, thumbnails and presenter use it unchanged.

**Tech Stack:** Swift (AppKit, URLSession), Rust core, existing checks.

**Spec:** `docs/superpowers/specs/2026-12-01-remarp-url-present-design.md`

## Global Constraints

- No HTTP client in the Rust core; Swift does all network access.
- Blocking checks: `https` (or `http` only to `localhost`, `127.0.0.1`, `::1`), status 200 within 20 s, page ≤ 20 MB, `generator` meta `remarp`, ≥ 1 slide.
- Warnings: directly referenced local resources that do not answer 2xx (HEAD, falling back to GET), 10 s each, at most 8 at a time.
- The fragment is dropped; the query string is kept.
- URL decks are presentation-only and say they need the network.
- UI copy Korean; code and docs English. One commit per shell command (secret-scan hook).

## Review Focus

1. A URL that redirects to another host: references resolve against the final URL, and the deck view's navigation guard uses the final URL's folder. → Task 2 check with a redirect.
2. A page that is not HTML (PDF, image) or is huge: refused with a readable error, nothing hangs. → Task 2 checks.
3. Opening a URL while edits are unsaved in a working copy: they are saved first. → Task 3 (uses `saveIfNeeded`).
4. A URL deck in Recent whose page is gone: reopening shows the check failure, not a crash. → Task 3 check.
5. Presenting a URL deck: no read lease is taken on a nonexistent local generation. → Task 3 check.

---

### Task 1: `read_html` in the core

**Files:** Modify `core/src/build.rs`, `core/src/htmldeck.rs`, `core/src/lib.rs`; Test `core/tests/htmldeck.rs`

**Interfaces:**
- Produces: `htmldeck::read_html(text: &str) -> Result<Value, String>` → `{"remarp": bool, "slides": [...], "local": [String], "remote": [String]}`; op `read_html {text}`. `build::page_references(html: &str) -> (Vec<String>, Vec<String>)` (local refs relative to the page, remote refs), reusing the HTML, script and CSS scanners.

- [ ] **Step 1:** Test `read_html_lists_slides_and_references`: a compiled fixture page gives `remarp: true`, 2 slides with notes on slide 1, `local` containing `common/slide-framework.js`, and a page with `<link rel="stylesheet" href="https://cdn.example/a.css">` lists it under `remote`; a non-Remarp page gives `remarp: false`.
- [ ] **Step 2:** Run `cargo test --test htmldeck` → FAIL (missing).
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `cargo test` → PASS.
- [ ] **Step 5:** Commit `feat(remarp-mac): read titles, notes and references from fetched HTML`.

### Task 2: URL inspection

**Files:** Create `app/Sources/Core/URLInspector.swift`, `tests/swift/RemoteCheck/main.swift`; Modify `app/Sources/Core/Models.swift`, `scripts/check.sh`

**Interfaces:**
- Produces: `struct Inspection { var deck: Deck?; var errors: [String]; var warnings: [String]; var info: [String] }`; `enum URLInspector { static func inspect(_ url: URL) async -> Inspection }`.
- Produces in `Deck`: `remote: URL?` (the page URL with its query, no fragment). For a URL deck: `id` = `url:` + SHA-256 hex of the URL, `generation` = SHA-256 hex of the page, `entry` = the URL, `editable` false.

- [ ] **Step 1:** `RemoteCheck`: `check.sh` serves a compiled fixture deck with `python3 -m http.server` on 127.0.0.1. Cases: the deck → no errors or warnings, 2 slides, notes info; the same deck with one referenced file removed → one warning naming it; a plain HTML page → error `Remarp로 만든 HTML이 아닙니다`; a 404 → error; `http://example.com/x.html` → scheme error without a request; a redirect to the deck → resolves against the final URL; a PDF → error.
- [ ] **Step 2:** Run `scripts/check.sh` → RemoteCheck FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `scripts/check.sh` → PASS.
- [ ] **Step 5:** Commit `feat(remarp-mac): check a deck URL before presenting it`.

### Task 3: Open URL in the app

**Files:** Modify `app/Sources/App/MainMenu.swift`, `app/Sources/Main/{ImportController,MainWindowController,Toolbar,EmptyStateView,StatusBar}.swift`, `app/Sources/Core/{DeckStore,Settings}.swift`, `tests/swift/RemoteCheck/main.swift`, `README.md`

**Interfaces:**
- Produces: `DeckActions.openURL(_:)` (⇧⌘O); `ImportController.openURL(_ url: URL) async`; `Settings.recentURLs` (`[url, title, touched]`, newest first, at most 12); `LocalDeckStore.address(for:)` returns `deck.remote` when set; recent menus list URL decks with id `url:…`.

- [ ] **Step 1:** Extend `RemoteCheck`: `openURL` on the served deck shows it in the main window with the stage ready and the status bar saying it is online; Recent contains it; reopening it after the server stops shows the check failure through `Dialogs.answer`; `PresentationController` for a URL deck starts without a lease error.
- [ ] **Step 2:** Run → FAIL.
- [ ] **Step 3:** Implement the menu item, toolbar button, empty-state button, dialog, recent and status.
- [ ] **Step 4:** All suites → PASS; README gains a "Present from a URL" section.
- [ ] **Step 5:** Commit `feat(remarp-mac): open and present a deck URL`.
