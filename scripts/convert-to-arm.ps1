#Requires -Version 7.4

<#
.SYNOPSIS
    Converts detection rule YAML files to ARM templates for Sentinel scheduled rules.

.DESCRIPTION
    Each rule file is read, parsed, checked against schemas/detection-rule.schema.json,
    checked against the limits ARM enforces, and turned into one ARM template with a
    single Microsoft.SecurityInsights/alertRules resource. The template takes the
    workspace name as a parameter, so it holds no environment-specific values.

    All or nothing: if any file has a problem, every problem is printed as
    "<file>: <field>: <message>", no files are written, and the script exits 1.
    Otherwise each rule is written to <OutputPath>/<rule base name>.json and the
    script exits 0. Existing files in the output folder are never deleted.

    In GitHub Actions (GITHUB_ACTIONS is 'true') each problem line is also followed
    by a GitHub ::error annotation on the file.

    Rule files must use the .yaml extension. A *.yml file found in a searched folder
    is reported as a problem rather than skipped.

    If no rule files are found (and no *.yml files), the script says so and exits 0,
    so CI stays green before any rules exist.

    Needs PowerShell 7.4 or later (Test-Json changed schema libraries in 7.4) and the
    powershell-yaml module. The script does not install anything.

    The work is done by helpers in rule-converter.ps1.

.PARAMETER Path
    Rule files and/or folders. Folders are searched recursively for *.yaml.
    Defaults to the repo's detections folder.

.PARAMETER OutputPath
    Folder for the generated templates. Created if missing. Defaults to build/rules
    in the repo, which keeps rule templates apart from other build output such as
    build/main.json.

.PARAMETER SchemaPath
    JSON Schema for rule files. Defaults to schemas/detection-rule.schema.json.

.EXAMPLE
    ./scripts/convert-to-arm.ps1
    Converts every rule under detections/ into build/rules/.

.EXAMPLE
    ./scripts/convert-to-arm.ps1 -Path tests/fixtures/valid-rule.yaml
    Converts one file into build/rules/valid-rule.json.
#>
[CmdletBinding()]
param(
    [string[]] $Path = @(Join-Path (Split-Path -Parent $PSScriptRoot) 'detections'),

    [string] $OutputPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'build' 'rules'),

    [string] $SchemaPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'schemas' 'detection-rule.schema.json')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'rule-converter.ps1')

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

$missing = @($Path | Where-Object { -not (Test-Path -LiteralPath $_) })
if ($missing.Count -gt 0) {
    foreach ($item in $missing) {
        $Host.UI.WriteErrorLine("Path not found: $item")
    }
    exit 1
}

# ---------- Find and convert ----------
$ruleFiles = @(Find-DacRuleFile -Path $Path)
$extensionProblems = @(Test-DacRuleFileExtension -Path $Path -RepoRoot $repoRoot)
if ($ruleFiles.Count -eq 0 -and $extensionProblems.Count -eq 0) {
    $searched = @($Path | ForEach-Object {
            Get-DacRelativePath -Path (Resolve-Path -LiteralPath $_).ProviderPath -RepoRoot $repoRoot
        }) -join ', '
    Write-Host "No rule files found under $searched"
    exit 0
}

$results = @(foreach ($ruleFile in $ruleFiles) {
        Convert-DacRuleFile -Path $ruleFile -RepoRoot $repoRoot -SchemaPath $schemaFullPath
    })

$problems = @(
    $extensionProblems
    foreach ($result in $results) { $result.Problems }
    Test-DacDuplicateRule -Result $results
)

# ---------- All or nothing ----------
if ($problems.Count -gt 0) {
    Write-DacProblemReport -Problems $problems -Tool converter -GitHubAnnotations:($env:GITHUB_ACTIONS -eq 'true')
    Write-Host "$($problems.Count) problem(s) found; no files written."
    exit 1
}

if (-not (Test-Path -LiteralPath $OutputPath -PathType Container)) {
    New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
}
$outputFullPath = (Resolve-Path -LiteralPath $OutputPath).ProviderPath

foreach ($result in $results) {
    $json = ConvertTo-DacTemplateJson -Template $result.Template
    Write-DacUtf8File -Path (Join-Path $outputFullPath $result.OutputName) -Content $json
}

$outputLabel = (Get-DacRelativePath -Path $outputFullPath -RepoRoot $repoRoot) + '/'
Write-Host "Converted $($results.Count) rule file(s) to $outputLabel"
exit 0
