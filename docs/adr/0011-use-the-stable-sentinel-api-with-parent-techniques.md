# 0011. Use the stable Sentinel API with parent techniques

- Status: Accepted. Decided in Sprint 2 (December 2026); recorded retrospectively
  on 2026-12-22.

## Context

Every template the converter writes must name an API version for
`Microsoft.SecurityInsights/alertRules`. The rules list sub-technique IDs such
as `T1059.001` in `relevantTechniques`, because that is the level they detect.

When I decided (2026-12-05), the latest preview version was
`2025-10-01-preview`. The `subTechniques` property exists in the preview API
but not in the stable `2025-09-01`, and sub-technique IDs are rejected in
`techniques`.

## Decision

Pin the stable API version `2025-09-01` in the converter
(`$DacAlertRuleApiVersion` in `scripts/rule-converter.ps1`).

The converter sends parent technique IDs only to ARM `techniques`. It removes
the sub-technique suffix (`T1059.001` becomes `T1059`), removes duplicates and
keeps first-seen order. Sub-techniques stay in the YAML, where the file name
and the layout check (0008) use them. Changing the API version means changing
this mapping too.

## Consequences

### Positive

- Preview versions can change or be withdrawn, so a stable version is a safer
  base for templates I redeploy over time.
- No sub-technique ID is sent where the stable API rejects it.
- The YAML keeps the full detail, so nothing is lost if a later stable version
  adds `subTechniques`.

### Negative

- Sentinel will only know the parent technique. Two rules for different
  sub-techniques of the same parent will look the same there.
- None of this has run against Sentinel yet. Sentinel is not enabled and no
  rule has been deployed (#25), so "accepted by the stable API" is expected,
  not tested.
- I have to watch for a stable version with `subTechniques` myself. No issue
  tracks it; I will check for one when I re-check the mappings in #57.

## Alternatives

Pin `2025-10-01-preview` and send sub-techniques in `subTechniques`. I
preferred a stable API contract to one extra field.
