# Changelog

<a id="english"></a>
<a id="korean"></a>

Release notes describe the behavior and settings at the recorded version. For the
current contracts, use [README.md](README.md) and the linked source/configuration.
The former language anchors both lead to this single English history.

All notable changes to this project will be documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [Remarp for Mac 0.3.25] - 2026-12-30

### Changed

- Remarp for Mac is shown as **Slidory**, with a new presentation-screen-and-pointer icon (Finder,
  Dock, menu bar, windows and the local phone remote page). The bundle identifier, `remarp.app` file
  name, update feeds, stored data, server API and CLI names are unchanged.

## [Remarp for Mac 0.3.24] - 2026-12-30

### Added

- remarp-mac: each publication on the home 발표자료 tab has its own 발표 button, with 즐겨찾기 and 최근 발표
  at the top of the 전체 tab.
- remarp-mac: 내 게시본 관리 has a 비공개 filter for your own private publications.

## [3.0.12] - 2026-12-29

### Added

- aws-content-plugin: `theme.name` applies a theme by name, searched in `REMARP_THEME_PATH`, the
  themes bundled with the skill, then `~/remarp-themes`
  (`skills/reactive-presentation/references/named-themes.md`).
- aws-content-plugin: bundled `aws-2026` theme (AWS 2026 presentation design with Pretendard fonts),
  also included in the Remarp for Mac tools.

### Changed

- aws-content-plugin: `STATIC_HTML` now reports only `:::html` blocks that show a flow or steps.
  Fragment guidance and the example deck keep unordered cards static.
- aws-content-plugin: cover and ending slides compiled from Remarp are styled by classes in `theme.css`
  instead of inline styles, so deck themes can override them without `!important`.

### Fixed

- aws-content-plugin: a project build's `toc.html` follows the deck theme. With a light theme its title
  was drawn on a black page.

## [Remarp for Mac 0.3.23] - 2026-12-29

### Fixed

- remarp-mac: a published deck that contains dot files or dot folders, such as the `.gitignore` the publish
  CLI uploads, can now be opened, played and previewed. The app leaves those files out of the download.

## [Remarp for Mac 0.3.22] - 2026-12-24

### Added

- remarp-mac: 비공개로 게시 in 게시 대상 uploads a new deck that only its owner, its editors and admins can
  open. Its address, the lists, search and the PDF do not show it. The owner checks it with 가져와서
  열기 under 내 게시본 관리 and makes it public or customer-visible with 공개…, for the audience chosen at
  the upload. New versions stay private until then. A deck that is already public keeps its live
  version and cannot take a private one; a new deck path holds the private copy. The choice appears
  only with a platform that supports it.
- remarp-mac: 슬라이드 숨기기. The 재생 menu, a right click in the sidebar or H on the stage hides a
  slide or shows it again. Its thumbnail fades, the mark is saved in the deck, and the slide is
  skipped on the audience screen, in the presenter window, by the phone remote, in a published copy
  and in the platform's PDF. A slide hidden in an imported PPTX shows as hidden and can be shown
  again. Hidden is not private: the slide's content stays in the published HTML source, and the
  pre-publish check says so. HTML not made with Remarp, or built before Remarp could skip hidden
  slides, is refused with the reason.

### Fixed

- remarp-mac: a presentation of a published or multi-block deck no longer opens on a hidden first
  slide or stops on one at a block's edge, the phone's 처음으로 goes to the first shown slide, and
  the home's cover of a published deck is its first shown slide.
- remarp-mac: a Markdown draft made from a PPTX keeps its hidden slides hidden.
- remarp-mac: when a deck is loaded again before its previous page finished, that page's late report
  no longer counts as the new page being ready, which could move the editor to another slide.

## [Remarp for Mac 0.3.21] - 2026-12-23

### Added

- remarp-mac: importing a PPTX draws its EMF and WMF pictures, including tables pasted from Excel and
  the icons of embedded files, without LibreOffice. A reader in the app replays the file's drawing
  records as SVG and PNG within fixed limits. Letters stay sharp but cannot be edited. A picture that
  is damaged, too large or uses a record the reader does not draw keeps its place as a dashed box, and
  the import notice names it. Existing working copies do not change.

### Fixed

- remarp-mac: 실시간 번역 turned off at the moment it opens the microphone no longer leaves the
  microphone on until Remarp quits.
- remarp-mac: signing out, or changing the account, during a presentation turns 실시간 번역 off at
  once. Before, it listened until the next finished sentence or ten minutes without speech.
- remarp-mac: the connection to Whisper accepts only the platform's own port besides its host, and
  no speech connection follows a redirect.

## [Remarp for Mac 0.3.20] - 2026-12-22

### Added

- remarp-mac: 실시간 번역, translated captions at the bottom of the slide while people speak. It is
  off until its box is checked before a presentation or ⌥⌘T turns it on during one, and it is
  cleared after each. Remarp listens to the microphone and the Mac's sound (macOS 14.2 or later),
  sends the sound to Amazon Transcribe through a session of the platform (port 8443), and has each
  finished sentence translated there: Korean and English both ways, or a chosen pair of Korean,
  English, Japanese and Chinese. It needs a platform sign-in. When the platform offers Whisper,
  Korean captions move to it and back by themselves; without it they stay on Transcribe.

### Changed

- remarp-mac: importing a PPTX draws preset and freeform shapes, bent connectors with arrowheads,
  gradients, outer shadows, bar/line/area/pie/doughnut charts, SVG pictures and table styles, and
  follows numbering, caps, letter spacing, superscripts, link colours and symbol fonts. The space before
  the first paragraph of a box is ignored, as in PowerPoint. The text of a flipped shape is no longer
  mirrored. SVG pictures are rebuilt from an allowlist, so scripts and outside references never reach
  the working copy. EMF/WMF pictures, other charts, SmartArt and linked images keep their place as a
  dashed box, and the import notice names the kind and the slides. Existing working copies do not change.

## [Remarp for Mac 0.3.19] - 2026-12-22

### Added

- remarp-mac: copy a deck opened by URL with its design. 파일 ▸ 편집 가능한 사본 만들기… (formerly
  편집 가능한 초안으로 변환…) shows the source address and an ownership notice. It then offers
  원본 디자인 그대로 편집 (권장) or 글자만 Markdown 초안으로. The first downloads the page and its
  same-origin files, following CSS `url()` and `@import`, into a private staging folder within
  per-file, total and count caps. It then imports the page like a local HTML file. Files on other
  sites are not fetched and are counted in the notice. The copy records `origin_url`, `fetched_at`,
  `ETag`, `Last-Modified` and the page's SHA-256, and it cannot be written back or reloaded.
  The page's scripts run on this Mac, so each copy is served from its own loopback origin, apart
  from the other working copies.
  Publishing such a copy shows its source and preselects no public destination. The Markdown way
  now says that the theme, layout and animation are lost.
- remarp-mac: a third 발표 방식, 창 두 개로 발표. On one display the slide opens in a normal,
  resizable 16:9 window named 슬라이드 with the presenter window beside it, and either window drives
  the deck. P hides or shows the notes, and closing either window ends the presentation. A mirrored
  display shows the slide alone, and two displays are used as before.
- remarp-mac: slide jumps from the presenter window move the audience screen and the phone. Type a
  slide number and press Enter (Esc drops it), or pick a slide in the next-slide preview through its
  slide list, search results, Home, End or the page's own keys.

### Changed

- remarp-mac: Home shows stored covers first, renders two missing covers at once and stores the
  covers of the remaining rows in the background, one at a time and at most 60 per load. The
  signed-in account's published deck list and topic folders are stored per account, so
  내 게시본 관리 appears at once. A cover page has 12 seconds to load instead of 5.

### Fixed

- remarp-mac: a server deck presented from Home shows the speaker notes of its published pages in
  the presenter window and on a paired phone.

## [3.0.11] - 2026-12-22

### Removed

- CI review: the retired panel scripts (`run-panel.sh`, `synthesize.sh`, `panel_config.py`,
  `pr-review.defaults.json`, `publish_chair.py`, `specialist_roles.py`), their tests and the panel
  runbook. `lib.sh` keeps only `scrub_secrets`; pr-autofix's `review_gate.py` stays for its consumer
  workflow template.

- aws-content-plugin: the `workshop-creator` skill and `workshop-agent` are no longer part of the public
  marketplace. Both moved to a separately maintained internal plugin. Their host registrations, generated
  Claude/Codex package copies, team-workflow trigger and public guide pages (English and Korean) are gone.
  `content-review-agent` still reviews Workshop Studio content that was written elsewhere.

### Added

- aws-content-plugin: the `remarp-publish` skill ("이 Remarp 덱 고쳐서 게시해"). It wraps the `remarp` CLI
  from Atom-oh/reactive_presentation `platform/cli`: sign-in check (the user runs `remarp login` in their own
  terminal), deck lookup by slug or title through `/api/v1/workspace`, pull into a session folder with a baseline
  copy, in-place edits that keep the original design, local preview, a changed-file and stray-file report, the
  Remarp Mac app's `publish_check.py` score when installed (skipped otherwise), and publish only after the user
  confirms. It never adds `--overwrite`, `--allow-common-changes` or `--refresh-viewer` unasked and keeps a
  deck's customer. A missing CLI is installed on request as a sparse clone in `~/.local/share/remarp-cli/` linked
  from `~/.local/bin/remarp`. `tests/structure/remarp_publish_test.py` runs the real CLI against a loopback
  shim around the CLI's own `fake_platform.py`.

- remarp-mac: public topic folders in the publish sheet. 모든 폴더 lists 미분류 and each topic folder
  under 전체 공개, separately from 고객 전용; publishers search, create (server-issued id) and choose a
  folder, and move an editable public deck with 다른 폴더로 이동 (PUT /decks/{slug}/folder). A folder
  never changes a deck's address or audience; version commits carry no folder fields, so a republish
  keeps the classification. Publishing stops when the chosen folder vanished, the deck moved, or the
  server stopped offering folders; a 404 folder list hides the feature and other failures leave
  classifications unknown. A `folder/deck` path typed under 전체 공개 ▸ 미분류 reuses a matching
  folder or creates one only after the final confirmation, with `_` in the deck part changed to `-`.
  AuthCheck covers this against a synthetic API.
- remarp-mac: pick text on the slide while the inspector is open. A click selects that text's editor
  (scrolled into view, focused and marked), and the stage outlines it; on a Markdown deck the text
  is selected in the source. Repeated phrases and nested formatting map to their own row by aligning
  WebKit's text nodes with the core's rows. HTML decks get one multi-line editor per text node
  (wrapping, growing to a readable height and scrolling; Return, IME, paste, undo and ⌘S), and
  typing shows on the slide at once, in that node only, before anything is saved. Picking runs in a
  separate WebKit content world, and the outline is drawn natively, so neither reaches the page.
  While the inspector is open the stage takes every click; the deck's own controls respond again
  when it is closed. A line break typed into an HTML text shows as a line break on the stage and
  after saving: when the element collapses breaks and the edit adds one, only the edited text is
  wrapped in
  `<span data-remarp-breaks style="all:unset;white-space:pre-line;text-wrap-mode:inherit">`, which
  the deck's own `span` rules (except `!important` ones) do not restyle. Source soft wraps stay
  soft unless a break is added to that text. A Markdown deck previews a change within one run of
  text before saving; structural changes show after saving. A stage update is refused, never
  redirected, unless the edited node is known to be on the slide being edited. The window does not
  follow the stage's own slide until the stage has shown the slide the user chose; after 2 s it
  follows only a later move made on the page. A save's reload or a page that does not move no longer
  moves the editor back to the first slide. A slide over 20,000 text nodes cannot be picked.
  `check.sh` stops at the first harness that crashes, and the update-test job uploads the check
  evidence.

- remarp-mac: HTML pages made by other tools (by hand or by Claude, with no `remarp.md` and no
  Remarp markup) open as they are and can be edited in place. The core lists the page's static
  text nodes and aligns them with what WebKit shows; text the page's scripts make or change, SVG,
  templates, notes and attributes are listed read-only with the reason. Saving, writing back,
  backups and conflict checks follow the built-HTML path. Scrolling single-page documents
  (including scroll-snap columns) are presented block by block without hiding anything, and a
  deck whose current slide is still fading in is found. Decks without the Remarp deck pen get the
  app's own pen: a native overlay that keeps each stroke in its slide's coordinates through
  resizes, screen swaps, slide moves and scrolling, with eraser and clear, and that lets clicks
  through to the page when the pen is off.
