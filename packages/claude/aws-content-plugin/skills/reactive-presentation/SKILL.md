---
name: reactive-presentation
description: "Create interactive HTML presentation slideshows with Canvas animations, quizzes, light/dark themes, keyboard navigation, and screenshot-based PPTX export (editable/native PPTX is the aws-light-fcd skill). Deploy to GitHub Pages. Use when user asks to: create interactive/web slides, build an HTML presentation, make a web slideshow, training slides, Canvas animation slides, export web slides to PowerPoint images, or mentions 'reactive presentation'. Supports PPTX template theming and Remarp markdown content authoring. Supports multi-block training sessions (30min-3hr), technical deep-dives, and workshop content."
allowed-tools:
  - Read
  - Write
  - Edit
  - Bash
  - Glob
  - Grep
---

# Reactive Presentation

Build interactive HTML slideshows deployed via GitHub Pages. The Python compiler generates pure HTML/CSS/JS with a shared framework (nav, animations, quizzes). **Remarp markdown is the source; HTML is generated output.** Use it for structured training decks with notes and repeatable edits. Complex visuals belong in existing HTML/script/Archify source blocks; manual HTML is an explicit legacy mode.

> `{skill-dir}` = `{plugin-dir}/skills/reactive-presentation`. New to Remarp? See [REMARP.md](REMARP.md).
> **Detailed authoring rules, tables, and copy-ready templates live in [references/authoring-rules.md](references/authoring-rules.md)** (validation rules, Forbidden AI-tells, Interactive patterns/tab templates, Slide Type decisions, HTML Architecture). Read that document when actually authoring or validating slides.

## Workflow (9 phases)

### Phase 1 — Theme Setup (optional, when a PPTX is provided)
```bash
python3 {skill-dir}/scripts/extract_pptx_theme.py <pptx_path> -o {repo}/common/pptx-theme/
```
Output: `theme-manifest.json` (colors/fonts/logos/footer/layout) · `theme-override.css` · `images/`. Manifest mapping → `_presentation.md`: `slide_size.aspect_ratio`→`ratio`, `footer_text`→`theme.footer`, `logos[0]`→`theme.logo`. Copy `theme-override.css` into `common/`. Details: [references/pptx-theme-guide.md](references/pptx-theme-guide.md). (AWS icons are auto-copied by the build, referenced icons only — manual extraction is unnecessary.)

