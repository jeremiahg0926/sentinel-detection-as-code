#Requires -Version 7.4

<#
.SYNOPSIS
    Checks the KQL query of every detection rule with the Kusto.Language parser.

.DESCRIPTION
    A syntax check for the query field of rule files under detections/. It does not
    check layout or the JSON Schema (test-rule-layout.ps1 and convert-to-arm.ps1 do
    that), and it does not know table or column names.

    Each query gets at most one problem, the first of:
      1. the query is missing, empty, or not a string
      2. it is a management command (such as .show tables), not a query
      3. it has a syntax error: the earliest one, as
         "line L, column C: <message> (<code>)", plus ", and N more" if there are
         others. Line and column count from the first line of the query, not the
         rule file.
      4. it does not end with an expression that returns results (for example it
         ends with a let statement, or holds only comments)
    A file that cannot be read, or whose YAML cannot be parsed, gets the same (file)
    or (yaml) problem as in the other checks.

    The parser is loaded first, before any rule file is looked at, so a missing or
    wrong parser fails the check even when there are no rules. It must have been
    installed with ./scripts/install-kusto-language.ps1, and its SHA-256 is checked
    before it is loaded.

    Every problem in every file is printed as "<file>: <field>: <message>", followed
    by "N problem(s) found.", and the script exits 1. With no problems it prints
    "KQL OK: N rule file(s) checked." and exits 0. With no rule files it says so and
    exits 0.

    In GitHub Actions (GITHUB_ACTIONS is 'true') each problem line is also followed
    by a GitHub ::error annotation on the file.

    Rule files are found as in the converter: folders are searched for *.yaml, and
    files passed by name are checked whatever their extension. *.yml files are not
    reported here; the layout check and the converter do that.

    Needs PowerShell 7.4 or later and the powershell-yaml module. The script does
    not install anything. The work is done by helpers in rule-kql.ps1.

.PARAMETER Path
    Rule files and/or folders. Defaults to the repo's detections folder.

.EXAMPLE
    ./scripts/test-rule-kql.ps1
    Checks every rule under detections/.
#>
[CmdletBinding()]
param(
    [string[]] $Path = @(Join-Path (Split-Path -Parent $PSScriptRoot) 'detections')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'rule-kql.ps1')

$repoRoot = Split-Path -Parent $PSScriptRoot

# ---------- Prerequisites ----------
if (-not (Get-Module -ListAvailable -Name 'powershell-yaml')) {
    $Host.UI.WriteErrorLine('The powershell-yaml module is required but was not found. Install it with: Install-Module powershell-yaml -Scope CurrentUser')
    exit 1
}
Import-Module powershell-yaml

# The parser is loaded before any rule file is looked at.
$parser = Import-DacKustoLanguage -RepoRoot $repoRoot
if (-not $parser.Loaded) {
    $Host.UI.WriteErrorLine($parser.Error)
    exit 1
}

$missing = @($Path | Where-Object { -not (Test-Path -LiteralPath $_) })
if ($missing.Count -gt 0) {
    foreach ($item in $missing) {
        $Host.UI.WriteErrorLine("Path not found: $item")
    }
    exit 1
}

# ---------- Find ----------
$ruleFiles = @(Find-DacRuleFile -Path $Path)
if ($ruleFiles.Count -eq 0) {
    $searched = @($Path | ForEach-Object {
            Get-DacRelativePath -Path (Resolve-Path -LiteralPath $_).ProviderPath -RepoRoot $repoRoot
        }) -join ', '
    Write-Host "No rule files found under $searched"
    exit 0
}

# ---------- Check ----------
$problems = @(foreach ($ruleFile in $ruleFiles) {
        $file = Get-DacRelativePath -Path $ruleFile -RepoRoot $repoRoot
        $read = Read-DacRuleFile -Path $ruleFile -File $file
        if ($read.Problems.Count -gt 0) {
            $read.Problems
            continue
        }
        $rule = $read.Rule
        if ($rule -isnot [System.Collections.IDictionary]) {
            New-DacProblem -File $file -Field 'query' -Message 'query is missing: the rule file is not a YAML mapping'
            continue
        }
        if (-not $rule.Contains('query')) {
            New-DacProblem -File $file -Field 'query' -Message 'query is missing'
            continue
        }
        Test-DacKqlQuery -Query $rule['query'] -File $file
    })

# ---------- Report ----------
if ($problems.Count -gt 0) {
    Write-DacProblemReport -Problems $problems -Tool kql -GitHubAnnotations:($env:GITHUB_ACTIONS -eq 'true')
    Write-Host "$($problems.Count) problem(s) found."
    exit 1
}

Write-Host "KQL OK: $($ruleFiles.Count) rule file(s) checked."
exit 0
