#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
#Requires -Modules powershell-yaml
<#
    Pester 5 tests for rule-layout.ps1 and test-rule-layout.ps1.

    Every test builds its own small repo under $TestDrive (<tree>/detections/...),
    so nothing touches the real detections/ folder, and tests/fixtures is not used
    (its valid rule has the all-zero id on purpose). Unit tests pass the tree as
    RepoRoot, so problem File values are exactly 'detections/<folder>/<file>'.

    Problems are checked by exact Field and File. Message text is only checked
    where the rule itself says what the message must tell the user.

    These tests also run in GitHub Actions, so: every child run sets or clears
    GITHUB_ACTIONS explicitly (Invoke-LayoutScript), and all captured output is
    defanged by Protect-WorkflowCommand before any assertion, so a failing test can
    never print a line the runner would treat as a workflow command.

    Run: Invoke-Pester ./scripts/rule-layout.Tests.ps1 -Output Detailed
#>

BeforeAll {
    Set-StrictMode -Version Latest
    . (Join-Path $PSScriptRoot 'rule-layout.ps1')
    Import-Module powershell-yaml

    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:SchemaPath = Join-Path $RepoRoot 'schemas' 'detection-rule.schema.json'
    $script:EntryScript = Join-Path $PSScriptRoot 'test-rule-layout.ps1'
    $script:Pwsh = (Get-Process -Id $PID).Path
    $script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $script:ValidId = '3f2b6c1e-8d4a-4e7b-9c5d-1a2b3c4d5e6f'
    $script:ZeroId = '00000000-0000-0000-0000-000000000000'

    # A complete rule that passes the schema. Choose tactics, techniques and id;
    # -Omit drops top-level fields to test missing ones.
    function script:New-RuleText {
        param(
            [string] $Id = $ValidId,
            [string[]] $Tactics = @('Execution'),
            [string[]] $Techniques = @('T1059.001'),
            [string[]] $Omit = @()
        )
        $lines = [System.Collections.Generic.List[string]]::new()
        if ($Omit -notcontains 'id') { $lines.Add("id: $Id") }
        $lines.Add('name: Layout test rule')
        $lines.Add('description: A rule used by the layout tests.')
        $lines.Add('severity: Medium')
        $lines.Add('queryFrequency: 5m')
        $lines.Add('queryPeriod: 5m')
        $lines.Add('triggerOperator: gt')
        $lines.Add('triggerThreshold: 0')
        if ($Omit -notcontains 'tactics') {
            $lines.Add('tactics:')
            foreach ($t in $Tactics) { $lines.Add("  - $t") }
        }
        if ($Omit -notcontains 'relevantTechniques') {
            $lines.Add('relevantTechniques:')
            foreach ($t in $Techniques) { $lines.Add("  - $t") }
        }
        $lines.Add('query: |')
        $lines.Add('  SecurityEvent')
        $lines.Add('  | take 1')
        $lines.Add('entityMappings:')
        $lines.Add('  - entityType: Host')
        $lines.Add('    fieldMappings:')
        $lines.Add('      - identifier: HostName')
        $lines.Add('        columnName: Computer')
        ($lines -join "`n") + "`n"
    }

    # Writes a file under the current test's tree (relative to <tree>/detections).
    function script:Add-RuleFile([string] $RelativePath, [string] $Text = (New-RuleText)) {
        $path = Join-Path $Tree 'detections' $RelativePath
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
        [System.IO.File]::WriteAllText($path, $Text, $Utf8NoBom)
        $path
    }

    function script:Invoke-Check {
        Invoke-DacLayoutCheck -Path (Join-Path $Tree 'detections') -RepoRoot $Tree -SchemaPath $SchemaPath
    }

    # "File | Field" pairs, for readable -Because text and exact comparisons.
    function script:Format-Problem([object[]] $Problems) {
        @($Problems | ForEach-Object { "$($_.File) | $($_.Field)" }) -join "`n"
    }

    # Splits captured output into lines and defangs GitHub workflow commands: a line
    # starting with '::' (after any whitespace) gets '[cmd]' in front. The runner
    # turns any printed line that starts with '::' into a real command, and Pester
    # prints actual values when an assertion fails, so tests only ever see and
    # compare defanged text. The rewrite is one-to-one, so "no line starts with
    # [cmd]" means "no line started with '::'".
    function script:Protect-WorkflowCommand([AllowNull()] [object[]] $Text) {
        @($Text | ForEach-Object { [string]$_ -split '\r?\n' } | ForEach-Object { $_ -replace '\A(\s*)::', '$1[cmd]::' })
    }

    # Runs test-rule-layout.ps1 in a child pwsh; returns defanged output and exit code.
    # GITHUB_ACTIONS is always set for the child ($null unsets it), so results are the
    # same locally and on a GitHub runner, where the parent already has it 'true'.
    # The parent's value is restored afterwards.
    function script:Invoke-LayoutScript([string[]] $Arguments, [AllowNull()] $GitHubActions = $null) {
        $saved = [Environment]::GetEnvironmentVariable('GITHUB_ACTIONS')
        try {
            if ($null -eq $GitHubActions) {
                [Environment]::SetEnvironmentVariable('GITHUB_ACTIONS', [NullString]::Value)
            }
            else {
                [Environment]::SetEnvironmentVariable('GITHUB_ACTIONS', [string]$GitHubActions)
            }
            $raw = & $Pwsh -NoProfile -File $EntryScript @Arguments 2>&1 | Out-String
            $exitCode = $LASTEXITCODE
        }
        finally {
            if ($null -eq $saved) {
                [Environment]::SetEnvironmentVariable('GITHUB_ACTIONS', [NullString]::Value)
            }
            else {
                [Environment]::SetEnvironmentVariable('GITHUB_ACTIONS', $saved)
            }
        }
        $lines = Protect-WorkflowCommand $raw
        [pscustomobject]@{ Output = ($lines -join "`n"); Lines = $lines; ExitCode = $exitCode }
    }

    # A fresh tree for one test, with an empty detections/ folder. Called from each
    # Describe's BeforeEach (Pester 6 does not allow BeforeEach at the root).
    function script:Reset-Tree {
        $script:Tree = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path (Join-Path $Tree 'detections') -Force | Out-Null
    }
}

