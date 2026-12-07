#Requires -Version 7.4
<#
.SYNOPSIS
    Helpers for convert-to-arm.ps1: validate detection rule YAML files and build
    one ARM template per rule.

.DESCRIPTION
    Dot-source this file; do not run it directly. Loading it only defines constants
    and functions: it reads no files, writes no files and prints nothing, so the
    Pester tests can dot-source it safely.

    Rule errors are never thrown. Functions that check rules return problem objects
    ([pscustomobject] with File, Field and Message) and leave printing and exit codes
    to the entry script. Wrap every call that returns problems in @() so that zero
    problems is an empty array, not $null.

    Write-DacProblemReport prints problem objects for all three entry scripts
    (convert-to-arm.ps1, test-rule-layout.ps1 and test-rule-kql.ps1), optionally as
    GitHub Actions annotations too. It prints only when called; the entry script
    decides whether annotations are on, so the helper never reads the environment.

    The functions that convert values (ConvertTo-DacIsoDuration,
    Get-DacDurationMinutes) throw only on input the schema has already rejected,
    which means a bug in the caller rather than a rule error.

    The ConvertFrom-Yaml command and the YamlDotNet types come from the
    powershell-yaml module, which the entry script checks for and imports.

    Requires PowerShell 7.4 or later: Test-Json changed schema libraries in 7.4, so
    schema error messages differ on earlier versions.

    StrictMode and ErrorActionPreference are set by the entry script, not here, so
    dot-sourcing this file does not change the caller's session settings.
#>

# ---------- Constants ----------

# Stable API pinned on purpose. 2025-09-01 has no subTechniques property (preview-only),
# so techniques get parent IDs only; sub-techniques stay in the YAML. Changing this
# means changing the techniques mapping too. Decision to be recorded as ADR 7 (planned).
$DacAlertRuleApiVersion = '2025-09-01'

$DacTriggerOperatorMap = @{
    gt = 'GreaterThan'
    lt = 'LessThan'
    eq = 'Equal'
    ne = 'NotEqual'
}

# Defaults for omitted optional fields. These match docs/rule-format.md and the
# schema $comments.
$DacDefaultEnabled              = $true
$DacDefaultSuppressionEnabled   = $false
$DacDefaultSuppressionDuration  = '5h'
$DacDefaultCreateIncident       = $true
$DacDefaultGroupingEnabled      = $false
$DacDefaultReopenClosedIncident = $false
$DacDefaultLookbackDuration     = '5h'
$DacDefaultMatchingMethod       = 'AllEntities'

# Limits ARM enforces that the schema does not check. No range is checked for
# triggerThreshold beyond the schema's minimum 0, or for lookbackDuration, because
# none is documented.
$DacQueryDurationMinMinutes   = 5L       # 5m
$DacQueryDurationMaxMinutes   = 20160L   # 14d
$DacSuppressionMaxMinutes     = 1440L    # 24h
$DacMaxEntityMappings         = 10
$DacMaxFieldMappingsPerEntity = 3

# Identifiers allowed for each entityType. A best-effort list taken from the Sentinel
# entities reference. Learn says "most but not all" of these identifiers can be used
# in entity mappings, so a rule that passes this check can still fail at deploy time.
# The deployment is the final check.
$DacEntityIdentifiers = @{
    Account       = @('Name', 'FullName', 'NTDomain', 'DnsDomain', 'UPNSuffix', 'Sid', 'AadTenantId',
                      'AadUserId', 'PUID', 'IsDomainJoined', 'DisplayName', 'ObjectGuid')
    Host          = @('DnsDomain', 'NTDomain', 'HostName', 'FullName', 'NetBiosName', 'AzureID', 'OMSAgentID',
                      'OSFamily', 'OSVersion', 'IsDomainJoined')
    IP            = @('Address', 'AddressScope')
    URL           = @('Url')
    DNS           = @('DomainName', 'DnsServerIp', 'HostIpAddress')
    File          = @('Directory', 'Name')
    FileHash      = @('Algorithm', 'Value')
    Process       = @('ProcessId', 'CommandLine', 'ElevationToken', 'CreationTimeUtc')
    RegistryKey   = @('Hive', 'Key')
    RegistryValue = @('Name', 'Value', 'ValueType')
}

# Short duration such as 5m, 1h or 1d. Same as the schema pattern, but with \A and \z
# so a trailing newline does not match.
$DacShortDurationPattern = '\A([1-9][0-9]*)([mhd])\z'

