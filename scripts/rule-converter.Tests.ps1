#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
#Requires -Modules powershell-yaml
<#
    Pester 5 tests for rule-converter.ps1 and convert-to-arm.ps1.

    Every test that changes a rule starts from a fresh parse of
    tests/fixtures/valid-rule.yaml, so changes never leak between tests. Temporary
    files go only in $TestDrive; nothing is written to the repo (the end-to-end tests
    always pass -OutputPath under $TestDrive).

    Schema error text changed when Test-Json switched libraries in PowerShell 7.4, so
    schema failures are checked by Field '(schema)' only, never by message text. The
    converter's own checks are checked by exact Field and one stable keyword.

    These tests also run in GitHub Actions, so: every child run sets or clears
    GITHUB_ACTIONS explicitly (Invoke-Converter), and all captured output is
    defanged by Protect-WorkflowCommand before any assertion, so a failing test can
    never print a line the runner would treat as a workflow command.

    Run: Invoke-Pester ./scripts/rule-converter.Tests.ps1 -Output Detailed
#>

BeforeAll {
    Set-StrictMode -Version Latest
    . (Join-Path $PSScriptRoot 'rule-converter.ps1')
    Import-Module powershell-yaml

    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:SchemaPath = Join-Path $RepoRoot 'schemas' 'detection-rule.schema.json'
    $script:FixtureDir = Join-Path $RepoRoot 'tests' 'fixtures'
    $script:ValidRulePath = Join-Path $FixtureDir 'valid-rule.yaml'
    $script:GoldenPath = Join-Path $FixtureDir 'valid-rule.expected.json'
    $script:EntryScript = Join-Path $PSScriptRoot 'convert-to-arm.ps1'
    $script:Pwsh = (Get-Process -Id $PID).Path
    $script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $script:ValidRuleText = [System.IO.File]::ReadAllText($ValidRulePath)

    # A fresh, independent parse of valid-rule.yaml (ordered dictionaries).
    function script:Get-FreshRule {
        ConvertFrom-Yaml -Yaml $ValidRuleText -Ordered
    }

    # One Host entity mapping, for building mapping lists of a given length.
    function script:New-HostMapping {
        [ordered]@{
            entityType    = 'Host'
            fieldMappings = @([ordered]@{ identifier = 'HostName'; columnName = 'Computer' })
        }
    }

    # Host field mappings using only allowed identifiers.
    function script:New-HostFieldMappings([int] $Count) {
        $identifiers = 'HostName', 'DnsDomain', 'NTDomain', 'FullName'
        @(for ($i = 0; $i -lt $Count; $i++) {
                [ordered]@{ identifier = $identifiers[$i]; columnName = 'Computer' }
            })
    }

    # Writes text to a new file under $TestDrive (UTF-8, no BOM) and returns its path.
    function script:New-TestFile([string] $RelativePath, [string] $Text) {
        $path = Join-Path $TestDrive $RelativePath
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
        [System.IO.File]::WriteAllText($path, $Text, $Utf8NoBom)
        $path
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

    # Runs convert-to-arm.ps1 in a child pwsh; returns defanged output and exit code.
    # GITHUB_ACTIONS is always set for the child ($null unsets it), so results are the
    # same locally and on a GitHub runner, where the parent already has it 'true'.
    # The parent's value is restored afterwards.
    function script:Invoke-Converter([string[]] $Arguments, [AllowNull()] $GitHubActions = $null) {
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
}

# ======================================================================
# 1. Helpers
# ======================================================================

Describe 'ConvertTo-DacIsoDuration' {
    It 'converts <In> to <Out>' -ForEach @(
        @{ In = '5m'; Out = 'PT5M' }
        @{ In = '60m'; Out = 'PT60M' }
        @{ In = '1h'; Out = 'PT1H' }
        @{ In = '1d'; Out = 'P1D' }
        @{ In = '14d'; Out = 'P14D' }
    ) {
        ConvertTo-DacIsoDuration -Value $In | Should -BeExactly $Out
    }

    It 'throws on 5s' {
        { ConvertTo-DacIsoDuration -Value '5s' } | Should -Throw
    }
}

Describe 'Get-DacDurationMinutes' {
    It '<In> is <Out> minutes' -ForEach @(
        @{ In = '5m'; Out = 5 }
        @{ In = '2h'; Out = 120 }
        @{ In = '1d'; Out = 1440 }
    ) {
        Get-DacDurationMinutes -Value $In | Should -Be $Out
    }

    It 'returns [long]' {
        Get-DacDurationMinutes -Value '5m' | Should -BeOfType [long]
    }

    It 'returns [long]::MaxValue for a 30-digit value' {
        # Too big for [long] before multiplying.
        Get-DacDurationMinutes -Value (('9' * 30) + 'd') | Should -Be ([long]::MaxValue)
    }

    It 'returns [long]::MaxValue for 9223372036854775807d' {
        # Fits in [long], but overflows once multiplied by 1440.
        Get-DacDurationMinutes -Value '9223372036854775807d' | Should -Be ([long]::MaxValue)
    }

    It 'throws on 5s' {
        { Get-DacDurationMinutes -Value '5s' } | Should -Throw
    }
}

Describe 'ConvertTo-DacArmString' {
    It 'escapes [x] to [[x]' {
        ConvertTo-DacArmString -Value '[x]' | Should -BeExactly '[[x]'
    }

    It "leaves '<_>' unchanged" -ForEach @('[x', 'x]', 'plain', '') {
        ConvertTo-DacArmString -Value $_ | Should -BeExactly $_
    }
}

Describe 'Get-DacParentTechnique' {
    It 'reduces T1059 + T1059.001 to exactly T1059' {
        $result = Get-DacParentTechnique -Technique 'T1059', 'T1059.001'
        $result.Count | Should -Be 1
        $result[0] | Should -BeExactly 'T1059'
    }

    It 'keeps first-seen order and de-duplicates across parents' {
        $result = Get-DacParentTechnique -Technique 'T1003.001', 'T1059', 'T1003', 'T1059.001', 'T1027'
        ($result -join ',') | Should -BeExactly 'T1003,T1059,T1027'
    }

    It 'returns an array for a single input' {
        $result = Get-DacParentTechnique -Technique 'T1059.001'
        $result -is [array] | Should -BeTrue
        $result.Count | Should -Be 1
        $result[0] | Should -BeExactly 'T1059'
    }
}

Describe 'Get-DacRelativePath' {
    It 'returns forward slashes' {
        $root = Join-Path $TestDrive 'repo'
        $path = Join-Path $root 'detections' 'execution' 'rule.yaml'
        Get-DacRelativePath -Path $path -RepoRoot $root | Should -BeExactly 'detections/execution/rule.yaml'
    }
}

Describe 'Find-DacRuleFile' {
    BeforeAll {
        $script:TreeRoot = Join-Path $TestDrive 'tree'
        foreach ($name in 'b.yaml', 'A.yaml', 'sub/c.yaml', 'sub/x.yml', '.gitkeep', 'notes.txt') {
            New-TestFile -RelativePath "tree/$name" -Text 'placeholder' | Out-Null
        }
        # Relative names make the assertions independent of how $TestDrive is spelled.
        function script:Get-Names([string[]] $FullPaths) {
            @($FullPaths | ForEach-Object { Get-DacRelativePath -Path $_ -RepoRoot $TreeRoot })
        }
    }

    It 'finds .yaml recursively, ignoring .yml and .gitkeep' {
        $names = Get-Names @(Find-DacRuleFile -Path $TreeRoot)
        $names | Should -Contain 'sub/c.yaml'
        $names | Should -Not -Contain 'sub/x.yml'
        $names | Should -Not -Contain '.gitkeep'
        $names | Should -Not -Contain 'notes.txt'
        $names.Count | Should -Be 3
    }

    It 'sorts ordinally' {
        $names = Get-Names @(Find-DacRuleFile -Path $TreeRoot)
        ($names -join '|') | Should -BeExactly 'A.yaml|b.yaml|sub/c.yaml'
    }

    It 'de-duplicates the same file given twice' {
        $file = Join-Path $TreeRoot 'b.yaml'
        @(Find-DacRuleFile -Path $file, $file).Count | Should -Be 1
    }

    It 'takes an explicitly named file of any extension' {
        $names = Get-Names @(Find-DacRuleFile -Path (Join-Path $TreeRoot 'notes.txt'))
        ($names -join '|') | Should -BeExactly 'notes.txt'
    }

    It 'returns Count 0 for an empty folder' {
        $empty = Join-Path $TestDrive 'empty'
        New-Item -ItemType Directory -Path $empty -Force | Out-Null
        @(Find-DacRuleFile -Path $empty).Count | Should -Be 0
    }
}

Describe 'Test-DacRuleFileExtension' {
    It 'reports .yml and .YML recursively as (file) problems' {
        $root = Join-Path $TestDrive 'ext'
        New-TestFile -RelativePath 'ext/good.yaml' -Text 'placeholder' | Out-Null
        New-TestFile -RelativePath 'ext/a.yml' -Text 'placeholder' | Out-Null
        New-TestFile -RelativePath 'ext/nested/B.YML' -Text 'placeholder' | Out-Null

        $problems = @(Test-DacRuleFileExtension -Path $root -RepoRoot $root)
        $problems.Count | Should -Be 2
        ($problems.File -join '|') | Should -BeExactly 'a.yml|nested/B.YML'
        $problems | ForEach-Object {
            $_.Field | Should -BeExactly '(file)'
            $_.Message | Should -Match '\.yaml extension'
        }
    }

    It 'returns Count 0 when there are none' {
        $root = Join-Path $TestDrive 'noyml'
        New-TestFile -RelativePath 'noyml/good.yaml' -Text 'placeholder' | Out-Null
        @(Test-DacRuleFileExtension -Path $root -RepoRoot $root).Count | Should -Be 0
    }
}

Describe 'Test-DacDuplicateRule' {
    BeforeAll {
        function script:New-Result([string] $File, [AllowNull()] $RuleId, [string] $OutputName) {
            [pscustomobject]@{ File = $File; RuleId = $RuleId; OutputName = $OutputName }
        }
    }

    It 'reports the same id in different case as Field id' {
        $results = @(
            New-Result -File 'a/one.yaml' -RuleId 'aaaaaaaa-0000-0000-0000-000000000000' -OutputName 'one.json'
            New-Result -File 'a/two.yaml' -RuleId 'AAAAAAAA-0000-0000-0000-000000000000' -OutputName 'two.json'
        )
        $problems = @(Test-DacDuplicateRule -Result $results)
        $problems.Count | Should -Be 1
        $problems[0].Field | Should -BeExactly 'id'
        $problems[0].File | Should -BeExactly 'a/two.yaml'
        $problems[0].Message | Should -Match 'duplicate rule id'
    }

    It 'reports the same OutputName from two folders as Field (file)' {
        $results = @(
            New-Result -File 'a/rule.yaml' -RuleId '11111111-0000-0000-0000-000000000000' -OutputName 'rule.json'
            New-Result -File 'b/rule.yaml' -RuleId '22222222-0000-0000-0000-000000000000' -OutputName 'rule.json'
        )
        $problems = @(Test-DacDuplicateRule -Result $results)
        $problems.Count | Should -Be 1
        $problems[0].Field | Should -BeExactly '(file)'
        $problems[0].Message | Should -Match 'duplicate output file name'
    }

    It 'skips results with a $null RuleId for the id check' {
        $results = @(
            New-Result -File 'a/one.yaml' -RuleId $null -OutputName 'one.json'
            New-Result -File 'a/two.yaml' -RuleId $null -OutputName 'two.json'
        )
        @(Test-DacDuplicateRule -Result $results).Count | Should -Be 0
    }
}

# ======================================================================
# 2. Reading files
# ======================================================================

Describe 'Read-DacRuleFile' {
    It 'reads valid-rule.yaml with 0 problems' {
        $read = Read-DacRuleFile -Path $ValidRulePath -File 'valid-rule.yaml'
        $read.Rule | Should -Not -BeNullOrEmpty
        @($read.Problems).Count | Should -Be 0
    }

    It 'reports a <Name> file as (file) empty' -ForEach @(
        @{ Name = '0-byte'; Text = '' }
        @{ Name = 'whitespace-only'; Text = "  `n`t`n" }
    ) {
        $path = New-TestFile -RelativePath "read/$Name.yaml" -Text $Text
        $read = Read-DacRuleFile -Path $path -File 'x.yaml'
        $read.Rule | Should -BeNullOrEmpty
        @($read.Problems).Count | Should -Be 1
        $read.Problems[0].Field | Should -BeExactly '(file)'
        $read.Problems[0].Message | Should -Match 'empty'
    }

    It 'reports malformed YAML as (yaml)' {
        $path = New-TestFile -RelativePath 'read/malformed.yaml' -Text "id: [unclosed`nname: x`n"
        $read = Read-DacRuleFile -Path $path -File 'x.yaml'
        @($read.Problems).Count | Should -Be 1
        $read.Problems[0].Field | Should -BeExactly '(yaml)'
    }

    It 'reports a duplicate <Name> key as (yaml) Duplicate key' -ForEach @(
        @{ Name = 'top-level query'; Find = 'entityMappings:'; Replace = "query: |`n  Other`nentityMappings:" }
        @{ Name = 'nested identifier'; Find = '        columnName: Computer'; Replace = "        columnName: Computer`n        identifier: FullName" }
    ) {
        $ValidRuleText.Contains($Find) | Should -BeTrue -Because 'the fixture must contain the text being duplicated'
        $path = New-TestFile -RelativePath "read/dup-$($Name -replace ' ', '-').yaml" -Text $ValidRuleText.Replace($Find, $Replace)
        $read = Read-DacRuleFile -Path $path -File 'x.yaml'
        @($read.Problems).Count | Should -Be 1
        $read.Problems[0].Field | Should -BeExactly '(yaml)'
        $read.Problems[0].Message | Should -Match 'Duplicate key'
    }

    It 'reports two documents' {
        $path = New-TestFile -RelativePath 'read/two-docs.yaml' -Text ($ValidRuleText + "---`n" + $ValidRuleText)
        $read = Read-DacRuleFile -Path $path -File 'x.yaml'
        @($read.Problems).Count | Should -Be 1
        $read.Problems[0].Field | Should -BeExactly '(yaml)'
        $read.Problems[0].Message | Should -Match '2 YAML documents'
    }

    It 'reports a comments-only file' {
        $path = New-TestFile -RelativePath 'read/comments.yaml' -Text "# nothing but a comment`n"
        $read = Read-DacRuleFile -Path $path -File 'x.yaml'
        @($read.Problems).Count | Should -Be 1
        $read.Problems[0].Field | Should -BeExactly '(yaml)'
        $read.Problems[0].Message | Should -Match '0 YAML'
    }

    It 'accepts one document with a leading ---' {
        $path = New-TestFile -RelativePath 'read/leading-dashes.yaml' -Text ("---`n" + $ValidRuleText)
        $read = Read-DacRuleFile -Path $path -File 'x.yaml'
        @($read.Problems).Count | Should -Be 0
        $read.Rule['id'] | Should -BeExactly '00000000-0000-0000-0000-000000000000'
    }
}

# ======================================================================
# 3. Schema
# ======================================================================

Describe 'Test-DacRuleSchema' {
    BeforeEach {
        $script:Rule = Get-FreshRule
    }

    It 'passes the valid rule' {
        @(Test-DacRuleSchema -Rule $Rule -SchemaPath $SchemaPath -File 'x.yaml').Count | Should -Be 0
    }

    It 'fails when <_> is removed' -ForEach @(
        'id', 'name', 'description', 'severity', 'queryFrequency', 'queryPeriod',
        'triggerOperator', 'triggerThreshold', 'tactics', 'relevantTechniques', 'query', 'entityMappings'
    ) {
        $Rule.Contains($_) | Should -BeTrue -Because 'the fixture must have the field before it is removed'
        $Rule.Remove($_)
        $problems = @(Test-DacRuleSchema -Rule $Rule -SchemaPath $SchemaPath -File 'x.yaml')
        @($problems | Where-Object Field -EQ '(schema)').Count | Should -BeGreaterOrEqual 1
    }

    It 'fails on <Name>' -ForEach @(
        @{ Name = "severity 'Critical'"; Mutate = { param($r) $r['severity'] = 'Critical' } }
        @{ Name = "triggerOperator 'gte'"; Mutate = { param($r) $r['triggerOperator'] = 'gte' } }
        @{ Name = "queryPeriod '5s'"; Mutate = { param($r) $r['queryPeriod'] = '5s' } }
        @{ Name = "relevantTechniques ['T59']"; Mutate = { param($r) $r['relevantTechniques'] = @('T59') } }
        @{ Name = "tactics ['Lateral Movement']"; Mutate = { param($r) $r['tactics'] = @('Lateral Movement') } }
        @{ Name = "entityType 'User'"; Mutate = { param($r) $r['entityMappings'][0]['entityType'] = 'User' } }
        @{ Name = "id 'not-a-guid'"; Mutate = { param($r) $r['id'] = 'not-a-guid' } }
        @{ Name = 'an unknown top-level field'; Mutate = { param($r) $r['author'] = 'someone' } }
        @{ Name = '11 entity mappings'; Mutate = { param($r) $r['entityMappings'] = @(1..11 | ForEach-Object { New-HostMapping }) } }
        @{ Name = '4 field mappings in one entity mapping'; Mutate = { param($r) $r['entityMappings'][0]['fieldMappings'] = New-HostFieldMappings -Count 4 } }
        @{ Name = 'suppressionEnabled true with suppressionDuration removed'; Mutate = {
                param($r)
                $r['suppressionEnabled'] = $true
                $r.Remove('suppressionDuration')
            }
        }
        @{ Name = 'matchingMethod Selected with groupByEntities removed'; Mutate = {
                param($r)
                $grouping = $r['incidentConfiguration']['groupingConfiguration']
                $grouping['matchingMethod'] = 'Selected'
                $grouping.Remove('groupByEntities')
            }
        }
    ) {
        & $Mutate $Rule
        $problems = @(Test-DacRuleSchema -Rule $Rule -SchemaPath $SchemaPath -File 'x.yaml')
        @($problems | Where-Object Field -EQ '(schema)').Count | Should -BeGreaterOrEqual 1
    }
}

# ======================================================================
# 4. Converter checks
# ======================================================================

Describe 'Test-DacRuleConstraint' {
    BeforeEach {
        $script:Rule = Get-FreshRule
    }

    It 'passes the valid rule' {
        @(Test-DacRuleConstraint -Rule $Rule -File 'x.yaml').Count | Should -Be 0
    }

    Context 'boundaries pass' {
        It '<Name>' -ForEach @(
            @{ Name = 'queryFrequency and queryPeriod exactly 5m'; Mutate = { param($r) $r['queryFrequency'] = '5m'; $r['queryPeriod'] = '5m' } }
            @{ Name = 'queryFrequency and queryPeriod exactly 14d'; Mutate = { param($r) $r['queryFrequency'] = '14d'; $r['queryPeriod'] = '14d' } }
            @{ Name = 'suppressionDuration exactly 24h'; Mutate = { param($r) $r['suppressionDuration'] = '24h' } }
            @{ Name = 'exactly 10 entity mappings'; Mutate = { param($r) $r['entityMappings'] = @(1..10 | ForEach-Object { New-HostMapping }) } }
            @{ Name = 'exactly 3 field mappings'; Mutate = { param($r) $r['entityMappings'][0]['fieldMappings'] = New-HostFieldMappings -Count 3 } }
        ) {
            & $Mutate $Rule
            $problems = @(Test-DacRuleConstraint -Rule $Rule -File 'x.yaml')
            $problems.Count | Should -Be 0 -Because (($problems | ForEach-Object { "$($_.Field): $($_.Message)" }) -join '; ')
        }
    }

    Context 'failures' {
        It '<Name> -> <Field>' -ForEach @(
            @{ Name = 'queryFrequency 4m'; Field = 'queryFrequency'; Keyword = 'out of range'
                Mutate = { param($r) $r['queryFrequency'] = '4m' } }
            @{ Name = 'queryPeriod 15d'; Field = 'queryPeriod'; Keyword = 'out of range'
                Mutate = { param($r) $r['queryPeriod'] = '15d' } }
            @{ Name = 'queryPeriod shorter than queryFrequency'; Field = 'queryPeriod'; Keyword = 'shorter'
                Mutate = { param($r) $r['queryFrequency'] = '2h'; $r['queryPeriod'] = '1h' } }
            @{ Name = 'suppressionDuration 25h'; Field = 'suppressionDuration'; Keyword = 'at most'
                Mutate = { param($r) $r['suppressionDuration'] = '25h' } }
            @{ Name = '11 entity mappings'; Field = 'entityMappings'; Keyword = 'at most'
                Mutate = { param($r) $r['entityMappings'] = @(1..11 | ForEach-Object { New-HostMapping }) } }
            @{ Name = '4 field mappings'; Field = 'entityMappings[0].fieldMappings'; Keyword = 'at most'
                Mutate = { param($r) $r['entityMappings'][0]['fieldMappings'] = New-HostFieldMappings -Count 4 } }
            @{ Name = "Host identifier 'Address'"; Field = 'entityMappings[0].fieldMappings[0].identifier'; Keyword = 'not a known identifier'
                Mutate = { param($r) $r['entityMappings'][0]['fieldMappings'][0]['identifier'] = 'Address' } }
            @{ Name = "Host identifier 'hostname' (case)"; Field = 'entityMappings[0].fieldMappings[0].identifier'; Keyword = 'not a known identifier'
                Mutate = { param($r) $r['entityMappings'][0]['fieldMappings'][0]['identifier'] = 'hostname' } }
            @{ Name = "groupByEntities ['Account'] with only Host mapped"; Field = 'incidentConfiguration.groupingConfiguration.groupByEntities[0]'; Keyword = 'not mapped'
                Mutate = { param($r) $r['incidentConfiguration']['groupingConfiguration']['groupByEntities'] = @('Account') } }
        ) {
            & $Mutate $Rule
            $problems = @(Test-DacRuleConstraint -Rule $Rule -File 'x.yaml')
            $problems.Count | Should -Be 1 -Because (($problems | ForEach-Object { "$($_.Field): $($_.Message)" }) -join '; ')
            $problems[0].Field | Should -BeExactly $Field
            $problems[0].Message | Should -Match $Keyword
            $problems[0].File | Should -BeExactly 'x.yaml'
        }
    }

    It 'reports every break when several are combined' {
        # Four independent breaks; queryPeriod (1h) stays >= queryFrequency (4m).
        $Rule['queryFrequency'] = '4m'
        $Rule['suppressionDuration'] = '25h'
        $Rule['entityMappings'][0]['fieldMappings'][0]['identifier'] = 'Address'
        $Rule['incidentConfiguration']['groupingConfiguration']['groupByEntities'] = @('Account')

        $problems = @(Test-DacRuleConstraint -Rule $Rule -File 'x.yaml')
        $problems.Count | Should -Be 4
        $problems.Field | Should -Contain 'queryFrequency'
        $problems.Field | Should -Contain 'suppressionDuration'
        $problems.Field | Should -Contain 'entityMappings[0].fieldMappings[0].identifier'
        $problems.Field | Should -Contain 'incidentConfiguration.groupingConfiguration.groupByEntities[0]'
    }
}

# ======================================================================
# 5. Template
# ======================================================================

Describe 'New-DacArmTemplate' {
    BeforeEach {
        $script:Rule = Get-FreshRule
    }

    It 'sets apiVersion, name, kind, scope and the workspace parameter' {
        $template = New-DacArmTemplate -Rule $Rule
        $resource = $template['resources'][0]
        $resource['apiVersion'] | Should -BeExactly $DacAlertRuleApiVersion
        $resource['name'] | Should -BeExactly '00000000-0000-0000-0000-000000000000'
        $resource['kind'] | Should -BeExactly 'Scheduled'
        $resource['scope'] | Should -BeExactly "[format('Microsoft.OperationalInsights/workspaces/{0}', parameters('workspace'))]"
        $template['parameters'].Contains('workspace') | Should -BeTrue
        $template['parameters']['workspace']['type'] | Should -BeExactly 'string'
    }

    It 'emits parent techniques only and no subTechniques key' {
        $properties = (New-DacArmTemplate -Rule $Rule)['resources'][0]['properties']
        (@($properties['techniques']) -join ',') | Should -BeExactly 'T1059'
        $properties.Contains('subTechniques') | Should -BeFalse
    }

    It 'keeps enabled false and triggerThreshold 0' {
        $properties = (New-DacArmTemplate -Rule $Rule)['resources'][0]['properties']
        $properties['enabled'] | Should -BeOfType [bool]
        $properties['enabled'] | Should -BeFalse
        $properties['triggerThreshold'] | Should -Be 0
        $properties['triggerThreshold'] | Should -Not -BeNullOrEmpty
    }

    It 'never emits version' {
        $Rule.Contains('version') | Should -BeTrue -Because 'the fixture sets version, so this test means something'
        $template = New-DacArmTemplate -Rule $Rule
        $template['resources'][0].Keys | Should -Not -Contain 'version'
        $template['resources'][0]['properties'].Keys | Should -Not -Contain 'version'
        # Check the key, not the value: contentVersion '1.0.0.0' contains the fixture's '1.0.0'.
        ConvertTo-DacTemplateJson -Template $template | Should -Not -Match '"version"\s*:'
    }

    It 'applies all 8 defaults when the optional fields are removed' {
        foreach ($key in 'enabled', 'suppressionEnabled', 'suppressionDuration', 'incidentConfiguration') {
            $Rule.Remove($key)
        }
        $properties = (New-DacArmTemplate -Rule $Rule)['resources'][0]['properties']
        $incident = $properties['incidentConfiguration']
        $grouping = $incident['groupingConfiguration']

        $properties['enabled'] | Should -BeTrue
        $properties['suppressionEnabled'] | Should -BeFalse
        $properties['suppressionDuration'] | Should -BeExactly 'PT5H'
        $incident['createIncident'] | Should -BeTrue
        $grouping['enabled'] | Should -BeFalse
        $grouping['reopenClosedIncident'] | Should -BeFalse
        $grouping['lookbackDuration'] | Should -BeExactly 'PT5H'
        $grouping['matchingMethod'] | Should -BeExactly 'AllEntities'
        $grouping.Contains('groupByEntities') | Should -BeFalse
    }

    It 'escapes a [Test] name but never the scope' {
        $Rule['name'] = '[Test]'
        $resource = (New-DacArmTemplate -Rule $Rule)['resources'][0]
        $resource['properties']['displayName'] | Should -BeExactly '[[Test]'
        $resource['scope'] | Should -BeExactly "[format('Microsoft.OperationalInsights/workspaces/{0}', parameters('workspace'))]"
    }

    It 'serialises one tactic as a JSON array' {
        @($Rule['tactics']).Count | Should -Be 1 -Because 'the fixture has exactly one tactic'
        $json = ConvertTo-DacTemplateJson -Template (New-DacArmTemplate -Rule $Rule)
        $json | Should -Match '"tactics":\s*\[\s*"Execution"\s*\]'
    }
}

Describe 'ConvertTo-DacTemplateJson' {
    BeforeEach {
        $script:Json = ConvertTo-DacTemplateJson -Template (New-DacArmTemplate -Rule (Get-FreshRule))
    }

    It 'has no CR characters' {
        $Json.Contains("`r") | Should -BeFalse
    }

    It 'ends with exactly one LF' {
        $Json.EndsWith("`n") | Should -BeTrue
        $Json.EndsWith("`n`n") | Should -BeFalse
    }

    It 'returns identical strings on two calls' {
        $second = ConvertTo-DacTemplateJson -Template (New-DacArmTemplate -Rule (Get-FreshRule))
        [string]::Equals($Json, $second, [System.StringComparison]::Ordinal) | Should -BeTrue
    }

    It 'matches the golden file byte-for-byte' {
        # If converter output changes on purpose, regenerate this file and review the diff in the PR.
        $expected = [System.IO.File]::ReadAllBytes($GoldenPath)
        $actual = $Utf8NoBom.GetBytes($Json)
        [System.Convert]::ToHexString($actual) | Should -BeExactly ([System.Convert]::ToHexString($expected))
    }
}

Describe 'Convert-DacRuleFile' {
    It 'converts valid-rule.yaml' {
        $result = Convert-DacRuleFile -Path $ValidRulePath -RepoRoot $RepoRoot -SchemaPath $SchemaPath
        @($result.Problems).Count | Should -Be 0
        $result.RuleId | Should -BeExactly '00000000-0000-0000-0000-000000000000'
        $result.Template | Should -Not -BeNullOrEmpty
        $result.OutputName | Should -BeExactly 'valid-rule.json'
        $result.File | Should -BeExactly 'tests/fixtures/valid-rule.yaml'
    }

    It 'stops at the schema for invalid-missing-query.yaml' {
        $result = Convert-DacRuleFile -Path (Join-Path $FixtureDir 'invalid-missing-query.yaml') -RepoRoot $RepoRoot -SchemaPath $SchemaPath
        @($result.Problems | Where-Object Field -EQ '(schema)').Count | Should -BeGreaterOrEqual 1
        $result.RuleId | Should -BeNullOrEmpty
        $result.Template | Should -BeNullOrEmpty
    }

    It 'stops at the converter checks for invalid-host-identifier.yaml' {
        $result = Convert-DacRuleFile -Path (Join-Path $FixtureDir 'invalid-host-identifier.yaml') -RepoRoot $RepoRoot -SchemaPath $SchemaPath
        @($result.Problems).Count | Should -Be 1
        $result.Problems[0].Field | Should -BeExactly 'entityMappings[0].fieldMappings[0].identifier'
        $result.RuleId | Should -BeExactly '00000000-0000-0000-0000-000000000000' -Because 'the schema passed'
        $result.Template | Should -BeNullOrEmpty
    }

    It 'stops at the read step for an empty file, before the schema' {
        $path = New-TestFile -RelativePath 'convert/empty.yaml' -Text ''
        (Get-Item -LiteralPath $path).Length | Should -Be 0
        $result = Convert-DacRuleFile -Path $path -RepoRoot $RepoRoot -SchemaPath $SchemaPath
        @($result.Problems).Count | Should -Be 1 -Because 'a read problem must not fall through to the schema step'
        $result.Problems[0].Field | Should -BeExactly '(file)'
        $result.Problems[0].Message | Should -Match 'empty'
        $result.RuleId | Should -BeNullOrEmpty
        $result.Template | Should -BeNullOrEmpty
    }
}

Describe 'Write-DacUtf8File' {
    It 'writes UTF-8 without a BOM and reads back exactly' {
        $path = Join-Path $TestDrive 'utf8.json'
        $content = "{`n  `"name`": `"caf$([char]0x00E9)`"`n}`n"
        Write-DacUtf8File -Path $path -Content $content

        $bytes = [System.IO.File]::ReadAllBytes($path)
        $bytes.Length | Should -BeGreaterOrEqual 3
        ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should -BeFalse
        [System.IO.File]::ReadAllText($path, $Utf8NoBom) | Should -BeExactly $content
    }
}

# ======================================================================
# 6. Reporting and GitHub annotations
# ======================================================================
# Expected annotation lines are written defanged ('[cmd]::...'), never raw.

Describe 'ConvertTo-DacAnnotationData' {
    It 'escapes <Name>' -ForEach @(
        @{ Name = 'percent'; In = 'a%b'; Out = 'a%25b' }
        @{ Name = 'CR'; In = "a`rb"; Out = 'a%0Db' }
        @{ Name = 'LF'; In = "a`nb"; Out = 'a%0Ab' }
        @{ Name = 'CRLF'; In = "a`r`nb"; Out = 'a%0D%0Ab' }
    ) {
        ConvertTo-DacAnnotationData -Value $In | Should -BeExactly $Out
    }

    It 'escapes percent first: %0A becomes %250A' {
        ConvertTo-DacAnnotationData -Value '%0A' | Should -BeExactly '%250A'
    }

    It 'leaves colon and comma unchanged' {
        ConvertTo-DacAnnotationData -Value 'a: b, c' | Should -BeExactly 'a: b, c'
    }
}

Describe 'ConvertTo-DacAnnotationProperty' {
    It 'escapes <Name>' -ForEach @(
        @{ Name = 'percent'; In = 'a%b'; Out = 'a%25b' }
        @{ Name = 'CR'; In = "a`rb"; Out = 'a%0Db' }
        @{ Name = 'LF'; In = "a`nb"; Out = 'a%0Ab' }
        @{ Name = 'colon'; In = 'a:b'; Out = 'a%3Ab' }
        @{ Name = 'comma'; In = 'a,b'; Out = 'a%2Cb' }
    ) {
        ConvertTo-DacAnnotationProperty -Value $In | Should -BeExactly $Out
    }

    It 'escapes percent first: %0A becomes %250A' {
        ConvertTo-DacAnnotationProperty -Value '%0A' | Should -BeExactly '%250A'
    }
}

Describe 'Write-DacProblemReport' {
    BeforeAll {
        function script:New-TestProblems([int] $Count) {
            @(for ($i = 1; $i -le $Count; $i++) {
                    New-DacProblem -File "detections/execution/r$i.yaml" -Field 'id' -Message "message $i"
                })
        }

        # 6>&1 captures Write-Host (information stream) and keeps it off the console.
        function script:Get-ReportLines([object[]] $Problems, [switch] $On) {
            Protect-WorkflowCommand @(Write-DacProblemReport -Problems $Problems -Tool converter -GitHubAnnotations:$On 6>&1)
        }
    }

    It 'switch off: prints only the plain lines, even for 11 problems' {
        $lines = Get-ReportLines -Problems (New-TestProblems 11)
        $expected = @(1..11 | ForEach-Object { "detections/execution/r$($_).yaml: id: message $_" })
        ($lines -join "`n") | Should -BeExactly ($expected -join "`n")
        @($lines | Where-Object { $_.StartsWith('[cmd]') }).Count | Should -Be 0
    }

    It 'switch on: follows each plain line with its escaped error line, in order' {
        $problems = @(
            New-DacProblem -File 'detections/execution/a,b.yaml' -Field 'entityMappings[0].fieldMappings[0].identifier' -Message "'x' is unknown: use a, b."
            New-DacProblem -File 'detections/execution/c.yaml' -Field '(schema)' -Message '100% wrong'
        )
        $lines = Get-ReportLines -Problems $problems -On
        ($lines -join "`n") | Should -BeExactly (@(
                "detections/execution/a,b.yaml: entityMappings[0].fieldMappings[0].identifier: 'x' is unknown: use a, b."
                "[cmd]::error file=detections/execution/a%2Cb.yaml,line=1,title=converter%3A entityMappings[0].fieldMappings[0].identifier::'x' is unknown: use a, b."
                'detections/execution/c.yaml: (schema): 100% wrong'
                '[cmd]::error file=detections/execution/c.yaml,line=1,title=converter%3A (schema)::100%25 wrong'
            ) -join "`n")
    }

    It 'gives a multi-line message exactly one annotation line' {
        $problem = New-DacProblem -File 'x.yaml' -Field '(yaml)' -Message "first`r`nsecond"
        $annotations = @(Get-ReportLines -Problems @($problem) -On | Where-Object { $_.StartsWith('[cmd]') })
        $annotations.Count | Should -Be 1
        $annotations[0] | Should -BeExactly '[cmd]::error file=x.yaml,line=1,title=converter%3A (yaml)::first%0D%0Asecond'
    }

    It 'sets the line property to exactly line=1 (not missing, not 0)' {
        # GitHub puts an annotation without line= on line 0, where it can't show in the diff.
        $problem = New-DacProblem -File 'x.yaml' -Field 'id' -Message 'm'
        $annotation = @(Get-ReportLines -Problems @($problem) -On | Where-Object { $_.StartsWith('[cmd]') })[0]
        # Properties sit between '::error ' and the next '::'; commas inside values are escaped.
        # -cmatch, not Should -Match, so $Matches is set in this scope.
        $annotation -cmatch '\A\[cmd\]::error (?<props>[^:]*)::' | Should -BeTrue -Because $annotation
        $lineProps = @($Matches['props'].Split(',') | Where-Object { $_.StartsWith('line=') })
        $lineProps.Count | Should -Be 1
        $lineProps[0] | Should -BeExactly 'line=1'
    }

    It 'adds exactly one notice, last, for 11 problems' {
        $lines = Get-ReportLines -Problems (New-TestProblems 11) -On
        @($lines | Where-Object { $_.StartsWith('[cmd]::error ') }).Count | Should -Be 11
        $notices = @($lines | Where-Object { $_.StartsWith('[cmd]::notice') })
        $notices.Count | Should -Be 1
        $lines[-1] | Should -BeExactly '[cmd]::notice::11 problems found; GitHub shows at most 10 as annotations. See the log for all of them.'
    }

    It 'adds no notice for exactly 10 problems' {
        $lines = Get-ReportLines -Problems (New-TestProblems 10) -On
        @($lines | Where-Object { $_.StartsWith('[cmd]::error ') }).Count | Should -Be 10
        @($lines | Where-Object { $_.StartsWith('[cmd]::notice') }).Count | Should -Be 0
    }

    It 'prints nothing for no problems' {
        @(Get-ReportLines -Problems @() -On).Count | Should -Be 0
    }
}

# ======================================================================
# 7. End to end
# ======================================================================

Describe 'convert-to-arm.ps1 end to end' {
    It 'converts valid-rule.yaml to output identical to the golden file' {
        $out = Join-Path $TestDrive 'e2e-valid'
        $run = Invoke-Converter -Arguments @('-Path', $ValidRulePath, '-OutputPath', $out)
        $run.ExitCode | Should -Be 0 -Because $run.Output
        $run.Output | Should -Match 'Converted 1 rule file'
        $written = [System.IO.File]::ReadAllBytes((Join-Path $out 'valid-rule.json'))
        [System.Convert]::ToHexString($written) |
            Should -BeExactly ([System.Convert]::ToHexString([System.IO.File]::ReadAllBytes($GoldenPath)))
    }

    It 'fails on invalid-missing-query.yaml with (schema) and creates no output folder' {
        $out = Join-Path $TestDrive 'e2e-missing-query'
        $run = Invoke-Converter -Arguments @('-Path', (Join-Path $FixtureDir 'invalid-missing-query.yaml'), '-OutputPath', $out)
        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match ([regex]::Escape('invalid-missing-query.yaml: (schema):'))
        Test-Path -LiteralPath $out | Should -BeFalse
    }

    It 'fails on invalid-host-identifier.yaml naming the identifier field' {
        $out = Join-Path $TestDrive 'e2e-host-identifier'
        $run = Invoke-Converter -Arguments @('-Path', (Join-Path $FixtureDir 'invalid-host-identifier.yaml'), '-OutputPath', $out)
        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match ([regex]::Escape('invalid-host-identifier.yaml: entityMappings[0].fieldMappings[0].identifier:'))
        Test-Path -LiteralPath $out | Should -BeFalse
    }

    It 'writes nothing when valid and invalid files are converted together' {
        # A folder holding both, because -File passes '-Path a,b' as one string.
        $in = Join-Path $TestDrive 'e2e-mixed-in'
        New-Item -ItemType Directory -Path $in -Force | Out-Null
        Copy-Item -LiteralPath $ValidRulePath, (Join-Path $FixtureDir 'invalid-missing-query.yaml') -Destination $in
        $out = Join-Path $TestDrive 'e2e-mixed-out'

        $run = Invoke-Converter -Arguments @('-Path', $in, '-OutputPath', $out)
        $run.ExitCode | Should -Be 1
        # No count: how many errors Test-Json reports can vary by pwsh version.
        $run.Output | Should -Match 'problem\(s\) found; no files written'
        Test-Path -LiteralPath $out | Should -BeFalse
    }

    It 'exits 1 for a path that does not exist' {
        $run = Invoke-Converter -Arguments @('-Path', (Join-Path $TestDrive 'does-not-exist'), '-OutputPath', (Join-Path $TestDrive 'e2e-nopath-out'))
        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match 'Path not found'
    }

    It 'exits 0 with No rule files found for an empty folder' {
        $in = Join-Path $TestDrive 'e2e-empty'
        New-Item -ItemType Directory -Path $in -Force | Out-Null
        $run = Invoke-Converter -Arguments @('-Path', $in, '-OutputPath', (Join-Path $TestDrive 'e2e-empty-out'))
        $run.ExitCode | Should -Be 0
        $run.Output | Should -Match 'No rule files found'
    }

    It 'exits 1 for a folder with only rule.yml' {
        New-TestFile -RelativePath 'e2e-yml/rule.yml' -Text $ValidRuleText | Out-Null
        $run = Invoke-Converter -Arguments @('-Path', (Join-Path $TestDrive 'e2e-yml'), '-OutputPath', (Join-Path $TestDrive 'e2e-yml-out'))
        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match '\.yaml extension'
        $run.Output | Should -Not -Match 'No rule files found'
    }

    Context 'GitHub annotations' {
        BeforeAll {
            $script:HostIdentifierArgs = @('-Path', (Join-Path $FixtureDir 'invalid-host-identifier.yaml'))
            $script:HostIdentifierPlain = 'tests/fixtures/invalid-host-identifier.yaml: entityMappings[0].fieldMappings[0].identifier: '
        }

        It 'adds an error annotation with file and title when GITHUB_ACTIONS is true' {
            $run = Invoke-Converter -Arguments ($HostIdentifierArgs + @('-OutputPath', (Join-Path $TestDrive 'e2e-gha-on'))) -GitHubActions 'true'
            $run.ExitCode | Should -Be 1
            $annotations = @($run.Lines | Where-Object { $_.StartsWith('[cmd]') })
            $annotations.Count | Should -Be 1 -Because $run.Output
            $annotations[0] | Should -BeLikeExactly '[[]cmd]::error file=tests/fixtures/invalid-host-identifier.yaml,line=1,title=converter%3A entityMappings[[]0].fieldMappings[[]0].identifier::*'
            # The plain line comes straight before it.
            $index = [array]::IndexOf($run.Lines, $annotations[0])
            $run.Lines[$index - 1].StartsWith($HostIdentifierPlain) | Should -BeTrue
        }

        It 'prints no workflow command when GITHUB_ACTIONS is unset' {
            $run = Invoke-Converter -Arguments ($HostIdentifierArgs + @('-OutputPath', (Join-Path $TestDrive 'e2e-gha-off')))
            $run.ExitCode | Should -Be 1
            @($run.Lines | Where-Object { $_.StartsWith($HostIdentifierPlain) }).Count | Should -Be 1
            @($run.Lines | Where-Object { $_.TrimStart().StartsWith('[cmd]') }).Count | Should -Be 0 -Because $run.Output
        }
    }
}
