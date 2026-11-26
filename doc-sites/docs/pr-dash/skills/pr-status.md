---
title: "PR status in the conversation"
---

# PR status in the conversation

Use the read-only `pr-status` skill when you want a snapshot of one pull request. Have the PR number ready, or open the repository on a branch that already has a PR.

## Read one snapshot {#read}

1. Check that `gh auth status` succeeds for the host that owns the PR.
2. Select `pr-dash:pr-status` and ask for the checks, latest AI review and reviewed commit for your PR.
3. Open the PR link from the report. Compare the head commit with the commit in the linked review comment.

## Interpret the review {#interpret}

A passing build and a review on an older commit can appear together. The report marks the review as stale when the commits differ. Only a marked review comment from the trusted GitHub Actions bot qualifies. If none exists, the report says so. Pending and skipped checks have their own states.

## When the lookup fails {#lookup}

If the current branch has no PR, provide its number from the repository’s pull request list. For an authentication failure, fix the GitHub CLI login and repeat the request. To watch changes in the Claude Code pane, follow the [dashboard guide](/docs/pr-dash/overview#how-it-runs).
