# Journal

A learning log: three sentences per sprint review (one each for Did, Learned, and Confused by).

<!--
Entry format:

## YYYY-MM-DD: Sprint N
**Did:**
**Learned:**
**Confused by / open questions:**
-->

## 2026-10-29: Sprint 0
**Did:** 
- Scoped the project as 15 MITRE ATT&CK techniques across 7 tactics
and built the backlog as GitHub issues with sprint milestones. Created the
repo and scaffold, and protected `main` with a ruleset so every change goes
through a pull request.
**Learned:** 
- Pushing to an empty repo makes the first branch the default. My scaffold
  branch became the main line, so I renamed it to `main`.
- `git` works on my local repo; `gh` talks to GitHub (issues, PRs, labels).
- PowerShell 5.1 is built into Windows; CI runs PowerShell 7. 5.1 defaults
  to UTF-16 output, which can break YAML/JSON files.
- Using a GitHub environment in the deploy workflow would change what GitHub
  presents to Azure during sign-in, so the federated credential has to match.

**Confused by / open questions:**
- How Bicep, the data collection rule, and the Azure Monitor Agent fit
  together. Sprint 1 should answer this.
- How OIDC proves GitHub's identity to Azure without a stored secret.

## 2026-11-08: Sprint 1
**Did:**
- Built the infrastructure in Bicep in two layers: `core` (Log Analytics
  workspace, data collection rule, Sentinel switched off until Sprint 3) and
  `lab` (a disposable Windows Server VM deployed as a deployment stack). The
  lab sets itself up on deploy: a Run Command installs Sysmon, sets the audit
  policy and installs Atomic Red Team, all pinned and hash-checked.
  `lab-up` / `lab-down` rebuild it from nothing in about 5.5 minutes and tear
  it down in about 7 without touching core.

**Learned:**
- The Azure Monitor Agent only listens to event logs that exist when it
  starts. Sysmon installed after the agent sent nothing until a reboot. I
  fixed it by ordering (setup runs before the agent is installed) and proved
  it by rebuilding the lab from scratch.
- To prove a fix, recreate the conditions that broke it. Updating the
  existing VM couldn't test the ordering; only a fresh rebuild could. My KQL
  filtered on time because the old VM had the same name.
- Pin and verify anything downloaded: a release tag and SHA-256 for the
  Sysmon config, a signature check for the Sysmon binary, exact module
  versions and a commit hash for Atomic Red Team. Upstream moved under me
  once (sysmon-modular), and the pins made it obvious.
- Atomic Red Team needs a Defender exclusion, and adding one is itself an
  attacker technique (T1562.001, event 5007), so it's baseline in my lab and
  a future detection.
- An unchanged Run Command doesn't run again on redeploy; it only re-runs
  when the script changes. I measured this; the docs don't say.
- Unit-test the guardrails, integration-test the Azure parts: 36 Pester
  tests on the helpers, real deploys and deletes for the rest.

**Confused by / open questions:**
- Answered from Sprint 0: Bicep deploys the DCR and the agent, the DCR says
  which events to collect, the agent ships them to the workspace, and the
  order they start in matters.
- PowerShell surprises: `(& $block).Count` fails under StrictMode when there
  are no results (fix: `@(& $block).Count`), and passing `$null` to a .NET
  `[string]` parameter turns it into an empty string, which left my admin
  password in the session after a `-WhatIf` run until a test caught it.
