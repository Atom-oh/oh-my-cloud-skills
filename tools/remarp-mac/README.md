# Slidory (remarp for Mac)

The app is shown as **Slidory**. Everything that identifies it keeps the name `remarp`: the
`remarp.app` file and executable, the bundle identifier `studio.reactive.presenter`, the `remarp://`
sign-in callback, release tags and update feeds, storage folders, settings, the server API and the CLI.
`app/Info.plist` keeps `remarp` as the unlocalized name and `app/Resources/{en,ko}.lproj/InfoPlist.strings`
supplies Slidory: macOS applies a localized name only while the file name matches the unlocalized one.
Do not rename the bundle or change `CFBundleName`/`CFBundleDisplayName` in `Info.plist`; a user who
renames `remarp.app` sees their own file name. The sections below use `remarp` for both.

A native macOS app for checking, lightly editing and presenting Remarp decks. Presenting is the
main job, like PowerPoint's normal view and presenter view working together.

The window has a sidebar of slide thumbnails, the slide on a stage at its own aspect ratio,
speaker notes under it, and an editing inspector on the right that stays collapsed until you
need it. It uses system fonts and colours and follows light and dark appearance.

The end-user guide, organized by task, is
[Remarp for Mac user guide](../../doc-sites/docs/remarp-guide/mac-app.md). This file also records
behavior details, build, packaging and release procedures.

## 0.3.25 (27) release notes

The app is now shown as **Slidory**, with a new presentation-screen-and-pointer icon. The `remarp.app`
file name, bundle identifier, update feeds, stored data, server API and CLI names are unchanged, so an
installed copy updates in place.

## 0.3.24 (26) release notes

On the home 발표자료 tab every publication row has its own 발표 button, so starting a talk takes one
click. The star button keeps a publication under 즐겨찾기 and the last five presented in the app are
listed under 최근 발표, both at the top of the 전체 tab. These are kept on this Mac for each account
as hashes of catalog addresses, and a row appears only while the current catalog lists it.

내 게시본 관리 has a 비공개 filter that lists only your own private publications.

## 0.3.23 (25) release notes

A published deck that contains dot files or dot folders, such as the `.gitignore` the publish CLI
uploads, opens again with 가져와서 열기 under 홈 ▸ 내 게시본 관리. Before, the app refused the whole deck
with "게시 파일의 경로, 주소 또는 크기를 확인할 수 없습니다." Private, public and customer decks were
affected, and so were playback from Home and customer deck covers. The app leaves those files out of
the download, so a version published from that working copy does not contain them.

## 0.3.22 (24) release notes

