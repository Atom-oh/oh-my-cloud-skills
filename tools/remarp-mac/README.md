# remarp for Mac

A native macOS app for checking, lightly editing and presenting Remarp decks. Presenting is the
main job, like PowerPoint's normal view and presenter view working together.

The window has a sidebar of slide thumbnails, the slide on a stage at its own aspect ratio,
speaker notes under it, and an editing inspector on the right that stays collapsed until you
need it. It uses system fonts and colours and follows light and dark appearance.

## What it opens

- A Remarp Markdown file (`.md`, `.remarp.md`) or a block project folder.
- PDF or PPTX files, including URLs ending in those extensions. Each page becomes an
  editable local slide. PDFKit extracts text and a page image, including for scanned pages.
  PPTX uses presentation order, text, speaker notes and embedded PNG, JPEG and GIF pictures.
  Layout, transitions, master graphics and charts may need manual adjustment.
- HTML v1 files or their folders. The editor shows each slide's inner HTML and keeps notes
  in the local working copy. During editing, resource paths refer to the saved bundle.
  Add new images to the original folder and reference them before importing. The app resolves the shared Framework 4.0 assets at build time.
- A built Remarp HTML file (a page with `<meta name="generator" content="remarp">`). The page
  itself is the original, whether or not the Markdown named in its `remarp-source` tag is still
  around: the inspector lists each slide's text nodes, and only the text you change is replaced,
  so markup, nested tags, layout, CSS, scripts, inline and relative assets, notes and animations
  keep every byte. See "Editing a built HTML deck". A page the app cannot read with certainty
  (a comment or slide that never closes, slide markup inside a script) is not edited: it opens
  through its `remarp-source` file when that sits in the same folder or the folder above, or else
  for presenting only, and the app says why.

Each import becomes a working copy in `~/Library/Application Support/remarp/` (set
`REMARP_LIBRARY` to use another folder). Saving writes to the working copy, never to the original
file; only 원본 HTML에 쓰기 for a built HTML deck writes back, after you confirm. File ▸
Recent and the toolbar list recent working copies, and the app reopens the last one at launch.
Working copies of the earlier app (`Reactive Studio`) are not read; import their sources again.

A working copy does not follow later changes to the original. 원본에서 새로고침 (⌘R, File
menu or the toolbar) reads the original file or folder again into the same working copy and
reopens it at the current slide. A URL deck reloads its page. Edits saved or typed in the app
since the import are replaced by the original, so the app asks first when there are any.
Working copies imported before this feature have no recorded origin; import them once more.

Remote web-font imports in a deck are dropped and the deck falls back to system fonts; any
other remote resource is refused, so a deck always plays offline.

### HTML pages not made with Remarp

A single-page HTML deck or document from another tool (written by hand or by Claude), as a file
or a URL, opens as it is: no theme, no Markdown, no `remarp.md`. The page's CSS, scripts, layout,
images, animations and interactions run unchanged. The app injects an adapter (`app/compat.js`)
that finds the slides:

- A slide group: sibling elements where one fills the page and the rest are hidden, for example
  `.slide` with an `on` or `active` class. A slide that is still fading in counts as shown. The
  adapter moves through the deck by pressing the keys the page already handles (→, ←, Home) and
  jumps through its `#n` address, so the deck's own click steps, counter and scaling keep working.
- Explicit stacked slides (`.slide`, `[data-slide]`, `.slides > section`) that are all shown:
  one is shown at a time. So are the bare sections of `body` or `main` on a page that fits on one
  screen and does not scroll.
- Otherwise, a page that scrolls (the window, or an inner scroll-snap column) is presented in
  scroll mode. Its slides are the blocks of its main column at least 160 points high, or a quarter
  of the screen on a small window (stepping through single-child wrappers; fixed or sticky bars,
  `nav` and `aside` are skipped), or else its outermost `section` and `article` elements. Moving
  scrolls the block to the top; the current slide is the last block whose top is above a third of
  the scrolling view (the window or the column), or the last block once the page is scrolled to its end. Nothing on the page is
  hidden or restyled. The 160-point threshold does not depend on the window, so the probe and the
  audience screen find the same blocks, except blocks sized by the window (`vh`) near 160 points:
  those can count differently on another screen. The slide list keeps the probe's count, so titles
  and notes can then be one block off, and a draft conversion is refused.

