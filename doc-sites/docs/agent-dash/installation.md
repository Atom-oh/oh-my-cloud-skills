---
title: "Install agent-dash"
---

# Install agent-dash

The Claude Code pane observes agents in the current session. The Codex text procedure reads Claude Code team and task files that are accessible to the current user. Choose the host where you want to inspect the work.

## Claude Code {#claude-code}

Use Claude Code 2.1.300 or later for the mod. Run these commands inside Claude Code and start a new session.

```text
/plugin marketplace add Atom-oh/oh-my-cloud-skills
/plugin install agent-dash@oh-my-cloud-skills
```

Open `/agent-dash` in the terminal or Desktop app. When an agent is working, its card appears on the map. Press `m` for the list, which also includes idle and finished agents.

## Codex {#codex}

Add the marketplace from the terminal.

```bash
codex plugin marketplace add Atom-oh/oh-my-cloud-skills
```

Open `/plugins` in Codex, install `agent-dash` and start a new thread. Select `agent-dash:agent-status` in the skill picker and request a text report.

## Check the first result {#first-result}

An empty map is expected when no agents are working. In Codex a no-team message means there is no active Claude Code team roster to read. You can verify installation from the skill picker even with no team running. [Read the roster](/docs/agent-dash/skills/agent-status)
