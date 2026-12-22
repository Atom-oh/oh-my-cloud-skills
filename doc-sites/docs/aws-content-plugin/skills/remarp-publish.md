---
sidebar_position: 11
title: "Remarp publish skill"
---

# Remarp publish skill

Change a deck that is already published on the Remarp platform (`presentation.atomai.click`) and publish it again as its next version. The skill wraps the `remarp` command-line client: it pulls the deck into a new folder, makes the requested edit, previews it, shows a pre-publish summary and publishes only after you confirm.

To publish from the Mac app instead, see the [Remarp for Mac user guide](../../remarp-guide/mac-app.md#publish).

Ask in plain words, for example "fix the date on slide 3 of the EKS deck and publish it" or "이 Remarp 덱 고쳐서 게시해".

## Install the CLI {#install-the-cli}

The skill looks for `remarp` on `PATH`, in `~/.local/bin/` and in its own managed copy. When none is found it asks before installing a sparse copy of the public client in `~/.local/share/remarp-cli/` and linking `~/.local/bin/remarp`. A later update fetches the latest version into that copy and checks it out, refusing if the copy was edited; the skill reports when one is available. It needs `git` 2.35 or later and Python 3.9 or later.

## Sign in {#sign-in}

The skill never asks for your password. When you are not signed in it shows the command to run in your own terminal window:

```bash
~/.local/bin/remarp login
```

Accounts are created by an administrator; there is no self sign-up. The first sign-in of a new account asks you to choose a new password there. The session lasts up to 30 days.

## What happens {#what-happens}

1. Finds the deck by slug, title or URL, and lists your editable decks when the request is ambiguous.
2. Pulls it into `~/remarp-work/<slug>-<time>/deck/`, with an untouched `baseline/` copy and a `review/` folder for screenshots.
3. Edits only what you asked for and keeps the original layout, styles, scripts and slide order. For a text change in a Remarp source deck it edits the Markdown and the same text in the built pages, without rebuilding; a rebuild happens only for structural changes you approve, because it upgrades the deck's framework. HTML decks are edited in place.
4. Serves the deck locally, captures the changed slides and compares them with the baseline.
5. Lists the files that changed and runs the Remarp Mac app's pre-publish score when the app provides it. Otherwise the summary says the score was skipped.
6. Shows the deck, the changes and the check results, and asks you to confirm.
7. Publishes and reports the new version and its URL.

## Safety {#safety}

A customer deck keeps its customer. The skill does not create customers, change editors or handle customer passwords. It does not add `--overwrite`, `--allow-common-changes` or `--refresh-viewer` without asking you first. If someone published the deck after your pull, or the shared `common/` files would change, nothing is published and the skill asks how to continue. Every publish needs a content-review PASS for the whole deck first, even for a typo, because the platform keeps no earlier review of the slides you did not change. After fixes, only the parts that failed are reviewed again.

Before publishing, the skill asks whether the deck is maintained in the Remarp Mac app. A Mac-managed deck should normally get its next change from its Mac project. The Mac app, including 0.3.19, does not reject a newer version that another client published before its publish window was opened: publishing again from the Mac project publishes its local files over your change. Tell the person who maintains it to [get the new version first](../../remarp-guide/mac-app.md#publish-again).

[Skill, helper and safety rules](https://github.com/Atom-oh/oh-my-cloud-skills/blob/main/plugins/aws-content-plugin/skills/remarp-publish/SKILL.md)