Titles come from `data-title` or the first heading. Notes come from `aside.notes`,
`template.notes-src`, `data-notes` or `.notes`, read once in the language the page opens in.
Note edits are kept on this Mac, as for a built Remarp deck.

Before it opens, the app loads the page offscreen and moves it once. A page whose slides it
cannot find, or that does not move, is refused: "이 HTML에서 슬라이드를 찾지 못해 발표할 수 없습니다."
A local copy drops remote web-font links (Google Fonts, Typekit, Bunny Fonts, and font stylesheets
such as Pretendard on a CDN) and refuses other remote files. Files the page loads only from script
are not copied; present such a deck from its web address. The deck's own buttons and counter stay
visible on the audience screen.

**Editing such a page in place.** A local file opens as kind `html` when it has text the app can
change safely; the inspector then shows 슬라이드 텍스트 as for a built Remarp deck, and ⌘S, 원본
HTML에 쓰기…, the backup, the atomic replace and the conflict check work the same way (see
"Editing a built HTML deck"). The page has no slide markup the core can trust, so the core
(`core/src/htmlpage.rs`) lists the page's static text nodes from `<body>` on, outside scripts,
styles, templates, `noscript`, SVG, MathML, notes and attributes, and aligns them in document order
with the text nodes WebKit showed during the offscreen check, each tagged with its slide. The
check also records which nodes the page's scripts changed or removed while it moved. A row is
editable only when its text is in the file, unchanged by the scripts and placed with certainty.
Other rows are listed read-only with the reason: text a script changes (a clock, a counter, a
language switch), text a script made (lists built from data), text the page does not show, a
repeated text whose copies a script changed, or a character reference the app cannot write back.
Text outside every slide (menus, page headers) is not listed; the notice counts it. A page with no
safe text opens for presenting only, as before. After an edit the node list must be the same and
every other node byte for byte as written, or the save is refused. 편집 가능한 초안으로 변환 is
still available for these pages. A URL is never edited.

Limits: text a script replaces only later (after a click, or on a timer that has not fired during
the check) is offered for editing, and the page then shows what its script writes. Slides that a
script builds entirely, and text inside SVG, are read-only. Pages that change the order of their
text nodes at load can leave a repeated text read-only. Text written in `<head>` (which WebKit
moves into the body) is listed as text a script made, and is read-only.

## Present from a URL

URL 열기 (⇧⌘O, the toolbar or the empty window) presents a deck that was built with the
`reactive-presentation` skill and published on the web, straight from its address; nothing is
downloaded. Before it opens, the app checks the address:

- It refuses anything but `https` (plain `http` only to this Mac), a page that does not answer
  200 within 20 s, a page over 20 MB, and a deck with no slides. A page not made with Remarp is
  loaded offscreen to find its slides first (see "HTML pages not made with Remarp").
- It warns about every file the page refers to directly (`common/*.js`, styles, images) that does
  not load, and lets you open the deck anyway.
- It reports how many slides have notes. Files on other sites (web fonts) and files that scripts
  load while the deck runs are not checked ahead; the browser loads them while you present.

A URL deck works like a built HTML deck (notes that follow ↓, thumbnails, stage mode, pen) and
cannot be edited. The query string, such as `?theme=dark`, is kept; the slide number in the
fragment is not. The status bar shows that presenting needs the network, and Recent lists the
URL so it can be reopened, which runs the checks again.

## Editing

