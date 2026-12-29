# Authoring Rules & Patterns

A collection of detailed authoring rules, tables, and copy-paste templates. SKILL.md holds only
the workflow and gates; refer to this document **when actually authoring/validating slides**.

---

## 1. Validation — Rejection Loop (required before build)

> **Overcoming an LLM's limits at spatial reasoning**: language models cannot self-detect
> layout, alignment, or overlap on a 2D canvas. `validate` is an **externalized rejection loop**
> that mechanically detects structural/cognitive defects before build.

```bash
python3 {skill-dir}/scripts/remarp_to_slides.py validate {repo}/{slug}/
```

**Validation rules (rejection criteria)**:

| Rule | Severity | What it checks | Auto-fix guidance |
|------|--------|---------|-------------|
| `TYPE_MISMATCH` | WARNING | A numbered+timed pattern exists but `@type: agenda` is missing | Add `@type: agenda` |
| `INTERACTIVE_FIRST` | WARNING | 4+ bullets → cards/tabs not used | Convert to a `:::html` grid-card or tab pattern |
| `CONTENT_OVERFLOW` | CRITICAL | 8+ bullets or 12+ elements on one slide | Split across multiple slides |
| `CANVAS_COMPLEXITY` | CRITICAL/WARN | 5+/8+ visual elements on the canvas | Switch to `:::html` + `:::css` + flow utilities |
| `CANVAS_OVERLAP` | CRITICAL | Canvas element bounding boxes overlap | Adjust coordinates (minimum 40px gap) |
| `FRAGMENT_ORDER` | WARNING | A multi-column layout without explicit `order=N` | Add `{.click order=N}` (top-down, left-right order) |
| `MISSING_NOTES` | WARNING | Missing `:::notes` block | Write 150+ character speaker notes |
| `NOTE_STRUCTURE` | WARNING | A content slide's notes lack the `[요약]` ("Summary") hierarchy | Add `[요약]` ("Summary") (3-5 bullets) at the top of `:::notes` |
| `TITLE_LENGTH` | WARNING | Slide title exceeds 28 characters | Shorten to a headline of 28 characters or fewer (§3 Slide Title Voice) |
| `STATIC_HTML` | WARNING | A `:::html` block that shows a flow or steps (arrow separators, `flow`/`step`/`timeline`/`pipeline` classes, `<ol>`, "Step N"/"N단계" labels) but has no fragments | Add `fragment fade-up` + `data-fragment-index` in speaking order. A card grid with no order is not reported |
| `INVALID_FIT` | WARNING | `@fit:` directive or frontmatter `fit:` is not `auto`, `shrink` or `off` | Use `@fit: auto\|shrink\|off` (or drop it — `auto` is the default) |
| `EM_DASH` | WARNING | Authored prose contains an em dash, middle dot or matching HTML entity | Rewrite with a sentence, comma, colon, parentheses or line break |
| `AI_TONE` | WARNING | A slide overuses arrows, repeated formulaic labels or note cliches | Rewrite the copy with specific claims and natural transitions |
| `AUDIENCE_TONE` | WARNING | Copy or notes tell the audience when not to ask questions (`질문은 마지막에 받겠습니다`, `hold your questions`) | Drop the line, or schedule Q&A as an agenda item |
| `DETAIL_REF` | CRITICAL | A detail ID is duplicated, malformed, nested or referenced without a matching slide-level block | Add one valid top-level `:::detail` block for each slide-scoped reference |

`validate --json` emits an array of diagnostics and exits nonzero for CRITICAL
findings or invalid input. `build` and `sync` apply the same gate before writing
output. Detected input/parser errors and duplicate Canvas IDs are blocking; WARNING and
INFO findings remain advisory. Validation is not a complete syntax check: inspect
the rendered output too. Code fences are literal examples, not Remarp commands.

**Rejection loop**: author → validate → if CRITICAL, fix and re-validate (up to 3 times) → otherwise review WARNINGs → build.

**Verdict**: `❌ REJECT` (CRITICAL≥1, build forbidden) · `⚠️ REVIEW` (WARNING≥6) · `⚠️ PASS WITH WARNINGS` (1-5) · `✅ PASS`.

### Measured density gates (measure_deck.py)

