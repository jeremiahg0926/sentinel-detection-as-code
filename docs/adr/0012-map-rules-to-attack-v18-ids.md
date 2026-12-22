# 0012. Map rules to ATT&CK v18 IDs

- Status: Accepted. Decided in Sprint 2 (December 2026); recorded retrospectively
  on 2026-12-22.

## Context

Each rule lists MITRE ATT&CK tactics and techniques, and the tactic decides
the rule's folder (0008). ATT&CK v19 (2026-04-28) split Defense Evasion into
Stealth (TA0005) and Defense Impairment (TA0112), and replaced T1070.001 with
T1685.005. The current release is v20 (2026-10-13). On 2026-12-22, T1059.001
and T1136.001 were still current.

The tactic list in the Sentinel API version I use (2025-09-01, see 0011) still
has `DefenseEvasion` and has neither new tactic. I found no documented
validation of technique IDs, so I don't know whether Sentinel would accept
T1685.

## Decision

Keep every rule on ATT&CK v18 IDs, for both tactics and techniques, until
Sentinel supports the v19+ tactics. The schema's `tactics` list uses the ARM
tactic names and includes `DefenseEvasion`. The T1070.001 rule keeps
`DefenseEvasion`, `T1070` and `T1070.001`, and stays in
`detections/defense-evasion/`.

Re-checking these mappings is tracked in #57.

## Consequences

### Positive

- Each rule's tactic and technique come from the same ATT&CK version.
- The tactics are ones the Sentinel API lists.

### Negative

- The T1070.001 rule uses a technique ID that current ATT&CK has replaced.
  Anyone who checks it against the current release will see an old ID.
- When I move to v19+ IDs, the rule's file name and folder change too,
  because the layout check ties them to the technique and the first tactic
  (0008). The `id` must stay the same (0006).
- I don't know when Sentinel will add the new tactics, so I can't plan the
  move. I have to remember to re-check (#57).
- This also affects rules I haven't written yet. T1562.001, planned in #8,
  was merged into T1685 in v19, so I must check each new technique before
  writing its rule (#57).

## Alternatives

Use the v19+ IDs now: T1685.005 instead of T1070.001. Sentinel has no Stealth
or Defense Impairment tactic, so the rule would pair a v19 technique with the
v18 tactic `DefenseEvasion`, which is inconsistent. I also don't know whether
Sentinel would accept T1685.
