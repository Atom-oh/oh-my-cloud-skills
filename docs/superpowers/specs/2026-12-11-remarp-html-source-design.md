# Remarp: HTML as the deck source

Date: 2026-12-11. Status: direction approved by the owner, details delegated to the coordinator's
recommendations ("네 추천대로해 나는 잘 모르겠어 agent끼리 잘 체크해줘", 2026-12-11). Scope:
`plugins/aws-content-plugin/skills/reactive-presentation`, `tools/remarp-mac`,
`tools/remarp-vscode`, the decks of the `reactive_presentation` repository and its platform.

Supersedes ADR-024 (Remarp Markdown is the source) and ADR-028 (VS Code Design Studio); see
ADR-030. Related: `reactive_presentation` platform design
(`docs/superpowers/specs/2026-12-04-presentation-platform-design.md`) and its namespaces and
BFF design (`2026-12-11-namespaces-bff-design.md`, draft).

## Intent

In the owner's words: "remarp app에서 여기를 바로 수정하면 좋을거 같아서" (edit the deck right
on screen in the Remarp app) and "md가 한단계 더 쓰면서 오히려 토큰소모를 증가시키고 디자인의
다양성을 제한하는 거 같아서" (Markdown adds a layer, costs tokens and limits design).

The goal is editing a deck on screen in the Mac app. Today one slide lives in three places
(the `.md`, the block HTML and the merged `index.html`), and its ID is positional (`s0` in the
block file, `s10` in the merged file), so an element on screen cannot be tied to one stable
place in the source. Design Studio worked around this with a source map over the Markdown, but
`:::html` blocks, which are 82% of slides (286 of 350), are source-only and cannot be edited on
screen.

Measured on 2026-12-11 (Orca workers, 7 decks rebuilt and token-counted): Markdown saves only
2-7% of output tokens against the same HTML; editing one slide costs 1.5-2.6K tokens in a
single HTML file and 3-8K in the current layout. The limit on design comes from the framework
and the quality gates, not from Markdown, and both stay.

## Decided by the owner

- One HTML source per deck. The `.md` path and the Remarp compiler are removed: nobody else
  authors `.md` decks.
- On-screen editing in the Mac app covers text, styles within the `theme.css` tokens,
  reordering, and adding or removing predefined parts.
- Layout stays the current flow layout (grids, cards). No free positioning by dragging.
- Public decks are converted after the DNS cutover (recommendation accepted, below).
- The owner delegated the remaining technical calls: "네 추천대로해 … agent끼리 잘 체크해줘".

## Already decided by the platform design

- After the cutover the platform is the only source of a deck. The Mac app and Claude (CLI)
  take a working copy with `GET …/files`, publish with `POST …/versions {baseRev}`, and get 409
  when the head moved; the app then offers to reload the head and keeps the local copy
  (platform design, "Mac 앱"). "Both edit the same deck" means the same version line, guarded by
  `baseRev`.
- Before the cutover, edits made in git reach the platform by running the import again.

## When decks are converted