# ======================================================================
# 1. Tactic folders
# ======================================================================

Describe 'ConvertTo-DacTacticFolder' {
    It '<In> -> <Out>' -ForEach @(
        @{ In = 'Execution'; Out = 'execution' }
        @{ In = 'CredentialAccess'; Out = 'credential-access' }
        @{ In = 'CommandAndControl'; Out = 'command-and-control' }
    ) {
        ConvertTo-DacTacticFolder -Tactic $In | Should -BeExactly $Out
    }
}

Describe 'Get-DacTacticFolder' {
    BeforeEach { Reset-Tree }

    It 'derives all 14 folders from the schema enum, in schema order' {
        $enum = @((Get-Content -LiteralPath $SchemaPath -Raw | ConvertFrom-Json).properties.tactics.items.enum)
        $enum.Count | Should -Be 14
        $folders = Get-DacTacticFolder -SchemaPath $SchemaPath
        $folders.Count | Should -Be 14
        (@($folders.Values) -join ',') | Should -BeExactly ($enum -join ',')
        foreach ($tactic in $enum) {
            $folders[(ConvertTo-DacTacticFolder -Tactic $tactic)] | Should -BeExactly $tactic
        }
    }

    It 'gives 14 unique, lowercase folder names' {
        $keys = @((Get-DacTacticFolder -SchemaPath $SchemaPath).Keys)
        @($keys | Sort-Object -Unique -CaseSensitive).Count | Should -Be 14
        $keys | ForEach-Object { $_ | Should -MatchExactly '\A[a-z]+(-[a-z]+)*\z' }
    }

    It 'is case-sensitive: Execution is not a key' {
        $folders = Get-DacTacticFolder -SchemaPath $SchemaPath
        $folders.Contains('execution') | Should -BeTrue
        $folders.Contains('Execution') | Should -BeFalse
    }

    It 'reads whatever the schema says (no hardcoded list)' {
        $schema = Join-Path $Tree 'mini.schema.json'
        '{"properties":{"tactics":{"items":{"enum":["Execution","SomethingNew"]}}}}' | Set-Content -LiteralPath $schema
        (@((Get-DacTacticFolder -SchemaPath $schema).Keys) -join ',') | Should -BeExactly 'execution,something-new'
    }

    It 'throws when two tactics map to the same folder' {
        $schema = Join-Path $Tree 'clash.schema.json'
        '{"properties":{"tactics":{"items":{"enum":["CommandAndControl","commandAndControl"]}}}}' | Set-Content -LiteralPath $schema
        { Get-DacTacticFolder -SchemaPath $schema } | Should -Throw
    }
}

