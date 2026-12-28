<# TASK-FLOW section 71. The shared robot filing throttle gate of spec-draft, capture-draft and insert.

Dot-sourced, never invoked: defines Test-RobotFilingAllowed and emits the intake.robotThrottle
event. Sets no preference, holds no state and reads no profile. Sibling _queue-flow.ps1 is loaded
lazily for the queue math (it pulls ledger-watch and the registry the same way), and the portfolio
events library is loaded lazily for the one fail-open event write. Every I/O failure degrades to
the fail-open answer, never to a throw, so a broken registry, ledger or log never bricks a filing. #>

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction Get-PqProjectQueueFlow)) {
    . (Join-Path $PSScriptRoot '_queue-flow.ps1')
}
# Functions resolve up into caller scopes, while $script: tables stay per-script (CANONR-0442 / CANONR-0574):
# guard both so an in-process caller that already loaded this helper never leaves a child without defaults or logs.
if (-not (Test-SzaFunction Get-PqRepoPaths) -or $null -eq (Get-Variable -Name PqRepoDefaults -Scope Script -ErrorAction Ignore) -or $null -eq (Get-Variable -Name PqRepoPathMap -Scope Script -ErrorAction Ignore)) {
    . (Join-Path $PSScriptRoot '..\portfolio\lib\ledger-watch.ps1')
}
if (-not (Test-SzaFunction Get-PqRobotFilingConfig) -or -not (Test-SzaFunction Write-PqLibEvent) -or $null -eq (Get-Variable -Name PqLogs -Scope Script -ErrorAction Ignore) -or $null -eq (Get-Variable -Name PqRoles -Scope Script -ErrorAction Ignore)) {
    . (Join-Path $PSScriptRoot '..\portfolio\lib\registry.ps1')
}
if (-not (Test-SzaFunction Resolve-TicketSource)) {
    . (Join-Path $PSScriptRoot '_ticket-source.ps1')
}

function Read-RobotThrottleRows([string]$Path) {
    $rows = New-Object System.Collections.Generic.List[object]
    if (-not [IO.File]::Exists($Path)) { return ,$rows }
    $lines = [IO.File]::ReadAllLines($Path)
    foreach ($line in $lines) {
        $trimmed = $line.Trim()
        if ($trimmed.Length -eq 0) { continue }
        $rows.Add(($trimmed | ConvertFrom-Json -DateKind String -NoEnumerate))
    }
    return ,$rows
}

function Get-RobotThrottlePortfolioRoot {
    try {
        if (Get-Command Get-PqRoot -ErrorAction Ignore) { return (Get-PqRoot) }
    } catch { }
    $value = $env:SZA_PORTFOLIO_ROOT
    if ([string]::IsNullOrWhiteSpace($value)) {
        $profileDir = $env:USERPROFILE
        if ([string]::IsNullOrWhiteSpace($profileDir)) { $profileDir = [Environment]::GetFolderPath('UserProfile') }
        $value = Join-Path (Join-Path $profileDir '.sza') 'portfolio'
    }
    return $value
}

function Get-RobotThrottleRegistryData {
    $defaults = $null
    try {
        if (Get-Command New-PqRobotFilingDefault -ErrorAction Ignore) { $defaults = New-PqRobotFilingDefault }
    } catch { $defaults = $null }
    if ($null -eq $defaults) {
        $defaults = [pscustomobject][ordered]@{
            windowDays = 3; growthThresholdPerDay = 0; growingMaxPerPass = 0; shrinkingMaxPerPass = 2
            growingDailyCap = 0; shrinkingDailyCap = 10; maxSplitChildrenPerPass = 6
        }
    }
    $result = [pscustomobject]@{ Config = $defaults; Repos = @() }
    try {
        $regFile = Join-Path (Get-RobotThrottlePortfolioRoot) 'repos.json'
        if (-not (Test-Path -LiteralPath $regFile -PathType Leaf)) { return $result }
        $reg = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($regFile)) -DateKind String -NoEnumerate
        if (Get-Command Get-PqRobotFilingConfig -ErrorAction Ignore) { $result.Config = Get-PqRobotFilingConfig $reg }
        $reposProp = $reg.PSObject.Properties['repos']
        if ($null -ne $reposProp -and $null -ne $reposProp.Value) { $result.Repos = @($reposProp.Value) }
    } catch { }
    return $result
}

