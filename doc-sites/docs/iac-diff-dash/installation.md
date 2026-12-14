---
title: "Install iac-diff-dash"
---

# Install iac-diff-dash

To see a real result, have a saved Terraform plan (`terraform plan -out=tfplan`) or a
change set saved as JSON (`aws cloudformation describe-change-set … --output json > changeset.json`).
For a Terraform plan, the directory it was made in needs its `.terraform` folder,
because `terraform show` reads the provider schemas from there.

## Claude Code {#claude-code}

Run these commands inside Claude Code and start a new session.

```text
/plugin marketplace add Atom-oh/oh-my-cloud-skills
/plugin install iac-diff-dash@oh-my-cloud-skills
```

Start the session in the directory the plan was made in and run `/iac-diff tfplan`.
Check that the pane shows the file name and load time you expect. Press `r` to reload.

## Codex {#codex}

Add the marketplace from the terminal.

```bash
codex plugin marketplace add Atom-oh/oh-my-cloud-skills
```

Open `/plugins` in Codex, install `iac-diff-dash` and start a new thread. Select
`iac-diff-dash:iac-diff-status` in the skill picker and name the plan or change-set
file.

## Check the first result {#first-result}

If the load fails with "Failed to load plugin schemas", run the command from the
directory that holds `.terraform`, or pass a relative path below it. A change set
that is not ready shows its status instead of an empty plan; wait until it reaches
`CREATE_COMPLETE` and save it again. [Read the change report](/docs/iac-diff-dash/skills/iac-diff-status)
