# Detection rule format

Each detection rule is a YAML file at
`detections/<tactic-folder>/<TechniqueID>-<slug>.yaml` (see the
[layout checks](#what-the-schema-does-not-check)), one rule per file. The format
is defined by [`schemas/detection-rule.schema.json`](../schemas/detection-rule.schema.json),
and VS Code checks rule files against it as you type (Red Hat YAML extension,
wired up in [`.vscode/settings.json`](../.vscode/settings.json)). CI checks
every PR against the same schema, and checks each rule's KQL syntax: see
[`.github/workflows/validate.yml`](../.github/workflows/validate.yml).

Each file becomes one `Microsoft.SecurityInsights/alertRules` resource with
kind `Scheduled`. Unknown keys are rejected at every level.

## Field reference

Durations use the short form `<number><unit>`, where the number has no leading
zero and the unit is `m`, `h` or `d` (pattern `^[1-9][0-9]*[mhd]$`), for
example `5m`, `1h`, `1d`.

| Field | Required | Type and allowed values | Default if omitted | ARM property | Notes |
| --- | --- | --- | --- | --- | --- |
| `id` | Yes | string, GUID (pattern `^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`) | none (required) | resource name | Never change it. See [Rule IDs](#rule-ids). |
| `name` | Yes | string, at least 1 character | none (required) | `properties.displayName` | Name shown in Sentinel. |
| `description` | Yes | string, at least 1 character | none (required) | `properties.description` | What the rule detects and why it matters. |
| `severity` | Yes | `High`, `Medium`, `Low`, `Informational` | none (required) | `properties.severity` | |
| `queryFrequency` | Yes | duration | none (required) | `properties.queryFrequency` | How often the query runs. Converted to ISO 8601. Must be `5m` to `14d`. |
| `queryPeriod` | Yes | duration | none (required) | `properties.queryPeriod` | How far back each run looks. Converted to ISO 8601. Must be `5m` to `14d`, and at least `queryFrequency`. |
| `triggerOperator` | Yes | `gt`, `lt`, `eq`, `ne` | none (required) | `properties.triggerOperator` | Converted to `GreaterThan`, `LessThan`, `Equal`, `NotEqual`. |
| `triggerThreshold` | Yes | integer, 0 or more | none (required) | `properties.triggerThreshold` | Compared with the query's result count using `triggerOperator`. |
| `tactics` | Yes | array of at least 1 unique value: `Reconnaissance`, `ResourceDevelopment`, `InitialAccess`, `Execution`, `Persistence`, `PrivilegeEscalation`, `DefenseEvasion`, `CredentialAccess`, `Discovery`, `LateralMovement`, `Collection`, `Exfiltration`, `CommandAndControl`, `Impact` | none (required) | `properties.tactics` | ARM spelling, no spaces. |
| `relevantTechniques` | Yes | array of at least 1 unique string, pattern `^T[0-9]{4}(\.[0-9]{3})?$` (e.g. `T1059`, `T1059.001`) | none (required) | `properties.techniques` | Parent IDs only: the converter removes the sub-technique suffix and duplicates, keeping first-seen order. Sub-techniques stay in the YAML. See [API version](#api-version). |
| `query` | Yes | string, at least 1 character | none (required) | `properties.query` | The KQL query. Use `query: \|`. |
| `entityMappings` | Yes | array of 1 to 10 mapping objects | none (required) | `properties.entityMappings` | At most 10 mappings. |
| `entityMappings[].entityType` | Yes, in each mapping | `Account`, `Host`, `IP`, `Process`, `File`, `FileHash`, `RegistryKey`, `RegistryValue`, `URL`, `DNS` | none (required) | `entityMappings[].entityType` | |
| `entityMappings[].fieldMappings` | Yes, in each mapping | array of 1 to 3 objects | none (required) | `entityMappings[].fieldMappings` | At most 3 field mappings per entity mapping. |
| `entityMappings[].fieldMappings[].identifier` | Yes, in each field mapping | string, at least 1 character | none (required) | `fieldMappings[].identifier` | Entity identifier, such as `FullName` or `HostName`. Not checked by the schema; the converter checks it against an allowlist for the `entityType` (case-sensitive, best effort; the deploy is the final check). |
| `entityMappings[].fieldMappings[].columnName` | Yes, in each field mapping | string, at least 1 character | none (required) | `fieldMappings[].columnName` | Query output column that supplies the value. |
| `enabled` | No | boolean | `true` | `properties.enabled` | Whether the rule is active after deployment. |
| `version` | No | string, `MAJOR.MINOR.PATCH` (pattern `^[0-9]+\.[0-9]+\.[0-9]+$`) | none | not sent to ARM | Project metadata only. |
| `suppressionEnabled` | No | boolean | `false` | `properties.suppressionEnabled` | If `true`, `suppressionDuration` is required. |
| `suppressionDuration` | No (see Notes) | duration | `5h` | `properties.suppressionDuration` | Required when `suppressionEnabled` is `true`. Converted to ISO 8601. Has no effect while `suppressionEnabled` is false, but is always sent to ARM (default `5h`). Must be at most `24h`. |
| `incidentConfiguration` | No | object | none | `properties.incidentConfiguration` | If omitted, the converter applies the defaults of the fields below. |
| `incidentConfiguration.createIncident` | No | boolean | `true` | `incidentConfiguration.createIncident` | Whether alerts create incidents. |
| `incidentConfiguration.groupingConfiguration` | No | object | none | `incidentConfiguration.groupingConfiguration` | How related alerts are grouped into one incident. |
| `incidentConfiguration.groupingConfiguration.enabled` | No | boolean | `false` | `groupingConfiguration.enabled` | Whether alert grouping is on. |
| `incidentConfiguration.groupingConfiguration.reopenClosedIncident` | No | boolean | `false` | `groupingConfiguration.reopenClosedIncident` | Whether a matching alert reopens a closed incident. Not available when Sentinel is onboarded to the Defender portal, so keep it `false`. |
| `incidentConfiguration.groupingConfiguration.lookbackDuration` | No | duration | `5h` | `groupingConfiguration.lookbackDuration` | Time window for grouping. Converted to ISO 8601. Has no effect while grouping is off, but is always sent to ARM (default `5h`). No range check (see below). |
| `incidentConfiguration.groupingConfiguration.matchingMethod` | No | `AllEntities`, `AnyAlert`, `Selected` | `AllEntities` | `groupingConfiguration.matchingMethod` | If `Selected`, `groupByEntities` needs at least one entry. |
| `incidentConfiguration.groupingConfiguration.groupByEntities` | No (see Notes) | array of unique values from the `entityType` list above | none | `groupingConfiguration.groupByEntities` | Required, with at least 1 entry, when `matchingMethod` is `Selected`. |

The defaults are applied by the converter (issue #21), not by the schema, so every generated ARM template contains a complete, explicit configuration.

## What the converter changes

- **Durations** go from the short form to ISO 8601: `5m` becomes `PT5M`, `1h`
  becomes `PT1H`, `1d` becomes `P1D`. The number is kept as written, not
  normalised: `60m` stays `PT60M`. This applies to `queryFrequency`,
  `queryPeriod`, `suppressionDuration` and
  `incidentConfiguration.groupingConfiguration.lookbackDuration`.
- **`triggerOperator`** goes from `gt`, `lt`, `eq`, `ne` to `GreaterThan`,
  `LessThan`, `Equal`, `NotEqual`.
- **`name`** becomes `properties.displayName`.
- **`id`** becomes the ARM resource name.
- **`version`** is not sent to ARM.
- **`relevantTechniques`** is reduced to parent IDs for ARM `techniques`: the
  sub-technique suffix is removed (`T1059.001` becomes `T1059`), duplicates are
  removed, and first-seen order is kept. Sub-techniques stay in the YAML only.
  See [API version](#api-version).
- **Defaults** are applied when a key is absent. The converter checks whether
  the key is there, not its value, so `enabled: false` and
  `triggerThreshold: 0` are kept. The 8 defaults:
  - `enabled`: `true`
  - `suppressionEnabled`: `false`
  - `suppressionDuration`: `5h`
  - `incidentConfiguration.createIncident`: `true`
  - `incidentConfiguration.groupingConfiguration.enabled`: `false`
  - `incidentConfiguration.groupingConfiguration.reopenClosedIncident`: `false`
  - `incidentConfiguration.groupingConfiguration.lookbackDuration`: `5h`
  - `incidentConfiguration.groupingConfiguration.matchingMethod`: `AllEntities`
- **`incidentConfiguration`** is always written in full, with
  `createIncident` and all four `groupingConfiguration` fields, even if the YAML
  leaves it out. `groupByEntities` is written only when the YAML has it.
- **ARM escaping**: ARM reads a string that starts with `[` and ends with `]` as
  a template expression. The converter adds one extra `[` to the start of any
  such string from the YAML (`[Test]` becomes `[[Test]`), and ARM removes it at
  deploy time, so the value arrives as written.

### API version

Templates pin the stable `Microsoft.SecurityInsights/alertRules` API version
`2025-09-01`. That version has no `subTechniques` property (it exists only in
preview versions), so the converter sends parent technique IDs only. Changing
the API version means changing the techniques mapping too. This decision is
recorded in
[ADR 0011](adr/0011-use-the-stable-sentinel-api-with-parent-techniques.md).

## Rules that depend on other fields

The schema enforces these with `if`/`then`:

- If `suppressionEnabled` is `true`, `suppressionDuration` is required.
- If `incidentConfiguration.groupingConfiguration.matchingMethod` is
  `Selected`, `groupByEntities` is required and must have at least one entry.

## What the schema does not check

Three scripts check these. The converter (`convert-to-arm.ps1`) runs the rule
checks and file checks below: its rule checks run only once a file passes the
schema, and its file checks run on every file. The layout check
(`test-rule-layout.ps1`) runs the layout checks: where each rule file lives and
what it is called. The KQL check (`test-rule-kql.ps1`) parses each rule's
`query`; the schema only checks that it is a non-empty string. See
[Running the KQL check](#running-the-kql-check).

Rule checks (converter):

- `queryFrequency` and `queryPeriod` must each be between `5m` and `14d`, and
  `queryPeriod` must be at least `queryFrequency`. The schema only checks the
  format, so `999d` passes the schema.
- `suppressionDuration` must be at most `24h` whenever it is present, even
  while `suppressionEnabled` is false.
- At most 10 entity mappings, and at most 3 field mappings in each. The schema
  checks these too; the converter checks them again as a second line of defence.
- Each `identifier` must be in the converter's allowlist for its `entityType`
  (for example, `HostName` with `Host`). The match is case-sensitive, so
  `hostname` fails. The list is best effort, taken from the Sentinel entities
  reference, so a rule that passes can still fail at deploy time; the deploy is
  the final check.
- Each `groupByEntities` value must be an `entityType` mapped in the same rule's
  `entityMappings`.

File checks (converter):

- Rule IDs must be unique across all files converted together, ignoring case.
- Output file names (`<file base name>.json`) must be unique across all files
  converted together, ignoring case, so two `rule.yaml` files in different
  folders clash.
- Rule files must use the `.yaml` extension. A `.yml` file found in a searched
  folder is an error, not skipped. (A file named directly with `-Path` is read
  whatever its extension.)
- A file must hold exactly one YAML document. A leading `---` is fine; a second
  document, or a file with only comments, is an error.
- Duplicate keys are rejected, at any level.
- Empty files, and files with only whitespace, are rejected.

Layout checks (layout check), with the field each problem is reported under:

1. **`(path)`**: under `detections/`, the only files allowed are `.gitkeep`
   (anywhere) and `*.yaml` with the extension in lowercase. `.yml`, `.YAML`,
   `.Yaml`, `.json`, `.md`, files with no extension and hidden files are all
   errors. Names are compared case-sensitively on every OS. A file that is not
   `*.yaml` gets only this problem; the other checks don't apply to it.
2. **`(path)`**: a rule file sits exactly one folder deep:
   `detections/<tactic-folder>/<file>.yaml`. A rule directly in `detections/`,
   or nested deeper, is an error.
3. **`(folder)`**: the folder must be one of the 14 tactic folders. They are
   derived from the schema's `tactics` enum by putting a hyphen before each
   capital letter after the first and lowercasing: `Execution` → `execution`,
   `CredentialAccess` → `credential-access`, `CommandAndControl` →
   `command-and-control`. The match is case-sensitive, so `Execution/` is an
   error, and the message gives the right name.
4. **`(filename)`**: the name must match
   `^(T[0-9]{4}(\.[0-9]{3})?)-([a-z0-9]+(-[a-z0-9]+)*)\.yaml$`, for example
   `T1059.001-encoded-powershell.yaml`. The slug uses lowercase letters, digits
   and single hyphens, with no leading, trailing or double hyphens.
5. **`relevantTechniques`**: must contain the TechniqueID from the filename,
   exactly. A `T1059.001-...` file needs `T1059.001` in the list (`T1059` alone
   doesn't count), and a `T1059-...` file needs `T1059`. Skipped when the
   filename fails check 4.
6. **`tactics`**: the folder must be the one derived from the **first**
   tactic in the list. Matching a later tactic is still an error; the message
   says which folder the file belongs in. Skipped when the file fails check 2
   or 3, so one misplaced file isn't reported twice.
7. **`id`**: must not be the all-zero GUID
   `00000000-0000-0000-0000-000000000000` (test fixtures only), compared
   ignoring case.

For checks 5 to 7 the layout check reads the YAML with the converter's reader.
A file it can't read or parse (including an empty file, a duplicate key or more
than one document) gets one **`(yaml)`** problem, `could not read rule; the
converter reports the details.`, and checks 5 to 7 are not run on it. Checks 1 to 4
still are. If `tactics`, `relevantTechniques` or `id` is missing or the wrong
type, that field gets one problem saying it can't be checked. The layout check
does not run the JSON Schema; the converter does.

`lookbackDuration` has no range check. Microsoft documents no range for it, so
the converter has nothing to check against; Sentinel rejects a bad value at
deploy time.

## Rule IDs

Generate the ID once, when you create the rule:

```powershell
[guid]::NewGuid()
```

Never change it afterwards. The ID becomes the ARM resource name, so changing
it deploys a duplicate rule instead of updating the existing one.

## YAML tips

- Indent with spaces only. YAML does not allow tabs.
- Use a literal block, `query: |`, for KQL. It keeps line breaks exactly as
  written.
- Use a folded block, `description: >-`, for long text. It joins lines with
  spaces and drops the final newline.
- Quote strings that YAML could read as another type, and values that start
  with special characters such as `*` or `&`. With the YAML module used here
  (`powershell-yaml`), unquoted `true` and `false` become booleans, while
  `yes`, `no`, `on` and `off` stay strings. Quoting strings that look like
  another type is still good practice.

## Skeleton rule

Every required field, with placeholder values. Replace the all-zero `id` with a
new GUID; the layout check rejects the all-zero `id` under `detections/`.

```yaml
id: 00000000-0000-0000-0000-000000000000
name: Rule name
description: >-
  What the rule detects and why it matters.
severity: Medium
queryFrequency: 5m
queryPeriod: 5m
triggerOperator: gt
triggerThreshold: 0
tactics:
  - Execution
relevantTechniques:
  - T1059.001
query: |
  // your KQL here
entityMappings:
  - entityType: Host
    fieldMappings:
      - identifier: HostName
        columnName: Computer
```

A complete example that validates against the schema lives at
`tests/fixtures/valid-rule.yaml`.

## Running the converter

The converter needs PowerShell 7.4 or later and the `powershell-yaml` module.
It does not install anything itself:

```powershell
Install-Module powershell-yaml -Scope CurrentUser
```

Run the examples below from the repo root.

Convert every rule under `detections/` into `build/rules/`:

```powershell
./scripts/convert-to-arm.ps1
```

Convert one file, or write somewhere else:

```powershell
./scripts/convert-to-arm.ps1 -Path tests/fixtures/valid-rule.yaml
./scripts/convert-to-arm.ps1 -Path detections/execution -OutputPath build/other
```

`-Path` takes files and folders; folders are searched recursively for `.yaml`
files. Each rule is written to `<OutputPath>/<file base name>.json`, and the
output folder is created if it is missing.

Exit codes and output:

- **0**: every rule file was converted, or no rule files were found (so CI
  stays green before any rules exist).
- **1**: any problem, or a `-Path` that doesn't exist (prints `Path not
  found`). Each problem prints as `<file>: <field>: <message>`, for
  example `detections/execution/x.yaml: queryPeriod: ...`. The field is a
  dotted path, or `(file)`, `(yaml)` or `(schema)`.

It is all or nothing: if any file has a problem, no files are written. Files
already in the output folder are never deleted, so a rule you remove leaves its
old template behind until you delete it.

### Tests

```powershell
Invoke-Pester -Path scripts/rule-converter.Tests.ps1 -Output Detailed
```

`tests/fixtures/valid-rule.expected.json` is the golden file: the exact
expected output for `tests/fixtures/valid-rule.yaml`, compared byte for byte.
If you change the converter's output on purpose, regenerate it and review the
diff in the PR:

```powershell
./scripts/convert-to-arm.ps1 -Path tests/fixtures/valid-rule.yaml
Copy-Item build/rules/valid-rule.json tests/fixtures/valid-rule.expected.json
```

## Running the layout check

The layout check runs the [layout checks](#what-the-schema-does-not-check) on
every file under `detections/`. Like the converter, it needs PowerShell 7.4 or
later and the `powershell-yaml` module. Run it from the repo root:

```powershell
./scripts/test-rule-layout.ps1
```

`-Path` (a folder, default `detections`) and `-SchemaPath` (default
`schemas/detection-rule.schema.json`) can be changed. The tactic folders come
from the schema's `tactics` enum.

Exit codes and output:

- **0**: `Layout OK: N rule file(s) checked.`, or `No rule files found under
  detections` when the folder is empty or holds only `.gitkeep`.
- **1**: any problem, or a `-Path` that doesn't exist (`Path not found:
  <path>`) or isn't a folder. Every problem in every file is printed, one per
  line as `<file>: <field>: <message>`, with the file as a repo-relative path
  using forward slashes. A final line gives the count.

Example:

```text
detections/execution/T1059.001-encoded-powershell.yaml: relevantTechniques: does not contain 'T1059.001' from the filename (exact match; a parent or sub-technique does not count).
detections/execution/T1059.001-encoded-powershell.yaml: tactics: first tactic is 'Persistence', so the file belongs in detections/persistence/, not detections/execution/.
detections/execution/T1059.001-encoded-powershell.yaml: id: is the all-zero placeholder GUID, which is for test fixtures only. Generate one with [guid]::NewGuid().
detections/execution/T1059.001-encoded_ps.yml: (path): only .gitkeep and *.yaml rule files (lowercase extension) are allowed under detections/.
detections/misc/T1059.001-encoded-powershell.yaml: (folder): 'misc' is not a known tactic folder. Allowed: reconnaissance, resource-development, initial-access, execution, persistence, privilege-escalation, defense-evasion, credential-access, discovery, lateral-movement, collection, exfiltration, command-and-control, impact.
5 problem(s) found.
```

### Tests

```powershell
Invoke-Pester -Path scripts/rule-layout.Tests.ps1 -Output Detailed
```

The tests build small `detections/` trees in Pester's `TestDrive` and never
touch the real folder.

## Running the KQL check

The KQL check parses each rule's `query` with Microsoft's KQL parser
(`Kusto.Language`, from the `Microsoft.Azure.Kusto.Language` NuGet package). It
needs PowerShell 7.4 or later and the `powershell-yaml` module. Run the commands
from the repo root.

Install the parser once (and again after a version bump):

```powershell
./scripts/install-kusto-language.ps1
```

It downloads the pinned package from nuget.org, checks the package's SHA-256
before opening it, copies out only `lib/net6.0/Kusto.Language.dll`, checks that
file's SHA-256 too, and puts it at
`build/tools/kusto-language/<version>/Kusto.Language.dll` (`build/` is
git-ignored). If the DLL is already there with the right hash it says so and
does nothing. If it is there with the wrong hash it is deleted and installed
again. On Windows that fails while another PowerShell session has the DLL
loaded; close the other PowerShell windows and rerun. Installing does not need
`powershell-yaml`.

Then run the check:

```powershell
./scripts/test-rule-kql.ps1
```

`-Path` takes files and folders, default `detections`. The parser is loaded
first, and its SHA-256 checked, before any rule file is looked at, so a missing
or wrong parser fails the check even when there are no rules.

What it catches, one problem per rule at most, checked in this order:

1. `query` missing, empty, whitespace only, or not a string.
2. A management command such as `.show tables` instead of a query.
3. Syntax errors: unbalanced brackets, an unknown operator such as `wheere`,
   a missing expression, an unclosed string.
4. A query that doesn't end with an expression: it ends with a `let`
   statement, or holds only comments. A trailing `;` or a trailing comment is
   fine.

What it doesn't catch: it checks syntax only and knows nothing about your
workspace, so it does not check table, column or function names, types, or
logic. `SecurityEvent | project NewProcesName` (misspelt column) passes, and so
does a query that is only a scalar such as `1 + 1`. Those are left to
Sentinel's own validation at deploy time and to the attack test.

Reading the line and column: they count from the first line of the query
itself, not from the top of the YAML file. Line 1 is the first line under
`query: |`, and column 1 is its first character after the indentation. Only the
first error (by position) is shown; if there are more, the message ends with
`, and N more`. Later errors are often knock-on effects of the first, so fix it
and rerun.

Exit codes and output:

- **0**: `KQL OK: N rule file(s) checked.`, or `No rule files found under
  detections`.
- **1**: any problem; the parser missing, wrong or not loadable (the message
  says what to run); the `powershell-yaml` module missing; or a `-Path` that
  doesn't exist. Every problem in every file is printed as `<file>: <field>:
  <message>`, then a count. Query problems use the field `query`. A file that
  can't be read or parsed gets the same `(file)` or `(yaml)` problem as in the
  converter.

Example:

```text
detections/execution/T1059.001-encoded-powershell.yaml: query: line 2, column 3: Query operator expected. (KS176), and 1 more
detections/execution/T1059.003-cmd-spawn.yaml: query: query does not end with an expression that returns results (its last statement is a let statement)
2 problem(s) found.
```

Folders are searched for `*.yaml`, as in the converter. A file named directly
with `-Path` is checked whatever its extension. `.yml` files in a folder are
not reported here; the converter and the layout check do that.

### Updating the parser

The version and its two hashes live together in the constants block at the top
of `scripts/rule-kql.ps1`: `$DacKustoPackageVersion`, `$DacKustoPackageSha256`
(the `.nupkg`) and `$DacKustoDllSha256` (`lib/net6.0/Kusto.Language.dll` inside
it). Nothing else repeats them: the workflow only runs the install script, and
the install path is built from the version. To move to a new version by hand:

1. Download the new `.nupkg` from
   `https://api.nuget.org/v3-flatcontainer/microsoft.azure.kusto.language/<version>/microsoft.azure.kusto.language.<version>.nupkg`.
2. Compare it with the hash nuget.org publishes: find the version's catalog
   entry through the V3 service index (`https://api.nuget.org/v3/index.json`,
   then `RegistrationsBaseUrl`, then the version's `catalogEntry`). Its
   `packageHash` is base64 and `packageHashAlgorithm` is `SHA512`. Compute the
   file's SHA-512, convert it to base64 and check they are equal. Stop if they
   differ.
3. Unpack it and check that `lib/net6.0/Kusto.Language.dll` still exists. On
   Windows, run `Get-AuthenticodeSignature` on it: the status must be `Valid`
   and the signer `O=Microsoft Corporation`. Stop if not.
4. Only then put the new version, the `.nupkg` SHA-256 and the DLL SHA-256 in
   `rule-kql.ps1`, and change all three together.
5. Run `./scripts/install-kusto-language.ps1` and the tests below. Error
   messages, codes or positions can change between parser versions, so tests
   that pin an exact message may need updating; check that each change makes
   sense before accepting it.

### Tests

Install the parser first. The tests that need the parser fail with a message
telling you to install it; they are never skipped.

```powershell
./scripts/install-kusto-language.ps1
Invoke-Pester -Path scripts/rule-kql.Tests.ps1 -Output Detailed
```

The queries the tests use are in `tests/fixtures/kql/`. The installer tests
never touch the network; they build small fake packages in `TestDrive`. The end
to end tests run the check in child processes on rules built from
`tests/fixtures/valid-rule.yaml`. The tests load the parser into the Pester
session, so on Windows the DLL stays locked until that PowerShell window is
closed.

## In GitHub Actions

When `GITHUB_ACTIONS` is `true`, all three scripts also print each problem as a
GitHub error annotation, so it shows on the file in the PR's "Files changed"
tab. The scripts don't track line numbers in the file yet, so every annotation
is placed on line 1 of the file. A KQL problem gives its line and column inside
the query in the message instead. For a new rule file, line 1 is always in the diff, so
the note shows inline. For an edited file where line 1 isn't part of the diff,
the note may only appear in the workflow run summary and the Checks tab.
GitHub shows at most 10 annotations per step, so the log is the full list.
Outside GitHub Actions the output is unchanged.