- Still open: how OIDC proves GitHub's identity to Azure (Sprint 3), and how
  to route Security events into the `SecurityEvent` table once Sentinel is
  on (#23).

## 2026-12-22: Sprint 2

**Did**

- Settled the rule format: strict YAML, checked by one JSON Schema in both
  VS Code and CI.
- Built a converter from YAML to ARM templates. It reports every problem at
  once and writes nothing if any rule is bad.
- Built two more checks: repo layout, and KQL syntax using Microsoft's parser.
- Put all of it in `validate.yml` and made it a required check. Proved it with
  throwaway PRs: broken rules went red and couldn't be merged.
- Wrote the first three rules: T1059.001, T1136.001 and T1070.001. None has
  run on real data yet.
- Wrote 13 ADRs covering Sprints 1 and 2.

**Learned**

- A test I've never seen fail proves nothing. I broke the code on purpose and
  predicted which tests would go red before running them.
- A check that silently skips something is worse than no check, because it
  looks like a pass.
- Correct syntax isn't correct meaning. The KQL check passed a query that
  filtered on a column I had already removed with `project`.
- A filter that misfires should cause noise, not silence. That's why the
  T1136.001 rule cuts the host name to 15 characters before comparing.
- If `queryPeriod` is shorter than `queryFrequency`, some events are never
  looked at.
- Suppression pauses a rule and can miss a repeat attack. Grouping keeps every
  alert and puts them in one incident.
- ATT&CK changes. MITRE replaced T1070.001 while Sentinel still used the old
  tactic, so I chose one version and wrote down why.

**Confused by**

- JSON Schema `if`/`then`: a missing field passes the `if` unless `required`
  is inside it.
- My error annotations didn't show up in the PR. With no line number, GitHub
  put them on line 0. Setting `line=1` fixed it.
- GitHub started no run at all for one PR. An empty commit started it. I still
  don't know why.

**Open questions**

- How does OIDC prove GitHub's identity to Azure? (#24)
- Will the columns I assumed match real data: `EventLog`, `Computer`, and
  `Account` for event 1102? (#1, #2, #3)
- Can events that arrive late fall between two hourly runs? (#53)
- What should happen to a deployed rule when I delete its file? (#25)

## 2026-12-29: Sprint 3, turning Sentinel on (#23)

**Did**

- Turned on Sentinel through Bicep and connected the workspace to the Defender
  portal.
- Sent Security events to `SecurityEvent` and kept Sysmon in `Event`.
- Created a test user (4720) and cleared the Security log (1102) on the lab VM,
  then found both events in `SecurityEvent`.

**Cost notes**

- The 31-day trial started 2026-12-29, so it should end around 2027-01-28. I
  calculated that date; I could not find it in the portal.
- The first 10 GB/day is free during the trial.
- This test session, including a lab rebuild, ingested about 6.9 MB: 6.66 MB in
  `Event` and 0.21 MB in `SecurityEvent`.

**Learned**

- The Defender portal does not accept my personal Microsoft account. I made a
  separate admin user in my own directory for it.
- New subscriptions may need `Microsoft.SecurityInsights` and
  `Microsoft.OperationsManagement` registered. Mine did not have them.
- `Computer` holds the short name (`vm-dac-lab`), and it matches
  `TargetDomainName` for 4720.
- For 1102, `Account` and `SubjectUserName` are empty. The name is in the
  `EventData` XML, so the T1070.001 rule needs a fix (#3).

## 2026-12-30: Sprint 3, OIDC sign-in (#24)

**Did**

- Created an Entra app, `gh-dac-deploy`, for GitHub Actions to sign in to Azure
  with no stored credentials.
- Gave it one role, Microsoft Sentinel Contributor, on `rg-dac-core` only.
- Created the GitHub environment `production`, limited to `main`, and made Azure
  trust that environment.
- Wrote a manual sign-in test, the setup steps
  ([oidc-setup.md](oidc-setup.md)) and
  [ADR 0014](adr/0014-scope-oidc-trust-to-a-production-environment.md).

**Learned**

- Answered from Sprint 0, how OIDC proves GitHub's identity to Azure: GitHub
  signs a short-lived token with a private key that only GitHub has, and Azure
  checks the signature with GitHub's public key. Azure then checks that the
  token's issuer, subject and audience match the trust I set up. If they do, it
  returns a temporary access token, so there is no password to store.
- New GitHub repos have an immutable subject format, with the owner and repo IDs
  next to the names. Microsoft's example still shows names only. Azure accepts a
  wrong subject when I create the credential; it only fails at sign-in.
- GitHub does not mask variables in logs, and this repo's logs are public. So I
  stored the three Azure IDs as environment secrets, although they are not
  credentials.

**Open questions**

- Does the sign-in work? I have not tested it. The test runs after this PR
  merges.
- Is the role enough to deploy a rule? The first deploy will show it (#25).
