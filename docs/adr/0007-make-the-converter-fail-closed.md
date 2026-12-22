# 0007. Make the converter fail closed

- Status: Accepted. Decided in Sprint 2 (December 2026); recorded retrospectively
  on 2026-12-22.

## Context

`scripts/convert-to-arm.ps1` turns each rule file into one ARM template. The
planned deploy workflow (#25) will deploy those templates. If the converter
wrote templates for the good rules and skipped the bad ones, a deploy could
ship only part of a change, and a pull request could look fine while a rule
was missing.

A converter that stops at the first error is also slow to use. Each fix needs
another run to find the next problem.

## Decision

The converter fails closed:

- **Report every problem at once.** Every check returns problem objects, and
  each problem prints as `<file>: <field>: <message>`.
- **All or nothing.** If any file has a problem, the converter writes no files
  and exits 1.
- **Same output every time.** Rule files are sorted (ordinal) before
  conversion. Templates are built from ordered dictionaries, so keys always
  appear in the same order. JSON is written with LF line endings, one trailing
  newline and UTF-8 without a BOM. Every default is written, even when the
  YAML leaves the key out.

A golden-file test compares the output for `tests/fixtures/valid-rule.yaml`
with `tests/fixtures/valid-rule.expected.json`, byte for byte. If no rule
files are found, the converter says so and exits 0.

## Consequences

### Positive

- One CI run shows every problem the converter can find in every file.
- A bad rule cannot lead to a partial set of templates, so it cannot make a
  later deploy ship half a change.
- A template changes only when its rule or the converter changes. The golden
  file makes any change to the converter's output visible in the pull request.

### Negative

- One bad rule blocks the output for every rule, even unrelated ones. Once the
  deploy exists, a broken rule would also block a fix to a different rule.
- "Every problem at once" has a limit. The range and identifier checks run
  only after a file passes the schema, so fixing schema errors can reveal new
  problems on the next run.
- Finding no rule files is not an error. The converter exits 0, so if every
  rule were removed or misplaced outside the folder, this step would still
  pass.
- The converter never deletes files in its output folder. A removed rule
  leaves its old template behind on my machine until I delete it. After a
  failed run, templates from an earlier run are still in the folder, so the
  exit code is what shows failure, not whether files exist. CI starts from a
  clean runner, so it is not affected.
- When I change the output on purpose, I must regenerate the golden file by
  hand and review the diff.