# ---------- Small helpers ----------

function New-DacProblem {
    <#
    .SYNOPSIS
        Returns one problem object: File, Field and Message.

    .PARAMETER File
        Repo-relative path with forward slashes.

    .PARAMETER Field
        Dotted path such as entityMappings[1].fieldMappings[0].identifier, or one of
        (file), (yaml), (schema).

    .EXAMPLE
        New-DacProblem -File 'detections/execution/x.yaml' -Field 'queryPeriod' -Message 'too long'
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $File,
        [Parameter(Mandatory)] [string] $Field,
        [Parameter(Mandatory)] [string] $Message
    )

    [pscustomobject]@{
        File    = $File
        Field   = $Field
        Message = $Message
    }
}

function Get-DacRelativePath {
    <#
    .SYNOPSIS
        Returns a path relative to the repo root, with forward slashes on every OS.

    .EXAMPLE
        Get-DacRelativePath -Path 'C:\repo\detections\x.yaml' -RepoRoot 'C:\repo'
        # detections/x.yaml
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $RepoRoot
    )

    $relative = [System.IO.Path]::GetRelativePath($RepoRoot, $Path)
    return $relative.Replace([System.IO.Path]::DirectorySeparatorChar, '/')
}

function Find-DacRuleFile {
    <#
    .SYNOPSIS
        Expands files and folders into a de-duplicated, ordinal-sorted list of full paths.

    .DESCRIPTION
        Folders are searched recursively for *.yaml files. Files are taken as given,
        whatever their extension. Paths that do not exist are skipped; the entry
        script checks for them first and reports them. Wrap the call in @().

    .EXAMPLE
        Find-DacRuleFile -Path 'detections', 'tests/fixtures/valid-rule.yaml'
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)] [string[]] $Path
    )

    $found = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($item in $Path) {
        if (Test-Path -LiteralPath $item -PathType Container) {
            # Compare the extension rather than using -Filter '*.yaml', which follows
            # Windows wildcard quirks and behaves differently on Linux.
            Get-ChildItem -LiteralPath $item -Recurse -File |
                Where-Object { $_.Extension -ieq '.yaml' } |
                ForEach-Object { [void]$found.Add($_.FullName) }
        }
        elseif (Test-Path -LiteralPath $item -PathType Leaf) {
            [void]$found.Add((Resolve-Path -LiteralPath $item).ProviderPath)
        }
    }

    $sorted = [string[]]@($found)
    [System.Array]::Sort($sorted, [System.StringComparer]::Ordinal)
    # Unrolls on return (zero files returns nothing); callers wrap the call in @().
    return $sorted
}

