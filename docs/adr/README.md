# Architecture Decision Records

An Architecture Decision Record (ADR) is a short note that records one
important design decision: the problem, what was chosen, and what it costs.
This repo uses them so a reader can see why the project is built the way it
is, not only how. Code shows the result of a decision; an ADR keeps the
reasons and the trade-offs that were accepted. The Sprint 1 and Sprint 2 ADRs
were written after the work was done, from the code, the README and the
journal. From Sprint 3, new ADRs go in the same pull request as the decision.

## Index

| Number | Title | Status | Sprint | Date recorded |
| --- | --- | --- | --- | --- |
| [0001](0001-use-bicep-for-infrastructure.md) | Use Bicep for infrastructure | Accepted | 1 | 2026-12-22 |
| [0002](0002-core-and-disposable-lab-layers.md) | Split infrastructure into a long-lived core and a disposable lab | Accepted | 1 | 2026-12-22 |
| [0003](0003-collect-with-ama-and-a-dcr-allowlist.md) | Collect with the Azure Monitor Agent and a DCR allowlist | Accepted | 1 | 2026-12-22 |
| [0004](0004-self-configuring-lab-with-pinned-downloads.md) | Make the lab configure itself, with pinned and verified downloads | Accepted | 1 | 2026-12-22 |
| [0005](0005-store-rules-as-yaml-with-a-strict-schema.md) | Store rules as YAML with a strict schema | Accepted | 2 | 2026-12-22 |
| [0006](0006-use-a-fixed-guid-as-the-rule-resource-name.md) | Use a fixed GUID as the rule resource name | Accepted | 2 | 2026-12-22 |
| [0007](0007-make-the-converter-fail-closed.md) | Make the converter fail closed | Accepted | 2 | 2026-12-22 |
| [0008](0008-check-repo-layout-in-a-separate-script.md) | Check repo layout in a separate script | Accepted | 2 | 2026-12-22 |
| [0009](0009-gate-pull-requests-with-one-validate-job.md) | Gate pull requests with one validate job | Accepted | 2 | 2026-12-22 |
| [0010](0010-check-kql-syntax-with-the-kusto-parser.md) | Check KQL syntax with the Kusto parser | Accepted | 2 | 2026-12-22 |
| [0011](0011-use-the-stable-sentinel-api-with-parent-techniques.md) | Use the stable Sentinel API with parent techniques | Accepted | 2 | 2026-12-22 |
| [0012](0012-map-rules-to-attack-v18-ids.md) | Map rules to ATT&CK v18 IDs | Accepted | 2 | 2026-12-22 |
| [0013](0013-choose-the-log-table-per-rule.md) | Choose the log table per rule | Accepted | 2 | 2026-12-22 |
| [0014](0014-scope-oidc-trust-to-a-production-environment.md) | Scope OIDC trust to a production environment | Accepted | 3 | 2026-12-30 |

Date recorded is the day the ADR was written.

## Rules

- One decision per ADR. Number them in the order they are added, not strictly
  by decision date: `NNNN-short-title.md`.
- Write new ADRs in the same pull request as the decision they record.
- An accepted ADR is never rewritten. If a decision changes, write a new ADR
  and change only the old one's status line to `Superseded by NNNN`.
- Fixing a typo or a broken link is fine. Changing the reasoning is not.

## Template

```markdown
# NNNN. <Title>

- Status: <Proposed | Accepted | Superseded by NNNN>. <When it was decided.>

## Context

The problem and the constraints, in one or two short paragraphs.

## Decision

What I chose, stated plainly.

## Consequences

### Positive

- ...

### Negative

- ...

## Alternatives (optional)

Options that were considered or should be considered, and why they were not
chosen.
```
