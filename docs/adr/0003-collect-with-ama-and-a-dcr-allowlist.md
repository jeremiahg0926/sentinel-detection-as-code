# 0003. Collect with the Azure Monitor Agent and a DCR allowlist

- Status: Accepted. Decided in Sprint 1 (November 2026); recorded retrospectively
  on 2026-12-22.

## Context

Detections need Windows events from the lab VM in the workspace. A Windows
host writes far more events than the rules use, and Log Analytics charges per
GB ingested. The project runs on a student credit. Microsoft Sentinel also has
a 31-day free trial that starts when it is turned on, and that window should
cover attack testing, not setup.

## Decision

Ship events with the Azure Monitor Agent (AMA), linked to one data collection
rule, `dcr-dac-windows`, in the core layer. The DCR collects only what is
listed (`infra/core/main.bicep`):

- **Sysmon**: every event in `Microsoft-Windows-Sysmon/Operational`. The
  sysmon-modular config on the VM decides what Sysmon logs (see 0004).
- **Security**: event IDs 4688, 4720, 4732, 4698 and 1102.
- **Security**: event 4624 only where `LogonType` is 10 (RDP), not every logon.
- **System**: event 7045 (service installed).

Everything goes to the `Microsoft-Event` stream in the workspace.

The workspace `law-dac-core` is capped:

- daily ingestion cap of 1 GB (`dailyCapGb`);
- retention of 30 days;
- local authentication disabled (`disableLocalAuth: true`), so access goes
  through Entra ID only.

Sentinel stays off (`enableSentinel = false` in `main.bicepparam`) until rules
are ready to test, so the 31-day trial is not spent on setup.

## Consequences

### Positive

- Ingestion stays small. Measured: a few MB per hour while the lab runs, about
  8 MB in the busiest hour (a fresh rebuild), most of it Sysmon. That is well
  under the 1 GB daily cap.
- The DCR is code. What is collected is reviewed in a pull request like any
  other change.
- The daily cap limits the cost of a mistake, such as a noisy config or a
  runaway test.
- Turning Sentinel on is a one-line parameter change, made when the trial
  will be used.

### Negative

- Anything not on the list is invisible. Every new rule must first check that
  its event is in the DCR. Example: clearing the System log writes System
  event 104, which is not collected, so the T1070.001 rule covers only the
  Security log (1102). Issue #52 tracks this.
- Adding an event means changing core and redeploying it, not just merging
  a rule.
- When the cap is hit, ingestion stops until the daily reset. A test run on
  that day would produce no evidence.
- Security events arrive in the `Event` table through `Microsoft-Event`, not
  in `SecurityEvent`. Routing them to `SecurityEvent` is planned in #23, before 
  rules that query SecurityEvent can match anything.
- 30 days of retention means evidence must be captured (screenshots, sample
  events in `tests/`) soon after each test.
- Until Sentinel is on, rules can be checked for syntax in CI but cannot run
  as analytics rules.
