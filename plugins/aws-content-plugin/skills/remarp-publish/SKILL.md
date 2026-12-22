---
name: remarp-publish
description: "Use when the user wants an existing deck on the Remarp platform (presentation.atomai.click) changed and published again through the remarp CLI: pull, edit (Remarp decks and plain HTML), preview, pre-publish check, confirm, publish. Triggers: 덱 고쳐서 게시, 발표자료 수정해서 올려, 게시된 발표자료 수정, remarp 게시, remarp 덱 수정, presentation.atomai.click 덱, fix and publish this Remarp deck, edit and republish the deck, remarp pull, remarp publish. Not for authoring a new deck from scratch (reactive-presentation) or for GitHub Pages deploys."
---

# Remarp Publish Skill

Edits a deck that already lives on the Remarp platform and publishes it as the next
version with the `remarp` CLI (Atom-oh/reactive_presentation `platform/cli`). The helper
`scripts/remarp_publish.py` finds or installs the CLI, lists decks with titles, prepares a
session folder, reports what a publish would change and runs the optional quality score.

```bash
H="${CLAUDE_PLUGIN_ROOT}/skills/remarp-publish/scripts/remarp_publish.py"
RP="${CLAUDE_PLUGIN_ROOT}/skills/reactive-presentation/scripts"
```

Shell variables do not persist between Bash calls: repeat these definitions or write the
expanded absolute paths. Never pass a password, token or customer password through any tool.

## Safety rules

| Rule | Why |
|------|-----|
| Never run `remarp login`, never ask for or accept the user's password | `login` reads it from a terminal; the user signs in in their own terminal |
| Publish only after the user confirms the summary in Step 6 | A publish creates a new public (or customer) version immediately |
| Never add `--overwrite`, `--allow-common-changes` or `--refresh-viewer` on your own | Each replaces or republishes what someone else may rely on; ask, explain, then add only the one approved |
| An existing deck keeps its customer: no `--customer` and no `--slug` for a pulled folder | The pulled `.remarp-manifest.json` carries slug and rev; a different customer is refused |
| Never run `remarp customer set/remove` or `remarp editors` for this workflow | Customer creation and sharing are admin decisions outside an edit |
| Keep screenshots, reports and copies outside `deck/` | `publish` uploads every file in the folder byte for byte |
| Exit 3 or 4 from publish means stop and ask; never retry with a flag | They protect hand fixes in `common/` and newer versions on the platform |

## Workflow

### Step 1 — CLI and sign-in

```bash
python3 "$H" doctor --fetch
```

- `cli: NOT FOUND` → ask the user before installing, then `python3 "$H" install`. It makes a
  sparse clone of the public CLI in `~/.local/share/remarp-cli/` and links `~/.local/bin/remarp`;
  it never overwrites an existing `remarp` there. `update available: yes` → offer
  `python3 "$H" install --update`: it fetches the latest `main` into the same clone and checks it
  out (detached at `FETCH_HEAD`), refusing if someone edited the clone.
- `signed in ...: no` → tell the user to run `<cli path from doctor> login` in their own
  Terminal window (a first sign-in asks them for a new password there), then rerun `doctor`.
  Do not continue until it says `yes`. If `whoami said:` names a network or HTTP error rather
  than `not signed in` / `has ended`, report it instead of asking for a new sign-in.
- Run CLI commands through `python3 "$H" cli -- <args>`; it resolves the CLI without PATH.

### Step 2 — Find the deck

The user gives a slug, a title, a URL (`https://presentation.atomai.click/[<customer>/]<slug>/`)
or nothing.

```bash
python3 "$H" decks --match "<slug or title words>"    # omit --match to list everything editable
```

Take the slug from a URL's last path segment (and check that a `/<customer>/` prefix matches the
deck's customer). Use a deck only on `EXACT MATCH`: the slug exactly, or the full title. On
`NO EXACT MATCH` show the listed candidates with slug, title, customer and rev and let the user
choose, even when only one is listed — a URL for `sales` must not become `sales-archive`. On
`NO MATCH` list all decks and ask. Several exact matches → ask. `[read-only]` → the user is not
an editor; stop.
A customer deck is served at `/<customer>/<slug>/` behind the customer password; that does
not change the workflow.

### Step 3 — Pull into a new session folder

```bash
python3 "$H" prepare <slug>                 # optional: --workdir DIR, --rev N
```

It creates `~/remarp-work/<slug>-<stamp>/` with `deck/` (edit and publish this), `baseline/`
(untouched copy for comparison) and `review/` (screenshots and reports), and prints the deck
kind. Never edit `baseline/`. Never pull into an existing non-empty folder.

### Step 4 — Edit as requested, keeping the original design

| Kind | Edit | Then |
|------|------|------|
| `remarp-source` (`.md` with `remarp: true` / `_presentation.md`) | Text-level change: the `.md` source **and** the same text in every built HTML copy (`index.html`, `NN-block.html`), no rebuild. Structural change: see "Rebuilding" below | `grep` that the old text is gone and the new text is in the `.md` and each HTML copy; `check_deck.py deck/index.html` |
| `html-v1` (`data-rp-format="1"`) | `index.html` in place; keep every `data-rp-id`; do not touch `_fw/` | `python3 "$RP/remarp_deck.py" ids deck/ --check` |
| `remarp-built-html` (no sources) | The slide in place, in every copy (`index.html` and its `NN-block.html`) | `python3 "$RP/check_deck.py" deck/` |
| `plain-html` | Minimal in-place edit of the text or element asked for | Preview only |

Design preservation: change only what was asked. Keep layout, classes, colors, fonts, images,
scripts, animations and slide order; add no new styling, framework or dependency; do not
reformat a file. When the request needs a new slide, copy the structure of the nearest
existing slide. If the request is ambiguous, ask before editing.

