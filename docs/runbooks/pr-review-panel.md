# Runbook: AI PR-Review Panel — provider failures and coverage

> **Status: retired.** `.github/workflows/pr-review.yml` no longer runs this panel; it runs one
> claude-code-action review ([ci-pr-review.md](../ci-pr-review.md)). This runbook applies only to
> the panel scripts until a follow-up removes them.

The CI panel (`scripts/pr-review/run-panel.sh`, `.github/workflows/pr-review.yml`) has one
reviewer vendor, Codex, plus the Claude chair (`scripts/pr-review/synthesize.sh`). The
Kiro cells (`kiro-opus`, `kiro-gpt`, `kiro-glm`) were retired from the CI panel, together
with their no-tools agent, startup preflight, quota and agent-fallback handling. A stale
`kiro-*` entry in `pr-review.defaults.json` or `.claude/pr-review.local.json` is ignored
with a `retired cell` warning on stderr; it does not fail the run. The local co-agent
plugin's Kiro peer is a separate component and is unaffected.

This runbook covers how provider failures and degraded coverage surface and what to do
about them. Failure details appear in the panel log; recorded diagnostics set
`provider-failure.flag` and `coverage-severe.flag`, and affected responses cannot count as
completed cells. Since ADR-026, `synthesize.sh` reports degraded coverage to the chair
*before* it decides (`=== REVIEW COVERAGE STATUS ===`), and the chair's own informed
verdict — not a separate mechanical check in `review_gate.py` — decides whether that is
still enough for PASS.

The shared diagnostic parser (`provider_diagnostic` in `scripts/pr-review/lib.sh`)
inspects CLI stderr, excluding quoted, fenced and diff examples. A reviewed example must
not discard a valid response or prevent a retry, including when Codex prints the reviewed
diff to stderr.

Related: `docs/ci-pr-review-runbook.md` (general panel diagnosis),
`tests/pr-review/` and `tests/structure/test-pr-review-panel.sh` (pin the behaviour below
with stubs and no live model calls).

## Terminal provider diagnostics

Anchored stderr diagnostics are classified as model selection, CLI configuration, model
fallback or account usage failures. These are terminal for the attempt: the response is
discarded, the cell is not retried and does not count toward coverage, and
`coverage-severe.flag` is set. Service throttles (`ThrottlingException`,
`TooManyRequestsException`, `ServiceQuotaExceededException`, `RESOURCE_EXHAUSTED`,
`rate limit exceeded`) keep the bounded retries (`PANEL_RETRIES`, `PANEL_TIMEOUT`).

Anchored `error: Conflicting options:` and `error: unexpected argument` diagnostics are
CLI configuration failures. Correct the CLI version/options before rerunning; quoted or
fenced examples in reviewed data are not CLI diagnostics.

An authorized operator must resolve an account-limit condition through the approved
quota/credential process before rerunning the failed review. Do not change models,
disable required cells or weaken coverage to bypass the failure. Repository code does
not modify account limits or billing settings. Never print or copy credential values.

## Codex produced no response

When Codex responds for no lens, `degraded-models.txt` lists `codex` and `run-panel.sh`
logs `::error::coverage collapsed to ≤1 vendor (codex dead=1)`. With Codex the only
reviewer vendor, no cross-vendor check remains. `coverage-severe.flag` is set, the chair
is told through the coverage status block, and the published review carries the
`Insufficient independent coverage` banner above the chair's verdict. Inspect the Codex
stderr printed under `--- [codex-<lens>] skipped; stderr ... ---`, fix the runner's Codex
installation or credentials, and re-run CI.

A panel with zero enabled cells (Codex disabled in the configuration) is refused outright
rather than treated as an empty-panel PASS. A malformed override file also fails closed
(`panel_config.py codex-enabled` exits nonzero).

## High-risk diffs and specialist families

With `ROLE_REVIEW=1` (set in `pr-review.yml`), `specialist_roles.py gate` requires at
least two configured model families for a high-risk diff. A Codex-only panel has one
family, so every high-risk diff sets `coverage-severe.flag` and the chair is told the
cross-vendor requirement was not met; the chair then decides whether the evidence it has
supports PASS (ADR-026).

Local regression tests use stubs and do not contact a provider:

```bash
TMPDIR=/var/tmp bash tests/run-all.sh test-pr-review-panel
TMPDIR=/var/tmp bash tests/run-all.sh pr-review
```