- remarp-mac: an internet relay for the phone remote (재생 ▸ 휴대폰 리모컨 (인터넷 중계)…), off
  unless chosen and signed in. The Mac makes one outgoing WSS connection and opens no port. Each
  QR code pairs one phone within 120 seconds, and notes, commands and previews are sealed end
  to end with AES-256-GCM under a key that only the QR code carries.
- remarp-mac: a phone remote for the current presentation (재생 ▸ 휴대폰 리모컨…), off by default.
  A phone on the same Wi‑Fi opens the QR code's address in its browser. It gets large previous
  and next buttons, swipes, 처음부터 and a black screen, and a presenter card: position, notes
  with ↓ steps, the next slide's title and thumbnail, and elapsed time. Commands take the presenter
  window's path. The server answers only local-network peers, needs a per-presentation 128-bit
  token, lists devices with a disconnect button and closes with the presentation or its panel.
  Presenting now keeps the display awake (a `PreventUserIdleDisplaySleep` assertion released at
  the end), and B blacks out the audience slide.
- remarp-mac: a built Remarp HTML opens with the page itself as the original, whether or not its
  `remarp-source` Markdown is present. The inspector lists each slide's text nodes; only the
  changed nodes are replaced, so markup, nested tags, layout, CSS, scripts, assets, notes and
  animations keep every byte. 원본 HTML에 쓰기 writes the saved text back after confirmation: the
  current file is backed up into the working copy, the page replaces it atomically, and a file
  changed elsewhere is replaced only when the user chooses to. A page the app cannot read with
  certainty opens as before, with the reason. 편집 가능한 초안으로 변환 is refused for Remarp
  decks, because rebuilding them from plain text dropped their layout and scripts. Writing back keeps the file's
  permissions, group, user flags, ACL and extended attributes (quarantine, Finder tags); when
  they cannot be kept (such as a group the user is not in), or the file belongs to another user
  or is locked, the original is left
  (never unlocked) and the app offers to save under another name. Mixed CRLF/LF pages and CDATA
  sections keep every byte outside the edited text. Presenting-only copies made
  before this change become page decks when opened, if their original is unchanged and the files
  it links are present; otherwise they still open as built, with the reason.

- remarp-mac: present single-page HTML decks not made with Remarp, from a file or an `https`
  address, for presenting only. An injected adapter (`app/compat.js`) finds the slide group,
  moves with the deck's own keys and `#n` address, and reads titles and notes (`aside.notes`,
  `template.notes-src`, `data-notes`). The deck's click steps and language toggle keep working.
  A deck is opened only after an offscreen check finds its slides and sees one press move it.
  A local copy is staged first and committed only then, and the original file is only read.
  The pen is not available for these decks. The security policy now also goes into a `<head>`
  tag with attributes, or into a page without one.

- Add the `iac-diff-dash` plugin, the marketplace's third Claude Code mod. `/iac-diff <file>`
  opens a pane with a Terraform plan or CloudFormation/CDK change set ranked by destroy
  risk (stateful deletes and replaces, IAM deletes and CloudFormation replacements first),
  keeps a status line and shows a toast when deletes or replaces are present. It loads a
  plan after a successful `terraform plan -out=X` or
  `aws cloudformation describe-change-set … > X`; for those observer loads `terraform show`
  runs in the session directory only, and the plan-directory first attempt applies only to
  a manual `/iac-diff <relative/dir/file>`. The observer reads the command text, not what
  the shell ran; it ignores comments, heredocs, `||`, `$(…)`, backticks, `${…}`, `$'…'`,
  process substitution, escaped operators, array assignments and line continuations, and
  for a plain `cd`/`-chdir` only shows which `/iac-diff <dir>/<file>` to run. It is a
  convenience, not a record of what ran. The pane names the file, its load time and the
  plan kind, and shows warnings (an errored or incomplete plan, a partial change set,
  unrecognized actions); a change set that is not ready reads as not ready, not as "no
  changes", and a nested-stack change is at least medium risk. It is read-only: the only
  process it runs is `terraform show -json` (which executes the provider plugins under
  `.terraform` in its working directory, so use it only on plans from trusted directories),
  it never reads before/after values, and its review button hands Claude a prompt with
  counts and the plan location only, routing it to the skill's values-free filter. The
  read-only `iac-diff-status` skill gives the same report as text for Codex, the VS Code chat
  panel and `claude -p`.
- reactive-presentation: step guidance for presenters. `deck.getStepInfo()` reports how many presses a
  slide has left in Down's real order, a registered slide action may return `state()` as
  `{cur, total}`, and the new `rp:slideshown` and `rp:stepchange` events join `rp:slidechange`
  (`deck.notifyStepChange()` for scene-internal changes). The presenter window shows a step cue under
  the arrow buttons and draws each `↓` of the script as a badge. The authoring rules (one `↓` per press,
  no operating instructions, line-art step defaults) live in `references/step-guidance.md`. New checker
  rules (WARN): `check_deck.py` `NOTE_OPERATING_INSTRUCTION` (the script tells the presenter what to
  press) and `NOTE_MARK_IN_META` (a `↓` in a `[요약]`/`[출처]`/`[약어]` layer or inside `{...}`), which decode
  the note strings and so also work on decks compiled by `remarp_to_slides.py`; `measure_deck.py`
  `STEP_MARKS` (the `↓` count in a slide's notes versus the Down presses it really takes).
- Add explicit headless AI generation to Remarp extension 0.3.0 Design Studio,
  defaulting to Claude with selectable Codex and provider-specific executable,
  model and effort settings, plus a shared timeout. Bound private request context, support
  cancellation/stale-result rejection, and compile a candidate plus read-only diff
  before explicit Apply. Retain the clipboard workflow; no automatic source saving
  or AI calls on opening Studio.

### Changed

- remarp-mac: on a Mac with one display, a presentation now starts with the slide full screen in its own
  window instead of the rehearsal layout. A short hint names Esc (end) and P (presenter view). A mirrored
  display starts the same way without the hint; P leaves the slide in place there, so the notes never
  reach the audience. Projectors that mirror only each other now receive the slide as one second display.

- CI review: the built Remarp framework (`reactive-presentation/framework/4.0/`) is a generated copy.
  The review lists it without reading it, and the Codex package validation job runs
  `build_framework.py --check`, which fails when the committed bundle differs from a fresh build of
  `framework/src/`. Only the version that check builds is skipped; another `framework/<version>/`
  directory is reviewed.

- CI review: `AI Code Review` now runs the official `anthropics/claude-code-action` instead of the
  Codex panel with a Claude chair. Claude reads one complete patch per changed file, with no
  3,000-line cap, using read-only tools in a job with a read-only token. `render_review.py` computes
  the verdict: incomplete coverage or another HEAD is ERROR, any Critical/Major is BLOCKED. The
  comment format that pr-autofix and pr-dash parse is unchanged. ADR-031 records the decision
  and marks ADR-026 and the panel-era rules of ADR-009 to ADR-021 as superseded.

- Remove Kiro from Remarp extension AI generation (extension 0.3.1): the providers are
  Claude (default) and Codex, the `remarp.ai.kiro.*` settings are gone, and a stale
  `remarp.ai.provider: "kiro"` falls back to Claude. Codex can use a configured model
  provider such as Amazon Bedrock through the new machine-scoped
  `remarp.ai.codex.modelProvider` and `remarp.ai.codex.awsRegion` settings, which pass
  explicit `-c` overrides while `--ignore-user-config` stays in force.

### Fixed

- CI review: a Read call counts toward coverage only when a successful tool result answers it,
  complete output from a run that did not finish successfully is ERROR, and the comment budget
  now shortens Critical/Major text and the summary, ending with a counts-only layout.

- Fix remarp-mac findings from the post-merge review of #334 and #335 (local review and the CI
  review of #336 to #339). Import now stages the archify spec files and icon maps a deck names,
  and the bundle drops the Google Fonts links of rendered Archify pages, so decks with `:::archify`
  blocks (inline or file-backed) import. Only `<style>` bodies and `style`
  attributes are scanned for CSS `url()` references, so inline code that shows one no longer
  fails the build. The core ignores SIGPIPE in the host app, so an agent or compiler child that
  exits before reading its stdin can no longer terminate the app. It also kills and reaps the
  child when `try_wait` fails. A reload of a built HTML deck whose source no longer builds now
  fails and keeps the current generation, instead of committing a presentation-only copy. URL
  decks no longer double-encode percent-escaped references, and `<link>` `rel` values match by
  token (`shortcut icon`). In the app, a reload waits for a running save before it checks for
  edits. A note saved during a reload is applied to the reloaded deck. A note being typed is kept
  when its slide is shown again after a save, and it is saved before quitting, before
  another deck opens and when a presentation ends. A late notes render no longer replaces the notes of another slide.
  `scripts/check.sh` reports a check that did not run (exit 3) as SKIP rather than PASS, and the
  installer tests skip on hardware other than Apple Silicon macOS.
- Fix the remaining remarp-mac Minor findings of the CI review of #336 to #339. Import stages
  the theme folder a deck's front matter names (`theme.source`, `pptx_theme`), not only
  `common/pptx-theme`. A `.pptx` theme source is staged too, but the bundled app does not yet
  carry the compiler's PPTX theme extractor, so it still builds without that theme. A `remarp-source` name that resolves back to an HTML file is no longer
  followed, so it cannot recurse until the stack overflows. Python runs start in their own
  process group: the timeout covers reading their output and kills anything they started. Bare
  relative file paths assigned in scripts (`img.src = 'images/logo.png'`) are bundled, resolved
  against the page as a browser does, and the
  loopback deck server drops a client that stalls before its headers end. In the app, opening a
  file or recent copy locks the inspector and the notes pane until the deck is shown. A launch restore no longer replaces
  a deck the user opened meanwhile. A note being typed in the presenter is saved before quitting.
  A note edit of a built or URL deck also remembers its slide title, so it no longer moves to
  another slide that has the same note. URL decks stop downloading past 20 MB, keep their
  thumbnails per address, and an address ending in `/` is its own navigation folder. The
  rehearsal preview clears the local pen stroke, and the notes highlight never covers the
  `[요약]`/`[출처]`/`[약어]` layer, whether it comes first (as the schema puts it) or last. A
  presenter note for another slide whose save fails and is cancelled stays an unsaved edit,
  saved again before quitting or opening another deck. The bundled compiler includes `layout_aws.py` for Archify
  icon stems.
- Fix the last remarp-mac Minor findings of the #343 review. Each slide keeps its own pending
  presenter note, so two failed note saves for different slides no longer lose the first. A
  note saved from the inspector for a slide replaces that slide's older pending note instead of
  being overwritten by its retry. A reload that fails keeps the pending notes; only a reload
  that replaced the deck drops them. A script loaded by two pages bundles the bare paths it
  assigns resolved against each page, not only the first.
- remarp-mac: a save requested while another is running (Save, leaving the deck, quitting)
  now waits for that whole save, including its retry of pending presenter notes, and then
  saves anything still unsaved. Before, it returned as soon as the running inspector save
  ended, so quitting could go ahead before a pending note was written.
- Fix Remarp extension 0.2.1 Design Studio remaining blank in code-server: authenticate
  shell-bound host messages independently of `window.parent` and bundle renderer
  resources into an opaque sandbox document, including local CSS imports. Recognize
  ordinary Markdown frontmatter, offer source-file selection, and retain startup
  diagnostics instead of silently leaving the canvas at "Building snapshot". Closing
  the Studio tab now disposes the session cleanly.
- Fix Remarp extension 0.2.1 Approximate Text Preview clipping a fixed-size slide
  inside a flex-shrunk wrapper in split panes. Fit the complete slide without
  changing its aspect ratio, honor frontmatter ratio/size, and keep notes separate.
- reactive-presentation: a canvas animation step (↑/↓) pressed in the presenter window no longer
  waits for the deck window to receive an animation frame. A browser can stop painting the window
  behind the focused one, so the step changed state but nothing was drawn until the deck window
  regained focus. `AnimationLoop` now has `drawNow()`, the framework redraws running loops right
  after a slide action, and a 100 ms fallback timer draws while no frame arrives.
- reactive-presentation: letter shortcuts (N presenter, T theme, F fullscreen, G, S, H and
  Ctrl/Cmd+K search) now work while a Korean, Japanese or other non-Latin input method is on.
  Those input methods report the composed character (`ㅜ` for KeyN) or `Process` instead of
  the letter, so the shortcut table never matched. `getKeyAction(key, code)` falls back to the
  physical key (`e.code`) only for non-ASCII keys, so Latin remaps such as Dvorak keep their
  own letters. When the browser blocks the presenter pop-up, the deck now shows an alert
  instead of failing silently on `null.document`.

## [3.0.10] - 2026-11-14

### Added

- reactive-presentation: speaker notes are editable in the presenter window. **Edit notes**
  (or a double-click) opens a text box; Ctrl+Enter, Save notes or leaving the box saves, Esc
  cancels, and an edited slide shows an Edited badge with Reset to original. Edits are stored
  per slide in the browser's `localStorage` only and never change the Remarp source, the
  audience window, or a slide's cues and timing.
- Add hidden-slide controls, plain-key pen shortcuts, and a presentation theme
  toggle to reactive-presentation.

### Changed

- Make co-agent PR autofix planning and implementation host-aware for Claude Code
  and Codex.
- Refocus AWS Ops on its operational workflows and make Runtime/companion handoffs
  host-safe; defer official AWS plugin coverage to the owning plugins.

### Fixed

- Review Git pushes that explicitly name the current branch.
- Reject structural Markdown lines in Remarp Studio text and body edits.

### Removed

- Retire `agentcore-creator`, `token-saver`, `kiro-power-converter`, and `kiro`
  from shared sources, both host registries and generated packages. `atlas` remains
  retired (ADR-025). Remove their public English/Korean guides and dedicated tests.
- Keep Kiro CLI peer support in co-agent and agent-dash; remove references to the
  retired plugins. Native hook verification now uses the retained AWS Ops package.

## [3.0.9] - 2026-10-29

### Added

- agent-dash shows what a Kiro delegation does on the Kiro CLI side: the delegate
  agent's card lists one line per Kiro task (`kiro task 2 · running · try 2 · 4m12s`)
  with its phase, retry count and `claude fallback`, its title adds
  `kiro 2/4 done · 1 retry` once a task retried or fell back, the list adds `kiro 2/4`,
  and the status line and band add `kiro n/m` while a run is active. The state is
  inferred only from the agent's observed Bash calls, kept in memory, and reduced to
  counts with `showDelegation` off.

## [3.0.8] - 2026-10-28

### Fixed

- Stop pr-dash from raising a `failed to run git: fatal: not a git repository`
  warning every minute: outside a repository it now stops watching and stays silent
  (the pane and `/pr-dash` say `not in a git repository`), it polls the directory of
  an observed `git -C <dir>` or `cd <dir> &&` push instead of only the session
  directory, and its status text no longer repeats the `pr-dash:` prefix that the
  harness already adds.

### Changed

- agent-dash map cards are headlined by what the agent does: its name, else the Agent
  call's description, else its type. The task line shows only when the headline is not
  the description, and for agents without a name or description it drops the prompt
  preamble they all share. Cards sit in a grid (two per line from 120 columns, three
  from 180) with the child after its parent; every working card is drawn and the
  focused pane scrolls instead of collapsing into `+N more`. The main loop's own latest
  call dims after a minute and is hidden after ten. With `showDelegation` off the
  headline never shows a description. Waits and messages in the map name their target
  by its card headline; cards that share a headline get an id suffix such as
  `(a3f9)`, and those sharing a description keep their distinguishing task line. A
  description equal to the type counts as absent, the type shows on every card or on
  none, and the view buttons sit under the main line above the cards.

## [3.0.7] - 2026-10-28

### Added

- Add a delegation map to the agent-dash pane: the main loop on top and one card per
  agent under the line naming what it was delegated, with its status, task, latest
  tool calls, estimated waits and last messages. Prompt text, tool summaries and
  message text are redacted, clipped and held in memory only. The new
  `showDelegation` option (on by default) turns that text off.

### Changed

- The agent-dash pane opens as the map; `View: Map` / `View: List` (hotkey `m`)
  switches to the previous one-line-per-agent list.
- The agent-dash map shows only working agents (pending, running or waiting), each as a
  compact card: title, one task line, one `doing:` line, then any estimated waits and
  the last sent message. The main loop is one line without a box. Finished and idle
  agents show only in the counts, the status line and `View: List`; the band above the
  prompt appears only while an agent works.
- agent-dash summaries leave out zero counts (`2 running · 1 done`, not
  `2 running · 0 waiting (est.) · 1 done`).

### Fixed

- Fix reactive-presentation fullscreen Esc: in Chrome and Edge, fullscreen entered with the `F` key now locks Esc to the page, so the first Esc leaves pen mode (or closes overview) and the next exits fullscreen; a held Esc no longer exits fullscreen right after leaving pen mode. The lock needs https or localhost; a deck opened from `file://` may not get it. Fullscreen entered from the browser menu, `Cmd+Ctrl+F` or `F11` is not changed (browser-dependent, not verified); Safari and Firefox still exit fullscreen on Esc, so use `Option+P` to leave pen mode.

## [3.0.6] - 2026-10-27

### Added

- Add pen mode to reactive-presentation decks: a laser, pen, highlighter and eraser
  overlay driven by Option (Alt) chords (Option+P toggles the laser, Option+O/I/U pick
  pen, highlighter and eraser, Option+T clears the slide, Option+1-9 set thickness and
  colour). Laser, Pen and Highlighter each remember their own colour (red, red and
  yellow by default). Esc leaves pen mode in a normal window; in browser fullscreen the
  browser takes Esc first, so use Option+P there. Laser strokes fade after `pen.fadeMs`
  (default 3000); pen and highlighter ink stays per slide for the session and is not
  saved. Ink drawn in the presenter window's preview mirrors to the deck window, and
  `pen.audienceBadge: false` hides the mode badge in the deck window. Generated decks
  and the example deck load `deck-pen.js` and `deck-pen.css`; the export ZIP common
  file list includes both and the PDF export head links `deck-pen.css`. Decks built
  earlier keep working without them. Public keyboard-shortcuts page updated in
  English and Korean.
- Add a Magnifier to reactive-presentation pen mode: Option+Y turns pen mode on in
  Magnifier mode, where a round lens (28% of the slide height) follows the mouse and
  shows an enlarged copy of the slide. Option+1/2/3 set 2x/3x/4x zoom (default 2x) and
  Option+4-9 do nothing in this mode. The lens position is shared, so the lens is
  mirrored between the audience window and the presenter window's current-slide
  preview; closing the presenter window leaves the deck lens working. In Magnifier mode
  clicks and hover do not reach the slide, and Option+P/O/I/U only change the mode
  with pen mode still on; to click boxes, turn pen mode off with Esc or by pressing
  Option+P twice (Laser, then off). Limits: only the slide is magnified (not the footer, logo or progress bar); pen
  ink is copied as a bitmap and looks softer at 3x/4x; canvas animations are copied each
  frame, iframes reload and videos show their poster in the lens; the lens refreshes on
  slide, fragment, `class` and resize changes, so a change that only touches text,
  `style` or `hidden` stays stale in the lens until the next slide change or resize;
  SVG `url(#id)` and `<use href>` references resolve in both windows when the target is
  inside the slide (the presenter lens resolves them against the preview, which keeps
  the ids), but a target outside the slide does not render in the presenter lens.
  Internal references and the public keyboard-shortcuts page updated in English and
  Korean.

### Changed

- Move "clear all ink on the current slide" from Option+Y to Option+T in
  reactive-presentation pen mode; Option+Y now selects the Magnifier.

### Fixed

- Reflect box selection between the reactive-presentation presenter window and the
  deck window: a click in the presenter's current-slide preview now runs on the same
  element of the live slide (links, disabled controls, the next-slide preview and pen
  mode excepted), and the preview now follows changes that only touch text, `style` or
  children of the live slide, not just `class` changes, re-rendering at most once per
  100 ms. A re-render requested while a pointer is down on the preview waits for the
  release, so the click is not lost.
- Place the reactive-presentation footer after the logo instead of at a fixed
  `left: 70px`, which overlapped the 53px logo by about 3px and wider logos by more. The
  footer now starts 16px after the logo's right edge (`--rp-footer-left`, set by the
  framework at start-up, when the logo loads and on each slide change, which covers a
  light/dark logo swap). A deck with a footer but no logo moves from 70px to 96px unless
  its theme-override sets `.slide-footer { left }`, which still wins.