Rebuilding a `remarp-source` deck: only when the change is structural (new or reordered
slides, layouts, Canvas, quizzes) and the user agrees. The plugin's current compiler, not the
one that built the deck, regenerates every block, rewrites `common/` with the current framework
and links modules the old `common/` does not have, so copying `common/` back from `baseline/`
breaks the deck. Before rebuilding, tell the user it upgrades the deck's framework and needs
`--allow-common-changes` at publish. Then `python3 "$RP/remarp_to_slides.py" validate deck/`;
a deck authored under older rules can fail with CRITICALs the edit did not cause (compare with
`validate baseline/`). Fixing those restructures slides: ask, and treat it as a substantive
revision. After `sync deck/`, preview every slide, not only the edited one.

### Step 5 — Preview and verify

```bash
# Run in the background and stop it afterwards. A pulled html-v1 deck carries its runtime in
# _fw/: serve that copy (--fw-root deck/_fw), not the plugin's newer one.
python3 "$RP/remarp_deck.py" serve deck/ --port 8765 [--fw-root deck/_fw]
python3 "$RP/remarp_deck.py" serve baseline/ --port 8766 [--fw-root baseline/_fw]
```

Open `http://127.0.0.1:8765/` with Playwright MCP at 1920×1080, go to each changed slide
(arrow keys), take screenshots into `review/` and compare them with the same slides on
port 8766. Check the edit landed, nothing else moved,
no overflow and no console errors. Remarp decks also run `check_deck.py` (no FAIL). If no
browser is available, say that the visual check was skipped.

Quality gate (required for every publish, no exemption): run content-review-agent on the whole
deck — `review content at <session>/deck`, report saved in `review/`, never in `deck/` — and
publish only on PASS (Critical 0, Warning ≤3,
score ≥85; ≥77/90 when Visual Testing is unavailable). The plugin's rule lets a minor touch-up
skip *re-review* only when a valid PASS for the deliverable already exists; it requires that PASS
whenever deployment is declared, and publishing is deployment. The platform keeps no review
record for a deck, so no PASS covers its unchanged slides; a review of only the changed slides
cannot make the deck PASS. The first review in this session is therefore always the full deck.
Narrower re-reviews are allowed only inside the review loop, as content-review-agent's batch
rule allows: after fixes, re-review just the block files (`NN-block.html`) that were REVIEW/FAIL
plus any merged page (`index.html`) that changed with them, provided nothing else changed since
its PASS; a single-file deck is re-reviewed whole.
REVIEW/FAIL → fix and re-review, at most 3 times. A finding the requested edit did not cause
(it is in `baseline/` too) widens the change beyond the request: ask before fixing it. Without
a PASS, do not publish; report the findings and let the user decide how to fix them.

### Step 6 — Pre-publish summary and confirmation

```bash
python3 "$H" changes <session>/deck
python3 "$H" check <session>/deck
```

`changes` lists modified/added/removed files, `COMMON CHANGED`, `FRAMEWORK CHANGED` and
`STRAY FILES`; move stray files out of `deck/` before publishing. `NO CHANGES` → nothing to
publish; stop. `check` runs the Remarp Mac app's `publish_check.py` when installed
(`~/Applications/remarp.app/.../publish_check.py` or `REMARP_PUBLISH_CHECK`). Show its score,
grade and the critical/warning findings. Run outside the app it has no browser render
measurement, so it stays below 85 for that reason alone; say so rather than calling it a
deck defect. `SKIPPED` → tell the user the score was skipped and why. It is advisory and is
not the content-review gate.

Then show one summary and wait for an explicit yes:

```
Deck: <title> (<slug>), customer: <name or public>, based on rev <n>
Changes: <files and a one-line description of each edit>
Checks: preview <ok/skipped>, check_deck <result>, publish_check <score/grade or skipped>,
        content-review <PASS, score/scale, scope of each review run>
Will run: remarp publish <session>/deck   [+ only the flags the user approved]
Publish now?
```

Ask in the same message whether the deck is also maintained in the Remarp Mac app. If it is,
say before publishing that the platform guidance is to publish a Mac-managed deck's next change
from its owning Mac project. Also say that the Mac app, including 0.3.19, does not reject a newer version
published before its publish window opened: publishing again from that project puts its local
files over this change unless the newer version is fetched there first. Publish from here only
if the user still wants to.

### Step 7 — Publish and report

```bash
python3 "$H" cli -- publish <session>/deck
```

Report the CLI's `Published <slug> rev <n>` and `URL:` lines as they are. On a refusal:

| Exit / message | Meaning | Do |
|----------------|---------|----|
| 3, `common/ files differ` | Framework files differ from the head | Explain (a rebuild upgraded the framework, or a stray edit); add `--allow-common-changes` only on approval, else revert the edit |
| 4, `head is rev N` / `not pulled from it` | Someone published since the pull, or the folder was not pulled | Re-run Steps 3–4 on the new head; `--overwrite` only if the user wants to replace the head knowingly |
| `not signed in` / `session ... has ended` | Sign-in expired (30 days) | Step 1 sign-in, then publish the same folder |
| `belongs to customer` | Customer mismatch | Do not change customers; ask |
| `no changes (rev n)` | Identical to the head | Nothing was published |

Leave the session folder in place; tell the user its path.

## New deck (not pulled)

Only on explicit request. Ask for the slug; ask whether it is a customer deck and use
`--customer <existing name>` only then (an admin creates customers). Run Step 5–6 on the
folder, then `publish <folder> --slug <slug>`. If the platform says the slug already has
versions, stop: that is an existing deck — use Steps 2–7.

## Output

Final report: deck and slug, base and new rev, the published URL, what changed, which
checks ran (and which were skipped, with why), and the session folder path.
