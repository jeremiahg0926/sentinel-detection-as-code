# CLAUDE.md

Standing instructions for Claude Code in this repository.

## Project context

This is a public portfolio repo demonstrating detection-as-code for Microsoft
Sentinel. The goal: KQL detection rules are stored as YAML, validated in CI with
GitHub Actions, and deployed to Sentinel via OIDC federated credentials (no
stored credentials). Azure infrastructure is defined in Bicep, except the OIDC
identity, which is set up by hand (`docs/oidc-setup.md`). Every rule is
tested end to end by running Atomic Red Team against an Azure lab VM, with
evidence (alert and event screenshots, sanitized sample events) attached to each
PR.

Today: the YAML rules, CI validation and Bicep exist. Sentinel is on and
receives lab events, but no rule is deployed to it and none has been
attack-tested; that work is part of Sprint 3. The OIDC identity exists, but the
sign-in has not been tested.

## Ground rules

- The repo owner writes all KQL detection logic. You may review KQL and
  explain it, but never write or rewrite detection queries unless explicitly
  asked.
- You may write tooling: scripts, workflows, Bicep, tests, docs.
- Explain every file you create or change, and why.
- Never commit, push, merge, or rebase. The repo owner does all git operations.
- Never add secrets, tenant IDs, subscription IDs, real IPs, or any employer
  data. Use placeholders like `<SUBSCRIPTION_ID>`, `<TENANT_ID>`,
  `<WORKSPACE_NAME>`.
- Prefer PowerShell 7 for scripts (CI runs `pwsh` on Linux runners).
- Before running any `gh`, `az`, or destructive shell command, show it and
  wait for approval.

## Conventions

- Rule files: `detections/<tactic>/<TechniqueID>-<short-slug>.yaml`
  (e.g. `detections/execution/T1059.001-powershell-encoded-command.yaml`)
- Branches: `detection/<TechniqueID>-<slug>`, `chore/<topic>`,
  `infra/<topic>`, `ci/<topic>`, `docs/<topic>`
- Commits: Conventional Commits, e.g.
  - `feat(detection): add T1136.001 local account creation`
  - `chore: ...`, `ci: ...`, `infra: ...`, `docs: ...`
- Evidence: `docs/evidence/<TechniqueID>/` (`alert.png`, `event.png`)
- Sample events: `tests/<TechniqueID>.json` (sanitized)
- One detection per PR, using the PR template.

## Issue linking

- Detection PRs opened before attack testing link their issue with `Refs #N`. This links the PR without closing the issue.
- The PR that adds attack-test evidence for a detection uses `Closes #N`, so the issue closes only once the rule is proven.
- Tooling, infra, CI and docs PRs use `Closes #N` when they fully complete an issue.
- When drafting a PR description, pick the keyword using these rules and say which one you chose and why.

## Repo layout

```text
.
├── .github/          PR template, issue forms, dependabot.yml
│   └── workflows/    validate.yml (every PR to main); azure-login-test.yml
│                     (temporary, manual, #24); deploy.yml planned (#25)
├── .vscode/          Recommended extensions; settings.json (rule schema)
├── detections/       KQL detection rules as YAML, grouped by ATT&CK tactic
├── docs/
│   ├── adr/          Architecture decision records
│   ├── evidence/     Per-technique alert/event screenshots (planned, Sprint 3)
│   ├── images/       README screenshots
│   ├── journal.md    Sprint-by-sprint learning log
│   ├── oidc-setup.md  GitHub-to-Azure sign-in: setup, test, removal
│   └── rule-format.md  Rule fields, checks and how to run them
├── infra/
│   ├── core/         Bicep for long-lived resources: workspace, data collection
│   │                 rule, Sentinel
│   └── lab/          Bicep for the disposable attack-test VM
├── schemas/          JSON Schema for the rule format
├── scripts/          PowerShell 7 tooling: YAML-to-ARM converter, layout and KQL
│                     checks, KQL parser install, lab up/down, Pester tests
└── tests/            Sanitized sample events, one per technique (planned, Sprint 3)
    └── fixtures/     Fixtures for the Pester tests, including kql/
```
