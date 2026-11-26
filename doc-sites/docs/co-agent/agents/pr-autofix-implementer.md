---
title: "Inspect PR autofix edits"
---

# Inspect PR autofix edits

The `pr-autofix-implementer` applies approved plan items in the worktree supplied by the host. The plan and worktree path identify exactly which changes to expect.

## Compare the edit with the plan {#inspect}

Match each reported edit to a file and verification step in the [planner’s output](/docs/co-agent/agents/pr-autofix-planner). Check entries marked blocked separately. For example, an item that needs a shell command cannot be completed by this edit-only worker.

## Verify on the host {#verify}

Use the host’s captured diff and actual test results to judge the fix. The host owns shell commands, integration and Git operations. A worker’s report that a file was edited is only the starting point for verification. [PR autofix workflow](/docs/co-agent/skills/pr-autofix)
