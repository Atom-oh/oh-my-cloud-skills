---
title: "Install pr-dash"
---

# Install pr-dash

To see a real result, open a GitHub repository that has a pull request. Both the pane and the text report use the GitHub CLI. Run `gh auth status` to check the login for that repository’s host.

## Claude Code {#claude-code}

Use Claude Code 2.1.287 or later for the mod. Run these commands inside Claude Code and start a new session.

```text
/plugin marketplace add Atom-oh/oh-my-cloud-skills
/plugin install pr-dash@oh-my-cloud-skills
```

Open `/pr-dash` on the PR branch, or supply the PR number. Check that the displayed branch and head commit match the pull request. Press `r` for a fresh snapshot.

## Codex {#codex}

Add the marketplace from the terminal.

```bash
codex plugin marketplace add Atom-oh/oh-my-cloud-skills
```

Open `/plugins` in Codex, install `pr-dash` and start a new thread. Select `pr-dash:pr-status` in the skill picker and request a text report.

## Check the first result {#first-result}

If no status appears, run `gh pr view` in the same directory. It reports whether the branch has an associated PR. Open a branch with a PR or provide an explicit number, then repeat the lookup. [Read the status report](/docs/pr-dash/skills/pr-status)
