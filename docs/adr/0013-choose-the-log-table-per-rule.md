# 0013. Choose the log table per rule

- Status: Accepted. Decided in Sprint 2 (December 2026); recorded retrospectively
  on 2026-12-22.

## Context

The rules read two Windows logs: Sysmon and the Security log. Today the Azure
Monitor Agent ships both through the DCR's `Microsoft-Event` stream (0003), so
both land in the `Event` table. Sentinel also has a `SecurityEvent` table for
Security log events. Routing Security events there is planned in #23.

## Decision

Each rule queries the table for its log source:

- **Sysmon rules query `Event`**, filtered on
  `EventLog == "Microsoft-Windows-Sysmon/Operational"`. The T1059.001 rule
  does this and parses the fields it needs out of `EventData`.
- **Security log rules query `SecurityEvent`**. The T1136.001 rule (event
  4720) and the T1070.001 rule (event 1102) do this, and use columns such as
  `TargetDomainName` and `EventSourceName` directly.

`SecurityEvent` has ready-made columns for Security events. In `Event`, the
same details have to be parsed out of the event's XML (`EventData` for 4720,
`UserData` for 1102). Sysmon events stay in `Event`, so the PowerShell rule
accepts XML parsing in return for Sysmon's richer process detail.

## Consequences

### Positive

- The Security log rules are written against the table they will use once
  #23 is done, so they should not need a rewrite.
- Sysmon rules need no routing change: Sysmon events already go to `Event`
  (0003).

### Negative

- Until #23 is done, Security events land in `Event`, so the T1136.001 and
  T1070.001 rules would match nothing. They cannot be attack-tested until
  then.
- The KQL check does not check table names (0010), so CI would not catch a
  rule that queries the wrong table.
- There are two query styles to maintain. `Event` rules must parse fields out
  of the event XML; `SecurityEvent` rules get them as columns.
- Every new rule must check two things: that its event is collected (0003),
  and which table it lands in.
- The T1059.001 rule's `EventLog` filter value has not been checked against
  real data. If it is wrong, the rule matches nothing and CI does not notice.
  I will check it in the Sprint 3 attack test (#1).