function Test-DacRuleFileExtension {
    <#
    .SYNOPSIS
        Returns a (file) problem for every *.yml file found when searching folders.

    .DESCRIPTION
        Find-DacRuleFile only picks up *.yaml, so a rule saved as .yml would be
        skipped silently and CI would stay green. This reports each one instead.
        Only folders are searched; files passed by name are taken as given. Results
        are in ordinal path order. Returns problems, or nothing. Wrap the call in @().

    .EXAMPLE
        $problems = @(Test-DacRuleFileExtension -Path 'detections' -RepoRoot $repoRoot)
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string[]] $Path,
        [Parameter(Mandatory)] [string] $RepoRoot
    )

    $found = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($item in $Path) {
        if (Test-Path -LiteralPath $item -PathType Container) {
            Get-ChildItem -LiteralPath $item -Recurse -File |
                Where-Object { $_.Extension -ieq '.yml' } |
                ForEach-Object { [void]$found.Add($_.FullName) }
        }
    }

    $sorted = [string[]]@($found)
    [System.Array]::Sort($sorted, [System.StringComparer]::Ordinal)
    foreach ($misnamed in $sorted) {
        New-DacProblem -File (Get-DacRelativePath -Path $misnamed -RepoRoot $RepoRoot) -Field '(file)' `
            -Message 'rule files must use the .yaml extension; rename to .yaml'
    }
}

function Get-DacYamlExceptionMessage {
    <#
    .SYNOPSIS
        Turns a YAML parser exception into a readable message, with the position when
        YamlDotNet supplies one.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [System.Exception] $Exception
    )

    $exception = $Exception
    # .NET method failures arrive wrapped ("Exception calling ..."); report the real cause.
    if ($exception -is [System.Management.Automation.MethodInvocationException] -and $null -ne $exception.InnerException) {
        $exception = $exception.InnerException
    }
    # Some YamlDotNet scanner errors are a bare System.Exception with no message.
    $detail = if ($exception.GetType() -eq [System.Exception]) {
        'the parser gave no details; check brackets, quotes and indentation'
    }
    else {
        $exception.Message
    }
    # YamlDotNet exceptions carry the position in Start, not in the message.
    $start = $exception.PSObject.Properties['Start']
    if ($null -ne $start -and $null -ne $start.Value) {
        $detail = "line $($start.Value.Line), column $($start.Value.Column): $detail"
    }
    return "YAML parse error: $detail"
}

function ConvertTo-DacIsoDuration {
    <#
    .SYNOPSIS
        Converts a short duration to ISO 8601: Nm -> PTNM, Nh -> PTNH, Nd -> PND.

    .DESCRIPTION
        The number is kept exactly as written: 60m stays PT60M, and is not normalised
        to PT1H. Throws if the value is not a short duration; the schema rejects those
        before this runs.

    .EXAMPLE
        ConvertTo-DacIsoDuration -Value '1d'   # P1D
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Value
    )

    $match = [regex]::Match($Value, $DacShortDurationPattern)
    if (-not $match.Success) {
        throw "Not a short duration: '$Value'."
    }
    $number = $match.Groups[1].Value
    switch -CaseSensitive ($match.Groups[2].Value) {
        'm' { return "PT$($number)M" }
        'h' { return "PT$($number)H" }
        'd' { return "P$($number)D" }
    }
}

function Get-DacDurationMinutes {
    <#
    .SYNOPSIS
        Returns a short duration as a whole number of minutes, for the range checks.

    .DESCRIPTION
        Returns [long]. The schema allows any number of digits, so a value too large
        for [long] returns [long]::MaxValue, which is outside every range check.
        Throws if the value is not a short duration; the schema rejects those before
        this runs.

    .EXAMPLE
        Get-DacDurationMinutes -Value '2h'   # 120
    #>
    [CmdletBinding()]
    [OutputType([long])]
    param(
        [Parameter(Mandatory)] [string] $Value
    )

    $match = [regex]::Match($Value, $DacShortDurationPattern)
    if (-not $match.Success) {
        throw "Not a short duration: '$Value'."
    }
    $factor = switch -CaseSensitive ($match.Groups[2].Value) {
        'm' { 1L }
        'h' { 60L }
        'd' { 1440L }
    }

    $number = 0L
    if (-not [long]::TryParse($match.Groups[1].Value, [ref]$number)) {
        return [long]::MaxValue
    }
    # [decimal] holds [long]::MaxValue * 1440 without overflow.
    $minutes = [decimal]$number * $factor
    if ($minutes -gt [long]::MaxValue) {
        return [long]::MaxValue
    }
    return [long]$minutes
}

function ConvertTo-DacArmString {
    <#
    .SYNOPSIS
        Escapes a literal string so ARM does not read it as a template expression.

    .DESCRIPTION
        ARM treats a string that starts with '[' and ends with ']' as an expression.
        Adding one extra '[' at the start makes ARM use the string literally (ARM
        removes the extra '[' at deploy time). Other strings are returned unchanged.
        Apply to every string that comes from the YAML; never to the scope expression.

    .EXAMPLE
        ConvertTo-DacArmString -Value '[not an expression]'   # [[not an expression]
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Value
    )

    if ($Value.StartsWith('[') -and $Value.EndsWith(']')) {
        return '[' + $Value
    }
    return $Value
}

function Get-DacParentTechnique {
    <#
    .SYNOPSIS
        Reduces technique IDs to their parent IDs, de-duplicated, in first-seen order.

    .DESCRIPTION
        Strips any .NNN sub-technique suffix. Always returns an array, even with one
        element. See $DacAlertRuleApiVersion for why sub-techniques are dropped.

    .EXAMPLE
        Get-DacParentTechnique -Technique 'T1059', 'T1059.001'   # @('T1059')
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)] [string[]] $Technique
    )

    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $parents = [System.Collections.Generic.List[string]]::new()
    foreach ($id in $Technique) {
        $parent = ($id -split '\.', 2)[0]
        if ($seen.Add($parent)) {
            $parents.Add($parent)
        }
    }
    # The leading comma stops PowerShell unrolling a one-element array on return.
    return , $parents.ToArray()
}

# ---------- Pipeline steps ----------

function Read-DacRuleFile {
    <#
    .SYNOPSIS
        Steps a and b: reads one rule file and parses its YAML.

    .DESCRIPTION
        Returns [pscustomobject] with Rule (the parsed YAML as ordered dictionaries,
        or $null) and Problems (an array, empty when the file parsed). An empty file,
        a whitespace-only file and a file that cannot be read are (file) problems. A
        YAML parse error (including a duplicate key) and a file that does not hold
        exactly one YAML document are (yaml) problems.

    .EXAMPLE
        $read = Read-DacRuleFile -Path $fullPath -File 'detections/execution/x.yaml'
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $File
    )

    try {
        $text = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
    }
    catch {
        return [pscustomobject]@{
            Rule     = $null
            Problems = @(New-DacProblem -File $File -Field '(file)' -Message "could not read file: $($_.Exception.Message)")
        }
    }

    # Get-Content -Raw returns $null for a 0-byte file; treat it like whitespace only.
    if ([string]::IsNullOrWhiteSpace($text)) {
        return [pscustomobject]@{
            Rule     = $null
            Problems = @(New-DacProblem -File $File -Field '(file)' -Message 'file is empty - was it saved?')
        }
    }

    # Count documents with YamlDotNet's YamlStream (loaded by powershell-yaml) rather
    # than relying on the shape ConvertFrom-Yaml returns. A leading '---' is still one
    # document, and a top-level list is one document. Loading also catches syntax
    # errors and duplicate keys, which YamlDotNet rejects.
    try {
        $stream = [YamlDotNet.RepresentationModel.YamlStream]::new()
        $stream.Load([System.IO.StringReader]::new($text))
        $documentCount = $stream.Documents.Count
    }
    catch {
        return [pscustomobject]@{
            Rule     = $null
            Problems = @(New-DacProblem -File $File -Field '(yaml)' -Message (Get-DacYamlExceptionMessage -Exception $_.Exception))
        }
    }
    if ($documentCount -ne 1) {
        return [pscustomobject]@{
            Rule     = $null
            Problems = @(New-DacProblem -File $File -Field '(yaml)' -Message "file contains $documentCount YAML documents; a rule file must contain exactly one")
        }
    }

    try {
        $rule = ConvertFrom-Yaml -Yaml $text -Ordered -ErrorAction Stop
    }
    catch {
        return [pscustomobject]@{
            Rule     = $null
            Problems = @(New-DacProblem -File $File -Field '(yaml)' -Message (Get-DacYamlExceptionMessage -Exception $_.Exception))
        }
    }

    return [pscustomobject]@{
        Rule     = $rule
        Problems = @()
    }
}

function Test-DacRuleSchema {
    <#
    .SYNOPSIS
        Step c: validates a parsed rule against the JSON Schema.

    .DESCRIPTION
        Converts the rule to JSON (depth 20) and runs Test-Json -SchemaFile. Returns
        one (schema) problem per schema error, or nothing when the rule is valid.
        Wrap the call in @().

    .EXAMPLE
        $problems = @(Test-DacRuleSchema -Rule $read.Rule -SchemaPath $schema -File $file)
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [AllowNull()] $Rule,
        [Parameter(Mandatory)] [string] $SchemaPath,
        [Parameter(Mandatory)] [string] $File
    )

    $json = ConvertTo-Json -InputObject $Rule -Depth 20
    $schemaErrors = $null
    $isValid = Test-Json -Json $json -SchemaFile $SchemaPath -ErrorAction SilentlyContinue -ErrorVariable schemaErrors

    $problems = [System.Collections.Generic.List[object]]::new()
    foreach ($schemaError in @($schemaErrors)) {
        $message = $schemaError.Exception.Message -replace '\AThe JSON is not valid with the schema: ', ''
        $problems.Add((New-DacProblem -File $File -Field '(schema)' -Message $message))
    }
    # Belt and braces: never let an invalid rule through without at least one problem.
    if (-not $isValid -and $problems.Count -eq 0) {
        $problems.Add((New-DacProblem -File $File -Field '(schema)' -Message 'rule does not match schemas/detection-rule.schema.json'))
    }
    return $problems.ToArray()
}

function Test-DacRuleConstraint {
    <#
    .SYNOPSIS
        Step d: checks the limits ARM enforces that the schema does not.

    .DESCRIPTION
        Only call this for a rule that passed Test-DacRuleSchema; it relies on the
        schema for types, required keys and duration format.

        Checks: queryFrequency and queryPeriod are each 5m..14d; queryPeriod is at
        least queryFrequency; suppressionDuration (when present) is at most 24h; at
        most 10 entity mappings and 3 field mappings per entity; each identifier is in
        the allowlist for its entityType; each groupByEntities value is an entityType
        mapped in the same rule. Returns problems, or nothing. Wrap the call in @().

    .EXAMPLE
        $problems = @(Test-DacRuleConstraint -Rule $read.Rule -File $file)
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Rule,
        [Parameter(Mandatory)] [string] $File
    )

    $problems = [System.Collections.Generic.List[object]]::new()

    # Durations
    $frequencyMinutes = Get-DacDurationMinutes -Value $Rule['queryFrequency']
    $periodMinutes = Get-DacDurationMinutes -Value $Rule['queryPeriod']
    foreach ($field in 'queryFrequency', 'queryPeriod') {
        $minutes = Get-DacDurationMinutes -Value $Rule[$field]
        if ($minutes -lt $DacQueryDurationMinMinutes -or $minutes -gt $DacQueryDurationMaxMinutes) {
            $problems.Add((New-DacProblem -File $File -Field $field -Message "'$($Rule[$field])' is out of range; must be between 5m and 14d."))
        }
    }
    if ($periodMinutes -lt $frequencyMinutes) {
        $problems.Add((New-DacProblem -File $File -Field 'queryPeriod' -Message "'$($Rule['queryPeriod'])' is shorter than queryFrequency '$($Rule['queryFrequency'])'; queryPeriod must be at least queryFrequency."))
    }
    if ($Rule.Contains('suppressionDuration')) {
        if ((Get-DacDurationMinutes -Value $Rule['suppressionDuration']) -gt $DacSuppressionMaxMinutes) {
            $problems.Add((New-DacProblem -File $File -Field 'suppressionDuration' -Message "'$($Rule['suppressionDuration'])' is out of range; must be at most 24h."))
        }
    }

    # Entity mappings
    $mappings = @($Rule['entityMappings'])
    if ($mappings.Count -gt $DacMaxEntityMappings) {
        $problems.Add((New-DacProblem -File $File -Field 'entityMappings' -Message "has $($mappings.Count) mappings; at most $DacMaxEntityMappings are allowed."))
    }
    $mappedTypes = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $mappings.Count; $i++) {
        $entityType = [string]$mappings[$i]['entityType']
        if (-not $mappedTypes.Contains($entityType)) { $mappedTypes.Add($entityType) }

        $fieldMappings = @($mappings[$i]['fieldMappings'])
        if ($fieldMappings.Count -gt $DacMaxFieldMappingsPerEntity) {
            $problems.Add((New-DacProblem -File $File -Field "entityMappings[$i].fieldMappings" -Message "has $($fieldMappings.Count) field mappings; at most $DacMaxFieldMappingsPerEntity are allowed per entity."))
        }

        $allowed = $DacEntityIdentifiers[$entityType]
        for ($j = 0; $j -lt $fieldMappings.Count; $j++) {
            $identifier = [string]$fieldMappings[$j]['identifier']
            if ($allowed -cnotcontains $identifier) {
                $problems.Add((New-DacProblem -File $File -Field "entityMappings[$i].fieldMappings[$j].identifier" -Message "'$identifier' is not a known identifier for $entityType. Allowed: $($allowed -join ', ')."))
            }
        }
    }

    # groupByEntities must name entity types this rule maps.
    if ($Rule.Contains('incidentConfiguration') -and $Rule['incidentConfiguration'].Contains('groupingConfiguration')) {
        $grouping = $Rule['incidentConfiguration']['groupingConfiguration']
        if ($grouping.Contains('groupByEntities')) {
            $groupBy = @($grouping['groupByEntities'])
            for ($k = 0; $k -lt $groupBy.Count; $k++) {
                if ($mappedTypes -cnotcontains [string]$groupBy[$k]) {
                    $problems.Add((New-DacProblem -File $File -Field "incidentConfiguration.groupingConfiguration.groupByEntities[$k]" -Message "'$($groupBy[$k])' is not mapped in entityMappings (mapped: $($mappedTypes -join ', '))."))
                }
            }
        }
    }

    return $problems.ToArray()
}

function New-DacArmTemplate {
    <#
    .SYNOPSIS
        Step e: builds the ARM template for one valid rule, as ordered dictionaries.

    .DESCRIPTION
        Applies every default by key presence, never by truthiness, so enabled: false,
        suppressionEnabled: false and triggerThreshold: 0 are kept. Every string taken
        from the YAML goes through ConvertTo-DacArmString. The rule id becomes the
        resource name; version is not sent to ARM. incidentConfiguration is always
        written in full; groupByEntities only when the YAML has it.

        Only call this for a rule that passed Test-DacRuleSchema and
        Test-DacRuleConstraint.

    .EXAMPLE
        $template = New-DacArmTemplate -Rule $read.Rule
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Rule
    )

    # Lists (not arrays) so one-element values stay JSON arrays.
    $tactics = [System.Collections.Generic.List[string]]::new()
    foreach ($tactic in $Rule['tactics']) {
        $tactics.Add((ConvertTo-DacArmString -Value $tactic))
    }

    $techniques = [System.Collections.Generic.List[string]]::new()
    foreach ($technique in (Get-DacParentTechnique -Technique @($Rule['relevantTechniques']))) {
        $techniques.Add((ConvertTo-DacArmString -Value $technique))
    }

    $entityMappings = [System.Collections.Generic.List[object]]::new()
    foreach ($mapping in $Rule['entityMappings']) {
        $fieldMappings = [System.Collections.Generic.List[object]]::new()
        foreach ($fieldMapping in $mapping['fieldMappings']) {
            $fieldMappings.Add([ordered]@{
                    identifier = ConvertTo-DacArmString -Value $fieldMapping['identifier']
                    columnName = ConvertTo-DacArmString -Value $fieldMapping['columnName']
                })
        }
        $entityMappings.Add([ordered]@{
                entityType    = ConvertTo-DacArmString -Value $mapping['entityType']
                fieldMappings = $fieldMappings
            })
    }

    $incidentIn = if ($Rule.Contains('incidentConfiguration')) { $Rule['incidentConfiguration'] } else { [ordered]@{} }
    $groupingIn = if ($incidentIn.Contains('groupingConfiguration')) { $incidentIn['groupingConfiguration'] } else { [ordered]@{} }

    $grouping = [ordered]@{
        enabled              = if ($groupingIn.Contains('enabled')) { [bool]$groupingIn['enabled'] } else { $DacDefaultGroupingEnabled }
        reopenClosedIncident = if ($groupingIn.Contains('reopenClosedIncident')) { [bool]$groupingIn['reopenClosedIncident'] } else { $DacDefaultReopenClosedIncident }
        lookbackDuration     = ConvertTo-DacIsoDuration -Value $(if ($groupingIn.Contains('lookbackDuration')) { $groupingIn['lookbackDuration'] } else { $DacDefaultLookbackDuration })
        matchingMethod       = ConvertTo-DacArmString -Value $(if ($groupingIn.Contains('matchingMethod')) { $groupingIn['matchingMethod'] } else { $DacDefaultMatchingMethod })
    }
    if ($groupingIn.Contains('groupByEntities')) {
        $groupBy = [System.Collections.Generic.List[string]]::new()
        foreach ($entity in $groupingIn['groupByEntities']) {
            $groupBy.Add((ConvertTo-DacArmString -Value $entity))
        }
        $grouping['groupByEntities'] = $groupBy
    }

    $incidentConfiguration = [ordered]@{
        createIncident        = if ($incidentIn.Contains('createIncident')) { [bool]$incidentIn['createIncident'] } else { $DacDefaultCreateIncident }
        groupingConfiguration = $grouping
    }

    $properties = [ordered]@{
        displayName           = ConvertTo-DacArmString -Value $Rule['name']
        description           = ConvertTo-DacArmString -Value $Rule['description']
        severity              = ConvertTo-DacArmString -Value $Rule['severity']
        enabled               = if ($Rule.Contains('enabled')) { [bool]$Rule['enabled'] } else { $DacDefaultEnabled }
        query                 = ConvertTo-DacArmString -Value $Rule['query']
        queryFrequency        = ConvertTo-DacIsoDuration -Value $Rule['queryFrequency']
        queryPeriod           = ConvertTo-DacIsoDuration -Value $Rule['queryPeriod']
        triggerOperator       = $DacTriggerOperatorMap[[string]$Rule['triggerOperator']]
        triggerThreshold      = $Rule['triggerThreshold']
        suppressionEnabled    = if ($Rule.Contains('suppressionEnabled')) { [bool]$Rule['suppressionEnabled'] } else { $DacDefaultSuppressionEnabled }
        suppressionDuration   = ConvertTo-DacIsoDuration -Value $(if ($Rule.Contains('suppressionDuration')) { $Rule['suppressionDuration'] } else { $DacDefaultSuppressionDuration })
        tactics               = $tactics
        techniques            = $techniques
        entityMappings        = $entityMappings
        incidentConfiguration = $incidentConfiguration
    }

    return [ordered]@{
        '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentTemplate.json#'
        contentVersion = '1.0.0.0'
        parameters     = [ordered]@{
            workspace = [ordered]@{
                type     = 'string'
                metadata = [ordered]@{
                    description = 'Name of the Log Analytics workspace with Sentinel enabled.'
                }
            }
        }
        resources      = @(
            [ordered]@{
                type       = 'Microsoft.SecurityInsights/alertRules'
                apiVersion = $DacAlertRuleApiVersion
                name       = [string]$Rule['id']
                # An ARM expression on purpose; never escaped.
                scope      = "[format('Microsoft.OperationalInsights/workspaces/{0}', parameters('workspace'))]"
                kind       = 'Scheduled'
                properties = $properties
            }
        )
    }
}

function ConvertTo-DacTemplateJson {
    <#
    .SYNOPSIS
        Serialises a template to JSON with LF line endings and one trailing newline.

    .DESCRIPTION
        Uses ConvertTo-Json -Depth 20; the default depth silently truncates nested
        objects. Line breaks inside string values are escaped as \n by the serialiser,
        so only the layout line endings are changed.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Template
    )

    $json = ConvertTo-Json -InputObject $Template -Depth 20
    $json = $json -replace "\r\n?", "`n"
    return $json.TrimEnd("`n") + "`n"
}

