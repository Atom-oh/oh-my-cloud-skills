# Remarp Mac: presenting HTML decks not built by Remarp

Date: 2026-12-11. Status: approved by the user 2026-12-11; builder-check rulings marked inline.

## Intent

The user wants to present, on this Mac, single-page HTML decks that were not built by
reactive-presentation. The decks are local files or web addresses, and the app must present them
the way it presents a Remarp deck: a slide list, a stage that follows the deck, presenter notes, and
the presenter window with the next slide, timer and step keys. The original files stay exactly as
they are. Sharing or publishing these decks is not part of this work.

Today the app refuses them. `htmldeck::is_remarp_html` gates both the local import
(`library.rs` `import_html`) and the URL check (`URLInspector.inspect`). Even past that gate, every
view drives the page through the Remarp runtime object `deck` (`showSlide`, `currentSlide`,
`totalSlides`, `nextVisibleIndex`, `handleNavigationAction`, `hideSidebar`). A foreign deck has no
such object.

## The three decks the user gave (acceptance cases)

| Deck | Slides | Current-slide marker | Notes | Navigation the page itself handles |
|---|---|---|---|---|
| `~/Downloads/AWS-Context-First-Call-Deck-v2.0.html` (4.3 MB, one file) | 36 `.slide` in `#deck` | class `on` | `<aside class="notes">` per slide | keydown on `window` (→, PageDown, space, ←, PageUp, Home, End), `hashchange`, `#n` |
| `~/Downloads/toss-securities-reinvent2026-deck.html` (0.5 MB) | `.sl` in `#stage` | class `on` | none | keydown on `document` (→, PageDown, space, Enter, ←, PageUp, Backspace, Home, End), click halves, reads `#n` only at load (no `hashchange`) |
| `https://d1ltd6favhuuo5.cloudfront.net/` | 20 `.slide` | class `active` | `<template class="notes-src">` (HTML) | keydown, `hashchange`, `#slide.step`, click builds by `data-step`, `img/` images, a Korean/English toggle |

These files are the user's own; checks must not depend on them. Tests use small fixtures that
reproduce each pattern (below), and the real decks are an optional manual run.

## Goals

- Open a foreign local HTML file or URL and present it with the same windows and keys as a
  Remarp deck: sidebar list with titles and thumbnails, stage that follows the deck's own moves,
  notes pane, presenter window (current and next slide, timer, step keys, rehearsal).
- Keep each deck's own behavior: its click steps, language toggle, scaling and animations run as
  the page wrote them.
- Notes found in the page are shown, and editing them works as it does for a built Remarp deck
  (a per-Mac override through `NoteOverrides`), never by writing to the deck.
- A deck whose slides cannot be found is refused with a clear message, never opened half-working.

## Non-goals

