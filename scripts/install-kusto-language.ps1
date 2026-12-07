#Requires -Version 7.4

<#
.SYNOPSIS
    Installs the pinned Kusto.Language parser DLL used by the KQL syntax check.

.DESCRIPTION
    Puts lib/net6.0/Kusto.Language.dll from the Microsoft.Azure.Kusto.Language
    package at build/tools/kusto-language/<version>/Kusto.Language.dll. The version
    and the expected SHA-256 of both the package and the DLL are pinned in
    rule-kql.ps1.

      - Already installed with the right hash: says so and exits 0. No network.
      - Missing, or present with the wrong hash: downloads the package from
        nuget.org over HTTPS, checks the package hash before opening it, copies out
        only that one DLL, checks its hash, then moves it into place. Exits 0.
        A DLL with the wrong hash is deleted before the download.
      - Any failure: prints the reason (with expected and actual hash where
        relevant) and exits 1. No new DLL is left at the install path.

    The DLL is never loaded here. build/ is git-ignored.

    Needs PowerShell 7.4 or later. The work is done by helpers in rule-kql.ps1.

.EXAMPLE
    ./scripts/install-kusto-language.ps1
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'rule-kql.ps1')

$repoRoot = Split-Path -Parent $PSScriptRoot

# ---------- Install ----------
$result = Install-DacKustoLanguage -RepoRoot $repoRoot

# ---------- Report ----------
foreach ($message in $result.Messages) {
    Write-Host $message
}

if ($result.Status -eq 'Failed') {
    $Host.UI.WriteErrorLine($result.Error)
    exit 1
}
exit 0
