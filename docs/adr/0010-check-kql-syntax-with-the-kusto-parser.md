# 0010. Check KQL syntax with the Kusto parser

- Status: Accepted. Decided in Sprint 2 (December 2026); recorded retrospectively
  on 2026-12-22.

## Context

The schema only checks that a rule's `query` is a non-empty string (0005). A
query with a syntax error would pass every other check, and I would find out
at deploy time at the earliest. Sentinel is not enabled yet and the deploy is
planned (#25), so without a separate check, nothing would catch it.

## Decision

`scripts/test-rule-kql.ps1` parses each rule's `query` with Microsoft's KQL
parser, `Kusto.Language`, from the `Microsoft.Azure.Kusto.Language` NuGet
package. I use the parser directly, not Microsoft's Sentinel wrapper around
it.

The parser is pinned to version 12.4.1 and hash-checked.
`scripts/install-kusto-language.ps1` downloads the package from nuget.org over
HTTPS and checks its SHA-256 before opening it. It copies out only
`lib/net6.0/Kusto.Language.dll` and checks that file's SHA-256 too. The KQL
check checks the DLL's hash again before loading it. The version and both
hashes live in one place, `scripts/rule-kql.ps1`. In the #46 spike I compared
the package with nuget.org's published hash and checked the DLL's Microsoft
signature.

The check is syntax only. It reports a missing query, a management command
instead of a query, syntax errors, and a query that does not end with an
expression. It runs as its own CI step (see 0009).

## Consequences

### Positive

- Syntax errors are caught in the pull request. In a throwaway pull request, a
  rule with an unclosed bracket failed only the KQL check, so it catches
  something the schema and the converter cannot.
- It needs no workspace and no Azure sign-in.
- A swapped or corrupted parser fails the hash check before it is loaded.

### Negative

- It cannot catch misspelt tables or columns, wrong types or wrong logic.
  `SecurityEvent | project NewProcesName` passes. Those are left to the
  planned deploy and attack tests, and I have not yet tested what Sentinel
  rejects. This also means CI cannot catch a rule that queries the wrong
  table (see 0013).
- A query that is only a scalar expression, such as `1 + 1`, passes.
- The parser reports where it gave up, which can be after the real mistake.
  Line and column count from the start of the query, not the file.
- The version is bumped by hand, through a manual process of several steps.
  Error messages can change between versions and break tests that pin them.
- On Windows, the DLL stays locked while a PowerShell session has it loaded.

## Alternatives

Microsoft also has a Sentinel wrapper around the parser,
`Microsoft.Azure.Sentinel.KustoServices`, which Microsoft's Azure-Sentinel
repository uses in its own pull request checks. It also checks table and
column names, but needs table schemas, custom function definitions and a skip
list. I only wanted a syntax check, so I used the parser directly. The cost is
that misspelt names are not caught.
