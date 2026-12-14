# Remarp deck format v1

A v1 deck is one `index.html` plus its assets. Slides, notes, block boundaries and catalog data live in that file. The framework is shared and served from `_fw/<ver>/` (today `_fw/4.0/`). `_fw` is a reserved name inside a deck folder.

## Deck folder

```
<slug>/
  index.html        source and served page
  deck.css          optional deck styles
  deck.js           optional deck script shared by several slides
  theme/            optional PPTX theme (theme-override.css, logos)
  assets/           images, icons, diagrams
```

## `index.html`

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

Every list container (`data-rp-list`) also carries a `data-rp-id`. A list container is never `.slide-body` itself, because fit wraps the body's children in `.fit-box`; put the list on an element inside the body, as above.

## Tools

The scripts are in the skill's `scripts/` folder.

- IDs: write new elements without `data-rp-id` and run `python3 scripts/remarp_deck.py ids <deck-dir>`. It adds an ID to every edit unit that lacks one, replaces malformed IDs and repairs duplicates in place. IDs are filled by this tool; do not invent them by hand.
  - `--base <previous index.html>` decides which copy of a duplicated element keeps its ID: the one whose markup matches the base.
  - `--check` writes nothing and exits 1 when changes are needed.
  - Exit codes: 0 done (or nothing to change), 1 changes needed under `--check`, 2 an input error (no or unreadable `index.html` or `--base`, not UTF-8, bad `data-rp-fw`), 3 a duplicate it cannot decide. On 3, pass `--base`, or delete `data-rp-id` from the copy that should get a new ID and run `ids` again.
- Preview: `python3 scripts/remarp_deck.py serve <deck-dir>`. It serves `_fw/<ver>/` from the shared framework; `python3 -m http.server` does not, so the deck would load without its framework.
- Check: `python3 scripts/check_deck.py <deck-dir>` for the static rules, then `python3 scripts/measure_deck.py <deck-dir>` for the rendered layout. The measured gate enters each slide through the framework and measures every step its `steps.down` consumes.

## Document shape and head

- `<html lang="…" data-rp-format="1" data-rp-fw="<ver>">`, where `<ver>` matches `^[0-9]+\.[0-9]+$` and `lang` is not empty. The head carries `<meta name="generator" content="remarp">`.
- `_fw/<ver>/theme.css` is an active stylesheet (`rel="stylesheet"`, not `alternate`, not `disabled`). `_fw/<ver>/remarp.js` and `deck.js` are synchronous classic scripts in `<head>`: no `defer` or `async`, and no `type` other than a JavaScript MIME type.
- Relative order: `_fw/<ver>/theme.css` comes before `theme/theme-override.css` and `deck.css`; `_fw/<ver>/remarp.js` comes before `deck.js`. Other head elements may sit anywhere.
- Every `_fw/` reference uses the `data-rp-fw` version and is the relative `_fw/...`, never `/_fw/` or `./_fw/`.
- `data-rp-modules` is a space-separated subset of `detail nav pen`. `detail` or `nav` implies `overlay`. A missing attribute loads none of the three. Quiz, presenter, animation utils and fit are always on.

## Configuration meta

| Meta | Meaning |
|---|---|
| `rp:footer` | Footer text |
| `rp:header` | Header text; stored, not rendered (as in the old framework) |
| `rp:logo`, `rp:logo-dark` | Paths relative to the deck |
| `rp:pagination` | `true` or `false`; default `false` |
| `rp:sidebar` | Default `true` |
| `rp:pen` | Default `true`; the pen needs both `pen` in `data-rp-modules` and `rp:pen` not `false` |
| `rp:keys` | JSON object of key bindings |

`rp:` meta may sit anywhere in `<head>`; the framework reads it at `DOMContentLoaded`.

Catalog meta: `<title>`, `rp:description`, `rp:duration` (integer minutes), `rp:level` (integer) and `rp:date` (`YYYY-MM-DD`). There is no `rp:tags`; catalog tags come from the block titles.

## Blocks and slides

- `<div class="rp-block" data-rp-block="<name>" data-rp-title="<text>" data-rp-minutes="<int>">`, where `<name>` matches `^[0-9]{2}-[a-z0-9-]+$`. CSS: `.rp-block { display: contents; }`.
- A block is a direct child of `.slide-deck`; every slide is a direct child of a block.
- A slide is an element with class `slide`: `<section>` in new decks, `<div>` in converted decks.

## IDs and edit units

