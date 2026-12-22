# Architecture Decision Records

An Architecture Decision Record (ADR) is a short note that records one
important design decision: the problem, what was chosen, and what it costs.
This repo uses them so a reader can see why the project is built the way it
is, not only how. Code shows the result of a decision; an ADR keeps the
reasons and the trade-offs that were accepted. The Sprint 1 ADRs were written
after the work was done, from the code, the README and the journal.

## Index

| Number | Title | Status | Sprint | Date recorded |
| --- | --- | --- | --- | --- |
| [0001](0001-use-bicep-for-infrastructure.md) | Use Bicep for infrastructure | Accepted | 1 | 2026-12-22 |
| [0002](0002-core-and-disposable-lab-layers.md) | Split infrastructure into a long-lived core and a disposable lab | Accepted | 1 | 2026-12-22 |
| [0003](0003-collect-with-ama-and-a-dcr-allowlist.md) | Collect with the Azure Monitor Agent and a DCR allowlist | Accepted | 1 | 2026-12-22 |
| [0004](0004-self-configuring-lab-with-pinned-downloads.md) | Make the lab configure itself, with pinned and verified downloads | Accepted | 1 | 2026-12-22 |

Date recorded is the day the ADR was written.

## Rules

- One decision per ADR. Number them in order: `NNNN-short-title.md`.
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
