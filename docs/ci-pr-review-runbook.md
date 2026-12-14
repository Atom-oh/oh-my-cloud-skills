# PR review runbook

Use this runbook with [the current review contract](ci-pr-review.md). Do not use an
old ADR's model roster, region, lexical PASS rule or panel coverage behavior as
current instructions. Inspect the exact PR HEAD, both CI checks and the latest bot
comment before deciding what failed.

## Inspect a review

```bash
gh pr view <number> --json headRefOid,baseRefName,state,statusCheckRollup
gh api repos/Atom-oh/oh-my-cloud-skills/issues/<number>/comments
gh run view <run-id> --log-failed
```

Never paste credential values from a log into chat, issues or commits. Use masked
error excerpts. The canonical comment must match the current HEAD/run; an old
PASSED comment or PENDING review is not approval. Read the Issues even when a check
is green.

A run that ends in `startup_failure` with no jobs is usually an Actions policy
block, not a runner outage: read the annotation on the public run page. Such a run
cannot be re-run; push a new commit to retrigger it.

## Failure classification

| Observation | Meaning and next action |
|---|---|
| `L1 validation failed` | Read the named manifest/version/inventory error. Fix the source and run both validators locally. |
| Prepare step failed | `pr_diff.py` could not fetch or diff the pinned base/head commits. Check that they remain available and that the trusted checkout matches the requested base. |
| BLOCKED, active Critical/Major | Verify the finding against code, fix a real defect, test and push; a new push starts a fresh full review. |
| ERROR, `no structured output` | The Claude step failed or ran out of turns. Read the `Claude review` step log (Bedrock throttle, authentication, `max-turns`). |
| ERROR, `coverage is incomplete` | Claude read fewer patches than `index.json` lists; the comment names the gaps. Split the PR or move generated output under a generated path, then push. |
| ERROR, `does not name this HEAD` or index error | The result belongs to another commit. Push again or re-run the workflow for the current HEAD. |
| `AI Code Review (pending)` failed | The HEAD, target branch or run is stale; a newer run owns the comment. |
| Codex package validation failed | Use the PR's generator and manifests together. Regenerate, then rerun `--check`; a base-generator comparison is not a substitute. |

A transient provider error may justify a bounded retry. The same oversized PR needs
splitting, not an unbounded rerun loop.

## Local reproduction

Run in the checkout under review:

```bash
python3 scripts/test-plugins.py
python3 scripts/test-codex-plugins.py
python3 scripts/sync-codex-plugins.py --check
bash tests/run-all.sh
```

To see what the review reads, build the patches from a trusted checkout:

```bash
python3 plugins/co-agent/skills/pr-autofix/scripts/pr_diff.py --repo . \
  --base <base-sha> --head <head-sha> --output /var/tmp/pr.diff
python3 scripts/pr-review/prepare_patches.py --diff /var/tmp/pr.diff \
  --out /var/tmp/pr-review --base <base-sha> --head <head-sha>
```

After changing a maintained source/template, regenerate the affected Codex outputs
before freshness validation. A generator logic change and its output belong in one
PR; the isolated head CI checks them together.

## Model and authentication diagnosis

The workflow sets the model, Bedrock region and endpoint; the runner's role supplies
AWS credentials. A change to the workflow takes effect after it merges; it cannot
change the trusted workflow that reviews that same PR. Do not print environment
variables containing keys.

## Completion

Require both CI checks, no unresolved current Critical/Major, and a comment bound to
the latest HEAD. Recheck HEAD, target branch and prerequisite PRs immediately before
authorized merge. Retain the merge commit and relevant verification results;
temporary local evidence is not a portable artifact link unless it was actually
published.