- `data-rp-id` matches `^[a-z][a-z0-9]{3,5}$` and is unique in the document. The leading letter keeps an ID from looking like a `#<number>` address.
- `remarp_deck.py ids` generates them (4 random characters, up to 64 tries; then 5; then 6, from a CSPRNG). Leave new elements without an ID and run it; see Tools.
- Each edit unit carries `data-rp-id`: every slide; the tags `h1`-`h6`, `p`, `li`, `td`, `th`, `figcaption`, `blockquote`, `dt`, `dd`; any element whose class list contains `card`; any element with `data-rp-part` or `data-rp-list`. A `.rp-block` is addressed as `block:<name>` instead.
- Nothing inside `aside.notes`, `script`, `style`, `svg`, `canvas`, `template` or `.rp-detail-store` is an edit unit.
- An edit unit needs an explicit end tag. An implied close such as `<p>a<p>b` is `UNIT_UNCLOSED`.

## Lists and parts

- `data-rp-list` is a boolean attribute. Every element child of a list carries `data-rp-part` and `data-rp-id`.
- A `.rp-block` is implicitly a list of part `slide`.
- Parts are `card`, `item` (`li`), `row` (`tr`) and `slide`. Their templates live in `framework/<ver>/parts.html` as `<template data-rp-part="<name>">` with `data-rp-id="@"` placeholders.

## Token classes and styles

- `colour`: `text-blue`, `text-green`, `text-orange`, `text-pink`, `text-purple`, `text-red`. `size`: `rp-size-sm`, `rp-size-lg`, `rp-size-xl` (`--text-sm`, `--text-lg`, `--text-xl`). `emphasis`: `rp-em` (`font-weight: 700`). An element carries at most one class per group.
- The rules read scanner attributes, the deck's inline `<style>` and `deck.css`. Any `style` attribute is `INLINE_STYLE`; any raw `#hex`, `rgb(`, `rgba(` or `hsl(` colour is `RAW_HEX` or `RAW_RGBA`. Use `var(--...)` tokens without raw fallbacks: there is no `var()` fallback exemption, so `var(--accent, #ff9900)` is `RAW_HEX`. These fail in a new deck and warn when `<html>` carries `data-rp-legacy-style`.
- `document.getElementById` in a slide script is `DOC_GET_BY_ID`: FAIL, or WARN under `data-rp-legacy-style` or in a script carrying `data-rp-legacy`. Find elements from the slide: `slide.querySelector(...)`.

## Notes

- At most one `<aside class="notes">` per slide, as a direct child of the slide.
- Content is text plus `p`, `br`, `em`, `strong`, `ul`, `ol` and `li`. An optional `data-timing` works as on `template.notes`.
- The note is plain text: `p` and `li` boundaries and `br` become line breaks (runs collapsed, trimmed); a note without them is `aside.textContent.trim()`. It is `{text, timing}` when `data-timing` is set.
- The aside is never rendered. It is kept out of search, fit and measurement. In sidebar thumbnails and presenter preview clones it is emptied, not removed, so child-index paths stay valid.
- Keep the `↓` step markers. Notes narrate; do not tell the presenter to operate the deck.

## Slide scripts

`Remarp.onSlide(scriptOrSlide, { enter(slide), leave(slide), steps: { down(slide), up(slide), state(slide) } })`.

- Given a `<script>`, it binds to `script.closest('.slide')`. Registrations made before `init` are queued.
- `steps.down` and `steps.up` return `false` to fall through to the next or previous slide; any other return value consumes the step. `steps.state` is optional.
- Several registrations on one slide compose: every `enter` and `leave` runs in registration order; the first registration that provides `steps` wins, and a later `steps` on the same slide logs one `console.warn` and is ignored. A registration made after its slide was entered runs only its own `enter`.
- `slide.__canvasStep` keeps working unchanged.
- Removed: `registerSlideAction`, and the `onSlideChange` and `presenterNotes` options. `NUMBERED_API` flags `registerSlideAction`, `onSlideChange`, `presenterNotes:`, `new SlideFramework(` and `slideActions[`. `INDEX_COMPARE` flags comparisons such as `index === 3`.

## Public API and startup

- `remarp.js` runs synchronously in `<head>`, defines `window.Remarp` and constructs `window.deck` at once. DOM work (`init`) runs on `DOMContentLoaded`, or immediately when the document is already past loading. Meta and `data-rp-modules` are read inside `init`.
- `Remarp.onSlide`, `go(indexOrId)`, `current()` returning `{index, id, block}`, `on('change' | 'step', fn)`, `version` (`"4.0"`) and `deck`.

## Addresses

`index.html#<n>` (1-based) or `#<id>`; `?b=<block>` the block's first slide; `?b=<block>#<n>` its n-th slide; `?b=<block>#<id>` resolves the ID deck-wide, whatever the block; `#toc` the table of contents (one row per block in source order, empty blocks included). After resolving `?b=` the framework rewrites the URL to `#<global n>`. An unknown block, number or ID opens slide 1 with one `console.warn`.