`validate` reads source; `measure_deck.py` renders the built deck in headless Chromium and measures
the geometry the fit engine produced. Run it on every built deck:

```bash
python3 {skill-dir}/scripts/measure_deck.py <deck> --viewports 1920x1080,1280x720,3840x2160 --themes light,dark
```

| Rule | Severity | What it measures | Fix |
|------|--------|---------|-----|
| `UNDERFILL` | WARN | Visible content bounding box in `.slide-body` is < 55% of the body height. Slides without a `.slide-header`, or with class `title-slide`/`cover-slide`/`section-slide`/`closing-slide`, are exempt | Add content (card descriptions, a second row), enlarge the pattern, or merge with the next slide |
| `MIN_FONT` | WARN / FAIL | Effective text size (computed `font-size` × fit zoom) below 22px (11pt) → WARN; below 18px (9pt) → FAIL. One finding per slide, pointing at the smallest element | Remove manual font shrinking; use role tokens (`--fs-caption` is the floor) and let the fit engine scale. If the slide is still flagged, it is too dense: split it |
| `FIT_OVERFLOW` | FAIL | Slide carries `data-fit-overflow` — content still does not fit at the minimum fit scale (0.82) | Split the slide |
| `DECK_OFFSCREEN` | FAIL | The scaled deck box is not fully inside the viewport (each `--viewports` size, sidebar as loaded and hidden) — the bottom or side of every slide is cut off | Do not give `.slide-deck` auto margins or a viewport-based size; keep the theme.css fixed-canvas rules |
| `SENTENCE_RUNON` | WARN | A multi-sentence text block wraps to 3+ lines and a new sentence begins in the middle of a rendered line | Use one claim line plus one reason line, add a line break, or move the explanation to `:::detail` |

**Density rules** (how the fit engine sizes a slide):

- **Author at role tokens, never shrink type by hand.** `--fs-title` 32pt · `--fs-subtitle`/`--fs-body` 16pt ·
  `--fs-card` 14pt · `--fs-caption` 11pt (floor) · `--leading-body` 1.45. `ReactiveFit` (slide-framework.js)
  wraps the `.slide-body` children in a `.fit-box` and applies CSS `zoom` 0.82-1.35 (`@fit: auto`, default),
  0.82-1.0 (`@fit: shrink`) or leaves it untouched (`@fit: off`); slides with `canvas`/`iframe`/`.archify`/`.mermaid`
  are skipped. The applied scale is exposed as `data-fit-scale`.
- **Fill the body.** Cards carry a title plus a 1-2 line description (`.card-desc`); a sparse 4×1 row becomes
  a 2×2 grid. Zoom-up only reaches 1.35 — a half-empty slide stays `UNDERFILL`.
- **Split on `FIT_OVERFLOW`.** Do not add `:::css` font-size overrides to force a fit.
- **`@fit: off` only for pixel-exact layouts** (hand-tuned absolute positioning). Set the deck default with
  frontmatter `fit:`; `validate` reports unknown values as `INVALID_FIT`.

---

## 2. Forbidden — AI-slide tells

Each tell is enforced by a **lint rule id** (machine-detected) or by the review gate (`content-review-agent`).

