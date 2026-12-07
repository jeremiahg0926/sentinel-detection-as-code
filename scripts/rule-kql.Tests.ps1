#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.1.0' }
<#
    Pester 5 tests for rule-kql.ps1 (the Kusto.Language installer helpers).

    No network: Invoke-DacDownload is always mocked. Each test gets its own fake
    repo root and temp root under $TestDrive, and small fake .nupkg files (real zip
    files) built in $TestDrive. The pinned hashes cannot match fake files, so tests
    pass the fake hashes through -PackageSha256 / -DllSha256.

    Open-DacZipArchive is mocked as a pass-through to the real ZipFile::OpenRead, so
    the tests can count calls without changing what it does.

    The DLL is never loaded; the fake "DLL" is a few bytes of text.

    Run: Invoke-Pester ./scripts/rule-kql.Tests.ps1 -Output Detailed
#>

BeforeAll {
    Set-StrictMode -Version Latest
    . (Join-Path $PSScriptRoot 'rule-kql.ps1')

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