function Convert-DacRuleFile {
    <#
    .SYNOPSIS
        Runs steps a to e for one rule file.

    .DESCRIPTION
        Returns [pscustomobject] with File (repo-relative), RuleId ($null unless the
        schema passed), OutputName (<base name>.json), Template ($null unless every
        check passed) and Problems (always an array).

        The constraint checks (step d) run only when the schema check returned zero
        problems for this file, and the template is built only when both returned
        zero problems.

    .EXAMPLE
        $result = Convert-DacRuleFile -Path $fullPath -RepoRoot $repoRoot -SchemaPath $schemaPath
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $RepoRoot,
        [Parameter(Mandatory)] [string] $SchemaPath
    )

    $file = Get-DacRelativePath -Path $Path -RepoRoot $RepoRoot
    $result = [pscustomobject]@{
        File       = $file
        RuleId     = $null
        OutputName = [System.IO.Path]::GetFileNameWithoutExtension($Path) + '.json'
        Template   = $null
        Problems   = @()
    }

    # a, b
    $read = Read-DacRuleFile -Path $Path -File $file
    $readProblems = @($read.Problems)
    if ($readProblems.Count -gt 0) {
        $result.Problems = $readProblems
        return $result
    }

    # c
    $schemaProblems = @(Test-DacRuleSchema -Rule $read.Rule -SchemaPath $SchemaPath -File $file)
    if ($schemaProblems.Count -gt 0) {
        $result.Problems = $schemaProblems
        return $result
    }
    $result.RuleId = [string]$read.Rule['id']

    # d: only reached when the schema returned zero problems.
    $constraintProblems = @(Test-DacRuleConstraint -Rule $read.Rule -File $file)
    if ($constraintProblems.Count -gt 0) {
        $result.Problems = $constraintProblems
        return $result
    }

    # e
    $result.Template = New-DacArmTemplate -Rule $read.Rule
    return $result
}

