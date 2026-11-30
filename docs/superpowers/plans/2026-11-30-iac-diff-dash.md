# iac-diff-dash Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Claude Code mod plugin, `iac-diff-dash`, that shows the changes in a Terraform plan or a CloudFormation/CDK change set in a pane, ranked by destroy risk, so a person can check dangerous deletes and replacements right before apply; plus a text skill, `iac-diff-status`, for hosts that cannot draw a pane.

**Architecture:** Mirror `plugins/pr-dash`: only `hooks/register.ts` touches `$`; `hooks/lib/*.ts` are pure functions. Two input adapters (Terraform plan JSON, CloudFormation `describe-change-set` JSON) normalize into one `Change` model; risk, summary and view work on that model only. CDK uses the CloudFormation adapter (the change set is created outside the mod).

**Tech Stack:** TypeScript hooks module (Claude Code mod API, `claude-code/testing`), Markdown skill, Python sync tooling already in the repo.

**Spec:** Approved design from the 2026-11-30 brainstorming conversation (no spec file by user policy). The decisions are restated under Global Constraints and in each task.

## Global Constraints

- Plugin name `iac-diff-dash`, version `3.0.10` (same as every other plugin; version fields agree across catalog, both host manifests and both marketplaces).
- Read-only: the only process the mod runs is `terraform show -json <file>`. Never run `terraform plan|apply`, `cdk deploy`, `aws cloudformation execute-change-set` or any AWS call. No stack-name/change-set-name lookup path: input is always a file (so account/profile choice is never the mod's).
- Buttons call `$.prompt.submit` only; no `tool.check` hook, no merge/push/apply code path.
- Normalized model: `Change = { source: 'terraform'|'cloudformation', address, type, action: 'create'|'update'|'delete'|'replace'|'replace?', risk: 'high'|'medium'|'low', reasons: string[] }`. `replace?` is CloudFormation `Replacement: Conditional`.
- Risk (one table in `hooks/lib/risk.ts`): high = delete/replace of a stateful type, IAM delete, or CloudFormation `Replacement: True`; medium = any other delete, `replace?`, and Terraform replace of a non-stateful type; low = create and in-place update. Stateful types: RDS instance/cluster, DynamoDB table, S3 bucket, EBS volume, EFS file system, KMS key, Cognito user pool, EKS cluster, CloudFront distribution, Route53 hosted zone, Secrets Manager secret, SSM parameter (Terraform `aws_*` and CloudFormation `AWS::*` names).
- Terraform `data` sources, `no-op` and `read` changes are not shown.
- Pane: high/medium list ordered high→medium (max 8 rows, then `+N more`), then counts. Status line like `iac: 2 replace, 1 delete, 14 create`. One toast when a loaded plan has any delete or replace.
- Input: `/iac-diff <file>` (format detected from content, not extension) and Bash observation of `terraform plan -out=X` / `-out X` and `aws cloudformation describe-change-set … > X`. `/iac-diff stop` clears.
- Non-goals: drift detection, cost estimate, running apply/deploy, Pulumi/Bicep. Public `doc-sites/` guides (bilingual) are a separate follow-up PR.
- Repo rules: docs in English; quote shell args; no secrets in fixtures; follow `plugins/pr-dash/CLAUDE.md` mod-validator rules (full `$.ns.method` calls, literal event names, no `$` passed to imported functions, relative imports only).

## Review Focus

- Plan JSON contains `before`/`after` values including secrets: the pane, status line, toasts and skill output show only address, type, action and reasons, never values (test in Task 6).
- Empty plan / all `no-op`: pane says "no changes", status line `iac: no changes`, no toast.
- Malformed or non-plan JSON, or a missing file: error shown, previous plan kept, nothing thrown.
- Terraform moved/renamed resources (`previous_address` set, action `no-op`) and `forget` actions must not be counted as delete/replace (Task 3).
- 500+ changes: list truncates at 8 rows, counts stay exact, render stays within one pass (Task 6).
- CloudFormation `Modify` with `Replacement` absent or `"False"` is `update`; `Dynamic` scope is `replace?` (Task 4).

---

## File Structure

```
plugins/iac-diff-dash/
  .claude-plugin/plugin.json      hooks/hooks.json     .gitignore  README.md  CLAUDE.md
  hooks/register.ts               # only file touching $
  hooks/lib/model.ts              # types, detectFormat, buildPlan, summaryLine, toastText, observedPlanFile
  hooks/lib/risk.ts               # assessRisk + stateful-type table
  hooks/lib/adapters/terraform.ts # parseTerraformPlan
  hooks/lib/adapters/cloudformation.ts # parseChangeSet
  hooks/lib/view.ts               # buildPane
  skills/iac-diff-status/SKILL.md + references/plan-formats.md
  tests/{risk,terraform,cloudformation,model,view,register}.test.ts, tests/fixtures/*
hosts/claude/iac-diff-dash/{plugin.json,agents.json,package.json}   # copy of pr-dash shape
hosts/catalog.json              # add entry
```

### Task 1: Scaffold and wiring

**Files:** Create the manifests/stub above (`register.ts` exports `register` doing nothing), `hosts/claude/iac-diff-dash/*` (same shape as `hosts/claude/pr-dash/*`, skill `./skills/iac-diff-status`), a placeholder `skills/iac-diff-status/SKILL.md` with valid frontmatter. Modify: `hosts/catalog.json` (entry like `pr-dash`, description: "Claude Code mod that shows Terraform plan and CloudFormation/CDK change-set changes in a pane ranked by destroy risk; actions only hand prompts to Claude."). `scripts/test-plugins.py:721` list is overridden by the catalog; leave it.

**Interfaces:** Produces the plugin directory every later task writes into.

- [ ] **Step 1:** Create the files; copy `.gitignore` from pr-dash.
- [ ] **Step 2:** `python3 scripts/sync-codex-plugins.py --plugin iac-diff-dash`, then `python3 scripts/sync-codex-plugins.py` and inspect `git status` for unintended overwrites (revert hand-customized files specifically).
- [ ] **Step 3:** Run `claude plugin validate plugins/iac-diff-dash`, `python3 scripts/test-plugins.py -p iac-diff-dash`, `python3 scripts/sync-codex-plugins.py --check`. Expected: all pass; marketplaces and `packages/*/iac-diff-dash` generated.
- [ ] **Step 4:** Commit `feat(iac-diff-dash): scaffold plugin and host wiring`.

### Task 2: Risk model

**Files:** Create `hooks/lib/risk.ts`, `hooks/lib/model.ts` (types only for now), `tests/risk.test.ts`.

**Interfaces:** Produces in `model.ts`: `type Action`, `type Risk`, `type Source`, `type RawChange = Omit<Change,'risk'|'reasons'> & { hint?: string }` (`hint` = the source tool's own reason, e.g. Terraform `action_reason`), `type Change`. Produces in `risk.ts`: `assessRisk(c: RawChange): { risk: Risk; reasons: string[] }`, `isStateful(type: string): boolean`.

- [ ] **Step 1:** Write tests: `aws_db_instance` delete → high with a reason naming the type; `AWS::DynamoDB::Table` replace → high; `aws_iam_role` delete → high; `aws_instance` delete → medium; `aws_instance` replace (terraform) → medium; `AWS::EC2::Instance` replace (cloudformation) → high; `replace?` → medium; `create`/`update` of `aws_db_instance` → low; unknown type delete → medium.
- [ ] **Step 2:** Run `claude plugin test plugins/iac-diff-dash`; expect FAIL (module missing).
- [ ] **Step 3:** Implement per the Global Constraints table; the stateful list is one exported `Set` so edits are one-line.
- [ ] **Step 4:** Run tests; expect PASS. Commit `feat(iac-diff-dash): risk rules`.

### Task 3: Terraform adapter

**Files:** Create `hooks/lib/adapters/terraform.ts`, `tests/terraform.test.ts`, `tests/fixtures/terraform-real.ts` (output of a real plan, see Step 1), `tests/fixtures/terraform-aws.ts` (handwritten).

**Interfaces:** Consumes `RawChange`. Produces `parseTerraformPlan(json: unknown): RawChange[]` (throws `Error('not a terraform plan')` when `resource_changes` is not an array).

- [ ] **Step 1:** Generate a real fixture without network: in a scratch dir under `/home/atomoh/.tmp`, a config with `terraform_data` resources (built-in provider); apply once, then change inputs so one is created, one updated, one replaced (`triggers_replace`), one removed; `terraform plan -out=p && terraform show -json p`. Store the JSON as the fixture; this proves the `resource_changes[].change.actions` / `action_reason` shape against Terraform v1.15.7.
- [ ] **Step 2:** Tests on both fixtures: actions `["create"]`, `["update"]`, `["delete"]`, `["delete","create"]` and `["create","delete"]` → create/update/delete/replace; `["no-op"]`, `["read"]`, `["forget"]` and `mode: "data"` omitted; a moved resource (`previous_address` set, `no-op`) omitted; for a replaced resource `hint` equals the plan's `action_reason` (e.g. `replace_because_cannot_update`), and is absent otherwise.
- [ ] **Step 3:** Run; expect FAIL. Implement; run; expect PASS. Commit `feat(iac-diff-dash): terraform plan adapter`.

### Task 4: CloudFormation adapter

**Files:** Create `hooks/lib/adapters/cloudformation.ts`, `tests/cloudformation.test.ts`, `tests/fixtures/changeset.ts` (shape of `aws cloudformation describe-change-set`: `Changes[].ResourceChange.{Action,LogicalResourceId,ResourceType,Replacement,Scope,Details}`).

**Interfaces:** Produces `parseChangeSet(json: unknown): RawChange[]` (throws `Error('not a change set')` when `Changes` is not an array). `address` = `LogicalResourceId`, `type` = `ResourceType`.

- [ ] **Step 1:** Tests: `Add` → create; `Remove` → delete; `Modify` + `Replacement:"True"` → replace; `"Conditional"` → `replace?`; `"False"` and absent → update; `Dynamic` action → `replace?`; `Import` → update; a non-`Resource` change type is skipped.
- [ ] **Step 2:** Run; expect FAIL. Implement; run; expect PASS. Commit `feat(iac-diff-dash): cloudformation change set adapter`.

### Task 5: Plan model, detection, observation

**Files:** Modify `hooks/lib/model.ts`; create `tests/model.test.ts`.

**Interfaces:** Consumes both adapters and `assessRisk`. Produces:
`detectFormat(json: unknown): Source | null` (`resource_changes` array → terraform; `Changes` array → cloudformation);
`type Plan = { source: Source; changes: Change[]; counts: Record<Action, number> }`;
`buildPlan(json: unknown): Plan` (throws `Error` with `unrecognized plan format` when detection fails; changes ordered high→medium→low, stable inside a band; each `Change.reasons` is `assessRisk` reasons plus `hint` when present);
`summaryLine(plan: Plan): string` (`iac: 2 replace, 1 delete, 14 create`, zero counts omitted, `iac: no changes` when empty; order replace, replace?, delete, update, create);
`toastText(plan: Plan): string | null` (non-null only when delete/replace/replace? exist);
`observedPlanFile(command: string): { file: string; kind: 'terraform-plan' | 'changeset-json' } | null` (`terraform plan … -out=X` or `-out X`; `aws cloudformation describe-change-set … > X`; a quoted path is unquoted; `$VAR`/`~` paths return null, same rule as pr-dash's `pushDir`).

- [ ] **Step 1:** Tests for each function including the Review Focus empty-plan and non-plan-JSON cases and a plan with 600 changes (counts exact).
- [ ] **Step 2:** Run; expect FAIL. Implement; run; expect PASS. Commit `feat(iac-diff-dash): plan model and command observation`.

### Task 6: Pane view

**Files:** Create `hooks/lib/view.ts`, `tests/view.test.ts`.

**Interfaces:** Produces `buildPane(els: any, plan: Plan | null, state: { error: string | null; notice: string | null; fetchedAt: number | null }, actions: { onRefresh: () => void; onReview: (() => void) | null }): unknown` following `plugins/pr-dash/hooks/lib/view.ts` (element functions passed in, no `$`). Rows: `✗` red for high, `!` yellow for medium; text is `<action> <type> <address>` and the first reason; header line is `summaryLine`; max 8 rows then `+N more`. `onReview` is non-null only when the plan has high-risk changes.

- [ ] **Step 1:** Tests with fake element functions: ordering and the 8-row cap; counts exact for 600 changes; `no changes` state; error state keeps the last plan; a fixture whose `before/after` contain the string `SECRET-VALUE` never appears anywhere in the rendered tree (Review Focus).
- [ ] **Step 2:** Run; expect FAIL. Implement; run; expect PASS. Commit `feat(iac-diff-dash): pane view`.

### Task 7: Hooks module

**Files:** Modify `hooks/register.ts`; create `tests/register.test.ts` modelled on `plugins/pr-dash/tests/register.test.ts` (stub `process.run`, `command.register`, `session.surfaces`, `ui.*`, `fs`).

**Interfaces:** Consumes everything above. Registers: `/iac-diff <file>` and `/iac-diff stop` via `$.command.register` + `command.run`; a `tool.call`/result observer on `Bash` using `observedPlanFile`; a `ui.render` hook for the `Pane` (`requestId: 'iac-diff-dash'`) calling `buildPane`; `$.ui.status(summaryLine)`; `$.ui.toast(toastText)`; button → `$.prompt.submit('iac-diff-dash shows N high-risk changes (…list…). Review each against intent and tell me whether it is safe to apply; do not apply anything.')`.
Loading a file: read via `$.fs`; if it parses as JSON use `buildPlan`; otherwise run exactly `['terraform','show','-json',file]` through `$.process.run` (timeout 20 s) and `buildPlan` its stdout. Look up the exact `$.fs` and `$.process` signatures in the engine types (`.claude-plugin/types/claude-code/index.d.ts` once loaded, or the plugin-authoring skill's `types/claude-code.d.ts`).

- [ ] **Step 1:** Tests: command with a changeset fixture → status line, toast, one `terraform`-free run; command with a non-JSON file → argv equals `['terraform','show','-json',file]` and nothing else ever runs; observer on `terraform plan -out=tfplan` → loads after the Bash call succeeds, ignores a failed call; failed read keeps the previous plan and sets the error; `stop` clears status; unplaced surface → one-line summary; the module never registers `tool.check`.
- [ ] **Step 2:** Run; expect FAIL. Implement; run; expect PASS.
- [ ] **Step 3:** `claude plugin validate plugins/iac-diff-dash`; confirm the listed calls are only the ones above. Commit `feat(iac-diff-dash): hooks module`.

### Task 8: Skill, docs, projection

**Files:** Write `skills/iac-diff-status/SKILL.md` (description with routing triggers "iac diff", "terraform plan 변경", "change set 변경", read-only; workflow: pick file → `terraform show -json` or read change-set JSON → classify with the same table → report in the order of the pane; never print values) and `references/plan-formats.md` (the two JSON shapes and the action mapping, the single canonical copy); `README.md`, `CLAUDE.md` (pr-dash style); `CHANGELOG.md` entry; a one-line mention in `docs/architecture.md` and `docs/reference/plugin-runtime-readiness.md` where `pr-dash` is listed.

- [ ] **Step 1:** Write the files; verify every factual claim (counts, command names) against the code.
- [ ] **Step 2:** `python3 scripts/sync-codex-plugins.py`; review `git status` for unintended overwrites.
- [ ] **Step 3:** Commit `docs(iac-diff-dash): skill, README and registry entries`.

### Task 9: Full validation

- [ ] Run from the repo root, each redirected to a log file, then grep the log: `bash tests/run-all.sh`, `python3 scripts/test-plugins.py`, `python3 scripts/test-codex-plugins.py`, `python3 scripts/sync-codex-plugins.py --check`, `python3 scripts/eval-skills.py`, `python3 scripts/test-host-packages.py`. Expected: all pass with exit code 0; report any pre-existing failure by reproducing it on `main` first.
- [ ] Load the mod in a real session (`claude --plugin-dir plugins/iac-diff-dash`), run `/iac-diff` on the Task 3 real plan and the Task 4 change set, and confirm the pane, status line and toast. State plainly if this step could not be run.
- [ ] Open the PR; require latest-HEAD AI review and Codex package validation before merge. CDK note for the skill/README: create the change set outside the mod (`cdk deploy --method=prepare-change-set` is the candidate; verify against the installed CDK version before documenting it, since `cdk` is not installed on this workstation).
