#Requires -Version 7.4
<#
.SYNOPSIS
    Helpers for install-kusto-language.ps1 and test-rule-kql.ps1: install the pinned,
    hash-checked Kusto.Language parser, load it, and check rule queries with it.

.DESCRIPTION
    Dot-source this file; do not run it directly. Loading it only defines constants
    and functions: it reads no files, writes no files and prints nothing, so the
    Pester tests can dot-source it safely.

    Install-DacKustoLanguage puts exactly one file in place:
        build/tools/kusto-language/<version>/Kusto.Language.dll
    It is taken from lib/net6.0/ of the Microsoft.Azure.Kusto.Language package on
    nuget.org. Both the package and the DLL must match the SHA-256 values pinned
    below; the package hash is checked before the package is opened. Installing
    never loads the DLL.

    Import-DacKustoLanguage loads the installed DLL, only after checking its SHA-256,
    and then checks that the loaded Kusto.Language types really come from a file
    with that hash.

    Test-DacKqlQuery checks one query text: syntax only, no schema. It finds
    syntax errors, management commands and queries that return no results. It
    does not know table or column names.

    Errors are not thrown to the caller. Install-DacKustoLanguage and
    Import-DacKustoLanguage return result objects; Test-DacKqlQuery returns problem
    objects (File, Field, Message). Printing and exit codes are left to the entry
    scripts.

    This file dot-sources rule-converter.ps1 for New-DacProblem, so all tools build
    problems the same way. Loading rule-converter.ps1 only defines functions, so the
    installer still works without the powershell-yaml module.

    StrictMode and ErrorActionPreference are set by the entry script, not here.
#>

. (Join-Path $PSScriptRoot 'rule-converter.ps1')

# ---------- Constants ----------
# The one place the parser version and its hashes live. Change all four together.

$DacKustoPackageId = 'Microsoft.Azure.Kusto.Language'
$DacKustoPackageVersion = '12.4.1'

# SHA-256 of microsoft.azure.kusto.language.12.4.1.nupkg as served by nuget.org.
# Checked against nuget.org's published catalog packageHash (SHA-512) in the #46 spike.
$DacKustoPackageSha256 = '154C176AC9C1C4AE9CF0BC53B74354C9D35798FF587F81FE6E0005028A0A1961'

# SHA-256 of lib/net6.0/Kusto.Language.dll inside that package. Its Authenticode
# signature was checked (Valid, signed by Microsoft Corporation) in the #46 spike.
$DacKustoDllSha256 = 'C535E9B94FD82870FD91D3B17E6C67B77804B1060D1FDDDD80CF6B5228CDBA7C'

# Zip entry names always use '/' and are compared case-sensitively (ordinal).
$DacKustoDllEntry = 'lib/net6.0/Kusto.Language.dll'
$DacKustoDllFileName = 'Kusto.Language.dll'

# nuget.org V3 package content (PackageBaseAddress/3.0.0) endpoint.
$DacNuGetContentBaseUrl = 'https://api.nuget.org/v3-flatcontainer'

# ---------- Paths and URL ----------

function Get-DacKustoPackageUrl {
    <#
    .SYNOPSIS
        Returns the nuget.org download URL for the pinned package version.

    .DESCRIPTION
        The flat-container endpoint wants the id and version in lowercase.

    .EXAMPLE
        Get-DacKustoPackageUrl
        # https://api.nuget.org/v3-flatcontainer/microsoft.azure.kusto.language/12.4.1/microsoft.azure.kusto.language.12.4.1.nupkg
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $id = $DacKustoPackageId.ToLowerInvariant()
    $version = $DacKustoPackageVersion.ToLowerInvariant()
    return "$DacNuGetContentBaseUrl/$id/$version/$id.$version.nupkg"
}

function Get-DacKustoInstallPath {
    <#
    .SYNOPSIS
        Returns the full path of the installed DLL for the pinned version.

    .EXAMPLE
        Get-DacKustoInstallPath -RepoRoot $repoRoot
        # <repo>/build/tools/kusto-language/12.4.1/Kusto.Language.dll
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $RepoRoot
    )

    return (Join-Path $RepoRoot 'build' 'tools' 'kusto-language' $DacKustoPackageVersion $DacKustoDllFileName)
}