function Test-DacDuplicateRule {
    <#
    .SYNOPSIS
        Finds duplicate rule ids and duplicate output file names across converted files.

    .DESCRIPTION
        Both comparisons ignore case: ids are GUIDs, and output names would collide
        on case-insensitive file systems. Each later duplicate is reported against
        its own file, naming the first file that used the value. Results without a
        RuleId (schema failures) are skipped for the id check. Returns problems, or
        nothing. Wrap the call in @().

    .EXAMPLE
        $problems = @(Test-DacDuplicateRule -Result $results)
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Result
    )

    $problems = [System.Collections.Generic.List[object]]::new()
    $firstById = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $firstByOutput = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($item in $Result) {
        if (-not [string]::IsNullOrEmpty($item.RuleId)) {
            if ($firstById.ContainsKey($item.RuleId)) {
                $problems.Add((New-DacProblem -File $item.File -Field 'id' -Message "duplicate rule id '$($item.RuleId)'; already used by $($firstById[$item.RuleId])."))
            }
            else {
                $firstById[$item.RuleId] = $item.File
            }
        }

        if ($firstByOutput.ContainsKey($item.OutputName)) {
            $problems.Add((New-DacProblem -File $item.File -Field '(file)' -Message "duplicate output file name '$($item.OutputName)'; already produced by $($firstByOutput[$item.OutputName])."))
        }
        else {
            $firstByOutput[$item.OutputName] = $item.File
        }
    }

    return $problems.ToArray()
}

