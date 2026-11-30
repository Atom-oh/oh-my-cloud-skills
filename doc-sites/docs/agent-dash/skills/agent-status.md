---
title: "Read an agent team roster"
---

# Read an agent team roster

Use `agent-status` from a host that can read the local Claude Code team files. It can answer who belongs to a team, who owns a task and which task IDs block it.

## Ask for a roster {#read}

Select `agent-dash:agent-status` and ask for the team name, member names and types, followed by each task’s status, owner and blockers. With several teams present, the skill selects the most recently updated team configuration and names the others.

## Verify a reported dependency {#verify}

Compare one member with the corresponding entry in `~/.claude/teams/` and one task with its record under `~/.claude/tasks/`. A missing owner field means the file supplies no owner. A dependency in the task file identifies a blocking task. Live wait estimates come from events in the [Claude Code pane](/docs/agent-dash/overview#what-it-shows).

## When the roster is empty {#empty}

Without an active team directory the report ends with a no-team message. Task files can outlive the session. Treat such records as historical and check the running Claude Code session before assigning follow-up work.
