# 0008. Check repo layout in a separate script

- Status: Accepted. Decided in Sprint 2 (December 2026); recorded retrospectively
  on 2026-12-22.

## Context

Some checks are about the repo, not the rule: which folder a rule file is in,
what it is called, and whether it still has a placeholder `id`. The converter
(0007) does not only run on `detections/`. Its tests run it on
`tests/fixtures/`, and the fixtures use the all-zero GUID
`00000000-0000-0000-0000-000000000000` on purpose. The converter must accept
that GUID, but a real rule under `detections/` must not have it.

## Decision

Put the layout rules in their own script, `scripts/test-rule-layout.ps1`, with
its helpers in `scripts/rule-layout.ps1`. It checks every file under
`detections/`:

- only `.gitkeep` and `*.yaml` files (lowercase extension) are allowed;
- a rule file sits exactly one folder deep, in a tactic folder derived from
  the schema's `tactics` list;
- the file name is `<TechniqueID>-<slug>.yaml`;
- `relevantTechniques` contains the file name's TechniqueID exactly;
- the folder matches the rule's first tactic;
- the `id` is not the all-zero GUID.

The layout check reuses the converter's YAML reader, so both agree on what a
readable rule file is. It does not run the JSON Schema; the converter does.
It runs as its own step in CI (see 0009).

## Consequences

### Positive

- The converter stays a tool that turns any rule file into a template. It has
  no rules about where a file lives.
- Test fixtures can keep the all-zero GUID, and a copied skeleton with that
  GUID is still caught under `detections/`.
- The tactic folders come from the schema, so the list of tactics exists in
  one place.

### Negative

- There are now three scripts that check rules: layout, converter and KQL
  (0010). Anything that gates rules must run all three. The planned deploy
  workflow must run them itself, not trust that the pull request passed (#25).
- A file whose YAML cannot be read is reported three times: the layout check
  gives one `(yaml)` problem that points to the converter, and the converter
  and the KQL check both give the details.
- The folder must match the first tactic in the list, so a rule with several
  tactics is filed under only one, and changing the first tactic means moving
  the file.
- The layout check depends on the converter's reader and on the schema file.
  A change to either can change what the layout check reports.
- The placeholder check only covers the folder the layout check is pointed
  at. A rule kept anywhere else is not checked.
