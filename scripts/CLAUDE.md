# scripts/

Evaluation, host-adapter generation and repository utilities. This is an existing
plugin marketplace, not an application scaffold. Maintain English prose and derive
commands from the scripts here; do not create dummy application/configuration files.

## Files

| Script | Purpose |
|--------|---------|
| `eval-skills.py` | Evaluate skill quality (structure, token usage, scoring) |
| `eval-skill-behavior.py` | E2E behavioral testing via `claude --print` |
| `test-plugins.py` | Validate Claude manifests and file references |
| `test-codex-plugins.py` | Validate every Codex manifest, source inventory and component path |
| `sync-codex-plugins.py` | Assemble both host packages and Codex adapters; `--check` rejects missing, changed and unexpected outputs |
| `test-host-packages.py` | Data-only host package checks loaded from the trusted validator's sibling directory |
| `test-codex-runtime.py` | Check actual disposable Codex installation and discovery |
| `test-codex-native-hooks.py` | Execute native hook fixtures; `--project-init` includes project templates |
| `sync-plugin-cache.sh` | Sync plugin cache for marketplace |
| `setup.sh` | One-command project setup for new developers |
| `install-hooks.sh` | Install Git commit-msg hook |
| `pr-review/` | Trusted-base CI prechecks, per-file review patches, verdict and publication; `context.py` validates review context for Codex package CI |

## Validator scope

The manifest validators load `test-host-packages.py` via their own `__file__`
directory using `runpy`. `--root` supplies package data only; it never selects
Python code from the PR tree.

Host consistency checks do not prove equivalence to maintained source procedures;
the isolated head generator freshness job owns that check. Unfiltered validators
check complete installed packages; `--plugin` checks are source-only iteration aids.
Policy and agent YAML are parsed structurally using the assembler's canonical
subset. Multi-line scalars, duplicate keys and flow mappings are rejected instead
of interpreted by line matches.

Source-mirror discovery does not authorize a Codex publication exception or source fork:

| Constant | Script | Means |
|----------|--------|-------|
| `MIRRORED_PLUGINS` | `test-plugins.py` | plugin.json preserves upstream fields except the shared release version, so `agents`/`skills` may be absent — they're discovered from `agents/*.md` and `skills/*/SKILL.md` instead, and a mirror with neither the field nor any file on disk is an error |

`MIRRORED_PLUGINS` contains `project-init` and remains applicable after Codex
publication. The Codex validator requires every plugin's manifest and marketplace
entry; the temporary `CLAUDE_ONLY` staging exception has been removed.

All registered plugins provide isolated Claude and Codex packages. Execution settings
come from `hosts/<host>/`; shared identity comes from `hosts/catalog.json`. Keep
adaptation tooling outside upstream-owned files and regenerate after source updates.
L1 executes trusted-base structural validators
against the archived PR tree as data; it never executes PR-supplied scripts. Generation
freshness runs separately in GitHub-hosted `pull_request` CI using that PR's generator and
outputs. The job has a read-only repository token, does not persist checkout credentials,
and receives no provider secrets. It does not run on the privileged cloud review runner.

A generator logic change and its regenerated outputs belong in the same PR. Both the
local full-checkout gate and the separate CI check always cover all plugins, including
missing or downgraded manifests. No generator-change exception skips freshness. Structural
success does not substitute for installed runtime and native hook verification.

**Agent `tools:` scopes.** `Bash(git log:*)` is accepted (upstream's mirrored
`doc-sync-checker` uses it) but **warns** — the scope syntax is documented for a command's
`allowed-tools`, not verified for a subagent's `tools:`, so it's treated as a full `Bash`
grant. A scope item that grants everything (`*`, `*:*`, `:*` — the last has an empty
prefix) is an **error**: it reads as narrowed while granting everything.

Mandatory CI review is one claude-code-action run over complete per-file patches
(`pr-review/prepare_patches.py`). `pr-review/render_review.py` computes the verdict
from its structured result: incomplete coverage or another HEAD is ERROR, any
Critical/Major is BLOCKED. A lexical PASS or an optional local hook skip cannot
replace that result or separate Codex package CI.

## Running

```bash
python3 scripts/eval-skills.py
python3 scripts/eval-skills.py --skill reactive-presentation   # selects by SKILL name only (no --plugin flag)
python3 scripts/test-plugins.py
python3 scripts/test-codex-plugins.py
python3 scripts/sync-codex-plugins.py --check
```
