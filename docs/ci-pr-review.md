# Required PR review

This repository has two separate checks. Both must pass for the latest PR HEAD
before an authorized merge. The workflow files and validators are executable truth
about their implementation; ADR-031 records the review decision and ADR-021 the
documentation policy.

| Check | Execution boundary | Required result |
|---|---|---|
| AI Code Review | Trusted-base code on the review runner; PR content is data | Every listed patch reviewed at the latest HEAD, no Critical/Major finding |
| Codex package validation | Exact PR HEAD on a GitHub-hosted runner, read-only repository permissions, no provider secrets | All generated artifacts and manifest/inventory validation pass |

These are merge-procedure requirements. Branch-protection registration is external
GitHub configuration; do not infer its current state from this document.

## AI review flow

`.github/workflows/pr-review.yml` runs on `pull_request_target` for same-repository
PRs. Repository Actions policy 22551 allows that event only for this file, so keep
its path. Every job checks out the trusted base without persisted credentials.

1. **pending** (GitHub-hosted, `pull-requests: write`, no model):
   `publish-comment.js` publishes PENDING for the event HEAD/run/attempt. It refuses
   stale-head, retargeted or older-run publication.
2. **review** (`oh-my-cloud-skills-claude-arm`, `contents: read`, `pull-requests: read`):
   - `precheck.sh` exports the PR tree as data, removes symlinks and runs the
     trusted-base structural validators (L1). It never executes PR code.
   - The co-agent `pr_diff.py` reads the three-dot diff for the trusted event
     checkout SHA (`github.sha`) and the review HEAD from Git, without the GitHub
     diff API's 300-file limit. `prepare_patches.py` splits it into one complete
     patch per file under `.pr-review/`, maintained source first, then documentation.
     Generated copies (`packages/`, `plugins/*/.codex-plugin/`, and the built Remarp
     framework `reactive-presentation/framework/4.0/`) are listed but not written: the
     Codex package validation job checks them, the framework with
     `build_framework.py --check`. Another `framework/<version>/` directory is
     reviewed. Lockfiles, binaries and
     build output are listed as filtered. There is no line cap.
   - `anthropics/claude-code-action` (pinned by SHA) runs Claude on Bedrock with an
     explicit prompt, so the action does not check out the PR. Claude gets
     `Read,Grep,Glob` only; Bash, edits, subagents and web tools are disallowed. It
     reads every patch and returns a JSON-schema result: the reviewed HEAD, the number
     of patches read, completeness, a summary and CRITICAL/MAJOR/MINOR finding lists.
   - `render_review.py` reads that result from the action's execution file and
     computes the verdict. The model's own opinion of the verdict is not used.
3. **publish** (GitHub-hosted, `pull-requests: write`, no model): `publish-comment.js`
   posts the rendered comment, bound to the current HEAD/run. A missing or
   inconsistent comment becomes ERROR.

The job that runs the model has a read-only token. The jobs that can write run no model.

Residual risk: the claude-code-action requires AWS keys in the environment for
Bedrock, so the review step exports the runner's EKS Pod Identity session keys. That
role is the shared CI runner role, which grants far more than Bedrock. The `Read(...)`
deny rules (`/proc`, `/etc`, `/var`, `/run`, `/tmp`, dotfiles, the runner temp
directory, `.git`) and `render_review.py`'s secret scrub are best-effort defenses
against a prompt injection in the PR that tries to copy those keys into the comment;
they are not a sandbox. Only accounts with push access can open a reviewed PR, and
those can already run workflows on this runner. A dedicated Bedrock-only role for this
runner's service account would remove the remaining exposure.

## Decision contract

- `PENDING`: review is not complete. A previous result does not approve this HEAD.
- `PASSED`: the review names this HEAD, read every listed patch, and lists no
  Critical or Major finding.
- `BLOCKED`: a Critical or Major finding, or an L1 validation failure.
- `ERROR`: no structured result, a result for another HEAD, a review step or result
  message that did not report success, or incomplete coverage. Coverage is not taken
  from the model's own count: `render_review.py` checks the action's execution file and
  credits a Read call only when a tool result answers it without an error. Those Read
  ranges must cover every line of every listed patch. This is not proof of a code
  defect and is never an implicit approval.

The comment keeps the contract that pr-autofix (`review_verdict.py`) and pr-dash
parse: the `<!-- oh-my-cloud-skills-pr-review -->` marker posted by
`github-actions[bot]`, one `**Status: PASSED|BLOCKED|ERROR**` line, `### CRITICAL`,
`### MAJOR`, `### MINOR` sections and the ``Triggered by commit `<sha>` `` footer.
Model text is flattened to one line per finding, so it cannot open fences or
headings or forge a status line. The comment stays under 60,000 bytes. Minor findings
are shortened first, then the summary and the Critical/Major text; Critical/Major
findings keep one line each for as long as possible. The last layout lists only how
many findings each section omitted, so pr-dash then shows a BLOCKED status with zero
counted items; the status line and the job result still block.

A claim needs a concrete trigger, affected path and verified consequence. The prompt
asks Claude to read base files before calling behavior missing and to label an
assumption it cannot verify as unverified.

## Bounds

The review job has 60 minutes and Claude has 400 turns. A large PR that exhausts
either produces ERROR (incomplete coverage), not a partial PASS. Split such a PR, or
move generated output under a generated path. The model, Bedrock region and endpoint
are set in the workflow.

## Retired panel

The former Codex panel with a Claude chair (ADR-009, ADR-016, ADR-026) cut the diff
at 3,000 lines. That cap dates from the Kiro cells, which first received the diff as one
command-line argument (ADR-009, "Diff delivery"; ADR-011 later moved Kiro to a file
reference); it was kept after Kiro was retired (#329). ADR-031 replaced the panel, and
its scripts and tests were removed. `order_diff.py`'s classifier remains for
`prepare_patches.py`, `lib.sh` keeps only `scrub_secrets`, and `context.py` serves Codex
package validation. pr-autofix's `review_gate.py` remains the gate of its consumer
workflow template.

## Provider data boundary

Claude on Amazon Bedrock receives the PR patches and reads the base checkout. Model
names do not establish data residency. ADR-009 records the accepted external-review
risk for this public repository.

## Memory and history

`docs/pr-review/review-memory.md` remains the local pr-autofix host's evidence; the
CI review does not inline it. Base workflow and script changes take effect after
merge, in later review runs; a PR cannot make its own privileged review run its new
scripts.

## References

- [AI workflow](../.github/workflows/pr-review.yml)
- [Codex validation](../.github/workflows/codex-validation.yml)
- [Patch preparation](../scripts/pr-review/prepare_patches.py)
- [Verdict and comment](../scripts/pr-review/render_review.py)
- [Operational runbook](ci-pr-review-runbook.md)
- [ADR-031](decisions/ADR-031-single-claude-ci-review.md),
  [ADR-021](decisions/ADR-021-english-docs-current-review-authority.md)
