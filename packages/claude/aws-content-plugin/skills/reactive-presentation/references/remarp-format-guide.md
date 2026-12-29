<!-- SECTION INDEX (auto) — large file. Don't read the whole thing — offset-read only the ## section you need.
     Line numbers are exact (75 sections). E.g. Read(file, offset=L, limit=nextSectionL−L). If a section references another §/##, read that one too. -->
<!--
  L85    File Convention
  L110   Global Frontmatter
  L240   Block File Format
  L255   Why Cloud Computing?
  L263   AWS Global Infrastructure
  L294   오늘의 내용
  L398   My Tabbed Slide
  L583   Slide Directives
  L601   Slide Title
  L643   AWS AIOps Service Map
  L679   Column and Grid Layouts
  L689   Feature Comparison
  L712   Service Options
  L742   AWS Pillars
  L772   Architecture Overview
  L784   Element Animations (Fragments)
  L793   Build Process
  L807   Deployment Stages
  L836   Out of Order Reveal
  L899   Animation Showcase
  L1040  AIOps 아키텍처
  L1074  Roadmap
  L1080  Roadmap
  L1105  Canvas DSL
  L1180  Simple Architecture
  L1284  Data Pipeline
  L1364  Speaker Notes
  L1371  Slide Title
  L1497  Interactive Slide Types
  L1507  Knowledge Check
  L1536  EC2 vs Lambda
  L1559  Configuration Examples
  L1600  Project Milestones
  L1624  Upgrade Steps
  L1653  Agenda
  L1693  이번 세션에서 다룰 내용
  L1711  Agenda
  L1727  Process Flow
  L1753  Deployment Checklist
  L1778  Data Visualization in Remarp
  L1952  Code Blocks
  L2047  Backward Compatibility
  L2079  Options
  L2113  Options
  L2132  Complete Example: Multi-Block Presentation
  L2185  What is Serverless?
  L2201  Serverless vs Traditional
  L2223  Lambda Execution Model
  L2243  Quick Check
  L2270  Common Patterns
  L2290  API Backend Pattern
  L2307  Code Examples
  L2352  Evolution of Serverless
  L2395  Lab Prerequisites
  L2405  Step 1: Create Lambda Function
  L2429  Step 2: Deploy
  L2457  Final Architecture
  L2474  Lab Complete!
  L2499  CLI Usage
  L2520  Quick Reference
  L2570  Theme Frontmatter Schema
  L2620  Canvas DSL Preset Specification
  L2662  Canvas DSL Icon Specification
  L2819  Mermaid Block Specification
  L2854  @ref Directive Specification
  L2866  Slide Content
  L2887  Animations Field Schema
  L2934  Architecture Flow
  L2943  Remarp Component Examples
  L2955  System Health
  L2996  Weekly Trends
  L3048  Migration Status
  L3099  Instance Comparison
  L3156  Cost Breakdown
  L3204  Detail Layer and Deck Navigation
-->

# Remarp Format Guide

Remarp is the next-generation content authoring format for reactive-presentation. It extends Marp-style markdown with enhanced directives, animations, layouts, and canvas DSL while maintaining backward compatibility.

## File Convention

### Single-File Format
For simple presentations, use a single `.md` file (previously `.remarp.md`):

```
my-presentation.md
```

### Multi-File Project Format
For larger presentations, split content into multiple files:

```
my-presentation/
  _presentation.md           # Global frontmatter (required)
  01-introduction.md         # Block 1
  02-architecture.md         # Block 2
  03-implementation.md       # Block 3
  assets/                    # Images, diagrams
```

The `_presentation.md` file contains only frontmatter and imports blocks by filename pattern (`01-*.md`, `02-*.md`, etc.). All files must have `remarp: true` in frontmatter to be recognized. The `.remarp.md` extension is also supported for backward compatibility.

---

## Global Frontmatter

The global frontmatter defines presentation-wide settings. In single-file format, place at the top. In multi-file format, use `_presentation.remarp.md`.

```yaml
---
remarp: true
version: 1
title: "AWS Architecture Deep Dive"
ratio: "16:9"
speaker:
  name: "오준석 (Junseok Oh)"
  title: "Sr. Solutions Architect"
  company: "AWS"
audience: "클라우드 엔지니어"
level: "300"
quiz: true
duration: 85
date: 2026-03-20
event: "AWS Summit 2025"
lang: ko

blocks:
  - name: fundamentals
    title: "Fundamentals"
    duration: 30
  - name: advanced
    title: "Advanced Patterns"
    duration: 25
  - name: hands-on
    title: "Hands-On Lab"
    duration: 30

theme:
  primary: "#232F3E"
  accent: "#6c5ce7"
  footer: "© 2026, Amazon Web Services, Inc. or its affiliates. All rights reserved. Amazon Confidential and Trademark."
  logo: "./common/pptx-theme/images/logo_1.png"
  badge: "./common/pptx-theme/images/Picture_8.png"
  background: "./common/pptx-theme/images/Picture_13.png"

transition:
  default: slide
  duration: 400
---
```

### Frontmatter Fields

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `remarp` | boolean | Yes | Must be `true` to enable remarp processing |
| `version` | number | No | Format version (default: 1) |
| `title` | string | Yes | Presentation title (used in HTML `<title>`) |
| `ratio` | string | Yes | Slide aspect ratio (e.g. `"16:9"`, `"4:3"`). Sets CSS `--slide-ratio-w/h` variables. **If omitted, the preview's aspect ratio breaks** |
| `speaker` | object | Yes | Speaker info (structured) |
| `speaker.name` | string | Yes | Speaker name |
| `speaker.title` | string | Yes | Job title |
| `speaker.company` | string | Yes | Company/organization |
| `audience` | string | Yes | Target audience (role / job function) |
| `level` | string | Yes | Target level (`100`-`400` or beginner/intermediate/advanced/expert) |
| `quiz` | boolean | Yes | Include per-block quizzes |
| `duration` | number | Yes | Total duration in minutes — must match sum of blocks durations |
| `date` | date | No | Presentation date (YYYY-MM-DD) |
| `event` | string | No | Event or conference name |
| `lang` | string | No | Language code (`ko`, `en`, `ja`) |
| `blocks` | array | Yes | Block definitions (see below) |
| `theme` | object | No | Theme configuration |
| `author` | string | No | (deprecated) Fallback for `speaker.name` |
| `transition` | object | No | Transition defaults |
| `fit` | string | No | Deck-wide autofit default: `auto` \| `shrink` \| `off` (per-slide `@fit` wins; YAML `fit: off` is accepted). Unknown values → `INVALID_FIT` warning in `validate` |
| `keys` | object | No | Keyboard shortcut overrides |

### Block Definition

```yaml
blocks:
  - name: architecture     # URL-safe slug (used in filenames)
    title: "Architecture"  # Human-readable title
    duration: 30           # Duration in minutes
```

### Theme Configuration

Two modes are supported: (A) PPTX source extraction, (B) direct color specification.

#### Mode A: PPTX Source (recommended)

Extract theme colors, fonts, logos, and backgrounds from an existing PPTX template:

```yaml
theme:
  source: "./company-template.pptx"  # Path to PPTX template
  footer: "© 2026, ..."             # Override footer (or "auto" to extract from PPTX)
  logo: auto                         # "auto" = extract from PPTX, or explicit path
  pagination: true                   # Show page numbers (optional)
```

When `source` is set, `extract_pptx_theme.py` generates `theme-manifest.json` (with colors, fonts, images, `slide_master`) and `design.md` (Figma-style design system). The generated colors are then applied automatically. See `pptx-theme-guide.md` for the full `slide_master` schema.

#### Mode B: Direct Colors

Specify colors and assets explicitly (no PPTX required):

```yaml
theme:
  primary: "#232F3E"       # Primary color (headers, backgrounds)
  accent: "#FF9900"        # Accent color (highlights, links)
  font: "Amazon Ember"     # Body font family
  codeTheme: "github-dark" # Code syntax theme
  footer: "© 2026, ..."   # Footer text for all slides
  logo: "./common/pptx-theme/images/logo.png"       # Logo image path
  badge: "./common/pptx-theme/images/badge.png"      # Badge image path (optional)
  background: "./common/pptx-theme/images/bg.png"    # Background image path (optional)
```

Both modes share `footer`, `logo`, `badge`, and `background` fields. Mode A overrides any direct color values with extracted PPTX theme colors.

### Transition Configuration

```yaml
transition:
  default: slide           # Default transition type
  duration: 400            # Transition duration in ms
```

Available transition types: `none`, `fade`, `slide`, `convex`, `concave`, `zoom`

---

## Block File Format

Each block file has local frontmatter followed by slides separated by `---`.

```markdown
---
remarp: true
block: fundamentals
---

# Introduction to AWS
Fundamentals (30 min)

---

## Why Cloud Computing?

- Scalability on demand
- Pay-as-you-go pricing
- Global infrastructure

---

## AWS Global Infrastructure

Content about regions and availability zones...
```

### Local Frontmatter

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `remarp` | boolean | Yes | Must be `true` to identify as remarp file |
| `block` | string | Yes | Block name (must match `blocks[].name` in global frontmatter) |
| `title` | string | No | Block title (overrides global blocks[].title) |

### Slide Separator Rules

Slides are separated by `---` on its own line. Directives go **immediately after** the separator, with NO extra `---` block.

#### Recommended: Slide Comment Pattern

For source readability, a number/title comment on each slide is recommended:

```markdown
---
<!-- Slide 1: Cover -->
@type: cover

# AIOps Deep Dive

---
<!-- Slide 2: Agenda -->

## 오늘의 내용
```

The converter ignores these comments, so they have no effect on the output. Using the `<!-- Slide N: Title -->` format consistently makes it easier to navigate the source.

#### WRONG — per-slide frontmatter (creates blank slides)

```markdown
---
<!-- Slide 2: Block Title -->
---
@type: title
@transition: fade
---

# AIOps Foundation
```

The converter splits on `---` and creates empty/comment-only slide fragments.

#### CORRECT — directives immediately after separator

```markdown
---
@type: title
@transition: fade

# AIOps Foundation
```

Directives use `@` prefix on lines immediately after `---`. No wrapping `---` block around them.

### Issue Annotations (`<!-- issue: ... -->`)

Leave improvement prompts inline on a slide. They are automatically removed at build time, and shown as a yellow badge in Preview.

```markdown
---
# AWS Architecture Overview

<!-- issue: 다이어그램이 너무 복잡함, 3개 레이어로 단순화 -->
<!-- issue: 폰트 크기가 작아서 뒤에서 안 보임 -->

- VPC 구조
- Subnet 배치
```

**Behavior**:
- **Preview**: shows a yellow issue badge at the top of the slide
- **Build** (`remarp_to_slides.py build`): generates clean HTML with issues stripped out
- **Issues** (`remarp_to_slides.py issues <path>`): extracts the full list of issues for the project
- **Issues JSON** (`remarp_to_slides.py issues <path> --json`): outputs in JSON format

**Workflow**: A reviewer leaves issues in the VSCode preview → run `/slide-fix` in Claude Code → it reads the issues and applies improvements → removes the issues and rebuilds.

### Supported `:::` Block Types

Only these fenced div blocks are recognized by the converter:

| Block | Purpose |
|-------|---------|
| `:::click` | Fragment animation — content appears on click |
| `:::left` / `:::right` | Two-column layout halves |
| `:::col` | Generic column in grid layouts |
| `:::cell` | Grid cell |
| `:::notes` | Speaker notes (hidden in presentation) |
| `:::canvas` | Canvas DSL diagram block |
| `:::archify` | Explorable Archify diagram (JSON spec → rendered, icon-injected, iframed) |
| `:::css` | Per-slide CSS overrides |
| `:::html` | Raw HTML block (no markdown processing) |
| `:::script` | JavaScript block (executes on slide load) |
| `:::tab "Title"` | Tab section (in `@type: tabs` slides or as inner block) |

**NOT supported** (will render as literal text): `:::compare`, `:::option`, `:::buttons`, `:::timeline`

For tabs slides, use either `:::tab "Title"` blocks or `### ` headings — both are supported. For compare slides, use 2+ `### ` headings. For timeline, use ordered lists (NO `{.click}` — timeline has built-in ↑↓ keyboard step navigation via `__canvasStep`).

### Nesting Blocks (Pandoc-style colon counting)

Blocks can be nested by using **more colons** on the outer block (Pandoc convention). The closing marker must have the **same colon count** as the opening:

```markdown
::::left
Some content in the left column

:::click
This appears on click (nested inside left)
:::

More left content
::::
```

Rules:
- `:::` (3 colons) is the standard inner block delimiter
- `::::` (4+ colons) wraps around inner blocks for nesting
- A closer `::::` only matches an opener with the same colon count
- **Backward compatible**: flat `:::` without nesting works exactly as before

Example — tabs with nested columns:

```markdown
@type: tabs

## My Tabbed Slide

:::::tab "Overview"
::::left
- Point 1
- Point 2
::::
::::right
- Detail A
- Detail B
::::
:::::

:::::tab "Architecture"
:::canvas id=arch
box api "API Gateway" at 100,50 size 120,40
box lambda "Lambda" at 300,50 size 120,40
arrow api lambda "invoke"
:::
:::::
```

### :::html — Raw HTML Block

Embeds raw HTML directly into the slide body without markdown processing. Use for complex interactive layouts that can't be expressed in markdown.

```markdown
:::html
<div class="simulator-layout">
  <div class="slider-group">
    <input type="range" id="cpu" min="0" max="2000" value="500">
  </div>
  <div class="yaml-output" id="output"></div>
</div>
:::
```

- Content is inserted as-is (no markdown conversion)
- Position in slide is preserved (placeholder-based)
- Can be combined with :::css for styling and :::script for behavior
- Multiple :::html blocks per slide are supported

#### :::html Rendering Context

Understanding the environment a `:::html` block renders into helps you avoid layout problems:

- **Render location**: inserted inside `.slide-body` (`flex: 1`)
- **Slide padding already applied**: the outer container already has `2rem 2.7rem` padding, so minimize additional padding inside `:::html` (total ≤60px)
- **CSS variables available**: theme variables such as `var(--bg-card)`, `var(--text)`, `var(--accent)`, `var(--border)` are in scope
- **Utility classes available**: theme layout classes like `.col-2`, `.col-3`, `.flow-h`, `.flow-v` can be used
- **Watch out for `<div>` nested inside `<p>`**: add blank lines before and after `:::html` so the markdown parser doesn't wrap it in a `<p>` tag
- **max-height is required**: set `max-height: 500px` or `calc(100% - 2rem)` on the top-level container
- **Use responsive units**: use `rem`, `%`, `fr`, `clamp()` instead of `px` (except for borders/shadows)
- **Korean text**: `word-break: keep-all; overflow-wrap: break-word;` must be applied

> See `interactive-patterns-guide.md` §0 for detailed layout rules and patterns.

#### :::html Reactive Patterns (ordered content)

Reveal fragments only for ordered content (steps, flows, sequences). Peer cards, comparison grids and reference tables stay visible without fragments. When a `:::html` block shows ordered content, use one of these patterns:

**1. Sequential fragment reveal (the most basic pattern)**

For ordered items, reveal them in sequence with `class="fragment fade-up"` + `data-fragment-index="N"`:

```html
:::html
<div class="col-3" style="gap:1.5rem;">
  <div class="card fragment fade-up" data-fragment-index="1">
    <h4>항목 1</h4><p>설명</p>
  </div>
  <div class="card fragment fade-right" data-fragment-index="2">
    <h4>항목 2</h4><p>설명</p>
  </div>
  <div class="card fragment zoom-in" data-fragment-index="3">
    <h4>항목 3</h4><p>설명</p>
  </div>
</div>
:::
```

**Animation types**: `fade-up`, `fade-right`, `fade-left`, `fade-down`, `zoom-in`, `grow` — pick one that matches the layout direction:
- Vertical flow (top→bottom) → `fade-up`
- Horizontal flow (left→right) → `fade-right`
- Emphasis/key point → `zoom-in`
- Pipeline stage → `fade-right` (implies directionality)

**2. Grouped fragments (related items appear together)**

```html
<div class="fragment fade-up" data-fragment-index="1">
  <p>제목</p>
  <ul><li>항목 A</li><li>항목 B</li></ul>
</div>
```

The heading and its sub-items appear together with the same `data-fragment-index`.

**3. Sequential activation of a flow diagram**

```html
<div class="flow-h" style="gap:1rem;">
  <div class="flow-box fragment fade-right" data-fragment-index="1">Step 1</div>
  <div class="flow-arrow fragment fade-right" data-fragment-index="2">→</div>
  <div class="flow-box fragment fade-right" data-fragment-index="2">Step 2</div>
  <div class="flow-arrow fragment fade-right" data-fragment-index="3">→</div>
  <div class="flow-box fragment fade-right" data-fragment-index="3">Step 3</div>
</div>
```

Group an arrow with the box that follows it under the same index to convey a sense of flow.

**4. Sequential Before/After comparison**

```html
<div class="col-2" style="gap:2rem;">
  <div class="card fragment fade-right" data-fragment-index="1" style="border-color:var(--red);">
    <h4>Before</h4><p>문제 상황</p>
  </div>
  <div class="card fragment zoom-in" data-fragment-index="2" style="border-color:var(--green);">
    <h4>After</h4><p>개선 결과</p>
  </div>
</div>
```

> **Rule**: if a `:::html` block has 3 or more sibling elements, you must apply fragment animation.
> Also make active use of the advanced patterns in `interactive-patterns-guide.md` (sliders, canvas animations, click interactions).

### :::archify — Explorable Archify Diagram (ADR-020)