| Anti-pattern (AI-slide tell) | Why it reads as AI-generated | Use instead | Enforcement (lint rule / gate) |
|--------------------------|----------------|------|--------------------------|
| Em dashes (U+2014) or middle dots (U+00B7/U+30FB) in authored text | Formulaic sentence breaks and decorative separators | Natural sentences, commas, colons, parentheses or separate lines | `EM_DASH` (lint) |
| More than three arrows on one slide, repeated formula labels, or note cliches | Repeats predictable AI writing patterns instead of making a specific claim | Use descriptive labels, direct claims and natural transitions | `AI_TONE` (lint) |
| Telling the audience when they may not ask (`질문은 마지막에 한 번에 받겠습니다`) | Reads as curt and gatekeeping toward the audience | Omit it, or show Q&A as a scheduled slot and invite questions | `AUDIENCE_TONE` (lint) |
| Multiple sentences wrapped into one long card description | Hides the claim and creates awkward sentence starts inside a rendered line | Use one claim line plus one reason line, or move elaboration to the detail layer | `SENTENCE_RUNON` (measure_deck) |
| Parallel cards or callouts in one row with different colors (`.callout-success`, `-warning`, `-info` for three options) | Color implies a ranking or category that the content does not state | One shared variant for parallel items; distinct variants only for a stated category | content-review-agent (Readability) |
| Hardcoded hex (raw 6-digit color values) | Ignores theme tokens, locks the deck to a single theme | Semantic role tokens like `var(--accent)` | `RAW_HEX` (lint) |
| Inline color/spacing style (color/padding written directly in `style=`) | Bypasses the token system, breaks consistency | Token classes (`.card-grid`, `.metric-card`) + `:::css` | `INLINE_STYLE` (lint) |
| Raw rgba color functions | Cannot adapt to theme, hardcoded shadows/overlays | `var(--surface-*)`, `color-mix()` tokens | `RAW_RGBA` (lint) |
| Magic-number/off-scale spacing (px outside the 4/8px scale) | Uneven spacing | Spacing-scale tokens (`var(--space-*)`) | `OFF_SCALE` (lint) + token system |
| Wall-of-text bullets (8+ lines) | Overloads one slide, unreadable | Split the slide or break into cards/tabs | `CONTENT_OVERFLOW` (lint) |
| Dark-only theme / generic blue-teal default | Reads as "AI default theme" | **Light-default** dual theme + role tokens | dual-theme (light default) |
| Gradient-text headings, decorative gradient orbs | Meaningless decoration, zero information density | Visual hierarchy from content and role tokens, remove decoration | guideline (review gate) |
| Empty lower-half space (content occupies < 55% of the body height) | Half-empty slide reads as filler | Card title + description, 2×2 grid instead of 4×1, merge slides (§1 density rules) | `UNDERFILL` (measure_deck) |
| Encyclopedia-tone descriptive titles (e.g. "2026 Frontier AI Model Trends") | Flat label, no edge | Assertive/argumentative/question/twist headline (≤28 chars) | Slide Title Voice (gate) + `TITLE_LENGTH` (lint checks length only) |
| Stiff read-aloud notes (every sentence ending in `~하겠습니다`, definitions with no scene or question) | Sounds like a report being read, hard for the audience to follow | Natural spoken script per remarp-format-guide.md "Spoken script voice" | guideline (review gate) |
| Free-form or missing speaker notes | Cannot be presented from, no structure | `[요약]` ("Summary") five-tier structured notes (150+ chars) | `NOTE_STRUCTURE` / `MISSING_NOTES` (lint) |

> Items with a rule id are mechanically caught by `validate` (§1) or `measure_deck.py` (§1 density gates); gate items (copy style, decoration, title voice) are checked by `content-review-agent`.

**Copy style applies to all authored presentation text**: titles, subtitles, body copy,
HTML/Canvas labels, quiz questions and answers, footers and speaker notes. Do not use
em dashes or middle dots, including HTML entities that render those characters
(`&mdash;`, `&middot;` or numeric equivalents). Rewrite the sentence or separator
according to its meaning. Adapt copied template text to this rule before building.
Preserve literal code, URLs, identifiers and verbatim quotations when exact text is
required; the rule governs authored prose and decorative separators.

Card description rule: use one claim line plus an optional one reason line.
Put additional reasoning, caveats and operational detail in `:::detail`. Treat
`EM_DASH`, `AI_TONE` and `AUDIENCE_TONE` warnings as must-fix items in the authoring loop even
though WARNING findings do not block the compiler.

---

## 3. Slide Title Voice

The slide title (`## heading`) must be a **headline** readable in one second — carry edge via an assertion/argument/question/twist, **28 characters or fewer**.
Subtitles use **noun-form endings** (Korean examples: `~화/~등극/~재편/~본격화`), **45 characters or fewer**.
✅ "비용은 싸졌고, 모델은 똑똑해졌다" (Costs went down, models got smarter) ❌ "2026년 Frontier AI 모델 동향" (2026 Frontier AI Model Trends — a flat, encyclopedic label).
**Level gate**: for `level` 100-200, a headline is recommended; 300-400 also allows descriptive titles (API names, config keys).
Exceeding 28 characters triggers `validate`'s `TITLE_LENGTH` warning. Full examples: [slide-patterns.md](slide-patterns.md) "Slide Title Voice".

---

## 4. Interactive Design (★ highest priority)

