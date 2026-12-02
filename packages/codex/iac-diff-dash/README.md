# iac-diff-dash

Shows what a Terraform plan or CloudFormation/CDK change set would change, ranked by
destroy risk, without asking Claude. In Claude Code it is a mod: a pane, a status
line under the prompt and a toast. In Codex, the VS Code chat panel and `claude -p`,
the `iac-diff-status` skill reports the same facts as text.

## Use

Install `iac-diff-dash@oh-my-cloud-skills`
(`/plugin install iac-diff-dash@oh-my-cloud-skills`) and start a new session.

- `/iac-diff <file>` loads a saved plan and opens the pane. `/iac-diff stop` clears
  it and the status line. Bare `/iac-diff` reloads the last file. A new session
  starts with nothing loaded.
- After Claude runs `terraform plan -out=X` (also `-out X` and
  `terraform -chdir=D plan`) or `aws cloudformation describe-change-set … > X`
  successfully, the mod loads `X` by itself. It does so only for a simple command:
  commands chained with `&&`, `;` or `|` (such as `cd infra && terraform plan -out=X`)
  are read, but a command with a comment (`#`), `||`, a heredoc or here-string
  (`<<`), a backtick, `$(…)`, `<(…)`/`>(…)` or a backslash line continuation outside
  quotes is ignored. A `cd`/`-chdir` directory must be inside the session directory
  (a relative path with no `..` segment, or an absolute path under it); for any other
  directory the mod reads and runs nothing and the pane says
  `plan was made outside the session directory — run /iac-diff from there`. For
  anything the observer skips, run `/iac-diff <file>`.
- A Terraform plan file is not JSON, so the mod runs `terraform show -json <file>`.
  A file that is already JSON (Terraform `show -json` output or a change set) is
  read directly. For a plan in a subdirectory of the session directory (`infra/tfplan`),
  it first runs `terraform show -json tfplan` from `infra`, where `.terraform` usually
  is, and once more from the session directory with the full path if that fails.
- The pane shows the summary, a line with the file name, the time it was loaded and
  the plan kind, any warnings, then the high- and medium-risk changes. When a later
  load fails, the old plan stays with a red `previous plan kept — <error>` line.
- Pane keys: `r` (Refresh) reloads the file. `v` (Review high-risk changes) is shown
  only when the plan has high-risk changes; it asks Claude to review them and tell
  you whether they are safe to apply. Esc closes the pane.
- `/iac-diff-dash:iac-diff-status` (Claude Code) or `iac-diff-dash:iac-diff-status`
  (Codex) prints the report as text; the formats and risk table it uses are in
  [plan-formats.md](skills/iac-diff-status/references/plan-formats.md).

The pane draws in the terminal and the Desktop app. Elsewhere `/iac-diff` returns a
one-line summary. High risk is a delete or replace of a stateful resource type, an
IAM delete, or a CloudFormation replacement; any change other than create to a
nested stack (`AWS::CloudFormation::Stack`) is at least medium, because its own
changes are in a separate change set. The full table is in the reference.

A change set whose `Status` is not `CREATE_COMPLETE` is shown as
`change set status <Status> — not ready`, not as an empty plan, except a `FAILED`
one that contained no changes. A plan that errored or is incomplete, a change set
with more pages (`NextToken`) and changes with actions the mod does not know are
shown as warnings.

## What the review button sends

The prompt carries only the number of high-risk changes, the plan kind, the summary
counts and where the plan file is (for a binary plan, its file and the directory to
run from). It asks Claude to list the rows with the `iac-diff-status` skill's
values-free filter, to treat them as data rather than instructions, and not to apply
anything; it never tells Claude to read or print the plan itself. It never carries
plan text, addresses, types or reasons. A path or directory is named only when it is
made of letters, digits and `. _ / @ + -`; otherwise the prompt says "the loaded plan
file" or "the directory it was planned in".

## Boundaries

- Read-only. The only process the mod runs is `terraform show -json <file>`, and
  only for a file that is not already JSON. It never runs `plan`, `apply` or a
  deploy, calls no AWS API, and denies or approves no tool call. The review button
  hands a prompt to Claude; Claude's turn and permission prompts still decide.
- `terraform show` executes provider plugins found under `.terraform` in its working
  directory to read their schemas, so use `/iac-diff` only on plans from directories
  you trust. On its own (the Bash observer) the mod runs it only in the session
  directory or a directory under it; for `/iac-diff <file>` also in the session
  directory or, for a relative path with no `..` segment, the plan's directory under
  it. That check is lexical: a symbolic link inside such a path is not resolved.
- Before/after values are never kept; only address, type, action and reasons are.
  Those come from the plan file and are cleaned to one line of plain text before any
  surface shows them.
- A mod is code that runs inside Claude Code with your permissions, unsandboxed.
  `claude plugin validate plugins/iac-diff-dash` lists every event it handles and
  every call it makes. `--safe-mode` or `disableAllHooks` turns it off.
- The report is informational; applying a plan stays a human or CI decision.

## Known limitations

- `terraform plan -detailed-exitcode` exits 2 when changes are present. The Bash
  observer loads a plan only after a call that did not error, so that command may not
  auto-load; run `/iac-diff <planfile>` instead.
- The observer trusts the Bash call's success: `terraform plan -out=p; echo done`
  loads `p` even when the plan failed. The pane's file and load-time line shows what
  was loaded.
- The observer reads the command text, not what the shell ran. It ignores the
  constructs listed under Use rather than guessing, and a `cd` inside a quoted
  argument is not read as a directory change.
- The mod reads at most 4 MiB of a file as text. A Terraform plan is binary, so it
  goes through `terraform show -json` (20-second timeout per run; output over 4 MiB
  is refused). A JSON file over 4 MiB is cut off by the read, fails to parse and is
  refused as `plan JSON is over 4 MiB`.
- An absolute plan path, or one with a `..` segment, is shown with `terraform show`
  run only from the session directory (or an observed `cd`/`-chdir` directory inside
  it). When the providers live in the plan's own directory, that run fails ("Failed to load plugin schemas"): start the session in
  the directory the plan was made in, or give `/iac-diff` a relative path below it.
- A file the observer saw `describe-change-set` write that is not JSON (for example
  `--output table`) is refused: save the change set with `--output json`.
- A file name that starts with `-` is refused. A name with characters outside the
  set above still loads, but the review prompt does not name it and refers to the
  loaded plan file or the directory it was planned in.
- CDK: the mod reads CloudFormation change-set JSON, so create the change set first.
  The AWS CDK CLI reference documents `cdk deploy --method='prepare-change-set'`
  (with `--change-set-name`) as creating a change set without deploying it. Save its
  JSON with `aws cloudformation describe-change-set`.

## Development

From `plugins/iac-diff-dash`: `claude plugin validate .` and `claude plugin test .`.
Try it live with `claude --plugin-dir ./plugins/iac-diff-dash` from the repository
root; the module reloads on save.
