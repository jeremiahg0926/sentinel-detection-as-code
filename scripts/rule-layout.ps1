#Requires -Version 7.4
<#
.SYNOPSIS
    Helpers for test-rule-layout.ps1: check where rule files live and what they are
    called.

.DESCRIPTION
    Dot-source this file; do not run it directly. Loading it only defines constants
    and functions: it reads no files, writes no files and prints nothing, so the
    Pester tests can dot-source it safely.

    The layout check does not convert anything and does not run the JSON Schema;
    that is the converter's job. It checks:

      1. (path)     only .gitkeep and *.yaml (exactly lowercase) under the rules folder
      2. (path)     a rule file sits exactly one folder deep: <Path>/<tactic>/<file>.yaml
      3. (folder)   the folder is one of the tactic folders derived from the schema
      4. (filename) <TechniqueID>-<slug>.yaml
      5. relevantTechniques contains the filename's TechniqueID (exact match)
      6. tactics    the folder matches the FIRST tactic
      7. id         is not the all-zero placeholder GUID

    Rule errors are never thrown. Functions return problem objects (File, Field,
    Message) and leave printing and exit codes to the entry script.

    This file dot-sources rule-converter.ps1 to reuse its YAML reader
    (Read-DacRuleFile), New-DacProblem and Get-DacRelativePath, so both scripts agree
    on what a readable rule file is. The ConvertFrom-Yaml command and the YamlDotNet
    types come from the powershell-yaml module, which the entry script checks for
    and imports.

    StrictMode and ErrorActionPreference are set by the entry script, not here.
#>

. (Join-Path $PSScriptRoot 'rule-converter.ps1')

# ---------- Constants ----------

# <TechniqueID>-<slug>.yaml. Slug: lowercase letters, digits, single hyphens, no
# leading or trailing hyphen. \A and \z so a trailing newline does not match.
# Always used through [regex]::Match, which is case-sensitive (unlike -match).
$DacLayoutFilenamePattern = '\A(T[0-9]{4}(?:\.[0-9]{3})?)-([a-z0-9]+(?:-[a-z0-9]+)*)\.yaml\z'

# Placeholder id used by tests/fixtures and the skeleton in docs/rule-format.md.
# A real rule must have its own GUID.
$DacPlaceholderRuleId = '00000000-0000-0000-0000-000000000000'

$DacLayoutKeepFileName = '.gitkeep'
$DacLayoutRuleExtension = '.yaml'

# ---------- Tactic folders ----------

function ConvertTo-DacTacticFolder {
    <#
    .SYNOPSIS
        Turns an ARM tactic name into its folder name.

    .DESCRIPTION
        Puts a hyphen before every capital letter except the first, then lowercases.

    .EXAMPLE
        ConvertTo-DacTacticFolder -Tactic 'CommandAndControl'   # command-and-control
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Tactic
    )

    return ($Tactic -creplace '(?<!^)([A-Z])', '-$1').ToLowerInvariant()
}

function Get-DacTacticFolder {
    <#
    .SYNOPSIS
        Reads the tactics enum from the rule schema and returns folder -> tactic.

    .DESCRIPTION
        Returns an OrderedDictionary with ordinal (case-sensitive) keys, in schema
        order, for example 'credential-access' -> 'CredentialAccess'. Throws if two
        tactics would give the same folder, or if the schema has no tactics enum:
        both mean the schema itself is broken.

    .EXAMPLE
        $folders = Get-DacTacticFolder -SchemaPath 'schemas/detection-rule.schema.json'
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)] [string] $SchemaPath
    )

    $schema = Get-Content -LiteralPath $SchemaPath -Raw -ErrorAction Stop | ConvertFrom-Json
    $tactics = @($schema.properties.tactics.items.enum)
    if ($tactics.Count -eq 0) {
        throw "No tactics enum found in $SchemaPath (properties.tactics.items.enum)."
    }

    $folders = [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::Ordinal)
    foreach ($tactic in $tactics) {
        $folder = ConvertTo-DacTacticFolder -Tactic $tactic
        if ($folders.Contains($folder)) {
            throw "Tactics '$($folders[$folder])' and '$tactic' both map to folder '$folder'."
        }
        $folders.Add($folder, [string]$tactic)
    }
    # The leading comma stops PowerShell enumerating the dictionary on return.
    return , $folders
}

# ---------- Checks ----------