# ======================================================================
# 2. Layout check
# ======================================================================

Describe 'Invoke-DacLayoutCheck' {
    BeforeEach { Reset-Tree }

    Context 'valid layouts' {
        It 'the helper rule is valid for the converter too' {
            $path = Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml'
            $result = Convert-DacRuleFile -Path $path -RepoRoot $Tree -SchemaPath $SchemaPath
            @($result.Problems).Count | Should -Be 0 -Because ((@($result.Problems) | ForEach-Object Message) -join '; ')
        }

        It 'passes a single valid rule' {
            Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml' | Out-Null
            $result = Invoke-Check
            $result.Problems.Count | Should -Be 0 -Because (Format-Problem $result.Problems)
            $result.FileCount | Should -Be 1
        }

        It 'passes two valid rules in two tactic folders' {
            Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml' | Out-Null
            Add-RuleFile 'credential-access/T1003.001-lsass-dump.yaml' `
                (New-RuleText -Tactics 'CredentialAccess' -Techniques 'T1003.001') | Out-Null
            $result = Invoke-Check
            $result.Problems.Count | Should -Be 0 -Because (Format-Problem $result.Problems)
            $result.FileCount | Should -Be 2
        }

        It 'passes a rule with two tactics in the folder of the first' {
            Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml' (New-RuleText -Tactics 'Execution', 'Persistence') | Out-Null
            $result = Invoke-Check
            $result.Problems.Count | Should -Be 0 -Because (Format-Problem $result.Problems)
        }

        It 'passes a T1059 file that lists T1059 (parent technique)' {
            Add-RuleFile 'execution/T1059-script-interpreter.yaml' (New-RuleText -Techniques 'T1059') | Out-Null
            (Invoke-Check).Problems.Count | Should -Be 0
        }

        It 'ignores .gitkeep at every depth' {
            foreach ($keep in '.gitkeep', 'execution/.gitkeep', 'execution/sub/.gitkeep', 'unknown/.gitkeep') {
                Add-RuleFile $keep '' | Out-Null
            }
            Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml' | Out-Null
            $result = Invoke-Check
            $result.Problems.Count | Should -Be 0 -Because (Format-Problem $result.Problems)
            $result.FileCount | Should -Be 1
        }

        It 'counts 0 files when there is only .gitkeep' {
            Add-RuleFile '.gitkeep' '' | Out-Null
            $result = Invoke-Check
            $result.FileCount | Should -Be 0
            $result.Problems.Count | Should -Be 0
        }
    }

    Context 'rule 1: extension' {
        It 'reports <Name> as (path) only' -ForEach @(
            @{ Name = 'T1059.001-encoded-powershell.yml' }
            @{ Name = 'T1059.001-encoded-powershell.YAML' }
            @{ Name = 'T1059.001-encoded-powershell.Yaml' }
            @{ Name = 'T1059.001-encoded-powershell.json' }
            @{ Name = 'README.md' }
            @{ Name = 'T1059.001-encoded-powershell' }
        ) {
            Add-RuleFile "execution/$Name" | Out-Null
            $problems = (Invoke-Check).Problems
            Format-Problem $problems | Should -BeExactly "detections/execution/$Name | (path)"
        }

        It 'reports a hidden file' {
            $path = Add-RuleFile 'execution/.notes' 'x'
            if ($IsWindows) {
                $item = Get-Item -LiteralPath $path -Force
                $item.Attributes = $item.Attributes -bor [System.IO.FileAttributes]::Hidden
            }
            Format-Problem (Invoke-Check).Problems | Should -BeExactly 'detections/execution/.notes | (path)'
        }
    }

    Context 'rule 2: depth' {
        It 'reports a rule directly in detections/' {
            Add-RuleFile 'T1059.001-encoded-powershell.yaml' | Out-Null
            Format-Problem (Invoke-Check).Problems | Should -BeExactly 'detections/T1059.001-encoded-powershell.yaml | (path)'
        }

        It 'reports a rule two folders deep' {
            Add-RuleFile 'execution/sub/T1059.001-encoded-powershell.yaml' | Out-Null
            Format-Problem (Invoke-Check).Problems | Should -BeExactly 'detections/execution/sub/T1059.001-encoded-powershell.yaml | (path)'
        }
    }

    Context 'rule 3: tactic folder' {
        It 'reports an unknown folder' {
            Add-RuleFile 'misc/T1059.001-encoded-powershell.yaml' | Out-Null
            Format-Problem (Invoke-Check).Problems | Should -BeExactly 'detections/misc/T1059.001-encoded-powershell.yaml | (folder)'
        }

        It 'reports Execution (wrong case) and names the right folder' {
            Add-RuleFile 'Execution/T1059.001-encoded-powershell.yaml' | Out-Null
            $problems = (Invoke-Check).Problems
            Format-Problem $problems | Should -BeExactly 'detections/Execution/T1059.001-encoded-powershell.yaml | (folder)'
            $problems[0].Message | Should -MatchExactly "'execution'"
        }
    }

    Context 'rule 4: filename' {
        It 'reports <Name>' -ForEach @(
            @{ Name = 't1059.001-encoded-powershell.yaml' }   # lowercase t
            @{ Name = 'T1059.001-Encoded-powershell.yaml' }   # uppercase in slug
            @{ Name = 'T1059.001-encoded_powershell.yaml' }   # underscore
            @{ Name = 'T1059.001-encoded--powershell.yaml' }  # double hyphen
            @{ Name = 'T1059.001-encoded-.yaml' }             # trailing hyphen
            @{ Name = 'T1059.001.yaml' }                      # no slug
            @{ Name = 'T1059.001-.yaml' }                     # empty slug
            @{ Name = 'T105-encoded-powershell.yaml' }        # 3-digit technique
            @{ Name = 'T1059.01-encoded-powershell.yaml' }    # 2-digit sub-technique
        ) {
            Add-RuleFile "execution/$Name" | Out-Null
            Format-Problem (Invoke-Check).Problems | Should -BeExactly "detections/execution/$Name | (filename)"
        }
    }

    Context 'rule 5: technique in relevantTechniques' {
        It 'reports a T1059.001 file that lists only T1059' {
            Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml' (New-RuleText -Techniques 'T1059') | Out-Null
            Format-Problem (Invoke-Check).Problems | Should -BeExactly 'detections/execution/T1059.001-encoded-powershell.yaml | relevantTechniques'
        }

        It 'reports a T1059 file that lists only T1059.001' {
            Add-RuleFile 'execution/T1059-script-interpreter.yaml' (New-RuleText -Techniques 'T1059.001') | Out-Null
            Format-Problem (Invoke-Check).Problems | Should -BeExactly 'detections/execution/T1059-script-interpreter.yaml | relevantTechniques'
        }

        It 'passes when the technique is not the first in the list' {
            Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml' (New-RuleText -Techniques 'T1027', 'T1059.001') | Out-Null
            (Invoke-Check).Problems.Count | Should -Be 0
        }
    }

    Context 'rule 6: folder matches the first tactic' {
        It 'reports a file in the folder of its second tactic, naming the right folder' {
            Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml' (New-RuleText -Tactics 'Persistence', 'Execution') | Out-Null
            $problems = (Invoke-Check).Problems
            Format-Problem $problems | Should -BeExactly 'detections/execution/T1059.001-encoded-powershell.yaml | tactics'
            $problems[0].Message | Should -MatchExactly 'detections/persistence/'
        }

        It 'reports a file in a folder matching none of its tactics' {
            Add-RuleFile 'impact/T1059.001-encoded-powershell.yaml' | Out-Null
            Format-Problem (Invoke-Check).Problems | Should -BeExactly 'detections/impact/T1059.001-encoded-powershell.yaml | tactics'
        }
    }

    Context 'rule 7: placeholder id' {
        It 'reports the all-zero GUID written <Name>' -ForEach @(
            @{ Name = 'unquoted'; Id = '00000000-0000-0000-0000-000000000000' }
            @{ Name = 'quoted'; Id = "'00000000-0000-0000-0000-000000000000'" }
        ) {
            Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml' (New-RuleText -Id $Id) | Out-Null
            Format-Problem (Invoke-Check).Problems | Should -BeExactly 'detections/execution/T1059.001-encoded-powershell.yaml | id'
        }

        It 'compares case-insensitively' {
            # The all-zero GUID has no letters, so check the comparison directly.
            $rule = [ordered]@{ id = $ZeroId.ToUpperInvariant() }
            $problems = @(Test-DacRuleContentLayout -Rule $rule -File 'x.yaml' -TechniqueId $null -Folder $null `
                    -RootLabel 'detections' -TacticFolder (Get-DacTacticFolder -SchemaPath $SchemaPath))
            Format-Problem $problems | Should -BeExactly 'x.yaml | id'
        }
    }

    Context 'unreadable or incomplete rules are reported, not skipped' {
        It 'reports unparseable YAML as one (yaml) problem' {
            Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml' "id: [unclosed`nname: x`n" | Out-Null
            $result = Invoke-Check
            Format-Problem $result.Problems | Should -BeExactly 'detections/execution/T1059.001-encoded-powershell.yaml | (yaml)'
            $result.FileCount | Should -Be 1
        }

        It 'reports an empty rule file as (yaml)' {
            Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml' '' | Out-Null
            Format-Problem (Invoke-Check).Problems | Should -BeExactly 'detections/execution/T1059.001-encoded-powershell.yaml | (yaml)'
        }

        It 'reports a top-level list as (yaml)' {
            Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml' "- a`n- b`n" | Out-Null
            Format-Problem (Invoke-Check).Problems | Should -BeExactly 'detections/execution/T1059.001-encoded-powershell.yaml | (yaml)'
        }

        It 'still runs the path and filename rules on unparseable YAML' {
            Add-RuleFile 'Misc/t1059-Bad.yaml' "id: [unclosed`n" | Out-Null
            Format-Problem (Invoke-Check).Problems | Should -BeExactly (@(
                    'detections/Misc/t1059-Bad.yaml | (folder)'
                    'detections/Misc/t1059-Bad.yaml | (filename)'
                    'detections/Misc/t1059-Bad.yaml | (yaml)'
                ) -join "`n")
        }

        It 'reports missing <Field> as one <Field> problem' -ForEach @(
            @{ Field = 'tactics' }
            @{ Field = 'relevantTechniques' }
            @{ Field = 'id' }
        ) {
            Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml' (New-RuleText -Omit $Field) | Out-Null
            Format-Problem (Invoke-Check).Problems | Should -BeExactly "detections/execution/T1059.001-encoded-powershell.yaml | $Field"
        }

        It 'reports <Name> as one <Field> problem' -ForEach @(
            @{ Name = 'tactics as a string'; Field = 'tactics'; Find = "tactics:`n  - Execution"; Replace = 'tactics: Execution' }
            @{ Name = 'tactics empty'; Field = 'tactics'; Find = "tactics:`n  - Execution"; Replace = 'tactics: []' }
            @{ Name = 'an unknown first tactic'; Field = 'tactics'; Find = "tactics:`n  - Execution"; Replace = "tactics:`n  - Lateral Movement" }
            @{ Name = 'relevantTechniques as a string'; Field = 'relevantTechniques'; Find = "relevantTechniques:`n  - T1059.001"; Replace = 'relevantTechniques: T1059.001' }
            # Literal GUID: -ForEach data is built at discovery, before BeforeAll sets $ValidId.
            @{ Name = 'id as a number'; Field = 'id'; Find = 'id: 3f2b6c1e-8d4a-4e7b-9c5d-1a2b3c4d5e6f'; Replace = 'id: 12345' }
        ) {
            $text = New-RuleText
            $text.Contains($Find) | Should -BeTrue -Because 'the helper rule must contain the text being replaced'
            Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml' $text.Replace($Find, $Replace) | Out-Null
            Format-Problem (Invoke-Check).Problems | Should -BeExactly "detections/execution/T1059.001-encoded-powershell.yaml | $Field"
        }
    }

    Context 'every problem is reported' {
        It 'reports several problems in one file, in rule order' {
            Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml' `
                (New-RuleText -Id $ZeroId -Tactics 'Persistence' -Techniques 'T1003') | Out-Null
            Format-Problem (Invoke-Check).Problems | Should -BeExactly (@(
                    'detections/execution/T1059.001-encoded-powershell.yaml | relevantTechniques'
                    'detections/execution/T1059.001-encoded-powershell.yaml | tactics'
                    'detections/execution/T1059.001-encoded-powershell.yaml | id'
                ) -join "`n")
        }

        It 'reports problems across several files, in ordinal path order' {
            Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml' | Out-Null   # valid
            Add-RuleFile 'execution/T1059.001-other.yml' | Out-Null
            Add-RuleFile 'T1003.001-lsass-dump.yaml' (New-RuleText -Tactics 'CredentialAccess' -Techniques 'T1003.001') | Out-Null
            Add-RuleFile 'persistence/T1136.001-local-account.yaml' (New-RuleText -Id $ZeroId -Tactics 'Persistence' -Techniques 'T1136.001') | Out-Null
            Add-RuleFile 'misc/T1027-obfuscation.yaml' (New-RuleText -Techniques 'T1027') | Out-Null
            $result = Invoke-Check
            $result.FileCount | Should -Be 5
            Format-Problem $result.Problems | Should -BeExactly (@(
                    'detections/T1003.001-lsass-dump.yaml | (path)'
                    'detections/execution/T1059.001-other.yml | (path)'
                    'detections/misc/T1027-obfuscation.yaml | (folder)'
                    'detections/persistence/T1136.001-local-account.yaml | id'
                ) -join "`n")
        }
    }
}

