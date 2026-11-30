# iac-diff-dash

Shows what a Terraform plan or CloudFormation/CDK change set would change, ranked by
destroy risk, without asking Claude. In Claude Code it is a mod: a pane, a status
line under the prompt and a toast. In Codex, the VS Code chat panel and `claude -p`,
the `iac-diff-status` skill reports the same facts as text.

## Use

Install `iac-diff-dash@oh-my-cloud-skills`
(`/plugin install iac-diff-dash@oh-my-cloud-skills`) and start a new session.

- `/iac-diff <file>` loads a saved plan and opens the pane. `/iac-diff stop` clears
  it and the status line. Bare `/iac-diff` reloads the last file.
- After Claude runs `terraform plan -out=X` (also `-out X` and
  `terraform -chdir=D plan`) or `aws cloudformation describe-change-set … > X`
  successfully, the mod loads `X` by itself.
- A Terraform plan file is not JSON, so the mod runs `terraform show -json <file>`.
  A file that is already JSON (Terraform `show -json` output or a change set) is
  read directly.
- Pane keys: `r` (Refresh) reloads the file. `v` (Review high-risk changes) is shown
  only when the plan has high-risk changes; it asks Claude to review them and tell
  you whether they are safe to apply. Esc closes the pane.
- `/iac-diff-dash:iac-diff-status` (Claude Code) or `iac-diff-dash:iac-diff-status`
  (Codex) prints the report as text; the formats and risk table it uses are in
  [plan-formats.md](skills/iac-diff-status/references/plan-formats.md).

The pane draws in the terminal and the Desktop app. Elsewhere `/iac-diff` returns a
one-line summary. High risk is a delete or replace of a stateful resource type, an
IAM delete, or a CloudFormation replacement; the full table is in the reference.

## What the review button sends

The prompt carries only the number of high-risk changes, the plan kind, the summary
counts and where the plan file is. It never carries plan text, addresses, types or
reasons; Claude opens the plan itself. The path is named only when it is made of
letters, digits and `. _ / @ + -`; otherwise the prompt is generic.

## Boundaries

- Read-only. The only process the mod runs is `terraform show -json <file>`, and
  only for a file that is not already JSON. It never runs `plan`, `apply` or a
  deploy, calls no AWS API, and denies or approves no tool call. The review button
  hands a prompt to Claude; Claude's turn and permission prompts still decide.
- Before/after values are never kept; only address, type, action and reasons are.
- A mod is code that runs inside Claude Code with your permissions, unsandboxed.
  `claude plugin validate plugins/iac-diff-dash` lists every event it handles and
  every call it makes. `--safe-mode` or `disableAllHooks` turns it off.
- The report is informational; applying a plan stays a human or CI decision.

## Known limitations

- `terraform plan -detailed-exitcode` exits 2 when changes are present. The Bash
  observer loads a plan only after a call that did not error, so that command may not
  auto-load; run `/iac-diff <planfile>` instead.
- The mod reads at most 4 MiB of a file as text. A Terraform plan is binary, so it
  goes through `terraform show -json` (20-second timeout; output over 4 MiB is
  refused). A JSON file over 4 MiB is cut off, fails to parse and is then handed to
  `terraform show`, which fails for a non-plan file.
- A file name that starts with `-` is refused. A name with characters outside the
  set above still loads, but the review prompt does not name it and tells Claude to
  open the loaded plan or the plan it was planned in.
- CDK: the mod reads CloudFormation change-set JSON, so create the change set first.
  The AWS CDK CLI reference documents `cdk deploy --method='prepare-change-set'`
  (with `--change-set-name`) as creating a change set without deploying it. Save its
  JSON with `aws cloudformation describe-change-set`.

## Development

From `plugins/iac-diff-dash`: `claude plugin validate .` and `claude plugin test .`.
Try it live with `claude --plugin-dir ./plugins/iac-diff-dash` from the repository
root; the module reloads on save.
