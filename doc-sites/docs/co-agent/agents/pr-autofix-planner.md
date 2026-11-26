---
title: "Read a PR autofix plan"
---

# Read a PR autofix plan

Start from the [PR autofix workflow](/docs/co-agent/skills/pr-autofix). Its `pr-autofix-planner` receives the review findings, relevant diff and scope constraints and prepares a read-only plan.

## Inspect one proposed edit {#plan}

For each finding, match the cited file and line to the PR diff. Read the root cause, exact edit and verification step together. Two findings on the same line can require different fixes. The plan also records whether the action needs approval and whether it is actionable or for reporting only.

## Check the handoff {#handoff}

The host passes eligible, approved edits to the [implementer](/docs/co-agent/agents/pr-autofix-implementer). The planner blocks when called without the workflow’s prepared review inputs. If that happens, return to the PR autofix entry with the PR and review context.