- Remove the `1-9` slide jump, the `N` speaker-notes panel and the `B` blackout from
  the reactive-presentation keyboard references (SKILL.md, REMARP.md,
  keyboard-shortcuts.md, framework-guide.md); `SlideFramework.getKeyAction()` and the
  other runtime scripts bind none of them by default.

## [3.0.5] - 2026-10-22

### Added

- Add Remarp Design Studio in extension 0.2.0: compiler-backed previews of unsaved
  source, slide thumbnails, layers and a bounded inspector for headings, cards,
  styles and simple Canvas geometry. AI-assisted edits use an explicit clipboard
  handoff and a compiled candidate diff before Apply or Reject; no AI provider is
  invoked automatically. Source maps and version checks protect against stale edits.
- Add the `decision-reconcile-panel` dynamic workflow to co-agent (Claude Code only;
  run it as `co-agent:decision-reconcile-panel` with the Workflow tool and `args.pluginRoot`). It runs ADR collection, the four
  decision-reconcile lenses on the skill's model tiers, quote verification against the full ADR
  files with the new `verify_quotes.py` and a consensus and dissent synthesis as one background run, and
  returns a report with a recommended resolution per contradiction. It writes no ADR and
  uses no external AI CLI. The Codex package excludes `workflows/`; the Markdown
  procedure is unchanged.
- Add the `agent-dash` plugin, the marketplace's second Claude Code mod. It shows the
  session's agents (subagents, teammates and workflow agents) as a delegation tree
  in a pane, a one-line band above the prompt and a status line, with notices when an
  agent finishes or fails or a wait runs long, and a row button that opens that agent's
  conversation. A wait is an estimate inferred from spawn and message events and is
  labeled `est.`. An opt-in `agent.spawn` model policy (`modelPolicyEnabled`, off by
  default) maps a subagent type to `opus`, `sonnet` or `haiku` only when the call names
  no model; a model forced for the session still wins. The mod needs Claude Code
  2.1.300 or later. The Codex package carries only the read-only `agent-status` skill.

### Fixed

- Make presenter-window Up/Down keys use the main deck's navigation logic for
  registered actions, Canvas steps, tabs, compare toggles and fragments. Left/Right
  and Space now preserve fragment navigation, custom key mappings are honored,
  and typing in editable controls does not navigate the deck. Remote steps dismiss
  blocking search/detail panels and refresh same-slide DOM previews. Rebuild existing
  presentations with the updated compiler, reload the deck and reopen presenter view
  to use the updated runtime assets.

### Changed

- Require audience-facing explanations for first-use terminology, industry jargon,
  and acronyms in reactive presentations, with fuller plain-language guidance for
  L100–200. Chart captions explain how to read the data; quotations retain visible
  attribution and add context. Reuse Remarp's tooltip/detail syntax and check
  semantic coverage in content review rather than claiming automatic jargon detection.
- Keep presentation tooltips readable while the pointer moves onto them and let
  Escape dismiss a tooltip before triggering a deck shortcut.

- Reduce co-agent's registered agents from five to three. The canonical `co-agent`
  skill replaces the duplicate orchestrator persona; `/co-agent:configure analyze
  [session-dir]` replaces `harness-analyst` with host-run, advisory analysis that
  never applies configuration. Preserve the separate judgment, read-only planning
  and edit-only implementation boundaries of `gate-chair`, `pr-autofix-planner`
  and `pr-autofix-implementer`. The Codex `co-agent` entry remains; the retired
  analyst entry is removed, reducing co-agent's generated entries from 12 to 11.
  Retired model/effort overrides are not imposed on the host skill, and existing
  agent memory is not moved, imported or deleted. Decision reconcile's four dynamic
  review lenses remain unchanged.

- Disable the Kiro cells (`kiro-opus`, `kiro-gpt`) in the CI AI-review panel defaults at the
  repository owner's request, leaving Codex as the only enabled cell. The cells and their
  mechanism stay defined and tested and can be re-enabled in `pr-review.defaults.json`.
  `run-panel.sh` now logs the `kiro-cli` version only when a Kiro cell is enabled. A
  high-risk diff now reports the single-model-family gap to the chair on every run. The
  Kiro-path tests select a three-cell fixture roster through `$PR_REVIEW_DEFAULTS_PATH`.

- Order the CI review's diff so maintained source comes first, then documentation, then generated
  copies (`scripts/pr-review/order_diff.py`, called by `pr-review.yml` after the existing filters). The
  3,000-line cap used to cut by path, which put `packages/` and `docs/` ahead of `plugins/` and
  `tools/`; a release PR could hide every maintained source file. Ordering drops nothing, and the job
  log prints the lines per class.
  The helper reads Git's quoted headers for non-ASCII paths and splits only on line feeds, so a path
  or a crafted line cannot change which class a file lands in.

