# 0006. Use a fixed GUID as the rule resource name

- Status: Accepted. Decided in Sprint 2 (November 2026); recorded retrospectively
  on 2026-12-22.

## Context

ARM identifies a resource by its type, name and scope, not by name alone. The
type and scope of a rule stay the same, so if a rule's resource name changed
between deployments, ARM would create a second rule instead of updating the
first one. The name therefore has to stay the same for the life of the rule,
even when I rename the file, move it, or change the rule's display name.

## Decision

Every rule file has an `id`: a GUID I generate once with `[guid]::NewGuid()`
when I create the rule, and never change. The schema requires it and checks
its format. The converter uses it as the ARM resource name of the alert rule.
The name shown in Sentinel comes from the separate `name` field, which can
change freely.

The converter rejects two files with the same `id` (case ignored) in one run.
The all-zero GUID is reserved for test fixtures (see 0008).

## Consequences

### Positive

- I can rename a rule, rename its file or move it to another folder without
  creating a new rule in Sentinel.
- The expected result is that a redeploy updates the same rule. No rule has
  been deployed yet (the deploy workflow is planned in #25), so this is
  expected behaviour, not something I have tested.
- The `id` does not depend on anything else in the file, so editing the query
  or the metadata never changes it.

### Negative

- Changing an `id` by mistake would create a duplicate rule and leave the old
  one deployed. Nothing in CI compares a file's `id` with its previous
  version.
- The duplicate check covers only the files converted together. An `id`
  reused from a deleted rule, or already used in the workspace, is not caught.
- Copying a rule file to start a new one also copies its `id`. The duplicate
  check catches this only because CI converts all of `detections/` at once.
- Deleting a rule file does not delete the deployed rule, and the converter
  never deletes old templates. How the planned deploy will handle deleted
  rules is still to be decided in #25.
- A GUID means nothing to a person. To go from a resource in Azure back to
  its file, I have to search the repo for the `id`.