- Changing, rebuilding or re-saving the original file, or exporting a converted copy.
- Editing slide content (the inspector stays read-only, as for any presenting-only deck).
- The pen and magnifier (they need Remarp's `DeckPen`); the toolbar shows them unavailable.
- Rich note rendering (`↓` step marks, `[요약]` layers) beyond what the notes text contains.
- Decks made of several HTML pages, or decks whose slides are drawn on a canvas.

## Anti-goals

- A Remarp deck must behave exactly as before; the adapter never loads where `deck` exists.
- The app must not move slides behind the deck's back (toggling classes itself): the page's own
  state (its slide counter, current step) would drift from what it shows.

## Approaches

- **A. Generic adapter that drives the deck's own controls (chosen by the user).** A script finds
  the slide group by shape, reads the current slide from what is visible, moves with the keys the
  page already handles and jumps through the `#n` address. Works for unseen decks of the same
  shape; a wrong guess must fail loudly.
- B. One profile per deck family (exact selectors and moves per pattern). Certain for the three
  decks, but every new family needs code.
- Rejected: the app toggling slide classes itself (breaks the page's own state, see anti-goals).

## Design

### 1. The adapter: `app/compat.js`

Injected into every deck view (editor stage, presenter current and next, thumbnails) next to
`presenter.js`, after the page's scripts have run. A page is a Remarp deck when
`typeof deck.showSlide === 'function'`; then the adapter does nothing. Testing only that `deck`
exists is wrong: an element with `id="deck"` (the AWS acceptance deck has one) makes `window.deck`
exist. The adapter never overwrites a page global. It installs `window.__remarpDeck`, and the app's
calls go through one accessor that resolves to the Remarp `deck` or to the adapter (the stage
readiness check in `DeckView` included). The adapter has the members the app calls:

- `describe()` → `[{title, notes}]`, one entry per slide, or `null` when no slide group is found.
- `totalSlides`, `currentSlide` (getters, recomputed from the page each time).
- `showSlide(i, animate)` → jump to slide `i`.
- `handleNavigationAction(a)`: `next`/`down` and `prev`/`up` press the page's next or previous
  key once, so click steps advance one at a time as the page defines them.
- `nextVisibleIndex(i, dir)` → `i + dir` inside the deck, otherwise `-1`.
- `hideSidebar()` → no-op.

**Finding the slides.** Among elements carrying a class token (or `section` elements), consider
groups of at least two siblings under one parent in which exactly one member is shown (computed
`display` not `none`, `visibility` not `hidden`, non-zero size, opacity above 0) and the rest are
hidden. A slide fills the deck: the shown member must cover at least half of the page's largest
visible box, which rules out step-reveal cells, tabs and carousels inside a slide. Among the groups
left, take the largest; preferred names (`slide`, `sl`, `section`) break ties. No such group →
`describe()` returns `null`.

**Self-test.** The probe (section 2) presses next once on its own offscreen copy and requires that
the shown member of the same group changes, or that the page revealed a step and a second press
does (up to a few presses for a slide with steps). Otherwise the deck is refused as "no slides
found". The notice of an opened deck states the count found ("슬라이드 N장을 찾았습니다"); there is
no separate confirmation dialog. *(Builder-check ruling.)*

**Current slide.** The index of the shown member of that group.

**Moving.** Next/previous dispatch a `keydown` (`ArrowRight` / `ArrowLeft`, with the matching
`key`, `code` and `keyCode`) on `document`; it bubbles to `window`, so both listener styles in the
acceptance decks receive it. A jump sets `location.hash = '#' + (i + 1)` and checks the result; when
the shown slide does not change (a page that reads `#n` only at load), it presses `Home` and then
next until slide `i` is shown, bounded (for example 50 presses per slide) so a deck that ignores
keys cannot loop.

**Titles and notes.** Title: the slide's `data-title`, else its first `h1`–`h3` text, else
`슬라이드 n`. Notes, first match per slide: `aside.notes`, `template.notes-src` (its content's text),
`[data-notes]`, `.notes`. Text keeps line breaks; markup is dropped.

**Note editing.** An edited note is an override keyed as today (authored note plus title), so the
same `NoteOverrides` path applies unchanged.

### 2. Opening a foreign deck

- **Detection runs in WebKit, once, in one place** (`compat.js`). The core cannot see CSS
  visibility, so it stores what the app hands it instead of guessing from markup.
- **Local file.** `ImportController` asks the core whether the file is Remarp (`read_html` already
  answers this). If it is not, the core stages the page and the local files it references into a
  new, not yet current generation of a working copy, as it does for a built Remarp deck without its
  source. The app probes that staged copy, the one the audience will see under the same offline
  policy, in an offscreen `DeckView` with the adapter. It then either discards the staging (no
  slides) or commits it with the probed slides as presenting-only, with the notice "Remarp로 만든
  HTML이 아니라 발표 전용으로 열었습니다. 슬라이드 N장을 찾았습니다." The original file is only read.
- **Remote resources in a local file** *(builder-check ruling)*. The copy stays offline under the
  existing policy; this work does not open network access for copies. Remote font stylesheet links
  (`fonts.googleapis.com` and other `<link rel="stylesheet">` to fonts) are removed, as the compiler
  already does for `common/theme.css`; the page falls back to its local fonts. Any other remote
  stylesheet, script or image refuses the import with its address, as the existing check does. Files
  a page loads only at runtime (`fetch`, image paths built in script) are not discovered; they fail
  to load in the copy. A deck that needs them is presented from its web address instead.
- **Security policy insertion.** `with_policy` must insert the policy into any `<head ...>` tag,
  with or without attributes, or create a head when the page has none. Today it only matches a
  literal `<head>`, so such a page would get no policy at all. *(Builder-check finding.)*
- **URL.** `URLInspector` accepts a non-Remarp HTML page instead of rejecting it, keeps the existing
  checks (allowed address, HTTP 200, HTML type, 20 MB cap, missing local references as warnings),
  then the same offscreen probe, loading the address as the presenter will, supplies the slides
  before the deck opens.
- **Reload** of a foreign local copy repeats the probe against the original file.
- **No slides found:** "이 HTML에서 슬라이드를 찾지 못해 발표할 수 없습니다." No working copy is
  left behind and the window keeps showing what it showed before.

### 3. Presenting

Nothing changes in the presenter flow: it calls the same `deck.*` members. `presenter.js` already
returns `null` for cue, rich notes and pen when the Remarp runtime is absent, so the presenter shows
plain notes, follows steps by press count, and shows the pen unavailable. The page's own chrome
(its prev/next buttons, counter, notes panel) stays visible in the audience window in this version.

### 4. Language toggles

Titles and notes are read once, in the language the page opens in, and stored. A deck that switches
language while presenting (the CloudFront deck) shows the switched slides, but the sidebar and notes
keep the opening language, and note edits stay keyed to that text. *(Builder-check ruling.)*

## Tests

- Fixtures under `tools/remarp-mac/tests/fixtures/foreign/`, one small page per acceptance pattern:
  `on-class-aside-notes.html` (window keydown, hashchange), `on-class-no-hashchange.html` (document
  keydown, hash read only at load, no notes), `active-class-steps.html` (template notes, `data-step`
  builds, hashchange, an `img/` image).
- A Swift check (`ForeignDeckCheck`, run by `scripts/check.sh`) loads each fixture in a `DeckView`
  with the adapter and asserts: `describe()` titles and notes, `totalSlides`; `showSlide(i)` lands on
  slide `i`; `next` advances and `prev` goes back; on the steps fixture `next` reveals a step before
  changing slide; a page with no slide group gives `null`; a page whose only one-shown group is
  small widgets inside a single slide is refused; a page with `<div id="deck">` still gets the
  adapter; a Remarp fixture keeps its own `deck`.
- Opening: a local foreign fixture imports presenting-only with its slides and leaves the original
  byte-for-byte unchanged; a remote font stylesheet is removed from the copy and a remote script
  refuses the import; `with_policy` covers `<head lang=..>` and a page without `<head>`; a page without slides is refused and leaves no working copy; the URL path
  accepts the fixture served by the existing local test server.
- Manual: set an environment variable to the user's real decks and run the same check against them.

## Left to the builder

The exact visibility test, bounds and timing for the key-press fallback, the offscreen probe's
time limit, how `compat.js` is bundled next to `presenter.js`, and the core call that carries the
probed slides.