- Bump all plugin manifests and both marketplaces to 3.0.5. The Remarp extension
  keeps its separate 0.2.0 version.

## [3.0.4] - 2026-10-19

### Added

- Add the Remarp `AUDIENCE_TONE` warning for slide copy or speaker notes that
  tell the audience when not to ask questions, such as
  `질문은 마지막에 한 번에 받겠습니다` or `hold your questions`. The agenda
  examples in the format guide and slide patterns no longer model that line; they
  announce a Q&A slot instead.
- Add a reactive-presentation color rule: sibling cards or callouts that list
  parallel items share one variant, because a success, warning or info color on
  one option reads as a verdict. Distinct variants are kept for a category the
  card title states. The authoring-rules tab template no longer mixes variants
  on parallel items, and content-review-agent flags the pattern under
  Readability.

### Changed

- Bump all plugin manifests and both marketplaces to 3.0.4.

## [3.0.3] - 2026-10-18

### Changed

- Add `EM_DASH` and `AI_TONE` source warnings plus the rendered
  `SENTENCE_RUNON` warning to reactive-presentation guidance. Card descriptions
  now use one claim line with an optional reason line, with longer explanations
  moved to `:::detail`.
- Remarp now HTML-escapes inline code bodies, so an inline code span containing
  an angle-bracketed word no longer breaks markup. A deck that hand-wrote an
  HTML entity inside inline code now shows the entity literally.
- Move co-agent's default `codex` panel model to `openai.gpt-6.1-sol` with a
  878K `context_limit` (was `openai.gpt-5.6-sol`, 272K); pr-autofix's Codex
  escalation rung follows.
- Bump all plugin manifests and both marketplaces to 3.0.3.
- Prepare 3.0.2 packages with shared identity and independently maintained Claude
  and Codex execution sources. Marketplaces select self-contained host packages.
- Assemble both hosts without inferring Codex hooks, MCP or reasoning settings
  from Claude configuration. Validate package integrity, isolation and installed
  discovery; cache inspection now covers both hosts.
- Add ADR-027 and the trusted-base validator prerequisite for the marketplace
  path migration. Preserve project-init's upstream source apart from its version.
- Run the kiro plugin's delegate (implementer) and review paths on kiro-cli's V3
  engine (`--agent-engine v3`); websearch stays on the default V2 engine, because
  upgrading its agent would add a `web` fetch tool. `kiro_setup.py write-agents` now
  writes `kiro-implementer` and `kiro-reviewer` in kiro-cli 2.29.1's universal agent
  format (the `kiro-cli agent upgrade` output, which both engines load; V3 refuses
  the V2 format with exit 4). An unedited V2 file written by any earlier release or
  main-branch generator, including v3.0.0, is recognized by its SHA-256 digest and
  upgraded in place without `--force`, keeping its `execute_bash` choice; other
  existing files still need `--force`. `verify-agents` and the reviewer check accept
  only the universal shapes. The path guard also allows V3's path-less `grep_search`
  and `file_search`, but only through allowlists: every input key must be in the
  measured set for that tool, and every include/exclude pattern must be null or a
  relative string over `[A-Za-z0-9_.*?/!-]` without `..`, so brace expansion,
  escapes and character classes are refused. Other path-less calls stay refused, on
  top of V3's own workspace confinement. The setup probe, all three review modes
  (including Codex's tool-free review) and the documented implementer argv pass
  `--agent-engine v3`. On V3 an invalid `--model` fails rather than being replaced,
  the text log has no `Credits:` footer, so the delegation report omits credits,
  and one user measured 1.5–2.7x more credits per short prompt than on V2.

### Added

- Add the reactive-presentation `deck-overlay.js` and `deck-overlay.css` shared
  core, `deck-detail.js` and `deck-detail.css` for tooltips and a right detail panel,
  and `deck-nav.js` and `deck-nav.css` for a hover agenda and Cmd+K or Ctrl+K search.
  Remarp supports `[text]{tip="..."}`, `[text]{detail=ID}` and top-level
  `:::detail ID "Title"` blocks with slide-scoped validation.
- Add the `pr-dash` plugin, the marketplace's first Claude Code mod. `/pr-dash`
  opens a pane with a pull request's CI checks and AI review result (status, whether
  it covers the current head, Critical/Major/Minor findings), keeps a status line
  under the prompt, and shows toasts when checks finish or the review changes. It
  starts watching after a successful `gh pr create` or `git push`. It only reads
  `gh pr view`; its buttons hand prompts to Claude (pr-autofix, a merge-readiness
  re-check) and never merge or push. The read-only `pr-status` skill gives the same
  report as text for Codex, the VS Code chat panel and `claude -p`.

### Fixed

- Make reactive-presentation presenter previews use the deck canvas, fonts,
  language, theme classes and fragment state. Keep the slide logo clear of the
  navigation hint, hide overlay UI during capture and remove decorative accent
  bars from callout primitives.
- Scope the workshop-creator participant IAM policy template. S3 reads are limited
  to the assets bucket prefix and log reads to the workshop account's log groups.
  The `Resource: "*"` statement keeps only Describe/List actions; its
  `aws:PrincipalAccount` condition pins the caller to the provisioning account
  rather than restricting resource scope. `logs:Get*` is narrowed to
  `GetLogEvents` and `GetLogGroupFields`. Asset patterns use the documented prefix's
  trailing slash directly, avoiding a doubled delimiter that would deny access.
- Fix the kiro plugin's `fs_read` guard, which blocked nothing on kiro-cli 2.29.1's
  default (V2) engine. That engine sends reads as `tool_input.operations[]` with no
  top-level `path`; the guard read only `tool_input.path`, resolved the empty value
  to the worktree and allowed every read, including absolute paths outside it, for
  both `kiro-implementer` and `kiro-reviewer`. The guard now checks every
  `operations[].path` and `image_paths` entry and refuses a payload with no path
  or with a path-like key it does not read. It also refuses paths that start with
  `~` or contain `$`: kiro-cli expands both, so `~/.aws/credentials` and
  `$HOME/...` reached the home directory through the read and write guards alike.
  A refusal now prints its reason to stderr, because the V3 engine ignores an exit 2
  with empty stderr.
  Existing agent files no longer match the generated shape: run `/kiro:setup`
  (`write-agents --force`) after updating.
- Make the kiro plugin fail when kiro-cli does not apply the configured model.
  kiro-cli 2.24.0 printed `failed to set model '<id>'`, ignored `--model`, and ran the
  call on its global `chat.defaultModel` with exit 0, so delegate, review and
  websearch results came from a different model than configured. `kiro_setup.py
  probe`, `kiro_review.py` and `kiro_websearch.py` now return an error naming
  `kiro-cli update`, and the new `kiro_run.py model-check <log>` lets the delegate
  agent reject such an attempt and fall back. kiro-cli 2.29.1 applies the flag.
- Fix kiro reviews with no review model configured. The plugin passed `--v3` only in
  that case, and on kiro-cli 2.29.1 the V3 engine refuses the plugin's V2-format agent
  files (exit 4), so with the default settings `/kiro:review` and the pre-commit and
  pre-push review hooks skipped every review (fail-open) and the Codex review path
  returned `ERROR`. Every review now selects V3 explicitly with universal-format
  agents (see Changed). `kiro-headless.md` records the 2.29.1 flag surface and
  `--output-format stream-json`.
- Remove co-agent's `commands/pr-autofix.md` wrapper, which registered a second
  `co-agent:pr-autofix` entry beside the `pr-autofix` skill in Claude Code. The skill
  remains the single entry and is still invoked as `/co-agent:pr-autofix`.

## [3.0.0] - 2026-09-25

This major release retires a plugin (breaking for consumers who had it installed)
and refreshes the model roster to Claude Opus 5.5. All eight plugins share this
version.

### Added

- Add token-saver for concise response guidance in Claude Code and Codex, with a
  bounded session-start hook and manual skill. Preserve reasoning, verification,
  complete deliverables and required report formats.
- Add a native Codex Kiro review runner (`kiro_codex.py`) so Codex's Kiro
  setup/configure/review entries no longer forward to Claude procedures that assume
  project reviewer agents and leave CLI invocation details to the host. The bundled
  runner preserves the selected model and effort, passes `--trust-tools=` explicitly,
  and reviews supplied input with a temporary no-tools agent, reporting structured
  results; it rejects malformed findings, incomplete lenses, invalid thresholds,
  oversized input and failed untracked-file collection rather than passing them
  through silently.

### Changed

- Move the `kiro-opus` PR-review panel cell and co-agent's `kiro-cli` panel default
  from `claude-opus-4.8`/`claude-opus-5` to `claude-opus-5.5` (Claude Opus 5.5,
  2.00x kiro-cli credits vs. 2.20x for Opus 5), and the pr-autofix escalation
  ladder and its template CI workflow's chair-fallback model accordingly. Add an
  `*opus-5-5*` chair label ahead of the existing `*opus-5*` glob in
  `synthesize.sh` so Opus 5.5 is labeled correctly instead of matching the older
  pattern.
- Sync the mirrored project-init plugin from upstream `da91979` (v2.2.0) to
  `13ee3e1` (v2.4.0): a new `/migrate-hooks` command migrates hooks,
  `settings.json` and `.claude/agents/*.yml` files generated before v2.3 to
  Claude Code's actual hook contract (JSON on stdin, `exit 2` blocking,
  Markdown-with-frontmatter subagents — `.yml`/`.yaml` agent files are never
  loaded); `health-check` now detects that pre-v2.3 state and recommends the
  new command; generated agent templates moved from `.yml` to `.md`. No local
  divergence from upstream carried over (per the maintenance policy in
  `docs/reference/project-init-upstream-sync.md`); only the marketplace-uniform
  `version` field was restored after the sync. One file
  (`skills/project-scaffolder/references/hook-scripts.md`) is intentionally
  still on the old content pending an owner decision on a `secret-scan.sh`
  false positive; see PR #240.
- Let the PR-review chair decide when panel coverage is degraded, informed of the
  gap beforehand, instead of a separate mechanical check overriding its verdict
  ([ADR-026](docs/decisions/ADR-026-chair-decides-on-degraded-coverage.md)). The
  motivating incident: PR #239's chair repeatedly could not complete because a
  configured Kiro cell's model became temporarily unavailable to the CI runner's
  account, and even once fixed, a degraded-coverage flag would have forced the
  chair's own PASSED verdict to an unconditional ERROR. `synthesize.sh` now builds a
  `=== REVIEW COVERAGE STATUS ===` block from the same six coverage signals and
  feeds it to the chair before it decides; `review_gate.py`'s `coverage_error()`
  override is removed. This reverses part of
  [ADR-021](docs/decisions/ADR-021-english-docs-current-review-authority.md)'s
  "complete configured review coverage" requirement, restoring
  [ADR-016](docs/decisions/ADR-016-pr-review-deconstrain.md)'s original "trust the
  chair" principle with the missing piece — informing the chair beforehand — added.
  An active Critical/Major finding, a chair CLI failure, and L1 validation failure
  still block or error exactly as before; only the coverage-completeness check
  changed.

### Removed

- Retire the `atlas` plugin (per-topic documentation drift detection and
  optional push-time sync), per owner request. See
  [ADR-025](docs/decisions/ADR-025-retire-atlas.md). Marketplace plugin count
  drops from nine to eight.

### Migration

- Uninstall the `atlas` plugin. Any `docs/atlas/` wiki content and
  `.claude/atlas.local.json` override in a consuming repository are untouched
  by this removal and can be deleted manually if no longer wanted; remove any
  pre-push hook that referenced it.
- If you rely on the PR-review CI gate blocking merges purely on coverage
  incompleteness (a degraded Kiro cell, a truncated diff) regardless of the chair's
  verdict, that mechanical override is gone. A chair that judges the available
  evidence sufficient can now reach PASS despite a reported gap. The chair's prompt
  asks it to justify such a PASS in the Summary, but nothing mechanically checks for
  that justification — review the Summary yourself. The plain-text coverage banners
  in the posted comment are unchanged and still record the gap either way.

## [2.0.0] - 2026-09-13

This major release removes the previously supported Antigravity peer and requires
migration of configurations that selected it. All eight plugins share this version.

### Added

- Complete Codex packages for all eight plugins, with generated procedure entries,
  installed-runtime checks and native-hook fixtures. Project-init's maintained
  source remains mirrored while its Codex adaptation is generated locally.
- Co-agent implementation planning that validates configuration and fresh external
  reviewer readiness before choosing an eligible writer or explicit host mode.

### Changed

- Maintain project instructions, README, changelog, reference documents and public
  documentation in English. Preserve functional aliases, localized payloads and
  historical evidence; reconcile current contracts through ADR-021 and ADR-022.
