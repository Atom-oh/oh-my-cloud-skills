# Named themes

A named theme is a folder kept outside the deck and outside this repository, so
that brand material which must not be published can still be applied by name.

```yaml
theme:
  name: my-brand
```

## Where themes are found

The first folder `<root>/<name>/` that contains `theme-override.css` wins:

1. each directory in `REMARP_THEME_PATH` (separated like `PATH`), in order
2. `~/remarp-themes`

The name is lowercase letters, digits and hyphens, starting with a letter. Paths
are rejected; use `theme.source` for a folder next to the deck. `theme.name` and
`theme.source` cannot be combined. A name that is not found stops the build and
lists the paths that were searched.

## Theme folder

| Entry | Role |
|---|---|
| `theme-override.css` | Required. Loaded after the framework CSS |
| `images/`, `fonts/` | Referenced from the CSS with relative URLs |
| `theme-manifest.json` | Optional settings, below |

Only these four entries are copied to `common/pptx-theme/` in the output; notes
and source templates in the folder stay behind. The library folder is never
written. The theme folder may be a symbolic link, but nothing inside it may be.
Image names in the manifest use letters, digits, `.`, `_` and `-`. The output does contain the theme's images and fonts, so check that you
may share them before publishing or committing a built deck.

Manifest keys, all optional. The deck's frontmatter wins over `deck_defaults`.

| Key | Effect |
|---|---|
| `deck_defaults` | `size`, `ratio`, `fit` for a theme drawn for a fixed canvas |
| `cover_background` | File in `images/` used by a cover slide with no `@background` |
| `logos[0].filename`, `logo_dark` | Footer logo, and its variant for dark slides |
| `footer_text`, `colors` | Footer text; brand colours as `--pptx-*` variables |

## Writing slides for a canvas theme

A theme may define its own layout classes. Keep colours and sizes in the theme
and write only classes in the slides. The classes exist only if the selected
theme defines them; the `aws-2026` family uses this vocabulary on a 1920x1080
canvas with `fit: off`:

| Write | For |
|---|---|
| `###`, `##`, `>` | Small label above the title, title, source line |
| `.g3` `.g4` `.g5` | Card grid with that many columns |
| `.cd` | A card; `.cd.tgd` with a `.tg` child adds a numbered tag |
| `.ic`, `.num` | Card icon, large figure |
| `.h-s` `.h-m` `.h-l` | Card height, set on the grid |
| `.bleed` | Title on the left, two tall cards running to the bottom |
| `.side` | Cards beside a fenced code block |
| `.arch` | An inline SVG architecture diagram |
| `.seg`, `.bars` | Segmented picture, bar comparison |
| `.quote` | Large message, on a slide with `@theme: dark` |
| `.toc`, `.sr` | Contents list, source list |

Bar length is a value on the bar; `hl` marks the one to emphasise:

```html
<div class="bars">
  <div class="bar"><span>Before</span><span><i style="--w:1000px"></i>100</span></div>
  <div class="bar"><span>After</span><span><i class="hl" style="--w:220px"></i>22</span></div>
</div>
```

Cover and ending slides carry `.cover-title`, `.cover-subtitle`,
`.cover-speaker`, `.ending-title`, `.ending-message` and `.ending-actions`, so a
theme can style them without `!important`.
