# docs/runbooks/ — Operational procedures

Keep recurring tasks as self-contained procedures with real script paths and explicit
verification. Use `kebab-task.md` filenames, concise English prose, and links to the
relevant ADR and helper. User-requested artifact language is independent of maintained
documentation language ([ADR-021](../decisions/ADR-021-english-docs-current-review-authority.md)).

This repository ships the registered plugins for Claude Code and Codex. Plugin
releases have no application-server or database migration lifecycle. The public
guide's Node Web Function, authentication and quota store are documented in
`../../doc-sites/infra/README.md`. `plugin-release.md` covers releases; CI review
operations live in `../ci-pr-review-runbook.md`. Provider-failure diagnostics and coverage
reporting for the Codex reviewer panel are in `pr-review-panel.md`.

Release procedures must cover all registered Claude manifests, all registered Codex manifests,
both marketplaces, generated-output freshness and the shared `v{version}` tag.
Run the required tests and host-specific checks; do not hardcode an old test count or
treat optional local hooks as mandatory CI evidence.

Use `/add-runbook` for scaffolding, applying this repository's instructions over
template defaults. One-off actions belong in the PR description or owning skill.