- All 12 Remarp decks (including `multi-region-architecture`, the pilot's source) are converted
  after the DNS cutover. From then on git no longer edits decks, so each deck is converted once
  and a re-import cannot bring the old format back. Random IDs are therefore enough.
  `checkpointless-training` is not a Remarp deck and is untouched.
- Conversion runs on a platform working copy: `remarp pull`, convert, check and compare
  screens, publish with `baseRev` (and `--allow-common-changes`, since removing `common/` trips
  today's guard in `platform/cli/remarp_cli/publish.py`).
- The pilot does not wait for the cutover or the namespaces work. Today's platform lists every
  public deck with a head in `catalog.json` and `sitemap.xml` (`platform/api/src/catalog.ts`,
  `listings.ts`), so the pilot is published as a **customer deck** of a test customer `pilot`
  (today the password cookie gate merged in #52; Basic Auth once namespaces stage 1 replaces it) under the slug `multi-region-architecture-v1`. This also proves
  that `_fw` is served before the customer gate. Creating the customer and publishing are writes
  that need the owner's go-ahead. The customer and the slug are deleted after the conversion
  of all decks.
- The skill keeps writing the old format until the cutover. Before it, a v1 deck has no public
  host: GitHub Pages does not serve `_fw`, and the platform has no public domain yet. Rejected: a
  temporary `_fw/` copy in every deck folder.

## Goals

1. Deck format v1: a deck folder is one `index.html` source plus its assets, with stable IDs on
   slides and edit units, notes inside the slide, and block and catalog data in the HTML.
2. Shared framework v4: one copy per version instead of one per deck, served identically by
   the platform and the Mac app.
3. Platform support for v1: storing and serving `_fw`, and reading deck metadata from v1 HTML.
4. An HTML checker: today's `check_deck`/`measure_deck` rules applied to the HTML source, plus
   the ID and format rules.
5. A converter for the 12 existing decks, reading built output and the remaining sources so
   decks that cannot be rebuilt are covered.
6. New authoring guidance: the reactive-presentation skill and agent write and edit v1 HTML
   directly.
7. Removal of the `.md` compiler, Studio, the VS Code extension and the Mac app's compile path.
8. On-screen editing in the Mac app (a separate project; format v1 provides its contract).

## Non-goals

- Free positioning, drag-resizing, styles outside the tokens.
- A web editor (the platform design keeps "no web editor").
- On-screen editing inside canvas animations (stays on the AI path).

## Anti-goals

- A converted deck looks or behaves differently and nobody notices.
- An existing URL breaks (block files, `toc.html`, media, links between decks).
- An editor change lands in another slide or element (unstable or duplicate IDs).
- The framework fails to load while presenting offline.
- Customer or private decks leak through the framework path.
- Creating decks with Claude Code stops working during the transition.
- The owner cannot present a deck in the Mac app at any point of the rollout.

## Constraints

- Public repositories: no account IDs, pool IDs, temporary CloudFront hosts or real customer
  names (use `acme`).
- No em dash or middle dot in deck text.
- Infrastructure changes, deploys and admin writes need the owner's go-ahead and are run by the
  coordinator.
- The Mac app can only be verified on the owner's Mac or a macOS runner. Editing logic lives
  where Linux can test it (the Rust core or the web-layer JS).

## Approaches

| Approach | Trade-off | Decision |
|---|---|---|
| A. Switch at once: format, converter, 12 decks and compiler removal together | Fastest. A format flaw found during editor work means converting 12 decks again | Rejected |
| B. Prove the format on one deck, then switch | Build format, framework v4, platform support, checker and converter; verify screen parity and presenting on one deck; then convert all | Chosen (owner: "진행") |
| C. Only new decks use the new format | Least work. Two formats and the `common/` copies stay forever; old decks cannot be edited on screen | Rejected |

Cross-checked on 2026-12-11 by a builder read and two independent reviews (Codex, Claude);
their findings are folded into this version.

## Design

### Deck folder

```
<slug>/
  index.html        the source and the served page
  deck.css          optional; deck-specific styles (today's root common/theme-override.css)
  deck.js           optional; deck-specific script shared by several slides
  theme/            the deck's PPTX theme (today's common/pptx-theme/: theme-override.css, logos)
  assets/           images, icons (assets/aws-icons/), diagrams, extra pages for new decks
  toc.html, NN-*.html   redirect stubs for old addresses (converted decks only)
```

There is no framework copy, block source, `.md` or `_presentation.md`. `_fw` is a reserved name
inside a deck folder. `common/` in today's decks holds both framework files and deck content:
the framework part goes to `_fw`, the content part (`pptx-theme/`, `aws-icons/`) moves into the
deck as above, and `line-art-scene/` (code) becomes a framework module.

### `index.html`

```html
<!DOCTYPE html>
<html lang="ko" data-rp-format="1" data-rp-fw="4.0">
<head>
  <meta charset="utf-8">
  <meta name="generator" content="remarp">
  <title>멀티 리전 아키텍처</title>
  <meta name="rp:description" content="…">
  <meta name="rp:duration" content="120">
  <meta name="rp:level" content="300">
  <meta name="rp:date" content="2026-11-20">
  <link rel="stylesheet" href="_fw/4.0/theme.css">
  <link rel="stylesheet" href="theme/theme-override.css">
  <link rel="stylesheet" href="deck.css">
  <script src="_fw/4.0/remarp.js"></script>
  <script src="deck.js"></script>
</head>
<body>
<div class="slide-deck">
  <div class="rp-block" data-rp-block="01-overview" data-rp-title="개요" data-rp-minutes="25">
    <section class="slide" data-rp-id="k3f9">
      <div class="slide-header"><h2 data-rp-id="a81c">멀티 리전 장애 조치</h2></div>
      <div class="slide-body">
        <div class="columns" data-rp-list data-rp-id="m4q7">
          <div class="card" data-rp-id="b20e" data-rp-part="card">…</div>
        </div>
      </div>
      <aside class="notes">여기서 RTO 숫자를 먼저 묻습니다. ↓ 다음 단계에서 그림을 엽니다.</aside>
      <script>Remarp.onSlide(document.currentScript, { enter(slide) { /* … */ } });</script>
    </section>
  </div>
</div>
</body>
</html>
```

- **Framework load order**: `remarp.js` and then `deck.js` load synchronously in `<head>`, so
  `Remarp` and deck helpers exist when inline slide scripts run. Registrations are stored and the deck starts on `DOMContentLoaded`.
- **IDs**: `data-rp-id` is 4-6 random lowercase letters and digits, unique within the deck. It
  is on every slide and every edit unit (headings, paragraphs, list items, cards, table cells,
  figure captions). IDs are independent of position, so inserting or reordering never changes
  another ID. A slide script binds to its slide through `document.currentScript` (the framework
  takes the enclosing `.slide`), so the ID appears once and a copied slide carries no stale
  binding.
  - Authors (people or Claude) may omit IDs; `remarp ids` fills missing ones.
  - Duplicates come from copying. The editor's duplicate operation issues new IDs for the copy.
    For duplicates found in a file, `remarp ids` keeps the ID on the occurrence that matches the
    base revision (the last pulled or published version) and renumbers the other; when it cannot
    tell, it fails and asks for a decision instead of guessing. The checker fails on missing and
    duplicate IDs.
- **Notes**: plain text in `<aside class="notes">` inside the slide (paragraphs, emphasis,
  lists only). The `↓` step markers stay. The numbered `presenterNotes` object and its `\u`
  escapes go away.
- **Blocks**: a `.rp-block` wrapper carries the block boundary, title and minutes. The
  framework draws the table of contents and timeline from it, at `index.html#toc`.
- **Catalog data**: `<title>` and the `rp:` meta tags replace the frontmatter. Catalog `tags`
  keep today's meaning, the block titles (`platform/api/src/metadata.ts`), taken from
  `data-rp-title`; there is no free `rp:tags`.
- **Order and parts**: the editor reorders, adds and removes only children of a container
  marked `data-rp-list`. Additions come from the framework's part list (`data-rp-part` names:
  card, item, row, slide and so on).
- **Styles**: on-screen style changes use only the framework's token classes (colour, size,
  emphasis). In new decks inline `style` and raw colours fail the check (today `RAW_HEX` and
  `INLINE_STYLE` are warnings). Converted decks carry `data-rp-legacy-style` and keep these as
  warnings (`vllm-on-eks` alone has 902 `style=` attributes and 643 colour values); the editor
  edits text but locks style on elements with inline style. Cleanup happens per deck when
  needed. (Coordinator call: moving hundreds of styles in the converter makes screen parity
  much riskier.)

### Slide scripts

Most slide scripts find their slide by element id (`getElementById('rpTriSvg')`), but the
framework keys step actions and notes by slide number (`slideActions[slideIndex]`,
`presenterNotes`), a few decks compare numbers (`claude-code-fsi` once,
`eks-migration-from-ecs` `i === 0` twice and `registerSlideAction(6, …)`), and the
`line-art-scene` module calls `registerSlideAction(myIndex(), …)`
(`eks-workload-identity/common/line-art-scene/flowscene.js:326`). After a reorder such code runs
on the wrong slide.

- v4 removes the numbered APIs (`registerSlideAction(n)`, `onSlideChange(index)`) and offers
  only `Remarp.onSlide(scriptOrSlide, {enter, leave, steps})`.
- `line-art-scene` is ported to `onSlide` as a v4 module.
- Shared scripts that each block pasted in (for example the glossary tooltip `__rpTips`,
  repeated per block in the merged `ai-agent-cases/index.html`) move once into the framework or
  `deck.js`.
- The checker fails on calls to numbered APIs and on `index === <number>` comparisons.
- New slide scripts look up their elements inside the slide they receive
  (`slide.querySelector`), not document-wide by HTML `id`; the checker fails on
  `document.getElementById` in new slide scripts. Converted decks keep their legacy `id` lookups
  (the pilot's calculator, `multi-region-architecture/index.html:2611`), so the editor's duplicate
  operation is offered only for slides without a script; a copied interactive slide would
  otherwise drive the original's controls.

### Shared framework v4

- The 13 copies of `slide-framework.js` (12 decks and the hub) come in 9 versions
  (`md5sum */common/slide-framework.js common/slide-framework.js` in `reactive_presentation`).
  v4 starts from the skill's `assets/`, the maintained source: it already carries the Korean
  IME fix (`getKeyAction(key, code)`) and, checked 2026-12-11, is a superset of every deck copy
  by methods, constructor options and module files. The deck copies add only deck content
  (`pptx-theme/`, `aws-icons/`, `theme-override.css`) and `line-art-scene/`. `assets/` itself
  stays unchanged until stage 6, because the compiler and old-format decks use it.
- Versions live at `_fw/<major>.<minor>/`. A deck pins its version with `data-rp-fw`. A
  published version never changes; a fix ships as a new version.
- **Path resolution**: decks use the relative path `_fw/4.0/…`. A root-absolute `/_fw/` does
  not resolve in the Mac app, whose loopback server serves decks under a random path segment
  (`core/src/server.rs`).
  - Platform: the edge rewrites `/<any path>/<slug>/_fw/<ver>/<file>` to the shared object
    `_fw/<ver>/<file>`, before the customer and login gates (`platform/lib/edge/router.js`,
    including the customer branch). The framework is public, so serving it under a customer
    path leaks nothing. This is an explicit exception to the Pages-parity rule that answers 404
    for `_`-prefixed segments (R21 in `router.js`). The namespaces design adds `_fw` to its
    reserved names.
  - Because this route runs before the gates, its path match is the security boundary. It
    accepts only `<ver>` matching `^[0-9]+\.[0-9]+$` and `<file>` made of `[A-Za-z0-9._-]`
    segments joined by single `/`, with no `.` or `..` segment, no percent-encoded `/`, `\` or
    `.`, and an undecodable URI refused (the gap parked from the customer-decks work: today
    `hasDotDotSegment` passes a URI it cannot decode, `router.js:36`). Anything else falls through
    to the normal gated routing. The fix lands with or before stage 2, and the customer-decks
    traversal probes are rerun against `_fw` paths under a customer prefix.
  - Mac app: the app bundle carries the v4.x versions released with it; when a deck pins a newer
    version, the app downloads it once from the platform and caches it. Offline, a cached or
    bundled version is used; a version the app has never seen is reported when the deck opens.
  - GitHub Pages: not served there (see "When decks are converted").
- **Screen parity**: when a deck moves to v4, the original build and the converted deck are
  captured in the same browser, slide by slide and step by step, and compared. A deck over the
  threshold is not switched until the cause is fixed.

### Platform support (`reactive_presentation/platform`)

- Storage: a new admin-only publish kind `fw` writes `_fw/<ver>/…`. It is write-once: a version
  that exists is refused unless every byte is identical (today's `publishStatic` overwrites and
  accepts only `static`, `meta` and `hub`, `platform/api/src/versions.ts`).
- Edge: the `_fw` rewrite above.
- Metadata: for a deck whose `index.html` has `data-rp-format="1"`, the version commit reads
  title, description, duration, level, date, blocks and minutes from that HTML instead of
  `_presentation.md` (`versions.ts`, `metadata.ts`). The CLI keeps today's slug rule (explicit slug, pulled slug or folder
  name, `platform/cli/remarp_cli/cli.py`) and no longer requires `_presentation.md`.
  takes blocks and minutes from the same metadata.
- Entry: conversion sets the deck's `entry` to `index.html` (today `vllm-on-eks` is entered at
  `toc.html`).

### Converter

- Inputs, all present in a platform working copy: the merged `index.html` (slides, notes,
  scripts, head insertions such as GA4); the block HTML files and `toc.html` for block
  boundaries (the merged file has no block markers: the pilot has 4 `title-slide`s for 5
  blocks); `_presentation.md` and block frontmatter for titles, minutes and catalog values.
  `eks-observability-ops` has a table-of-contents `index.html`, block HTML and no frontmatter:
  its metadata goes into the conversion report for a person to fill. The NUL characters in
  `eks-hybrid-nodes` are fixed during conversion.
- It assigns IDs, moves `presenterNotes` into each slide's `<aside>`, rewrites number-keyed
  scripts to `onSlide`, dedupes repeated shared scripts, splits `common/` into framework (to
  `_fw`) and content (`theme/`, `assets/aws-icons/`), writes `rp:` meta, and writes the redirect
  stubs.
- How much of this is mechanical is unverified until the pilot. Whatever the converter cannot
  move goes into a conversion report for a person or Claude to fix.

### Old addresses

The edge cannot tell a converted deck from an unconverted one (the KVS value is `d:<vid>` for
both, `platform/api/src/deck-route.ts`), so redirects are per deck, not edge rules.

- A converted deck keeps a small stub at each old block address (`NN-*.html`) and at `toc.html`.
  The stub sends the browser to `index.html?b=<block>` (or `index.html#toc` for `toc.html`)
  keeping the original fragment, with a meta refresh for browsers without script. The framework
  opens the requested slide of that block; it accepts both `#<number>` and `#<id>`. Stubs are
  generated, never edited, and ignored by the editor and the checker's content rules.
- Public addresses of other existing files do not change. `media/`, `images/`, `diagrams/`,
  `blog/`, `demo-guide.html` and the like stay where they are. Links between decks (for example
  `eks-hybrid-nodes` loading `eks-hybrid-nodes-1h/media/*.mp4`) keep working on the platform.
- Non-slide pages that load `common/` (`eks-hybrid-nodes/demo-guide.html`,
  `eks-hybrid-nodes/blog/…`, `claude-code-plugin-marketplace/slides/default.html`) switch to
  `_fw/` with the same screen comparison. Only a page that fails keeps a frozen copy beside it.

### Local work (coordinator call)

- `remarp serve <deck folder>`: a local server that serves a deck's `_fw/<ver>/` requests from a
  local framework copy. Claude Code previews, the checker and screen comparison all use it.
  Opening the folder with `python3 -m http.server` is not supported for the new format; the deck
  repository's `CLAUDE.md` is updated at the switch.

### What is removed or rewritten (this repository)

Removed at the switch (stage 6), in one change with the Mac app's compile path so the macOS
release build keeps passing (`tools/remarp-mac/scripts/build.sh` copies `remarp_to_slides.py` and
`remarp_studio.py` and smoke-tests `compile.py`; `remarp-release.yml` runs it):

- Scripts: `remarp_to_slides.py`, `marp_to_slides.py`, `convert_to_remarp.py`,
  `remarp_studio.py`. The compiler's theme, icon and line-art copy steps get a new owner,
  `remarp assets`, which copies referenced icons into `assets/aws-icons/` and a PPTX theme into
  `theme/`.
- `tools/remarp-vscode` (including Studio) and the implementation behind ADR-028.
- Mac app: `app/compile.py` and the Python dependency, the `.md` import and source-editing
  path.

Rewritten for v1:

- `check_deck.py`, `measure_deck.py` (HTML input); `export_pptx.py`, `extract_pptx_theme.py`,
  `archify_icons.py`, `extract_aws_icons.py` (input only).
- Guidance: `REMARP.md` and the Remarp parts of `SKILL.md`; the `slide-fix`, `line-art-scene` and
  `sketch-diagram` skills; `agents/reactive-presentation-agent.md` (registered in the plugin's
  `plugin.json`); `content-review-agent.md` (its Remarp checks).
- Hooks keyed on `remarp_to_slides.py`: `hosts/claude/aws-content-plugin/plugin.json`,
  `hosts/codex/aws-content-plugin/hook-handlers.json`,
  `.claude/settings.json`.
- Evals and tests: `scripts/eval-skill-behavior.py`, `tests/structure/*`, `evals/`.
- Docs: the `doc-sites` Remarp guide pages and static demos.
- Decisions: ADR-030 supersedes ADR-024 and ADR-028.

### Mac app

Two stages; the owner can present in the app throughout.

- **Reading and presenting v1 (stage 4)**, dual-format, since unconverted decks,
  `checkpointless-training` and local library copies stay in the old format:
  - `core/src/htmldeck.rs`: slides by `data-rp-id`, notes from `<aside class="notes">`.
  - `core/src/build.rs`: the resource rules resolve `_fw/…` from the bundle or the cache instead
    of failing (`resource_files` refuses any reference not in the deck folder). References to
    another deck (`../<other>/…`) are treated like a URL deck's files: they need the network and
    the app says so. Offline, such media (the `eks-hybrid-nodes` demo videos) do not play; this is
    an accepted limit.
  - `core/src/server.rs`: serve `_fw/` from the bundle or cache.
  - `app/presenter.js`: drive v4 through its public API instead of `currentSlide` and
    `slideActions[i]`.
  - `NoteOverrides.swift`: key note edits by slide ID for v1 decks instead of slide index.
  - No app build has been released (no `remarp-v*` release), so v4 has no compatibility layer for
    old app builds.
- **On-screen editing (stage 5, with 2b)**. Only the contract format v1 provides is fixed here:
  - The editor patches the file text located by `data-rp-id`, never the live DOM: the framework
    mutates the DOM at run time (steps, canvas), so saving the live DOM is wrong.
  - One edit is (ID, hash of the value before, new value). A hash mismatch is refused and the
    deck is reloaded.
  - Saving goes to the working copy; publishing carries `baseRev`. On 409 the app offers to
    reload the head and keeps the local copy.
  - Editing logic (text patching, checks) lives in the Rust core or the web-layer JS so Linux can
    test it.

## Stages

Nothing visible on the public site changes before stage 6, which waits for the DNS cutover
(itself waiting on the 2a hub).

1. **Format, framework v4, checker, converter, `remarp serve`, `remarp assets`, edit core**
   (this repository).
   - Edit core: patch-by-ID operations in the Mac app's Rust core (`tools/remarp-mac/core`, testable
     on Linux with `cargo test`): set text, set a token class, reorder within `data-rp-list`, add a
     part, delete, duplicate a script-free slide. Tests assert that bytes outside the edited span
     are unchanged and that the checker passes on the result.
   - Authoring trial: Claude creates a new multi-block v1 deck incrementally (skeleton, then one
     block per edit) and edits one slide in the converted pilot (about 430 KB) by locating its
     ID; tokens are counted against the 1.5-2.6K estimate, which was measured on slide-sized
     reads and writes, not on a file of that size. If whole-file authoring does not work, the
     format gets a per-block authoring answer before stage 6.
   - Done when the checker and edit-core tests pass, the converter converts the pilot deck locally
     with a conversion report, and the authoring trial is recorded.
   - Scope note (coordinator call under delegation, 2026-12-11, after the plan reviews): stage 1
     covers what the pilot needs. The rewrite of number-keyed scripts, the dedupe of repeated
     shared scripts, the `line-art-scene` port (framework 4.1) and the migration of non-slide pages
     to `_fw` land before stage 6. Until then the converter reports each of these inputs as an
     error (non-slide pages keep a frozen copy of what they load), so no deck converts without
     them silently.
2. **Platform support** (`reactive_presentation/platform`): `fw` publish kind, the edge `_fw`
   rewrite with its strict path match and the traversal fix, metadata from v1 HTML. Deployed with
   the owner's go-ahead.
3. **Pilot**: `multi-region-architecture` converted and published as
   `multi-region-architecture-v1` for the test customer `pilot` on the temporary domain. Screen
   parity passes; a `_fw` file loads under the customer path without the gate's credentials while
   the deck itself stays gated. The conversion report states editable coverage: edit units with
   IDs, slides with a `data-rp-list`, style-locked elements. The edit-core operations run on the
   pilot.
4. **Mac app reads and presents v1**, dual-format; checked on the owner's Mac.
5. **On-screen editing in the Mac app** (with 2b), built and checked on the pilot deck. This
   comes before the switch so the owner's goal is proven before anything irreversible.
6. **The switch, at or after the DNS cutover**: convert all 12 decks on platform working copies
   (the pilot's result is redone on the current head of `multi-region-architecture`), set entries,
   switch the skill, agents, hooks, evals and docs, remove the compiler, Studio and the Mac compile
   path, update the deck repository's `CLAUDE.md`, delete the pilot slug and customer. Gated on
   stages 3-5.

## Left to the builder

- ID length and alphabet; the exact list of elements that count as edit units.
- Token class names and the contents of the part list.
- The threshold and tool for screen comparison.
- The stub format details and the `?b=` parameter name.