# ======================================================================
# 3. End to end
# ======================================================================

Describe 'test-rule-layout.ps1 end to end' {
    BeforeEach { Reset-Tree }

    It 'exits 0 on a valid tree' {
        Add-RuleFile '.gitkeep' '' | Out-Null
        Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml' | Out-Null
        Add-RuleFile 'credential-access/T1003.001-lsass-dump.yaml' (New-RuleText -Tactics 'CredentialAccess' -Techniques 'T1003.001') | Out-Null
        $run = Invoke-LayoutScript -Arguments @('-Path', (Join-Path $Tree 'detections'))
        $run.ExitCode | Should -Be 0 -Because $run.Output
        $run.Output | Should -Match 'Layout OK: 2 rule file\(s\) checked\.'
    }

    It 'exits 1 on a broken tree, printing every problem with forward slashes' {
        Add-RuleFile 'execution/T1059.001-encoded-powershell.yml' | Out-Null
        Add-RuleFile 'Execution2/T1059.001-encoded-powershell.yaml' | Out-Null
        Add-RuleFile 'execution/T1059.001-zero-id.yaml' (New-RuleText -Id $ZeroId) | Out-Null
        $run = Invoke-LayoutScript -Arguments @('-Path', (Join-Path $Tree 'detections'))
        $run.ExitCode | Should -Be 1 -Because $run.Output
        $run.Output | Should -Match '(?m)^3 problem\(s\) found\.\r?$'
        $run.Output | Should -Match ([regex]::Escape('detections/execution/T1059.001-encoded-powershell.yml: (path): '))
        $run.Output | Should -Match ([regex]::Escape('detections/Execution2/T1059.001-encoded-powershell.yaml: (folder): '))
        $run.Output | Should -Match ([regex]::Escape('detections/execution/T1059.001-zero-id.yaml: id: '))
        $problemLines = @($run.Output -split '\r?\n' | Where-Object { $_ -match '\.ya?ml: ' })
        $problemLines.Count | Should -Be 3
        $problemLines | ForEach-Object { $_.Contains('\') | Should -BeFalse }
    }

    It 'exits 1 for a path that does not exist' {
        $run = Invoke-LayoutScript -Arguments @('-Path', (Join-Path $Tree 'does-not-exist'))
        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match 'Path not found: '
    }

    It 'exits 1 for a path that is a file' {
        $file = Add-RuleFile 'execution/T1059.001-encoded-powershell.yaml'
        $run = Invoke-LayoutScript -Arguments @('-Path', $file)
        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match 'Path is not a folder: '
    }

    It 'exits 0 with No rule files found for <Name>' -ForEach @(
        @{ Name = 'an empty folder'; Keep = $false }
        @{ Name = 'only .gitkeep'; Keep = $true }
    ) {
        if ($Keep) { Add-RuleFile '.gitkeep' '' | Out-Null }
        $run = Invoke-LayoutScript -Arguments @('-Path', (Join-Path $Tree 'detections'))
        $run.ExitCode | Should -Be 0 -Because $run.Output
        $run.Output | Should -Match 'No rule files found under .*detections'
    }

    Context 'GitHub annotations' {
        BeforeEach {
            Add-RuleFile 'execution/T1059.001-encoded-powershell.yml' | Out-Null
            Add-RuleFile 'execution/T1059.001-zero-id.yaml' (New-RuleText -Id $ZeroId) | Out-Null
        }

        It 'adds one error annotation per problem, after its plain line, when GITHUB_ACTIONS is true' {
            $run = Invoke-LayoutScript -Arguments @('-Path', (Join-Path $Tree 'detections')) -GitHubActions 'true'
            $run.ExitCode | Should -Be 1
            $annotations = @($run.Lines | Where-Object { $_.StartsWith('[cmd]') })
            $annotations.Count | Should -Be 2 -Because $run.Output
            # The tree is under TestDrive, outside the repo, so file= holds a longer
            # (escaped) path that ends in detections/...; commas are escaped, so [^,]*.
            $annotations[0] | Should -MatchExactly '\A\[cmd\]::error file=[^,]*detections/execution/T1059\.001-encoded-powershell\.yml,line=1,title=layout%3A \(path\)::only \.gitkeep'
            $annotations[1] | Should -MatchExactly '\A\[cmd\]::error file=[^,]*detections/execution/T1059\.001-zero-id\.yaml,line=1,title=layout%3A id::is the all-zero placeholder GUID'
            foreach ($annotation in $annotations) {
                $index = [array]::IndexOf($run.Lines, $annotation)
                $run.Lines[$index - 1] | Should -Match '\.ya?ml: (\(path\)|id): '
            }
        }

        It 'prints no workflow command when GITHUB_ACTIONS is unset' {
            $run = Invoke-LayoutScript -Arguments @('-Path', (Join-Path $Tree 'detections'))
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match '(?m)^2 problem\(s\) found\.$'
            @($run.Lines | Where-Object { $_.TrimStart().StartsWith('[cmd]') }).Count | Should -Be 0 -Because $run.Output
        }
    }
}
