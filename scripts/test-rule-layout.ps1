#Requires -Version 7.4

<#
.SYNOPSIS
    Checks where detection rule files live and what they are called.

.DESCRIPTION
    A repo-layout check for rule files under detections/. It does not convert
    anything and does not run the JSON Schema; convert-to-arm.ps1 does that.

    Rules (the field shown in each problem line is in brackets):
      1. [(path)]             only .gitkeep and *.yaml (lowercase extension) are allowed
      2. [(path)]             rule files sit one folder deep: <Path>/<tactic-folder>/<file>.yaml
      3. [(folder)]           the folder is a known tactic folder (from the schema's tactics enum)
      4. [(filename)]         <TechniqueID>-<slug>.yaml
      5. [relevantTechniques] contains the filename's TechniqueID exactly
      6. [tactics]            the folder matches the rule's first tactic
      7. [id]                 is not the all-zero placeholder GUID
    A file whose YAML cannot be read gets one [(yaml)] problem; the converter
    reports the details.

    Every problem in every file is printed as "<file>: <field>: <message>", followed
    by "N problem(s) found.", and the script exits 1. With no problems it prints
    "Layout OK: N rule file(s) checked." and exits 0. With no rule files (only
    .gitkeep, or an empty folder) it says so and exits 0.

    In GitHub Actions (GITHUB_ACTIONS is 'true') each problem line is also followed
    by a GitHub ::error annotation on the file.

    Needs PowerShell 7.4 or later and the powershell-yaml module. The script does not
    install anything. The work is done by helpers in rule-layout.ps1.

.PARAMETER Path
    The rules folder. Defaults to the repo's detections folder.

.PARAMETER SchemaPath
    JSON Schema for rule files; the tactic folders are derived from its tactics
    enum. Defaults to schemas/detection-rule.schema.json.

.EXAMPLE
    ./scripts/test-rule-layout.ps1
    Checks every file under detections/.
#>
[CmdletBinding()]
param(
    [string] $Path = (Join-Path (Split-Path -Parent $PSScriptRoot) 'detections'),

    [string] $SchemaPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'schemas' 'detection-rule.schema.json')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'rule-layout.ps1')

$repoRoot = Split-Path -Parent $PSScriptRoot

# ---------- Prerequisites ----------
if (-not (Get-Module -ListAvailable -Name 'powershell-yaml')) {
    $Host.UI.WriteErrorLine('The powershell-yaml module is required but was not found. Install it with: Install-Module powershell-yaml -Scope CurrentUser')
    exit 1
}
Import-Module powershell-yaml

if (-not (Test-Path -LiteralPath $SchemaPath -PathType Leaf)) {
    $Host.UI.WriteErrorLine("Schema file not found: $SchemaPath")
    exit 1
}
$schemaFullPath = (Resolve-Path -LiteralPath $SchemaPath).ProviderPath

if (-not (Test-Path -LiteralPath $Path)) {
    $Host.UI.WriteErrorLine("Path not found: $Path")
    exit 1
}
if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
    $Host.UI.WriteErrorLine("Path is not a folder: $Path")
    exit 1
}
$pathFullPath = (Resolve-Path -LiteralPath $Path).ProviderPath

# ---------- Check ----------
$result = Invoke-DacLayoutCheck -Path $pathFullPath -RepoRoot $repoRoot -SchemaPath $schemaFullPath

if ($result.FileCount -eq 0) {
    Write-Host "No rule files found under $(Get-DacRelativePath -Path $pathFullPath -RepoRoot $repoRoot)"
    exit 0
}

# ---------- Report ----------
# Problems stay objects until here. Write-DacProblemReport prints the plain lines,
# plus GitHub error annotations when running in GitHub Actions.
$problems = @($result.Problems)
if ($problems.Count -gt 0) {
    Write-DacProblemReport -Problems $problems -Tool layout -GitHubAnnotations:($env:GITHUB_ACTIONS -eq 'true')
    Write-Host "$($problems.Count) problem(s) found."
    exit 1
}

Write-Host "Layout OK: $($result.FileCount) rule file(s) checked."
exit 0