### Phase 2 — Content Authoring
**Copy style**: do not use em dashes (U+2014) or middle dots (U+00B7/U+30FB) in authored presentation text, including titles, labels and speaker notes. Use natural sentences, commas, colons, parentheses or separate lines. Apply this when adapting templates too; see [authoring-rules.md §2](references/authoring-rules.md#2-forbidden--ai-slide-tells).

**Audience explanations**: apply [authoring-rules.md §4, Audience-aware explanations](references/authoring-rules.md#audience-aware-explanations) to first-use terms/acronyms, charts and quotations. L100/L200 explanations need plain meaning and relevance or an example; use short hover summaries plus richer details where needed, with essential meaning visible in exports.

**Planning** (don't re-ask what the brief, existing documents, or MEMORY.md already answered — ask only about what's missing):
- Topic & audience / Duration (20-35 min per block + 5 min break) / Target repo (default `~/reactive_presentation/`) / Language (KO/EN, technical terms in English) / Aspect ratio (default 16:9)
- **Design refs**: check whether a reference design exists (PPTX/PDF/image/existing presentation path) → if provided, extract branding+layout (`.pptx`=Phase 1, `.pdf`/image=visual layout reference). Also auto-search `~/oh-my-skill-tester/` for existing presentations and present a list. If none, use a CSS-only cover + default theme + **manually set footer/logo in `_presentation.md` (required)**.
- Collect required frontmatter fields: `speaker`{name,title,company} (stored/reused via MEMORY.md, can be omitted), `level` (100-400), `quiz` (true/false — no reasonable default, so confirm if not in the brief; if not included, substitute Key Takeaways), `duration` (must match the sum of block durations)

**Design plan (2-pass before writing)**: read [references/design-direction.md](references/design-direction.md), set a Subject/Palette/Type/Signature plan, then go through the anti-default self-critique (§3 Pass 2) before starting to write.
Theme choice: default (AWS console light) · `theme: { mode: dark }` (squid-ink night) ·
`theme: { preset: paper }` (older warm look, only when deliberately chosen) · `theme: { name: aws-2026 }` (bundled AWS 2026 design; your own named themes can live outside the repository, see [references/named-themes.md](references/named-themes.md)) · PPTX extraction (always preferred).

**One HTML file**: for a single-file deck, put `<!-- block: index -->` in one `deck.md` and run `remarp_to_slides.py build deck.md -o .`. That writes only `index.html` (plus `common/`). A project-directory build always writes per-block pages, `index.html` and `toc.html`.

**Project structure** (multi-file): `_presentation.md` (global theme/footer/logo/blocks) + `NN-block.md` (remarp:true) + `animations/` (Canvas JS).

> **`_presentation.md` is required (ratio/footer/logo)**: omitting `ratio: "16:9"` breaks the preview aspect ratio. Without a PPTX, manually set `footer`/`logo` in `theme:`:
> ```yaml
> ratio: "16:9"
> theme: { footer: "© 2026 Company. All rights reserved.", logo: "./common/logo.png" }
> ```

**Remarp essentials**: `remarp: true` frontmatter · `@type`/`@layout`/`@transition`/`@theme`/`@fit` directives (`@fit: auto|shrink|off` controls the runtime fit engine; frontmatter `fit:` sets the deck default) · `{.click}`/`:::click` fragments · `:::notes` speaker notes · `:::canvas` DSL · `:::archify` explorable diagrams (Archify, ADR-020 — official icons auto-injected, build needs the pinned clone) · `::: left`/`::: right` columns. Full syntax: [references/remarp-format-guide.md](references/remarp-format-guide.md).

> **Light opener diagram**: for a friendly overview at the start of a section, use the `sketch-diagram` skill (hand-drawn inline SVG in a `:::html` block with a `<style>`, theme tokens only). Keep `:::archify` and canvas for precise or explorable diagrams.

> **Stepped line-art scene**: for a step-by-step animated walkthrough (moving camera, packet along real paths, callouts, side panel) use the `line-art-scene` skill. It needs `@fit: off`, mounts from `:::script`, and the build copies its assets to `common/line-art-scene/`.

> **Speaker notes**: every slide needs `:::notes` — enough content and structure for the presenter to speak to that slide from the notes alone (`{timing}`/`{cue}` markers + `[요약]` ("Summary") bullets + a conversational script in a live presenter's natural voice, see "Spoken script voice"). Missing or unstructured notes are flagged by validate as `MISSING_NOTES`/`NOTE_STRUCTURE`. Schema: remarp-format-guide.md "Structured Note Schema". **Step marks**: put exactly one `↓` in the script per press the slide takes, right after the sentence that finishes a step, and never write what to press; step contract, events and animation defaults: [references/step-guidance.md](references/step-guidance.md).

> ⚠️ **Interactive-First**: the more information-dense a slide is, the more it should use interactive patterns (tabs, grid cards) — a wall of bullets doesn't get read. Fragments are only for ordered content (flow diagrams, steps); a card grid with no order appears at once. The canon for thresholds, tab templates, and color tokens: **authoring-rules.md §4·§5** (validate backstops this with `INTERACTIVE_FIRST`/`CANVAS_COMPLEXITY`).

**Alternative formats** (only on explicit request): slides.json (runtime rendering, slide-patterns.md "JSON Authoring Mode") · Marp (legacy, marp-format-guide.md).

### Phase 2.5 — Convert PPTX/PDF (optional)
```bash
python3 {skill-dir}/scripts/convert_to_remarp.py <input.pptx|pdf> -o {repo}/{slug}/ --lang ko
#   --build(build immediately) · --block-size N(split) · --force(overwrite+.bak)
```
After conversion, freely edit `@speaker`/`{.click}`/`:::canvas`/`@type` in the `.md`. PDFs use an image background + extracted text.

### Phase 2.8 — Validate (Rejection Loop, required before build)
```bash
python3 {skill-dir}/scripts/remarp_to_slides.py validate {repo}/{slug}/
```
> ⚠️ **Must have 0 CRITICAL findings to build**. `validate` exits nonzero on CRITICAL or invalid input; `build` and `sync` enforce the same gate. Style warnings remain advisory. Rule table, verdicts, and auto-fix guidance: **authoring-rules.md §1**. If CRITICAL findings remain, fix and re-validate (up to 3 times).

### Phase 3 — Build
```bash
python3 {skill-dir}/scripts/remarp_to_slides.py build {repo}/{slug}/          # full build
python3 {skill-dir}/scripts/remarp_to_slides.py build {repo}/{slug}/ --block 01-fundamentals
python3 {skill-dir}/scripts/remarp_to_slides.py sync  {repo}/{slug}/          # refresh blocks, merged index, TOC and assets
python3 {skill-dir}/scripts/remarp_to_slides.py issues {repo}/{slug}/ [--json]  # issue annotations
```

### Phase 4 — Review & Iterate
After generating content, present the user with options: ① edit Remarp directly and say "please apply this" (→ Claude reads it and runs `sync`) · ② request changes via prompt (→ edit Remarp, then rebuild HTML) · ③ proceed.
Rules: edit only the affected Remarp source; preserve Canvas/quiz/interactions in its source blocks. Never patch generated HTML independently. `sync` currently regenerates the whole project to include global configuration and asset dependencies. For VS Code, use **Approximate Text Preview** for text, **Build and Preview Compiled HTML** for saved-source output, or **Open Design Studio** (extension 0.2.0+) for compiler-backed unsaved snapshots and bounded source edits. Studio maps headings/cards, selected styles/directives and simple Canvas box/icon geometry; complex blocks remain source-editable. Its AI request is a clipboard handoff, not an automatic provider call; pasted replacement slide source is compiled as a candidate with a read-only diff before Apply/Reject. Configure `remarp.buildScriptPath` with this version of the compiler if the installed plugin lacks the `studio` command. Studio does not replace the content-review or deployment gates.

### Phase 5 — Enhancement
Implement Canvas animations (animation-utils.js) on `@type: canvas` slides · enhance complex interactions · verify presenter view (N) notes.

### Phase 6 — Set Up Structure
The compiler copies the framework and referenced official icons into the output's `common/`. A project build produces `{slug}/index.html` (merged deck), `{slug}/toc.html`, `{slug}/NN-block.html`, and `{slug}/common/`. `--output DIR` changes that output root. A single-file build defaults to `slides/default.html` and `slides/common/`. Keep referenced project-local images available relative to the output; custom images are not bundled automatically.
The generated TOC already includes PDF/ZIP/PPTX export buttons. A parent collection hub is optional and maintained separately.

### Phase 7 — Quality Review
Get a content-review-agent PASS via `review content at [path]` before declaring deployment/completion — the Quality Gate rule from the plugin's CLAUDE.md.

### Phase 8 — Verify
Check browser startup before measuring or capturing slides. The local path needs
the Python Playwright package and its Chromium executable; a configured MCP may
use a different channel. Report the actual missing package/browser and follow
authorized setup instructions rather than treating package loading as readiness.
PDF image extraction additionally needs PyMuPDF; see `scripts/convert_to_remarp.py`.

Per-block checks: slide count matches · `SlideFramework` options (footer/logoSrc/presenterNotes) · every Canvas ID has `setupCanvas()` · quiz `data-quiz`/`data-correct` · `./common/` relative paths · **theme-override.css linked (when extracted from PPTX)** · language · first slide = Session Cover (§0a/§0b, not `.title-slide`) · last slide = Thank You (`@toc: toc.html` in source).

**Output gates (required on the built deck)**:
```bash
python3 {skill-dir}/scripts/check_deck.py <deck>      # run on the built/assembled deck (with common/); static: framework wiring, notes, quiz answers, raw hex/inline style
python3 {skill-dir}/scripts/measure_deck.py <deck> --viewports 1920x1080,1280x720,3840x2160 --themes light,dark
```
`measure_deck.py` renders in headless Chromium and reports OVERFLOW · OVERLAP · CLIPPED_TEXT · LOW_CONTRAST · RATIO_DRIFT · BROKEN_IMAGE · UNDERFILL · MIN_FONT · FIT_OVERFLOW · DECK_OFFSCREEN. Bar: **no FAIL; UNDERFILL clean**. Thresholds and fixes: **authoring-rules.md §1 "Measured density gates"**.

> **Screenshot verification (required)**: use Playwright MCP to capture all interactive/Canvas slides at **FHD 1920×1080** (primary resolution) + **4K 3840×2160**. Check: text legibility, canvas proportions, no overflow, controls visible. Capture after interactions (tabs/sliders/buttons). **For Canvas step slides, walk through all steps with ArrowDown/Up, capturing each step** (check for overlap, alignment, legibility). Verify scaling with F (fullscreen). When reviewing captures, apply the **design self-critique: [references/design-direction.md](references/design-direction.md) §6 restraint checklist**.
> Scaling: fixed 1920×1080 design canvas + `transform: scale(min(vw/1920, vh/1080))` → consistent pixels across FHD/4K.

### Phase 8.5 — PPTX Export (on request)
When asked to "export to PPT/PPTX", there are two paths:
```bash
# Recommended (headless, pixel-accurate — Playwright native rendering + includes speaker notes)
pip install 'playwright>=1.40' 'python-pptx>=1.0' && playwright install chromium   # one-time
python3 {skill-dir}/scripts/export_pptx.py {repo}/{slug}/ -o {slug}.pptx
```
- Browser path (no tool installation needed): the **Export PPTX** button in `toc.html` (`ExportUtils.exportPPTX`, html2canvas+PptxGenJS CDN — the headless path gives better quality).
- Each slide is captured with all fragments revealed and the Canvas in its final step state, and `:::notes` becomes the PPTX speaker notes.
- Trust boundary: export only **decks you built yourself** (during capture, the deck's HTML/JS executes in a headless browser).
- **If a native (editable) PPTX is needed**, route to the `aws-light-fcd` skill instead of this one.

### Phase 9 — Deploy
```bash
git add {slug}/ && git commit -m "feat: add {name} interactive training" && git push origin main
```
GitHub Pages: Settings → Pages → main / root.

## Authoring Rules & Patterns (detailed — read while authoring/validating)
- **[references/authoring-rules.md](references/authoring-rules.md)** — Validation rules (§1) · Forbidden AI-tells (§2) · Slide Title Voice (§3) · Interactive patterns + tab templates + color tokens (§4) · Slide Type decisions + Canvas vs html/diagram (§5) · HTML Architecture flow patterns (§6)
- Before using `:::canvas`, always read **[references/canvas-authoring-guide.md](references/canvas-authoring-guide.md)** (DSL syntax, required coordinate formulas, fragment ordering). `validate` backstops this with CANVAS_OVERLAP.
- Viewer keyboard shortcuts (←→ Space ↑↓ F N G S H T Esc; pen mode on P and the magnifier on Y, see its Pen mode section): [references/keyboard-shortcuts.md](references/keyboard-shortcuts.md).

## Quality Assurance
- **Copy style check**: before completion, inspect authored text in Remarp and the built deck, including HTML/Canvas labels, quizzes, footers and speaker notes, for the prohibited punctuation in authoring-rules.md §2.
- **Audience comprehension check**: review explanation coverage against the declared audience/level using [authoring-rules.md §4](references/authoring-rules.md#audience-aware-explanations); verify hover/focus, click/tap and keyboard detail access in the built deck. This semantic review supplements the existing validation and output gates.
- **Canvas proportional scaling (framework contract)**: every Canvas must use the `ResizeObserver` + `BASE_W/BASE_H` + `ctx.scale(scale*dpr, scale*dpr)` pattern (for FHD/4K support). `setupCanvas()` alone is forbidden (it fixes a px max-width). slide-patterns.md §5.
- **Fact verification**: slides that cite YAML/config/API values must include only values confirmed against official documentation — one wrong config key in a technical deck undermines credibility for the whole talk.

## Resources
**assets/** (→ `common/`): design-tokens.css · theme.css · theme-override-template.css · slide-framework.js · slide-renderer.js · presenter-view.js · animation-utils.js · quiz-component.js · export-utils.js
**scripts/**: extract_pptx_theme.py · remarp_to_slides.py · check_deck.py (static output gate) · measure_deck.py (rendered geometry/density gate) · export_pptx.py (headless PPTX) · marp_to_slides.py (legacy) · extract_aws_icons.py
**references/**: design-direction.md (design principles/theme selection) · authoring-rules.md (authoring rules/patterns) · framework-guide.md (CSS/JS API) · slide-patterns.md (patterns by type) · remarp-format-guide.md (Remarp syntax) · interactive-patterns-guide.md (advanced interactions) · canvas-authoring-guide.md (Canvas DSL) · colors-reference.md (tokens) · pptx-theme-guide.md · aws-icons-guide.md · keyboard-shortcuts.md · marp-format-guide.md (legacy)

> ⚡ **Token savings**: `slide-patterns.md`, `interactive-patterns-guide.md`, and `remarp-format-guide.md` are large files (~25K tokens each). Don't Read the whole file — instead **offset-read only the `##` section you need, using the exact line numbers from the `<!-- SECTION INDEX -->` at the top** (e.g., `Read(file, offset=L, limit=nextSectionL−L)`). If that section references another `##`/`§`, read that section too (to avoid missing cross-references).