- Share verified trusted-base context across the complete CI review panel and chair.
  Require latest-HEAD review, complete configured coverage and separate Codex
  package validation before merging.
- Align co-agent procedures, plugin listings and startup messages with Kiro plus
  the opposite host CLI: Codex when Claude hosts, or Claude when Codex hosts.
- Refresh presentation demos, public-site navigation and legacy locale redirects.

### Fixed

- PR review uses a validated zero-tool Kiro agent and a per-model canary preflight
  before sending PR input. Reject default-agent fallback, surface monthly/overage account-limit
  exhaustion without retries, and preserve required coverage failures (PR207).
- Block active Critical/Major findings even when a review contains a conflicting
  PASS marker, and reject stale review publication after the HEAD or target changes.
- Preserve the orchestration project's readiness record and model overrides when
  harness tasks execute in separate worktrees.
- Correct Codex component discovery and validation coverage, native-hook dispatch,
  and review runtime/model selection.

### Removed

- Antigravity (`agy`) peer, probe, hook and delegated implementation paths in
  co-agent. Retired configuration keys require migration. Kiro and the opposite
  host CLI remain available; an explicit native-host implementation plan still
  requires fresh external review readiness.

### Migration

- Remove retired peer settings and any retired `harness.implementer` selection
  using the [co-agent configuration guide](plugins/co-agent/commands/configure.md),
  then rerun `/co-agent:setup`.
- Recheck writer readiness before implementation. Codex-hosted harness work can
  use an explicitly authorized native-host plan; a READY external reviewer remains
  required. See the [implementation procedure](plugins/co-agent/skills/co-agent/references/delegated-implement.md).

## [1.17.0] - 2026-09-02