비공개로 게시 uploads a new deck that only its owner, the editors the owner added and admins can open.
Check it with 가져와서 열기 under 홈 ▸ 내 게시본 관리, then choose 공개… to open its address for the
audience picked at the upload. This cannot be undone. A deck that is already public cannot take a
private version: publish the private copy at a new deck path. The box appears only when the
platform supports private decks (Atom-oh/reactive_presentation#99).

슬라이드 숨기기 (재생 menu, a right click in the sidebar, or H) hides a slide or shows it again. The
mark is saved in the deck, and presentations, the phone remote, a published copy and the platform's
PDF skip the slide. A hidden slide's content stays in the published HTML, so delete what must not be
read. HTML not made with Remarp, or built before November 2026, cannot hide slides; the app says why.

## 0.3.21 (23) release notes

Three gaps of 실시간 번역 are closed. Turned off at the moment it opens the microphone, it could leave
the microphone on until Remarp quit; this was rare. After signing out during a presentation it went
on listening until the next finished sentence, or for up to ten minutes of silence; now signing out
or changing the account turns it off at once and the presentation goes on. The connection to Whisper
accepts only the platform's own host and port, and no speech connection follows a redirect.

Opening a PPTX now draws its EMF and WMF pictures, such as tables pasted from Excel and the icons of
embedded files. Their letters stay sharp but cannot be edited. A picture that cannot be drawn
completely, SmartArt and radar charts still show an empty place that the import notice names. Decks
that were already imported do not change: open the PPTX again.

## 0.3.20 (22) release notes

실시간 번역 shows translated captions at the bottom of the slide while people speak. It is off by
default: check the box beside ▶ 발표 시작, or under 앱에서 발표 on the home, before each presentation
that needs it. 자동 (한국어 ↔ 영어) is the default, and Japanese and Chinese can be chosen. It needs
macOS 14.2 or later, a platform sign-in other than the shared demo account, and a network that lets
port 8443 through. The captions come from Amazon Transcribe; they can move to Whisper once the
platform offers it, without an update of the app. See [Live translation](#live-translation) for
where the sound and the text go and what has not been verified on a real Mac.

Opening a PPTX now keeps shapes, connectors, arrowheads, shadows, gradients, SVG pictures, table
styles and bar, line, area, pie and doughnut charts looking like the original. Text and tables stay
editable; charts are pictures. Decks that were already imported do not change: open the PPTX again.
EMF pictures, SmartArt and radar charts still show an empty place that the import notice names.

## 0.3.19 (21) release notes

발표 방식 has a third choice, 창 두 개로 발표. On one display the slide opens in a normal window
named 슬라이드 with the presenter window beside it. In a video call share only the 슬라이드 window:
sharing the whole screen also shows the notes. The default is unchanged, and two displays are used
as before.

Home shows the visible stored covers before it renders a missing one, renders two covers at once and
stores the covers of the remaining rows in the background. The signed-in account's published deck
list and topic folders are also stored on this Mac, so 내 게시본 관리 appears at once.

A server deck presented from Home shows the speaker notes its published pages carry, in the
presenter window and on a paired phone. A deck published from a Markdown working copy carries
none.

In the presenter window, type a slide number and press Enter, or pick a slide in the next-slide
preview, to move the audience screen and the phone.

A deck opened by URL that Remarp did not build can be copied with its design through 파일 ▸ 편집
가능한 사본 만들기…; see [Copying a URL deck to edit it](#copying-a-url-deck-to-edit-it). Files on
other sites are not fetched.

## 0.3.18 (20) release notes

With one display, 발표 시작 now fills the screen with the slide. A hint shows the keys for five
seconds: Esc ends the presentation and P opens the presenter view; press P again for the slide.
A mirrored display also starts with the slide alone, and P only shows a short message there so
the notes stay off the shared picture. Projectors that mirror only each other now count as the
second display and receive the slide.

게시 now scores the deck before the final confirmation. The confirmation shows the score and up
to four findings with slide numbers, such as empty slides, dense text, missing speaker notes,
broken images or exposed keys. Matched sensitive values are masked. The score never blocks
publishing; see [Pre-publish check](#pre-publish-check).

Home keeps public covers and the public catalog on this Mac, so they appear sooner after a
relaunch while Remarp checks for changes. It also keeps your 내 초안 list, customer catalogs and
customer covers, separately for each account. These appear only after your sign-in is restored
for that account. Signing out or signing in with another account removes them. Customer
catalogs load up to four at a time.

In 고객 관리…, creating a path or resetting a password now starts with a password you type
(at least eight characters). Choose 자동 생성 to have the server generate one.

Closing the phone QR panel keeps the relay or local Wi-Fi link, even before the first scan.
Click the toolbar status to reopen it, or choose 리모컨 끄기 to disconnect. Signing in or
cancelling sign-in keeps local Wi-Fi pairings. Account changes still end relay links.

The editor keeps its sidebar choice, and Home returns to the tab and row you opened from.
Clicking a gallery group heading only folds or unfolds it. A selection in another group and a
paired phone stay as they are.

## 0.3.17 (19) release notes

Home uses the full window for the catalog. Public topics are available before sign-in.
Sign in to see permitted customers and your private drafts alongside published decks.
The slide sidebar returns in the editor.
Click a heading or its arrow to collapse or expand it. The sidebar remembers these choices
for each account after you quit and reopen the app. Select a cover and press Return to open
a working copy.

Open remarp ▸ 고객 설정… to check customer routes and view passwords when permitted.
Administrators can also open 고객 관리… on Home, create a customer path or reset a password.
The native panel shows a generated password for copying and requests acknowledgment when
it cannot be retrieved again.

Click 휴대폰 연결 next to ▶ in the editor or on a selected server deck. Sign in on the Mac
for the default internet relay, then scan the QR code on the phone. Press ▶ to share the
presentation and notes with the paired phone. For local Wi-Fi use 재생 ▸ 휴대폰 연결
(같은 네트워크)…. You can still start with ▶ and connect later.

## 0.3.16 (18) release notes

Select a server deck on Home to preview its cover. Click 열기 or press Return to edit a
local copy. Save your speaker notes and press ▶ in the editor to present with those notes.
Opening the same published version again resumes your saved copy. To present the published
slides directly, choose 앱에서 발표 on Home.

Customer covers, opening and playback use your signed-in account’s read access. Local edits
stay on this Mac until you explicitly publish a supported working copy. Private speaker
note overrides stay on this Mac.

## 0.3.15 (17) release notes

Sign in, select a deck in 서버 발표자료 and click ▶ 발표 시작 (⌥⌘P) or 앱에서 발표 (⌥⌘Return) to present it
directly from Home. Customer decks use the viewer’s authentication page. Esc returns to the
selected preview. Return still opens the deck in your browser.

Remarp now creates the audience window on the selected display. If bringing it forward fails,
Remarp replaces the window while keeping the current slide and blackout state. Mirroring
suppresses the presenter window to keep speaker notes private.

## 0.3.14 (16) release notes

Remarp checks the audience window after presentation starts, when you return to the app,
and when macOS changes Spaces. If the window has disappeared, Remarp brings it forward
on the selected display and checks once more after the first recovery attempt. Switch back
to Remarp with ⌘Tab to trigger the check.

## 0.3.13 (15) release notes

Sign in on Home to browse public and customer decks you can view in the 서버 발표자료
sidebar. Click a cover or title to preview the first slide. Choose 고객 인증… when a customer
preview requires authentication. Click 웹에서 열기 or press Return to open the selected deck
in your browser.

The preview includes shortcuts to 최근 항목 and 내 서버 발표자료. File, folder and URL actions
stay in view in narrow windows. Previews and recent working copies show 만든 사람 when the
document provides author metadata.

## 0.3.12 (14) release notes

Home and the phone remote share a light Astryx palette. On Home, 파일·HTML 가져오기… is the
primary action. A pale blue row shows each selection, and a blue edge marks the focused list.
Neutral badges keep folder counts and audience labels easy to scan. Errors and 삭제… use red.

On the phone, the current step stands out from upcoming cues. A paused timer turns amber,
and keyboard focus has a blue outline. If the connection drops, a banner appears and controls
are disabled. The timer and blackout button keep their last known state colors.

## 0.3.11 (13) release notes

Organize your published decks on Home. Under 내 서버 발표자료, click a heading to select it.
Double-click it, click its arrow or use the left and right keys to fold or expand 전체 공개 (미분류 and public topics) and 고객 전용
(one folder per customer). Counts reflect the current search. Searching by folder, title,
address or customer reveals matching rows. Clearing the search restores the folded groups.

For a title or address search within a single topic, 미분류 or customer, choose 이 폴더에서 검색
in that folder’s context menu or VoiceOver actions. 검색 범위 shows the audience and folder.
범위 해제 keeps the query and returns to the previous audience filter. A change of account,
permissions or folder identity clears both the scope and query.

Use 새 주제 폴더… to create an empty public topic. Drag an owned public deck onto a different
topic or 미분류, or choose 폴더로 이동… from the context menu or VoiceOver actions
(Shift-Command-M with the deck selected). Check the source and destination, then choose
이동 or 취소. Moving changes only the public listing. The shared URL, audience, published
version, original and working copies stay the same. Customer decks stay with their customer.
Home shows owned decks as soon as the workspace responds. Only publishers and administrators
request folders. Accounts without folder access and servers with unavailable folders use the flat list.
After a conflict, check the refreshed listing before choosing again.

## 0.3.10 (12) release notes

Delete one of your own published decks from the home: 삭제… under 내 서버 발표자료, or the row's
context menu. The confirmation names its title, full address, audience and version and says that
the deletion cannot be undone and the address cannot be published again; the original file and
working copies on this Mac stay. 취소 is the default, also for Return and Escape. The app deletes
only the version it showed (`baseRev`): a version published meanwhile stops the deletion and asks
again. The DELETE and the cleanup are each sent once (a 401 refreshes the sign-in and stops).
Only a server error or a connection lost or timed out after sending is checked again, and a deck
then found deleted gets one cleanup-only request. Publishing again at a deleted address asks for a
new path. See [Deleting a published deck](#deleting-a-published-deck).

## 0.3.9 (11) release notes

PPTX and PDF imports now become an HTML v1 working copy directly instead of a Markdown draft,
with the original document only read. PPTX keeps text, shapes, tables and embedded pictures at
their slide coordinates and its speaker notes in the working copy; a PDF page is one image at its
shown size, and its extracted text stays private in the working copy. 재생 ▸ Claude로 발표 보완…
(also in the status bar) asks Claude, through the Claude Code CLI or the official Anthropic Python
client with an explicit `ANTHROPIC_API_KEY`, for Korean speaker notes and phone keyword cards for
the current slide or the whole deck of an HTML working copy. Each request sends at most 300
characters of the title, 12,000 of the text and 8,000 of the notes, and the dialog lists the slides
that will be shortened. You review each slide before applying it; applied notes and cards stay on this Mac for that working copy, show in the notes pane, the
presenter window and as step-by-step phone cards, and can be reverted with 원래 노트로. The AI
suggestion and animation buttons of the inspector now apply to Markdown decks only. See
[Claude presentation assistance](#claude-presentation-assistance).

## 0.3.8 (10) release notes

The AI suggestion and animation requests find the Claude, Codex or Kiro CLI on their own, also
when the app is opened from Finder: `~/.local/bin`, Homebrew, the earlier `~/.claude/local/claude`,
npm's global folder and nvm's node versions (newest first). A missing CLI asks for its file and
continues the same request; AI 설정 now shows each provider's executable, can return to automatic
discovery and keeps edits until 저장 (Escape cancels). An npm-installed CLI finds `node` beside it,
in Homebrew or in the newest nvm version that has it. A Claude CLI that is not signed in gets a Korean sign-in message instead of a generic
failure. See [Editing](#editing).

## 0.3.7 (9) release notes

Rename from the home or 파일 ▸ 이름 변경…: a working copy's name changes on this Mac only, and
its original file keeps its name and place; a published deck's title changes on the platform,
with its address, audience, folder and versions kept. 파일 ▸ 내 발표자료 now brings the home's
own server list forward to open a deck from, instead of a separate chooser. See
[Renaming](#renaming).

## 0.3.6 (8) release notes

With no deck open, the window shows a home. Import a file, HTML page or folder, open a URL, or
reopen a recent working copy or address. Signed in, the home also lists your own published decks
to open, and publishes a working copy through the usual confirmation. 파일 ▸ 홈으로 (⇧⌘H) returns to
it after saving your edits. See [Home](#home).

## 0.3.5 (7) release notes

Sign in once after upgrading. This version uses a Secure Enclave key on this Mac to restore a
session for up to 30 days without a login Keychain or biometric prompt. The owner-only directory
restricts access by other macOS accounts. A process running as the same user may read the file
and use the device key to recover the session. This is the tradeoff for unattended restoration
across app updates. See [Platform sign-in](#platform-sign-in) for legacy item cleanup.

## What it opens

- A Remarp Markdown file (`.md`, `.remarp.md`) or a block project folder.
- PDF or PPTX files, including URLs ending in those extensions. Import creates a separate
  HTML v1 working copy directly, with the original document left in place. Open the preview
  and check the import notice before presenting or publishing.
  - PPTX places text, shapes, tables and embedded pictures at their slide coordinates.
    Preset and freeform shapes, connectors with arrowheads, gradients, outer shadows, table
    styles, numbering and letter spacing follow the original. Bar, line, area, pie and doughnut
    charts are drawn from the values stored in the file; their letters are part of the drawing
    and cannot be edited. SVG pictures are rebuilt from a list of static drawing elements, so
    scripts and outside references never reach the working copy. Fonts and less common effects
    can look different. EMF and WMF pictures are redrawn from their drawing records: lines,
    shapes and letters as SVG, bitmaps as PNG. Their letters cannot be edited. Such a picture is
    drawn whole or not at all: one that is damaged, too large or uses a record the app does not
    draw is treated like linked images, other charts and SmartArt, which are not converted. A
    dashed box keeps their place, and the import notice names the kind and the slides.
    Speaker notes stay in the working copy. A slide hidden in PowerPoint stays hidden (see "Hiding
    slides"). A picture keeps its author's alternative text; one
    marked decorative gets an empty one. A picture used many times is stored and counted against
    the size limits once.
  - PDFKit draws each page as one image, preserving its proportions. Individual letters and
    shapes in the image cannot be edited. The image's alternative text is the page number
    ("PDF 1페이지"), never its text. Extracted text, when available, stays in the private
    working copy for optional presentation assistance. Scanned pages may have no text.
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
  hidden or restyled. Windows under 640 points tall use the lower quarter-height threshold.
  That change or a block sized by the window (`vh`) near the threshold can make the audience screen
  count different blocks. The slide list keeps the probe's count, so titles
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
every other node byte for byte as written, or the save is refused. 편집 가능한 사본 만들기
still makes a Markdown draft of these pages. A URL deck is edited through a copy (see "Copying a
URL deck to edit it").

Limits: text a script replaces only later (after a click, or on a timer that has not fired during
the check) is offered for editing, and the page then shows what its script writes. Slides that a
script builds entirely, and text inside SVG, are read-only. Pages that change the order of their
text nodes at load can leave a repeated text read-only. Text written in `<head>` (which WebKit
moves into the body) is listed as text a script made, and is read-only.

## Home

With no deck open the window shows the home, in the Astryx light theme with native
controls (it stays light when macOS uses dark appearance):

- 파일·HTML 가져오기…, 폴더 가져오기… and URL 열기… open the import panel (files and folders, or
  folders only) and the URL check. Files, folders and links can also be dropped on the window.
- 최근 항목 lists the recent working copies and addresses, the same list as 파일 ▸ 최근 작업본, with a
  모두 / 작업본 / URL filter. Double-click, Return or 열기 reopens one. 게시… opens the chosen working
  copy and then runs 초안 게시: the same destination browser and final confirmation, so nothing is
  published without that confirmation. Addresses cannot be published.
- 발표자료 shows the full-width public catalog before sign-in. 전체 groups public decks first,
  followed by one group per accessible customer. The tabs follow public topic names in Korean
  order, 미분류 and customer paths. Click a gallery header or its arrow to toggle the group once in 전체.
  Each account keeps its disclosure settings across restarts. Select a row to preview its cover.
  Public playback works before sign-in. Opening an editor copy requires platform sign-in.
  Choose 열기 or press Return to open a local working copy. Edit the script in the notes
  pane, save it and press ▶ to present that copy. Opening the same revision from Home checks
  read access again and resumes the existing copy. If several copies share that verified
  source, confirm the most recent one or choose another from 최근 항목. A new published
  revision gets its own copy. Local copies and private scripts stay on this Mac.
  앱에서 발표 (재생 ▸ 선택한 서버 자료를 앱에서 발표, ⌥⌘Return) starts the published slides
  directly. A block index loads its linked slides in order. Closing the preview cancels
  preparation. Esc ends the show and returns to the selected row. The presenter window (P on one
  display) and a paired phone show the speaker notes the published pages carry; the slide itself
  never does. A deck published from a Markdown working copy carries none, and note edits kept on
  this Mac apply only to an opened copy, so open the working copy to present with those.
  Customer previews, opening and direct playback use the signed-in account’s read access.
  After a denial, check access and refresh the list. Failed loads offer 다시 시도.
  Public covers and the last public `catalog.json` are cached on disk under
  `~/Library/Caches/studio.reactive.presenter/` in the owner-only (0700) `HomeCovers/` and
  `HomeCatalog/` folders, one folder or file per platform base, files 0600. On the next launch the stored catalog appears
  at once while Remarp revalidates it with `If-None-Match`, and a public cover is read from disk
  when its row's `updatedAt` is unchanged. A cover is kept for 30 days after its last use, within
  300 covers and 100 MB. A result without an image is retried after an hour. Stored covers appear
  first; at most two others render at once, the selected and visible rows before the rest. When
  those are ready, Remarp stores the covers of the remaining rows in the background, one at a time
  and at most 60 per load, so scrolling and the next launch read them from disk. This also runs
  while another section of the home shows, waits while a presentation or a platform request runs, and
  stops when a cache is nearly full. Opening a deck or signing in keeps public covers. The signed-in
  account's 내 초안 list, own published decks (내 게시본 관리, with topic folders), customer catalogs
  and customer covers are cached separately in `HomeAccounts/`, one 0700 folder per platform base and
  account (named by a hash of the base and the Cognito `sub`), files 0600. They appear only after
  the stored session is restored and reports that same account, then refresh from the server. The
  cache holds lists and first-slide covers (with the deck's author name) only: no draft or deck
  body, token, password or customer password. A stored customer catalog keeps only the row fields
  the home reads. Signing out, another account signing in, or a launch with no session to restore
  removes them; a change of the account's groups removes its customer entries and published deck
  list; a 401 or 403 for the workspace removes the drafts and that list; a 403 for the customer
  directory, or a 401 for any customer list, removes every customer entry, and a 403 or
  404 for one customer removes that customer. Refused
  customers leave the screen at once. Renaming or deleting a customer deck updates its stored row.
  Lists are kept 30 days; customer covers follow the cover rules within 200 covers and 50 MB, and
  at most 200 customer catalogs are kept. Stored published decks show at once, as earlier rows do
  during any refresh, and every change is checked against the server. Customer
  catalogs load up to four at a time.
  Home timings go to the unified log: `log stream --level info --predicate 'subsystem ==
  "studio.reactive.presenter" AND category == "home"'` (also as signposts in Instruments). A cover
  that is not on disk logs the reason, and a replaced catalog request logs `source=cancelled`.
  `covers.visibleReady` is the time from the first visible row to its covers; `covers.visibleDone`
  counts from the start of the load and includes the catalog request.
  The editor's slide thumbnails (`~/Library/Caches/remarp/thumbnails`) are pruned at launch to
  folders used in the last 30 days, at most 400 folders and 500 MB.
  Viewer previews and HTML copies use explicit author metadata in the document head.
  The Markdown front matter author appears in local recents and stays out of the public bundle.
- Filter by 게시본 or 내 초안 to see publications or your private dashboard drafts. Select
  초안 가져오기 to import a draft as editable slides. The dashboard’s single private note becomes
  the first slide’s local speaker note. Return opens the same local edits after the app checks
  the account and revision. A newer server revision gets a separate copy. Signing out closes
  private draft views and hides their recent items. If the account expires mid-edit, reopening
  the same working copy with that account restores the interrupted text and local note.
  Only administrators see 고객 관리…. The customer catalog API requires publisher access
  or administrator status, matching the platform’s customer reader rule.
- 로그인… signs in to the platform, as the remarp menu does. Signed in, 내 게시본 관리 lists your
  own published decks (전체 공개 and 고객 전용) with a search field and an audience filter.
  가져와서 열기 downloads the latest revision and opens it as a working copy.
  파일 ▸ 내 발표자료 and the toolbar's 내 발표자료 bring you to this list (saving and closing the
  open deck first, as 홈으로 does, and signing in if needed) instead of opening a separate chooser.
  The list loads when you sign in while the home shows, and again on 새로고침 and every return to
  the home. It shows its own empty, loading, offline and error states; a failed reload keeps the
  rows it had.
- Signing out, signing in again or switching accounts empties the list at once, and a reply to a
  request made before that is ignored. The home never signs in by itself.

### Renaming

A working copy and a published deck each have a name, and they are renamed separately. The
original file or folder is never renamed or moved.

- A working copy: 이름 변경… under 최근 항목, the row's context menu (secondary click, or VoiceOver
  actions), or 파일 ▸ 이름 변경… for the open deck. The dialog starts with the current name selected;
  이름 변경 applies it and 취소 or Escape leaves it. Only the copy's name changes: the core writes
  it into the copy's `head.json` (field `name`) under the copy's lock and replaces that file
  atomically. The generation, saved edits, the edited mark, publish state and the original file
  (its name, place and bytes) stay. The title an import or a source gives the copy (`title`, for
  example the original file name) is kept apart, so a reload from the original, a save or
  reopening keeps the name. The name is what the recent lists, the window title and a new
  publication use. Unsaved edits and a note being typed stay when the open deck is renamed; it is
  not available while presenting, saving, reloading, writing back, during an AI request or a
  platform request. Names are one line of at most 120 characters. Renaming moves the copy to
  the top of the recent list, as any change does. Addresses (URL rows) cannot be renamed.
- A published deck: 이름 변경… under 내 서버 발표자료 or the row's context menu. It sends
  `PATCH /api/v1/decks/{slug}` with only `{"title": …}` and changes the title the platform lists.
  The address, audience (customer), topic folder, versions and the published files stay, and so
  does the working copy on this Mac. A reply must name the same deck and audience. If the server
  fails after saving (for example 503 `catalog_pending` while it rewrites the public lists), the
  app reads the deck back instead of sending the change again. The change belongs to the account
  that owns the list: signing out or another account signing in while the dialog is open or the
  request runs stops it, and its reply never reaches the other account's list. The list then
  loads again.

### Making a private deck public

A deck published with 비공개로 게시 (see Private publishing below) has the badge 비공개 under 내 게시본
관리. 가져와서 열기 downloads its current version, which is how the owner checks it. 공개… appears only
for a private deck the signed-in account owns, as a button, in the row's context menu and in the
VoiceOver actions. The confirmation names the audience, the full address and the version, and says
that the deck cannot become private again. 취소 is its default, as for a deletion.

공개 sends `POST /api/v1/decks/{slug}/release` with only `{"baseRev": N}`, where `N` is the confirmed
version. A newer version (409) makes nothing public. The server stores the change before it opens the
address and rewrites the lists, and it accepts a repeat, so after a server error or a lost response
the app sends the same request once more. If that fails too, it reads the deck and says whether the
deck is still private or already public with its address and lists unconfirmed. The list and the
catalog then load again.

### Deleting a published deck

삭제… under 내 서버 발표자료 (or the row's context menu and VoiceOver actions) deletes one of your
own published decks from the platform. It is offered only for a deck the signed-in account owns;
a deck you only edit has no 삭제…. Nothing on this Mac is removed: the original file or folder and
every working copy stay, and so do the recent rows.

The confirmation names the deck's title, full address, audience (전체 공개 or 고객 전용 · customer)
and version. It says that the deletion cannot be undone, that everyone who opens the address loses
it, and that the address cannot be published again (the platform keeps the deleted record, so a
new publication needs a new address). 취소 is the default: Return and Escape both cancel, and 삭제
has no key.

After 삭제 the app reads the deck (`GET /api/v1/decks/{slug}`) and stops unless it is still the
signed-in account's own deck with the audience, title and version the confirmation showed. Then it
sends `DELETE /api/v1/decks/{slug}?baseRev=N` with no body, where `N` is the confirmed version;
only 204 is success. The request never falls back to a delete without `baseRev`.

- A newer version published meanwhile (409 `stale_base`, or a different version or title in the
  read before) deletes nothing. The list loads again; only when that new read by the same account
  succeeds and still lists the deck does the confirmation open again, with that new row. A failed
  or replaced read, or a list without the deck, stops with an explanation instead.
- Each request, the DELETE and the cleanup, is sent exactly once. A 401 refreshes the sign-in for
  the next request but sends nothing again: the app says the deck was not deleted and asks the user
  to confirm anew.
- 403, 404, 400 and any other answer in 400–499 are refusals that deleted nothing; they are
  explained in Korean and not retried. A failure before the DELETE went out (such as a token that
  cannot be refreshed) also deleted nothing and says so.
- An unexpected answer (another 2xx or a 3xx) or another transport failure after sending is
  reported as unknown, without a read back or a cleanup.
- Only after the DELETE was sent and answered 5xx, or its connection was lost or timed out, does
  the app read the deck again; a change of account or a cancellation stops instead. If it is gone (404), it sends
  `DELETE /api/v1/decks/{slug}/cleanup?baseRev=N` once, with no body, so the platform finishes
  removing the public address and lists; only its 204 counts as success, and the plain DELETE is
  never sent again. The cleanup has its own path so that a server ignoring the query can never take
  it for a delete. Nothing is resent or replaced by a plain DELETE. Any other answer (401
  included) says the cleanup is unconfirmed, except 409 `not_deleted` (the deck is still live) and
  404, which report the outcome as unknown. A deck still there
  may be one the server is still deleting, so that, like a read that fails, is reported as
  unconfirmed and nothing is sent again.
- The failure alert's title says which it was: 게시본을 삭제하지 않았습니다 (nothing deleted,
  including an account change before the request), 삭제 결과를 확인하지 못했습니다 (unknown), or
  게시본은 삭제했지만 정리를 확인하지 못했습니다.
- One deletion runs at a time, as a platform request: the home's platform actions wait. Signing
  out or another account signing in while the confirmation is open stops before any request; once
  the DELETE was sent, the app says its outcome is unknown and never changes the other account's
  list.

On success the row leaves the list at once, VoiceOver announces it, and the list loads again.
Publishing a working copy again at a deleted address stops before any upload and asks for a new
path, whether it would be a new deck there (409 `slug_taken`) or an update of the remembered one
(404).

File ▸ 홈으로 (⇧⌘H) and the toolbar's 홈 close the open deck and show the home. Unsaved edits and a
note being typed are saved first; if a save fails and you cancel, the deck stays. It is not
available while presenting, while a deck opens, reloads, saves or writes back, during an AI request
or a platform request. Going home keeps the last-deck setting, so the next launch still reopens
that deck, unless you open, publish or rename something on the home, or choose 내 발표자료, while
that reopening is still checking the deck: the home then stays. Below a content width of 760 points, or when the two lists do not fit side by side,
the home stacks its actions and lists and scrolls; it never widens the window. While a platform
request (a download or a publish) or an open runs, the home's import, open and publish buttons
wait.

### Pre-publish check

Publishing scores the working copy's `public/` folder, which is the folder whose files are
uploaded. The check starts in the background as soon as you choose 게시, while the destination
sheet is open, and runs beside the app's other core calls. If it is still running after you
choose a destination, the status bar shows 게시 전 자동 점검 중… with its elapsed seconds and its
usual limit, 보통 최대 35초 (the browser check's 15 seconds plus the static check's 20), until it
ends. That is not a hard end-to-end deadline: reading the folder's digest around the check, and
the one re-check below, come on top of it. The result is
used only for the files it read: the folder's digest (every path and content hash, through the
upload snapshot's own walk) is taken before and after the check and compared with the upload
snapshot. If the folder changed, the check runs once more; if it still differs, the card
reports the check as not run instead of showing a score for other files. The confirmation's text then starts with
`게시 전 자동 점검 N점 (등급) · 경고 M건` (`… · 위험 K건 · 경고 M건` when a critical finding exists), after the speaker-notes exposure warning when that applies. A card above the address shows the score and up to four
findings with their slide numbers. A critical finding turns the confirmation into a critical alert.
The score never changes the confirmation's title or buttons, and it never blocks publishing.
If the check fails, takes longer than 20 seconds or Python is missing, the card says 게시 전 자동 점검을 실행하지
못했습니다 with one fixed reason (제한 시간, Python, 폴더, 점검 도중 오류, 점검 결과를 읽지 못함 for
a malformed reply, or 파일이 바뀜 when the folder kept changing), never the error's own text, and
you can publish as before.

First the app opens `index.html` from the core's loopback server in a hidden 1280×720 browser
window (`PublishRender`), as a viewer's browser would: no native message handler, no stored
data, navigation kept inside the deck's folder. After the page loads and settles it walks every
slide through the deck's own runtime (`deck.showSlide`) or the app's adapter for other HTML
decks (`compat.js`, which also listed the draft's slides), and counts a slide as shown when it
has a nonzero box and text or media in it that overlaps the viewport, is `visibility: visible`
and has no fully transparent (`opacity: 0`) ancestor. This is a geometry and style reading, not
pixel analysis: content clipped by an ancestor or drawn in the page's own colors still counts.
Running fades are finished before each reading, since WebKit holds them in an unpainted window
and they would read as transparent; a `.fragment` waiting for its click is not counted as
transparent. A page with no runtime scrolls each `.slide` element into view (one left of or
above the page stays out of it), or counts itself as one screen; a compiler index of block
pages is measured block by block. It also counts uncaught script errors and rejected promises
and, by slide, images that loaded but do not decode, as numbers only, never their text. A page
that does not load, leaves its folder or does not finish within 15 seconds is not measured.
Like a viewer's browser, this window fetches the remote scripts, images and fonts the deck
names, before you confirm publishing. The pause after each slide shrinks with the deck's size,
so a deck of several hundred slides is still walked within the limit.

The check (`app/publish_check.py`, run as `compile.py publish-check` through the core's
`publish_check` op) uses only the Python standard library and weighs that measurement with
its own static reading. It does not use the network or call an AI model. It reads the bundle's HTML
pages (outside `common/` and `_fw/`), the other text files (`.js`, `.json`, `.css` and the like,
the framework folders `common/` and `_fw/` included) for secrets and AWS account IDs, and the
slide titles and speaker notes the app holds. Personal data (phone, email, resident number,
password, private IP) is looked for in the page text and the published notes only, not inside
scripts or data files, where libraries carry author emails and sample addresses. The app's notes include private note edits made on this Mac. The authored
notes are scanned for sensitive data only when they ship inside the bundle, which is the same
case the confirmation warns about. This is not the content-review-agent gate. It cannot judge
accuracy, terminology, language or message clarity, and its text-density rules estimate
overflow from character counts.

Slides hidden with 슬라이드 숨기기 are listed on the card, because their content is published with the
page. The note costs no points.

Slides are the outermost elements with the class `slide` (Remarp builds and format v1). Text
inside a slide that is `hidden`, such as Remarp's `.rp-detail-store` detail bodies, is not
counted (speaker notes under it still count, since they ship with the page); a slide's own `hidden` is ignored because decks hide the slides they do not show. A
page without slide elements uses the slide texts the app found, but only when `index.html` shows
something without scripts. If neither exists, the structure and text checks are reported as not
measured and earn no points.

Before anything else the check asks whether a viewer would see a deck at all. These are critical
findings that hold the score at 30 or less:

- `index.html` is missing, or shows no text, image, canvas, SVG or media and loads no script
  (빈 화면). The editor's own slide texts never stand in for a blank page.
- Half or more of the slides are empty (대부분 빈 슬라이드).
- A local `<script src>` or `<link rel="stylesheet">` that is not in the bundle (없는 스크립트,
  없는 스타일시트), or a local script that is there but empty or only whitespace (빈 스크립트
  파일). Without the framework scripts a Remarp deck shows no slide. The app's own
  build copies every referenced file into `public/` and refuses one that is missing, so this
  finds bundles changed by hand. A site-root path (`/…`) is a warning, since it depends on where
  the platform serves the deck. An empty local stylesheet (빈 스타일시트 파일) is a warning that
  keeps the deck from 양호, not a critical finding: when it blanks the screen or hides slides,
  the browser check below already holds the score at 30. Note that the browser check counts
  slides that are laid out, not slides laid out correctly; with the deck's stylesheets emptied,
  slides can stack on one page and still count as shown.
- The browser showed no slide (브라우저 화면에 슬라이드 없음), or fewer than half of the slides
  expected (표시되지 않는 슬라이드). Expected is the larger of the runtime's slide count and the
  app's. Some, but not that many, missing is a warning that keeps the deck from 양호.

A start page that draws everything from a script cannot be judged statically: it is a warning,
and the structure and text categories earn no points. A start page too large to read
(`entry_unscanned`) earns no structure, text, image or finishing points and never borrows the
app's slides; neither does a page without scripts whose own text is under a fifth of the app's
slide text (a lone `Loading…`). A browser check that did not run (`render_unmeasured`, with a
fixed reason: 제한 시간 or 불러오지 못함) is a warning, marks the result partial and holds the
score at 84: it is never counted as passed. An uncaught script error is a warning that also
keeps the deck from 양호.

| Category (points) | Findings |
|---|---|
| 구성 (20) | empty slide (no text and no image, canvas, SVG or media), slide without an `h1`–`h3` title, fewer than 3 slides, average under 40 characters per slide with no images |
| 텍스트 분량 (20) | over 450 or over 800 characters shown at once, more than 10 list items. Code counts half, and only the largest tab panel (`.tab-content`, `.tab-panel`, `.tab-pane`, `role="tabpanel"`; panes inside a Bootstrap-style `.tab-content` are separate) counts |
| 발표자 노트 (15) | slide without notes, notes under 20 characters (v1 `<aside class="notes">` included) |
| 이미지·리소스 (15) | critical: missing or empty script or stylesheet (above). Warning: image missing from the bundle, with an empty or absent `src`, or that does not decode (an empty file, a header that is not the format's, PNG pixels that do not inflate to the stated size, a JPEG without a frame or end marker; the browser's images it could not show cover other formats and inline data). Each slide with a broken image counts once, from the files or the browser; when the browser's slide count differs from this check's, the larger of the two counts stands (inline `background: url(…)` and the deck's own stylesheets included), remote image, site-root path (`/img/…`, which breaks under the deck's own address), image without `alt` (an empty `alt` is decorative and allowed), image over 5 MB, bundle over 60 MB |
| 민감 정보 (20) | critical: AWS access or secret key, private key block, GitHub, Slack or AI API token, password value. Warning: resident registration number, phone number, email, private IPv4 address (CIDR notation excluded), AWS account ID in an ARN. A text file over 4 MB (or past 48 MB in total), or one not reached within 8 seconds, is not scanned, and then the whole category earns no points |
| 마무리 (10) | `TODO`, `TBD`, `FIXME`, `XXX`, lorem ipsum and Korean input placeholders outside code. Titles over 60 characters |

Keys are found next to Korean text (`…키입니다`) and across inline tags (`AKIA…<b>…</b>`), not
across separate blocks. Documentation examples are not findings: `AKIA…EXAMPLE` keys, values with `xxx` or ending in `XXXX`, `example.com` and similar
domains, `YOUR_…` and `<…>` values, `${…}`, `$NAME`, path and URL password references, length
rules such as `Password: 12-16`,
`123456789012`-style example accounts, and phone numbers that contain `0000` or `1234`, end in
`5678` or repeat one digit seven times. Findings show a masked shape (for example `AKIA…(20자)`,
`h***@•••.kr`, `010-****-**26`, `10.*.*.*`, and only the length for passwords and tokens, such
as `•••…(9자)`) and never the matched value. A file name that could carry a value (a long or
mixed letter-and-digit run, six digits in a row, a key, phone or email shape, or characters
outside plain ASCII) is shown as 이름을 가린 파일(.js). As a last step, any finding that still
repeats eight characters of a matched value (or a whole shorter value) is replaced by a sentence
that names only its category. The same value found again is counted once, with up to three of
the files it was found in.

Scoring is fixed so the same folder always gets the same score:

- A per-slide rule costs `weight × min(1, 0.15 + 2 × share of slides)`. The per-slide rules
  are empty slides, missing titles, text density, list items, missing or short notes, images
  without `alt`, placeholders and long titles.
- Any other warning costs a quarter of its category's weight. Informational notes cost nothing.
- A critical finding sets its category to 0.
- A category that could not be measured earns no points: the total is never scaled up to hide it.
  With the app, notes are always measured; a folder checked on its own (`python3
  app/publish_check.py <folder>`, without the app's notes or browser measurement) stays below 85.
- The bands are 양호 at 85 or more, 검토 권장 at 70–84 and 수정 권장 below 70. Any critical
  finding makes the grade 위험 whatever the score.
- The score stops at 84 when less than 70% of the weight was measured, when any category is at
  40% of its weight or less, when the browser check did not run, or when the deck has an empty
  slide, a broken image, placeholder text, a script error, a slide the browser does not show, a
  resident registration number, fewer than 3 slides or almost no content. So a clean
  total cannot hide one wiped-out category.
- The score stops at 69 when any finding is critical, or when what a viewer sees failing (empty
  slides, overflowing text or too many list items, broken images) alone takes a category to 20%
  of its weight or less. Missing titles or `alt` text cost points but do not trigger this cap.
- The tightest of these limits is listed first; the card shows it.
- The score stops at 30 when the deck renders blank or broken (the list above).

## Present from a URL

URL 열기 (⇧⌘O, the toolbar or the home) presents a deck that was built with the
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

### Copying a URL deck to edit it

For a deck not made with Remarp, 파일 ▸ 편집 가능한 사본 만들기… shows the source address and
the notice "다른 사람의 자료일 수 있습니다. 저작권과 공유 범위를 확인하고, 게시할 때는 원작자
표기와 허락을 받으세요." It then offers two ways:

- 원본 디자인 그대로 편집 (권장) downloads the page again with the URL check's limits. It also
  downloads the files the page uses from its own origin: images, styles, scripts and fonts.
  It follows `url()` and `@import` (also the `@import "x.css"` form) through stylesheets that
  import stylesheets. The files keep their relative paths in a private staging folder
  (`<library>/.url-imports/<id>`, mode 0700). The page is then staged like an imported HTML
  file (see "HTML pages not made with Remarp"). Its static text is edited in place (kind
  `html`). A deck whose script draws the slides opens for presenting only, with the reason.
- 글자만 Markdown 초안으로 keeps the earlier conversion. It copies text and images into a new
  Markdown draft, and the theme, layout and animation are lost.

The app does the downloads with URLSession. The core decides what to fetch, refuses unsafe
paths and enforces the caps: 20 MB a file, 400 files and 200 MB in all. One file over a cap
stops the import, and no working copy is left behind. The app never fetches files on other
sites (CSS, scripts, images, web fonts), and it does not follow a redirect to another site.
The result notice counts them as "원격 리소스 N개는 가져오지 않았습니다". It counts separately
the root-relative or `../` paths outside the page's folder, and the files that failed to
download, with their status. Those references stay in the
markup, as do files behind more than 8 levels of references. The content security policy is
unchanged, so the copy stays offline.

The page's own scripts run on this Mac, and the dialog says so. Each fetched copy therefore gets
its own loopback server (`server::address`). Another port is another origin, so the page cannot
read the storage or files of other working copies. The shared server refuses fetched copies, also
while the app is still looking for their slides. The copy's server repeats the page's policy as a
response header, which covers a script placed before `<head>`. Navigation and form posts outside
the deck's folder are cancelled, as for every deck.

The working copy records where it came from: `origin_url`, `fetched_at`, the response's `ETag`
and `Last-Modified`, and the SHA-256 of the page. It has no original file, so 원본 HTML에 쓰기
is hidden and 원본에서 새로고침 explains that the page is not downloaded again. 초안 게시 shows
the source address and the notice, and it never preselects a public destination for such a copy.

## Editing

Select a slide and open the inspector (Edit, ⌥⌘I) to change its source, its speaker notes
and the body text size for the slide or the whole deck. ⌘S saves; changing slides, importing
or quitting saves first. For a Markdown deck the inspector also asks a Claude, Codex or Kiro CLI
for a revision of the body or the notes and shows it for review before applying it. The app looks for `claude`,
`codex` or `kiro-cli` again on every request, without starting a shell or reading shell
profiles, so it works when opened from Finder. A saved file that can still be run comes first;
otherwise it tries, in order, `~/.local/bin`, (Codex) `~/.codex/packages/standalone/current/bin`,
`/opt/homebrew/bin`, `/usr/local/bin`, (Claude) the earlier installer's `~/.claude/local/claude`,
`~/.npm-global/bin`, each `~/.nvm/versions/node/vX.Y.Z/bin` from the newest version down (all
entries are read and compared as numbers; other names are skipped), then the absolute folders of
the app's own PATH. A link such as `~/.local/bin/claude` is kept as the
link, so an update that replaces its target is picked up. If it cannot find the selected CLI,
choose its executable to continue the current request (the picker opens in the usual install
folder), or cancel to stop. In remarp ▸ AI 설정… or the inspector's 설정…, select a provider to
see its executable, choose a file (직접 선택…), return to automatic discovery (자동으로 되돌리기) or
set an optional model. Save with 저장 (Return); 취소 (Escape) discards the edits. If a saved file becomes unavailable, the app falls back to
automatic discovery and shows this in AI 설정.

The CLI runs with its own PATH: the folder of the executable and of each link it goes through,
the app's PATH, Homebrew, the newest nvm `bin` folder that holds `node` (an older version when a
newer one has none), then the system folders. An npm install (`#!/usr/bin/env node`) therefore finds `node` beside it, in Homebrew or
under nvm; a native CLI needs none. Python helpers keep the app's PATH. When Claude fails because
it is not signed in, the app says so in Korean and asks you to run `claude` in Terminal to sign
in; the CLI's own output is not shown. Node installed only through volta, asdf or a custom
`NVM_DIR` is not found.

애니메이션… picks a technique (reveal order, canvas steps, a
line-art scene, a sketch diagram, a SMIL flow, or the CLI's choice) and sends the CLI that
technique's authoring rules from the plugin references; it shows the new body and any revised
notes, with their `↓` marks, for review one after the other. Claude Code로 넘기기 in the same
dialog copies a request for `/slide-fix` that names the original file, because edits made in
the app stay in its working copy. Decks opened for presenting only cannot be edited.

### Hiding slides

재생 ▸ 슬라이드 숨기기, a right click on a slide in the sidebar, or H on the stage hides a slide, as
PowerPoint's Hide Slide does; the same command (슬라이드 숨기기 취소) shows it again. Its thumbnail
fades, an eye with a slash sits under its number, and the status bar says 숨김. Unsaved edits are
saved first. At least one slide has to stay shown.

A hidden slide is skipped on the audience screen, in the presenter window and its next-slide
preview, by the phone remote (처음으로 goes to the first shown slide) and by → and ← on the editor's
stage. A click in the sidebar still opens it for editing. ▶ on a hidden slide starts from the next
shown one. As in PowerPoint, its number and Enter, or its row in the preview's slide list, still
show it on purpose. A published copy, its web player and the platform's PDF skip it too.

**Hidden is not private.** The slide's text and pictures stay in the published HTML, where anyone
who can open the deck can read them in the page source or open the slide by its address. Delete
the content before publishing if it must not be seen. The pre-publish check lists hidden slides.
This is about one slide; 비공개로 게시 (see Private publishing) keeps a whole deck closed until 공개….

The mark is kept in the working copy's own source: `@hidden: true` in Markdown, or
`data-hidden="true"` on the slide's element in an HTML v1, PPTX, PDF or built HTML copy (원본 HTML에
쓰기 then writes it to the file with the changed text). A built HTML deck whose own slide runtime is
older than this feature (a build from before November 2026) and an HTML page not made with Remarp
cannot hide slides, because nothing in those pages would skip them; the command says so. Neither
can a deck opened for presenting only.

### Picking text on the slide

While the inspector is open on an editable deck, the stage takes every click: a click on the
slide's text selects it, and a click elsewhere only reports "편집할 텍스트가 없는 곳입니다." The
deck's own buttons, tabs, links, quizzes and click steps respond again when you close the
inspector (⌥⌘I) or present. The inspector's caption says so: "슬라이드 텍스트 (미리보기에서 클릭해
선택)" on an HTML deck, "슬라이드 원본 (미리보기에서 클릭해 선택)" on a Markdown deck.

On a built Remarp HTML or another HTML page edited in place, the inspector scrolls to the clicked
text's editor, puts the cursor in it and marks it (● 선택됨 and an accent border); the stage
outlines the text, one box per line it occupies. Clicking or tabbing into an editor outlines its
text on the stage too. On a Markdown deck the clicked text is selected in the slide source, and
the outline follows that text while you type in it. The outline is drawn by the app over the
stage, so it is never in a saved file, a presentation or a publish.

The app matches a clicked text node with its row by the order of the slide's texts: it aligns
the text nodes WebKit shows with the rows the core listed from the file (a longest common
subsequence of equal texts), so a phrase that occurs several times, or sits inside nested
formatting (`<strong><em>…</em></strong>`), selects its own row. On a page Remarp did not build,
the rows of every slide take part, but only rows of the slide being shown can be picked. On a
very large slide or page (more than 12 million text pairs to compare) only texts that occur once are
matched. Text that cannot be edited here gets a dashed dark-on-light outline, and the status bar
says why until the next pick; VoiceOver announces it. A read-only row the core names a reason for
(on a page Remarp did not build, such as text a script made) shows "이 텍스트는 읽기 전용입니다: " and
that reason. Text the core does not list (on a built page, text a script made), or a row the stage cannot match to its node, shows "이 텍스트는
파일에서 찾지 못해 고칠 수 없습니다." That includes a built page's text with a character reference
the app cannot write back (`&copy` without `;`): the stage shows it decoded and the row keeps the
raw source, so the two are not paired.

On a Markdown deck the clicked text is located in the saved source by the order of the slide's
texts. If the source was changed since and the same occurrence is not found, the first
occurrence is selected and the status bar says so. Text split by Markdown marks (`**`, links) may
not be found at all; then the outline is the dashed read-only one and the status bar says so.

While you type, the stage shows the text at once, before you save: typing, deleting, line
breaks, paste, undo and redo change only that row's text node on the stage (`Text.data`, so
`<b>` you type stays text). A line break typed into a text whose element collapses breaks also
puts that text in the same `data-remarp-breaks` span the save will write (see below), so the
stage shows the lines as the saved file will. The page is not reloaded and its animations keep
running. 되돌리기 and a discarded edit put the file's text back on the stage. The file is written
only by 저장 and 원본 HTML에 쓰기…, through the core's save path.

Every stage update names the node list it was made against, and that list is replaced on each
load and slide change, so an update meant for one slide never lands on another. Before writing,
the app checks that the window, the inspector and the listed nodes are all on the same slide; on
a Remarp page the stage also checks that the node is inside that slide's element. If a check
fails, the stage is left unchanged, no other node is chosen in its place, and the status bar says
"미리보기의 슬라이드가 편집 중인 슬라이드와 달라 미리보기에 반영하지 않았습니다. 저장하면 편집한
슬라이드에만 씁니다." The edit stays in the inspector, and saving writes it into the slide being
edited.

After the app shows a slide (a sidebar click, or a save that reloads the stage), it waits for the
stage to report that slide. Until then, a different slide on the stage is taken as the page still
starting up or not moving: the app asks the stage again, keeps the inspector on the chosen slide
and writes nothing to the stage. Text typed meanwhile shows once the stage gets there. The app
asks for 2 seconds, counted from when the page has loaded. If the stage has not moved by then,
the app stops asking and the status bar says "미리보기가 선택한 슬라이드로 넘어가지 않아 입력한
내용을 미리보기에 반영하지 않습니다. 저장하면 선택한 슬라이드에만 씁니다." A later move on such a page
(the user scrolls it, or clicks in it with the inspector closed) is followed. Once the stage has
shown the chosen slide, the window follows the slides the deck moves to by itself. In both cases
a move is not followed while the inspector has unsaved edits, a note is open in 노트 편집, or a note save
is pending, and a slide
report the app asked for before a slide change is ignored.

A slide with more than 20,000 text nodes (on a page Remarp did not build, the whole page counts)
is not mapped: a click reports "이 페이지는 텍스트 조각이 너무 많아(2만 개 초과) 미리보기에서 고를
수 없습니다. 오른쪽 편집기에서 고르세요.", typing does not show on the stage until saved, and a typed
line break is saved without the span.

A Markdown deck previews a change inside one run of text the same way, before saving. A change
changes the slide's structure when it adds or deletes Markdown or HTML syntax (`*`, `_`, `` ` ``,
`[`, `]`, `<`, `>`, `&`, `\`, `#`, `|`, `~`, `!`) or a line break, is typed right next to such a
character, empties the run, or spans more than one run. The stage then keeps the last previewed
text and the status bar says "서식이나 줄 구조를 바꾼 내용은 저장하면 미리보기에 반영됩니다." Saving
rebuilds the slide.

Picking and the outline's measurements run in their own WebKit content world (the outline itself
is drawn natively): the deck's scripts cannot see or call them, and the deck has no handler
for calling native code. With the inspector closed, or while presenting, clicks, links and the pen
work on the page.

### Editing a built HTML deck

For a built Remarp HTML the inspector shows 슬라이드 텍스트: one editor per text node of the
slide, labelled with its element (`h2`, `span.t`), in document order. Text in comments,
scripts, styles, templates and notes is not listed. Each editor wraps its text and grows with it
up to a readable height, then scrolls. Return inserts a line break, and Korean input, multi-line
paste, undo and ⌘S work as in any text field; Tab moves to the next editor. ⌘S saves into the
working copy, which the stage then shows; the HTML file is not changed yet. A line break typed in
a text shows on the slide as a line break, on the stage at once and after saving, reopening and
presenting. When the text's element collapses line breaks (its computed `white-space` is not a
`pre` value or `break-spaces`, and it does not preserve whitespace), the edited text alone is written inside `<span data-remarp-breaks
style="all:unset;white-space:pre-line;text-wrap-mode:inherit">…</span>`, once the edit has more
line breaks than the text had in the file. Source text that the file already wraps across lines
(soft wraps, shown as spaces) gets no span when another word changes; if a break is added to it,
its existing wraps become line breaks too. The whitespace around the
text stays outside the span as in the file; the element's other text and the rest of the page are
not changed. `all:unset` keeps the deck's own `span` rules (such as `.agenda-label span`) from
restyling the text, which inherits its element's font and colour, and
`text-wrap-mode:inherit` keeps a `nowrap` element from wrapping (an engine without that property
uses plain `pre-line`). A deck rule marked `!important` can still reach the span. The span keeps
the edit one row, so the text can be edited again and the breaks removed (the span then stays and
holds one line). Text inside a `pre` element, or whose CSS already keeps line breaks, gets no
span. The span is added for rows the stage matched to their text node; if the row was not matched (the
stage did not load, the slide has more than 20,000 text nodes, or the row has no node), a typed
break is written as a newline and shows as a space. A node with a
character reference the app cannot write back unchanged (such as `&copy` without `;`) is shown
read-only. Text size and AI rewrites are not available for these decks, and speaker notes,
which live in the page's script, are edited in the notes pane and kept on this Mac.

원본 HTML에 쓰기… in the inspector writes the saved text back to the file. Only the changed text
nodes (and the start tag of a slide hidden or shown again) differ from the file as imported; `<`, `>` and `&` you type are written as references, and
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
change instead. 편집 가능한 사본 만들기 is refused for Remarp decks, because rebuilding them from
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

### Claude presentation assistance

Open a local HTML, PPTX or PDF working copy. Choose 재생 ▸ Claude로 발표 보완… and select
the current slide or the whole deck. Importing the file alone makes no AI request.

- Claude Code uses the CLI and model selected in AI 설정.
- Claude API uses the official Anthropic Python client directly and incurs separate API charges.
  Install `anthropic` in the Python environment used by Remarp, supply `ANTHROPIC_API_KEY`
  to the app process and enter a Claude API model ID. Finder launches may lack variables set in
  a terminal. The two modes do not switch automatically.

Before sending, check the request count. Each eligible slide sends its title, body text
(including extracted PDF text when indicated), current notes and your instructions.
Slides without text or notes are skipped. Each request sends at most the first 300
characters of the title, 12,000 of the body text and 8,000 of the notes; instructions are limited
to 2,000 characters. The dialog lists the slides that will be shortened before sending.
Cancelling stops subsequent requests. An in-flight
request may still finish and incur charges.

Review the notes and phone keywords slide by slide. Slides with existing notes start unchecked.
Choose 이 장에 적용 for the slides you want and confirm with 선택 적용. A slide whose note changed after
its request keeps that note and is listed afterwards; request it again to use the new note. The suggestions stay on
this Mac. The optional 단계가 없는 장에서 ↓로 발표 큐 진행 advances cues on slides without
their own steps. Slides with existing navigation retain it.

## Presenting

Present (▶, ⌥⌘P) starts from the slide on the stage; 재생 ▸ 처음부터 발표 (⇧⌥⌘P) starts from the
first slide. Hidden slides are skipped (see "Hiding slides"). With an extended display the audience sees the
slides and the Mac shows the presenter window: elapsed time with pause, the current and next
slide with a divider between them, and the notes under a second divider. Both divider
positions are remembered.
With one display, the slide opens in its own window and fills the screen. A short hint shows
the keys for five seconds: Esc ends the presentation and P opens the presenter view, where the
live slide appears beside the next slide and the notes for rehearsal. Press P outside the notes
editor to switch back.

To see the slide and the notes together on one display, choose 발표 방식 ▸ 창 두 개로 발표. The
slide opens in a normal 16:9 window named 슬라이드 and the presenter window opens beside it; keys in
either one move both. In a video call share only the 슬라이드 window: sharing the whole screen also
shows the notes. Move and resize the windows as you like, and the next presentation on that
display opens them there. P hides or shows the notes, 화면 맞바꾸기 changes the sides, and closing
either window ends the presentation. While a second display is connected this mode presents as
자동 발표자 모드 does; when it is unplugged, the two windows open on the Mac.

A mirrored display also starts with the slide filling the screen. The audience sees the same
picture, so the notes and the hint stay off it, and P only shows a short message. When mirroring
ends, P works again, and 창 두 개로 발표 opens its two windows. Mirroring that starts while the
presenter view is open replaces it with the slide. If you unplug the second display during a
presentation in 자동 발표자 모드, the presenter view opens on the Mac, unless the displays were
exchanged; press P for the slide.

With extended displays, Remarp uses the built-in display (or the first display) and the
first display that shows a different picture. Projectors that mirror only each other count as
one. P toggles the presenter window. 화면 맞바꾸기 exchanges the two displays, including the speaker notes. 전체 화면만 also uses the external
display by default.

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
- To jump, type a slide number in the presenter window and press Enter (Esc drops the number), or
  pick a slide in the next-slide preview: click a row of its slide list (point at the top right
  corner), or press Home or End after clicking the preview. The audience screen and the phone move
  to that slide, and the preview shows the one after it. A deck that advances by itself in the
  preview moves nothing. A result of the deck's own search works too, but the presenter's shortcut
  keys (Space, digits, O, P and the others) do not reach its search box.
- Keys: → Space PgDn next, ← PgUp previous, ↑ ↓ steps, P presenter view on or off, Esc turns
  the pen off or ends the session. In the main window the notes follow the slide however it
  moves, including clicks inside the deck. 발표 방식 ▸ 전체 화면만 presents without the presenter
  window.
- While a presentation runs, the Mac does not sleep its display, start the screen saver or
  lock automatically. The app holds a `PreventUserIdleDisplaySleep` power assertion named
  "Slidory 발표 중" from the start of the presentation to its end. Ending the presentation,
  closing the presenter window or quitting releases it. macOS also drops it if the app crashes.
  `pmset -g assertions` lists the assertion under the app's PID; pmset prints its non-ASCII
  name as `""`.
- B, or 화면 가리기 in the presenter window, blacks out the audience slide. Press it again to
  show the slide; the presenter window keeps showing the slide and marks it `화면 가림`. In a
  rehearsal (one display) there is no audience slide to cover, so only the mark changes.

### Live translation

실시간 번역 shows translated captions at the bottom centre of the slide while people speak, as a
video player shows subtitles. Remarp listens to the microphone and to the sound of the Mac, such as
the other side of a video call. It needs macOS 14.2 or later and the platform sign-in.

> Needs the platform's `/api/v1/translation` routes. On a platform without them, the box answers
> that the server is not available yet. The shared demo account is refused by default.

- Check 실시간 번역 before you start. The box is beside ▶ 발표 시작 in the toolbar and under 앱에서
  발표 on the home, and applies to every way to start. It is always clear at first: after each
  presentation and each launch you check it again. While it is clear, nothing listens and nothing
  is sent.
- Checking the box asks at once for what is missing, so nothing has to be answered behind the slide:
  the sign-in, then macOS's two permission questions, 마이크 and 시스템 오디오. macOS has no call that
  asks for system audio alone, so the first check in each launch captures half a second of sound and
  drops it.
- While the box is checked, a menu beside it chooses the languages. 자동 (한국어 ↔ 영어), the
  default, captions Korean speech in English and English speech in Korean. Otherwise choose the
  spoken language and the caption language. Remarp remembers the languages.
- During the presentation, the switch in the presenter window or ⌥⌘T (재생 ▸ 실시간 번역) turns it on
  or off and shows whether it is starting, on, reconnecting or has a problem. On one display
  without the presenter window, a problem shows on the slide for a moment. The presentation goes
  on in every case. Changing the languages starts the recognition again.
- A caption appears after a sentence has been recognized and translated, not word by word. The
  last two lines show, each for 4 to 12 seconds depending on its length. The captions are part of
  the slide window, so a video call that shares only 슬라이드 shows them, and 화면 가리기 covers
  them. The phone and the presenter's snapshot of the slide do not show them.
- The end of the presentation, quitting Remarp, sleep, signing out or changing the account, and ten
  minutes without speech turn it off. A lost connection is made again up to three times, after 1, 2
  and 5 seconds. A sentence that cannot be translated shows as it was said; ten in a row turn it off.
- Quitting Remarp stops everything at once, but the platform hears of it only at the next launch, so
  the rest of that session counts toward the day's limit until then.
- Recognition uses port 8443. Some company and guest networks block it; Remarp then says so, and
  another network such as a phone's hotspot helps.
- Korean speech can move to Whisper when the platform offers it. In TTOBAK's measurements it made
  about half as many errors as Transcribe; talks have not been measured. The captions start with
  Transcribe and move to Whisper by themselves when a server is ready, which can take a minute. They
  go back to Transcribe when somebody speaks English or Whisper fails. There is nothing to choose,
  and no sentence is shown twice. With another spoken language only Transcribe is used.
- The platform limits the use for each day and tells when the limit resets. One connection lasts 55
  minutes at most, so a longer talk moves to a new one shortly before. The change happens at a pause
  in the speech, so no sentence is lost or shown twice. Only if nobody pauses for ten seconds can a
  sentence be cut in two.
- Not verified on a real Mac yet: the two permission questions, capture with a real microphone,
  headphones and a video call, and the captions' delay. When 시스템 오디오 is denied, macOS gives
  silence without an error, so only the microphone is captioned and Remarp cannot say why.

What is said is sent to AWS to be recognized and translated, with Whisper also to the platform's own
server there; tell the people in the room first. The sound is processed in Seoul, but the text can
be translated outside Korea, by OpenAI GPT-6 Luna on Amazon Bedrock or by Amazon Translate. Bedrock may
keep the text for up to 30 days for automated abuse detection, in the Region that processed it; it does
not share it with OpenAI. Remarp never writes the sound or the text to disk or to a log, but Amazon
Transcribe and Amazon Translate may keep content to improve themselves unless the AWS account opts
out, so do not promise that nothing is stored.

`app/Sources/Presenter/SpeechCapture.swift` captures: a Core Audio tap of every process and the
default microphone in one private aggregate device. It opens again when the devices or their rate
change. `app/Sources/Core/SpeechAudio.swift` mixes them to 16-bit mono at 16 kHz, and
`app/Sources/Presenter/LiveTranslation.swift` is the switch.
`app/Sources/Presenter/PlatformSpeech.swift` reserves a session on the platform, sends the sound
straight to Amazon Transcribe with the signed address it gets, and has each sentence translated.
The address is a secret and is never logged. `app/Sources/Core/SpeechWire.swift` has Transcribe's
frames, Whisper's messages and the platform's answers. `app/Sources/Presenter/WhisperHelper.swift`
gets and keeps a place at Whisper, and `app/Sources/Core/SpeechJoin.swift` decides which of the two
recognizers gives each caption: Transcribe hears the whole talk, and both are compared by the time
in the sound. A session that could not be ended (a crash, sleep, no network) is
remembered by its ID and ended after waking or at the next launch. A notarized build needs the microphone
entitlement in `app/remarp.entitlements`, which `scripts/finalize-release.sh` signs in.

### Phone remote

Open a working copy or select a server cover and click 휴대폰 연결 beside ▶. The default
internet relay requires platform sign-in on the Mac. After signing in, click 휴대폰 연결 again.
Scan the QR code in the phone browser, even on mobile data. For local Wi‑Fi without platform
sign-in, choose 재생 ▸ 휴대폰 연결 (같은 네트워크)…. The presenter window’s 휴대폰 리모컨…
button reopens the current link or starts a new relay.

Before Play, the phone shows a waiting card. Closing the QR panel or choosing 연결 유지하고 QR 숨기기
keeps the link running, even while waiting for the first scan. The toolbar shows the waiting
status or connected phone count. Click it to reopen the QR panel. ▶ hides the QR code and starts
sharing the presentation with paired phones. During playback the presenter window shows the count.
Changing the target ends the pairing. Account changes also end relay links and private previews.
You can also press ▶ directly and connect later.

The phone shows large 이전 and 다음 buttons.
Swipe down for the next step and up to reverse. Left and right swipes also work. On notes or a
card long enough to scroll, a vertical swipe only scrolls them, even at the top or bottom; use the
buttons or a left or right swipe there. The presenter card shows the slide number and
total, the title and the step cue. It also shows the speaker notes with ↓ marks, highlighting
the text for the current step. The next slide's title and thumbnail and the elapsed time follow.
The thumbnail comes from the presenter window's next-slide preview, so with 발표 방식 ▸ 전체
화면만 the phone shows the next slide's title only.
Tapping the time pauses the timer. 처음부터 goes to the first slide at its first step and
화면 가리기 blacks out the audience screen. A slide without notes shows 노트 없음.

- Put a hidden keyword card inside a slide with `<template class="card">Opening ↓ Example ↓ Conclusion</template>`.
  The first phrase is step zero. A separate `<template class="card" data-step="1">Example</template>`
  overrides that step. An explicit `data-remarp-card` element also works. The phone receives just the
  current cue. Without a card it receives the slide notes. Imported HTML can use `<template class="note">`
  or `<aside class="note" hidden>` to distinguish notes from visible callouts.
- Commands take the presenter window's path, the same as ↓ and ↑. Click steps, animations and
  the presenter window stay in step, and the deck ignores a press during a slide transition, as
  it does for keys. Notes are the presenter's notes: the Markdown source, a built HTML deck's
  notes, or the edits kept on this Mac. Every deck the app presents works this way, including
  PDF, PPTX and URL decks. A server deck presented from Home sends the notes in its published
  pages, but not its keyword cards.
- In local mode the server listens only while the remote is on. It answers only peers whose address is on this Mac
  or in a private range (RFC 1918 private IPv4, IPv6 unique local `fc00::/7`, link-local and loopback, including
  IPv4-mapped forms), refuses connections over
  this Mac's cellular and VPN tunnel interfaces, and never relays anything outside it. Every
  address needs the session's random 128-bit token. A wrong token gets 401 and a path without
  one gets 404, and the token changes every presentation. A phone that joins receives
  its own device key and uses it to reconnect. The phone remote accepts up to four devices at once.
- The panel lists the devices, each with the time it joined (`HH:mm 등록`). In local mode the
  heading is 연결된 기기 and lists the connected phones; a phone whose screen locked drops out of
  the list until it reconnects by itself, and its key keeps working. In relay mode the heading
  is 등록된 기기 and also lists paired phones that are offline, marked 오프라인. 끊기 disconnects
  one: its key stops working and the QR code changes, while the other devices stay connected.
- 리모컨 끄기 turns the remote off. Ending the presentation also disconnects every phone.
  In local mode the phone then stops reconnecting and says which happened: "Mac에서 리모컨을
  껐습니다" when only the remote was turned off (close code 4003), "발표가 끝났습니다" when the
  presentation ended (4000). The relay has a single `end`, so a relay phone cannot tell the two
  apart. Only a phone connected at that moment gets the message. A phone that was locked or off
  the network keeps showing "다시 연결하는 중…" and retrying every few seconds when it wakes,
  until its page is closed. After a dropped connection (Wi‑Fi roaming or the phone locking)
  while the remote is on, it reconnects by itself.
- Anyone who sees the QR code can join, and the panel's help says so. With a second display the
  panel opens on a display other than the audience's, also in 전체 화면만. With a single display,
  which includes a mirrored projector, it opens on that display, where the audience may see it.
- The page asks the browser to keep the screen on. Phones grant the Wake Lock API only on secure
  (`https`) pages, and an address on the local network is not one. There, a tap starts a muted
  looping video instead, and a browser that allows neither shows a hint to turn off auto-lock.
- The first time, macOS may ask whether remarp may use the local network or accept incoming
  connections. Allow it, or the phone cannot connect. Change it later under 시스템 설정 ▸
  개인정보 보호 및 보안 ▸ 로컬 네트워크 (and the firewall's options). The connection is plain
  HTTP on the local network. Anyone on the same network who captures the traffic can read
  the notes and the token.

#### Internet relay

재생 ▸ 휴대폰 연결 (인터넷 중계)… starts the relay before or during a presentation.
Switching modes ends the previous link and requires scanning the new QR code.

- The Mac creates a relay session with its platform sign-in (`POST /api/v1/remote/sessions`)
  and opens one outgoing WSS connection. It opens no port and the local listener is not
  started, so nothing on the Mac is reachable from the internet. The phone opens the relay's
  https page from the QR code.
- Each QR code is for one phone: a fresh 16-byte device id, a 32-byte one-time invite and a
  32-byte key, all in the URL fragment, which a browser never sends to a server. The Mac gives
  the relay only the device id and the SHA-256 of the invite, and the relay stores that hash.
  To pair, the phone sends the raw one-time invite to the relay once; the relay checks it
  against the hash and admits one phone with it within 120 s, and four phones at most. The key
  never leaves the fragment. Each QR code has its own key, so every phone has a different key;
  there is no key shared by the presentation. After a phone pairs the panel shows a new QR code, and
  the Mac replaces an unused one before its 120 s run out, withdrawing the old invite
  first because the relay counts it toward the four devices.
- Everything between the Mac and a phone is sealed end to end with AES-256-GCM under that
  phone's key. A box is `nonce(12) || ciphertext || tag(16)` with a random nonce, and its AAD
  is `remarp1|sid|device|direction|seq` (`p2m` or `m2p`). The relay forwards boxes it cannot
  open. Sequence numbers start at 1 per device and direction and keep increasing across
  reconnects; the Mac refuses a box whose seq is not past the last one or whose AAD does not
  match, and runs a command id once, so a resend never acts twice.
- A device counts as connected only after a sealed message from it opens. Its page says hello
  after each connect, and again when the relay reports that the Mac is back. The state card is
  the same as the local mode's, shortened to 22,000 bytes by cutting the notes. The next-slide
  picture follows the card as up to eight sealed chunks (96,000 JPEG bytes), once per picture or
  join. Frames to the phones are paced at 16 a second, under the relay's 40 a second per session.
- Relay errors are `{op:"error",code,request,reason,device?,seq?}`. The Mac acts on the request
  and reason, never on timing:

  | Code | Request | Reason | What the Mac does |
  |---|---|---|---|
  | `offline` | `data` | any | Drops that phone's queued frames and marks it offline. The other phones, the session and the QR code stay. |
  | `denied` | `invite` | `collision` | Makes a new QR code, only when the device is the one waiting. |
  | `denied` | `host` | any | Turns the relay off with a sign-in message. Not retried. |
  | `limit` | `invite` | `capacity` | Says all four places are taken, only when the device is the one waiting (or none is named); otherwise only counted. |
  | `limit` | `host` | any (`rate`, `contention`, `service`) | While logging in, opens a new socket after a backoff (see below). Once ready, only counted. |
  | `limit` | `invite` | any other (busy) | Resends the invite after a backoff for the first four; later ones wait for the 10 s resend. |
  | any | either or both missing | | An older relay, whatever the code. While logging in, opens a new socket after a backoff; once ready, only counted. |
  | `invalid`, or anything else | any | any | Only counted. Nothing is resent, no invite changes and the session continues. |

- Login retries. A login with no `ready` within 10 s, a busy login and a dropped socket open a
  new socket after a jittered backoff (half to all of 1 s, doubling up to 30 s). After the first
  login and ten retries in a row fail, the relay turns off and says so.
- Invite retries. `invited` is the relay accepting an invite, before any phone scans it; a
  phone pairing is `joined`. An invite the relay has not accepted is sent again on the same
  socket every 10 s, with no limit on the count. The first four busy refusals resend it sooner,
  after the backoff above (half to all of 1, 2, 4 and 8 s); later ones wait for the 10 s resend.
  The busy counter is reset only by `invited`, not when the invite is renewed. Every 110 s the
  Mac revokes an unused invite, accepted or not, and sends a new one with a new QR code, and
  each new invite goes through the same resends. This lasts until the remote is turned off or
  the relay session reaches its `expiresAt`, which the relay sets; four paired phones also end
  it, as there is no place for another invite.
- A `ready` without a device list changes no pairing. A device the relay revokes is forgotten
  here and the QR code changes. Choosing the menu item again shows the same panel while the
  relay runs, and starts a new session once the relay has turned itself off (a refused login,
  failed retries or an expired session).
- 끊기 revokes the device at the relay and forgets its key here. 리모컨 끄기
  or ending the presentation sends `end`, deletes the relay session and forgets every key. A
  dropped connection is reopened with the same session; the phones keep their keys.
- A frame the relay admitted before a revoke or end can still arrive after it. Once a device is
  revoked here, its frames are refused; once the remote is off, nothing that arrives runs; and
  a socket the Mac has replaced cannot change anything, since every receive and send callback
  checks the socket's generation. The device and session are checked again right before a
  command reaches the presenter.

Threat model. The relay sees the session id, device ids, the invite hash, the one-time invite
when a phone pairs with it, sizes and timing of boxes and when phones connect. It never sees a
key. It cannot read notes, titles or pictures, forge or alter a
command, replay one, or move a box to another device, direction or position. It can drop or
delay traffic, refuse service, and end or revoke a session. A person who sees the QR code can
pair within its 120 s, the same as with the local QR code; 끊기 removes such a device.
The phone page itself comes from the relay's origin, so whoever controls that origin could
serve a page that leaks the key: end-to-end encryption protects against a relay that only
forwards, not against a compromised page origin.

## How it is built

- `app/Sources/` — the Swift (AppKit) app: `App` (entry point, menus), `Core` (the bridge to
  the Rust core, models, the deck store, settings), `Web` (deck and notes views), `Main` (the
  main window), `Presenter` (presenter mode, pen pad, session clock, the phone remote's session
  glue and the display-sleep assertion in `PhoneRemote.swift`), `Remote` (the phone remote's
  protocol, server, page and QR panel, and the internet relay's `RelayProtocol` and `RelayHost`).
- `core/` — a Rust library linked into the app. It keeps the working copies, applies the
  resource rules, imports built HTML, runs the AI CLIs and serves deck files on a loopback port
  with a random path, so ES modules have a real origin. Swift calls it with one JSON request
  per call through `core/include/remarp_core.h`.
- `app/compile.py` — the entry point of the bundled Python. It wraps the plugin's Remarp compiler
  and calls the modules beside it, such as `document_html.py` for PPTX and PDF imports. It runs for a
  moment on each import and save, and before each publish (`publish-check`); no Python process
  stays running.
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
python3 -B -m unittest discover -s tests          # compile.py, publish_check.py
cargo test --manifest-path core/Cargo.toml         # the Rust core
scripts/check.sh                                    # WebKit and core checks, screenshots
```

`scripts/check.sh` prints PASS, FAIL or SKIP for each check:

- PresentationAssistCheck: Claude presentation assistance against a fake core call and an
  in-memory note store (no CLI, network or user defaults): input limits, PDF text, sequential
  requests, cancellation, stale replies and the per-working-copy notes and cards.
- EditFlowCheck: edits against the real core, including overlapping saves, typing during a
  save, opening a deck, a slow AI call that must not hold up other core calls, and hiding a slide
  from the menu, the sidebar and H.
- PageEditCheck: a built Remarp HTML deck edited in place through the main window, saved into
  the working copy and written back to the file (confirmed, cancelled, and against a file
  changed elsewhere).
- RehearsalCheck exercises the full-screen start, its hint, the live rehearsal preview and P on
  one display, the same start and P with simulated mirroring, or presenter focus and screen
  exchange on extended displays. It checks audience recovery at startup, on activation and after simulated Space changes, including late events after stop.
  A test window simulates an off-screen WindowServer report while AppKit still sees the
  window. The log identifies which physical display configuration was skipped.
  On one display it also exercises 창 두 개로 발표: both windows, keys from the slide window, resize,
  minimize, P, simulated mirroring, closing and remembered frames. It does not share a window or
  connect a projector.
- TranslationCheck: live translation with a fake sound source and a fake platform: the conversion of
  the sound at five sample rates, Transcribe's frames, the platform's answers and errors, moving to
  the next session before one ends, giving back every session, which of two recognizers gives each
  caption, a platform without Whisper, how Whisper is asked for, refused and lost, every problem
  before and during a presentation, turning it off while it starts, a language change, a lost
  connection, an address of Whisper that is not the platform's, a redirect, and the ways it ends by
  itself. Then the box in the toolbar and on the home, the captions inside the slide window, ⌥⌘T,
  signing out, and the end of the presentation. It never opens the microphone or the Mac's sound and
  asks no permission, so `SpeechCapture.swift` is compiled but not run, and the real socket is only
  asked about a redirect.
- CoreCheck: the core bridge and the deck store.
- PresenterCheck: presenter mode in WebKit (stage mode, notes, step cue, pen). Set
  `REMARP_EXTRA_DECK` to a real deck to run it on that deck too (PresenterDeck).
- ThumbCheck: slide thumbnails.
- ScreenshotCheck: screenshots of the main window in light and dark appearance under
  `build/screenshots/`. It shows the window on screen for a few seconds.
- StageKeysCheck: arrow keys in the main window step through the deck on the stage.
- AuthCheck (`scripts/auth-check.sh`): the platform sign-in core check, the publish browser
  (including topic folders), the customer API client against a fake transport (legacy detection,
  retrieval, denial, generation, reset, warnings and partial writes), password panel state transitions
  and explicit copy/clear on a private test pasteboard. These checks do not drive the SwiftUI sheet,
  wait for the timers, exercise screen sharing or verify cross-device clipboard behavior.
  AuthCheck also covers the home's recent rows and server list (sign-out and account
  switch clear it, late replies are dropped), renaming and deleting a published deck (the read
  before the DELETE, `baseRev`, 409 `stale_base`, refusals, one send per request with no 401
  resend, the read back and single cleanup-only request only after a 5xx or a lost or timed-out
  answer, no read back after an error before sending or an unexpected 200, one deletion at a time, account switch and sign-out races), against
  a synthetic API. It also checks AI CLI
  discovery against fake installs in a temporary home (order, nvm version sort over hundreds of
  entries, stale and updated links, the picker's folder); nothing it finds is run.
- RemoteCheck uses a deck site and a mock relay on 127.0.0.1. It pairs a phone from the toolbar
  before Play for a customer deck, a public topic and an edited local copy, then sends commands
  over the same socket. It also checks opening and reloading URL decks.
- NotesEditCheck: editing speaker notes in the notes pane and the presenter window, saved into
  the source or kept on this Mac.
- PublishQualityCheck (run by AuthCheck): the pre-publish score through the real core and
  `compile.py` on synthetic folders under the library, each opened in the offscreen browser (a
  clean deck and a one-slide-at-a-time runtime in the good band, a failing or zero-byte runtime
  and slides hidden by an attribute at 30 or less, fades through a transition or keyframes and
  the Remarp runtime and theme with fragments all shown, a page moved out of view or fully
  transparent and slides left of the page or transparent showing nothing, an image that does not
  decode, broken images of two kinds counted once per slide, a block index,
  a page stuck in a loop that times out as not measured, a seeded key masked and critical, a
  blank bundle at 30 or less), the folder digest against the upload snapshot, the card above the
  address, and failed checks that show a fixed reason and leave publishing available.
- RemoteProtocolCheck covers the phone remote's handshake, frames, tokens, address policy,
  commands, broadcast, reconnect, disconnect, and the close codes for an ended presentation and
  a remote turned off, on loopback.
- PhoneRemoteCheck runs the app sources as a bundle with a test-only identifier
  (`studio.reactive.presenter.test.remote.<uuid>`), with its home folder under the check's
  temporary folder. It presents the steps fixture and binds the remote to loopback, driving it
  with a WebSocket client and a 390×844 WebKit page. It saves `phone-remote*.png` screenshots
  and checks the display-sleep assertion for its own PID only, including a run killed with
  SIGKILL. A presentation with a hidden first slide checks that every screen and the phone skip it. With a second display it also checks that the QR panel opens away from the audience's.
- RelayCheck runs the internet relay against a mock relay on 127.0.0.1 and fake phones, with no
  real server or account: the contract's AES-GCM vector, pairing, invite reuse and expiry, the
  four-device limit, encryption, AAD and seq refusals, duplicate commands, the relay's acks
  (five quick taps, a late or lost ack and a resend, a phone that reconnects), chunked previews,
  ping, each error kind (late errors for a revoked phone, collisions, refused and busy logins
  with backoff and its limit, older relays' errors), late commands after a revoke, an end or a
  replaced socket, reconnect, revoke and end. It saves `phone-relay-panel.png`.
- ForeignDeckCheck covers HTML pages not made with Remarp using the fixtures in
  `tests/fixtures/foreign/`. Set `REMARP_FOREIGN_DECKS` to a colon-separated list of real deck
  files or `https` addresses to open them too and print their slide and note counts.
- URLImportCheck opens `tests/fixtures/fetched/` by address from the loopback deck site. It copies
  the deck with 원본 디자인 그대로 편집 and checks the files followed through CSS `url()` and
  `@import`, the counts of remote, outside and missing references, the per-file cap, the
  provenance, the hidden 원본 HTML에 쓰기, the refused reload, the Markdown way and cancelling.
  It also checks that a redirect to another site is not requested and that the copy shares no
  origin or storage with the next deck shown.
- GeneralHTMLCheck opens the pages in `tests/fixtures/general/` (a scrolling page, one whose
  last block is shorter than the screen, sections that fit on one screen, scroll-snap sections,
  a deck driven by its own script, relative CSS, JS and images, canvas and CSS animation, and
  script-built text), edits one text in each through the inspector and writes it back. It
  compares the slide in WebKit before and after outside the edited element (and a clock the
  page ticks itself), checks that only the node's bytes changed, that the page's other files and
  the backup match the original, and that the page's own scripts and animations still run.
- PenCheck runs from a test bundle (`dev.remarp.check.pen`) and sends mouse events to its own
  windows only: ink alignment after a resize, a screen swap and slide moves, on a scrolling
  page, the eraser and clear, and clicks reaching the page with the pen off.
- EditSelectCheck runs from a test bundle (`dev.remarp.check.editselect`) on synthetic decks (a
  Remarp HTML with a repeated phrase, nested formatting and a long paragraph; a general HTML page;
  a Markdown deck; a Korean title slide whose subtitle gets Return and Shift+Return through the
  app's key path) and sends events to its own window only. It covers picking on the stage and the
  selected editor, the editors' height, Return, IME, paste, undo and ⌘S (the menu binding, and the
  keystroke when its window is key), the live preview and its revert, slide isolation (the same
  phrase on two slides, a save followed by a slide change, fast switching that keeps the earlier
  slide's unsaved edit, each checked on the stage, after saving and after reopening), typed line
  breaks (line boxes on the stage before and after saving, reopening and presenting, the
  `data-remarp-breaks` span in the file, removing breaks and editing again), the Markdown preview
  before saving, and that picking is off with the inspector closed or while presenting. With
  `REMARP_EVIDENCE` set it writes numbered PNG captures and `edit-select.json` under
  `edit-select/`.
- HomeCheck draws the home with no deck open into PNGs and `home.json` under `home/`: first run,
  recent items signed out, the user's server decks signed in, the window at its minimum size,
  system dark mode, offline and an empty server list. It checks that every action and list
  stays inside the home in each state, and that 삭제… is offered (button and context menu) only for
  the user's own deck, waits while a platform request runs, and that its confirmation makes 취소
  the default: real Return and Escape key events in the running confirmation cancel it and request
  no deletion. In the narrowest window it scrolls to 삭제… and checks that it and its neighbours are
  whole and receive a click (`home-narrow-delete-button.png`); `home-delete-confirm.png` is the
  confirmation as AppKit draws it. HomeCheckCovers then runs the disk caches across a relaunch in
  two processes sharing one cache folder: the first stores public covers and the catalog with its
  ETag and the signed-in account's customer catalog and covers, and the second must show the stored
  public and customer rows and covers while the catalog request is held (the fixture answers only
  when the check releases it). It checks that customer covers never reach the shared cache, that
  another account never sees the stored customer rows or covers and removes the first account's
  folder, that a grant change removes the customer entries, that a refused customer leaves the
  screen before the load ends and a late cover does not bring it back, that signing out removes every account
  folder, that a changed `updatedAt` renders again, that stored covers show while other rows render, that
  the background fill stores the rows off screen and pauses for a presentation, the cover cache lifetimes and caps, and
  thumbnail pruning. Its `home metric` lines (first rows and visible covers done, with a fixture
  render delay) appear in the check log and as `home/home-covers-*.json` evidence. AuthCheck covers
  the same account cache against the synthetic platform: a relaunch shows the stored 내 초안 and
  published deck lists only after the restore, and refusals, grant changes, account switches and sign-out remove it.

`check.sh` stops at the first Swift harness run through `swift_check` that ends on a signal (a
crash) and reports it as FAIL, rather than going on to the next check. Set `REMARP_EVIDENCE` to a folder to keep the
GeneralHTMLCheck, PenCheck, EditSelectCheck and HomeCheck snapshots and measurements; the release workflow's
update-test job uploads that folder as the `remarp-check-evidence` artifact.

The release workflow's macOS `update-test` job runs `scripts/check.sh --update-guards`: the
checks from EditFlowCheck through HomeCheck, then RemoteProtocolCheck, PhoneRemoteCheck,
RelayCheck, RemoteCheck and URLImportCheck on the loopback deck site. Failure to prepare the site
or a skipped HomeCheck, PhoneRemoteCheck, RelayCheck, RemoteCheck or URLImportCheck fails the job. The `build` job installs Playwright and Chromium
and requires the phone browser tests to run. It also runs `scripts/session-store-check.sh`
separately. SessionStoreCheck reports which branch ran in the log and job summary. Macs with
Secure Enclave check a round trip, directory permissions, host binding, tamper detection and
deletion. Other Macs check memory-only fallback. The previous `scripts/keychain-check.sh`
command forwards to the same check.

## Platform sign-in

Use 파일 ▸ 내 발표자료 (the home's 내 서버 발표자료 list) to search your published decks and open a verified copy of the current revision. The app keeps each imported revision’s source files under `~/Library/Application Support/studio.reactive.presenter/Downloads` for reload. Reopening a revision reuses its source only after the app checks ownership, the server and account, and every file against the current manifest. A locally edited original stays available to its existing working copies. Customer decks use the signed-in editor API. The toolbar also offers 게시.

The remarp menu has `플랫폼에 로그인…` and `로그아웃`. Every sign-in, the explicit command included, first tries to restore a saved session, so a launch without a network does not cost a password. Without one, or once the platform rejects it, the hosted sign-in page opens in a system browser sheet. To use another account, sign out first. The signed-in name appears at the right of the status bar. Sign in once after upgrading. Previous Keychain entries are left alone. To remove an old login manually, open Keychain Access, select the login keychain, search for `studio.reactive.presenter.platform`, confirm the account matches your platform URL and delete that item. Signing out of this version clears the new session only.

The app encrypts the refresh token and its fixed deadline in a file under Application Support, scoped to the platform URL. Secure Enclave binds the key to this Mac. The session directory uses owner-only permissions. Other processes running as the same macOS user may also access the file. The app restores the session for up to 30 days from sign-in, including across updates. If Secure Enclave or local storage is unavailable the session lasts only until quit and the app shows a notice once per launch. Signing out removes the saved session and requests revocation.

The platform address defaults to the production domain. To point the app at another deployment:

```bash
defaults write studio.reactive.presenter platformBaseURL https://<platform-url>
```

Only `https` addresses are accepted, plus `http://localhost` and `http://127.0.0.1` for local testing; anything else is ignored. Quit and reopen the app after changing it.

## Install

This section describes the notarized (stable) channel, which is not set up yet: `scripts/install.sh`
has empty Developer ID team and Sparkle key pins, so it stops with "Missing Remarp Developer ID team
pin." Install from the [personal channel](#personal-channel-no-apple-developer-account) instead.

On an Apple Silicon Mac with macOS 13 or later, in Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/Atom-oh/oh-my-cloud-skills/main/tools/remarp-mac/scripts/install.sh | sh
```

The script is plain `sh` and uses only tools every Mac has; it needs no GitHub account, `gh`,
`jq` or developer tools. It reads the repository's public release list and takes the highest
published `remarp-vX.Y.Z` release from 0.3.0 on. Drafts, pre-releases, other products' tags,
personal-channel `remarp-personal-vX.Y.Z` releases and the `remarp-stable` and `remarp-personal`
feed releases are skipped. The ad hoc 0.2.0 has no updater and is never
offered. The ZIP is downloaded only from that release's GitHub Releases address. Before
anything is replaced it must match GitHub's SHA-256 digest and the release's `SHA256SUMS`.
The app inside must carry the bundle identifier `studio.reactive.presenter`, the tag's version,
the stable Sparkle feed and the public key pinned in the script, an arm64 executable and a
minimum macOS version this Mac meets. It must also be signed with Developer ID by the team
pinned in the script and notarized. Gatekeeper must accept it as `Notarized Developer ID`. The
script has no option to skip a check and never removes the quarantine attribute. An empty pin
stops it before anything is downloaded.

The app goes to `~/Applications/remarp.app`. A copy that is the same version or newer, for
example one Sparkle already updated, is left as it is. A copy there on another update feed, such
as a personal-channel build, is refused without changes; to switch, quit it, move it to the Trash
and run the command again. Before replacing an older copy, the script stops if remarp or its
updater runs from it. It stages the new app beside the old one and swaps them with two renames.
On a failure or an interruption it puts the old app back. The installer preserves settings, working
copies and any saved session in `~/Library`. A copy in `/Applications`, such as a
0.2.0 that the earlier installer put there, is not inspected or changed; after installing, the
script names it. Keep one copy: quit the other and move it to the Trash. Afterwards the app
updates itself (see "In-app updates").

Run the same command again to finish an interrupted install or to update an older copy. It
never replaces a copy of the same version: to reinstall, quit remarp, move
`~/Applications/remarp.app` to the Trash and run the command again. Opening Markdown decks needs
`python3` (Xcode Command Line Tools or Homebrew); built HTML decks and URLs open without it.

Until the Developer ID team and Sparkle key are pinned in `scripts/install.sh` on `main`, the
script stops with "Missing Remarp Developer ID team pin." (or, with only the team pinned,
"Missing Remarp Sparkle public key pin.") before reading the release list. After
that, and until the first notarized release is published, it stops with "No installable remarp
release yet" before it downloads remarp or replaces anything. The first release must be newer
than the ad hoc 0.3.0 (2) builds already in use, so it is 0.3.1 (3) or later.

## Personal channel (no Apple developer account)

A second, separate channel serves Macs without the notarized build. Its installer is
`scripts/install-personal.sh`: plain POSIX `sh`, the same tools as `scripts/install.sh` except
`spctl`, and the same lock, swap and rollback code. The platform is to serve that file unchanged
from a pinned commit at `https://presentation.atomai.click/mac/install.sh`. Install with:

```sh
curl -fsSL https://presentation.atomai.click/mac/install.sh | sh
```

The installer takes the highest published `remarp-personal-vX.Y.Z` release from 0.3.1 on and
ignores `remarp-vX.Y.Z`, drafts, pre-releases and other tags. The ZIP comes only from that
release's GitHub Releases address and must match GitHub's digest and `SHA256SUMS`. The trust
anchor is in the installer, not in the release: the app must satisfy
`identifier "studio.reactive.presenter" and certificate leaf = H"<signer_sha1>"`, the SHA-1 of the
dedicated "Remarp Personal" self-signed certificate. It must also carry the personal feed
`…/releases/download/remarp-personal/appcast.xml`, the personal Sparkle key and an updater. A
release whose assets were replaced cannot meet the pin without that certificate's private key.
The app is not notarized and the script does not ask Gatekeeper. It never removes quarantine or
any other attribute. Files that `curl` downloads have no quarantine attribute, so macOS does not
run its first-launch check on them.

Where it installs and what it refuses:

- It updates `~/Applications/remarp.app` when that exists. Otherwise it updates
  `/Applications/remarp.app` in place when that copy exists and `/Applications` is writable. In
  every other case it installs into `~/Applications`. After any install into `~/Applications` it
  names a copy left in `/Applications` ("Another copy remains at …"). An ad hoc 0.3.0 (2) is updated like any older
  copy.
- It refuses a copy that is not remarp, and a copy signed through Apple's certificate chain, such
  as the notarized build, which updates itself on the stable channel. It refuses while remarp runs
  from the copy it would replace, and it never quits the app.
- When no personal release is published yet, it stops after reading the release list, before
  downloading remarp: "Nothing was downloaded or changed; keep using the remarp you have."
- The installer preserves app data. See [Platform sign-in](#platform-sign-in) for session storage.

Afterwards Sparkle updates the app from the personal feed only.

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

The signed Apple Silicon distribution checks its channel's feed every 24 hours while running,
even when signed out: `remarp-stable` for notarized builds, `remarp-personal` for personal ones.
The app accepts only the archive at its own channel's release address (`app/Sources/App/UpdateChannel.swift`;
`tests/test_update_channel.py` ties that table to the feed writer, the build switch and each
installer's `feed_url` pin). Use **remarp → 업데이트 확인…** for a manual check.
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
and checks that the prior session's defaults and cache survive. It then runs a loopback copy of
`scripts/install.sh`, piped into `/bin/sh`, against GitHub-shaped releases (0.2.0, a draft, a
pre-release, another product's tag and 0.3.0) in a throwaway home. It checks that 0.3.0 (2) is
installed and that a rerun changes nothing. Then Sparkle updates that copy to 0.4.0 (3). A final
installer run leaves the newer copy and the defaults in place. The copy, made by
`scripts/install_fixture.py`, swaps the script's constants (URLs, bundle identifier, Sparkle key)
for loopback test values and the Developer ID and notarization block for an ad hoc check; the
shipped script has no such switch. `tests/test_install.py` covers the refusals, the swap and its
recovery with the same copy, checks the shipped constants, and runs the production trust block
once to confirm it refuses an ad hoc app. Acceptance of a Developer ID signed, notarized app is
exercised only against a real release (step 5 below). CI runs
`python3 -B scripts/update-control.py` on an isolated runner to verify a synthetic same-name app
keeps its PID through the update and cleanup.

The run ends with the personal channel. It creates a throwaway self-signed certificate in a
temporary keychain and signs 0.3.1 (3) and 0.3.2 (4) with `scripts/sign-personal.sh`, the release's
own signer. It then deletes the keychain. A loopback copy of `scripts/install-personal.sh`, with only
its constants swapped, replaces an ad hoc 0.3.0 (2) on the stable feed with 0.3.1 (3), and a rerun
changes nothing. Sparkle refuses a changed archive. It then updates to 0.3.2 (4), and the result
still meets the pinned leaf. The final installer run leaves the newer copy in place.
`tests/test_install_personal.py` covers the refusals: ad hoc, another certificate, a changed
executable or `Info.plist`, and a missing pin. It also checks the format of the shipped pins,
that the two channels' Sparkle keys differ once both are pinned, and that the swap
helpers (lock, recovery, cleanup) and the swap and rollback in `main()` are identical to
`scripts/install.sh`. With 0.3.0 (2) installed and running and only 0.2.0 published, or nothing,
it checks that neither installer requests more than the release list, quits or replaces anything.
It also checks that the stable installer leaves a personal-channel copy unchanged.

## Stable release procedure

1. On a trusted release Mac, install a Developer ID Application certificate with its private key
   in Keychain. Run `xcrun notarytool store-credentials remarp` interactively. From
   `tools/remarp-mac`, run `bash scripts/sparkle.sh` and, once, run
   `build/Sparkle-2.11.0/bin/generate_keys --account remarp`. Securely back up this dedicated
   Sparkle key. The pinned Sparkle archive is checked by SHA-256. Keep private keys in Keychain;
   CI never holds them.
2. Pin both public values before tagging: commit the 10-character Team ID as `team_id` and the
   output of `build/Sparkle-2.11.0/bin/generate_keys --account remarp -p` as `sparkle_key` in
   `scripts/install.sh`, merged to `main`. Set the GitHub Actions **variable** `REMARP_PUBLIC_KEY`
   to the same public key. The tag workflow rejects a missing Team ID or a `sparkle_key` that
   differs from `REMARP_PUBLIC_KEY`; `finalize-release.sh` and the installer also reject a Team ID
   or key that does not match the app.
3. Increase both the three-part marketing version and integer build number in `app/Info.plist`.
   The Rust library has its own crate version. Keep the loopback fixture at 0.2.0 → 0.3.0
   to cover the original migration scenario across future releases.
   Require passing tests, review and content-review-agent ≥85 before deployment. Tag the tested
   `main` commit with the matching stable `remarp-vX.Y.Z`. The workflow builds an ad hoc candidate,
   VSIX and SHA256SUMS and attaches them to a draft. Manual workflow runs only build artifacts.
4. On the release Mac, check out that tag and download its trusted `remarp-release` workflow
   artifact into an empty `build/release/`. Set `REMARP_IDENTITY` to the certificate display name
   starting with `Developer ID Application: `. Run `bash scripts/finalize-release.sh remarp-vX.Y.Z`.
   This verifies checksums and both pins, signs Sparkle helpers, framework and app inside out with
   hardened runtime, submits for notarization, staples and verifies the result, then repacks and
   recomputes checksums.
5. Write the public release notes to a file, then run
   `bash scripts/publish-release.sh remarp-vX.Y.Z /absolute/path/notes.md` with authenticated GitHub CLI. It asks
   before each GitHub write. It checks that the local ZIP is the notarized app, that the
   installer's own trust block accepts it, and that the tag's installer equals `main`. It uploads the ZIP and `SHA256SUMS` to the draft and downloads every
   asset back: each must be listed in `SHA256SUMS` with matching bytes, the CI VSIX included. Then
   it replaces the draft's instructions with the notes and publishes the release.
   `scripts/appcast.py` checks the published tag, stable status, ZIP digest, product, public key
   and version increase before signing the ZIP metadata and feed. The script uploads `appcast.xml`
   to the dedicated `remarp-stable` release, which it creates once as non-latest. The app reads
   `https://github.com/Atom-oh/oh-my-cloud-skills/releases/download/remarp-stable/appcast.xml`.
   The previous feed is kept as `build/release/appcast-before-<tag>.xml`; copy it elsewhere
   before the next release empties `build/release/`. The script polls the feed address for about
   two and a half minutes until it serves the new bytes. It then waits the same way until the raw
   `main` address serves the checked-out installer and runs it into a throwaway home. GitHub marks
   the new app release Latest; the installer reads tags, not that mark. If a step fails, fix the cause and run the same command again: a
   published release is checked rather than published again, and a feed that already offers the
   version is not signed again. Verify a real upgrade on a second Mac. A corrective app release
   must increase both versions.

   To withdraw a bad release, copy the kept feed as `appcast.xml` into an empty folder, upload it
   with `gh release upload remarp-stable <folder>/appcast.xml --clobber --repo Atom-oh/oh-my-cloud-skills`,
   then run `gh release edit remarp-vX.Y.Z --draft=true --repo Atom-oh/oh-my-cloud-skills`. The
   installer takes the highest published release whatever the feed says, so do both. Macs that
   already updated keep the bad version until a corrective release reaches them. The first
   release has no kept feed: only return it to draft and leave `remarp-stable` in place,
   because the next release reads that feed to check its version increase.

## Personal release procedure

The personal channel needs no Apple developer account and no CI secret. Its keys are separate
from the stable channel's and from any other product's; do not reuse another app's certificate
or Sparkle key.

Run every command from `tools/remarp-mac`. If `signer_sha1` and `sparkle_key` in
`scripts/install-personal.sh` are already pinned, do not create new keys in step 1 (on a new
release Mac, restore them as step 1 describes) and skip the pull request in step 2; still send the
platform hand-off whenever the file changes.

1. Once, on the release Mac: in Keychain Access choose Certificate Assistant ▸ Create a
   Certificate. Name it exactly `Remarp Personal`, with Identity Type Self-Signed Root and
   Certificate Type Code Signing. Choose "Let me override defaults" and set a long validity period:
   the default is one year, and macOS may refuse to sign with an expired certificate, which would
   force new pins and a reinstall. Check the end date with
   `security find-certificate -c "Remarp Personal" -p | openssl x509 -noout -enddate`. Read its SHA-1 with
   `security find-certificate -c "Remarp Personal" -Z`. Do not mark it trusted; nothing needs
   that. From `tools/remarp-mac`, run `bash scripts/sparkle.sh` and
   `build/Sparkle-2.11.0/bin/generate_keys --account remarp-personal`. Back up the certificate
   with its private key (Keychain Access ▸ File ▸ Export Items, as a password-protected `.p12`) and the
   Sparkle key (`build/Sparkle-2.11.0/bin/generate_keys --account remarp-personal -x <file>`
   writes it in plain text: encrypt that file and delete the plain copy; restore with
   `-f <file>`)
   securely, and restore both the same way on a new release Mac. Without them no further update
   can carry this channel's pins; plan a replacement with new pins and a reinstall.
2. Pin the public values in a reviewed pull request to `main`: the SHA-1 (upper case, no spaces)
   as `signer_sha1` and the output of
   `build/Sparkle-2.11.0/bin/generate_keys --account remarp-personal -p` as
   `sparkle_key` in `scripts/install-personal.sh`. After the merge, send the platform team the
   commit and the file's SHA-256 for its `macInstallerCommit` and `macInstallerSha256` settings,
   so it serves exactly that file. Fetch first so the values are current; `shasum` runs only when
   `git show` found the file, and a failed fetch stops the block before it prints anything stale:

   ```sh
   (
     set -e
     git fetch origin main
     git rev-parse origin/main
     file="$(mktemp -d)/install-personal.sh"
     git show origin/main:tools/remarp-mac/scripts/install-personal.sh > "$file"
     shasum -a 256 "$file"
   )
   ```

   Do this again whenever `scripts/install-personal.sh` changes, before the next release.
3. Increase both versions in `app/Info.plist` above the personal feed's item. The first item must
   be newer than the ad hoc 0.3.0 (2). Merge to `main`, check out `origin/main` with a clean tree
   and run `bash scripts/release-personal.sh --dry-run`. It checks the Mac, `gh` sign-in, the
   checkout, both pins against the Keychain (by SHA-1 and the certificate name), the version
   increase and the tag, release and feed state. Then it prints each write it would make.
4. Run `bash scripts/release-personal.sh /absolute/path/notes.md` with the notes file outside the
   checkout (an untracked file there fails the clean-tree check), and confirm once. Then it:
   - builds with `REMARP_CHANNEL=personal`, signs with `scripts/sign-personal.sh` (nested Sparkle
     code first, no hardened runtime, no `--deep`) and runs the installer's own trust block on the
     result, writing `build/release-personal/`;
   - tags HEAD `remarp-personal-vX.Y.Z`, creates a non-latest draft with the ZIP and
     `SHA256SUMS`, downloads the assets back and checks them, and publishes the draft without
     marking it Latest;
   - as the last write, signs the feed with `scripts/appcast.py --channel personal` (the `remarp-personal`
     key), uploads it to the non-latest `remarp-personal` release, keeps the previous feed as
     `build/release-personal/appcast-before-<tag>.xml` and waits until the feed serves the new
     bytes;
   - checks the platform's installer. When it serves the checkout's file, the script runs it into a
     throwaway home, with `shared_dir` pointed away so a copy in `/Applications` is left alone. When it answers 404, the script says so and stops successfully. Another HTTP
     answer stops the run with "Rerun this script later"; different bytes stop it with a request
     to pin this commit. Both happen after the release and feed are public.

   A rerun finishes that check only while `origin/main` is still the release commit. After a later
   merge, check by hand from `tools/remarp-mac`. Set `tag` and `version` to the release. The block
   stops at the first failed step. It runs only the served bytes that match the tag. The `sed` line
   keeps the check away from a copy in `/Applications`, and the block checks that the substitution
   took:

   ```sh
   (
     set -e
     tag=remarp-personal-vX.Y.Z version=X.Y.Z work=$(mktemp -d)
     curl --proto '=https' -fsSL https://presentation.atomai.click/mac/install.sh -o "$work/served.sh"
     git show "${tag}:tools/remarp-mac/scripts/install-personal.sh" > "$work/tagged.sh"
     cmp "$work/tagged.sh" "$work/served.sh"
     sed "s|^shared_dir=\"/Applications\"\$|shared_dir=\"$work/none\"|" "$work/served.sh" > "$work/check.sh"
     grep -Fqx "shared_dir=\"$work/none\"" "$work/check.sh"
     mkdir "$work/home"
     HOME="$work/home" sh < "$work/check.sh"
     plist="$work/home/Applications/remarp.app/Contents/Info.plist"
     test "$(plutil -extract CFBundleShortVersionString raw "$plist")" = "$version"
   )
   if [ $? -eq 0 ]; then echo "PASS: the served installer installs the release"; else echo "FAIL: see the output above"; fi
   ```

   From the second personal release on, also confirm a real Sparkle update from the previous
   personal build on a second Mac.

5. If a step fails, fix the cause and run the same command again. A tag on HEAD is reused and a
   tag on another commit stops the run. A draft gets its assets replaced. A published release
   keeps its assets: the script checks that its app meets the pin and has this build number,
   then signs the feed for those bytes. A feed that already offers the version is not signed
   again.

To withdraw a personal release, copy the kept `build/release-personal/appcast-before-<tag>.xml`
as `appcast.xml` into an empty folder and upload it with
`gh release upload remarp-personal <folder>/appcast.xml --clobber --repo Atom-oh/oh-my-cloud-skills`.
Then run `gh release edit remarp-personal-vX.Y.Z --draft=true --repo Atom-oh/oh-my-cloud-skills`.
Do both: the installer reads releases and the app reads the feed. Macs that already updated keep
the bad version until a corrective release reaches them, so its versions must be above the
withdrawn ones, not only above the restored feed item.
The first personal release has no kept feed: only return it to draft and leave `remarp-personal`
in place, because the next release reads that feed to check its version increase.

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
확인한 주소로 전체 공개 게시, 확인한 주소로 고객 전용 게시 or, for a private deck,
확인한 주소로 비공개 게시. The app validates or
creates the destination, remembers it and uploads the files. For HTML that may
expose speaker notes, the title and button also warn about 노트 노출 가능.
Check that viewers may read the notes.
Use 취소 or Escape to cancel before upload. The confirmation ignores Return
and the initial Space press. Choose the publish button explicitly to proceed.
Customer viewers enter their password in the web browser.

Signed-in users can open 고객 설정 from the remarp menu or 게시 대상. The app
loads customer routes, deck counts and password status from the platform.
Use 웹 대시보드 for logo settings or when an older server lacks password management.
Choose 비밀번호 보기 to fetch a password. Ordinary reads disappear after 60 seconds
or when the app loses focus. Only administrators can add a path or confirm a reset.
Enter a password by default, or choose 자동 생성 before saving. The minimum is eight
Unicode code points after trimming surrounding whitespace. The 128-code-point maximum
includes whitespace, and the app submits the original input. Use 비밀번호 보기 to fetch
a saved password again. Accounts denied retrieval can still receive
the result of their own authorized write. When the server cannot store a generated
password or the administrator cannot retrieve it, copy it now and acknowledge the
copy before closing the sheet. The app keeps this result in memory across refreshes
and focus changes until acknowledgment, sign-out or exit. After a storage failure,
reset the password again to make it retrievable.

복사 requests a local-only clipboard copy. After 60 seconds, on sign-out or on normal
quit, the app clears the copy if the clipboard still holds it. Older customers marked
확인 불가, 재설정 필요 require a reset before retrieval. Closing settings in 게시 대상
refreshes the directory and retains valid selections.

The Home catalog reads public rows from GET /catalog.json without credentials and customer rows
from GET /api/v1/customers/{name}/catalog for names returned by GET /api/v1/customers. These
two API requests use the signed-in account's ID token. Customer names follow the platform's
slug rules, including its reserved paths. Invalid customer names produce a partial list.
Opening a catalog row, previewing a customer cover or presenting a customer deck checks
GET /api/v1/decks/{slug} against the selected audience and entry, then requests
GET /api/v1/decks/{slug}/files?rev=N for the current head revision. Only the API receives
the ID token. The app verifies each signed object by size and SHA-256. Customer previews
and direct presentations use temporary loopback files. Each preview follows only the first
block and static first-slide assets, up to 32 files, 4 MiB each and 8 MiB total. Dynamic
artwork may be missing. Larger covers fall back to a placeholder. Opening and direct
playback still request the full publication. A 403 or 404 from object storage triggers
one fresh API permission and version check per transfer. A denied API request stops it.
The app removes temporary viewer files on release and reclaims abandoned viewer sessions
on the next launch. Opening creates or resumes a
working copy independently of workspace editing and publishing permissions.

The publish sheet reads canPublish and decks from GET /api/v1/workspace. Each row supplies
slug, title, headRev, optional customer, editable, optional takenDown, optional unreleased and, for public decks,
optional folderId and folderRevision. Only editable,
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

### Private publishing

비공개로 게시 in 게시 대상 publishes a new deck that only its owner, the editors the owner added and
admins can open. Its address, files and PDF answer 404 for everyone else, and it is in no list,
customer page or search until its owner chooses 공개…. It is unrelated to 초안 게시, the menu command
that publishes the local draft, and to the Markdown drafts of the web dashboard.

- The audience is chosen at the upload, as always, and applies once the deck is public. The platform
  fixes it when it creates the deck.
- New versions of a private deck stay private. The sheet shows the checked box and does not let it be
  changed: only 공개… makes a deck public.
- A deck that is already public cannot take a private version. Its address, lists, files and PDF all
  follow one current version, so the box is off and the sheet says to use a new deck path for a
  private copy. The live version does not change.
- The box appears only when `GET /api/v1/workspace` answers `unreleasedDecks: true`. The app creates
  the deck with `unreleased: true` and uploads nothing unless the reply repeats it, because an older
  platform ignores the field and would publish the deck. Every version of a private deck is sent with
  `unreleased: true`, so the platform refuses it (409 `released`) if the deck became public meanwhile.

### Topic folders

A topic folder (주제 폴더) classifies public decks, for example a folder named Claude. It is
not a customer: it creates no customer and no password, never lists customer decks, and never
changes a deck's address, audience or published versions. The server refuses a new folder whose id
matches a customer, and the sheet keeps customers and folders in separate sections and never
compares them by name. When the server lists folders
(GET /api/v1/folders), 모든 폴더 shows 전체 공개 (누구나 열람) with 미분류 and every topic
folder above 고객 전용. The search field (폴더 또는 고객 검색) filters both. Publishers can type
a name under 새 주제 폴더 이름 and choose 폴더 만들기; the server issues the folder id, and the
same name again returns the same folder. Cancelling the sheet afterwards keeps the folder.

Under 전체 공개 ▸ 미분류, 새 게시 also accepts exactly one folder level, such as
`claude-code/ch2_bedrock`. The folder part is compared with existing folders after NFKC, trimming,
collapsing spaces and lowercasing, by name or id: a single match is reused (`Claude/talk` goes into
Claude), and no match means a new folder, so `claude-code` is a folder apart from Claude. The deck
part has `_` changed to `-` and must then pass the usual deck path rules; its address stays
`/ch2-bedrock/`, without the folder. The summary and the confirmation show the classification
path (전체 공개 / claude-code / ch2-bedrock), whether the folder is new or existing, and the changed
deck path. A new folder is created only after the final publish button, followed by the new deck in
it; cancelling or a refused path writes nothing. Deeper paths, a deck path already used anywhere,
a new folder named like a customer, a reserved or invalid folder name, a path typed inside a topic
or customer folder, and a server without a folder list are refused, never redirected to the root,
another folder or a customer. If publishing fails after the folder was created, the folder stays
and the same path reuses it; the same name never creates a second folder.

A new deck created in a topic folder is filed there. The confirmation and the summary show
전체 공개 (누구나 열람) · 폴더 *name*, the deck's address and the folder listing address
(`/?folder=<id>`). Republishing an existing deck never changes its classification: version
commits carry no folder fields. To reclassify a public deck you can edit, select it and choose
다른 폴더로 이동, then confirm the destination. The app checks the destination in the current
folder list and the deck's latest folder before it sends the move. A failed or conflicting move
is not sent again: the sheet reloads and you choose again. When the server saved the move but its
public listing is late (503 `catalog_pending`), the app reads the deck again instead of resending
and says that the web listing will catch up.

The app stops before uploading if the deck's folder changed since you chose it, if a chosen
folder no longer exists, or if the server no longer offers folders; it never publishes to
another folder or unfiled instead. A server that answers 404 for its folder list keeps the
earlier sheet without topic folders. Any other lookup failure (except an expired sign-in, which
fails the whole sheet) leaves classifications unknown: the sheet does not call decks unfiled,
decks filed in a topic folder are not listed, and topic folders cannot be chosen or changed until
a successful refresh. A saved destination from an earlier version still restores, following an
existing public deck into its current folder.

Contract with the platform (all under /api/v1, authenticated):

- GET /folders returns `{folders:[{id,name}]}` to publishers; the app asks for it only when the
  workspace grants publishing or the user is an admin. Ids match `^[a-z0-9][a-z0-9-]{0,59}$` and
  are issued by the server; the app never derives an id from a name. The server accepts names that
  start with a letter or digit and use letters, digits, spaces, `.`, `_`, `+` and `-`, up to 60
  characters, and answers 400 otherwise.
- POST /folders `{name}` answers 201 or, for the same name again, 200 with `{id,name}`. A 409
  with code `folder_limit` (too many folders) or `folder_taken` (another spelling, a reserved
  name or a customer) has its own message; any other 409 keeps the general name-conflict message.
- Workspace rows and GET /decks/{slug} carry optional `folderId` and `folderRevision`; a missing
  `folderId` is unfiled and a missing `folderRevision` is 0.
- POST /decks carries `folderId` only for a new deck in a topic folder; unfiled and customer
  decks omit it. Its 201 response echoes the deck's `folderId`, which the app compares with the
  chosen folder before uploading.
- PUT /decks/{slug}/folder `{folderId, baseRev, folderRevision}` moves a public deck that has a
  published version (다른 폴더로 이동 is not offered before the first version), using the
  latest headRev and folderRevision from GET /decks/{slug}. `folderId` is a folder id, or JSON
  null only for an explicit move to 미분류.