> **Core rule: the more information a slide holds, the more interactive it must be.** 10 bullet lines < 3 tabs × 3 cards each.
> The default pattern is "lay data out as visual cards, with tabs/toggles for depth." Reveal fragments only for ordered content.

1. **Split into tabs**: 3+ sub-items of the same topic → separate into tabs
2. **Card grid**: 4+ listed items → use the `.card-grid` token class (bullet lists forbidden)
3. **Self-contained**: use the framework's built-in interactions (including tooltips/details); custom interactions use inline onclick inside `:::html` without an external JS dependency
4. **Visual hierarchy**: color must use only semantic role tokens (`var(--accent/--info/--success/--warning/--danger)`). Hardcoded hex/rgba and solid-color backgrounds are forbidden
5. **Fragments are for order**: use `class="fragment fade-up" data-fragment-index="N"` on flow diagrams and steps. Peer cards, tables and lists with no sequence appear all at once

> **Theme**: light by default. Dark mode is set via `class="… theme-dark"` on the deck root. Per-slide dark mode uses `@theme: dark`. All colors auto-adapt to both via theme.css tokens.

### Audience-aware explanations

Use the brief's `audience` and `level` to decide what needs explanation. Explain
unfamiliar industry terms and acronyms at their **first meaningful use in each
independently viewable block**. Repeat after a long gap when it helps the reader;
do not annotate every repeated word. There is no universal common-acronym exemption:
API, JSON, EKS and S3 may still need explanation for the stated audience.

| Audience level | Explanation depth |
|---|---|
| `100`/`200` (L100/L200, beginner/intermediate) | Expand the acronym, give its plain-language meaning, and explain why it matters here or give a simple example. Use a richer detail body when this needs several sentences. |
| `300`/`400` (L300/L400, advanced/expert) | Still explain new or domain-specific terms; keep the definition and relevant distinction concise. |

- **Choose the layer deliberately.** Use `[term]{tip="..."}` for a short,
  meaningful hover summary. Use `[label]{detail=id}` with a top-level,
  slide-local `:::detail id "Title"` block for a longer explanation, examples,
  caveats or sources. Supply a readable `tip:` summary instead of a paragraph
  tooltip or a title that merely repeats the term. Speaker notes can support the
  presenter, but notes alone do not satisfy audience-facing explanations.
- **Explain charts.** Provide an accessible text trigger in the caption, such
  as `[Read this chart]{detail=latency-chart}`, outside the chart's `role="img"`
  container. Explain axes, units, population, timeframe and comparison baseline
  as applicable to the chart type/data, then the trend/takeaway and relevant
  caveats or source. For simple charts, visible labels plus a short tip may
  suffice; longer interpretation belongs in
  a detail body. Label illustrative data explicitly.
- **Explain quotations.** Keep the quote, attribution and necessary context
  visible. Verify the wording and source before presenting a real quotation as
  evidence, or visibly label it illustrative or unverified. A detail can explain
  the context and relevance; it must not invent evidence, intent or conclusions
  that the quotation does not support.
- **Preserve the visible story.** Essential claims, chart axes/units/takeaway,
  and quote attribution or uncertainty labels remain visible without interaction,
  including PDF, screenshots and PPTX. Hover/detail adds understanding; exported
  speaker notes are not a substitute for readable slide content.
- **Make it reachable.** Use the existing focusable text triggers: hover or
  keyboard focus shows the summary, click/tap or Enter/Space opens richer details,
  and Escape dismisses the tooltip or detail panel. Keep the tooltip readable
  when the pointer moves onto it. Check tooltip-only terms on touch too.
  Keep summaries short enough to read comfortably without obscuring the slide.