An [Archify](https://github.com/tt-a1i/archify) diagram the audience navigates — zoom
(MAP→READ→FULL progressive detail), path-aware highlighting, semantic camera. Use it when
the diagram is meant to be **explored** during the talk; a fixed reveal order is
`:::canvas`'s seat, a static artifact is the architecture-diagram path.

```markdown
:::archify id=eks-web
{ "schema_version": 2, "diagram_type": "architecture", "meta": { "title": "EKS Web" },
  "components": [ {"id": "alb", ...}, {"id": "eks", ...} ], ... }
:::
```

- **Content** is an Archify `architecture` JSON spec — inline, or a relative path to a
  `.json` file next to the source markdown.
- **Args**: `id=<slug>` (output name, defaults to a counter) · `icons=off` or
  `icons=<map.json>` (explicit node→icon map) · `height=<css>` (default `100%`).
- **Goal: the diagram looks AWS-official and behaves like part of the deck.** Node ids
  that name AWS services in the shared vocabulary (`ARCH_STEMS` in `layout_aws.py` —
  `route53`, `alb`, `eks`, `s3`, …) or exact icon stems (`Amazon-Route-53`) get the
  official icon injected automatically at build; unmapped nodes stay Archify-styled and
  are listed on stderr. Name spec nodes with vocabulary ids and the icons come for free.
- **Focus invariant**: the diagram is iframed for isolation — arrow keys drive the deck
  until the presenter clicks into the diagram. Nothing in the block may autofocus the
  iframe. Esc returns focus to the deck on a served (same-origin) deck; under `file://`
  the Esc hook cannot reach into the frame, so click outside the diagram instead.
- **Build dependency**: the build renders through a **version-pinned** Archify clone
  (`$ARCHIFY_DIR` or `/tmp/archify`); a missing or wrong-version clone fails the build
  with the exact clone/checkout command. The pin lives in `scripts/archify_icons.py`
  and is guarded by `tests/structure/test-archify-structure-probe.sh` — upgrading
  Archify means updating both together.
- **PPTX export flattens deliberately** (ADR-020 Decision 4): the slide image is the
  diagram's MAP state; the interactive URL rides in the speaker notes
  (`export_pptx.py --base-url` prefixes it with the hosted location).

### :::script — JavaScript Block

Adds JavaScript that executes when the slide loads. Each block is wrapped in an IIFE for scope isolation.

```markdown
:::script
const slider = document.getElementById('cpu');
slider.oninput = () => {
  document.getElementById('output').textContent =
    `resources:\n  requests:\n    cpu: ${slider.value}m`;
};
:::
```

- Wrapped in `(function(){ ... })()` automatically
- Executes after slide HTML is in DOM
- Multiple :::script blocks per slide are supported
- Use with :::html for interactive widgets

---

## Slide Directives

Slide directives control individual slide behavior. Place them on the line immediately after `---`, before slide content. Use `@` prefix.

> **⛔ Required: write an explicit `@type` directive on every slide.**
> Auto-detect can assign an unintended type (e.g. three `###` headings → detected as `compare` and rendered as compare instead of tabs).
> `agenda`, `tabs`, `steps`, and `timeline` always require an explicit `@type`.

```markdown
---
@type: compare
@layout: two-column
@transition: zoom
@background: linear-gradient(135deg, #232F3E, #1a1a2e)
@class: highlight-slide
@timing: 3min
@canvas-id: arch-flow

## Slide Title
```

### Available Directives

| Directive | Values | Description |
|-----------|--------|-------------|
| `@type` | `content`, `compare`, `canvas`, `quiz`, `tabs`, `timeline`, `checklist`, `code`, `agenda`, `steps`, `cards`, `slider`, `cover`, `thankyou`, `iframe` | Slide type |
| `@layout` | `default`, `two-column`, `three-column`, `grid-2x2`, `split-left`, `split-right` | Layout preset |
| `@transition` | `none`, `fade`, `slide`, `convex`, `concave`, `zoom` | Slide-specific transition |
| `@background` | CSS color/gradient/image | Slide background |
| `@class` | CSS class names | Additional CSS classes |
| `@timing` | `Xmin` or `Xs` | Target duration for this slide |
| `@canvas-id` | identifier | Canvas element ID for `@type: canvas` |
| `@fit` | `auto`, `shrink`, `off` | Autofit mode for `.slide-body` content (emits `data-fit` on the slide; overrides frontmatter `fit`). `auto` scales 0.82–1.35, `shrink` only reduces (0.82–1.0), `off` leaves the layout untouched. Unknown values → `INVALID_FIT` warning in `validate` |
| `@hidden` | `true`, `false` | Emits `data-hidden="true"`. Navigation skips the slide; it stays reachable from the sidebar (dimmed), overview (HIDDEN badge), search and `#N`. Presenters can toggle any slide at runtime with `H`, the eye icon on a sidebar thumbnail, or the presenter window's "Hide slide" button (stored per deck in localStorage). `export_pptx.py` skips hidden slides unless `--include-hidden`. Runtime overrides are keyed by the compiler's positional slide id (`s<index>`), so inserting or reordering slides shifts stored overrides onto neighbouring slides on the next build. Unknown values → `INVALID_HIDDEN` warning in `validate` |
| `@img` | `path [align] [size]` | Insert styled image (see below) |

### @img Directive

Insert styled images with alignment and size control:

```markdown
@img: diagrams/architecture.png center 80%
@img: screenshots/console.png left 60%
@img: logo.svg right 200px
```

Parameters (space-separated after path):
- **alignment**: `left`, `center` (default), `right`
- **size**: CSS max-width value (`80%`, `400px`, `50vh`)

Output: `<div>` with text-align + `<img class="slide-img">` with max-width constraint.

### Architecture Diagram Insertion Pattern

For a full architecture overview, insert a PNG/SVG produced with draw.io via `@img:`.
Use the Canvas DSL only when step animation adds real value.

```markdown
---
@type: content
---
## AWS AIOps Service Map

@img: diagrams/aiops-service-map.png center 90%

:::notes
{timing: 3min}
이 슬라이드는 전체 AIOps 아키텍처를 보여줍니다...
:::
```

Store diagram files in the `diagrams/` folder inside the presentation directory:
```
{slug}/
├── diagrams/
│   ├── aiops-service-map.png
│   └── container-observability.png
├── 01-aiops-foundation.md
└── ...
```

**Selection criteria**: a static structure that shows the whole architecture at a glance → `@img:` + a draw.io image. A step-by-step flow explained through animation → `@type: canvas` + the `:::canvas` DSL.

### Type Auto-Detection

Some types are auto-detected from content:

| Content Pattern | Auto-Detected Type |
|-----------------|-------------------|
| `# ` (H1) at slide start | Title slide |
| Multiple `### ` headings | `compare` |
| `[x]` / `[ ]` checkboxes | `quiz` |
| Code fence with 10+ lines | `code` |
| `:::canvas` block | `canvas` |

---

## Column and Grid Layouts

Use fenced div syntax (`:::`) for multi-column layouts.

### Two-Column Layout

```markdown
---
@layout: two-column

## Feature Comparison

::: left
### Pros
- Fast deployment
- Lower cost
- Easy maintenance
:::

::: right
### Cons
- Limited customization
- Vendor lock-in
- Learning curve
:::
```

### Three-Column Layout

```markdown
---
@layout: three-column

## Service Options

::: col
### Basic
- 10 GB storage
- 1 vCPU
- $5/month
:::

::: col
### Standard
- 100 GB storage
- 2 vCPU
- $20/month
:::

::: col
### Premium
- 1 TB storage
- 8 vCPU
- $100/month
:::
```

### 2x2 Grid Layout

```markdown
---
@layout: grid-2x2

## AWS Pillars

::: cell
### Operational Excellence
Automate, document, iterate
:::

::: cell
### Security
Defense in depth, least privilege
:::

::: cell
### Reliability
Fault tolerance, recovery
:::

::: cell
### Performance
Right-size, monitor, optimize
:::
```

### Split Layouts

```markdown
---
@layout: split-left
@background: url(architecture.png) right/50% no-repeat

## Architecture Overview

::: left
The system uses a microservices architecture with:
- API Gateway for routing
- Lambda for compute
- DynamoDB for storage
:::
```

---

## Element Animations (Fragments)

Control reveal order of elements within a slide.

### Inline Click Animation

Add `{.click}` after any element to make it appear on click:

```markdown
## Build Process

1. Code commit triggers pipeline {.click}
2. Unit tests run in parallel {.click}
3. Integration tests validate APIs {.click}
4. Deployment to staging {.click}
5. Canary deployment to production {.click}
```

### Block Click Animation

Wrap multiple elements in `:::click` to animate together:

```markdown
## Deployment Stages

:::click
### Stage 1: Build
- Compile source code
- Run linters
- Generate artifacts
:::

:::click
### Stage 2: Test
- Unit tests
- Integration tests
- Security scans
:::

:::click
### Stage 3: Deploy
- Blue/green deployment
- Health checks
- Rollback capability
:::
```

### Animation Order

Control reveal order with `order=N`:

```markdown
## Out of Order Reveal

Item shown third {.click order=3}

Item shown first {.click order=1}

Item shown second {.click order=2}
```

### Fragment Order Rule: Top-Down Left-Right (td-lr)

> **⛔ In multi-column layouts, always specify an explicit `order=N`.**
> `{.click}` auto-increment follows DOM order, which does not match the
> visual reading order (top→bottom, left→right) in multi-column layouts.

**Single column**: auto-increment is sufficient (DOM order = visual order)

**Multi-column (`:::left`/`:::right`)**: always specify `order=N` explicitly:
```markdown
::: left
- 좌상 항목 {.click order=1}
- 좌하 항목 {.click order=3}
:::

::: right
- 우상 항목 {.click order=2}
- 우하 항목 {.click order=4}
:::
```

Visual order: ①top-left → ②top-right → ③bottom-left → ④bottom-right (Z pattern)

**Multi-column inside a `:::html` block**: specify `data-fragment-index` directly:
```html
<div class="col-2">
  <div class="fragment fade-up" data-fragment-index="1">좌상</div>
  <div class="fragment fade-up" data-fragment-index="2">우상</div>
  <div class="fragment fade-up" data-fragment-index="3">좌하</div>
  <div class="fragment fade-up" data-fragment-index="4">우하</div>
</div>
```

> The `validate` command raises a `FRAGMENT_ORDER` warning when `order=N` is missing in a multi-column layout.

### Simultaneous Reveal (Same Fragment Index)

Items sharing the same `order` value are revealed **simultaneously** with a single click:

```markdown
- 기능 A {.click order=1}
- 기능 B {.click order=1}
- 기능 C {.click order=1}
```

→ one ArrowDown press shows A, B, and C simultaneously

Fragments sharing the same `order` internally receive the same `data-fragment-index`, and the framework reveals/hides the whole group with matching indices at once.

### Animation Types

Specify animation type with the animation name:

```markdown
## Animation Showcase

- Fade in (default) {.click}
- Fade from above {.click .fade-down}
- Fade from below {.click .fade-up}
- Fade from left {.click .fade-left}
- Fade from right {.click .fade-right}
- Grow in size {.click .grow}
- Shrink in size {.click .shrink}
- Highlight yellow {.click .highlight}
- Highlight red {.click .highlight-red}
- Highlight green {.click .highlight-green}
- Strikethrough {.click .strike}
- Fade out {.click .fade-out}
```

### Available Animation Types

| Class | Effect |
|-------|--------|
| `.fade-in` | Fade in (default) |
| `.fade-up` | Fade in from below |
| `.fade-down` | Fade in from above |
| `.fade-left` | Fade in from right |
| `.fade-right` | Fade in from left |
| `.grow` | Scale from 0 to 100% |
| `.shrink` | Scale from 150% to 100% |
| `.highlight` | Yellow background highlight |
| `.highlight-red` | Red background highlight |
| `.highlight-green` | Green background highlight |
| `.strike` | Strikethrough text |
| `.fade-out` | Fade out (for removing elements) |

### Fragment Best Practices

#### Avoid Excessive Per-Line `{.click}`

Adding `{.click}` to every bullet point creates a tedious one-by-one reveal that slows down the presentation. Instead, group related content with `:::click` blocks for meaningful reveals:

```markdown
<!-- BAD: every line clicks individually — boring and slow -->
- CloudWatch 기본 설정 {.click}
- 로그 중앙화 {.click}
- Anomaly Detection 활성화 {.click}
- DevOps Guru 도입 {.click}

<!-- GOOD: group by meaning with :::click blocks -->
:::click
### Phase 1: Foundation (1-2주)
- CloudWatch 기본 설정
- 로그 중앙화
:::

:::click
### Phase 2: Detection (2-4주)
- Anomaly Detection 활성화
- DevOps Guru 도입
:::
```

**When to use `{.click}` (individual):** Independent key points, statistics, or progressive number reveals.
**When to use `:::click` (block):** Title + list, phase + description, card + content — any semantic group.

#### Heading + Children: Use `:::click` Block

`{.click}` on a heading only animates the heading itself — child content below it is pre-visible. To animate a heading together with its content, use `:::click` block:

```markdown
<!-- BAD: heading animates but list stays visible -->
### ROI Analysis {.click}
- Cost savings: $10,000/month
- Time savings: 30hrs/week

<!-- GOOD: heading + list animate as one unit -->
:::click
### ROI Analysis
- Cost savings: $10,000/month
- Time savings: 30hrs/week
:::
```

#### Table Cells: Avoid `{.click}` Inside Tables

`{.click}` in table cells (`<td>`) has limited support. For progressive table reveals, use one of these alternatives:

```markdown
<!-- Option 1: Fragment the entire table row description outside the table -->
**MTTR**: 4hrs → 30min {.click}
**Alert noise**: 1000/day → 50/day {.click}

<!-- Option 2: Use two-column with left=labels, right=values with {.click} -->
@layout: two-column

::: left
### Before
- MTTR: 4 hours
- Alert noise: 1,000+/day
:::

::: right
### After
- MTTR: 30 min {.click}
- Alert noise: 50/day {.click}
:::
```

#### Two-Column Fragment Order

`gen_fragment_wrappers()` processes elements by **type** (`<p>` first, then `<li>`), not by DOM order. If left column uses `<li>` (list items) and right column uses `<p>` (bold text paragraphs), the right column gets lower fragment indices and appears first.

**Solutions:**
1. Use `order=N` to explicitly control reveal order across columns
2. Use the same element type in both columns (both lists or both bold paragraphs)

```markdown
<!-- BAD: mixed types — right column <p> appears before left column <li> -->
::: left
- Item A {.click}
- Item B {.click}
:::
::: right
**Item C** {.click}
**Item D** {.click}
:::

<!-- GOOD: explicit order controls left-to-right reveal -->
::: left
- Item A {.click order=1}
- Item B {.click order=2}
:::
::: right
**Item C** {.click order=3}
**Item D** {.click order=4}
:::
```

### Reference Links

Display reference links at the bottom of a slide. Use the form `{.reference}[text](URL)`:

```markdown
## AIOps 아키텍처

주요 구성 요소를 살펴봅니다.

{.reference}[EKS 모범 사례](https://docs.aws.amazon.com/eks/latest/best-practices/)
{.reference}[CloudWatch 가이드](https://docs.aws.amazon.com/AmazonCloudWatch/latest/monitoring/)
```

Using several on one slide displays them separated by `|` in small text at the bottom. They are automatically stripped from the body text, so they don't affect the slide's content.

#### Content Overflow Prevention (MANDATORY)

**Per-slide content limits** — exceeding these causes vertical overflow:

| Content type | Maximum per slide |
|-------------|------------------|
| Heading + bullet list | 1 heading + 6–8 bullets |
| Heading + paragraphs | 1 heading + 3–4 paragraphs |
| Numbered list + sub-bullets | 3 items with 2 sub-bullets each |
| Bold sections + descriptions | 3 sections (use two-column for 4+) |
| `:::html` block | max-height 500px, total padding ≤60px, responsive units required |

**Rules**:
1. When a slide has 4+ major sections (e.g., a 4-phase roadmap), **must** use `@layout: two-column` and split evenly across `:::left` / `:::right`
2. Numbered list with 4+ items AND sub-bullets → split into two columns (items 1-2 left, 3-4+ right)
3. Never place more than 8 visible elements (bullets, paragraphs, or bold headings) on a single-column slide
4. If `{.click}` fragments reveal 4+ groups, ensure the fully-revealed state still fits within the slide area

When a slide has 4+ major sections, use `@layout: two-column` to split content:

```markdown
<!-- BAD: 4 phases overflow vertically -->
@type: content

## Roadmap
**Phase 1** ... **Phase 2** ... **Phase 3** ... **Phase 4** ...

<!-- GOOD: split into two columns -->
@layout: two-column

## Roadmap

::: left
**Phase 1: Foundation (1-2wk)** {.click}
- Item 1
- Item 2

**Phase 2: Detection (2-4wk)** {.click}
- Item 1
- Item 2
:::

::: right
**Phase 3: Analysis (2-4wk)** {.click}
- Item 1
- Item 2

**Phase 4: Self-Healing (4-8wk)** {.click}
- Item 1
- Item 2
:::
```

---

## Canvas DSL

The Canvas DSL provides a declarative way to create animated diagrams with step-based reveals.

### Canvas Layout Guidelines

Canvas uses a 960×400 coordinate space. Follow these rules to avoid overlapping:

| Rule | Constraint |
|------|-----------|
| **Box min spacing** | 40px gap between boxes (edge to edge) |
| **Icon min spacing** | 60px gap between icons (center to center) |
| **Arrow clearance** | Arrows must not pass through boxes/icons — route around them |
| **Label clearance** | Labels must not overlap with other elements — offset by 10px minimum |
| **X range** | Use 40–880 (leave 40px margins on both sides) |
| **Y range** | Use 30–350 (leave 30px top margin, 50px bottom for labels) |
| **Layer spacing** | Vertical layers should be 80–120px apart |
| **Box width** | `width ≥ label_length × 9` (Korean-script label: `× 14`). E.g., "API Gateway" (11 chars) → width ≥ 99 → use 120 |
| **Column formula** | `X_start = 40 + col_index × (880 / num_cols)`. E.g., 3 cols → X = 40, 333, 627 |
| **Label-arrow gap** | 20px minimum between label text and any arrow path |

**Coordinate calculation formulas (correction for LLM spatial-reasoning error — always use these)**:

> Do not place coordinates "by feel." Apply the formulas below.

Horizontal N-box straight-line flow (A → B → C → ...):
```
gap = (880 - N * box_width) / (N - 1)
x[i] = 40 + i * (box_width + gap)         # i = 0, 1, 2, ...
y = 180                                    # 수직 중앙
```

Two-row layout:
```
row1_y = 100, row2_y = 280
x[i] = 40 + i * (880 / cols_in_row)
```

**Self-check**: after authoring, running the `validate` command's `CANVAS_OVERLAP` check is mandatory.

**Workflow**: For complex diagrams, sketch in drawio or mermaid first to determine optimal layout, then convert coordinates to canvas DSL. This prevents alignment issues that are hard to fix after the fact.

**Column layout quick-reference** (960×400 space):

| Columns | X positions (box center) | Recommended box width |
|---------|-------------------------|----------------------|
| 2 | 240, 720 | 160–200 |
| 3 | 160, 480, 800 | 120–160 |
| 4 | 120, 340, 560, 780 | 100–130 |
| 5 | 100, 270, 480, 650, 820 | 80–110 |

```markdown
<!-- GOOD: evenly spaced 3-column layout -->
:::canvas
box a "Service A" at 80,180 size 120,50 color #FF9900 step 1
box b "Service B" at 380,180 size 120,50 color #FF9900 step 2
box c "Service C" at 680,180 size 120,50 color #3B48CC step 3
arrow a -> b "request" step 4
arrow b -> c "query" step 4
:::

<!-- BAD: elements too close, labels overlap -->
:::canvas
box a "Service A" at 100,200 size 120,60 color #FF9900
box b "Service B" at 180,200 size 120,60 color #FF9900
:::
```

### Basic Canvas Block

```markdown
---
@type: canvas
@canvas-id: simple-arch

## Simple Architecture

:::canvas
box api "API Gateway" at 100,200 size 120,60 color #FF9900
box lambda "Lambda" at 300,200 size 120,60 color #FF9900
box dynamo "DynamoDB" at 500,200 size 120,60 color #3B48CC

arrow api -> lambda "invoke"
arrow lambda -> dynamo "read/write"
:::
```

### Canvas Elements

#### Box Element
```
box <id> "<label>" at <x>,<y> size <width>,<height> color <color> [step <n>]
```

```markdown
:::canvas
box user "User" at 50,100 size 80,40 color #232F3E
box web "Web App" at 200,100 size 100,50 color #FF9900 step 2
box db "Database" at 400,100 size 100,50 color #3B48CC step 3
:::
```

#### Circle Element
```
circle <id> "<label>" at <x>,<y> radius <r> color <color> [step <n>]
```

```markdown
:::canvas
circle start "Start" at 50,100 radius 30 color #4CAF50
circle process "Process" at 200,100 radius 40 color #FF9900 step 2
circle end "End" at 350,100 radius 30 color #f44336 step 3
:::
```

#### Icon Element
```
icon <id> "<aws-service>" at <x>,<y> size <s> [step <n>]
```

AWS service names map to Architecture Icons:

```markdown
:::canvas
icon gw "API-Gateway" at 100,150 size 48
icon fn "Lambda" at 250,150 size 48 step 2
icon table "DynamoDB" at 400,150 size 48 step 3
:::
```

#### Arrow Element (Orthogonal Routing)

Arrows are automatically routed along orthogonal paths. Instead of a straight diagonal line, a draw.io-style right-angle path is generated using only horizontal/vertical segments.

```
arrow <from-id> -> <to-id> "<label>" [color <color>] [style <dashed|dotted>] [step <n>]
```

Routing patterns:
- **Straight line**: when the two elements are aligned on the same axis
- **L-shape**: side↔top/bottom anchor combination (horizontal→vertical or vertical→horizontal)
- **Z-shape**: when anchors are of the same type but the axes are offset (horizontal→vertical→horizontal or vertical→horizontal→vertical)

Automatic anchor selection: the optimal anchor pair (left/right/top/bottom center) is chosen based on the primary direction of movement (dx vs dy). If another element is in the way, a collision-avoiding path is generated automatically.

```markdown
:::canvas
box a "Service A" at 50,100 size 100,50 color #232F3E
box b "Service B" at 250,100 size 100,50 color #232F3E

arrow a -> b "HTTP" step 2
arrow b -> a "Response" color #4CAF50 style dashed step 3
:::
```

#### Group Element
```
group "<label>" containing <id1>, <id2>, ... [color <color>] [step <n>]
```

```markdown
:::canvas
box web1 "Web 1" at 100,100 size 80,40 color #FF9900
box web2 "Web 2" at 100,160 size 80,40 color #FF9900
box web3 "Web 3" at 100,220 size 80,40 color #FF9900

group "Auto Scaling Group" containing web1, web2, web3 color #232F3E
:::
```

### Step-Based Reveal

Use `step N` on any element to control when it appears:

```markdown
---
@type: canvas
@canvas-id: data-flow

## Data Pipeline

:::canvas
# Step 1: Source appears first
icon s3src "S3" at 50,150 size 48 step 1
box source "Source Bucket" at 30,210 size 90,30 color #3B48CC step 1

# Step 2: Processing layer
icon lambda "Lambda" at 200,150 size 48 step 2
box transform "Transform" at 180,210 size 90,30 color #FF9900 step 2

# Step 3: Destination
icon s3dst "S3" at 350,150 size 48 step 3
box dest "Dest Bucket" at 330,210 size 90,30 color #3B48CC step 3

# Step 4: Arrows connect everything
arrow source -> transform "trigger" step 4
arrow transform -> dest "write" step 4
:::
```

### JavaScript Escape Hatch

For complex animations beyond DSL capabilities, use raw JavaScript:

```markdown
:::canvas js
const canvas = document.getElementById('complex-animation');
const ctx = canvas.getContext('2d');

// Custom animation logic
function animate() {
  ctx.clearRect(0, 0, canvas.width, canvas.height);
  // ... custom drawing code
  requestAnimationFrame(animate);
}
animate();
:::
```

### Canvas Prompt (LLM-Assisted)

Use `:::canvas prompt` or the shorthand `:::prompt` to describe an animation in natural language. The reactive-presentation-agent reads the prompt, consults the `canvas-animation-prompt.md` reference, generates Canvas JS code, and replaces the block with `:::canvas js` before building HTML.

```markdown
:::prompt
ALB → Lambda → DynamoDB 트래픽 흐름
Step 1: 서비스 아이콘 표시
Step 2: 화살표 연결하며 데이터 흐름 표시
:::
```

> `:::prompt` is shorthand for `:::canvas prompt`. Both behave identically.

#### Prompt Structure Guidelines

For best results, structure prompts with these elements:

| Element | Description | Example |
|---------|-------------|---------|
| **Components** | AWS services or boxes to display | `ALB, Lambda, DynamoDB` |
| **Flow** | Connections and data direction | `ALB → Lambda → DynamoDB` |
| **Steps** | Reveal order for keyboard navigation | `Step 1: ..., Step 2: ...` |
| **Style** | Animation style or visual effects | `particle effect`, `pulse animation` |

#### Workflow

```
1. Author writes :::prompt (or :::canvas prompt) in .md
2. Converter outputs placeholder HTML (CANVAS_PROMPT_PENDING)
3. 사용자가 prompt 텍스트를 리뷰/수정 (선택)
4. "반영해주세요" / "rebuild" → Agent reads prompt + canvas-animation-prompt.md
5. Agent generates Canvas JS and replaces :::prompt → :::canvas js
6. Re-run converter for final HTML with working animation
```

> **Note**: The converter treats `:::canvas prompt` and `:::prompt` as passthrough — it outputs a placeholder. The actual code generation happens at the agent level (Phase 6 rebuild or Phase 7 enhancement), not in the converter.

---

## Speaker Notes

Add presenter notes with timing cues and markers.

### Basic Notes

```markdown
## Slide Title

Content here

:::notes
Remember to explain the cost implications.
Mention that this feature was added in version 2.3.
:::
```

### Timing Markers

```markdown
:::notes
{timing: 3min}
This slide should take about 3 minutes to cover.
Key points:
- Explain the architecture
- Show the demo
- Answer questions
:::
```

### Good Speaker Notes Example

```markdown
:::notes
{timing: 2min}
{cue: pause}
이 슬라이드에서는 CloudWatch Container Insights의 핵심 메트릭 3가지를 살펴보겠습니다.

먼저 CPU 사용률인데요, 단순히 높다 낮다가 아니라 request 대비 실제 사용량의 비율을 봐야 합니다.
실무에서 흔한 실수가 limit만 설정하고 request를 너무 낮게 잡는 건데, 이러면 스케줄러가 노드를 과밀하게 채워서 throttling이 발생합니다.

두 번째로 메모리 Working Set인데요, RSS가 아니라 Working Set을 봐야 하는 이유는 커널이 실제로 회수할 수 없는 메모리가 이것이기 때문입니다.

{cue: question}
혹시 여기서 OOMKilled를 경험해보신 분 계신가요? — 네, 대부분 이 메트릭을 모니터링하지 않아서 발생합니다.

{cue: transition}
그러면 이 메트릭들을 실시간으로 어떻게 대시보드에 구성하는지 다음 슬라이드에서 보겠습니다.
:::
```

### Cue Markers

```markdown
:::notes
{timing: 5min}
{cue: demo}
Live demo of the deployment pipeline.

{cue: pause}
Give audience time to absorb the architecture diagram.

{cue: question}
Ask: "Has anyone implemented this pattern?"

{cue: transition}
Transition to the next section on security.
:::
```

### Available Cues

| Cue | Purpose |
|-----|---------|
| `{cue: demo}` | Reminder to show live demonstration |
| `{cue: pause}` | Pause for audience absorption |
| `{cue: question}` | Ask audience a question |
| `{cue: transition}` | Verbal transition to next topic |
| `{cue: poll}` | Launch audience poll |
| `{cue: break}` | Take a break |

### Structured Note Schema (recommended for content slides)

Free-form notes still work, but content slides read far better when the `:::notes`
block follows a **layered schema** (a superset of the free-form style — `{timing}` /
`{cue}` markers are kept). Layers, in order (the `{timing}`/`{cue}` markers are a
preamble; the content layers are `[요약]` → spoken → `[약어]` → `[출처]` → `[변경이력]`):

1. **`{timing}` / `{cue}` markers** — kept exactly as before (timing first, cues inline).
2. **`[요약]`** — 3–5 one-line bullets summarizing the slide's key points so the
   speaker can scan them at a glance. The `NOTE_STRUCTURE` lint warns when a content
   slide's notes omit this `[요약]` layer.
3. **Spoken script** — the actual talk track for one presenter, written as natural
   speech in 존댓말 rather than a read-aloud report, with inline `{cue: ...}` markers
   where you want to pause, ask, or transition. This is the canonical voice rule for
   speaker notes (see "Spoken script voice" below).
   On a slide with steps, put exactly one `↓` per press the slide takes right after the sentence
   that finishes a step (a quick check counts one); the presenter window draws it as a badge.
   Never write what to press ("아래 화살표로", "눌러 볼게요"), and use no `↓` in `[요약]`,
   `[출처]`, `[약어]` or `{...}` markers. See [step-guidance.md](step-guidance.md#3-down-marks-in-the-speaker-notes).

#### Spoken script voice

Write the way a good live presenter talks to the room. These are patterns to apply,
not phrases to copy:

- **Soft spoken endings**: mix `~거든요`, `~잖아요`, `~예요`, `~하시면 돼요` with
  `~합니다`. Do not end every sentence with `~하겠습니다`.
- **Scenes and analogies**: explain with something the audience can picture from their
  own work (opening a warehouse door and carrying every tool to the desk, coming back
  from a one-hour meeting to a cold cache), not with an abstract definition.
- **Ask, then answer**: pose the question the audience is likely thinking ("왜 이럴 때는
  clear가 더 나을까요?"), pause with `{cue: question}`, then answer it.
- **Connect backwards and forwards**: refer to what was said earlier ("아까 훅에서 봤던")
  and bridge to the next slide in one natural sentence.
- **Repeat the one thing that matters**: restate the key takeaway once in different, short
  words, then use a signpost such as "자, 다음은" or "하나 더 있어요".
- **Concrete over general**: give the real number, the command to type, or the setting to
  check ("세션을 켜고 `/context`를 쳐 보세요, 5%에서 60%까지 차 있을 수 있어요").
- **Sentences you can say in one breath**: break long ones, and allow a spoken fragment
  when it lands the point. Keep every sentence something a person would actually say.
- Notes still follow the copy-style rules (no em dashes or middle dots) and never tell
  the audience to hold questions (`AUDIENCE_TONE`).
4. **`[약어]`** — abbreviations the stated audience may not know (omit the block
   if there are none). Use `audience` and `level`, not a blanket exemption for
   API, JSON, EKS or S3. These presenter notes supplement the audience-facing
   explanations required by [Audience-aware explanations](authoring-rules.md#audience-aware-explanations).
5. **`[출처]`** — **conditional**: include only on slides that cite numbers, benchmarks,
   or vendor claims. Omit otherwise.
6. **`[변경이력]`** — optional and lightweight; git history is the canonical record, so
   use this only for a one-line "what changed and why" when it helps the speaker.

Full example:

```markdown
:::notes
{timing: 2min}
{cue: pause}
[요약]
• Container Insights 핵심 메트릭은 CPU, 메모리, 네트워크 3가지
• request 대비 사용률을 봐야 함 (limit만 보면 throttling을 놓침)
• 메모리는 RSS가 아니라 Working Set 기준

클러스터가 느려졌을 때 제일 먼저 열어보는 게 Container Insights인데요, 메트릭이 많아서
처음엔 뭘 봐야 할지 막막하거든요. 오늘은 딱 세 가지만 보면 돼요. CPU, 메모리, 네트워크예요.
먼저 CPU는 limit이 아니라 request 대비 사용률을 보셔야 해요. limit만 보면 throttling이
일어나고 있는데도 모르고 지나가거든요.

{cue: question}
혹시 파드가 OOMKilled로 갑자기 죽은 경험 있으세요? 대부분 메모리를 안 보고 있다가 생기는 일이에요.
그래서 메모리는 RSS가 아니라 Working Set으로 보세요. 이거 하나만 기억하셔도 충분해요.

{cue: transition}
자, 이 세 가지를 눈으로 한 번에 보려면 대시보드가 필요하죠. 다음 슬라이드에서 같이 만들어 볼게요.

[약어]
• RSS: Resident Set Size, 프로세스가 점유한 물리 메모리

[출처]
• AWS Container Insights 문서, throttling 임계값 수치
:::
```

---

## Interactive Slide Types

### Quiz Slides

Quizzes are auto-detected when content contains `[x]` or `[ ]` checkboxes:

```markdown
---
@type: quiz

## Knowledge Check

**Q1: Which service provides serverless compute?**
- [ ] EC2
- [x] Lambda
- [ ] ECS
- [ ] EKS

**Q2: What is the maximum Lambda timeout?**
- [ ] 5 minutes
- [x] 15 minutes
- [ ] 30 minutes
- [ ] 60 minutes

**Q3: Lambda supports which runtimes? (Select all)**
- [x] Python
- [x] Node.js
- [x] Java
- [ ] COBOL
```

### Compare Slides

Comparison slides use toggle buttons to switch between options:

```markdown
---
@type: compare

## EC2 vs Lambda

### EC2
- Full control over instance
- Persistent compute
- Pay per hour
- Best for: Long-running workloads

### Lambda
- Serverless, no management
- Event-driven
- Pay per invocation
- Best for: Short, bursty workloads
```

### Tabs Slides

Tabbed content for organizing related information:

````markdown
---
@type: tabs

## Configuration Examples

### YAML
```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: app-config
data:
  database_url: "postgres://..."
```

### JSON
```json
{
  "apiVersion": "v1",
  "kind": "ConfigMap",
  "metadata": {
    "name": "app-config"
  }
}
```

### TOML
```toml
[database]
url = "postgres://..."
```
````

### Timeline Slides

Horizontal timeline for sequential events with step descriptions and ↑↓ keyboard navigation.

Two input formats supported:

**Format 1: ### headings with description lines**
```markdown
---
@type: timeline

## Project Milestones

### Q1 2025
Design phase complete
Architecture approved

### Q2 2025
Development sprint 1-3
Alpha release

### Q3 2025
Beta testing
Performance optimization

### Q4 2025
Production launch
GA release
```

**Format 2: Numbered list with bold title + description**
```markdown
---
@type: timeline

## Upgrade Steps

1. **Pre-check** — Verify cluster health and backup
2. **Control Plane** — Upgrade EKS control plane version
3. **Add-ons** — Update CoreDNS, kube-proxy, VPC CNI
4. **Node Groups** — Rolling update managed node groups
5. **Validation** — Run smoke tests and verify workloads
```

Features:
- **Dynamic dot sizing**: Dots scale based on step count (≤3: large, 4-5: medium, 6-7: small, ≥8: compact)
- **Description text**: Lines below each `###` heading appear as description text
- **Keyboard navigation**: ↑↓ keys step through timeline, highlighting active step with done/active states

> **WARNING**: Do NOT add `{.click}` to timeline items. Timeline uses its own `__canvasStep` keyboard navigation (↑↓ keys). Adding `{.click}` breaks the bold-title regex parsing in the converter and prevents step separation. Timeline items are revealed by ↑↓ navigation, not by click fragments.

### Agenda Slides

Session agenda with numbered dots, time labels, connectors, and optional break markers.

**Directives:**
- `@timing` — total session duration (displayed as subtitle)

**Syntax:**

```markdown
@type: agenda
@timing: 40min

## Agenda

1. 개요 & 아키텍처 (10분)
2. 네트워킹 & 트래픽 (10분)
3. 노드 구성 & 운영 (10분)
- Break (5분)
4. 고급 패턴 & 전략적 가치 (10분)

> 각 Block이 끝날 때마다 Q&A 시간이 있습니다.
```

**Rules:**
- Use topic names only — do NOT prefix with "Block N" (the renderer adds numbered dots automatically)
- Break items: `- Break (duration)` or `- 휴식 (duration)` — rendered as ☕ break marker
- Use `@timing` directive to show total session duration
- Add a `> blockquote` for callout text below the timeline

**Rendering:**
- Numbered items → horizontal dots with connectors
- `- Break (duration)` or `- 휴식 (duration)` → yellow break marker with ☕
- First numbered step gets `active` highlight
- `> blockquote` text → callout box below the timeline
- `@timing` value → subtitle "총 X 세션"

### Steps Slides

Process visualization with numbered step indicators. Unlike agenda (which shows session schedule with time labels), steps are for generic process/workflow diagrams.

**Directives:**
- `@steps-shape`: `circle` (default), `rect`, or `icon`
- `@steps-layout`: `horizontal` (default) or `vertical`
- `@steps-icon`: path to icon file (used when shape is `icon`)

**Format 1: ### headings with descriptions**
```markdown
---
@type: steps
@steps-shape: circle
@steps-layout: horizontal

## 이번 세션에서 다룰 내용

### 현황 분석
운영 환경의 문제점과 과제

### 자동화 설계
이벤트 기반 자동 복구 아키텍처

### 구현 및 검증
Lambda + EventBridge 실전 구현
```

**Format 2: Numbered list with bold title + description**
```markdown
---
@type: steps
@steps-shape: rect

## Agenda

1. **Problem Statement** — Why manual remediation fails at scale
2. **Architecture Design** — Event-driven auto-remediation patterns
3. **Implementation** — Step-by-step Lambda + EventBridge walkthrough
4. **Live Demo** — See it in action {.click}
```

**Format 3: Vertical layout with icons**
```markdown
---
@type: steps
@steps-shape: icon
@steps-layout: vertical
@steps-icon: icons/Architecture-Service-Icons_07312025/Arch_AWS-Lambda_48.svg

## Process Flow

### Detect
CloudWatch alarm triggers EventBridge rule

### Evaluate
Lambda function assesses the incident severity

### Remediate
Automated runbook executes corrective action
```

Features:
- **Shape options**: `circle` (numbered circles), `rect` (rounded rectangles), `icon` (custom SVG/PNG)
- **Layout options**: `horizontal` (side-by-side) or `vertical` (stacked)
- **Click reveal**: Add `{.click}` to step titles for fragment animation
- **Connectors**: Automatic lines between steps

### Checklist Slides

Interactive click-to-toggle checklists. Items can include expandable code blocks that reveal on check:

```markdown
---
@type: checklist

## Deployment Checklist

- [ ] Code review approved
- [ ] Unit tests passing
- [ ] Enable Network Policy
  ```yaml
  apiVersion: networking.k8s.io/v1
  kind: NetworkPolicy
  metadata:
    name: deny-all
  ```
- [ ] Configure Pod Identity
  ```bash
  aws eks create-pod-identity-association \
    --cluster-name my-cluster \
    --namespace default \
    --service-account my-sa
  ```
- [ ] Monitoring alerts configured
```

When a checklist item has a code block underneath, clicking the checkbox expands/collapses the code block.

---

## Data Visualization in Remarp

Remarp supports data visualization through Chart.js integration and custom HTML/CSS patterns for KPI cards, dashboards, and infographics.

### Chart.js Slides

To use Chart.js in Remarp slides, inject the Chart.js CDN via the `@head` directive in frontmatter:

```markdown
---
@type: content
@head: <script src="https://cdn.jsdelivr.net/npm/chart.js"></script>
---
```

Alternatively, inject Chart.js directly in an `:::html` block within the slide.

**IMPORTANT**: Always include `Chart.defaults.animation = false;` before creating charts. This ensures reliable rendering, especially when navigating between slides or exporting to PDF.

### Chart.js in :::canvas js vs HTML <canvas>

There are two approaches for canvas-based graphics in Remarp:

| Approach | Use Case | API |
|----------|----------|-----|
| `:::canvas js` block | Custom canvas drawing with step navigation | Uses reactive-presentation canvas system (`setupCanvas`, `Colors`, step navigation) |
| `<canvas>` in `:::html` block | Standard Chart.js charts | Uses Chart.js API directly |

**Recommendation**: Use `:::html` with `<canvas>` for Chart.js charts (bar, line, pie, doughnut, etc.). Use `:::canvas js` only for custom procedural drawing that needs the reactive-presentation canvas system with step-based reveals.

### KPI Card Slide Example

KPI cards display key metrics with delta indicators:

```markdown
---
@type: content
---
# Monthly Performance

:::html
<div class="kpi-row">
  <div class="kpi-card">
    <div class="kpi-value">$2.4M</div>
    <div class="kpi-delta positive">↑ 12.5%</div>
    <div class="kpi-label">Revenue</div>
  </div>
  <div class="kpi-card">
    <div class="kpi-value">1,847</div>
    <div class="kpi-delta positive">↑ 8.3%</div>
    <div class="kpi-label">Active Users</div>
  </div>
  <div class="kpi-card">
    <div class="kpi-value">99.9%</div>
    <div class="kpi-delta negative">↓ 0.1%</div>
    <div class="kpi-label">Uptime</div>
  </div>
</div>
:::
```

The `.kpi-row`, `.kpi-card`, `.kpi-value`, `.kpi-delta`, and `.kpi-label` classes are provided by the reactive-presentation theme. Use `.positive` or `.negative` on `.kpi-delta` to show green/red coloring.

### Dashboard Slide Example

Combine KPI cards with Chart.js charts for dashboard-style slides:

```markdown
---
@type: content
@head: <script src="https://cdn.jsdelivr.net/npm/chart.js"></script>
---
# Service Dashboard

:::html
<div class="kpi-row" style="margin-bottom: 1rem;">
  <div class="kpi-card">
    <div class="kpi-value">342</div>
    <div class="kpi-delta positive">↑ 15%</div>
    <div class="kpi-label">Requests/sec</div>
  </div>
  <div class="kpi-card">
    <div class="kpi-value">23ms</div>
    <div class="kpi-delta positive">↑ 5%</div>
    <div class="kpi-label">P99 Latency</div>
  </div>
</div>
<div class="chart-container">
  <canvas id="dash-chart"></canvas>
</div>
<script>
Chart.defaults.animation = false;
new Chart(document.getElementById('dash-chart'), {
  type: 'line',
  data: {
    labels: ['Mon','Tue','Wed','Thu','Fri','Sat','Sun'],
    datasets: [{
      label: 'Requests',
      data: [280,310,295,342,380,290,310],
      borderColor: '#6c5ce7',
      backgroundColor: 'rgba(108,92,231,0.1)',
      fill: true, tension: 0.3
    }]
  },
  options: { plugins: { legend: { labels: { color: '#9ba1b8' }}}, scales: { x: { ticks: { color: '#6b7194' }}, y: { ticks: { color: '#6b7194' }, grid: { color: '#2d3250' }}}}
});
</script>
:::
```

### Infographic Slide Example

Create infographic-style slides with hero stats, icon grids, and progress bars:

```markdown
---
@type: content
---
# Cloud Migration Progress

:::html
<div class="infographic">
  <!-- Hero Stat -->
  <div class="hero-stat">
    <div class="hero-value">78%</div>
    <div class="hero-label">Migration Complete</div>
  </div>

  <!-- Icon Grid -->
  <div class="icon-grid">
    <div class="icon-item completed">
      <img src="icons/Arch_Amazon-EC2_48.svg" alt="EC2">
      <span>EC2 Instances</span>
    </div>
    <div class="icon-item completed">
      <img src="icons/Arch_Amazon-RDS_48.svg" alt="RDS">
      <span>Databases</span>
    </div>
    <div class="icon-item in-progress">
      <img src="icons/Arch_Amazon-S3_48.svg" alt="S3">
      <span>Storage</span>
    </div>
    <div class="icon-item pending">
      <img src="icons/Arch_AWS-Lambda_48.svg" alt="Lambda">
      <span>Serverless</span>
    </div>
  </div>

  <!-- Progress Bars -->
  <div class="progress-section">
    <div class="progress-item">
      <span class="progress-label">Compute</span>
      <div class="progress-bar"><div class="progress-fill" style="width: 100%"></div></div>
      <span class="progress-value">100%</span>
    </div>
    <div class="progress-item">
      <span class="progress-label">Database</span>
      <div class="progress-bar"><div class="progress-fill" style="width: 85%"></div></div>
      <span class="progress-value">85%</span>
    </div>
    <div class="progress-item">
      <span class="progress-label">Storage</span>
      <div class="progress-bar"><div class="progress-fill" style="width: 60%"></div></div>
      <span class="progress-value">60%</span>
    </div>
  </div>
</div>
:::
```

Use the `.completed`, `.in-progress`, and `.pending` classes on `.icon-item` elements to indicate status with appropriate styling.

---

## Code Blocks

Enhanced code blocks with highlighting and metadata.

### Basic Code Block

````markdown
```python
def handler(event, context):
    return {
        'statusCode': 200,
        'body': json.dumps('Hello from Lambda!')
    }
```
````

### Line Highlighting

Highlight specific lines with `{highlight="..."}`:

````markdown
```python {highlight="3-5"}
def handler(event, context):
    # Process the event
    user_id = event['pathParameters']['userId']
    action = event['queryStringParameters'].get('action', 'read')
    timestamp = datetime.now().isoformat()

    return {'statusCode': 200, 'body': 'OK'}
```
````

Highlight formats:
- `{highlight="3"}` - Single line
- `{highlight="3-5"}` - Range
- `{highlight="1,3,7-9"}` - Multiple lines/ranges

### Filename Display

Show filename above code block:

````markdown
```yaml {filename="serverless.yml"}
service: my-api
provider:
  name: aws
  runtime: python3.9
  region: us-east-1

functions:
  hello:
    handler: handler.hello
    events:
      - http:
          path: /hello
          method: get
```
````

### Combined Attributes

````markdown
```typescript {filename="handler.ts" highlight="5-8"}
import { APIGatewayEvent, Context } from 'aws-lambda';

export async function handler(event: APIGatewayEvent, context: Context) {
  const userId = event.pathParameters?.userId;

  // Highlighted: Input validation
  if (!userId) {
    return { statusCode: 400, body: 'Missing userId' };
  }

  return { statusCode: 200, body: `Hello ${userId}` };
}
```
````

### Diff Display

Show code changes with diff syntax:

````markdown
```diff {filename="config.yaml"}
 database:
   host: localhost
-  port: 5432
+  port: 5433
   name: myapp
+  pool_size: 10
```
````

---

## Backward Compatibility

Remarp maintains backward compatibility with Marp format:

| Marp Syntax | Remarp Equivalent | Notes |
|-------------|-------------------|-------|
| `marp: true` | `remarp: true` | Both work, remarp enables new features |
| `<!-- type: X -->` | `@type: X` | HTML comments still work |
| `<!-- notes: ... -->` | `:::notes ... :::` | Both supported |
| `<!-- block: name -->` | `block: name` in frontmatter | Frontmatter preferred |
| Plain markdown | Same | Full markdown support |

### Migration Example

**Marp format:**
```markdown
---
marp: true
title: My Presentation
blocks:
  - name: intro
    title: "Introduction"
    duration: 20
---

<!-- block: intro -->

# Welcome
Introduction content

---
<!-- type: compare -->
## Options

### Option A
Content A

### Option B
Content B

<!-- notes: Remember to explain both options -->
```

**Remarp format:**
```markdown
---
remarp: true
version: 1
title: My Presentation
blocks:
  - name: intro
    title: "Introduction"
    duration: 20
---

---
remarp: true
block: intro
---

# Welcome
Introduction content

---
@type: compare

## Options

::: left
### Option A
Content A
:::

::: right
### Option B
Content B
:::

:::notes
Remember to explain both options
:::
```

---

## Complete Example: Multi-Block Presentation

### _presentation.md

```yaml
---
remarp: true
version: 1
title: "AWS Serverless Architecture"
author: "Cloud Team"
date: 2025-03-01
event: "AWS Tech Talk"
lang: en

blocks:
  - name: fundamentals
    title: "Serverless Fundamentals"
    duration: 25
  - name: patterns
    title: "Architecture Patterns"
    duration: 30
  - name: hands-on
    title: "Hands-On Lab"
    duration: 35

theme:
  primary: "#232F3E"
  accent: "#FF9900"

transition:
  default: slide
  duration: 400
---
```

### 01-fundamentals.md

```markdown
---
remarp: true
block: fundamentals
---

# AWS Serverless Architecture
Serverless Fundamentals (25 min)

:::notes
{timing: 2min}
Welcome everyone. Quick intro, then dive into serverless concepts.
:::

---

## What is Serverless?

- No server management {.click}
- Auto-scaling built-in {.click}
- Pay-per-use pricing {.click}
- Event-driven execution {.click}

:::notes
{timing: 3min}
{cue: question}
Ask who has used Lambda before.
:::

---
@type: compare

## Serverless vs Traditional

::: left
### Traditional
- Provision servers
- Manage capacity
- Pay for idle time
- OS patching required
:::

::: right
### Serverless
- No servers to manage
- Auto-scales to zero
- Pay only for execution
- Fully managed
:::

---
@type: canvas
@canvas-id: lambda-flow

## Lambda Execution Model

:::canvas
icon trigger "API-Gateway" at 50,150 size 48 step 1
icon lambda "Lambda" at 200,150 size 48 step 2
icon dynamo "DynamoDB" at 350,150 size 48 step 3

arrow trigger -> lambda "invoke" step 4
arrow lambda -> dynamo "read/write" step 5
:::

:::notes
{timing: 5min}
{cue: demo}
Show the Lambda console and execution flow.
:::

---
@type: quiz

## Quick Check

**Q1: Lambda maximum timeout?**
- [ ] 5 minutes
- [x] 15 minutes
- [ ] 30 minutes

**Q2: Lambda pricing is based on?**
- [ ] Provisioned capacity
- [x] Request count + duration
- [ ] Fixed monthly fee
```

### 02-patterns.md

````markdown
---
remarp: true
block: patterns
---

# Architecture Patterns
Architecture Patterns (30 min)

---
@layout: two-column

## Common Patterns

::: left
### Synchronous
- API Gateway + Lambda
- Direct invocation
- Request/Response
:::

::: right
### Asynchronous
- S3 + Lambda
- SQS + Lambda
- EventBridge + Lambda
:::

---
@type: canvas
@canvas-id: api-pattern

## API Backend Pattern

:::canvas
box client "Client" at 30,150 size 80,40 color #232F3E step 1

icon apigw "API-Gateway" at 150,140 size 48 step 2
icon lambda "Lambda" at 280,140 size 48 step 3
icon dynamo "DynamoDB" at 410,140 size 48 step 4

arrow client -> apigw "HTTPS" step 5
arrow apigw -> lambda "invoke" step 5
arrow lambda -> dynamo "query" step 6
:::

---
@type: tabs

## Code Examples

### Python
```python {filename="handler.py" highlight="4-6"}
import json
import boto3

def handler(event, context):
    # Extract path parameter
    user_id = event['pathParameters']['userId']

    dynamodb = boto3.resource('dynamodb')
    table = dynamodb.Table('Users')

    response = table.get_item(Key={'userId': user_id})
    return {
        'statusCode': 200,
        'body': json.dumps(response.get('Item', {}))
    }
```

### Node.js
```javascript {filename="handler.js" highlight="3-5"}
const AWS = require('aws-sdk');

exports.handler = async (event) => {
  // Extract path parameter
  const userId = event.pathParameters.userId;

  const dynamodb = new AWS.DynamoDB.DocumentClient();
  const result = await dynamodb.get({
    TableName: 'Users',
    Key: { userId }
  }).promise();

  return {
    statusCode: 200,
    body: JSON.stringify(result.Item || {})
  };
};
```

---
@type: timeline

## Evolution of Serverless

### 2014
AWS Lambda launched
Event-driven compute

### 2016
API Gateway integration
Serverless APIs

### 2019
Lambda Layers
Provisioned Concurrency

### 2022
Lambda SnapStart
Function URLs

### 2024
Advanced observability
Native OpenTelemetry
````

### 03-hands-on.md

````markdown
---
remarp: true
block: hands-on
---

# Hands-On Lab
Hands-On Lab (35 min)

:::notes
{timing: 2min}
{cue: transition}
Now let's build something together.
:::

---
@type: checklist

## Lab Prerequisites

- [ ] AWS Account with admin access
- [ ] AWS CLI installed and configured
- [ ] Node.js 18+ or Python 3.9+
- [ ] SAM CLI installed
- [ ] Code editor (VS Code recommended)

---

## Step 1: Create Lambda Function

```bash {filename="terminal"}
# Initialize SAM project
sam init --runtime python3.9 --name my-api

# Navigate to project
cd my-api
```

:::click
After running these commands, you'll have a project structure:
```
my-api/
  template.yaml
  hello_world/
    app.py
    requirements.txt
```
:::

---
@layout: split-left

## Step 2: Deploy

::: left
```bash {filename="terminal" highlight="2,5"}
# Build the application
sam build

# Deploy with guided prompts
sam deploy --guided
```

Follow the prompts:
1. Stack name: `my-api`
2. Region: `us-east-1`
3. Confirm changes: `Y`
:::

:::notes
{timing: 10min}
{cue: demo}
Walk through deployment in terminal.
Explain each SAM deploy prompt.
:::

---
@type: canvas
@canvas-id: final-arch

## Final Architecture

:::canvas
group "AWS Cloud" containing apigw, lambda, dynamo, logs color #232F3E

icon apigw "API-Gateway" at 100,150 size 48 step 1
icon lambda "Lambda" at 250,150 size 48 step 2
icon dynamo "DynamoDB" at 400,150 size 48 step 3
icon logs "CloudWatch" at 250,280 size 48 step 4

arrow apigw -> lambda "REST" step 5
arrow lambda -> dynamo "CRUD" step 5
arrow lambda -> logs "logs" style dashed step 6
:::

---

## Lab Complete!

:::click
### What We Built
- Serverless REST API
- Lambda function with DynamoDB
- CloudWatch logging
:::

:::click
### Next Steps
- Add authentication with Cognito
- Implement CI/CD with CodePipeline
- Add custom domain with Route 53
:::

:::notes
{timing: 3min}
Wrap up, answer questions.
Share links to documentation.
:::
````

---

## CLI Usage

```bash
# Convert single file
remarp build presentation.md -o ./output/

# Convert multi-file project
remarp build ./my-presentation/ -o ./output/

# Watch mode for development
remarp watch ./my-presentation/ -o ./output/

# Export to PDF
remarp export presentation.md --format pdf

# Validate without building
remarp validate presentation.md
```

---

## Quick Reference

### Directives
```
@type: content|compare|canvas|quiz|tabs|timeline|checklist|code
@layout: default|two-column|three-column|grid-2x2|split-left|split-right
@transition: none|fade|slide|convex|concave|zoom
@background: <css-value>
@class: <css-classes>
@timing: Xmin|Xs
@canvas-id: <identifier>
@fit: auto|shrink|off
```

### Layouts
```
::: left ... :::      Two-column left
::: right ... :::     Two-column right
::: col ... :::       Three-column
::: cell ... :::      Grid cell
```

### Animations
```
{.click}              Basic click reveal
{.click order=N}      Ordered reveal
{.click .fade-up}     Animation type
:::click ... :::      Block reveal
```

### Canvas DSL
```
box <id> "<label>" at X,Y size W,H color #HEX [step N]
circle <id> "<label>" at X,Y radius R color #HEX [step N]
icon <id> "<service>" at X,Y size S [step N]
arrow <from> -> <to> "<label>" [color #HEX] [style dashed|dotted] [step N]
group "<label>" containing id1, id2, ... [color #HEX] [step N]
```

### Notes
```
:::notes
{timing: Xmin}
{cue: demo|pause|question|transition|poll|break}
Note content here
:::
```

---

## Theme Frontmatter Schema

Extended theme configuration in global frontmatter:

```yaml
---
remarp: true
title: "My Presentation"

theme:
  source: "./company-template.pptx"  # PPTX/PDF file or pre-extracted directory
  footer: auto                        # "auto" extracts from PPTX, or string value
  pagination: true                    # Show/hide page numbers
  logo: auto                          # "auto" uses first extracted logo, or path

transition:
  default: slide
  duration: 400
---
```

### Theme Source Types

| Source Type | Example | Behavior |
|-------------|---------|----------|
| PPTX file | `./template.pptx` | Extract theme to `_theme/` directory |
| PDF file | `./template.pdf` | Extract colors and images |
| Directory | `./_theme/template/` | Use pre-extracted theme |

### Generated CSS Variables

When theme is extracted, the following CSS variables are generated in `theme-override.css`:

```css
:root {
  --pptx-accent1: #FF9900;
  --pptx-accent2: #232F3E;
  --pptx-accent3: #146EB4;
  --pptx-accent4: #4CAF50;
  --pptx-accent5: #f44336;
  --pptx-accent6: #9C27B0;
  --pptx-dk1: #000000;
  --pptx-lt1: #FFFFFF;
  --pptx-dk2: #1A1A1A;
  --pptx-lt2: #F5F5F5;
}
```

---

## Canvas DSL Preset Specification

Presets provide pre-built animated diagram patterns for common AWS scenarios.

### Preset Syntax

```
preset <type> {
  <preset-specific-configuration>
}
```

### EKS Scaling Preset

```markdown
:::canvas
preset eks-scaling {
  cluster "Production EKS" at 40,30
    node "node-1" pods=3 max=4
    node "node-2" pods=2 max=4
    node "node-3" pods=1 max=4

  step 1 scale-out node=0 "Add pod to node-1"
  step 2 scale-out node=1 "Add pod to node-2"
  step 3 add-node "Add new node"
  step 4 scale-out node=3 "Schedule to new node"
}
:::
```

### Preset Actions

| Action | Parameters | Description |
|--------|------------|-------------|
| `scale-out` | `node=N` | Add pod to specified node |
| `scale-in` | `node=N` | Remove pod from specified node |
| `add-node` | none | Add new node to cluster |
| `remove-node` | `node=N` | Remove node from cluster |
| `migrate` | `node=N to=M` | Move pod between nodes |

---

## Canvas DSL Icon Specification

Icons can be referenced by AWS service name or full path.

### Service Name Mapping

```markdown
:::canvas
icon gw "API-Gateway" at 100,150 size 48
icon fn "Lambda" at 250,150 size 48
icon db "DynamoDB" at 400,150 size 48
:::
```

### Supported Service Names

**Compute**

| Name | Icon File |
|------|-----------|
| `Lambda` | `Arch_AWS-Lambda_48.svg` |
| `EC2` | `Arch_Amazon-EC2_48.svg` |
| `ECS` | `Arch_Amazon-Elastic-Container-Service_48.svg` |
| `EKS` | `Arch_Amazon-Elastic-Kubernetes-Service_48.svg` |
| `Fargate` | `Arch_AWS-Fargate_48.svg` |
| `Lightsail` | `Arch_Amazon-Lightsail_48.svg` |
| `Batch` | `Arch_AWS-Batch_48.svg` |
| `App-Runner` | `Arch_AWS-App-Runner_48.svg` |

**Containers**

| Name | Icon File |
|------|-----------|
| `ECR` | `Arch_Amazon-Elastic-Container-Registry_48.svg` |
| `App-Mesh` | `Arch_AWS-App-Mesh_48.svg` |

**Storage**

| Name | Icon File |
|------|-----------|
| `S3` | `Arch_Amazon-Simple-Storage-Service_48.svg` |
| `EFS` | `Arch_Amazon-EFS_48.svg` |
| `EBS` | `Arch_Amazon-Elastic-Block-Store_48.svg` |
| `FSx` | `Arch_Amazon-FSx_48.svg` |

**Database**

| Name | Icon File |
|------|-----------|
| `DynamoDB` | `Arch_Amazon-DynamoDB_48.svg` |
| `RDS` | `Arch_Amazon-RDS_48.svg` |
| `Aurora` | `Arch_Amazon-Aurora_48.svg` |
| `ElastiCache` | `Arch_Amazon-ElastiCache_48.svg` |
| `Redshift` | `Arch_Amazon-Redshift_48.svg` |
| `Neptune` | `Arch_Amazon-Neptune_48.svg` |

**Networking**

| Name | Icon File |
|------|-----------|
| `VPC` | `Virtual-private-cloud-VPC_32.svg` |
| `CloudFront` | `Arch_Amazon-CloudFront_48.svg` |
| `Route53` | `Arch_Amazon-Route-53_48.svg` |
| `ALB` | `Arch_Elastic-Load-Balancing_48.svg` |
| `API-Gateway` | `Arch_Amazon-API-Gateway_48.svg` |
| `Transit-Gateway` | `Arch_AWS-Transit-Gateway_48.svg` |
| `Direct-Connect` | `Arch_AWS-Direct-Connect_48.svg` |
| `PrivateLink` | `Arch_AWS-PrivateLink_48.svg` |
| `Global-Accelerator` | `Arch_AWS-Global-Accelerator_48.svg` |

**App Integration**

| Name | Icon File |
|------|-----------|
| `SQS` | `Arch_Amazon-Simple-Queue-Service_48.svg` |
| `SNS` | `Arch_Amazon-Simple-Notification-Service_48.svg` |
| `EventBridge` | `Arch_Amazon-EventBridge_48.svg` |
| `StepFunctions` | `Arch_AWS-Step-Functions_48.svg` |
| `AppSync` | `Arch_AWS-AppSync_48.svg` |
| `MQ` | `Arch_Amazon-MQ_48.svg` |

**AI/ML**

| Name | Icon File |
|------|-----------|
| `Bedrock` | `Arch_Amazon-Bedrock_48.svg` |
| `SageMaker` | `Arch_Amazon-SageMaker_48.svg` |
| `Comprehend` | `Arch_Amazon-Comprehend_48.svg` |
| `Rekognition` | `Arch_Amazon-Rekognition_48.svg` |
| `Lex` | `Arch_Amazon-Lex_48.svg` |

**Security**

| Name | Icon File |
|------|-----------|
| `IAM` | `Arch_AWS-Identity-and-Access-Management_48.svg` |
| `KMS` | `Arch_AWS-Key-Management-Service_48.svg` |
| `Cognito` | `Arch_Amazon-Cognito_48.svg` |
| `WAF` | `Arch_AWS-WAF_48.svg` |
| `Shield` | `Arch_AWS-Shield_48.svg` |
| `Secrets-Manager` | `Arch_AWS-Secrets-Manager_48.svg` |
| `GuardDuty` | `Arch_Amazon-GuardDuty_48.svg` |
| `Inspector` | `Arch_Amazon-Inspector_48.svg` |
| `Security-Hub` | `Arch_AWS-Security-Hub_48.svg` |
| `Certificate-Manager` | `Arch_AWS-Certificate-Manager_48.svg` |

**Management & Monitoring**

| Name | Icon File |
|------|-----------|
| `CloudWatch` | `Arch_Amazon-CloudWatch_48.svg` |
| `CloudTrail` | `Arch_AWS-CloudTrail_48.svg` |
| `CloudFormation` | `Arch_AWS-CloudFormation_48.svg` |
| `Config` | `Arch_AWS-Config_48.svg` |
| `Systems-Manager` | `Arch_AWS-Systems-Manager_48.svg` |
| `X-Ray` | `Arch_AWS-X-Ray_48.svg` |
| `Organizations` | `Arch_AWS-Organizations_48.svg` |
| `Control-Tower` | `Arch_AWS-Control-Tower_48.svg` |
| `DevOps-Guru` | `Arch_Amazon-DevOps-Guru_48.svg` |

**Analytics**

| Name | Icon File |
|------|-----------|
| `Kinesis` | `Arch_Amazon-Kinesis_48.svg` |
| `Athena` | `Arch_Amazon-Athena_48.svg` |
| `OpenSearch` | `Arch_Amazon-OpenSearch-Service_48.svg` |
| `Glue` | `Arch_AWS-Glue_48.svg` |
| `QuickSight` | `Arch_Amazon-QuickSight_48.svg` |
| `EMR` | `Arch_Amazon-EMR_48.svg` |

**Developer Tools**

| Name | Icon File |
|------|-----------|
| `CodePipeline` | `Arch_AWS-CodePipeline_48.svg` |
| `CodeBuild` | `Arch_AWS-CodeBuild_48.svg` |
| `CodeDeploy` | `Arch_AWS-CodeDeploy_48.svg` |
| `CodeCommit` | `Arch_AWS-CodeCommit_48.svg` |

**Other**

| Name | Icon File |
|------|-----------|
| `Amplify` | `Arch_AWS-Amplify_48.svg` |
| `AppConfig` | `Arch_AWS-AppConfig_48.svg` |

### Full Path Reference

```markdown
:::canvas
icon custom "../common/aws-icons/services/Arch_Amazon-S3_48.svg" at 100,250 size 48
:::
```

---

## Mermaid Block Specification

Embed Mermaid diagrams in canvas blocks.

### Syntax

```markdown
:::canvas mermaid
graph LR
    A[Client] --> B[API Gateway]
    B --> C[Lambda]
    C --> D[DynamoDB]
:::
```

### Supported Diagram Types

- `graph` / `flowchart` — Flow diagrams
- `sequenceDiagram` — Sequence diagrams
- `classDiagram` — Class diagrams
- `stateDiagram` — State diagrams
- `erDiagram` — Entity-relationship diagrams
- `gantt` — Gantt charts
- `pie` — Pie charts

### Theme Integration

Mermaid uses dark theme by default to match the presentation theme:

```javascript
mermaid.initialize({ startOnLoad: true, theme: 'dark' });
```

---

## @ref Directive Specification

Add reference links to slides for presenter view.

### Syntax

```markdown
---
@type content
@ref "https://docs.aws.amazon.com/lambda/" "Lambda Documentation"
@ref "https://aws.amazon.com/blogs/compute/" "AWS Compute Blog"

## Slide Content
```

### Multiple References

```markdown
@ref "https://example.com/doc1" "Primary Reference"
@ref "https://example.com/doc2" "Secondary Reference"
@ref "https://example.com/doc3" "Additional Reading"
```

### Data Attribute

References are stored in the slide's `data-refs` attribute as JSON:

```html
<div class="slide" data-refs='[{"url":"https://...","label":"..."}]'>
```

---

## Animations Field Schema

Custom animations can be defined in frontmatter for complex scenarios.

### Syntax

```yaml
---
remarp: true
title: "Custom Animations"

animations:
  arch-flow:
    module: "./animations/arch-flow.js"
    config:
      duration: 500
      easing: "ease-out"
  data-pipeline:
    module: "./animations/data-pipeline.js"
    config:
      steps: 5
---
```

### Animation Module Interface

```javascript
// animations/arch-flow.js
export function init(canvas, config) {
  const ctx = canvas.getContext('2d');
  // Setup code
  return {
    play: () => { /* Start animation */ },
    reset: () => { /* Reset to initial state */ },
    stepForward: () => { /* Advance one step */ },
    stepBackward: () => { /* Go back one step */ }
  };
}
```

### Using Custom Animations

```markdown
---
@type canvas
@canvas-id arch-flow

## Architecture Flow

:::canvas
# Uses the arch-flow animation module defined in frontmatter
:::
```

---

## Remarp Component Examples

Self-contained, copy-paste ready component snippets using `:::html`, `:::script`, and `:::css` blocks.

### Gauge Component

An animated circular gauge that fills to a target percentage.

```markdown
---
@type: content
---
## System Health

:::html
<div class="gauge-container">
  <svg class="gauge" viewBox="0 0 100 100">
    <circle class="gauge-bg" cx="50" cy="50" r="45" fill="none" stroke="#2d3250" stroke-width="8"/>
    <circle class="gauge-fill" cx="50" cy="50" r="45" fill="none" stroke="#00d68f" stroke-width="8"
            stroke-dasharray="283" stroke-dashoffset="283" stroke-linecap="round"
            transform="rotate(-90 50 50)"/>
    <text class="gauge-value" x="50" y="55" text-anchor="middle" fill="#e8eaed" font-size="20">0%</text>
  </svg>
  <div class="gauge-label">CPU Usage</div>
</div>
:::

:::css
.gauge-container { text-align: center; }
.gauge { width: 200px; height: 200px; }
.gauge-fill { transition: stroke-dashoffset 1s ease-out; }
.gauge-label { color: #9ba1b8; margin-top: 0.5rem; }
:::

:::script
const target = 73;
const circle = document.querySelector('.gauge-fill');
const text = document.querySelector('.gauge-value');
const circumference = 2 * Math.PI * 45;
const offset = circumference - (target / 100) * circumference;
circle.style.strokeDashoffset = offset;
text.textContent = target + '%';
:::
```

### Sparkline Component

A compact inline SVG sparkline chart generated from data.

```markdown
---
@type: content
---
## Weekly Trends

:::html
<div class="sparkline-row">
  <div class="sparkline-item">
    <span class="sparkline-label">Requests</span>
    <svg class="sparkline" id="spark-requests" viewBox="0 0 100 30" preserveAspectRatio="none"></svg>
    <span class="sparkline-value" id="spark-requests-val"></span>
  </div>
  <div class="sparkline-item">
    <span class="sparkline-label">Latency</span>
    <svg class="sparkline" id="spark-latency" viewBox="0 0 100 30" preserveAspectRatio="none"></svg>
    <span class="sparkline-value" id="spark-latency-val"></span>
  </div>
</div>
:::

:::css
.sparkline-row { display: flex; gap: 2rem; justify-content: center; margin: 2rem 0; }
.sparkline-item { display: flex; align-items: center; gap: 0.5rem; }
.sparkline-label { color: #9ba1b8; min-width: 80px; }
.sparkline { width: 120px; height: 30px; }
.sparkline-value { color: #e8eaed; font-weight: bold; min-width: 60px; }
:::

:::script
function drawSparkline(id, data, color) {
  const svg = document.getElementById(id);
  const valEl = document.getElementById(id + '-val');
  const max = Math.max(...data), min = Math.min(...data);
  const range = max - min || 1;
  const points = data.map((v, i) => {
    const x = (i / (data.length - 1)) * 100;
    const y = 30 - ((v - min) / range) * 28;
    return `${x},${y}`;
  }).join(' ');
  svg.innerHTML = `<polyline points="${points}" fill="none" stroke="${color}" stroke-width="2"/>`;
  valEl.textContent = data[data.length - 1].toLocaleString();
}
drawSparkline('spark-requests', [120, 145, 132, 178, 156, 189, 210], '#6c5ce7');
drawSparkline('spark-latency', [45, 42, 48, 39, 44, 41, 38], '#00d68f');
:::
```

### Progress Ring Component

A CSS-animated progress ring with percentage display.

```markdown
---
@type: content
---
## Migration Status

:::html
<div class="progress-rings">
  <div class="ring-item">
    <div class="ring" style="--progress: 85; --color: #00d68f;">
      <span class="ring-value">85%</span>
    </div>
    <span class="ring-label">Compute</span>
  </div>
  <div class="ring-item">
    <div class="ring" style="--progress: 62; --color: #6c5ce7;">
      <span class="ring-value">62%</span>
    </div>
    <span class="ring-label">Storage</span>
  </div>
  <div class="ring-item">
    <div class="ring" style="--progress: 94; --color: #00b8d9;">
      <span class="ring-value">94%</span>
    </div>
    <span class="ring-label">Network</span>
  </div>
</div>
:::

:::css
.progress-rings { display: flex; gap: 3rem; justify-content: center; margin: 2rem 0; }
.ring-item { text-align: center; }
.ring {
  width: 120px; height: 120px; border-radius: 50%;
  background: conic-gradient(var(--color) calc(var(--progress) * 3.6deg), #2d3250 0);
  display: flex; align-items: center; justify-content: center;
  position: relative;
}
.ring::before {
  content: ''; position: absolute; width: 90px; height: 90px;
  background: #1a1a2e; border-radius: 50%;
}
.ring-value { position: relative; z-index: 1; color: #e8eaed; font-size: 1.5rem; font-weight: bold; }
.ring-label { display: block; color: #9ba1b8; margin-top: 0.5rem; }
:::
```

### Data Table Component

A styled data table using the built-in `.data-table` class.

```markdown
---
@type: content
---
## Instance Comparison

:::html
<table class="data-table">
  <thead>
    <tr>
      <th>Instance</th>
      <th>vCPU</th>
      <th>Memory</th>
      <th>Price/hr</th>
      <th>Use Case</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td><code>t3.medium</code></td>
      <td>2</td>
      <td>4 GB</td>
      <td>$0.0416</td>
      <td>Dev/Test</td>
    </tr>
    <tr>
      <td><code>m6i.large</code></td>
      <td>2</td>
      <td>8 GB</td>
      <td>$0.096</td>
      <td>General</td>
    </tr>
    <tr>
      <td><code>c6i.xlarge</code></td>
      <td>4</td>
      <td>8 GB</td>
      <td>$0.17</td>
      <td>Compute</td>
    </tr>
    <tr>
      <td><code>r6i.large</code></td>
      <td>2</td>
      <td>16 GB</td>
      <td>$0.126</td>
      <td>Memory</td>
    </tr>
  </tbody>
</table>
:::
```

The `.data-table` class is provided by the reactive-presentation theme and includes dark styling, hover effects, and responsive behavior.

### CSS-only Donut Chart

A donut chart using pure CSS conic-gradient — no JavaScript required.

```markdown
---
@type: content
---
## Cost Breakdown

:::html
<div class="donut-chart-container">
  <div class="donut-chart">
    <div class="donut-hole">
      <span class="donut-total">$4,250</span>
      <span class="donut-subtitle">Monthly</span>
    </div>
  </div>
  <div class="donut-legend">
    <div class="legend-item"><span class="legend-color" style="background: #6c5ce7;"></span>Compute (45%)</div>
    <div class="legend-item"><span class="legend-color" style="background: #00d68f;"></span>Storage (25%)</div>
    <div class="legend-item"><span class="legend-color" style="background: #00b8d9;"></span>Network (18%)</div>
    <div class="legend-item"><span class="legend-color" style="background: #ff6b6b;"></span>Other (12%)</div>
  </div>
</div>
:::

:::css
.donut-chart-container { display: flex; align-items: center; justify-content: center; gap: 3rem; margin: 2rem 0; }
.donut-chart {
  width: 200px; height: 200px; border-radius: 50%;
  background: conic-gradient(
    #6c5ce7 0deg 162deg,
    #00d68f 162deg 252deg,
    #00b8d9 252deg 316.8deg,
    #ff6b6b 316.8deg 360deg
  );
  display: flex; align-items: center; justify-content: center;
}
.donut-hole {
  width: 120px; height: 120px; border-radius: 50%;
  background: #1a1a2e; display: flex; flex-direction: column;
  align-items: center; justify-content: center;
}
.donut-total { color: #e8eaed; font-size: 1.5rem; font-weight: bold; }
.donut-subtitle { color: #9ba1b8; font-size: 0.875rem; }
.donut-legend { display: flex; flex-direction: column; gap: 0.5rem; }
.legend-item { display: flex; align-items: center; gap: 0.5rem; color: #e8eaed; }
.legend-color { width: 12px; height: 12px; border-radius: 2px; }
:::
```

---

For complex interactive patterns (simulators, dashboards, YAML builders), see [interactive-patterns-guide.md](interactive-patterns-guide.md).

## Detail Layer and Deck Navigation

Apply [Audience-aware explanations](authoring-rules.md#audience-aware-explanations)
when selecting first-use terms, chart explanations and quotation context for the
declared audience/level. The following syntax supplies the interaction; authors
and reviewers decide whether the explanations are sufficient.

Use the detail layer to keep visible slide copy compact. A short tooltip needs
only an inline attribute:

```markdown
[UDP 8472]{tip="Cilium VXLAN port"}
```

Use a slide-scoped ID when the term also needs a long explanation:

```markdown
[UDP 8472]{detail=vxlan-8472}

:::detail vxlan-8472 "Why UDP 8472 is required"
tip: Cilium VXLAN tunnel port between hybrid nodes

The port carries VXLAN traffic between nodes.

| Check | Guidance |
|---|---|
| Scope | Allow only the required node networks |
| Review | Keep firewall rules aligned with the cluster topology |
:::
```

The opening line is `:::detail ID "Title"`. IDs accept letters, numbers,
underscores and hyphens. The block must be at the top level of the same slide as
its reference. The optional first `tip:` line becomes the tooltip. If it is
missing, the title becomes the tooltip. The remaining Markdown body supports
paragraphs, lists, code and tables.

`validate` reports a CRITICAL `DETAIL_REF` finding for duplicate IDs, invalid or
nested detail declarations, and references without a matching block. Detail IDs
are slide-scoped, so the same ID may be reused on another slide.

Detail content is hidden on the slide but not private. PPTX export appends each
slide's details to its speaker notes under a `[Details]` (or `[디테일]`) heading,
one `- Title: text` line per block, so keep it fit for a distributed file.

Inside `:::html`, use the compiled term form directly and keep the detail block
outside the HTML block:

```markdown
:::html
<div class="metric-card">
  <span class="rp-detail" data-tip="Cilium VXLAN port" data-detail="vxlan-8472">UDP 8472</span>
</div>
:::

:::detail vxlan-8472 "Why UDP 8472 is required"
The port carries VXLAN traffic between nodes.
:::
```

### First-use term (L100/L200)

A brief definition can use only a tip:

```markdown
Submit the order through an [API]{tip="Application programming interface: the defined way our checkout sends an order to another program."}.
```

For a fuller explanation, retain the claim on the slide and add a short summary
with a richer detail body. Place each block at the top level of that same slide:

```markdown
Our reliability target ([SLO]{detail=checkout-slo}) is 99.9% successful checkout requests per month.

:::detail checkout-slo "Checkout reliability target"
tip: Service level objective: the reliability target for checkout requests

A service level objective (SLO) states how reliable a service should be over a
defined period. It helps the team compare actual reliability with an agreed target.

For an illustrative month with 10,000 checkout requests, a 99.9% success target
means at least 9,990 requests succeed.
:::
```

### Chart caption

Keep axes, units, scope and the takeaway visible. Put the text trigger in the
caption **outside** the graphic's `role="img"` element so assistive technology can
reach it. This self-contained chart uses synthetic data:

```markdown
:::html
<figure>
  <svg viewBox="0 0 480 200" role="img" fill="currentColor" aria-label="Illustrative checkout median response time: Week 1, 240 ms; Week 2, 200 ms; Week 3, 160 ms.">
    <text x="12" y="16">Median response time (ms)</text>
    <path d="M70 30V150H410" fill="none" stroke="currentColor" />
    <text x="20" y="35">240</text><text x="20" y="95">120</text><text x="40" y="155">0</text>
    <polyline points="70,30 240,50 410,70" fill="none" stroke="currentColor" stroke-width="3" />
    <text x="50" y="180">Week 1</text><text x="220" y="180">Week 2</text><text x="390" y="180">Week 3</text>
  </svg>
  <figcaption>
    Illustrative checkout data: 1,000 requests per week. Median response time fell from 240 ms in Week 1 to 160 ms in Week 3.
    <button type="button" class="rp-detail" data-detail="checkout-latency" data-tip="The middle response time fell by 80 ms compared with Week 1.">Read this chart</button>
  </figcaption>
</figure>
:::

:::detail checkout-latency "Reading checkout response time"
tip: The middle response time fell by 80 ms compared with Week 1.

The horizontal axis shows Weeks 1 through 3. The vertical axis is median response
time in milliseconds: half the requests finish at or below that time.

Each week contains 1,000 checkout requests. Week 1 (240 ms) is the comparison
baseline; Week 3 (160 ms) is 80 ms lower.

Source: synthetic teaching data, not production measurements. The median hides
the slowest requests, and this trend alone cannot show what caused the improvement.
:::
```

### Quotation context

Keep attribution and any illustrative/unverified label visible. Use detail for
interpretation without turning a quotation into unsupported evidence:

```markdown
> "We cannot tell whether a retry created a second order."

Illustrative quote: fictional checkout support team, retry-handling exercise.
[Interpret this quote]{detail=retry-quote}

:::detail retry-quote "What the support question means"
tip: The team needs a way to check whether repeated requests created one order or two.

In this fictional exercise, a retry sends the same order request again after an
uncertain response. The quote raises a question about duplicate orders; it does
not establish that duplicates occurred or measure their frequency.
:::
```

### Deck navigation

The built deck provides two navigation layers:

- Hover the top-right corner to open the agenda of blocks and slide titles.
- Press Cmd+K, Ctrl+K or `/` to search titles, visible slide text and detail text.
- Search excludes speaker notes and presentation clones.
- Agenda and search jumps use the framework's zero-based `goTo(index)` method.
- Overlay UI is hidden in overview, presenter previews, measurements and exports.
