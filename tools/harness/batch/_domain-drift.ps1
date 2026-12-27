# Mid-pass domain drift requeue and post-pass diff audit helpers (TASK-FLOW 0.89 section 64 item E; CANONR-1224).
#
# Dot-sourced by run-spec-queue.ps1 and tests, never invoked directly.
# Acts only when SZA_PASS_ALLOWED_DOMAINS is non-empty; otherwise stays completely inert.
# Compatible with PowerShell 7+ and safe under Set-StrictMode -Version Latest.

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction Set-SzaFileDoText)) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}
if (-not (Test-SzaFunction Get-SzaPathScopeVerdict) -or -not (Test-SzaFunction Get-SzaTicketDeclaredDomains)) {
    . (Join-Path $PSScriptRoot '..\locks\ticket-domains.ps1')
}
if (-not (Test-SzaFunction Get-GitDirtyPaths)) {
    . (Join-Path $PSScriptRoot '_pass-bookkeeping.ps1')
}

$script:DomainDriftRunsTailBytes = 524288

function ConvertTo-DomainDriftRelPath {
    param([string] $Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    $norm = $Path.Trim().Replace('\', '/')
    while ($norm.StartsWith('./', [StringComparison]::Ordinal)) { $norm = $norm.Substring(2) }
    return $norm.TrimEnd('/')
}

function Get-DomainDriftUniqueStrings {
    param([AllowEmptyCollection()][AllowEmptyString()][string[]] $Values = @())
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $out = [Collections.Generic.List[string]]::new()
    foreach ($val in @($Values)) {
        if ([string]::IsNullOrWhiteSpace($val)) { continue }
        $t = $val.Trim()
        if ($seen.Add($t)) { $out.Add($t) }
    }
    return [string[]]$out.ToArray()
}

function Get-PassAllowedDomains {
    param([string] $Raw)
    if (-not $PSBoundParameters.ContainsKey('Raw')) {
        $Raw = [string]$env:SZA_PASS_ALLOWED_DOMAINS
    }
    if ([string]::IsNullOrWhiteSpace($Raw)) { return [string[]]@() }
    $parts = @($Raw -split '[,;\s]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    return (Get-DomainDriftUniqueStrings -Values $parts)
}

function Get-TicketDeclaredDomainState {
    param(
        [Parameter(Mandatory)][string] $RepoRoot,
        [string] $SpecPath = ''
    )
    $unreadable = [pscustomobject]@{ Readable = $false; Present = $false; Domains = [string[]]@() }
    if ([string]::IsNullOrWhiteSpace($SpecPath)) { return $unreadable }
    $full = if ([IO.Path]::IsPathRooted($SpecPath)) { $SpecPath } else { Join-Path $RepoRoot $SpecPath }
    if (-not (Test-SzaFileDoPath -Path $full -PathType Leaf -DotNet)) { return $unreadable }
    try {
        $raw = @(Get-SzaTicketDeclaredDomains -RepoPath $RepoRoot -SpecPath $full |
            ForEach-Object { [string]$_ } |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    } catch {
        return $unreadable
    }
    if ($raw.Count -eq 0) {
        return [pscustomobject]@{ Readable = $true; Present = $false; Domains = [string[]]@() }
    }
    $unique = @(Get-DomainDriftUniqueStrings -Values $raw)
    [Array]::Sort($unique, [StringComparer]::OrdinalIgnoreCase)
    return [pscustomobject]@{ Readable = $true; Present = $true; Domains = [string[]]$unique }
}

function Test-DomainDriftSameHeader {
    param($Before, $After)
    if ($null -eq $Before -or $null -eq $After) { return $false }
    if ([bool]$Before.Present -ne [bool]$After.Present) { return $false }
    $bList = @(Get-DomainDriftUniqueStrings -Values @($Before.Domains))
    $aList = @(Get-DomainDriftUniqueStrings -Values @($After.Domains))
    if ($bList.Count -ne $aList.Count) { return $false }
    [Array]::Sort($bList, [StringComparer]::OrdinalIgnoreCase)
    [Array]::Sort($aList, [StringComparer]::OrdinalIgnoreCase)
    for ($i = 0; $i -lt $bList.Count; $i++) {
        if (-not [string]::Equals($bList[$i], $aList[$i], [StringComparison]::OrdinalIgnoreCase)) { return $false }
    }
    return $true
}

function Read-DomainDriftMarker {
    param(
        [Parameter(Mandatory)][string] $Id,
        [Parameter(Mandatory)][string] $TempDir,
        [Parameter(Mandatory)][string] $RunDir,
        [Parameter(Mandatory)][datetime] $Since
    )
    if ([string]::IsNullOrWhiteSpace($Id) -or $Id -match '[\\/]' -or $Id -in @('.', '..')) { return $null }
    $marker = Join-Path (Join-Path $TempDir $Id) 'domain-drift.jsonl'
    if (-not (Test-SzaFileDoPath -Path $marker -PathType Leaf -DotNet)) { return $null }

    $rawText = ''
    try { $rawText = [string](Get-SzaFileDoText -Path $marker) } catch { $rawText = '' }
    try {
        if (-not (Test-SzaFileDoPath -Path $RunDir -PathType Container -DotNet)) {
            New-SzaFileDoDirectory -Path $RunDir -Permanent
        }
        $consumed = Join-Path $RunDir ("{0}-domain-drift-{1}-{2}.jsonl" -f $Id, (Get-Date).ToString('yyyyMMdd-HHmmss-fff'), ([guid]::NewGuid().ToString('N').Substring(0, 6)))
        Move-SzaFileDoReplace -Source $marker -Destination $consumed
    } catch {
        Remove-SzaFileDoItem -Path $marker -Permanent -NoUndo -IgnoreErrors
    }

    $sinceUtc = $Since.ToUniversalTime()
    $entries = [Collections.Generic.List[object]]::new()
    $paths = [Collections.Generic.List[string]]::new()
    $domains = [Collections.Generic.List[string]]::new()
    $allowed = [Collections.Generic.List[string]]::new()

    foreach ($line in ($rawText -split '\r?\n')) {
        $trimmed = $line.Trim()
        if (-not $trimmed) { continue }
        $obj = $null
        try { $obj = ConvertFrom-Json -InputObject $trimmed -DateKind String -ErrorAction Stop } catch { continue }
        if ($null -eq $obj) { continue }

        $ticketProp = $obj.PSObject.Properties['ticket']
        if ($null -ne $ticketProp -and -not [string]::IsNullOrWhiteSpace([string]$ticketProp.Value)) {
            if (-not [string]::Equals(([string]$ticketProp.Value).Trim(), $Id, [StringComparison]::OrdinalIgnoreCase)) { continue }
        }

        $atProp = $obj.PSObject.Properties['at']
        if ($null -eq $atProp -or [string]::IsNullOrWhiteSpace([string]$atProp.Value)) { continue }
        $dto = [DateTimeOffset]::MinValue
        if (-not [DateTimeOffset]::TryParse([string]$atProp.Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$dto)) { continue }
        if ($dto.UtcDateTime -lt $sinceUtc) { continue }

        $entries.Add($obj)
        $pathProp = $obj.PSObject.Properties['path']
        if ($null -ne $pathProp -and -not [string]::IsNullOrWhiteSpace([string]$pathProp.Value)) {
            $normPath = ConvertTo-DomainDriftRelPath ([string]$pathProp.Value)
            if ($normPath) { $paths.Add($normPath) }
        }
        $domProp = $obj.PSObject.Properties['domains']
        if ($null -ne $domProp -and $null -ne $domProp.Value) {
            foreach ($d in @($domProp.Value)) {
                if (-not [string]::IsNullOrWhiteSpace([string]$d)) { $domains.Add(([string]$d).Trim()) }
            }
        }
        $allowProp = $obj.PSObject.Properties['allowed']
        if ($null -ne $allowProp -and $null -ne $allowProp.Value) {
            foreach ($a in @($allowProp.Value)) {
                if (-not [string]::IsNullOrWhiteSpace([string]$a)) { $allowed.Add(([string]$a).Trim()) }
            }
        }
    }

    return [pscustomobject]@{
        MarkerFound    = $true
        Entries        = $entries.ToArray()
        Paths          = (Get-DomainDriftUniqueStrings -Values $paths.ToArray())
        Domains        = (Get-DomainDriftUniqueStrings -Values $domains.ToArray())
        AllowedDomains = (Get-DomainDriftUniqueStrings -Values $allowed.ToArray())
    }
}

function Test-DriftRequeueEligible {
    param(
        $ExitCode,
        [string] $StatusAfter,
        $DomainsBefore,
        $DomainsAfter,
        $Marker,
        [switch] $CrossAudit
    )
    if ($CrossAudit) { return $false }
    if ($null -eq $ExitCode -or [int]$ExitCode -ne 0) { return $false }
    if ($StatusAfter -cnotin @('In Progress', 'Partial')) { return $false }
    if ($null -eq $Marker -or @($Marker.Entries).Count -eq 0) { return $false }
    $markerDomains = @(Get-DomainDriftUniqueStrings -Values @($Marker.Domains))
    if ($markerDomains.Count -eq 0) { return $false }
    if ($null -eq $DomainsBefore -or -not [bool]$DomainsBefore.Readable) { return $false }
    if ($null -eq $DomainsAfter -or -not [bool]$DomainsAfter.Readable) { return $false }
    if (Test-DomainDriftSameHeader -Before $DomainsBefore -After $DomainsAfter) { return $false }

    $afterDomains = @(Get-DomainDriftUniqueStrings -Values @($DomainsAfter.Domains))
    if ($afterDomains.Count -eq 0) { return $false }
    $afterSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($d in $afterDomains) { [void]$afterSet.Add($d) }
    if ($afterSet.Contains('Code')) { return $true }
    foreach ($md in $markerDomains) {
        if (-not $afterSet.Contains($md)) { return $false }
    }
    return $true
}

function Get-DomainDriftPortfolioRoot {
    param([string] $PortfolioRoot = '')
    if (-not [string]::IsNullOrWhiteSpace($PortfolioRoot)) { return $PortfolioRoot }
    if (-not [string]::IsNullOrWhiteSpace($env:SZA_PORTFOLIO_ROOT)) { return $env:SZA_PORTFOLIO_ROOT }
    $profileDir = $env:USERPROFILE
    if ([string]::IsNullOrWhiteSpace($profileDir)) { $profileDir = [Environment]::GetFolderPath('UserProfile') }
    return (Join-Path (Join-Path $profileDir '.sza') 'portfolio')
}

function Get-DomainDriftRepoKey {
    param(
        [Parameter(Mandatory)][string] $RepoRoot,
        [Parameter(Mandatory)][string] $PortfolioRoot
    )
    if ([string]::IsNullOrWhiteSpace($PortfolioRoot)) { return '' }
    $regPath = Join-Path $PortfolioRoot 'repos.json'
    if (-not [IO.File]::Exists($regPath)) { return '' } # native-guard: read-only portfolio state lookup beside worker scan
    try {
        $reg = Read-SharedJsonFile -Path $regPath
        if ($null -eq $reg -or $null -eq $reg.PSObject.Properties['repos']) { return '' }
        $normRoot = [IO.Path]::GetFullPath($RepoRoot).TrimEnd('\', '/')
        foreach ($r in @($reg.repos)) {
            if ($null -eq $r) { continue }
            $pProp = $r.PSObject.Properties['path']
            $kProp = $r.PSObject.Properties['key']
            if ($null -eq $pProp -or [string]::IsNullOrWhiteSpace([string]$pProp.Value)) { continue }
            if ($null -eq $kProp -or [string]::IsNullOrWhiteSpace([string]$kProp.Value)) { continue }
            try {
                $normRepo = [IO.Path]::GetFullPath([string]$pProp.Value).TrimEnd('\', '/')
                if ([string]::Equals($normRepo, $normRoot, [StringComparison]::OrdinalIgnoreCase)) {
                    return ([string]$kProp.Value).Trim()
                }
            } catch { continue }
        }
    } catch { }
    return ''
}

function Read-SharedJsonFile {
    param([Parameter(Mandatory)][string] $Path)
    $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $sr = [IO.StreamReader]::new($fs, [Text.Encoding]::UTF8, $true)
        try {
            $text = $sr.ReadToEnd()
        } finally {
            $sr.Dispose()
        }
    } finally {
        $fs.Dispose()
    }
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    return (ConvertFrom-Json -InputObject $text -DateKind String -ErrorAction Stop)
}

function Get-DomainDriftWorkerSnapshot {
    param(
        [string] $PortfolioRoot = '',
        [string] $RepoKey = '',
        [string] $OwnTicketId = ''
    )
    $seenTickets = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $siblingDomains = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $hasExclusive = $false
    $hasAnyWorker = $false

    if ([string]::IsNullOrWhiteSpace($PortfolioRoot)) {
        return [pscustomobject]@{ SeenTickets = $seenTickets; SiblingDomains = $siblingDomains; HasExclusive = $false; HasAnyWorkerFile = $false }
    }
    $runDir = Join-Path $PortfolioRoot 'run'
    if (-not [IO.Directory]::Exists($runDir)) { # native-guard: read-only portfolio state scan with shared open below
        return [pscustomobject]@{ SeenTickets = $seenTickets; SiblingDomains = $siblingDomains; HasExclusive = $false; HasAnyWorkerFile = $false }
    }

    $files = @()
    try {
        $files = @([IO.DirectoryInfo]::new($runDir).GetFiles('worker-*.json'))
    } catch {
        return [pscustomobject]@{ SeenTickets = $seenTickets; SiblingDomains = $siblingDomains; HasExclusive = $true; HasAnyWorkerFile = $true }
    }

    foreach ($file in $files) {
        $state = $null
        try {
            $state = Read-SharedJsonFile -Path $file.FullName
        } catch {
            $hasExclusive = $true
            $hasAnyWorker = $true
            continue
        }
        if ($null -eq $state) { continue }

        $ticketProp = $state.PSObject.Properties['ticket']
        $wTicket = if ($null -ne $ticketProp -and $null -ne $ticketProp.Value) { ([string]$ticketProp.Value).Trim() } else { '' }
        if (-not $wTicket) { continue }
        $hasAnyWorker = $true

        if ([string]::IsNullOrWhiteSpace($RepoKey)) {
            $hasExclusive = $true
            continue
        }
        $repoProp = $state.PSObject.Properties['repository']
        $wRepo = if ($null -ne $repoProp -and $null -ne $repoProp.Value) { ([string]$repoProp.Value).Trim() } else { '' }
        if (-not [string]::Equals($wRepo, $RepoKey, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($OwnTicketId -and [string]::Equals($wTicket, $OwnTicketId, [StringComparison]::OrdinalIgnoreCase)) { continue }

        [void]$seenTickets.Add($wTicket)
        $hasDomainsProp = ($null -ne $state.PSObject.Properties['domains'])
        if (-not $hasDomainsProp) {
            $hasExclusive = $true
            continue
        }
        $modeProp = $state.PSObject.Properties['domainMode']
        $wMode = if ($null -ne $modeProp -and $null -ne $modeProp.Value) { ([string]$modeProp.Value).Trim() } else { '' }
        $wDomains = @()
        if ($null -ne $state.domains) {
            $wDomains = @(Get-DomainDriftUniqueStrings -Values @($state.domains | ForEach-Object { [string]$_ }))
        }
        if ($wMode -ceq 'readonly') { continue }
        if ($wMode -ceq 'disjoint' -and $wDomains.Count -gt 0 -and ($wDomains -cnotcontains 'Code')) {
            foreach ($d in $wDomains) { [void]$siblingDomains.Add($d) }
        } else {
            $hasExclusive = $true
        }
    }

    return [pscustomobject]@{
        SeenTickets      = $seenTickets
        SiblingDomains   = $siblingDomains
        HasExclusive     = [bool]$hasExclusive
        HasAnyWorkerFile = [bool]$hasAnyWorker
    }
}

function Get-DomainDriftWindowSiblingIds {
    param(
        [string] $PortfolioRoot = '',
        [string] $RepoKey = '',
        [string] $OwnTicketId = '',
        [Parameter(Mandatory)][datetime] $StartedUtc,
        [Parameter(Mandatory)][datetime] $EndedUtc
    )
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $ids = [Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace($PortfolioRoot)) {
        return [pscustomobject]@{ Ids = [string[]]@(); Unreadable = $false }
    }
    $runsPath = Join-Path $PortfolioRoot 'runs.jsonl'
    if (-not [IO.File]::Exists($runsPath)) { # native-guard: read-only shared tail scan below
        return [pscustomobject]@{ Ids = [string[]]@(); Unreadable = $false }
    }

    $text = ''
    $skippedFirst = $false
    try {
        $fs = [IO.File]::Open($runsPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            $offset = [Math]::Max([long]0, $fs.Length - $script:DomainDriftRunsTailBytes)
            $skippedFirst = ($offset -gt 0)
            [void]$fs.Seek($offset, [IO.SeekOrigin]::Begin)
            $sr = [IO.StreamReader]::new($fs, [Text.Encoding]::UTF8, $true)
            try { $text = $sr.ReadToEnd() } finally { $sr.Dispose() }
        } finally {
            $fs.Dispose()
        }
    } catch {
        return [pscustomobject]@{ Ids = [string[]]@(); Unreadable = $true }
    }

    $startUtc = $StartedUtc.ToUniversalTime()
    # runs.jsonl finishedAt truncates fractional seconds (yyyy-MM-ddTHH:mm:ss).
    $startFloorUtc = [datetime]::new($startUtc.Ticks - ($startUtc.Ticks % 10000000), [DateTimeKind]::Utc)
    $endUtc = $EndedUtc.ToUniversalTime()

    $lines = $text -split '\r?\n'
    $startIdx = if ($skippedFirst -and $lines.Length -gt 0) { 1 } else { 0 }
    for ($i = $startIdx; $i -lt $lines.Length; $i++) {
        $line = $lines[$i].Trim()
        if (-not $line) { continue }
        $row = $null
        try { $row = ConvertFrom-Json -InputObject $line -DateKind String -ErrorAction Stop } catch { continue }
        if ($null -eq $row) { continue }

        $finProp = $row.PSObject.Properties['finishedAt']
        if ($null -eq $finProp -or [string]::IsNullOrWhiteSpace([string]$finProp.Value)) { continue }
        $finDto = [DateTimeOffset]::MinValue
        if (-not [DateTimeOffset]::TryParse([string]$finProp.Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeLocal, [ref]$finDto)) { continue }
        $finUtc = $finDto.UtcDateTime
        if ($finUtc -lt $startFloorUtc -or $finUtc -gt $endUtc) { continue }

        $idProp = $row.PSObject.Properties['id']
        $rId = if ($null -ne $idProp -and $null -ne $idProp.Value) { ([string]$idProp.Value).Trim() } else { '' }
        if (-not $rId) { continue }
        if ($OwnTicketId -and [string]::Equals($rId, $OwnTicketId, [StringComparison]::OrdinalIgnoreCase)) { continue }

        if (-not [string]::IsNullOrWhiteSpace($RepoKey)) {
            $repoProp = $row.PSObject.Properties['repo']
            $rRepo = if ($null -ne $repoProp -and $null -ne $repoProp.Value) { ([string]$repoProp.Value).Trim() } else { '' }
            if (-not [string]::Equals($rRepo, $RepoKey, [StringComparison]::OrdinalIgnoreCase)) { continue }
        }

        if ($seen.Add($rId)) { $ids.Add($rId) }
    }

    return [pscustomobject]@{ Ids = [string[]]$ids.ToArray(); Unreadable = $false }
}

function Invoke-DomainDriftAudit {
    param(
        [Parameter(Mandatory)][string] $RepoRoot,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]] $AllowedDomains,
        [string] $ResultPath = '',
        [AllowEmptyCollection()][AllowEmptyString()][string[]] $ResultFiles,
        [AllowEmptyCollection()][AllowEmptyString()][string[]] $GitDirtyBefore = @(),
        [AllowEmptyCollection()][AllowEmptyString()][string[]] $GitDirtyAfter = @(),
        $WorkersBefore = $null,
        $WorkersAfter = $null,
        [string] $PortfolioRoot = '',
        [string] $RepoKey = '',
        [string] $OwnTicketId = '',
        [datetime] $StartedUtc = [datetime]::UtcNow,
        [datetime] $EndedUtc = [datetime]::UtcNow
    )
    $cleanAllowed = @(Get-DomainDriftUniqueStrings -Values $AllowedDomains)
    $offendingSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $offendingPaths = [Collections.Generic.List[string]]::new()
    $touchedSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $touchedDomains = [Collections.Generic.List[string]]::new()
    $unattributed = 0
    $hasExclusive = $false
    $hasUnseen = $false
    $blockAllGit = $false

    $rawResultFiles = @()
    if ($PSBoundParameters.ContainsKey('ResultFiles')) {
        $rawResultFiles = @($ResultFiles)
    } elseif (-not [string]::IsNullOrWhiteSpace($ResultPath) -and (Test-SzaFileDoPath -Path $ResultPath -PathType Leaf -DotNet)) {
        try {
            $parsed = Get-SzaFileDoText -Path $ResultPath | ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
            if ($parsed -is [Collections.IDictionary] -and $parsed.Contains('files') -and $parsed['files'] -is [array]) {
                $rawResultFiles = @($parsed['files'])
            }
        } catch { }
    }

    $resultSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $resultList = [Collections.Generic.List[string]]::new()
    foreach ($rf in $rawResultFiles) {
        if ($rf -isnot [string]) { continue }
        $norm = ConvertTo-DomainDriftRelPath $rf
        if ($norm -and $resultSet.Add($norm)) { $resultList.Add($norm) }
    }

    if ($resultList.Count -gt 0 -and $cleanAllowed.Count -gt 0) {
        $resVerdicts = @(Get-SzaPathScopeVerdict -RepoPath $RepoRoot -Path $resultList.ToArray() -AllowedDomains $cleanAllowed)
        foreach ($v in $resVerdicts) {
            if ($v.allowed) { continue }
            $vp = ConvertTo-DomainDriftRelPath ([string]$v.path)
            if ($vp -and $offendingSet.Add($vp)) { $offendingPaths.Add($vp) }
            foreach ($d in @($v.domains)) {
                $dt = ([string]$d).Trim()
                if ($dt -and $touchedSet.Add($dt)) { $touchedDomains.Add($dt) }
            }
        }
    }

    $beforeSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($bp in @($GitDirtyBefore)) {
        $nb = ConvertTo-DomainDriftRelPath ([string]$bp)
        if ($nb) { [void]$beforeSet.Add($nb) }
    }
    $newGitSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $newGitList = [Collections.Generic.List[string]]::new()
    foreach ($ap in @($GitDirtyAfter)) {
        $na = ConvertTo-DomainDriftRelPath ([string]$ap)
        if (-not $na -or $beforeSet.Contains($na) -or $resultSet.Contains($na)) { continue }
        if ($newGitSet.Add($na)) { $newGitList.Add($na) }
    }

    if ($newGitList.Count -gt 0 -and $cleanAllowed.Count -gt 0) {
        $seenTickets = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $siblingDomains = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($snap in @($WorkersBefore, $WorkersAfter)) {
            if ($null -eq $snap) { continue }
            if ($snap.HasExclusive) { $hasExclusive = $true }
            foreach ($t in @($snap.SeenTickets)) {
                if (-not [string]::IsNullOrWhiteSpace([string]$t)) { [void]$seenTickets.Add(([string]$t).Trim()) }
            }
            foreach ($d in @($snap.SiblingDomains)) {
                if (-not [string]::IsNullOrWhiteSpace([string]$d)) { [void]$siblingDomains.Add(([string]$d).Trim()) }
            }
        }

        $window = Get-DomainDriftWindowSiblingIds -PortfolioRoot $PortfolioRoot -RepoKey $RepoKey `
            -OwnTicketId $OwnTicketId -StartedUtc $StartedUtc -EndedUtc $EndedUtc
        if ($window.Unreadable) {
            $hasUnseen = $true
        } else {
            foreach ($wid in @($window.Ids)) {
                if (-not $seenTickets.Contains([string]$wid)) {
                    $hasUnseen = $true
                    break
                }
            }
        }
        $blockAllGit = [bool]($hasExclusive -or $hasUnseen)

        $gitVerdicts = @(Get-SzaPathScopeVerdict -RepoPath $RepoRoot -Path $newGitList.ToArray() -AllowedDomains $cleanAllowed)
        foreach ($v in $gitVerdicts) {
            if ($v.allowed) { continue }
            if ($blockAllGit) {
                $unattributed++
                continue
            }
            $claimedBySibling = $false
            foreach ($d in @($v.domains)) {
                if ($siblingDomains.Contains(([string]$d).Trim())) {
                    $claimedBySibling = $true
                    break
                }
            }
            if ($claimedBySibling) {
                $unattributed++
                continue
            }
            $vp = ConvertTo-DomainDriftRelPath ([string]$v.path)
            if ($vp -and $offendingSet.Add($vp)) { $offendingPaths.Add($vp) }
            foreach ($d in @($v.domains)) {
                $dt = ([string]$d).Trim()
                if ($dt -and $touchedSet.Add($dt)) { $touchedDomains.Add($dt) }
            }
        }
    }

    return [pscustomobject]@{
        OffendingPaths      = [string[]]$offendingPaths.ToArray()
        TouchedDomains      = [string[]]$touchedDomains.ToArray()
        Unattributed        = [int]$unattributed
        BlockAllGit         = [bool]$blockAllGit
        HasUnseenSibling    = [bool]$hasUnseen
        HasExclusiveSibling = [bool]$hasExclusive
    }
}

function Start-DomainDriftWatch {
    param(
        [Parameter(Mandatory)][string] $RepoRoot,
        [Parameter(Mandatory)][string] $Id,
        [string] $SpecPath = '',
        [string[]] $AllowedDomains,
        [string] $PortfolioRoot = '',
        [string] $RepoKey = ''
    )
    $allowed = @(if ($PSBoundParameters.ContainsKey('AllowedDomains')) {
        Get-DomainDriftUniqueStrings -Values $AllowedDomains
    } else {
        Get-PassAllowedDomains
    })
    if ($allowed.Count -eq 0) { return $null }

    $pfRoot = Get-DomainDriftPortfolioRoot -PortfolioRoot $PortfolioRoot
    $resolvedKey = if (-not [string]::IsNullOrWhiteSpace($RepoKey)) { $RepoKey.Trim() } else { Get-DomainDriftRepoKey -RepoRoot $RepoRoot -PortfolioRoot $pfRoot }
    $domainsBefore = Get-TicketDeclaredDomainState -RepoRoot $RepoRoot -SpecPath $SpecPath
    $gitBefore = @(Get-GitDirtyPaths -RepoRoot $RepoRoot)
    $workersBefore = Get-DomainDriftWorkerSnapshot -PortfolioRoot $pfRoot -RepoKey $resolvedKey -OwnTicketId $Id

    return [pscustomobject]@{
        AllowedDomains = [string[]]$allowed
        StartedUtc     = [datetime]::UtcNow
        DomainsBefore  = $domainsBefore
        GitDirtyBefore = [string[]]$gitBefore
        PortfolioRoot  = $pfRoot
        RepoKey        = $resolvedKey
        WorkersBefore  = $workersBefore
    }
}

function Complete-DomainDriftAudit {
    param(
        $State,
        [Parameter(Mandatory)][string] $Id,
        [Parameter(Mandatory)][string] $RepoRoot,
        [string] $SpecPathAfter = '',
        [string] $ResultPath = '',
        [Parameter(Mandatory)][string] $TempDir,
        [Parameter(Mandatory)][string] $RunDir,
        [datetime] $EndedUtc = [datetime]::UtcNow
    )
    if ($null -eq $State) { return $null }
    $domainsAfter = Get-TicketDeclaredDomainState -RepoRoot $RepoRoot -SpecPath $SpecPathAfter
    $marker = Read-DomainDriftMarker -Id $Id -TempDir $TempDir -RunDir $RunDir -Since $State.StartedUtc
    $workersAfter = Get-DomainDriftWorkerSnapshot -PortfolioRoot $State.PortfolioRoot -RepoKey $State.RepoKey -OwnTicketId $Id
    $gitAfter = @(Get-GitDirtyPaths -RepoRoot $RepoRoot)
    $audit = Invoke-DomainDriftAudit -RepoRoot $RepoRoot -AllowedDomains $State.AllowedDomains `
        -ResultPath $ResultPath -GitDirtyBefore $State.GitDirtyBefore -GitDirtyAfter $gitAfter `
        -WorkersBefore $State.WorkersBefore -WorkersAfter $workersAfter `
        -PortfolioRoot $State.PortfolioRoot -RepoKey $State.RepoKey `
        -OwnTicketId $Id -StartedUtc $State.StartedUtc -EndedUtc $EndedUtc

    return [pscustomobject]@{
        AllowedDomains = [string[]]$State.AllowedDomains
        DomainsBefore  = $State.DomainsBefore
        DomainsAfter   = $domainsAfter
        Marker         = $marker
        Audit          = $audit
    }
}

function New-DomainDriftRecord {
    param(
        $AuditResult,
        [bool] $Requeued = $false
    )
    if ($null -eq $AuditResult) { return $null }
    $markerCount = if ($null -ne $AuditResult.Marker) { @($AuditResult.Marker.Entries).Count } else { 0 }
    $auditCount = if ($null -ne $AuditResult.Audit) { @($AuditResult.Audit.OffendingPaths).Count } else { 0 }
    if ($markerCount -eq 0 -and $auditCount -eq 0) { return $null }

    $unattributed = if ($null -ne $AuditResult.Audit) { [int]$AuditResult.Audit.Unattributed } else { 0 }
    if ($auditCount -gt 0) {
        return [pscustomobject][ordered]@{
            mode           = 'postPassAudit'
            allowedDomains = [string[]]@($AuditResult.AllowedDomains)
            touchedDomains = [string[]]@($AuditResult.Audit.TouchedDomains)
            paths          = [string[]]@($AuditResult.Audit.OffendingPaths)
            requeued       = [bool]$Requeued
            unattributed   = $unattributed
        }
    }
    return [pscustomobject][ordered]@{
        mode           = 'hookBlock'
        allowedDomains = [string[]]@($AuditResult.AllowedDomains)
        touchedDomains = [string[]]@($AuditResult.Marker.Domains)
        paths          = [string[]]@($AuditResult.Marker.Paths)
        requeued       = [bool]$Requeued
        unattributed   = $unattributed
    }
}