# ---------- Reporting ----------

# GitHub shows at most this many error annotations per step (50 per job).
$DacMaxAnnotationsPerStep = 10

function ConvertTo-DacAnnotationData {
    <#
    .SYNOPSIS
        Escapes the message part of a GitHub workflow command (the text after '::').

    .DESCRIPTION
        Matches escapeData in GitHub's actions/toolkit (packages/core/src/command.ts):
        '%' -> '%25' first, so existing '%' sequences are not decoded later, then
        CR -> '%0D' and LF -> '%0A', so a multi-line message stays on one line.

    .EXAMPLE
        ConvertTo-DacAnnotationData -Value "a`nb"   # a%0Ab
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Value
    )

    return $Value.Replace('%', '%25').Replace("`r", '%0D').Replace("`n", '%0A')
}

function ConvertTo-DacAnnotationProperty {
    <#
    .SYNOPSIS
        Escapes a property value of a GitHub workflow command, such as file= or title=.

    .DESCRIPTION
        Matches escapeProperty in GitHub's actions/toolkit: everything
        ConvertTo-DacAnnotationData does, then ':' -> '%3A' and ',' -> '%2C', because
        those separate properties from each other and from the message.

    .EXAMPLE
        ConvertTo-DacAnnotationProperty -Value 'converter: id'   # converter%3A id
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Value
    )

    return (ConvertTo-DacAnnotationData -Value $Value).Replace(':', '%3A').Replace(',', '%2C')
}