Select a slide and open the inspector (Edit, ⌥⌘I) to change its source, its speaker notes
and the body text size for the slide or the whole deck. ⌘S saves; changing slides, importing
or quitting saves first. The inspector also asks a Claude, Codex or Kiro CLI for a revision of
the body or the notes and shows it for review before applying it. Set each CLI's absolute path
and model under remarp ▸ AI 설정. 애니메이션… picks a technique (reveal order, canvas steps, a
line-art scene, a sketch diagram, a SMIL flow, or the CLI's choice) and sends the CLI that
technique's authoring rules from the plugin references; it shows the new body and any revised
notes, with their `↓` marks, for review one after the other. Claude Code로 넘기기 in the same
dialog copies a request for `/slide-fix` that names the original file, because edits made in
the app stay in its working copy. Decks opened for presenting only cannot be edited.

### Editing a built HTML deck

For a built Remarp HTML the inspector shows 슬라이드 텍스트: one field per text node of the
slide, labelled with its element (`h2`, `span.t`), in document order. Text in comments,
scripts, styles, templates and notes is not listed. ⌥↩ inserts a line break. ⌘S saves into the
working copy, which the stage then shows; the HTML file is not changed yet. A node with a
character reference the app cannot write back unchanged (such as `&copy` without `;`) is shown
read-only. Text size and AI rewrites are not available for these decks, and speaker notes,
which live in the page's script, are edited in the notes pane and kept on this Mac.

원본 HTML에 쓰기… in the inspector writes the saved text back to the file. Only the changed text
nodes differ from the file as imported; `<`, `>` and `&` you type are written as references, and
other references in an edited node (such as `&nbsp;`) are written as the characters they stand for.
Line breaks typed into a text follow that text's own line ending (or its line's), so a page that
mixes CRLF and LF keeps both. CDATA sections inside inline SVG or MathML are left as they are;
in HTML content `<![CDATA[` is, as in a browser, a comment that ends at the first `>`. When a
CDATA is anywhere else inside SVG or MathML than directly in `<svg>`, `<math>` or a plain SVG
container (`g`, `defs`, `text`, `tspan`, `textPath`), for example under `<foreignObject>`,
`<desc>` or `<mtext>`, after an HTML tag such as `<p>`, or after an end tag that closed several
elements while HTML may have been open among them, a browser's reading of it depends on rules the
app does not model, so the page opens as built, with the reason.
If the Markdown named in `remarp-source` sits beside the HTML, the app says so: it does not follow
these edits, and building from it again overwrites them. Before
the write the app copies the current file into the working copy's `backups/` folder (one copy per
write; the newest 10 are kept, and all go with the working copy), and it
replaces the file atomically (a temporary file in the same folder, then a rename). The new file
gets the original's permissions, group, user flags (such as hidden), ACL and extended attributes,
including the download quarantine and Finder tags, and they are compared before the rename; the
file is read again just before it, and a change made elsewhere in the meantime is treated as a
conflict. If the check after the rename cannot confirm the metadata, the write is reported as done
with that warning. Attributes the system keeps for itself (`com.apple.provenance`, the sandbox
access list `com.apple.macl`, and any it stamped on the new file) are neither written nor compared,
and are not reported. Another attribute whose value the system rewrote after it was copied (a
security agent's file id, for example) is named in the result. The app never changes a file's
owner, unlocks it or asks for administrator rights: when the original belongs to another user,
is locked (`uchg`, append-only) or has a flag only the system sets, when the owner's metadata
cannot be kept (for example a group the user is not a member of, so the new file cannot be given
it), or the ACL forbids replacing the file, the original is not replaced and the app
offers 다른 이름으로 저장… instead. When the file
changed elsewhere since the import or the last write, the app asks before replacing it; cancel
leaves both the file and the working copy as they are, and 원본에서 새로고침 picks up the other
change instead. 편집 가능한 초안으로 변환 is refused for Remarp decks, because rebuilding them from
plain text would drop their layout and scripts.

A presenting-only working copy of a built Remarp HTML made before this feature becomes a page
deck in place when it is opened, if its original is still the page it was made from and can be
read safely and every file it links is still there; note edits kept on this Mac still apply.
Otherwise it stays presenting-only with the
reason, its draft conversion is refused, and the refusal offers 원본에서 새로고침 to read the
original again.

Speaker notes can also be edited in place: **노트 편집** in the notes pane under the stage and in
the presenter window (⌘↩ saves, Esc cancels; keys typed there do not move the slides). A deck
with a Markdown source saves the note into the source. A built HTML deck or a URL keeps the
edit on this Mac, as the browser presenter keeps it in localStorage: the authored note is not
changed, the pane marks the note as edited and **원래 노트로** brings the original back. An edit
applies only while the deck still carries the note it replaced, so a rebuilt deck never shows
notes meant for other slides. Edits made in a browser stay in that browser.

## Presenting

Present (▶, ⌥⌘P) starts from the slide on the stage; 재생 ▸ 처음부터 발표 (⇧⌥⌘P) starts from the
first slide. With an extended display the audience sees the
slides and the Mac shows the presenter window: elapsed time with pause, the current and next
slide with a divider between them, and the notes under a second divider. Both divider
positions are remembered.
With one display (a rehearsal) the presenter window is shown in front, as in PowerPoint, with
the audience screen behind it; P or 화면 맞바꾸기 switches to the audience screen and back.

- Notes use the deck's own presenter renderer. ↓ marks appear as badges, and as you press ↓
  the notes highlight what to say at the current step and scroll it to the middle. At a
  slide's last step the rest of the script stays highlighted.
- A step cue under the arrow buttons says whether ↓ still has a step on the slide.
- A− and A+ (or ⌘− and ⌘+) change the note size; the main window keeps the same size.
- The audience screen starts without deck chrome (the sidebar tab, the keyboard hint); F or
  ⌘F toggles it.
- The pen bar turns on the deck's own pen: laser, pen, highlighter, eraser and magnifier, with
  its colours. Draw on the current-slide preview and the ink appears on the audience slide.
  O, I, U and Y pick the pen, highlighter, eraser and magnifier, and C clears the slide.
- A deck without the Remarp deck pen (an HTML page made by another tool, or a Remarp deck whose
  `deck-pen.js` did not load) gets the app's own pen: laser, pen, highlighter and eraser, with the
  same keys and colours; the magnifier says it is not available. Nothing is added to the page. If
  the page is still loading when you turn the pen on, the cue says so and the pen stays off; press
  it again once the page has loaded. A native view over the audience deck draws the ink, and the
  presenter preview draws it over its snapshot. Each stroke belongs to one slide and is kept in
  0..1 of that slide's box, which the adapter reports (`__remarpFrames()`): the current slide
  element of a deck, or each block on screen of a scrolling page. The ink follows the box when the
  window is resized, the deck scales itself, the screens are swapped, the deck moves into the
  rehearsal preview, the page scrolls or the slide changes. On the audience screen you can draw on
  the deck directly while the pen is on; with the pen off the view takes no mouse, so clicks reach
  the page again. Ink is not saved with the deck.
- Keys: → Space PgDn next, ← PgUp previous, ↑ ↓ steps, P presenter view on or off, Esc turns
  the pen off or ends the session. In the main window the notes follow the slide however it
  moves, including clicks inside the deck. 발표 방식 ▸ 전체 화면만 presents without the presenter
  window.

## How it is built

- `app/Sources/` — the Swift (AppKit) app: `App` (entry point, menus), `Core` (the bridge to
  the Rust core, models, the deck store, settings), `Web` (deck and notes views), `Main` (the
  main window), `Presenter` (presenter mode, pen pad, session clock).
- `core/` — a Rust library linked into the app. It keeps the working copies, applies the
  resource rules, imports built HTML, runs the AI CLIs and serves deck files on a loopback port
  with a random path, so ES modules have a real origin. Swift calls it with one JSON request
  per call through `core/include/remarp_core.h`.
- `app/compile.py` — the only Python. It wraps the plugin's Remarp compiler and runs for a
  moment on each import and save; no Python process stays running.
- `app/presenter.js` — injected into presentation views: stage mode, rich notes, the step cue
  and the pen bridge. Deck HTML never gets a way to call native code.

## Build on a Mac

Use macOS 13 or later, Xcode Command Line Tools with Swift 5.8 or later, a Rust toolchain
(`cargo`), and Python 3.9 or later. The first build fetches a checksum-pinned PyYAML source
archive and caches it under `build/`. From the repository root:

```bash
./tools/remarp-mac/scripts/build.sh --run
```

The script builds the Rust core and the app for the current Mac's architecture, runs the clock
and window-layout checks, applies an ad hoc signature and prints the bundle size. The app lives
at `tools/remarp-mac/build/remarp.app`. Outside distribution with Developer ID signing and
notarization requires separate Apple credentials.

## Checks

```bash
cd tools/remarp-mac
python3 -B -m unittest discover -s tests          # compile.py
cargo test --manifest-path core/Cargo.toml         # the Rust core
scripts/check.sh                                    # WebKit and core checks, screenshots
```

`scripts/check.sh` prints PASS, FAIL or SKIP for each check: the core bridge and store,
presenter mode in WebKit (stage mode, notes, step cue, pen), thumbnails, and screenshots of the
main window in light and dark appearance under `build/screenshots/`. The screenshot check shows
the window on screen for a few seconds. Set `REMARP_EXTRA_DECK` to a real deck to run the
presenter check on it too. ForeignDeckCheck covers HTML decks not made with Remarp with the pages
in `tests/fixtures/foreign/`. Set `REMARP_FOREIGN_DECKS` to a colon-separated list of real deck
files or `https` addresses to open them too and print their slide and note counts.
GeneralHTMLCheck opens the pages in `tests/fixtures/general/` (a scrolling page, one whose last
block is shorter than the screen, sections that fit on one screen, scroll-snap sections, a deck
driven by its own script, relative CSS, JS and images, canvas and CSS animation, and script-built
text), edits one text in each through the inspector and writes it back. It compares the slide in
WebKit before and after outside the edited element (and a clock the page ticks itself), checks
that only the node's bytes changed, that the page's other files and the backup match the original,
and that the page's own scripts and animations still run. PenCheck runs from a test bundle
(`dev.remarp.check.pen`) and sends mouse events to its own windows only: ink alignment after a
resize, a screen swap and slide moves, on a scrolling page, the eraser and clear, and clicks
reaching the page with the pen off. Set `REMARP_EVIDENCE` to a folder to keep their snapshots and
measurements.

## Platform sign-in

The remarp menu has `플랫폼에 로그인…` and `로그아웃`. Signing in opens the platform's hosted sign-in page in a system browser sheet; the signed-in name then shows at the right of the status bar. The refresh token is kept in the macOS Keychain and the app signs back in on launch. Signed out, nothing else changes: decks open, edit and present as before, and deck pages never receive a token.

The platform address defaults to the production domain. Until the cutover, point the app at the temporary domain:

```bash
defaults write studio.reactive.presenter platformBaseURL https://<temporary-domain>
```

Only `https` addresses are accepted, plus `http://localhost` and `http://127.0.0.1` for local testing; anything else is ignored. Quit and reopen the app after changing it.

## Install

On an Apple Silicon Mac:

```bash
curl -fsSL https://raw.githubusercontent.com/Atom-oh/oh-my-cloud-skills/main/tools/remarp-mac/scripts/install.sh | bash
```

The script picks the newest published `remarp-v*` GitHub Release (drafts and pre-releases are
skipped), checks `remarp-macos-arm64.zip` against the release's `SHA256SUMS`, and replaces
`remarp.app` in `/Applications` (or `~/Applications` when `/Applications` is not writable).
The 0.2.0 ZIP is ad hoc signed and has no updater. Quit it and run the installer once after the
first notarized 0.3.0 release. For 0.3.0 onward the installer checks the bundle identifier,
code signature, Gatekeeper assessment and version before replacing the installed copy.
`REMARP_VERSION=0.2.0` installs a specific release and `REMARP_DEST`
another folder. Opening Markdown decks needs `python3` (Xcode Command Line Tools or Homebrew);
built HTML decks and URLs open without it.

## Package the app and VS Code extension

Install Node.js 22 and npm. From the same checkout:

```bash
./tools/remarp-mac/scripts/package-release.sh
```

The script builds the Mac app and the `aws-cloud-skills.remarp-vscode` extension, then writes
both assets and their `SHA256SUMS` under `tools/remarp-mac/build/release/`. The app ZIP names its CPU architecture and
keeps the bundle layout. The VSIX names the extension version from its manifest. Use
**Extensions: Install from VSIX…** in VS Code to install a downloaded extension.

## In-app updates

The signed Apple Silicon distribution checks the dedicated stable feed every 24 hours while
running, even when signed out. Use **remarp → 업데이트 확인…** for a manual check.
**업데이트 자동 설치** opts into background download and installation on quit. Uncheck it
to stop future automatic downloads. A previously staged update may still install at quit.
Save drafts and notes, finish publishing and end the presentation before checking or restarting.
Sparkle verifies the signed feed and the ZIP before extraction.
See [Sparkle configuration](https://sparkle-project.org/documentation/customization/) and
[feed signing](https://sparkle-project.org/documentation/#signing-feeds-optional). On a network or signature
error, continue with the installed app and retry later.

Developer builds without `REMARP_PUBLIC_KEY` omit Sparkle. On an Apple Silicon Mac, from
`tools/remarp-mac`, run `python3 -B scripts/update-check.py` to exercise the actual Sparkle
installer with a disposable key and loopback server. Both builds use the current updater code,
simulating 0.2.0 (1) → 0.3.0 (2). The original 0.2.0 binary requires the manual bootstrap.
Use `python3 -B scripts/update-check.py --manual` for menu testing. Keep the terminal open.
Both versions run as **Remarp Update Test.app** with executable `RemarpUpdateTest`.
The test build opens a bundled copy of the two-slide steps fixture on first launch. Verify
automatic installation starts off. Edit a note in the inspector, check that the manual update
item is disabled, save with ⌘S and verify it is enabled. Present with ⌥⌘P, check it is disabled,
then press Escape and check again. Install and verify About after restart. Quit before pressing
Return. Each invocation gets a new `studio.reactive.presenter.test.<uuid>` domain for defaults
and caches. Both versions share it across restarts. Test builds use a temporary library and
skip account initialization. An interrupted run may leave its own domain behind.
The unattended run also opens the fixture in a fresh session, verifies the manual menu states
and checks that the prior session's defaults and cache survive. CI runs
`python3 -B scripts/update-control.py` on an isolated runner to verify a synthetic same-name app
keeps its PID through the update and cleanup.

## Stable release procedure

1. On a trusted release Mac, install a Developer ID Application certificate with its private key
   in Keychain. Before tagging, commit its public 10-character Team ID as `team_id` in
   `scripts/install.sh`. The installer and finalizer reject a missing or mismatched team pin.
   Run `xcrun notarytool store-credentials remarp` interactively. From
   `tools/remarp-mac`, run `bash scripts/sparkle.sh` and, once, run
   `build/Sparkle-2.11.0/bin/generate_keys --account remarp`. Securely back up this dedicated
   Sparkle key. Set the GitHub Actions **variable** `REMARP_PUBLIC_KEY` to the public output of
   `build/Sparkle-2.11.0/bin/generate_keys --account remarp -p`. Keep private keys in Keychain.
   The pinned Sparkle archive is checked by SHA-256.
2. Increase both the three-part marketing version and integer build number in `app/Info.plist`.
   The Rust library has its own crate version. Keep the loopback fixture at 0.2.0 → 0.3.0
   to cover the original migration scenario across future releases.
   Require passing tests, review and content-review-agent ≥85 before deployment. Tag the tested
   commit with the matching stable `remarp-vX.Y.Z`. The workflow builds an ad hoc candidate,
   VSIX and SHA256SUMS and attaches them to a draft. Manual workflow runs only build artifacts.
3. On the release Mac, check out that tag and download its trusted `remarp-release` workflow
   artifact into an empty `build/release/`. Set `REMARP_IDENTITY` to the certificate display name
   starting with `Developer ID Application: `. Run `bash scripts/finalize-release.sh remarp-vX.Y.Z`.
   This verifies checksums, signs Sparkle helpers, framework and app inside out with hardened runtime, submits for notarization, staples and
   verifies the result, then repacks and recomputes checksums. Replace the draft ZIP and
   SHA256SUMS together, retain the VSIX, verify the staged assets and edit the draft notes.
4. After approval, publish the stable release. Run `python3 -B scripts/appcast.py remarp-vX.Y.Z`
   with authenticated GitHub CLI. It checks the published tag, stable status, ZIP digest, product
   and public key before signing and verifying the ZIP metadata and feed. Generate the first
   appcast before creating the `remarp-stable` release. Upload the resulting
   `build/release/appcast.xml` unchanged to the dedicated public GitHub release tagged
   `remarp-stable` (create once, mark as non-latest). Replace only that asset on later releases.
   The app reads `https://github.com/Atom-oh/oh-my-cloud-skills/releases/download/remarp-stable/appcast.xml`.
   Verify the served bytes and a real upgrade on a second Mac. Retain the previous signed feed
   for recovery. A corrective app release must increase both versions.

## Publish a draft

Open a file, choose 보기 ▸ 편집 패널 보기, edit the slide and save with ⌘S. The stage
previews the saved build. Reopen it from 파일 ▸ 최근 작업본. All of these work offline
for local decks. The original document and existing live version stay separate.

Before publishing, save the draft and check the preview. The local public directory
needs an index.html and allows up to 2,000 regular files (100 MiB each, 1 GiB total).
The app skips regular .DS_Store files. Move other hidden items and symbolic links
outside that directory. In Finder, press Command-Shift-period to reveal hidden items.
The deck path (slug, 새 덱 경로) uses 2–63 lowercase letters, digits and hyphens,
starting with a letter or digit. The platform reserves customer names and system
paths such as login, api, assets and admin.

Choose remarp ▸ 플랫폼에 로그인, then 파일 ▸ 초안 게시. In the publish sheet, start at
모든 폴더 and open 전체 공개 (누구나 열람) or search for a customer folder. Type a
globally unique slug under 새 게시 or select an editable deck to update. 현재 버전
shows its current server version. Use 기존 덱 선택 해제 to return to 새 게시.
Changing folders clears the typed slug and the selected deck.
Arrow keys skip read-only and suspended rows. If an accessibility action forces
an unavailable row into the selection, the app clears the target for safety.
Choose 게시 내용 확인, check the audience, action, file count and URL, then choose
확인한 주소로 전체 공개 게시 or 확인한 주소로 고객 전용 게시. The app validates or
creates the destination, remembers it and uploads the files. For HTML that may
expose speaker notes, the title and button also warn about 노트 노출 가능.
Check that viewers may read the notes.
Use 취소 or Escape to cancel before upload. The confirmation ignores Return
and the initial Space press. Choose the publish button explicitly to proceed.
Customer viewers enter their password in the web browser.

Admins (the platform's admins group) can open 고객 설정 및 추가 even when the
customer list is empty. The app opens the HTTPS dashboardUrl origin from
/config.json at /#customers. Older configurations
use the platform's /login/ redirect. Sign in there and open 고객 관리. When you switch
back from the settings link, the app refreshes folders and retains valid selections. Use
새로고침 if the web browser opened in the background or the lookup failed.

The publish sheet reads canPublish and decks from GET /api/v1/workspace. Each row supplies
slug, title, headRev, optional customer, editable and optional takenDown. Only editable,
active decks can be updated by publishers. GET /api/v1/customers supplies folder names.
If that lookup fails, the sheet retains the selection and blocks customer
publishing until a successful refresh.
Public publishing still requires an explicitly chosen public destination.

The app publishes the working copy’s public directory. Presentation-only HTML and
directly edited Remarp HTML can include scripts and notes in the original file.
Review the embedded notes before making either available to viewers.
A new destination starts at revision zero. The platform fixes each slug’s customer
at creation. If the version changed before upload, reopen 파일 ▸ 초안 게시 and
check the latest version. A conflict during commit offers 목록 갱신 및 다시 선택
to reload the folders and choose a destination again.
Choose a new slug to change the audience.
After a lost response, select the same deck. 이전 요청 재확인 identifies a pending
commit. Choose the matching 전체 공개 재시도 or 고객 전용 재시도 action to check the earlier request
using the saved manifest and request ID. Subsequent edits get a new version.
Signing out retains local work.
If you sign out or edit during a commit, the earlier version may already be live.
Sign back in to the same account and check the current version before retrying.
