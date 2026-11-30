---
name: iac-diff-status
description: Report Terraform plan and CloudFormation/CDK change-set changes as text, ranked by destroy risk — "iac diff", "terraform plan changes", "change set changes", "CDK diff", "terraform plan 변경", "change set 변경". Read-only; use when the iac-diff-dash pane is unavailable (Codex, VS Code chat panel, claude -p) or the user wants the result in the conversation.
---

# IaC diff status

Report what a saved Terraform plan or CloudFormation/CDK change set would change,
without changing anything. This is the text form of the iac-diff-dash pane: Codex,
the VS Code chat panel and `claude -p` cannot draw a mod's pane, so this procedure
gives the same facts in the conversation.

## Workflow

Pick the file → read it as JSON → classify each change → report. Use the same rules
as the pane; the formats, action mapping and risk table are in
[references/plan-formats.md](references/plan-formats.md).

### Step 1: Pick the file

Use the path the user named. Otherwise ask for it; do not guess and do not create a
plan or change set yourself. A Terraform plan is a binary file written by
`terraform plan -out=<file>`; a change set is JSON saved from
`aws cloudformation describe-change-set … > <file>`.

### Step 2: Read it as JSON

- Terraform plan: run `terraform show -json <planfile>` from the directory it was
  planned in. Never run `terraform plan` or `terraform apply`. Refuse a file name
  that starts with `-`.
- CloudFormation or CDK change set: read the saved JSON file directly. Do not call
  AWS to create, describe or execute a change set.
- A file that is already Terraform plan JSON (`resource_changes`) can be read directly.

If the command fails or the JSON has neither `resource_changes` nor `Changes`, say
so and stop.

### Step 3: Classify

Apply the action mapping and risk table in the reference to each change. Skip the
entries it skips.

## Output format

Report in the pane's order: a summary line, then high-risk changes, then medium,
then the count of low-risk changes. Show only the action, type, address and reasons.
Never print before/after values, `BeforeContext`/`AfterContext` or any attribute
value; they may hold secrets.

```text
iac: 1 replace, 1 delete, 3 update, 2 create
HIGH   replace aws_db_instance.main — stateful resource aws_db_instance is replaced
MEDIUM delete aws_sqs_queue.old — aws_sqs_queue is deleted
Low risk: 5 (create, update)
```

Say "no changes" when nothing was classified. State that the report is
informational and that applying stays a human or CI decision.

## Boundaries

- Read-only. The only command is `terraform show -json`; do not run plan, apply,
  deploy, or any AWS call.
- Do not apply, approve or merge. When the user wants a high-risk change reviewed,
  explain each against the stated intent and leave the decision to them.