function Write-DacProblemReport {
    <#
    .SYNOPSIS
        Prints problems as "<File>: <Field>: <Message>" lines, and optionally as GitHub
        error annotations.

    .DESCRIPTION
        Every problem prints its plain line, unchanged, so the log is always the full
        record. With -GitHubAnnotations each plain line is followed by one line:

            ::error file=<File>,line=1,title=<Tool>: <Field>::<Message>

        File and title are escaped as properties, Message as data. line= is always 1,
        because field line numbers are not tracked yet.
        When there are more than 10 problems, one ::notice line follows, because
        GitHub shows at most 10 error annotations per step.

        Does not read $env: the entry script passes -GitHubAnnotations when
        $env:GITHUB_ACTIONS is 'true'. The count line stays in the entry script.

    .EXAMPLE
        Write-DacProblemReport -Problems $problems -Tool converter -GitHubAnnotations:($env:GITHUB_ACTIONS -eq 'true')
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Problems,
        [Parameter(Mandatory)] [ValidateSet('converter', 'layout', 'kql')] [string] $Tool,
        [switch] $GitHubAnnotations
    )

    foreach ($problem in $Problems) {
        Write-Host "$($problem.File): $($problem.Field): $($problem.Message)"
        if ($GitHubAnnotations) {
            $file = ConvertTo-DacAnnotationProperty -Value ([string]$problem.File)
            $title = ConvertTo-DacAnnotationProperty -Value "$($Tool): $($problem.Field)"
            $message = ConvertTo-DacAnnotationData -Value ([string]$problem.Message)
            # GitHub puts an annotation without line= on line 0, where it can't show in the
            # diff. We don't track field lines yet, so we use line 1.
            # Braces so the ':' after the variable names is never read as a scope or drive.
            Write-Host "::error file=${file},line=1,title=${title}::${message}"
        }
    }

    if ($GitHubAnnotations -and $Problems.Count -gt $DacMaxAnnotationsPerStep) {
        $notice = ConvertTo-DacAnnotationData -Value "$($Problems.Count) problems found; GitHub shows at most $DacMaxAnnotationsPerStep as annotations. See the log for all of them."
        Write-Host "::notice::${notice}"
    }
}

function Write-DacUtf8File {
    <#
    .SYNOPSIS
        Writes text to a file as UTF-8 without a BOM, replacing any existing file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Content
    )

    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $encoding)
}
