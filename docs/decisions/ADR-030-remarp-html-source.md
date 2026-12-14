# ADR-030: One HTML source per Remarp deck

## Status

Accepted (2026-12-11). Supersedes ADR-024 and ADR-028. Implementation is staged; until
stage 6 of the design the compiler and Studio still exist for unconverted decks.

## Context

ADR-024 made Remarp Markdown the source and rejected HTML-first decks because the block,
note and source-review workflow would need replacing. ADR-028 added a Design Studio that
writes visual edits back to Markdown through a source map. The owner now wants decks edited
on screen in the Mac app. One slide lives in three files (`.md`, block HTML, merged
`index.html`) with positional IDs that differ between them, notes are a numbered script
object, and Studio cannot edit `:::html` blocks, which are 82% of slides (286 of 350).
Measured on 2026-12-11, Markdown saves 2-7% of output tokens against the same HTML, and a
one-slide edit costs 1.5-2.6K tokens in a single HTML file against 3-8K today. Nobody else
authors `.md` decks.

## Options Considered

1. **Keep Remarp; add in-place text edits that patch the `.md`**: cheapest, but the 82%
   `:::html` share stays out of reach and three copies remain.
2. **One HTML source per deck (chosen)**: stable IDs, in-slide notes and a shared framework
   make the file directly patchable by the app and by Claude; the compiler, Studio and the
   VS Code extension are rebuilt or removed.
3. **New decks only**: least work, but two formats and per-deck framework copies stay.

## Decision

A deck is one `index.html` source plus assets (format v1): `data-rp-id` on slides and edit
units, notes in `<aside class="notes">`, blocks and catalog data in the HTML, slide scripts
bound to their own slide through `Remarp.onSlide`, never by position. The framework is shared by version under a relative
`_fw/<ver>/` path that the platform and the Mac app resolve. On-screen edits cover text,
token styles, order and predefined parts within the flow layout; free positioning is out.
Existing decks are converted from their built output and remaining sources after the platform
cutover, once a one-deck pilot passes screen parity.

## Consequences

The `.md` compiler, Marp converter, Studio and the VS Code extension are removed; the checker
and measurer work on HTML; the skill and `slide-fix` guidance are rewritten. The Mac app
drops its Python compile path and must read v1 decks before public decks convert. Number-keyed
framework APIs are gone, so deck scripts cannot depend on slide position. The ADR-024 ban on a
general-purpose layout DSL becomes moot rather than reversed: there is no DSL.

## References

- [Design](../superpowers/specs/2026-12-11-remarp-html-source-design.md)
- [ADR-024](ADR-024-remarp-source-contract.md), [ADR-028](ADR-028-remarp-design-studio.md)
