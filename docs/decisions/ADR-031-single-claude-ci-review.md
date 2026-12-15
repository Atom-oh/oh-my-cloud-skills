# ADR-031: One Claude Code Action Review Replaces the CI Review Panel

## Status

Accepted (2026-12-15), per the repository owner's request. Implemented by PR #351
(merged 2026-12-14) and its follow-up.

Supersedes [ADR-026](ADR-026-chair-decides-on-degraded-coverage.md) and the CI panel,
chair, roster, diff-cap and coverage rules of ADR-009, ADR-011, ADR-012, ADR-013,
ADR-014, ADR-016 and ADR-017. Replaces [ADR-021](ADR-021-english-docs-current-review-authority.md)'s
"complete configured review coverage" wording with the patch coverage below, and ends
[ADR-015](ADR-015-pr-review-memory-loop.md)'s delivery of review memory to CI. ADR-009's
trusted-base execution and external-provider data risk remain. So do ADR-021's
documentation, ownership and safety rules and ADR-015's single local memory writer.

## Context

After Kiro left the panel (PR #329), CI review was one Codex cell plus a Claude chair,
and still cut the diff at 3,000 lines. That cap came from the Kiro cells, which first
received the diff as one command-line argument (ADR-009); no remaining reviewer needed
it. PR #349's diff was truncated, and its review rested on one cell and the chair. The owner
asked for CI review to use the official Claude Code Action, as the sibling repositories do.

ADR-026 let the chair decide whether degraded coverage still permitted PASS. With
complete per-file patches and a single reviewer, coverage can be measured, not judged.

## Decision

- `.github/workflows/pr-review.yml` keeps `pull_request_target`, policy 22551's path and the
  trusted-base checkout. One SHA-pinned `anthropics/claude-code-action` run on Bedrock
  reads the PR as complete per-file patches (`prepare_patches.py`), with no line cap and
  only `Read`, `Grep` and `Glob`. Generated copies are left to Codex package validation.
- `render_review.py` computes the verdict; the model's own verdict is not used. ERROR
  unless the review names the HEAD, the step and its result message both report success,
  and successful Read results cover every line of every listed patch. BLOCKED for any
  Critical/Major finding or an L1 failure. PASSED otherwise. Missing coverage is no
  longer a judgment call.
- The review job has a read-only token; only the jobs that run no model write the PR.
  The comment keeps the marker, status, section and footer contract that pr-autofix and
  pr-dash parse. It no longer carries `MEMORY CANDIDATES`, and CI no longer reads
  `docs/pr-review/review-memory.md`; the local pr-autofix host still reads it and owns it.
- The panel scripts and their tests are removed. `review_gate.py` stays as the gate of
  pr-autofix's consumer workflow template.

## Consequences

- Large PRs are reviewed whole. One that exhausts the 60-minute or 400-turn bound is ERROR.
- CI review is single-vendor. Codex package validation remains a separate required check,
  not a second code reviewer.
- Residual risk: the action takes AWS keys from the environment, so the review step
  exports the shared CI runner role's session keys, and that role grants far more than
  Bedrock. Read deny rules and the comment scrub are best-effort, not a sandbox. Only
  accounts with push access open reviewed PRs. A Bedrock-only role for this runner's
  service account would remove the exposure; that change is in the infrastructure
  repository and is not yet made.
- Base workflow changes take effect only after merge, as before.

## References

- [CI PR review](../ci-pr-review.md), [runbook](../ci-pr-review-runbook.md)
- `.github/workflows/pr-review.yml`, `scripts/pr-review/prepare_patches.py`,
  `scripts/pr-review/render_review.py`, `tests/pr-review/test-claude-action-review.py`
- PR #329 (Kiro retired from CI), PR #349 (truncated review), PR #351, PR #352