# ---------- Small wrappers (the seams the tests mock) ----------

function Get-DacFileSha256 {
    <#
    .SYNOPSIS
        Returns a file's SHA-256 as uppercase hex.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToUpperInvariant()
}

function Invoke-DacDownload {
    <#
    .SYNOPSIS
        Downloads one HTTPS URL to a file. The only network call in this file.

    .DESCRIPTION
        Refuses anything that is not https://. Invoke-WebRequest also refuses to
        follow an HTTPS -> HTTP redirect by default.

        Timeouts: 30 s to connect, 120 s with no data received.
        Retries: up to 3 more attempts, 5 s apart. Invoke-WebRequest retries only
        HTTP error responses (4xx/5xx), not connection failures such as a DNS error,
        a refused connection or a dropped connection; those fail at once.

        Throws on failure; Install-DacKustoLanguage catches it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Uri,
        [Parameter(Mandatory)] [string] $OutFile
    )

    if (-not $Uri.StartsWith('https://', [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to download over anything but HTTPS: $Uri"
    }

    $ProgressPreference = 'SilentlyContinue'
    $params = @{
        Uri                      = $Uri
        OutFile                  = $OutFile
        ConnectionTimeoutSeconds = 30
        OperationTimeoutSeconds  = 120
        MaximumRetryCount        = 3
        RetryIntervalSec         = 5
        ErrorAction              = 'Stop'
    }
    Invoke-WebRequest @params
}

function Open-DacZipArchive {
    <#
    .SYNOPSIS
        Opens a zip file for reading. The caller must Dispose() the result.

    .DESCRIPTION
        A thin wrapper so the tests can prove a package is never opened before its
        hash is checked.
    #>
    [CmdletBinding()]
    [OutputType([System.IO.Compression.ZipArchive])]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    return [System.IO.Compression.ZipFile]::OpenRead($Path)
}

# ---------- Install ----------

function Install-DacKustoLanguage {
    <#
    .SYNOPSIS
        Makes sure the pinned Kusto.Language.dll is installed under build/tools.

    .DESCRIPTION
        1. DLL present with the expected SHA-256: Status AlreadyInstalled, no network.
        2. DLL present with another SHA-256: it is deleted at once (only that file),
           then installed again. If it cannot be deleted, Status Failed.
        3. Install:
           a. download the package into a new temp folder
           b. check the package SHA-256 BEFORE opening it
           c. copy out only the lib/net6.0/Kusto.Language.dll entry (exact name)
           d. check the DLL SHA-256
           e. copy it next to the install path under a temporary name and rename it
              into place
        The temp folder and any temporary file in the install folder are always
        removed. On failure no new DLL is left at the install path.

        Never loads the DLL.

        -PackageSha256, -DllSha256 and -TempRoot exist for the tests; the entry
        script uses the defaults.

    .OUTPUTS
        [pscustomobject] with:
          Status      'AlreadyInstalled', 'Installed' or 'Failed'
          InstallPath full path of the DLL
          Messages    progress lines (string[])
          Error       the failure message, or $null
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $RepoRoot,

        [string] $PackageSha256 = $DacKustoPackageSha256,

        [string] $DllSha256 = $DacKustoDllSha256,

        [string] $TempRoot = [System.IO.Path]::GetTempPath()
    )

    $installPath = Get-DacKustoInstallPath -RepoRoot $RepoRoot
    $installLabel = [System.IO.Path]::GetRelativePath($RepoRoot, $installPath).Replace('\', '/')
    $expectedPackage = $PackageSha256.ToUpperInvariant()
    $expectedDll = $DllSha256.ToUpperInvariant()
    $messages = [System.Collections.Generic.List[string]]::new()

    $newResult = {
        param([string] $Status, [string] $ErrorMessage)
        [pscustomobject]@{
            Status      = $Status
            InstallPath = $installPath
            Messages    = $messages.ToArray()
            Error       = $ErrorMessage
        }
    }

    # ---------- Already installed? ----------
    if (Test-Path -LiteralPath $installPath -PathType Leaf) {
        $actual = Get-DacFileSha256 -Path $installPath
        if ($actual -ceq $expectedDll) {
            $messages.Add("Kusto.Language $DacKustoPackageVersion is already installed at $installLabel (SHA-256 verified).")
            return (& $newResult 'AlreadyInstalled' $null)
        }

        $messages.Add("Existing $installLabel has the wrong SHA-256 (expected $expectedDll, actual $actual); deleting it and reinstalling.")
        try {
            Remove-Item -LiteralPath $installPath -Force -ErrorAction Stop
        }
        catch {
            return (& $newResult 'Failed' ("Could not delete $installLabel, which has the wrong SHA-256: $($_.Exception.Message) " +
                    'Another PowerShell session may have it loaded: close other PowerShell windows and rerun.'))
        }
    }

    # ---------- Install ----------
    $id = $DacKustoPackageId.ToLowerInvariant()
    $version = $DacKustoPackageVersion.ToLowerInvariant()
    $packageName = "$id.$version.nupkg"
    $tempDir = Join-Path $TempRoot ('dac-kusto-' + [guid]::NewGuid().ToString('N'))
    $stagingPath = $null

    try {
        New-Item -ItemType Directory -Path $tempDir -ErrorAction Stop | Out-Null

        # a. Download
        $url = Get-DacKustoPackageUrl
        $packagePath = Join-Path $tempDir $packageName
        $messages.Add("Downloading $url")
        try {
            Invoke-DacDownload -Uri $url -OutFile $packagePath
        }
        catch {
            throw "Download of $url failed: $($_.Exception.Message)"
        }
        if (-not (Test-Path -LiteralPath $packagePath -PathType Leaf)) {
            throw "Download of $url produced no file."
        }

        # b. Package hash, before the package is opened
        $actualPackage = Get-DacFileSha256 -Path $packagePath
        if ($actualPackage -cne $expectedPackage) {
            throw "Package SHA-256 mismatch for ${packageName}: expected $expectedPackage, actual $actualPackage. The package was not opened."
        }

        # c. Copy out only the one entry; its name is never used as a path.
        $dllTempPath = Join-Path $tempDir $DacKustoDllFileName
        try {
            $zip = Open-DacZipArchive -Path $packagePath
        }
        catch {
            throw "$packageName could not be opened as a zip file: $($_.Exception.Message)"
        }
        try {
            $entries = @($zip.Entries | Where-Object { $_.FullName -ceq $DacKustoDllEntry })
            if ($entries.Count -ne 1) {
                throw "$packageName does not contain exactly one $DacKustoDllEntry (found $($entries.Count))."
            }
            $source = $entries[0].Open()
            try {
                $target = [System.IO.File]::Create($dllTempPath)
                try { $source.CopyTo($target) }
                finally { $target.Dispose() }
            }
            finally { $source.Dispose() }
        }
        finally {
            $zip.Dispose()
        }

        # d. DLL hash
        $actualDll = Get-DacFileSha256 -Path $dllTempPath
        if ($actualDll -cne $expectedDll) {
            throw "DLL SHA-256 mismatch for $DacKustoDllEntry in ${packageName}: expected $expectedDll, actual $actualDll."
        }

        # e. Into place: copy under a temporary name in the install folder (same
        # volume), check it again, then rename.
        $installDir = Split-Path -Parent $installPath
        New-Item -ItemType Directory -Path $installDir -Force -ErrorAction Stop | Out-Null
        $stagingPath = Join-Path $installDir ($DacKustoDllFileName + '.' + [guid]::NewGuid().ToString('N') + '.tmp')
        Copy-Item -LiteralPath $dllTempPath -Destination $stagingPath -ErrorAction Stop
        $actualStaged = Get-DacFileSha256 -Path $stagingPath
        if ($actualStaged -cne $expectedDll) {
            throw "DLL SHA-256 changed while copying to ${installDir}: expected $expectedDll, actual $actualStaged."
        }
        Move-Item -LiteralPath $stagingPath -Destination $installPath -Force -ErrorAction Stop
        $stagingPath = $null

        $messages.Add("Installed Kusto.Language $DacKustoPackageVersion to $installLabel (SHA-256 $expectedDll).")
        return (& $newResult 'Installed' $null)
    }
    catch {
        return (& $newResult 'Failed' "$($_.Exception.Message) Nothing was installed.")
    }
    finally {
        if ($stagingPath -and (Test-Path -LiteralPath $stagingPath)) {
            Remove-Item -LiteralPath $stagingPath -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $tempDir) {
            Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

# ---------- Load ----------

function Import-DacKustoLanguage {
    <#
    .SYNOPSIS
        Loads the installed Kusto.Language.dll, only if its SHA-256 is the pinned one.

    .DESCRIPTION
        1. The DLL must exist at the install path; otherwise fail and name the install
           command.
        2. Its SHA-256 must be the pinned one; otherwise fail, with expected and actual
           hash, and name the install command. Add-Type is not called in either case.
        3. Add-Type -Path loads it.
        4. The file the loaded Kusto.Language.KustoCode type really came from must
           also have the pinned SHA-256. A session can already hold another copy
           (for example a different version loaded earlier), and .NET will not load a
           second one. Hashes are compared rather than paths, because one file can be
           reached by paths that differ in case or through links. If it does not
           match, or the assembly has no file, fail and say to open a new PowerShell
           window.

        Never fails silently and never skips.

        -DllSha256 exists for the tests; the entry script uses the default.

    .OUTPUTS
        [pscustomobject] with Loaded ($true or $false) and Error (message, or $null).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $RepoRoot,

        [string] $DllSha256 = $DacKustoDllSha256
    )

    $path = Get-DacKustoInstallPath -RepoRoot $RepoRoot
    $label = [System.IO.Path]::GetRelativePath($RepoRoot, $path).Replace('\', '/')
    $expected = $DllSha256.ToUpperInvariant()
    $install = 'Run ./scripts/install-kusto-language.ps1'
    $newSession = 'Open a new PowerShell window and rerun.'
    $fail = { param([string] $Message) [pscustomobject]@{ Loaded = $false; Error = $Message } }

    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return (& $fail "Kusto.Language parser not found at $label. $install to install it.")
    }
    $actual = Get-DacFileSha256 -Path $path
    if ($actual -cne $expected) {
        return (& $fail "Kusto.Language parser at $label has the wrong SHA-256 (expected $expected, actual $actual). $install to replace it.")
    }

    try {
        Add-Type -Path $path -ErrorAction Stop
    }
    catch {
        return (& $fail "Could not load the Kusto.Language parser from ${label}: $($_.Exception.Message) $newSession")
    }

    $type = 'Kusto.Language.KustoCode' -as [type]
    if ($null -eq $type) {
        return (& $fail "Kusto.Language.KustoCode is not available after loading $label. $newSession")
    }
    $location = $type.Assembly.Location
    if ([string]::IsNullOrEmpty($location) -or -not (Test-Path -LiteralPath $location -PathType Leaf)) {
        return (& $fail "The Kusto.Language assembly loaded in this session has no file, so its SHA-256 cannot be checked. $newSession")
    }
    $loaded = Get-DacFileSha256 -Path $location
    if ($loaded -cne $expected) {
        return (& $fail "The Kusto.Language assembly loaded in this session (from $location) has SHA-256 $loaded, not the pinned $expected. $newSession")
    }

    return [pscustomobject]@{ Loaded = $true; Error = $null }
}

# ---------- Check ----------

# Plain names for statements that can end a query but return nothing.
$DacKqlStatementNames = @{
    'LetStatement'             = 'a let statement'
    'SetOptionStatement'       = 'a set statement'
    'QueryParametersStatement' = 'a declare query_parameters statement'
    'AliasStatement'           = 'an alias statement'
    'PatternStatement'         = 'a declare pattern statement'
    'RestrictStatement'        = 'a restrict statement'
}

function Test-DacKqlQuery {
    <#
    .SYNOPSIS
        Checks one rule query with the Kusto.Language parser. Returns at most one
        problem (field 'query'), or nothing.

    .DESCRIPTION
        Checks, in order, stopping at the first that fails:
          1. the query is a string and not empty or whitespace only
          2. it is a query, not a management command such as .show tables
          3. it has no syntax errors. The earliest error by position is reported as
             "line L, column C: <message> (<code>)", plus ", and N more" when there
             are others. Line and column are 1-based within the query text, not the
             rule file. If the position cannot be resolved it is left out.
          4. its last statement is an expression that returns results, not a let (or
             other) statement, and not only comments

        Syntax only: tables, columns and functions are not checked, so a misspelt
        column name passes.

        Needs Import-DacKustoLanguage to have succeeded first. Wrap the call in @().

    .EXAMPLE
        $problems = @(Test-DacKqlQuery -Query $rule['query'] -File 'detections/execution/x.yaml')
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [AllowNull()] [AllowEmptyString()] [object] $Query,

        [Parameter(Mandatory)] [string] $File
    )

    $field = 'query'

    # 1. Empty or not a string
    if ($null -eq $Query) {
        return (New-DacProblem -File $File -Field $field -Message 'query is empty')
    }
    if ($Query -isnot [string]) {
        # Name what YAML produced in YAML terms ("query: [a, b]" is a list).
        # if/elseif, not switch: switch would loop over a list's items.
        $got = if ($Query -is [System.Collections.IDictionary]) { 'a mapping' }
        elseif ($Query -is [System.Collections.IEnumerable]) { 'a list' }
        elseif ($Query -is [bool]) { 'a boolean' }
        elseif ($Query -is [int] -or $Query -is [long] -or $Query -is [double] -or $Query -is [decimal] -or $Query -is [System.Numerics.BigInteger]) { 'a number' }
        else { "a $($Query.GetType().Name)" }
        return (New-DacProblem -File $File -Field $field -Message "query must be a string, got $got")
    }
    if ([string]::IsNullOrWhiteSpace($Query)) {
        return (New-DacProblem -File $File -Field $field -Message 'query is empty')
    }

    try {
        $code = [Kusto.Language.KustoCode]::Parse($Query)
        $diagnostics = @($code.GetSyntaxDiagnostics())
    }
    catch {
        return (New-DacProblem -File $File -Field $field -Message "the KQL parser failed on this query: $($_.Exception.Message)")
    }

    # 2. Management command
    if ($code.Kind -ne 'Query') {
        return (New-DacProblem -File $File -Field $field -Message "query is a management command (Kind '$($code.Kind)'), not a query; a rule must run a query")
    }

    # 3. Syntax errors: earliest by position; errors without a position last.
    $errors = @($diagnostics | Where-Object { $_.Severity -eq 'Error' })
    if ($errors.Count -gt 0) {
        $first = $errors | Sort-Object -Stable -Property @(
            @{ Expression = { if ($_.Start -ge 0) { 0 } else { 1 } } }
            @{ Expression = { $_.Start } }
        ) | Select-Object -First 1

        $where = ''
        $line = 0
        $column = 0
        try {
            if ($first.Start -ge 0 -and $code.TryGetLineAndOffset($first.Start, [ref]$line, [ref]$column)) {
                $where = "line $line, column ${column}: "
            }
        }
        catch {
            $where = ''
        }
        $message = "$where$($first.Message) ($($first.Code))"
        if ($errors.Count -gt 1) {
            $message += ", and $($errors.Count - 1) more"
        }
        return (New-DacProblem -File $File -Field $field -Message $message)
    }

    # 4. Last real statement must be an expression. Each item of Statements is a
    # SeparatedElement wrapper; the statement is its .Element. Missing (zero-width)
    # statements, such as the empty one after a trailing ';', are skipped.
    $last = $null
    $statements = $code.Syntax.PSObject.Properties['Statements']
    if ($null -ne $statements) {
        $list = $statements.Value
        for ($i = 0; $i -lt $list.Count; $i++) {
            $element = $list[$i].Element
            if ($null -ne $element -and $element.Width -gt 0) {
                $last = $element
            }
        }
    }
    if ($null -eq $last) {
        return (New-DacProblem -File $File -Field $field -Message 'query does not end with an expression that returns results (it contains only comments or whitespace)')
    }
    if ($last -isnot [Kusto.Language.Syntax.ExpressionStatement]) {
        $typeName = $last.GetType().Name
        $what = if ($DacKqlStatementNames.ContainsKey($typeName)) { $DacKqlStatementNames[$typeName] } else { "a $typeName" }
        return (New-DacProblem -File $File -Field $field -Message "query does not end with an expression that returns results (its last statement is $what)")
    }
}