### Added
- **aws-content-plugin: Archify becomes the fifth diagram path — explorable/interactive diagrams inside Remarp decks (ADR-020, [#161](https://github.com/Atom-oh/oh-my-cloud-skills/pull/161))** — [Archify](https://github.com/tt-a1i/archify) (MIT) is adopted as a **version-pinned dependency** (2.16.0 @ `199360cc`, never forked; a dirty or unpinned clone fails the build). The new `:::archify` block carries an Archify architecture JSON spec (inline or by path); the build renders it through the pinned clone, injects official AWS icons post-render (`archify_icons.py` — the PoC's two load-bearing contracts, paint order and `<g transform>` placement, kept as code; the service-name vocabulary is `layout_aws.py`'s new `ARCH_STEMS` table so both diagram paths name services identically, resolved against the shared 811-icon library), and embeds the result as a focus-isolated iframe — arrow keys stay with the deck until the presenter clicks in, Esc returns on a served deck. `export_pptx.py --base-url` flattens deliberately: the slide image is the diagram's MAP state and the interactive URL rides in the speaker notes. Guard rails: `--map`/`icons=` values are confined to the bundled icon library (the injector inlines file content into a publishable artifact, so an arbitrary path was an exfiltration vector), and `tests/structure/test-archify-structure-probe.sh` fails loudly when an Archify upgrade changes the output markup. PoC evidence + repro: `docs/decisions/poc/adr-020/`; the docs site gains a pipeline demo drawn with the feature itself; routing registered in the plugin/root tables and `docs/reference/review-routing.md`

### Changed
- **deconstraining rewrite completes across every plugin ([#156](https://github.com/Atom-oh/oh-my-cloud-skills/pull/156) aws-ops, [#160](https://github.com/Atom-oh/oh-my-cloud-skills/pull/160) the remaining six)** — the R1 survival test established on aws-content-plugin now covers aws-ops (inverse problem: zero MUST/NEVER tokens but heavy template scaffolding and verbatim duplication — net additive goal prose + dedup, −49 lines) and co-agent / kiro / atlas / agentcore-creator / kiro-power-converter (41 files, net −373 lines; project-init excluded as an upstream mirror). A negative instruction survives only as a tool/format contract, a silent-failure trap, security/PII, or a script gate — everything else becomes a goal statement
- **co-agent: pr-autofix control flow is an explicit state graph ([#158](https://github.com/Atom-oh/oh-my-cloud-skills/pull/158))** — one state file (`.claude/co-agent-consensus/pr-autofix/pr-<N>/state.json`: iteration, max_iter, replanned_this_pass, phase, stop_reason) replaces the git-grep-derived counter and the gate-replanned sentinel; git log is demoted from source of truth to a poll-entry repair signal (cross-checked, adopted with a warning on mismatch), so the loop self-heals under rebases and dropped commits

### Fixed
- **atlas: read-side exfiltration gap and a `git push --dry-run` misfire ([#159](https://github.com/Atom-oh/oh-my-cloud-skills/pull/159))** — the confined fixer's PreToolUse guard now restricts Read/Grep/Glob to the wiki root (not just Edit), closing the read-then-launder path with no functional cost since the covered diff already arrives on stdin; each synced doc's own diff also gets a narrow secret-scan pass before staging; and `--dry-run` pushes no longer trigger the sync
- **hooks leak/dead-code audit ([#160](https://github.com/Atom-oh/oh-my-cloud-skills/pull/160))** — hooks still reading the long-dead `$TOOL_*` env contract migrated to the stdin-JSON contract; kiro's leaked `acp-server` orphan processes (ppid=1, left by headless `timeout` kills) are reaped by SessionStart/Stop hooks; eval-skills' heading check became fence-aware and `colors-reference.md` lost its raw hex literals (the suite's one standing failure)
- **co-agent: push-gate false positive on long camelCase identifiers** — the unquoted-credential branch matched ordinary source assignments like `var token = relationshipTokenGeometry(...)` (measured on PR #161's vendored Archify viewer JS); the value now also requires a digit or `/`,`+` — present in virtually all real key material, absent from identifiers — with every true-positive class (AKIA, PATs, base64, quoted literals) still covered
- **scripts: sync-plugin-cache.sh died under `set -e` on its first file and only covered 3 of 8 plugins** — `((COUNT++))` returns status 1 on the first increment; and the hardcoded plugin list silently let cached copies of the other five plugins (notably co-agent's live hooks) drift from source

## [1.16.0] - 2026-08-18

### Added
- **pre-push review gates (both plugins, opt-in and off by default) + a SessionStart routing hook for kiro's toggles** — `git push` is the last checkpoint before content leaves the machine, so both plugins can now review the range about to be pushed: co-agent's `push_gate` fans 3 lenses (correctness/security/scope) round-robin across the panel and judges by BLOCKing-lens count (2+ = BLOCKED, exactly 1 = CHAIR JUDGMENT REQUIRED, since a hook cannot call Claude directly), and kiro's `review.on_push` runs the same 3 lenses as parallel `kiro-cli` calls with `push_block` defaulting one tier stricter (`warning`) than the commit gate's `critical`. Both are **off by default** — enabling either is consent to send diff content to a third-party backend — and `co_agent_config.py` gains kiro's tracked-file consent stripping so a repo committing `.claude/co-agent.local.json` with `pr_gate`/`push_gate` enabled cannot opt an installing user in. Both gates SKIP (fail-open, advisory) any push they cannot describe: a `cd`/`pushd` or preceding `git commit` in the same invocation, a redirect at another repo/work tree, a ref deletion, and `--all`/`--tags`/`--mirror` or an explicit refspec — the range they diff is `@{upstream}...HEAD` (three-dot, from the merge base), which says nothing about what those forms actually send. Enabling both warns that every push then runs two independent review rounds. Separately, `plugins/kiro/hooks/session-routing.sh` fixes a dead toggle: a plugin's own `CLAUDE.md` is NOT loaded into session context (only the project's is), so `default_delegate`/`websearch.enabled` changed nothing in any consumer repo — the routing rules are now emitted from a SessionStart hook, which is the one plugin-side channel whose output does land in context
- **kiro: use the headless levers that were always there — `--effort`, `--resume-id`, `--require-mcp-startup`, credit telemetry** — the public headless blog post lists only four flags, and this plugin's own `references/kiro-headless.md` repeated that list as if it were exhaustive; `kiro-cli chat --help` on 2.11.1 shows `--effort`, `--resume`/`--resume-id`/`--resume-picker` and `--list-sessions --format json` all exist, so the doc bug (not the CLI) is why delegation ran without them. Now: (1) fix rounds **resume** instead of restarting — the new `scripts/kiro_run.py session-id <wt>` reads the session store (grouped by `cwd`, so a per-task worktree identifies its session unambiguously) and round 2 re-runs with `--resume-id <id>` carrying only the trimmed failing-test output, falling back to a fresh full-context call when there's no id (a missing session id never fails a task); (2) new `delegate.effort` (default **`low`** — the implementer is applying a spec Claude already wrote, same reasoning as `pr-autofix-implementer`) and `review.effort` (default **`high`** — the blocking verdict IS that call's product), both `/kiro:configure set <delegate|review> effort <low|medium|high|xhigh|max>` with `default` omitting the flag, and a hand-edited garbage value coercing to "omit" rather than breaking the call; (3) `kiro_run.py credits <log>...` sums the `Credits: <n>` turn footers out of the logs the pipeline already redirects (ANSI-stripped) into the delegation-rate report — best-effort, the line is omitted rather than guessed if the footer format changes; (4) `--require-mcp-startup` on the delegate call turns a silently-dead MCP server into exit 3 up front (treated as infrastructure failure → Claude fallback, not a fix-round-worthy task failure). `references/kiro-headless.md`'s flag section is rewritten against the measured surface, narrowing the upstream gap (kiro#5423, kiro#9066) to the one thing genuinely absent: turn-level event streaming

### Changed
- **project-init is now a byte-identical upstream mirror; `pr-autofix` and `decision-reconcile` move to co-agent** — keeping 12 files locally diverged from `whchoi98/project-init` meant maintaining an rsync exclude list on every sync and losing a hint the moment someone forgot one. `plugins/project-init/` now tracks upstream `da91979` (v2.2.0) verbatim, with `version` in `.claude-plugin/plugin.json` as the single local delta. The two local-only skills went to the plugin they always belonged to (both are multi-model panels): `pr-autofix` (+ its `pr-autofix-planner`/`pr-autofix-implementer` agents and `/co-agent:pr-autofix`) and `decision-reconcile`. Consequences: the superpowers lifecycle routing hints live only in the root `CLAUDE.md` table (in-plugin hints would be wiped by the next sync — `tests/structure/test-superpowers-integration.sh` now asserts project-init stays hint-free); the local GitHub-metrics badge helper (`fetch_github_metrics.py` + `/generate-readme` Step 2.5) and project-init's `.codex-plugin/plugin.json` are deleted, so it no longer appears in the Codex marketplace; `doc-sync-checker` keeps upstream's bare `model: opus` (an explicit exception to the `model`+`effort` rule, since the file is a mirror). `scripts/test-plugins.py` discovers agents/skills on disk when a manifest omits the arrays, so mirrored plugins are still frontmatter-validated instead of silently skipped, and `scripts/test-codex-plugins.py` skips a plugin listed in its `CLAUDE_ONLY` allowlist (project-init) instead of erroring, while any OTHER plugin missing a `.codex-plugin` manifest — or a stale Codex marketplace entry left behind for an allowlisted one — is still an error. Sync procedure: `docs/reference/project-init-upstream-sync.md`
- **pr-autofix loop bound is now a co-agent setting instead of a hardcoded 5** — `/co-agent:configure set pr_autofix max_iterations <n>` (default 5, positive int), read by the skill at start via `co_agent_config.py pr-autofix-iterations`. The right number depends on how incrementally the repo's review CI surfaces findings, which is a per-repo property, not a skill constant

## [1.15.0] - 2026-07-24

### Added
- **kiro: web search delegation for WebSearch-less sessions (Claude Code on Bedrock)** — kiro-cli has a native `web_search` tool; sessions without a `WebSearch` tool can now opt in (`/kiro:setup` asks, or `/kiro:configure set websearch enabled on`) to route web searches through it via the new `kiro_websearch.py`. The generated `kiro-websearch` agent is search-only (`web_search` is its ONLY tool — no fs_read/fs_write/execute_bash, so no preToolUse path guard is even needed), the script fail-closed refuses a tampered agent file (same defense as `/kiro:review`), only the query text ever leaves the machine, and the always-loaded routing rule in `plugins/kiro/CLAUDE.md` never fires when the session has its own WebSearch tool. Off by default; `websearch.enabled` is a consent-gated key in tracked-config stripping alongside `default_delegate`/`review.on_commit` — a repo committing `.claude/kiro.local.json` with `enabled: true` cannot silently opt an installing user's session into query egress. The routing rule instructs Claude to write the query to a per-invocation temp file with its file-write tool (no shell involved) and run a fixed `--query-file` command, so query text derived from untrusted context never touches the host shell at all — not even as heredoc input, whose delimiter line a hostile query could terminate early
- **kiro: new cost-savings delegation plugin (7th plugin)** — Claude plans and verifies; Kiro CLI implements and reviews on its own flat-rate subscription credits inside an isolated git worktree, so token-expensive work moves off this session's budget. Not a second opinion (that's `co-agent`) — purely cost. Commands: `/kiro:setup`, `/kiro:delegate`, `/kiro:review`, `/kiro:configure`; reuses co-agent's `worktree.py`/`scope_guard.py`/`parse_plan.py` verbatim, with an opt-in (off by default) `PreToolUse(Bash)` pre-commit review gate
- **agentcore-creator: AgentCore harness as a first-class conversion target** — new `references/agentcore-harness.md` (harness APIs, four skill sources with exact payloads, models via LiteLLM/Bedrock Mantle, memory/filesystem, versioning/endpoints, Step Functions, harness-vs-Runtime decision grid); Phase 2 gains a deploy-target decision gate and Phase 4 becomes dual-path — Path A attaches plugin skills unchanged as git/s3 SKILL.md sources into a `CreateHarness` config (no code-gen), Path B keeps the existing Strands/Runtime script

### Changed
- **project-init: pr-autofix — 5 iterations (was 3), implementer promoted to opus/medium (was sonnet/high)** — 3 rounds was too tight for review loops that surface findings incrementally (a fix that clears round-1 feedback often uncovers round-2 feedback the same panel hadn't reached yet); raised the ceiling to 5. Separately, the implementer subagent moves from `sonnet`+`high` to `opus`+`medium`: the implementer's job is edit-only mechanical application of an already-approved plan, so reasoning depth (`high`) buys nothing, but opus's stronger multi-file edit reliability directly cuts fix-loop iterations — a plan-approved edit that needs a second pass costs a full extra poll-fix-push cycle here, not just one subagent call, so the reliability trade dominates the token-cost trade
- **all plugins: per-agent `effort` frontmatter + DeepSWE-based model tiering** — every agent now declares a reasoning-effort tier alongside `model`, following the DeepSWE v1.1 leaderboard (all Claude curves knee at HIGH; opus HIGH beats sonnet HIGH on both score and cost since sonnet burns 2x+ agent steps): `opus`+`xhigh` for 9 judgment/synthesis gates, `opus`+`high` for 11 multi-step diagnosis/build workers promoted from sonnet (eks, network, storage, database, observability, analytics, reactive-presentation, workshop, brochure, architecture/animated-diagram), `sonnet`+`medium` for single-artifact writers, `sonnet`+`low` for pure dispatch/scan; supersedes PR #62's sonnet-worker rule (root `CLAUDE.md` Agent File Format updated)
- **project-init: pr-autofix model tiering + worktree isolation** — fix planning runs on Fable/Opus (inline when the host already runs a strong tier, otherwise a strong-model subagent); implementation is delegated to a bundled edit-only `pr-autofix-implementer` agent (enforced `tools:` — no Bash/network) working in a disposable git worktree, with a read-only `pr-autofix-planner` agent for the plan; all landing mechanics extracted to a stage-gated, unit-tested pipeline script (`scripts/land_delta.sh` — execution-surface denylist, cleanliness/containment/equality gates, user-edit-preserving rollback), and the host lands only the plan-approved delta — the user's uncommitted changes stay out of the implementer's working path (checkout-level isolation, not a security sandbox)
- **agentcore-creator: refresh 2026 AgentCore feature coverage** — mapping-rules now records GA statuses (harness GA 2026-06-17, Evaluations GA 2026-03 + Recommendations/Batch Eval/A-B GA 2026-06, Policy GA 2026-03 + Bedrock Guardrails 2026-06, Managed Knowledge Base GA, Web Search GA, CDK L2 stable, CLI v0.19) and a new Harness Conversion mapping table; agent/skill/doc-site pages and marketplace descriptions updated to match

### Fixed
- **aws-content-plugin: workshop-agent completion gate contradicted the 90-point exempt scale** — the agent hardcoded "PASS (≥85)" in its workflow and Quality Review sections while Workshop content is Visual-Testing-exempt and judged on the 90-point scale (PASS ≥77), so valid 77-84 PASS verdicts were rejected by the agent's own rules; both gates now reference the exempt scale (doc-sites mirrors and the workshop-creator CQP reference synced)
- **kiro: `/kiro:delegate` silently wrote code nowhere** — `kiro_setup.py` generated `.kiro/agents/{kiro-implementer,kiro-reviewer}.json` with Claude Code's nested `preToolUse` hook shape (`{"matcher","hooks":[{"type","command"}]}`); kiro-cli 2.11.1 requires a FLAT shape (`{"matcher","command"}`) and rejects the nested form with `missing field \`command\`` — `kiro-cli agent validate` exits 0 even on that error, so the bad config went undetected, kiro-cli silently fell back to its default agent, and every fs_write/fs_read/execute_bash call was rejected with "no user to approve" (headless mode has no auto-approval on the default agent). Both agent templates now emit the flat shape, `write-agents` validates the written files via `kiro-cli agent validate` (checking stderr for "error", not the exit code) and fails loudly instead of writing a config that silently doesn't work, and `references/spec-format.md`/`SKILL.md` now spell out task-sizing rules (one task = one layer, ≤5 files, ordered by dependency) so a multi-layer request gets decomposed by the orchestrator instead of handed to Kiro as one oversized task that dies against `delegate.timeout`. Follow-up: the new validation itself fail-opened on a timeout/OSError launching `kiro-cli` (only PATH-absence should fail open) and skipped re-validating a FILE ALREADY ON DISK on a non-`--force` re-run — the exact "re-run write-agents after seeing the ❌" recovery move a user would take reproduced the silent-bad-config problem this check exists to catch. Both are now fail-closed once kiro-cli is on PATH, and the skip-exists path re-validates instead of trusting the old file. Second follow-up: the exit-0 success check only read `stderr`, asymmetric with the exit-nonzero branch which reads both streams — a kiro-cli build that prints its validation error to stdout while still exiting 0 (the exact untrustworthy-exit-code behavior this function exists to work around) would sail past it; now checks both streams, and treats ANY non-empty output as failure (a confirmed-clean file produces empty stdout+stderr) rather than matching a specific substring, so a future kiro-cli release rewording or relocalizing its error text can't silently defeat the check. Third follow-up: `verify_agents()` — the check the delegate pipeline actually trusts before every run — only compared the on-disk JSON against the generator's own dict output, so a file that `write_agents` itself had already flagged INVALID (byte-identical to the generator's output, but rejected by kiro-cli — exactly this bug's shape) would still pass `verify_agents`'s dict-equality check and be trusted; `verify_agents` now re-runs the same `kiro-cli agent validate` check, closing the one path that could still reintroduce the silent-fallback failure this whole fix exists to prevent

## [1.14.1] - 2026-07-15

### Changed
- **aws-content-plugin: rename the `profile-page` skill to `gh-home`** — the skill targets the GitHub Pages user-site home, so the name now says so; also adds a usage-guide section with explicit prerequisites (public Pages repo, authenticated `gh` CLI; optional LinkedIn URL and per-repo Demo URLs)

## [1.14.0] - 2026-07-15

### Added
- **aws-content-plugin: new `profile-page` skill** — builds a personal profile / developer-portfolio page as one self-contained responsive HTML (sidebar identity + experience timeline + project cards with GitHub / Live / optional per-repo Demo links); curates projects from the user's GitHub via `gh` with Pages-enabled repos first, takes an optional LinkedIn URL (WebFetch, user-confirmed candidate facts, never fabricated), and reuses brochure's `check_brochure.py` self-check — now parameterized with `--mobile-breakpoint` ([#119](https://github.com/Atom-oh/oh-my-cloud-skills/pull/119))

### Changed
- **pr-review + co-agent: `gpt-5.5` deprecated, bump to `gpt-5.6` variants** — the pr-review CI panel's `kiro-gpt` cell moves to `gpt-5.6-terra`; co-agent's default `codex` panel model moves to `openai.gpt-5.6-sol` (ADR-014)
- **co-agent: update default panel models** — kiro-cli's single `model` (used under `profile: default`, e.g. the hybrid gate's verify phase) is now `claude-opus-4.8`; codex is now `openai.gpt-5.5` (superseded by ADR-014 above, `openai.gpt-5.6-sol`) at `effort: high`; agy is now `Gemini 3.1 Pro (High)` ([#112](https://github.com/Atom-oh/oh-my-cloud-skills/pull/112))

### Fixed
- **co-agent: `/co-agent:setup` kept suggesting to install an already-installed official `codex` plugin** — `detect_plugin()` only matched a marketplace directory's basename against the peer's own git repo name, but Claude Code's installer names the on-disk marketplace directory after `marketplace.json`'s own `"name"` field instead; added a second signal that verifies both the marketplace's identity and that the matched entry's `source` resolves to a real, in-tree directory ([#110](https://github.com/Atom-oh/oh-my-cloud-skills/pull/110))

## [1.13.0] - 2026-07-07

### Added
- **project-init: live GitHub metrics + langgraph-style README header** for `/generate-readme` — a new stdlib-only helper detects `owner/repo` from the git remote, fetches metrics via `gh` with an unauthenticated `urllib` fallback, and renders a centered, self-updating shields.io badge header; never raises to the shell (graceful `gh` → HTTP → git-only degradation) ([#97](https://github.com/Atom-oh/oh-my-cloud-skills/pull/97))
- **co-agent hybrid review gate + parallel implement waves** — `/co-agent:harness`'s default review mode is now `hybrid` (parallel find → chair triage → parallel verify), and the implementer runs disjoint-file task waves in parallel instead of one task at a time ([#101](https://github.com/Atom-oh/oh-my-cloud-skills/pull/101))
- **co-agent role-based model tiering** — place cost-efficient models per role instead of one model everywhere: a strong model for the chair (triage/synthesis), cheap breadth for the find panel, each AI's strongest model for verify, and a separately configurable `implementer_model`/`implementer_effort` for the harness write path ([#104](https://github.com/Atom-oh/oh-my-cloud-skills/pull/104))
- **co-agent: Kiro, Codex, and Agy now share one distilled `AGENTS.md`** context file instead of per-AI copies, closing drift between panel members' project context

### Removed
- **co-agent: drop the deprecated `gemini` CLI fallback** — Agy is now the sole Gemini-family panel member, completing the ADR-010 migration started in 1.11.0 ([#101](https://github.com/Atom-oh/oh-my-cloud-skills/pull/101))

### Fixed
- **co-agent: `/co-agent:setup`'s `agy` preflight probe always timed out** even though a direct `agy` call answers in 11-18s — the probe's stdin-channel prompt phrased the instruction as a read-verb ("read ... from stdin"), which made `agy` try to invoke a second, literal stdin read that hit an already-closed pipe and hung to the full timeout; rephrased as a preposition ("the text you received via stdin") ([#107](https://github.com/Atom-oh/oh-my-cloud-skills/pull/107))
- **co-agent: `codex`'s setup probe failed outside a trusted git directory** and used too tight a timeout for cold starts — pass `--skip-git-repo-check` (probe-only) and raise the probe timeout 20s → 45s
- **co-agent: replace the sole model attributed to hallucinated/unfounded review findings** — `kimi-k2.5` accounted for 7 dismissed panel claims across this repo's own PR history and 0 for any other model, plus repeated zero-response coverage degradation in CI; the default Kiro find panel now uses `minimax-m2.5` ([#109](https://github.com/Atom-oh/oh-my-cloud-skills/pull/109))
- **co-agent: consensus verdict parsing dropped a real veto** when a peer drifted to `BLOCKED:`/`PASSED` instead of the exact `BLOCK:`/`PASS` — now accepts both variants
- **co-agent: harness `capture-diff` could silently return an empty diff** once a peer committed inside its worktree (it diffed against an implicit, now-stale `HEAD`) — pins an absolute base SHA at `worktree add` time and diffs against that instead
- **co-agent: `cumulative-diff` duplicated a path-normalization bug already fixed in `scope_guard.py`** — now reuses the same `allowed_set()` implementation instead of a second copy

### Security
- **co-agent harness: a crafted worktree diff could escape the task's scope lock** — `scope_guard.py`'s `lstrip("./")` collapsed `../../src/foo.py` to `src/foo.py`, letting an out-of-plan file slip past the allow-list; now uses `posixpath.normpath` and fails closed on any residual `..` escape
- **co-agent harness: the worktree's base-SHA marker was readable by the sandboxed peer** via `git -C <worktree> rev-parse --git-dir`, letting it discover the scope boundary from inside the sandbox; the marker now lives host-side, under the main repo's git directory

### Changed
- Bump all plugins and `marketplace.json` to 1.13.0

## [1.12.1] - 2026-06-26

### Fixed
- **co-agent: `/co-agent:setup` (and `/co-agent:harness`, skill Step 0) couldn't find their scripts when run from any directory other than the marketplace repo root.** They used `${CLAUDE_PLUGIN_ROOT:-plugins/co-agent}`, but Claude Code only substitutes the plain `${CLAUDE_PLUGIN_ROOT}` token (not the bash `:-default` form) and does not export `CLAUDE_PLUGIN_ROOT` into the Bash tool — so the literal reached the shell with the var unset and resolved `plugins/co-agent` against the user's cwd (`No such file or directory`). Switched all three to the plain `${CLAUDE_PLUGIN_ROOT}` form, matching `configure`/`consensus`/`sync-context`

### Documentation
- **README: Codex CLI installation** — the repo is also a Codex plugin marketplace (`.agents/plugins/marketplace.json`); document `codex plugin marketplace add` + the `codex /plugins` picker, repo-scoped auto-discovery, and that co-agent makes Codex the chair under `CO_AGENT_HOST=codex` (EN + KO)

### Changed
- Bump all plugins and `marketplace.json` to 1.12.1

## [1.12.0] - 2026-06-25

### Added
- **co-agent PR consensus gate** (`PreToolUse(Bash)` hook) — at `gh pr create`, fan the PR diff out to the multi-AI panel in parallel and **block the PR (exit 2) on a quorum** (default: majority of voting peers AND ≥2) flagging CRITICAL/MAJOR. **Opt-in, default off, fail-open** — any internal error / all-peer timeout / no usable peer allows the PR. Data boundary before fan-out: a hunk-aware full-diff secret-scan (AWS/GitHub/Slack/OpenAI/Anthropic/Google + quoted/unquoted env) refuses to send a diff that **adds** a secret, the peer subprocess env is sanitized of credential-looking vars per peer, and the untrusted diff never enters `argv` (stdin / temp-file channels; reviewers run read-only/sandboxed). Bypass via `CO_AGENT_PR_GATE=off` or `pr_gate.enabled=false` ([#96](https://github.com/Atom-oh/oh-my-cloud-skills/pull/96))
- **co-agent `/co-agent:harness`** — host-designs / peer-implements / panel-reviews orchestrator: the host owns the design, the failing test, and every commit; a cross-provider peer implementer writes code only inside an isolated git worktree under a workspace-write sandbox; the consensus gate reviews and only the captured, scope-guarded worktree diff lands. Opt-in, local commits only ([#94](https://github.com/Atom-oh/oh-my-cloud-skills/pull/94))
- **co-agent `/co-agent:setup`** — panel-readiness preflight: detect each peer's best access path (official plugin → raw CLI + install nudge → none), probe real CLI usability, and write a readiness summary (`.claude/co-agent-panel.local.json`) the review / consensus / harness flows consult before fanning out ([#94](https://github.com/Atom-oh/oh-my-cloud-skills/pull/94))

### Changed
- Bump all plugins and `marketplace.json` to 1.12.0

## [1.11.0] - 2026-06-14

### Added
- **co-agent Antigravity (`agy`) panel member** — Google Antigravity joins the panel as the Gemini-family member (default model `Gemini 3.1 Pro (High)`; adapter `agy -p "<P>" --model "<token>" --sandbox`, read-only via `--sandbox`). **Supersedes the deprecated `gemini` CLI** — when both are installed the fan-out runs `agy` and skips `gemini`; `gemini` still runs if `agy` is absent. Wired across all modes (Review/Decide/ADR + consensus). `MODEL_RE` relaxed to allow the spaced/parenthesized model token (e.g. `Gemini 3.1 Pro (High)`) while still blocking shell metacharacters ([#69](https://github.com/Atom-oh/oh-my-cloud-skills/pull/69))

### Changed
- **co-agent doc-sync-aware `CLAUDE.md` hook** — the `PostToolUse(CLAUDE.md)` hook message names `/sync-docs` as a trigger (and the affected `AGENTS.md`/`GEMINI.md`), and `/co-agent:configure` recommends `autosync on` so the AI context regenerates as part of a doc sync — closing the loop on the co-agent side without forking the upstream-synced `/sync-docs` ([#68](https://github.com/Atom-oh/oh-my-cloud-skills/pull/68))
- Bump all plugins and `marketplace.json` to 1.11.0

### Fixed
- **co-agent: stop bare-`kiro` invocation in consensus** — `pairs` emits the panel **key** (`kiro`, `antigravity`), not the runnable binary (`kiro-cli`, `agy`); add a `BINARIES` map + `co_agent_config.py binary <ai>` source-of-truth, loud guards at the `pairs`→fan-out boundary, and a regression test. Also replace the stale `/kiro-cli:review` slash-delegation (Review mode) with the headless `kiro-cli chat` adapter ([#71](https://github.com/Atom-oh/oh-my-cloud-skills/pull/71))

## [1.10.0] - 2026-06-14

### Added
- **brochure skill + agent** (`aws-content-plugin`) — single-page responsive online brochure (landing page) for an AWS solution as one self-contained HTML file: hero + value + features + embedded architecture diagram + CTA, accessibility/responsive (mobile/tablet/PC) checks, deployed publicly via GitHub Pages ([#63](https://github.com/Atom-oh/oh-my-cloud-skills/pull/63))
- **architecture-diagram spec-driven layout engine** — `layout_aws.py` (YAML spec → `.drawio`) with golden exemplars; serverless `stages` + multi-region + hybrid block-composition engines; design scoring + layout gate in `lint_layout`; embedded shared AWS icons in `.drawio` (AgentCore + any official icon) and a sketch-style `.excalidraw` generator ([#55](https://github.com/Atom-oh/oh-my-cloud-skills/pull/55), [#61](https://github.com/Atom-oh/oh-my-cloud-skills/pull/61))
- **project-init `decision-reconcile` skill** — detect contradictions across accumulated ADRs (`ADR-NNN`) and ADR-vs-reality drift via a diverse multi-agent panel, then draft a superseding ADR; local-only ([#56](https://github.com/Atom-oh/oh-my-cloud-skills/pull/56), [#57](https://github.com/Atom-oh/oh-my-cloud-skills/pull/57))
- **reactive-presentation** — `theme.mode:dark` build option, per-slide theme + adaptive logo (light:dark mix), per-theme native logos (no blanket invert)

### Changed
- **Per-agent model tiers (quality-first)** — retier all plugin agents by deliverable: Opus for the judgment/synthesis gates (`content-review-agent`, `wellarchitected-agent`, `co-agent` chair) and high-stakes orchestration/conversion/IAM (`ops-coordinator-agent`, `agentcore-creator-agent`, `iam-agent`), Sonnet for generation + diagnosis workers; reviewed by a multi-AI panel ([#62](https://github.com/Atom-oh/oh-my-cloud-skills/pull/62))
- **reactive-presentation token economy** — lean SKILL.md/CLAUDE.md (progressive disclosure) + a single accurate SECTION INDEX with spanning-context guidance for the 25K reference docs ([#64](https://github.com/Atom-oh/oh-my-cloud-skills/pull/64))
- Bump all plugins and `marketplace.json` to 1.10.0

### Fixed
- `agentcore-creator`: use the real AgentCore MCP tool names (ADR-009) ([#60](https://github.com/Atom-oh/oh-my-cloud-skills/pull/60))

## [1.9.0] - 2026-06-10

### Added
- **reactive-presentation v1.9.0 token design system** — a design-token foundation (type/spacing/radius/shadow/color-role/motion/z), light-default dual-theme scopes with token-backed component primitives, a tokenized `theme.css`, and `design-tokens.css` shipped. PPTX/brand extraction drives the core tokens, and `validate` gains design-lint rules (raw-hex / inline-style / off-scale / raw-rgba / overflow) ([#53](https://github.com/Atom-oh/oh-my-cloud-skills/pull/53))
- **reactive-presentation content-quality layer** — structured speaker-note schema (`NOTE_STRUCTURE` lint), slide-title voice guidance (`TITLE_LENGTH` lint, scoped to content slides), a consolidated "Forbidden AI-slide-tells" section, and a content-review source-omission cross-check ([#54](https://github.com/Atom-oh/oh-my-cloud-skills/pull/54))

### Changed
- Bump all plugins and `marketplace.json` to 1.9.0

## [1.8.0] - 2026-06-10

### Added
- **co-agent consensus pipeline** — autonomous doc→plan→implementation with cross-family multi-model consensus gates. Stage A (P0–P2 plan gate), Stage B (P3 session-gated autonomous TDD implement loop with `scope_guard.py` file-set lock + Stop/PostToolUse hooks), Stage C (P4 final gate on the cumulative scoped diff + P5 report + full-pipeline default + resume). New scripts: `consensus_state.py`, `parse_plan.py`, `scope_guard.py`, `consensus_hooks.py`; `/co-agent:consensus` gains `plan`/`review`/`implement` sub-modes ([#49](https://github.com/Atom-oh/oh-my-cloud-skills/pull/49), [#50](https://github.com/Atom-oh/oh-my-cloud-skills/pull/50), [#51](https://github.com/Atom-oh/oh-my-cloud-skills/pull/51))
- **co-agent Kiro multi-model panel** — mainstay panel opus / kimi-k2.5 / glm-5 (cross-vendor via the Kiro router), `deep` by default ([#52](https://github.com/Atom-oh/oh-my-cloud-skills/pull/52))

### Changed
- Bump all plugins and `marketplace.json` to 1.8.0

## [1.7.2] - 2026-06-09

### Added
- **co-agent consensus mode (Phase 1)** — higher-confidence multi-AI review. `check_citations.py` classifies each finding against the diff (`supported`/`needs-review`/`unsupported`); per-AI model lists with a `deep` profile + `MAX_CALLS=12` cap + round-robin trim + cost matrix; `/co-agent:consensus` review-only command + SKILL Mode 5. Reshaped by a co-agent panel review (cut confidence-voting, persistent logs, autonomous-fix-by-default; `--apply` fix loop deferred to Phase 2) ([#47](https://github.com/Atom-oh/oh-my-cloud-skills/pull/47))
- **Codex plugin support** — `.codex-plugin/plugin.json` for all 6 plugins, `.agents/plugins/marketplace.json` (codex marketplace), and `scripts/test-codex-plugins.py` validator wired into the structure tests
- **AI context files** — `AGENTS.md` (Codex) + `GEMINI.md` (Gemini) distilled from `CLAUDE.md` via `/co-agent:sync-context`
- Bedrock reactive-presentation demo under `docs/static/demos/`

### Changed
- Bump all plugins and `marketplace.json` to 1.7.2

## [1.7.1] - 2026-06-02

### Added
- **co-agent `sync-context`** — distill `CLAUDE.md` into the per-AI context files the panel auto-loads: `AGENTS.md` (Codex, ~32 KiB cap) and `GEMINI.md` (Gemini, kept lean); Kiro reads `CLAUDE.md` directly. Available as Mode 4 and the standalone `/co-agent:sync-context` command. `check_ai_context.py` validates marker, size caps, staleness (`claude-md-sha`), and runs a secret scan; hand-written files (no marker) and `AGENTS.override.md` are protected ([#39](https://github.com/Atom-oh/oh-my-cloud-skills/pull/39), [#41](https://github.com/Atom-oh/oh-my-cloud-skills/pull/41))
- **`/co-agent:configure`** — tune the panel (per-AI `model`, Codex `effort`, `enabled`, `timeout`). Only headless-settable options are exposed (effort is Codex-only — Gemini/Kiro have no headless effort flag); the fan-out reads `co_agent_config.py` so settings are live (a disabled AI is dropped; model/effort flags are injected). Layered config: `co-agent.defaults.json` (committed) <- `.claude/co-agent.local.json` (gitignored) ([#40](https://github.com/Atom-oh/oh-my-cloud-skills/pull/40))
- **Opt-in autosync** — `/co-agent:configure set autosync on` makes the `CLAUDE.md` PostToolUse hook tell Claude to re-run `/co-agent:sync-context` when the generated context files drift stale (default off = reminder only) ([#41](https://github.com/Atom-oh/oh-my-cloud-skills/pull/41))
- co-agent usage guide + Docusaurus docs refresh (overview/installation/skill, sidebar/navbar `kiro-review` -> `co-agent`)

### Changed
- Bump all plugins and `marketplace.json` to 1.7.1

## [1.7.0] - 2026-05-31

### Changed
- **Rename `kiro-review` -> `co-agent`** — reframe as a multi-AI collaboration plugin. Chairs a panel of installed CLIs (Kiro `kiro-cli chat --no-interactive`, Codex `codex exec -s read-only`, Gemini `gemini -p -o text`), fanning the same prompt out in parallel and letting Claude synthesize consensus vs. dissent. Three modes: multi-AI Review (code/arch + Well-Architected -> PASS/REVIEW/FAIL), Decide (decision support when unsure), ADR co-authoring (Nygard format, `/add-adr` integration). Degrades gracefully — no CLI present means Claude answers solo
- Detect the panel by binary presence only (`command -v`); `kiro-cli` authenticates via interactive login **or** `KIRO_API_KEY`, so no env-key pre-gating
- Pass context via STDIN only (never interpolate untrusted repo content into the command line); treat panel output as advisory (prompt-injection boundary); per-CLI `timeout` so one hung CLI can't block synthesis
- Tighten skill triggers to multi-AI intent only (drop generic "code review"/"decide"/"adr" that collided with other skills)
- Bump all plugins and `marketplace.json` to 1.7.0

## [1.6.0] - 2026-05-30

### Added
- **AWS DevOps Agent** integration in `aws-ops-plugin` ops-observability — incident escalation via Agent Spaces, CloudWatch→EventBridge→Lambda→webhook wiring, `aws devopsagent create-backlog-task`, and Kiro-compatible mitigation plans ([#25](https://github.com/Atom-oh/oh-my-cloud-skills/pull/25))
- **AWS Security Agent** integration in `aws-ops-plugin` ops-security-audit — design/code security review, on-demand penetration testing, org requirements, CI/CD API
- Open-source observability reference in ops-observability — OpenTelemetry, Grafana, Loki, Tempo, ClickHouse, VictoriaMetrics/Thanos/Mimir — plus a Version Compatibility section (ClickHouse server ↔ OTel exporter ↔ operator ↔ distro pinning)
- `/add-reference-doc` command and implementation-reference-docs workflow in `project-init` (synced from upstream): init-project Step 4.5, sync-docs Phase 1.5, doc-sync-checker validation
- Opus 4.8 compatibility section in `agentcore-creator` mapping rules and code templates (4.6/4.7 retained as history)

### Changed
- Migrate `agentcore-creator` `opus` alias to `us.anthropic.claude-opus-4-8` (MODEL_MAP + mirrored docs); bump `agentcore-creator-agent` to opus; de-stale "most capable" 4.6/4.7 claims
- Rewrite `kiro-review` Kiro CLI integration for Kiro CLI 2.5.0 — delegate via `kiro-cli chat --no-interactive` (headless) instead of the non-existent `Skill(skill: "kiro-cli:review")`; fix detection with `command -v kiro-cli`; drop over-provisioned `model: opus` pin (inherit parent session)
- Harden `project-init` rsync exclude list so upstream sync no longer clobbers local CLAUDE.md/SKILL.md customizations
- Bump all plugins and `marketplace.json` to 1.6.0

### Fixed
- `kiro-review`: add the missing delegation mechanism (`kiro-cli:review` is a slash command, not a skill); fix adversarial review (`/kiro-cli:adversarial-review`, not `review --adversarial`); guard `git diff | kiro-cli` pipes against empty-diff false PASS and kiro-cli runtime failure
- `pr-autofix`: fix invalid `gh pr reviews` → `gh pr view --json reviews`; fix `&&/||` precedence that ran `npx tsc` with no `package.json`; fix fail-open build verification that hid compiler errors (now keeps stderr visible and blocks commit on failure); update model IDs/Co-Authored-By to Opus 4.8
- Fix wrong Altinity ClickHouse operator Helm repo URL (`docs.altinity.com` → `helm.altinity.com`)

## [1.5.1] - 2026-05-14

### Changed
- Migrate all plugin Bedrock model IDs from Claude 4.0 (`-4-20250514`) to current models (Opus 4.7, Sonnet 4.6, Haiku 4.5) in `agentcore-creator` MODEL_MAP and templates
- Update generated agent code (`convert_plugin_to_agentcore.py`) to include 4.7-compatible defaults (`max_tokens=16000`, adaptive thinking guidance, no `temperature`/`top_p`/`top_k`)
- Update `kiro-power-converter` model examples from `claude-sonnet-4` to `claude-sonnet-4-6`

### Added
- Add Model-Specific Compatibility Notes section to `agentcore-mapping-rules.md` (Opus 4.7 breaking changes, 4.6 deprecations, Haiku 4.5 limitations)
- Add Model Selection Guide table to `agentcore-create/SKILL.md` Phase 2.1 with Bedrock model recommendations per task profile
- Add Recommended Inference Defaults section to `agent-code-templates.md` with 4.7-specific defaults
- Add Subagent Spawn Policy section to `aws-content-plugin/CLAUDE.md` (4.7 compatibility — explicit spawn/skip conditions)

### Fixed
- Fix invalid model ID `anthropic.claude-sonnet-4-6-20250514` in AIOps demo pages (date suffix was Claude 4.0 release date, not 4.6)

## [1.5.0] - 2026-04-29

### Added
- Add iterative refinement (rejection loop) for reactive-presentation quality validation ([#19](https://github.com/Atom-oh/oh-my-cloud-skills/pull/19))
- Add pr-autofix skill to project-init plugin ([#23](https://github.com/Atom-oh/oh-my-cloud-skills/pull/23))

### Fixed
- Fix PPTX theme extraction color palette using luminance-based selection instead of dk/lt slot names (handles inverted dark themes)
- Fix PPTX theme extraction footer misidentification with bottom-20% position filter
- Fix PPTX theme extraction layout background with keyword-based matching and `<p:bgRef>` XML parsing
- Fix PDF export CSS path resolution with dynamic `_resolveCommonPath()` instead of hardcoded `../common/`
- Fix PPTX export missing theme background by extracting colors from `window.__remarpTheme` in block HTML
- Fix TOC export block card selector to support both `<div class="block-card">` and `<a class="block-card">` structures

## [1.4.0] - 2026-04-14

### Added
- Add agentcore-creator plugin with interactive 5-phase workflow for Bedrock AgentCore deployment
- Add project-init plugin with 8 commands for project scaffolding and documentation sync
- Add kiro-review plugin for comprehensive architecture deep review via Kiro CLI
- Add Well-Architected Framework 6-pillar review to aws-ops-plugin (wellarchitected-agent, 100-point scoring) ([#16](https://github.com/Atom-oh/oh-my-cloud-skills/pull/16))
- Add slide-fix skill for Remarp slide issue annotation processing
- Add issue annotation system for Remarp VSCode extension (prompt bar, `<!-- issue: -->` annotations, issue badges in sidebar)
- Add PPTX image export via html2canvas iframe capture
- Add Pandoc-style colon-count nesting for ::: blocks with stack-based block parser
- Add PPTX template extraction with Slide Master metadata, --figma and --stitch design source options
- Add session-context, secret-scan, doc-sync hooks and safety permissions

### Changed
- Simplify issue annotation syntax from `<!-- !issue: -->` to `<!-- issue: -->`
- Replace submit button with /slide-fix guidance toast (remove `claude --print` CLI dependency)

### Fixed
- Fix XSS defense and frontmatter regex in preview.ts
- Fix 3 bugs in stack-based block parser
- Fix canvas editor slide context targeting
- Fix canvas DSL whitespace handling around commas
- Fix regex group indices in _group_p_with_list and NameError in compile_preset_to_js
- Restore kiro-review SessionStart hook and fix converter quote escaping

## [1.2.5] - 2026-04-06

### Added
- Add README.md to README.ko.md auto-translate hook
- Add live diagram demos to documentation site ([#11](https://github.com/Atom-oh/oh-my-cloud-skills/pull/11))
- Add detailed skill guides with 8 demo pages ([#9](https://github.com/Atom-oh/oh-my-cloud-skills/pull/9))

### Fixed
- Fix table th/td font-size to inherit from parent table element
- Fix fragment wrappers crossing column boundaries and heading-group spacing
- Fix :::click blocks not working when nested inside :::left/:::right columns

## [1.2.3] - 2026-03-20

### Added
- Add Canvas complexity gate in content-review-agent
- Add HTML Architecture pattern and STOP gate in reactive-presentation SKILL.md
- Add interactive slide patterns guide (interactive-patterns-guide.md)

### Changed
- Strengthen canvas vs HTML selection guidance in agent and SKILL.md decision guides
- Fix monitoring/dashboard mapping from canvas to html+script

### Fixed
- Fix canvas overuse -- agent no longer defaults all diagrams to :::canvas

## [1.2.2] - 2026-03-15

### Added
- Add orthogonal arrow routing to Canvas DSL
- Add data visualization design guide for reactive-presentation
- Add visual editor, canvas editor, and CSS editor to Remarp VSCode extension
- Add :::prompt block support and per-block export buttons
- Add AIOps 90-minute presentation demo

### Changed
- Enhance plugin skills with hooks, references, and improved patterns
- Migrate plugins to latest Claude Code format with hooks, validation, and token optimization

### Fixed
- Fix blocks config bug in multi-block presentations

## [1.2.1] - 2026-03-05

### Added
- Add Remarp VSCode extension completions and preview improvements
- Add Remarp-first workflow documentation

### Changed
- Enhance canvas animation prompts, PPTX theme extractor, and kiro conversion rules
- Update plugin CLAUDE.md keyword routing and team workflow docs
- Remove hardcoded model field from agent frontmatter

### Fixed
- Strip 'Block N:' prefix from slide titles in converter
- Correct `../common/` to `./common/` asset paths in remarp_to_slides.py
- Fix 3 rendering bugs in remarp_to_slides.py converter

## [1.1.0] - 2026-03-03

### Added
- Add kiro-power-converter plugin for Claude Code to Kiro Power conversion
- Add Docusaurus documentation site with GitHub Pages deployment
- Add i18n support (ko default, en placeholder)
- Add Remarp VSCode extension for syntax highlighting and preview
- Add audience frontmatter field and strengthen agent planning questions

### Changed
- Replace cloudwatch-agent with observability-agent, add analytics-agent
- Make Remarp the default content authoring format for presentations

### Fixed
- Fix PPTX theme extraction with Slide Master layout details

## [1.0.0] - 2026-02-26

### Added
- Initial release
- Add aws-content-plugin: presentation, architecture diagram, animated diagram, document, gitbook, workshop agents
- Add aws-ops-plugin: EKS, network, IAM, observability, storage, database, cost, analytics, ops-coordinator agents
- Add reactive-presentation skill with Canvas animations, quizzes, and keyboard navigation
- Add content review quality gate (100-point scale)
- Add PPTX/PDF theme extraction
- Add AWS Architecture Icons integration (4,224 files)
- Add presenter view with speaker notes

[Unreleased]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v3.0.9...HEAD
[3.0.9]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v3.0.8...v3.0.9
[3.0.8]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v3.0.7...v3.0.8
[3.0.7]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v3.0.6...v3.0.7
[3.0.6]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v3.0.5...v3.0.6
[3.0.5]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v3.0.4...v3.0.5
[3.0.4]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v3.0.3...v3.0.4
[3.0.3]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v3.0.0...v3.0.3
[3.0.0]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v2.0.0...v3.0.0
[2.0.0]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.17.0...v2.0.0
[1.17.0]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.16.0...v1.17.0
[1.16.0]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.15.0...v1.16.0
[1.15.0]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.14.1...v1.15.0
[1.14.1]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.14.0...v1.14.1
[1.14.0]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.13.0...v1.14.0
[1.13.0]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.12.1...v1.13.0
[1.12.1]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.12.0...v1.12.1
[1.12.0]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.11.0...v1.12.0
[1.11.0]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.10.0...v1.11.0
[1.10.0]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.9.0...v1.10.0
[1.9.0]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.8.0...v1.9.0
[1.8.0]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.7.2...v1.8.0
[1.7.2]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.7.1...v1.7.2
[1.7.1]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.7.0...v1.7.1
[1.7.0]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.6.0...v1.7.0
[1.6.0]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.5.1...v1.6.0
[1.5.1]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.5.0...v1.5.1
[1.5.0]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.4.0...v1.5.0
[1.4.0]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.2.5...v1.4.0
[1.2.5]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.2.3...v1.2.5
[1.2.3]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.2.2...v1.2.3
[1.2.2]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.2.1...v1.2.2
[1.2.1]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.1.0...v1.2.1
[1.1.0]: https://github.com/Atom-oh/oh-my-cloud-skills/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/Atom-oh/oh-my-cloud-skills/releases/tag/v1.0.0