function Test-DacRuleContentLayout {
    <#
    .SYNOPSIS
        Rules 5 to 7: checks relevantTechniques, tactics and id against the file's
        name and folder.

    .DESCRIPTION
        TechniqueId is $null when the filename did not match the pattern; rule 5 is
        then skipped (the filename problem is already reported). Folder is $null
        when the file has no valid tactic folder (wrong depth, or a folder that
        failed rule 3); rule 6 is then skipped. A field that is missing or the wrong
        type gives one problem naming that field. Wrap the call in @().
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Rule,
        [Parameter(Mandatory)] [string] $File,
        [Parameter(Mandatory)] [AllowNull()] [AllowEmptyString()] [string] $TechniqueId,
        [Parameter(Mandatory)] [AllowNull()] [AllowEmptyString()] [string] $Folder,
        [Parameter(Mandatory)] [string] $RootLabel,
        [Parameter(Mandatory)] [System.Collections.Specialized.OrderedDictionary] $TacticFolder
    )

    $problems = [System.Collections.Generic.List[object]]::new()

    # Read fields by plain assignment. "$x = if (...) { $Rule['tactics'] }" would send
    # the value through the pipeline, which unrolls a one-item list into a string.
    $techniques = $null
    $tactics = $null
    $id = $null
    if ($Rule.Contains('relevantTechniques')) { $techniques = $Rule['relevantTechniques'] }
    if ($Rule.Contains('tactics')) { $tactics = $Rule['tactics'] }
    if ($Rule.Contains('id')) { $id = $Rule['id'] }

    # 5. relevantTechniques must contain the filename's TechniqueID.
    if (-not [string]::IsNullOrEmpty($TechniqueId)) {
        if ($techniques -isnot [System.Collections.IList]) {
            $problems.Add((New-DacProblem -File $File -Field 'relevantTechniques' `
                        -Message "missing or not a list; cannot check that it contains '$TechniqueId' from the filename."))
        }
        elseif (-not (@($techniques) -ccontains $TechniqueId)) {
            $problems.Add((New-DacProblem -File $File -Field 'relevantTechniques' `
                        -Message "does not contain '$TechniqueId' from the filename (exact match; a parent or sub-technique does not count)."))
        }
    }

    # 6. The folder must match the FIRST tactic.
    if (-not [string]::IsNullOrEmpty($Folder)) {
        if ($tactics -isnot [System.Collections.IList] -or $tactics.Count -eq 0) {
            $problems.Add((New-DacProblem -File $File -Field 'tactics' `
                        -Message 'missing, empty or not a list; cannot check the tactic folder.'))
        }
        else {
            $first = $tactics[0]
            $expected = if ($first -is [string]) { ConvertTo-DacTacticFolder -Tactic $first } else { $null }
            if ($null -eq $expected -or -not $TacticFolder.Contains($expected) -or $TacticFolder[$expected] -cne $first) {
                $problems.Add((New-DacProblem -File $File -Field 'tactics' `
                            -Message "first tactic '$first' is not a known tactic; cannot check the tactic folder."))
            }
            elseif ($expected -cne $Folder) {
                $problems.Add((New-DacProblem -File $File -Field 'tactics' `
                            -Message "first tactic is '$first', so the file belongs in $RootLabel/$expected/, not $RootLabel/$Folder/."))
            }
        }
    }

    # 7. id must not be the placeholder.
    if ($id -isnot [string]) {
        $problems.Add((New-DacProblem -File $File -Field 'id' `
                    -Message 'missing or not a string; cannot check for the placeholder id.'))
    }
    elseif ($id -ieq $DacPlaceholderRuleId) {
        $problems.Add((New-DacProblem -File $File -Field 'id' `
                    -Message "is the all-zero placeholder GUID, which is for test fixtures only. Generate one with [guid]::NewGuid()."))
    }

    return $problems.ToArray()
}

function Test-DacLayoutFile {
    <#
    .SYNOPSIS
        Runs every layout rule for one file under the rules folder.

    .DESCRIPTION
        Returns problems in rule order, or nothing. .gitkeep returns nothing. A file
        that is not *.yaml gets only the (path) extension problem: it is not a rule
        file, so the other rules do not apply. A file at the wrong depth still gets
        the filename, technique and id checks, but not the folder checks. If the YAML
        cannot be read, one (yaml) problem replaces rules 5 to 7. Wrap the call in @().

    .PARAMETER Root
        Full path of the rules folder (the -Path of the entry script).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $Root,
        [Parameter(Mandatory)] [string] $RepoRoot,
        [Parameter(Mandatory)] [System.Collections.Specialized.OrderedDictionary] $TacticFolder
    )

    $name = [System.IO.Path]::GetFileName($Path)
    if ($name -ceq $DacLayoutKeepFileName) {
        return
    }

    $file = Get-DacRelativePath -Path $Path -RepoRoot $RepoRoot
    $rootLabel = Get-DacRelativePath -Path $Root -RepoRoot $RepoRoot
    $problems = [System.Collections.Generic.List[object]]::new()

    # 1. Extension: exactly lowercase .yaml.
    if (-not $name.EndsWith($DacLayoutRuleExtension, [System.StringComparison]::Ordinal)) {
        $problems.Add((New-DacProblem -File $file -Field '(path)' `
                    -Message "only .gitkeep and *.yaml rule files (lowercase extension) are allowed under $rootLabel/."))
        return $problems.ToArray()
    }

    # 2. Depth: <Root>/<tactic-folder>/<file>.yaml
    $segments = ([System.IO.Path]::GetRelativePath($Root, $Path)) -split '[\\/]'
    $folder = $null
    if ($segments.Count -ne 2) {
        $where = if ($segments.Count -lt 2) { "directly in $rootLabel/" } else { 'nested too deep' }
        $problems.Add((New-DacProblem -File $file -Field '(path)' `
                    -Message "rule file is $where; it must be one folder deep: $rootLabel/<tactic-folder>/<file>.yaml."))
    }
    else {
        # 3. Known tactic folder, case-sensitive.
        $candidate = $segments[0]
        if ($TacticFolder.Contains($candidate)) {
            $folder = $candidate
        }
        else {
            $caseMatch = @($TacticFolder.Keys | Where-Object { $_ -ieq $candidate })
            $message = if ($caseMatch.Count -gt 0) {
                "'$candidate' must be lowercase; rename the folder to '$($caseMatch[0])'."
            }
            else {
                "'$candidate' is not a known tactic folder. Allowed: $(@($TacticFolder.Keys) -join ', ')."
            }
            $problems.Add((New-DacProblem -File $file -Field '(folder)' -Message $message))
        }
    }

    # 4. Filename.
    $techniqueId = $null
    $match = [regex]::Match($name, $DacLayoutFilenamePattern)
    if ($match.Success) {
        $techniqueId = $match.Groups[1].Value
    }
    else {
        $problems.Add((New-DacProblem -File $file -Field '(filename)' `
                    -Message "'$name' must be <TechniqueID>-<slug>.yaml, e.g. T1059.001-encoded-powershell.yaml (slug: lowercase letters, digits and single hyphens)."))
    }

    # Read the YAML for rules 5 to 7. Never skip silently.
    $read = Read-DacRuleFile -Path $Path -File $file
    if (@($read.Problems).Count -gt 0 -or $read.Rule -isnot [System.Collections.IDictionary]) {
        $problems.Add((New-DacProblem -File $file -Field '(yaml)' `
                    -Message 'could not read rule; the converter reports the details.'))
        return $problems.ToArray()
    }

    foreach ($problem in @(Test-DacRuleContentLayout -Rule $read.Rule -File $file -TechniqueId $techniqueId `
                -Folder $folder -RootLabel $rootLabel -TacticFolder $TacticFolder)) {
        $problems.Add($problem)
    }
    return $problems.ToArray()
}

function Invoke-DacLayoutCheck {
    <#
    .SYNOPSIS
        Checks every file under a rules folder.

    .DESCRIPTION
        Lists all files, hidden ones included, and tests their names itself rather
        than using -Filter, which behaves differently on Windows and Linux. Files are
        checked in ordinal path order and every problem in every file is returned.

        Returns [pscustomobject] with FileCount (files other than .gitkeep) and
        Problems (always an array).

    .EXAMPLE
        $result = Invoke-DacLayoutCheck -Path $rulesFolder -RepoRoot $repoRoot -SchemaPath $schema
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $RepoRoot,
        [Parameter(Mandatory)] [string] $SchemaPath
    )

    $root = (Resolve-Path -LiteralPath $Path).ProviderPath.TrimEnd('\', '/')
    $tacticFolder = Get-DacTacticFolder -SchemaPath $SchemaPath

    $files = [string[]]@(Get-ChildItem -LiteralPath $root -Recurse -File -Force | ForEach-Object FullName)
    [System.Array]::Sort($files, [System.StringComparer]::Ordinal)

    $fileCount = 0
    $problems = [System.Collections.Generic.List[object]]::new()
    foreach ($item in $files) {
        if ([System.IO.Path]::GetFileName($item) -cne $DacLayoutKeepFileName) {
            $fileCount++
        }
        foreach ($problem in @(Test-DacLayoutFile -Path $item -Root $root -RepoRoot $RepoRoot -TacticFolder $tacticFolder)) {
            $problems.Add($problem)
        }
    }

    return [pscustomobject]@{
        FileCount = $fileCount
        Problems  = $problems.ToArray()
    }
}
