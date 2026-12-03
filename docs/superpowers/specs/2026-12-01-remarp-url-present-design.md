# Remarp for Mac: present from a URL

Date: 2026-12-01. Status: approved by the user the same day. Scope: `tools/remarp-mac`.

## Intent

Presenters publish decks built with the `reactive-presentation` skill to the web (for example
`https://www.atomai.click/claude-code-workshop/20261116/reactive/01-ch1-how-it-works.html?theme=dark#1`).
They want to open such a URL in the Mac app and present it directly, without downloading it,
after a check that the deck is usable.

## Decisions (user)

- Present live from the URL; nothing is downloaded into a working copy.
- Check the URL before opening it.

## Behaviour

- **URL 열기…** (⇧⌘O) in the File menu, the toolbar and the empty state asks for an address
  (prefilled from the clipboard when it holds one). The query string (`?theme=dark`) is kept;
  the fragment is dropped, so a session starts at slide 1.
- Checks, shown before opening:
  - Blocking: the scheme is `https` (or `http` to `localhost`, `127.0.0.1`, `::1`); the page
    answers 200 within 20 s; it is at most 20 MB; it is Remarp HTML (`generator` meta); it has at
    least one slide.
  - Warning: every resource the HTML references directly (`common/*.js`, styles, images)
    resolves against the page URL and answers 2xx. Missing ones are listed and the user may open
    anyway. Remote references (fonts from a CDN) are not checked.
  - Info: how many slides have speaker notes.
- An opened URL deck is presentation-only. Slides, notes with ↓ following, the step cue,
  thumbnails, stage mode and the pen work as for a built HTML file. The status bar says the deck
  is online and needs the network.
- Recent lists URL decks next to working copies; reopening one runs the checks again.
  Thumbnails are cached by a hash of the page, so they are rebuilt when the page changes.

## Constraints

- The Rust core keeps its no-HTTP-client rule: Swift fetches; the core reads titles, notes and
  references from the fetched HTML with the existing parsers.
- Deck pages get no native bridge; navigation stays inside the deck's folder on its host.
- Scripts that load files at run time (for example `assets/stepviz.js`) cannot be checked ahead;
  the browser loads them while presenting.

## Approaches considered

1. Present live from the URL with checks (picked by the user).
2. Download the deck and its resources (including run-time loads found through Resource Timing)
   into a working copy and present offline. Safer on a bad network; the user did not want it.
