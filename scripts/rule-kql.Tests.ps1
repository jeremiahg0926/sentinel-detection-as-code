#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
<#
    Pester 5 tests for rule-kql.ps1 (install, load, query check) and
    test-rule-kql.ps1.

    Installer tests: no network. Invoke-DacDownload is always mocked. Each test gets
    its own fake repo root and temp root under $TestDrive, and small fake .nupkg
    files (real zip files) built in $TestDrive. The pinned hashes cannot match fake
    files, so tests pass the fake hashes through -PackageSha256 / -DllSha256.
    Open-DacZipArchive is mocked as a pass-through to the real ZipFile::OpenRead, so
    the tests can count calls without changing what it does. These tests never load
    a DLL.

    Query-check and end-to-end tests need the REAL parser, installed with
    ./scripts/install-kusto-language.ps1. If it is missing or wrong, their BeforeAll
    throws with that hint, so they fail; they are never skipped. The query tests load
    it into this process (on Windows the DLL then stays locked until this pwsh
    exits). The queries come from tests/fixtures/kql/*.kql, used as they are.

    End-to-end tests run test-rule-kql.ps1 in child pwsh processes, on rules built
    from tests/fixtures/valid-rule.yaml with the query block swapped for a fixture.
    Every child run sets or clears GITHUB_ACTIONS explicitly (Invoke-KqlScript), and
    all captured output is defanged by Protect-WorkflowCommand before any assertion,
    so a failing test can never print a line the runner would treat as a workflow
    command.

    Run: Invoke-Pester ./scripts/rule-kql.Tests.ps1 -Output Detailed
#>

BeforeAll {
    Set-StrictMode -Version Latest
    . (Join-Path $PSScriptRoot 'rule-kql.ps1')

    $script:RealRepo = Split-Path -Parent $PSScriptRoot
    $script:KqlFixtures = Join-Path $RealRepo 'tests' 'fixtures' 'kql'
    $script:ValidRulePath = Join-Path $RealRepo 'tests' 'fixtures' 'valid-rule.yaml'
    $script:EntryScript = Join-Path $PSScriptRoot 'test-rule-kql.ps1'
    $script:Pwsh = (Get-Process -Id $PID).Path

    function script:Get-KqlFixture([string] $Name) {
        [IO.File]::ReadAllText((Join-Path $KqlFixtures $Name))
    }

    # Fails (never skips) when the real parser is not installed with the pinned hash.
    function script:Assert-RealParserInstalled {
        $path = Get-DacKustoInstallPath -RepoRoot $RealRepo
        if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or (Get-DacFileSha256 -Path $path) -cne $DacKustoDllSha256) {
            throw "These tests need the real Kusto.Language parser. Run ./scripts/install-kusto-language.ps1 first."
        }
    }

    # Every line of the text that starts with '::' (after any whitespace) gets
    # '[cmd]' in front, as in rule-layout.Tests.ps1, so no captured line can become a
    # workflow command on a runner.
    function script:Protect-WorkflowCommand([AllowNull()] [object[]] $Text) {
        @($Text | ForEach-Object { [string]$_ -split '\r?\n' } | ForEach-Object { $_ -replace '\A(\s*)::', '$1[cmd]::' })
    }

    # Runs an entry script in a child pwsh; returns defanged output and exit code.
    # GITHUB_ACTIONS is always set for the child ($null unsets it); the parent's
    # value is restored afterwards.
    function script:Invoke-KqlScript([string[]] $Arguments, [AllowNull()] $GitHubActions = $null, [string] $Script = $EntryScript) {
        $saved = [Environment]::GetEnvironmentVariable('GITHUB_ACTIONS')
        try {
            if ($null -eq $GitHubActions) {
                [Environment]::SetEnvironmentVariable('GITHUB_ACTIONS', [NullString]::Value)
            }
            else {
                [Environment]::SetEnvironmentVariable('GITHUB_ACTIONS', [string]$GitHubActions)
            }
            $raw = & $Pwsh -NoProfile -File $Script @Arguments 2>&1 | Out-String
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

    # Writes tests/fixtures/valid-rule.yaml to $Path with its query block replaced by
    # $Query (a literal block scalar, indented two spaces). $null drops the query.
    # Untyped $Query: a [string] parameter would turn $null into ''.
    function script:New-KqlRule([string] $Path, [AllowNull()] $Query) {
        $template = [IO.File]::ReadAllText($ValidRulePath).Replace("`r`n", "`n")
        $pattern = '(?ms)^query: \|\n.*?(?=^entityMappings:)'
        if (-not [regex]::IsMatch($template, $pattern)) { throw 'valid-rule.yaml no longer has the expected query block' }
        $block = if ($null -eq $Query) { '' } else {
            $lines = $Query.Replace("`r`n", "`n").TrimEnd("`n") -split "`n" | ForEach-Object { if ($_) { "  $_" } else { '' } }
            "query: |`n" + ($lines -join "`n") + "`n"
        }
        $text = [regex]::Replace($template, $pattern, { param($m) $block })
        New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
        [IO.File]::WriteAllText($Path, $text, [Text.UTF8Encoding]::new($false))
    }

    function script:Get-BytesSha256([byte[]] $Bytes) {
        [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($Bytes))
    }

    # Builds a zip shaped like a .nupkg and returns its SHA-256. -Entries maps entry
    # name -> bytes.
    function script:New-FakePackage([string] $Path, [System.Collections.IDictionary] $Entries) {
        $zip = [System.IO.Compression.ZipFile]::Open($Path, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            $all = [ordered]@{ 'Microsoft.Azure.Kusto.Language.nuspec' = [Text.Encoding]::UTF8.GetBytes('<package />') }
            foreach ($key in $Entries.Keys) { $all[$key] = $Entries[$key] }
            foreach ($name in $all.Keys) {
                $stream = $zip.CreateEntry($name).Open()
                try { $stream.Write($all[$name], 0, $all[$name].Length) }
                finally { $stream.Dispose() }
            }
        }
        finally { $zip.Dispose() }
        return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
    }

    function script:Invoke-Install([string] $PackageSha256 = $script:GoodPackageSha256, [string] $DllSha256 = $script:GoodDllSha256) {
        Install-DacKustoLanguage -RepoRoot $script:Repo -PackageSha256 $PackageSha256 -DllSha256 $DllSha256 -TempRoot $script:TempRoot
    }

    # Files left anywhere under the install folder (the DLL or a staging file).
    function script:Get-InstallFolderFile {
        $dir = Split-Path -Parent $script:InstallPath
        if (-not (Test-Path -LiteralPath $dir)) { return @() }
        return @(Get-ChildItem -LiteralPath $dir -File -Force)
    }
}

Describe 'rule-kql.ps1' {

    BeforeEach {
        $id = [guid]::NewGuid().ToString('N')
        $script:Repo = Join-Path $TestDrive "repo-$id"
        $script:TempRoot = Join-Path $TestDrive "temp-$id"
        New-Item -ItemType Directory -Path $script:Repo, $script:TempRoot | Out-Null
        $script:InstallPath = Get-DacKustoInstallPath -RepoRoot $script:Repo

        $script:GoodDll = [Text.Encoding]::UTF8.GetBytes("fake Kusto.Language.dll $id")
        $script:GoodDllSha256 = Get-BytesSha256 $script:GoodDll
        $script:GoodPackage = Join-Path $TestDrive "good-$id.nupkg"
        $script:GoodPackageSha256 = New-FakePackage $script:GoodPackage ([ordered]@{
                'lib/net6.0/Kusto.Language.dll'         = $script:GoodDll
                'lib/netstandard2.0/Kusto.Language.dll' = [Text.Encoding]::UTF8.GetBytes('other framework')
            })

        # What the mocked download serves, and where it was asked to write.
        $script:ServedPackage = $script:GoodPackage
        $script:DownloadCalls = [System.Collections.Generic.List[object]]::new()
        Mock Invoke-DacDownload {
            $script:DownloadCalls.Add([pscustomobject]@{ Uri = $Uri; OutFile = $OutFile })
            Copy-Item -LiteralPath $script:ServedPackage -Destination $OutFile
        }
        Mock Open-DacZipArchive { [System.IO.Compression.ZipFile]::OpenRead($Path) }
    }

    Describe 'Install-DacKustoLanguage' {

        It 'does not download when the DLL is already installed with the right hash' {
            New-Item -ItemType Directory -Path (Split-Path -Parent $InstallPath) -Force | Out-Null
            [IO.File]::WriteAllBytes($InstallPath, $GoodDll)

            $result = Invoke-Install

            $result.Status | Should -Be 'AlreadyInstalled'
            $result.Error | Should -BeNullOrEmpty
            $result.Messages -join "`n" | Should -Match 'already installed'
            Should -Invoke Invoke-DacDownload -Times 0 -Exactly
            [IO.File]::ReadAllBytes($InstallPath) | Should -Be $GoodDll
        }

        It 'installs the DLL when it is missing' {
            $result = Invoke-Install

            $result.Status | Should -Be 'Installed'
            $result.Error | Should -BeNullOrEmpty
            $result.InstallPath | Should -Be $InstallPath
            Should -Invoke Invoke-DacDownload -Times 1 -Exactly
            [IO.File]::ReadAllBytes($InstallPath) | Should -Be $GoodDll
            @(Get-InstallFolderFile).Name | Should -Be @('Kusto.Language.dll')
        }

        It 'replaces an installed DLL that has the wrong hash' {
            New-Item -ItemType Directory -Path (Split-Path -Parent $InstallPath) -Force | Out-Null
            [IO.File]::WriteAllBytes($InstallPath, [Text.Encoding]::UTF8.GetBytes('wrong dll'))
            $wrongSha256 = Get-BytesSha256 ([Text.Encoding]::UTF8.GetBytes('wrong dll'))

            $result = Invoke-Install

            $result.Status | Should -Be 'Installed'
            $text = $result.Messages -join "`n"
            $text | Should -Match 'wrong SHA-256'
            $text | Should -Match $GoodDllSha256
            $text | Should -Match $wrongSha256
            [IO.File]::ReadAllBytes($InstallPath) | Should -Be $GoodDll
        }

        It 'deletes a wrong DLL even when the download then fails' {
            New-Item -ItemType Directory -Path (Split-Path -Parent $InstallPath) -Force | Out-Null
            [IO.File]::WriteAllBytes($InstallPath, [Text.Encoding]::UTF8.GetBytes('wrong dll'))
            Mock Invoke-DacDownload { throw 'simulated network failure' }

            $result = Invoke-Install

            $result.Status | Should -Be 'Failed'
            $result.Error | Should -Match 'simulated network failure'
            Test-Path -LiteralPath $InstallPath | Should -BeFalse
        }

        It 'fails without downloading when a wrong DLL cannot be deleted' {
            New-Item -ItemType Directory -Path (Split-Path -Parent $InstallPath) -Force | Out-Null
            [IO.File]::WriteAllBytes($InstallPath, [Text.Encoding]::UTF8.GetBytes('wrong dll'))
            Mock Remove-Item { throw 'simulated: file is in use' } -ParameterFilter { $LiteralPath -contains $script:InstallPath }

            $result = Invoke-Install

            $result.Status | Should -Be 'Failed'
            $result.Error | Should -Match 'close other PowerShell windows and rerun'
            Should -Invoke Invoke-DacDownload -Times 0 -Exactly
        }

        It 'fails on a wrong package hash and never opens the package' {
            # The served package is valid in every other way: its DLL matches the expected
            # DLL hash, so only the package hash check can stop it.
            $expected = 'A' * 64

            $result = Invoke-Install -PackageSha256 $expected

            $result.Status | Should -Be 'Failed'
            $result.Error | Should -Match 'Package SHA-256 mismatch'
            $result.Error | Should -Match $expected
            $result.Error | Should -Match $GoodPackageSha256
            Should -Invoke Open-DacZipArchive -Times 0 -Exactly
            Test-Path -LiteralPath $InstallPath | Should -BeFalse
            @(Get-InstallFolderFile).Count | Should -Be 0
        }

        It 'fails when the package has no <Case>' -ForEach @(
            @{ Case = 'net6.0 DLL at all'; Entries = [ordered]@{ 'lib/netstandard2.0/Kusto.Language.dll' = [byte[]](1, 2, 3) } }
            @{ Case = 'exact-case net6.0 entry'; Entries = [ordered]@{ 'lib/NET6.0/kusto.language.dll' = [byte[]](1, 2, 3) } }
        ) {
            $package = Join-Path $TestDrive "nodll-$([guid]::NewGuid().ToString('N')).nupkg"
            $packageSha256 = New-FakePackage $package $Entries
            $script:ServedPackage = $package

            $result = Invoke-Install -PackageSha256 $packageSha256

            $result.Status | Should -Be 'Failed'
            $result.Error | Should -Match 'does not contain exactly one lib/net6\.0/Kusto\.Language\.dll \(found 0\)'
            Test-Path -LiteralPath $InstallPath | Should -BeFalse
        }

        It 'fails on a right package hash with a wrong DLL hash and installs nothing' {
            $package = Join-Path $TestDrive "baddll-$([guid]::NewGuid().ToString('N')).nupkg"
            $badDll = [Text.Encoding]::UTF8.GetBytes('tampered dll')
            $packageSha256 = New-FakePackage $package ([ordered]@{ 'lib/net6.0/Kusto.Language.dll' = $badDll })
            $script:ServedPackage = $package

            $result = Invoke-Install -PackageSha256 $packageSha256

            $result.Status | Should -Be 'Failed'
            $result.Error | Should -Match 'DLL SHA-256 mismatch'
            $result.Error | Should -Match $GoodDllSha256
            $result.Error | Should -Match (Get-BytesSha256 $badDll)
            Test-Path -LiteralPath $InstallPath | Should -BeFalse
            @(Get-InstallFolderFile).Count | Should -Be 0
        }

        It 'fails when the download fails and installs nothing' {
            Mock Invoke-DacDownload { throw 'simulated network failure' }

            $result = Invoke-Install

            $result.Status | Should -Be 'Failed'
            $result.Error | Should -Match 'Download of https://\S+ failed: simulated network failure'
            Test-Path -LiteralPath $InstallPath | Should -BeFalse
            @(Get-InstallFolderFile).Count | Should -Be 0
        }

        It 'removes its temp folder after <Case>' -ForEach @(
            @{ Case = 'success'; Expected = 'Installed'; PackageSha256 = $null; DllSha256 = $null }
            @{ Case = 'a wrong package hash'; Expected = 'Failed'; PackageSha256 = 'A' * 64; DllSha256 = $null }
            @{ Case = 'a wrong DLL hash'; Expected = 'Failed'; PackageSha256 = $null; DllSha256 = 'B' * 64 }
        ) {
            $params = @{}
            if ($PackageSha256) { $params.PackageSha256 = $PackageSha256 }
            if ($DllSha256) { $params.DllSha256 = $DllSha256 }

            $result = Invoke-Install @params

            $result.Status | Should -Be $Expected
            # The download really went into a folder under TempRoot...
            $DownloadCalls.Count | Should -Be 1
            Split-Path -Parent (Split-Path -Parent $DownloadCalls[0].OutFile) | Should -Be $TempRoot
            # ...and nothing is left there.
            @(Get-ChildItem -LiteralPath $TempRoot -Force).Count | Should -Be 0
        }

        It 'removes its temp folder after a failed download' {
            Mock Invoke-DacDownload {
                $script:DownloadCalls.Add([pscustomobject]@{ Uri = $Uri; OutFile = $OutFile })
                [IO.File]::WriteAllText($OutFile, 'partial')
                throw 'simulated network failure'
            }

            $result = Invoke-Install

            $result.Status | Should -Be 'Failed'
            Split-Path -Parent (Split-Path -Parent $DownloadCalls[0].OutFile) | Should -Be $TempRoot
            @(Get-ChildItem -LiteralPath $TempRoot -Force).Count | Should -Be 0
        }
    }

    Describe 'Version constant' {

        It 'gives the exact nuget.org URL and install path for the pinned version' {
            Get-DacKustoPackageUrl | Should -BeExactly 'https://api.nuget.org/v3-flatcontainer/microsoft.azure.kusto.language/12.4.1/microsoft.azure.kusto.language.12.4.1.nupkg'
            Get-DacKustoInstallPath -RepoRoot $Repo |
                Should -Be (Join-Path $Repo 'build' 'tools' 'kusto-language' '12.4.1' 'Kusto.Language.dll')
        }

        It 'takes the version in the download URL and install path from $DacKustoPackageVersion' {
            # Shadows the constant for this test only.
            $DacKustoPackageVersion = '9.9.9-Test'

            $result = Invoke-Install

            $result.Status | Should -Be 'Installed'
            $DownloadCalls[0].Uri | Should -BeExactly 'https://api.nuget.org/v3-flatcontainer/microsoft.azure.kusto.language/9.9.9-test/microsoft.azure.kusto.language.9.9.9-test.nupkg'
            $expectedPath = Join-Path $Repo 'build' 'tools' 'kusto-language' '9.9.9-Test' 'Kusto.Language.dll'
            $result.InstallPath | Should -Be $expectedPath
            Test-Path -LiteralPath $expectedPath -PathType Leaf | Should -BeTrue
        }
    }
}

# Outside the Describe above, so Invoke-DacDownload is the real function here.
Describe 'Invoke-DacDownload' {

    It 'refuses a non-HTTPS URL before any request' {
        Mock Invoke-WebRequest { throw 'must not be called' }

        { Invoke-DacDownload -Uri 'http://api.nuget.org/x.nupkg' -OutFile (Join-Path $TestDrive 'x') } |
            Should -Throw '*anything but HTTPS*'
        Should -Invoke Invoke-WebRequest -Times 0 -Exactly
    }
}

# ======================================================================
# Loading the parser
# ======================================================================

Describe 'Import-DacKustoLanguage without a usable DLL' {
    BeforeEach {
        $script:FakeRepo = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $FakeRepo | Out-Null
        Mock Add-Type { throw 'Add-Type must not be called' }
    }

    It 'fails with the install command when the DLL is missing, and never calls Add-Type' {
        $result = Import-DacKustoLanguage -RepoRoot $FakeRepo

        $result.Loaded | Should -BeFalse
        $result.Error | Should -BeLike '*not found at build/tools/kusto-language/12.4.1/Kusto.Language.dll*'
        $result.Error | Should -BeLike '*Run ./scripts/install-kusto-language.ps1*'
        Should -Invoke Add-Type -Times 0 -Exactly
    }

    It 'fails with expected and actual hash when the DLL is wrong, and never calls Add-Type' {
        $path = Get-DacKustoInstallPath -RepoRoot $FakeRepo
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
        [IO.File]::WriteAllText($path, 'not the real dll')
        $actual = Get-DacFileSha256 -Path $path

        $result = Import-DacKustoLanguage -RepoRoot $FakeRepo

        $result.Loaded | Should -BeFalse
        $result.Error | Should -BeLike "*wrong SHA-256 (expected $DacKustoDllSha256, actual $actual)*"
        $result.Error | Should -BeLike '*Run ./scripts/install-kusto-language.ps1*'
        Should -Invoke Add-Type -Times 0 -Exactly
    }
}

Describe 'Import-DacKustoLanguage with the real parser' {
    BeforeAll {
        Assert-RealParserInstalled
    }

    It 'loads the installed parser' {
        $result = Import-DacKustoLanguage -RepoRoot $RealRepo

        $result.Error | Should -BeNullOrEmpty
        $result.Loaded | Should -BeTrue
        'Kusto.Language.KustoCode' -as [type] | Should -Not -BeNullOrEmpty
    }

    It 'fails when the Kusto.Language already loaded does not have the expected hash' {
        # A fake DLL whose hash we pass as the expected one; Add-Type is a no-op, so
        # the KustoCode type in this session is still the real parser.
        $fakeRepo = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $path = Get-DacKustoInstallPath -RepoRoot $fakeRepo
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
        [IO.File]::WriteAllText($path, 'a different dll')
        $fakeSha256 = Get-DacFileSha256 -Path $path
        Mock Add-Type { }

        $result = Import-DacKustoLanguage -RepoRoot $fakeRepo -DllSha256 $fakeSha256

        $result.Loaded | Should -BeFalse
        $result.Error | Should -BeLike "*has SHA-256 $DacKustoDllSha256, not the pinned $fakeSha256*"
        $result.Error | Should -BeLike '*Open a new PowerShell window and rerun.*'
        Should -Invoke Add-Type -Times 1 -Exactly
    }
}

# ======================================================================
# Checking one query
# ======================================================================

Describe 'Test-DacKqlQuery' {
    BeforeAll {
        Assert-RealParserInstalled
        $load = Import-DacKustoLanguage -RepoRoot $RealRepo
        if (-not $load.Loaded) { throw "The real Kusto.Language parser did not load: $($load.Error)" }
    }

    It '<Name> passes' -ForEach @(
        @{ Name = '01-valid.kql' }
        @{ Name = '06-ends-comment.kql' }
        @{ Name = '07-ends-semicolon.kql' }
    ) {
        @(Test-DacKqlQuery -Query (Get-KqlFixture $Name) -File 'x.yaml').Count | Should -Be 0
    }

    It '<Name> reports <Expected>' -ForEach @(
        @{ Name = '02-missing-paren.kql'; Expected = 'line 3, column 44: Expected: ) (KS005)' }
        @{ Name = '03-operator-typo.kql'; Expected = 'line 2, column 3: Query operator expected. (KS176), and 1 more' }
        @{ Name = '04-unfinished.kql'; Expected = 'line 2, column 19: Missing expression (KS006)' }
        @{ Name = '05-open-string.kql'; Expected = 'line 3, column 48: Missing: " (KS001)' }
        @{ Name = '08-only-let.kql'; Expected = 'query does not end with an expression that returns results (its last statement is a let statement)' }
        @{ Name = '09-command.kql'; Expected = "query is a management command (Kind 'Command'), not a query; a rule must run a query" }
        @{ Name = '11-only-comment.kql'; Expected = 'query does not end with an expression that returns results (it contains only comments or whitespace)' }
    ) {
        $problems = @(Test-DacKqlQuery -Query (Get-KqlFixture $Name) -File 'detections/execution/x.yaml')

        $problems.Count | Should -Be 1
        $problems[0].File | Should -BeExactly 'detections/execution/x.yaml'
        $problems[0].Field | Should -BeExactly 'query'
        $problems[0].Message | Should -BeExactly $Expected
    }

    It 'known gap: 10-column-typo.kql passes, because the check is syntax only and knows no columns' {
        @(Test-DacKqlQuery -Query (Get-KqlFixture '10-column-typo.kql') -File 'x.yaml').Count | Should -Be 0
    }

    It 'gives the same line and column for a CRLF copy of <Name>' -ForEach @(
        @{ Name = '02-missing-paren.kql' }
        @{ Name = '03-operator-typo.kql' }
        @{ Name = '05-open-string.kql' }
    ) {
        $lf = Get-KqlFixture $Name
        $crlf = $lf.Replace("`n", "`r`n")
        $crlf | Should -Match "`r`n"

        $fromLf = @(Test-DacKqlQuery -Query $lf -File 'x.yaml')
        $fromCrlf = @(Test-DacKqlQuery -Query $crlf -File 'x.yaml')

        $fromLf.Count | Should -Be 1
        $fromCrlf.Count | Should -Be 1
        $fromCrlf[0].Message | Should -BeExactly $fromLf[0].Message
    }

    It 'reports "<Expected>" for <Case>' -ForEach @(
        @{ Case = 'null'; Query = $null; Expected = 'query is empty' }
        @{ Case = 'an empty string'; Query = ''; Expected = 'query is empty' }
        @{ Case = 'whitespace only'; Query = "  `n`t `r`n"; Expected = 'query is empty' }
        @{ Case = 'a number'; Query = 42; Expected = 'query must be a string, got a number' }
        @{ Case = 'a boolean'; Query = $true; Expected = 'query must be a string, got a boolean' }
        @{ Case = 'a list'; Query = [System.Collections.Generic.List[object]]@('SecurityEvent', '| count'); Expected = 'query must be a string, got a list' }
        @{ Case = 'a mapping'; Query = [ordered]@{ text = 'SecurityEvent' }; Expected = 'query must be a string, got a mapping' }
    ) {
        $problems = @(Test-DacKqlQuery -Query $Query -File 'x.yaml')

        $problems.Count | Should -Be 1
        $problems[0].Field | Should -BeExactly 'query'
        $problems[0].Message | Should -BeExactly $Expected
    }
}

# ======================================================================
# test-rule-kql.ps1, end to end in child processes
# ======================================================================

Describe 'test-rule-kql.ps1' {
    BeforeAll {
        Assert-RealParserInstalled
    }

    BeforeEach {
        $script:Tree = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:Detections = Join-Path $Tree 'detections'
        New-Item -ItemType Directory -Path $Detections | Out-Null
    }

    It 'passes one valid rule' {
        New-KqlRule (Join-Path $Detections 'execution' 'T1059.001-valid.yaml') (Get-KqlFixture '01-valid.kql')

        $run = Invoke-KqlScript -Arguments @('-Path', $Detections)

        $run.ExitCode | Should -Be 0
        $run.Output | Should -Match '(?m)^KQL OK: 1 rule file\(s\) checked\.$'
    }

    It 'reports one broken rule with line, column and code' {
        New-KqlRule (Join-Path $Detections 'execution' 'T1059.001-broken.yaml') (Get-KqlFixture '02-missing-paren.kql')

        $run = Invoke-KqlScript -Arguments @('-Path', $Detections)

        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match '(?m)T1059\.001-broken\.yaml: query: line 3, column 44: Expected: \) \(KS005\)$'
        $run.Output | Should -Match '(?m)^1 problem\(s\) found\.$'
    }

    It 'reports every broken rule, not just the first' {
        New-KqlRule (Join-Path $Detections 'execution' 'T1059.001-a-typo.yaml') (Get-KqlFixture '03-operator-typo.kql')
        New-KqlRule (Join-Path $Detections 'execution' 'T1059.001-b-let.yaml') (Get-KqlFixture '08-only-let.kql')
        New-KqlRule (Join-Path $Detections 'execution' 'T1059.001-c-valid.yaml') (Get-KqlFixture '01-valid.kql')

        $run = Invoke-KqlScript -Arguments @('-Path', $Detections)

        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match '(?m)T1059\.001-a-typo\.yaml: query: line 2, column 3: Query operator expected\. \(KS176\), and 1 more$'
        $run.Output | Should -Match '(?m)T1059\.001-b-let\.yaml: query: query does not end with an expression that returns results \(its last statement is a let statement\)$'
        $run.Output | Should -Not -Match 'c-valid'
        $run.Output | Should -Match '(?m)^2 problem\(s\) found\.$'
    }

    It 'reports unreadable YAML as a (yaml) problem' {
        $path = Join-Path $Detections 'execution' 'T1059.001-bad-yaml.yaml'
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
        [IO.File]::WriteAllText($path, "id: [unclosed`nquery: |`n  SecurityEvent`n")

        $run = Invoke-KqlScript -Arguments @('-Path', $Detections)

        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match '(?m)T1059\.001-bad-yaml\.yaml: \(yaml\): '
        $run.Output | Should -Match '(?m)^1 problem\(s\) found\.$'
    }

    It 'reports a rule without a query' {
        New-KqlRule (Join-Path $Detections 'execution' 'T1059.001-no-query.yaml') $null

        $run = Invoke-KqlScript -Arguments @('-Path', $Detections)

        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match '(?m)T1059\.001-no-query\.yaml: query: query is missing$'
    }

    It 'checks a .yml file passed by name instead of dropping it' {
        $path = Join-Path $Detections 'execution' 'T1059.001-named.yml'
        New-KqlRule $path (Get-KqlFixture '09-command.kql')

        $run = Invoke-KqlScript -Arguments @('-Path', $path)

        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match "(?m)T1059\.001-named\.yml: query: query is a management command"
    }

    It 'says so and passes when there are no rule files' {
        $run = Invoke-KqlScript -Arguments @('-Path', $Detections)

        $run.ExitCode | Should -Be 0
        $run.Output | Should -Match '(?m)^No rule files found under '
    }

    It 'adds one error annotation per problem, after its plain line, when GITHUB_ACTIONS is true' {
        New-KqlRule (Join-Path $Detections 'execution' 'T1059.001-broken.yaml') (Get-KqlFixture '02-missing-paren.kql')

        $run = Invoke-KqlScript -Arguments @('-Path', $Detections) -GitHubActions 'true'

        $run.ExitCode | Should -Be 1
        $index = [array]::FindIndex([string[]]$run.Lines, [Predicate[string]] { param($l) $l -match 'T1059\.001-broken\.yaml: query: line 3' })
        $index | Should -BeGreaterOrEqual 0
        $run.Lines[$index + 1] | Should -Match '^\[cmd\]::error file=\S*T1059\.001-broken\.yaml,line=1,title=kql%3A query::line 3, column 44: Expected: \) \(KS005\)$'
        @($run.Lines | Where-Object { $_ -match '^\[cmd\]::' }).Count | Should -Be 1
    }

    It 'prints no workflow command when GITHUB_ACTIONS is unset' {
        New-KqlRule (Join-Path $Detections 'execution' 'T1059.001-broken.yaml') (Get-KqlFixture '02-missing-paren.kql')

        $run = Invoke-KqlScript -Arguments @('-Path', $Detections)

        $run.ExitCode | Should -Be 1
        @($run.Lines | Where-Object { $_ -match '^\s*\[cmd\]::' }).Count | Should -Be 0
    }

    Context 'in a repo copy without a usable parser' {
        BeforeEach {
            # A copy of the scripts in a repo with an empty detections/ folder and no
            # build/, so the entry script looks for the parser there.
            $script:CopyRepo = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $scripts = Join-Path $CopyRepo 'scripts'
            New-Item -ItemType Directory -Path $scripts, (Join-Path $CopyRepo 'detections') | Out-Null
            foreach ($name in 'test-rule-kql.ps1', 'rule-kql.ps1', 'rule-converter.ps1') {
                Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $scripts
            }
            $script:CopyEntry = Join-Path $scripts 'test-rule-kql.ps1'
        }

        It 'fails with the install command when the parser is missing, even with no rule files' {
            $run = Invoke-KqlScript -Arguments @() -Script $CopyEntry

            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'Kusto\.Language parser not found at build/tools/kusto-language/12\.4\.1/Kusto\.Language\.dll\. Run \./scripts/install-kusto-language\.ps1'
            $run.Output | Should -Not -Match 'No rule files found'
        }

        It 'fails when the parser has the wrong hash, even with no rule files' {
            $path = Get-DacKustoInstallPath -RepoRoot $CopyRepo
            New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
            [IO.File]::WriteAllText($path, 'not the real dll')

            $run = Invoke-KqlScript -Arguments @() -Script $CopyEntry

            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'has the wrong SHA-256 \(expected [0-9A-F]{64}, actual [0-9A-F]{64}\)'
            $run.Output | Should -Not -Match 'No rule files found'
        }
    }
}