function Resolve-RobotThrottleRepoKey([string]$ExplicitKey, [string]$RepoRoot, [object[]]$Repos) {
    if (-not [string]::IsNullOrWhiteSpace($ExplicitKey)) { return $ExplicitKey }
    if (-not [string]::IsNullOrWhiteSpace($RepoRoot) -and $Repos.Count -gt 0) {
        try {
            $want = [IO.Path]::GetFullPath($RepoRoot).TrimEnd('\', '/')
            foreach ($r in $Repos) {
                $pProp = $r.PSObject.Properties['path']
                $kProp = $r.PSObject.Properties['key']
                if ($null -eq $pProp -or $null -eq $kProp -or [string]::IsNullOrWhiteSpace([string]$pProp.Value)) { continue }
                $have = [IO.Path]::GetFullPath([string]$pProp.Value).TrimEnd('\', '/')
                if ($have -ieq $want -and -not [string]::IsNullOrWhiteSpace([string]$kProp.Value)) { return [string]$kProp.Value }
            }
        } catch { }
    }
    try {
        if (Get-Command Get-PqRepoKeyFor -ErrorAction Ignore) { return (Get-PqRepoKeyFor -Path $RepoRoot) }
    } catch { }
    try { return (Split-Path -Leaf ($RepoRoot.TrimEnd('\', '/'))) } catch { return '' }
}

function Send-RobotThrottleEvent([string]$RepoKey, [string]$Origin, [string]$Action, [string]$Reason,
    [string]$State, $NetPerDay, $Threshold, [int]$Cap, [int]$Count) {
    $hadDefaultLog = $false
    try {
        if (-not (Get-Command Write-PqLibEvent -ErrorAction Ignore)) { return }
        $defaultLogVar = Get-Variable -Name PqDefaultLog -Scope Script -ErrorAction Ignore
        $hadDefaultLog = ($null -ne $defaultLogVar -and $null -ne $defaultLogVar.Value)
        $d = [ordered]@{
            repo = $RepoKey; origin = $Origin; action = $Action; reason = $Reason
            state = $State; netPerDay = $NetPerDay; threshold = $Threshold; cap = $Cap; count = $Count
        }
        if ($Action -ceq 'exempt') { $d['cap'] = 0; $d['count'] = 0 }
        $null = Write-PqLibEvent 'intake.robotThrottle' $d
    } catch { }
    finally {
        # Release the day file we opened: filing processes are short-lived, and a held handle
        # would lock the scratch portfolio of the fast suite until the runspace goes away.
        if (-not $hadDefaultLog) {
            try {
                if (Get-Command Close-PqLog -ErrorAction Ignore) { $null = Close-PqLog }
            } catch { }
        }
    }
}

function Test-RobotFilingAllowed {
    <#
    .SYNOPSIS
        The one gate every filing entry point asks before creating robot tickets.
    .OUTPUTS
        @{ Allowed; Reason; Action; Diagnostic; State; Created; Finished; NetPerDay; Threshold; Cap; Count }.
        Reason is 'nested', 'nonRobot', 'exempt', 'perPass', 'daily', 'splitCap', 'queueUnavailable',
        'snapshotUnavailable' or 'rootUnknown'. Action is 'throttled' on a refusal, 'exempt' on a critical
        exemption, else ''. A refusal or an exemption emits intake.robotThrottle fail-open; any other
        answer emits nothing.
    #>
    param(
        [string]$RepoRoot = '',
        [string]$EffectiveSource = '',
        [string]$FollowUpKind = 'finding',
        [string]$CriticalDefect = '',
        [int]$BatchCount = 1,
        [string]$RepoKey = ''
    )
    $ok = { param($Why) return [pscustomobject]@{
        Allowed = $true; Reason = $Why; Action = ''; Diagnostic = ''
        State = ''; Created = 0; Finished = 0; NetPerDay = 0; Threshold = 0; Cap = 0; Count = 0
    } }
    if ($env:SZA_ROBOT_THROTTLE_GUARD -eq '1') { return (& $ok 'nested') }
    $source = $EffectiveSource
    if ([string]::IsNullOrWhiteSpace($source)) {
        try {
            if (Get-Command Resolve-TicketSource -ErrorAction Ignore) { $source = Resolve-TicketSource -Explicit '' }
            else { $source = 'owner' }
        } catch { $source = 'owner' }
        if ([string]::IsNullOrWhiteSpace($source)) { $source = 'owner' }
    }
    if ($source -cne 'robot') { return (& $ok 'nonRobot') }
    $kind = $FollowUpKind
    if ([string]::IsNullOrWhiteSpace($kind)) { $kind = 'finding' }
    if ($kind -cnotin @('finding', 'split')) { $kind = 'finding' }
    $critical = $CriticalDefect
    if ($critical -cnotin @('data-loss', 'build-break')) { $critical = '' }
    $count = $BatchCount
    if ($count -lt 1) { $count = 1 }
    $origin = [string]$env:SZA_PASS_TICKET
    $regData = Get-RobotThrottleRegistryData
    $key = Resolve-RobotThrottleRepoKey -ExplicitKey $RepoKey -RepoRoot $RepoRoot -Repos $regData.Repos
    $config = $regData.Config
    $threshold = [double]$config.growthThresholdPerDay
    $flow = $null
    if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) {
        try {
            $flow = Get-PqProjectQueueFlow -RepoPath $RepoRoot -Days ([int]$config.windowDays) `
                -Now (Get-Date) -GrowthThresholdPerDay $threshold
        } catch { $flow = $null }
    }
    if ($critical -ne '') {
        $exemptState = if ($null -ne $flow) { [string]$flow.state } else { 'shrinking' }
        $exemptNet = if ($null -ne $flow) { [double]$flow.netPerDay } else { 0 }
        Send-RobotThrottleEvent $key $origin 'exempt' $critical $exemptState $exemptNet $threshold 0 0
        $exempt = & $ok 'exempt'
        $exempt.Action = 'exempt'
        $exempt.State = $exemptState
        if ($null -ne $flow) {
            $exempt.Created = [int]$flow.created
            $exempt.Finished = [int]$flow.finished
            $exempt.NetPerDay = $exemptNet
        }
        $exempt.Threshold = $threshold
        $exempt.Diagnostic = "robot throttle: critical defect '$critical' is exempt and consumes no finding budget"
        return $exempt
    }
    if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
        $empty = & $ok 'rootUnknown'
        $empty.Diagnostic = 'robot throttle: no project root, so nothing could be counted'
        return $empty
    }
    if ($null -eq $flow) {
        $unavailable = & $ok 'queueUnavailable'
        $unavailable.Diagnostic = 'robot throttle: the queue flow could not be read, so nothing could be counted'
        return $unavailable
    }
    $growing = ([string]$flow.state -ceq 'growing')
    $perPassCap = if ($growing) { [int]$config.growingMaxPerPass } else { [int]$config.shrinkingMaxPerPass }
    $dailyCap = if ($growing) { [int]$config.growingDailyCap } else { [int]$config.shrinkingDailyCap }
    $repoPaths = $null
    try {
        if (Get-Command Get-PqRepoPaths -ErrorAction Ignore) { $repoPaths = Get-PqRepoPaths -RepoPath $RepoRoot }
    } catch { $repoPaths = $null }
    if ($null -eq $repoPaths) {
        $broken = & $ok 'snapshotUnavailable'
        $broken.Diagnostic = 'robot throttle: the ledger paths could not be resolved, so nothing could be counted'
        return $broken
    }
    # Raw rows, not the portfolio snapshot: the snapshot keeps a fixed field set without origin,
    # which per-pass counting and the critical-defect exclusion both need. Deduplicate by id with
    # the live ledger winning over the archive (TASK-FLOW section 71 C.3).
    $rawRows = New-Object System.Collections.Generic.List[object]
    $seenIds = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    try {
        foreach ($journal in @($repoPaths.Ledger, $repoPaths.Archive)) {
            if ([string]::IsNullOrWhiteSpace([string]$journal)) { continue }
            foreach ($row in (Read-RobotThrottleRows -Path ([string]$journal))) {
                $idProp = $row.PSObject.Properties['id']
                $rowId = if ($null -eq $idProp) { '' } else { [string]$idProp.Value }
                if ($rowId -ne '' -and -not $seenIds.Add($rowId)) { continue }
                $rawRows.Add($row)
            }
        }
    } catch {
        $broken = & $ok 'snapshotUnavailable'
        $broken.Diagnostic = 'robot throttle: the ledger could not be read, so nothing could be counted'
        return $broken
    }
    $today = (Get-Date).ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture)
    $splitSeparate = ([int]$config.maxSplitChildrenPerPass -gt 0)
    $dayCount = 0
    $passCount = 0
    $passSplitCount = 0
    foreach ($row in $rawRows) {
        $props = $row.PSObject.Properties
        $rowSource = $props['source']
        if ($null -eq $rowSource -or [string]$rowSource.Value -cne 'robot') { continue }
        $createdProp = $props['created']
        $created = if ($null -eq $createdProp) { '' } else { [string]$createdProp.Value }
        $day = if ($created -match '^\d{4}-\d{2}-\d{2}') { $Matches[0] } else { '' }
        if ($day -cne $today) { continue }
        $defectProp = $props['criticalDefect']
        if ($null -ne $defectProp -and -not [string]::IsNullOrWhiteSpace([string]$defectProp.Value)) { continue }
        $originProp = $props['origin']
        $rowOrigin = if ($null -eq $originProp) { '' } else { [string]$originProp.Value }
        $kindProp = $props['kind']
        $isSplit = ($null -ne $kindProp -and [string]$kindProp.Value -ceq 'split')
        if ($isSplit -and $rowOrigin -ceq $origin) { $passSplitCount++ }
        # TASK-FLOW section 71 C.2: a positive maxSplitChildrenPerPass keeps splits in their own
        # allowance; at zero, splits share both finding caps (per-pass and daily).
        if ($isSplit -and $splitSeparate) { continue }
        $dayCount++
        # Match creating pass origin (missing origins group together under '').
        if ($rowOrigin -ceq $origin) { $passCount++ }
    }
    $state = [string]$flow.state
    $refuse = { param($Why, $WhyAction, $CapName, [int]$Cap, [int]$Have) return [pscustomobject]@{
        Allowed = $false; Reason = $Why; Action = $WhyAction; Cap = $Cap; Count = $Have; State = $state
        Created = [int]$flow.created; Finished = [int]$flow.finished; NetPerDay = [double]$flow.netPerDay
        Threshold = $threshold
        Diagnostic = ("robot throttle: {0} queue (created {1}, finished {2}, net/day {3}, threshold {4}): " +
            "{5} robot filing(s) already counted against the {6} cap of {7} with {8} more requested; " +
            "pass -CriticalDefect data-loss|build-break only for a genuine data-loss or build-break defect") -f
            $state, $flow.created, $flow.finished, $flow.netPerDay, $threshold, $Have, $CapName, $Cap, $count
    } }
    if ($kind -ceq 'split' -and $splitSeparate) {
        $splitCap = [int]$config.maxSplitChildrenPerPass
        if ($passSplitCount + $count -gt $splitCap) {
            $hit = & $refuse 'splitCap' 'throttled' 'split-children-per-pass' $splitCap $passSplitCount
            Send-RobotThrottleEvent $key $origin 'throttled' 'splitCap' $state ([double]$flow.netPerDay) $threshold $splitCap $passSplitCount
            return $hit
        }
        $allowedSplit = & $ok 'splitAllowed'
        $allowedSplit.State = $state
        $allowedSplit.Created = [int]$flow.created
        $allowedSplit.Finished = [int]$flow.finished
        $allowedSplit.NetPerDay = [double]$flow.netPerDay
        $allowedSplit.Threshold = $threshold
        return $allowedSplit
    }
    if ($passCount + $count -gt $perPassCap) {
        $hit = & $refuse 'perPass' 'throttled' 'per-pass' $perPassCap $passCount
        Send-RobotThrottleEvent $key $origin 'throttled' 'perPass' $state ([double]$flow.netPerDay) $threshold $perPassCap $passCount
        return $hit
    }
    if ($dayCount + $count -gt $dailyCap) {
        $hit = & $refuse 'daily' 'throttled' 'daily' $dailyCap $dayCount
        Send-RobotThrottleEvent $key $origin 'throttled' 'daily' $state ([double]$flow.netPerDay) $threshold $dailyCap $dayCount
        return $hit
    }
    $allowed = & $ok 'findingAllowed'
    $allowed.State = $state
    $allowed.Created = [int]$flow.created
    $allowed.Finished = [int]$flow.finished
    $allowed.NetPerDay = [double]$flow.netPerDay
    $allowed.Threshold = $threshold
    return $allowed
}
