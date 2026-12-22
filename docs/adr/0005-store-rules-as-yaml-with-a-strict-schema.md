# 0005. Store rules as YAML with a strict schema

- Status: Accepted. Decided in Sprint 2 (November 2026); recorded retrospectively
  on 2026-12-22.

## Context

Each detection rule must become one Sentinel scheduled analytics rule: a
`Microsoft.SecurityInsights/alertRules` resource with kind `Scheduled`. A rule
is a KQL query of many lines plus settings such as severity, schedule, tactics
and entity mappings. I want to review each rule in a pull request as one
readable file, and catch mistakes before anything is deployed.

A misspelt key is a quiet failure. If `enabld: false` were simply ignored, the
default (`true`) would apply, and a rule I meant to switch off would be
deployed switched on.

## Decision

Store one rule per YAML file under `detections/` (the folder layout is in
0008). The field names follow the rule YAML in Microsoft's Azure-Sentinel
GitHub repository, such as `queryFrequency`, `triggerOperator`,
`relevantTechniques` and `entityMappings`. Four optional fields are not in
that repo's query style guide: `enabled`, `suppressionEnabled`,
`suppressionDuration` and `incidentConfiguration`. Their names come from the
Sentinel API. Durations use a short form such as `5m`, `1h` or `1d`.

The format is defined by `schemas/detection-rule.schema.json` (JSON Schema
draft-07). Unknown keys are rejected at every level
(`additionalProperties: false`). The schema is the source of truth.
`docs/rule-format.md` describes it, and if the two disagree, the schema wins
and I fix the doc.

The schema checks required fields, allowed values, formats and maximum
counts. Duration ranges, entity identifier names and defaults are handled by
the converter (see 0007).

## Consequences

### Positive

- The KQL sits in a literal block (`query: |`), so line breaks are kept and a
  change to the query reads as a normal diff.
- A misspelt or unknown key fails validation instead of being ignored.
- VS Code checks rule files against the same schema as I type (Red Hat YAML
  extension, wired up in `.vscode/settings.json`). CI uses the same file.

### Negative

- A rule that follows the community style guide always needs editing, because
  my schema rejects `kind` and `requiredDataConnectors`. It also rejects
  `customDetails`, `alertDetailsOverride` and `eventGroupingSettings`.
- The rules for a valid file live in two places. The schema checks the
  duration format, but the converter checks the range, so `999d` passes the
  schema and fails later. To know every requirement, I have to read both.
- `docs/rule-format.md` is written by hand and can drift from the schema.
  Nothing checks that they agree.
- Schema validation uses `Test-Json`, which changed schema libraries in
  PowerShell 7.4, so the scripts need 7.4 or later.
- YAML has its own traps: tabs are not allowed, and wrong indentation can
  change the structure.
- The format has no `eventGroupingSettings`, so a rule can't choose between
  one alert per run and one alert per result (#53).
