---
sidebar_position: 0
title: "iac-diff-dash overview"
---
# iac-diff-dash

See what a Terraform plan or a CloudFormation/CDK change set would change, ranked by
destroy risk, without asking Claude. In Claude Code, `iac-diff-dash` is a mod: a
pane, a status line under the prompt, and a toast. In Codex and other places that
cannot draw, its `iac-diff-status` skill reports the same facts as text.

## What it shows {#what-it-shows}

The pane shows a summary of the changes, the loaded file name with its load time and
plan kind, any warnings, then the high- and medium-risk changes. High risk is a
delete or replace of a stateful resource type, an IAM delete, or a CloudFormation
replacement. A change to a nested stack other than a create is at least medium,
because its own changes are in a separate change set. When a later load fails, the
previous plan stays on screen with a red `previous plan kept` line.

## How it runs {#how-it-runs}

Run `/iac-diff <file>` to load a saved plan or change set, bare `/iac-diff` to reload
the last file, or `/iac-diff stop` to clear the pane and the status line. After a
successful Bash call that ran `terraform plan -out=<file>` or saved
`aws cloudformation describe-change-set` output to a file, the mod loads that file by
itself. The observer reads only the command text and skips commands it cannot read
safely; run `/iac-diff <file>` for those.

A Terraform plan file is binary, so the mod runs `terraform show -json <file>` to
read it. JSON files are read directly. Press `r` to reload the file. When the plan has
high-risk changes, `v` asks Claude to review them and say whether they are safe to
apply. Esc closes the pane.

## Limits {#limits}

iac-diff-dash is read-only. The only process it runs is `terraform show -json`, and
only for a file that is not already JSON. It never runs `plan`, `apply` or a deploy,
calls no AWS API, and approves or denies no tool call. The review button hands Claude
a prompt that carries counts and the file location, never plan text or values.
Applying a plan stays a human or CI decision.

`terraform show` runs the provider plugins under `.terraform` in its working
directory, so use it only on plans from directories you trust. Before and after
values are never kept. The pane draws in the Claude Code terminal and the Desktop
app; elsewhere `/iac-diff` returns a one-line summary. A mod is code that runs inside
Claude Code with your permissions; `claude plugin validate` lists what it does, and
`--safe-mode` turns it off.

## Get started {#get-started}

[Install iac-diff-dash for your host and check the first result](/docs/iac-diff-dash/installation).

[Read the change report](/docs/iac-diff-dash/skills/iac-diff-status)