Coverage and appropriate depth are author/reviewer judgments. The existing
`DETAIL_REF` check verifies wiring, not whether an audience understands a term,
chart or quotation; passing validation does not establish semantic coverage.
Syntax and compact examples:
[remarp-format-guide.md, Detail Layer](remarp-format-guide.md#detail-layer-and-deck-navigation).

### Self-contained Tab Pattern (copy-paste)

Works without slide-framework.js. Colors are handled by theme.css's `.tab-set`/`.tab-btn.active`/`.metric-card`/`.callout` (no inline styles). Use when data has 3+ categories:

```markdown
:::html
<div class="tab-set" onclick="(function(e){var b=e.target.closest('.tab-btn');if(!b)return;var bar=b.parentNode,p=bar.parentNode,i=[].indexOf.call(bar.children,b);bar.querySelectorAll('.tab-btn').forEach(function(x){x.classList.remove('active')});b.classList.add('active');p.querySelectorAll('.tc').forEach(function(c,j){c.hidden=j!==i})})(event)">
  <button class="tab-btn active">Tab 1</button>
  <button class="tab-btn">Tab 2</button>
  <button class="tab-btn">Tab 3</button>
</div>
<div class="tc">
  <div class="card-grid">
    <div class="metric-card"><strong class="text-accent">Card Title</strong><div class="on-surface-muted">Description</div></div>
    <div class="metric-card"><strong class="text-success">Next Step</strong><div class="on-surface-muted">Description</div></div>
  </div>
</div>
<div class="tc" hidden>
  <div class="card-grid">
    <div class="callout callout-info"><strong class="text-info">item-1</strong>: Description</div>
    <div class="callout callout-info"><strong class="text-info">item-2</strong>: Description</div>
  </div>
</div>
<div class="tc" hidden>
  <div class="card-grid">
    <div class="callout callout-info"><strong class="text-info">Type A</strong><div class="on-surface-muted">Details here</div></div>
    <div class="callout callout-info"><strong class="text-info">Type B</strong><div class="on-surface-muted">Details here</div></div>
  </div>
</div>
:::

:::css
.text-accent  { color: var(--accent);  font-weight: var(--weight-bold); }
.text-info    { color: var(--info);    font-weight: var(--weight-bold); }
.text-success { color: var(--success); font-weight: var(--weight-bold); }
.text-warning { color: var(--warning); font-weight: var(--weight-bold); }
.text-danger  { color: var(--danger);  font-weight: var(--weight-bold); }
.on-surface-muted { color: var(--on-surface-muted); font-size: var(--text-sm); }
:::
```

**Semantic color roles** (instead of hardcoded hex):

| Role | Token | Subtle background | Class helper | Use case |
|------|------|------------|-------------|------|
| accent | `var(--accent)` | `var(--accent-subtle)` | `.text-accent` | Primary/input/source |
| success | `var(--success)` | `var(--success-subtle)` | `.callout-success` | Success/result/automation |
| warning | `var(--warning)` | `var(--warning-subtle)` | `.callout-warning` | Warning/processing/AI |
| info | `var(--info)` | `var(--info-subtle)` | `.callout-info` | Supplementary/streaming/analytics |
| danger | `var(--danger)` | `var(--danger-subtle)` | `.callout-danger` | Error/risk/alert |

Surfaces/text use `var(--surface-1/2/3)`, `var(--on-surface)`, `var(--on-surface-muted)`. Full reference: [colors-reference.md](colors-reference.md).

**Color must carry meaning.** Sibling cards or callouts that list parallel items
(options, steps, features or choices with no category between them) share one
variant, for example all `.callout-info` or all `.metric-card` with `.text-accent`.
A success, warning or info color on one option reads as a verdict (green is the
answer, yellow is risky) even when the text weighs them equally. Use different
variants only when the color states a category the audience should read, such as
recommended versus caution or before versus after, and say that category in the
card title as well.

### Bullet List → Card Conversion

**Before (ineffective)**: `- CloudWatch Agent: metric collection` … a list of bullets
**After (effective)** — `.card-grid` + `.metric-card` (colors from theme.css):
```html
<div class="card-grid">
  <div class="metric-card"><strong class="text-accent">CloudWatch Agent</strong><div class="on-surface-muted">메트릭 수집</div></div>
  <!-- ... 반복 ... -->
</div>
```

Complex interactions (sliders, simulators, dashboards) use `:::html` + `:::script` + `:::css`. Templates/examples: [interactive-patterns-guide.md](interactive-patterns-guide.md).

---

## 5. Slide Type Decision Guide

> ⛔ Write an explicit `@type` on every slide. Do not rely on auto-detect. `agenda`/`tabs`/`steps` in particular are mandatory.

| Content Type | Slide Pattern | Interactive Element |
|---|---|---|
| Architecture overview (static) | Diagram Image | draw.io → PNG/SVG, `@img:` |
| Step-by-step flow (≤4 boxes) | Canvas Animation | `:::canvas` DSL, step ↑↓ |
| Multi-layer architecture (5+ boxes) | HTML Architecture | `:::html` + `:::css` flexbox/grid (§6) |
| A vs B comparison | Compare Toggle | `.compare-toggle` buttons |
| Config variants | Tab Content | `.tab-bar` + YAML code |
| Step-by-step process | Timeline | `.timeline` animated steps |
| Monitoring/dashboard (5+ boxes) | `:::html` + `:::script` | Stat panels + node grid |
| Parameter exploration / calculator | Slider | `input[type=range]` + live output |
| Best practices | Checklist | `.checklist` click-to-toggle |
| YAML/code example | Code Block | `.code-block` syntax spans |
| Customer problem | Pain Quote | `.pain-quote` + challenge list |
| Session agenda/table of contents | Agenda | `@type: agenda` numbered dots + time |
| Block summary | Quiz (if quizzes are on) / Content (Key Takeaways) | `data-quiz` 3-4 questions / summary list |
| Block closing | Thank You | Gradient heading + TOC link |
| Simulator/dashboard/tester/builder (VPA, Grafana, Regex, YAML, Mode, cost) | `:::html` + `:::script` | sliders/inputs → live output |

### Canvas DSL vs `:::html` (important)

> For complex diagrams/interactions, prefer `:::html` + `:::css` (+`:::script`). The Canvas DSL is for simple boxes+arrows only.

| Complexity | Approach | Example |
|--------|------|------|
| **Simple** (≤4 boxes + arrows) | `:::canvas` DSL allowed | A→B→C |
| **Medium** (5+ boxes, multi-tier) | `:::html` + `:::css` required (canvas forbidden) | 3-tier, service map, ecosystem |
| **Complex** (interaction + computation) | `:::html` + `:::script` required | Slider, calculator, dashboard |
| **Static architecture** | `@img:` + draw.io | Full AWS architecture, VPC |

### Canvas vs Diagram

| Criterion | Canvas (`@type: canvas`) | Diagram (`@img:`) |
|------|--------------------------|---------------------|
| Purpose | Step-by-step flow animation | Full architecture at a glance |
| Advantage | Sequential ↑↓ step explanation | Accurate for complex layout/arrows |
| Authoring | Code the Canvas DSL directly | draw.io/architecture-diagram → PNG/SVG |

**Principle**: if the animation doesn't add explanatory power, use a diagram image instead. For complex diagrams, prefer `:::html`+`:::css`.

> Before using `:::canvas`, always read [canvas-authoring-guide.md](canvas-authoring-guide.md) — DSL syntax, required coordinate formulas, fragment order.

---

## 6. HTML Architecture Pattern (required for 5+ boxes)

```markdown
## Service Pipeline

:::html
<div class="flow-h">
  <div class="flow-group bg-blue" data-fragment-index="1">
    <div class="flow-group-label">수집</div>
    <div class="icon-item"><img src="common/aws-icons/services/Arch_Amazon-CloudWatch_48.svg"><span>CloudWatch</span></div>
    <div class="icon-item"><img src="common/aws-icons/services/Arch_AWS-X-Ray_48.svg"><span>X-Ray</span></div>
  </div>
  <div class="flow-arrow">→</div>
  <div class="flow-group bg-orange" data-fragment-index="2">
    <div class="flow-group-label">분석</div>
    <div class="flow-box">DevOps Guru</div>
    <div class="flow-box">Bedrock</div>
  </div>
  <div class="flow-arrow">→</div>
  <div class="flow-group bg-pink" data-fragment-index="3">
    <div class="flow-group-label">대응</div>
    <div class="flow-box">EventBridge</div>
    <div class="flow-box">Lambda</div>
  </div>
</div>
:::
```

- `flow-h`/`flow-group`/`flow-box`/`flow-arrow`: theme.css utilities (no custom CSS needed, stage height/width auto-uniform)
- `bg-blue`/`bg-orange`/`bg-pink`: color utilities · `data-fragment-index="N"`: sequential per-group reveal
- AWS icons: `common/aws-icons/services/Arch_{Name}_48.svg`

> The canon for the Canvas-vs-HTML threshold is the complexity table in §5 — validate's `CANVAS_COMPLEXITY` backstops it against the same criteria.
