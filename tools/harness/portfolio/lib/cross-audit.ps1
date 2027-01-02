# Independent cross-model audit state store, qualification predicate, and tiered reviewer selector
# (TASK-FLOW 0.74 section 50 items A, B, and C; EVENTS.md section 25).
#
# Dot-source this file; it defines functions only, sets no preference and prints nothing. Safe to load standalone
# or after paths.ps1, events.ps1, registry.ps1, loop.ps1 and agents.ps1.
#
#   Get-PqCrossAuditKey -Repo <key> -Id <id>
#       '<repo>:<id>' state-map key.
#   Get-PqLastAuditSectionLines [-SpecPath <file>] [-SpecLines <string[]>]
#       Lines inside the first '## Last Audit' (levels 2-6, numbered or plain) section, outside fenced code blocks.
#   Read-PqCrossAuditState [-Path <file>]
#       @{ schemaVersion; entries } (ordinal OrderedDictionary) from run\cross-audit.json, or an empty store when
#       absent or unreadable.
#   Write-PqCrossAuditState -State <s> [-Path <file>] [-MaxTerminal 500]
#       Atomic, state-locked write (UTF-8 without BOM, LF, final newline). Keeps all pending entries and prunes
#       terminal entries beyond the newest MaxTerminal (by updatedAt desc, then queuedAt desc, then key desc).
#   Set-PqCrossAuditEntry -Repo <key> -Id <id> [-Status ...] [-Trigger ...] ... [-Path <file>] [-MaxTerminal 500]
#       Merges fields into one entry under Invoke-PqStateLock, writes run\cross-audit.json, and returns the entry.
#   Get-PqPendingCrossAudits [-Path <file>] [-Repo <key>]
#       Pending entries ordered by queuedAt ascending, then key ordinal ascending.
#   Get-PqCrossAuditSummary [-Path <file>]
#       Read-only counts and lists (pending, skipped, capped, passed, bounced) from run\cross-audit.json.
#   Test-PqCrossAuditQualifies -Registry <doc> [-StatusBefore <s>] [-StatusAfter <s>] [-Outcome <s>] [-Grade <n>]
#       [-Bounces <n>] [-IsCrossAudit] [-SpecPath <file>] [-AuditLines <string[]>] [-TicketId <id>]
#       [-FormerIds <string[]>] [-TicketIdPattern <rx>] [-HasCompileCheck]
#       Evaluates TASK-FLOW 0.74 section 50 item B triggers and the maxBounces ping-pong cap.
#   Select-PqCrossAuditAgent -Registry <doc> -RepoPath <dir> [-Level <l>] [-Score <n>]
#       [-ImplementerAgent <a>] [-ImplementerModel <m>] [-ImplementerRouteMax <n>] [-Skip <string[]>]
#       [-Status <s>]
#       Evaluates TASK-FLOW 0.74 section 50 item C tiered reviewer selection, bypassing cheap-audit model caps.

. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-SzaFunction Get-PqPath)) { . (Join-Path $PSScriptRoot 'paths.ps1') }
if (-not (Test-SzaFunction Get-PqNow) -or $null -eq (Get-Variable -Name PqLogs -Scope Script -ErrorAction Ignore)) { . (Join-Path $PSScriptRoot 'events.ps1') }
if (-not (Test-SzaFunction Get-PqCrossAuditConfig)) { . (Join-Path $PSScriptRoot 'registry.ps1') }
if (-not (Test-SzaFunction Invoke-PqStateLock) -or $null -eq (Get-Variable -Name PqMoveRetryDelaysMs -Scope Script -ErrorAction Ignore)) {
    $script:PqCrossAuditLoading = $true
    try { . (Join-Path $PSScriptRoot 'loop.ps1') }
    finally { $script:PqCrossAuditLoading = $false }
}
if (-not (Test-SzaFunction Select-PqAgent) -or $null -eq (Get-Variable -Name PqAgyAgents -Scope Script -ErrorAction Ignore)) { . (Join-Path $PSScriptRoot 'agents.ps1') }
if (-not (Test-SzaFunction Get-AuditEvidence)) { . (Join-Path $PSScriptRoot '..\..\spec_catalog\_audit-evidence.ps1') }

$script:PqCrossAuditTerminalLimit = 500
$script:PqCrossAuditValidStatuses = @('pending', 'passed', 'bounced', 'skipped', 'capped')
$script:PqCrossAuditTerminalStatuses = @('passed', 'bounced', 'skipped', 'capped')
$script:PqCrossAuditValidTriggers = @('grade', 'checkFreeImplemented', 'both', 'manual')
$script:PqCrossAuditActiveStatuses = @('Draft', 'Approved', 'Tactical', 'In Progress', 'Partial', 'Broken')
$script:PqCrossAuditClosingStatuses = @('Implemented', 'Verified', 'BlockNeedUserTest')
$script:PqCrossAuditHeadingPattern = '^\s*(#{2,6})\s+(?:\d+(?:\.\d+)*\.?\s+)?Last\s+Audit\b'

if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }

function Get-PqCrossAuditKey {
    param(
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][string]$Id
    )
    return "${Repo}:$Id"
}

function ConvertTo-PqTimestamp([string]$Text) {
    if ([string]::IsNullOrWhiteSpace($Text)) { return [DateTimeOffset]::MinValue }
    $parsed = [DateTimeOffset]::MinValue
    if ([DateTimeOffset]::TryParse($Text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$parsed)) {
        return $parsed.ToUniversalTime()
    }
    if ([DateTimeOffset]::TryParse($Text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) {
        return $parsed.ToUniversalTime()
    }
    return [DateTimeOffset]::MinValue
}

function ConvertTo-PqOrderedEntry($Raw) {
    $out = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    if ($null -eq $Raw) { return $out }
    if ($Raw -is [Collections.IDictionary]) {
        foreach ($k in $Raw.Keys) { $out[[string]$k] = $Raw[$k] }
    }
    elseif ($Raw -is [Management.Automation.PSCustomObject]) {
        foreach ($p in $Raw.PSObject.Properties) { $out[[string]$p.Name] = $p.Value }
    }
    return $out
}

function Get-PqLastAuditSectionLines {
    param(
        [string]$SpecPath = '',
        [AllowEmptyCollection()][AllowEmptyString()][string[]]$SpecLines
    )
    $lines = @()
    if ($PSBoundParameters.ContainsKey('SpecLines')) {
        $lines = @($SpecLines)
    }
    elseif ($SpecPath) {
        if (-not [IO.File]::Exists($SpecPath)) { return [string[]]@() } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        try {
            $text = Read-PqTextShared $SpecPath
            if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
            $lines = @($text -split "`r?`n")
        }
        catch { return [string[]]@() }
    }
    else {
        return [string[]]@()
    }

    $inSection = $false
    $sectionLevel = 0
    $fenceChar = ''
    $fenceLen = 0
    $collected = [Collections.Generic.List[string]]::new()

    foreach ($line in $lines) {
        if ($fenceChar) {
            if ($line -match "^\s*$([regex]::Escape($fenceChar)){$fenceLen,}\s*$") {
                $fenceChar = ''
                $fenceLen = 0
            }
            if ($inSection) { $collected.Add([string]$line) }
            continue
        }
        if ($line -match '^\s*(`{3,}|~{3,})') {
            $fenceChar = $Matches[1].Substring(0, 1)
            $fenceLen = $Matches[1].Length
            if ($inSection) { $collected.Add([string]$line) }
            continue
        }
        if (-not $inSection) {
            if ($line -match $script:PqCrossAuditHeadingPattern) {
                $inSection = $true
                $sectionLevel = $Matches[1].Length
            }
            continue
        }
        if ($line -match '^\s*(#{1,6})\s+') {
            if ($Matches[1].Length -le $sectionLevel) { break }
        }
        $collected.Add([string]$line)
    }
    return [string[]]$collected.ToArray()
}

function Read-PqCrossAuditState {
    param([string]$Path = '')
    $target = if ($Path) { $Path } else { Get-PqPath -Kind crossAudit }
    $entries = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $empty = [ordered]@{ schemaVersion = '1.0'; entries = $entries }
    if (-not [IO.File]::Exists($target)) { return $empty } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
    $doc = Read-PqState $target
    if (-not (Test-PqObjectValue $doc)) { return $empty }
    $rawEntries = Get-PqValue $doc 'entries'
    if (Test-PqObjectValue $rawEntries) {
        if ($rawEntries -is [Collections.IDictionary]) {
            foreach ($k in $rawEntries.Keys) {
                $e = $rawEntries[$k]
                if (Test-PqObjectValue $e) { $entries[[string]$k] = (ConvertTo-PqOrderedEntry $e) }
            }
        }
        else {
            foreach ($p in $rawEntries.PSObject.Properties) {
                if (Test-PqObjectValue $p.Value) { $entries[[string]$p.Name] = (ConvertTo-PqOrderedEntry $p.Value) }
            }
        }
    }
    $ver = [string](Get-PqValue $doc 'schemaVersion' '1.0')
    if (-not $ver) { $ver = '1.0' }
    return [ordered]@{ schemaVersion = $ver; entries = $entries }
}

function Write-PqCrossAuditState {
    param(
        [Parameter(Mandatory)]$State,
        [string]$Path = '',
        [int]$MaxTerminal = $script:PqCrossAuditTerminalLimit
    )
    if ($MaxTerminal -lt 0) { $MaxTerminal = 0 }
    # Resolve path before entering Invoke-PqStateLock so lock-internal variables cannot shadow parameters.
    $target = if ($Path) { $Path } else { Get-PqPath -Kind crossAudit }
    $limit = $MaxTerminal
    $rawEntries = Get-PqValue $State 'entries'
    $all = [Collections.Generic.List[object]]::new()
    if (Test-PqObjectValue $rawEntries) {
        if ($rawEntries -is [Collections.IDictionary]) {
            foreach ($k in $rawEntries.Keys) {
                $e = $rawEntries[$k]
                if (Test-PqObjectValue $e) { $all.Add(@{ key = [string]$k; entry = (ConvertTo-PqOrderedEntry $e) }) }
            }
        }
        else {
            foreach ($p in $rawEntries.PSObject.Properties) {
                if (Test-PqObjectValue $p.Value) { $all.Add(@{ key = [string]$p.Name; entry = (ConvertTo-PqOrderedEntry $p.Value) }) }
            }
        }
    }
    $schemaVer = [string](Get-PqValue $State 'schemaVersion' '1.0')
    if (-not $schemaVer) { $schemaVer = '1.0' }

    Invoke-PqStateLock {
        $pending = [Collections.Generic.List[object]]::new()
        $terminal = [Collections.Generic.List[object]]::new()
        foreach ($item in $all) {
            $st = [string](Get-PqValue $item.entry 'status' '')
            if ($script:PqCrossAuditTerminalStatuses -ccontains $st) {
                $terminal.Add($item)
            }
            else {
                $pending.Add($item)
            }
        }
        $keptTerminal = @()
        if ($limit -gt 0 -and $terminal.Count -gt 0) {
            $sorted = @($terminal | Sort-Object -Descending -Property `
                @{ Expression = { ConvertTo-PqTimestamp ([string](Get-PqValue $_.entry 'updatedAt' '')) } }, `
                @{ Expression = { ConvertTo-PqTimestamp ([string](Get-PqValue $_.entry 'queuedAt' '')) } }, `
                @{ Expression = { $_.key } })
            $keptTerminal = @($sorted | Select-Object -First $limit)
        }
        $outEntries = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        foreach ($item in $pending) { $outEntries[$item.key] = $item.entry }
        foreach ($item in $keptTerminal) { $outEntries[$item.key] = $item.entry }

        $payload = [ordered]@{ schemaVersion = $schemaVer; entries = $outEntries }
        $dir = Split-Path -Parent $target
        if ($dir -and -not (Test-SzaFileDoPath -Path $dir -PathType Container -DotNet)) { New-SzaFileDoDirectory -Path $dir -Permanent }
        $json = (ConvertTo-Json -InputObject $payload -Depth 12).Replace("`r`n", "`n") + "`n"
        $tmp = "$target.$PID.tmp"
        Set-SzaFileDoText -Path $tmp -Content $json -Replace
        Move-PqStateFile -TempPath $tmp -TargetPath $target
    }
}

function Set-PqCrossAuditEntry {
    param(
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][string]$Id,
        [ValidateSet('pending', 'passed', 'bounced', 'skipped', 'capped')][string]$Status,
        [ValidateSet('grade', 'checkFreeImplemented', 'both', 'manual')][string]$Trigger,
        [int]$Grade,
        [string]$StatusAtClose,
        [string]$ImplementerAgent,
        [string]$ImplementerModel,
        [int]$ImplementerRouteMax,
        [string]$ImplementerPass,
        [string]$ReviewerAgent,
        [string]$ReviewerModel,
        [int]$Bounces,
        [int]$AuditAttempts,
        [string]$SkipReason,
        [string]$QueuedAt,
        [string]$Path = '',
        [int]$MaxTerminal = $script:PqCrossAuditTerminalLimit
    )
    $target = if ($Path) { $Path } else { Get-PqPath -Kind crossAudit }
    $repoKey = $Repo
    $ticketId = $Id
    $bound = @{}
    foreach ($k in $PSBoundParameters.Keys) { $bound[$k] = $PSBoundParameters[$k] }
    $limit = $MaxTerminal

    return (Invoke-PqStateLock {
        $state = Read-PqCrossAuditState -Path $target
        $key = Get-PqCrossAuditKey -Repo $repoKey -Id $ticketId
        $nowIso = (Get-PqNow).ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture)
        $existing = if ($state.entries.Contains($key)) { ConvertTo-PqOrderedEntry $state.entries[$key] } else { $null }
        $entry = if ($null -ne $existing) { $existing } else {
            $fresh = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
            $fresh['repo'] = $repoKey
            $fresh['id'] = $ticketId
            $fresh['status'] = 'pending'
            $fresh['trigger'] = 'grade'
            $fresh['grade'] = 50
            $fresh['statusAtClose'] = ''
            $fresh['implementerAgent'] = ''
            $fresh['implementerModel'] = ''
            $fresh['implementerRouteMax'] = 100
            $fresh['implementerPass'] = ''
            $fresh['bounces'] = 0
            $fresh['auditAttempts'] = 0
            $fresh['queuedAt'] = $nowIso
            $fresh['updatedAt'] = $nowIso
            $fresh
        }
        $entry['repo'] = $repoKey
        $entry['id'] = $ticketId
        if ($bound.ContainsKey('Status')) { $entry['status'] = [string]$bound['Status'] }
        if ($bound.ContainsKey('Trigger')) { $entry['trigger'] = [string]$bound['Trigger'] }
        if ($bound.ContainsKey('Grade')) { $entry['grade'] = [int]$bound['Grade'] }
        if ($bound.ContainsKey('StatusAtClose')) { $entry['statusAtClose'] = [string]$bound['StatusAtClose'] }
        if ($bound.ContainsKey('ImplementerAgent')) { $entry['implementerAgent'] = [string]$bound['ImplementerAgent'] }
        if ($bound.ContainsKey('ImplementerModel')) { $entry['implementerModel'] = [string]$bound['ImplementerModel'] }
        if ($bound.ContainsKey('ImplementerRouteMax')) { $entry['implementerRouteMax'] = [int]$bound['ImplementerRouteMax'] }
        if ($bound.ContainsKey('ImplementerPass')) { $entry['implementerPass'] = [string]$bound['ImplementerPass'] }
        if ($bound.ContainsKey('Bounces')) { $entry['bounces'] = [int]$bound['Bounces'] }
        if ($bound.ContainsKey('AuditAttempts')) { $entry['auditAttempts'] = [int]$bound['AuditAttempts'] }
        if ($bound.ContainsKey('QueuedAt')) { $entry['queuedAt'] = [string]$bound['QueuedAt'] }
        elseif (-not $entry.Contains('queuedAt') -or [string]::IsNullOrWhiteSpace([string]$entry['queuedAt'])) { $entry['queuedAt'] = $nowIso }

        foreach ($pair in @(@('ReviewerAgent', 'reviewerAgent'), @('ReviewerModel', 'reviewerModel'), @('SkipReason', 'skipReason'))) {
            $paramName = $pair[0]
            $fieldName = $pair[1]
            if ($bound.ContainsKey($paramName)) {
                $val = [string]$bound[$paramName]
                if ([string]::IsNullOrEmpty($val)) {
                    if ($entry.Contains($fieldName)) { $entry.Remove($fieldName) }
                }
                else {
                    $entry[$fieldName] = $val
                }
            }
        }
        # Re-queueing to pending clears any stale skipReason unless explicitly supplied.
        if ($bound.ContainsKey('Status') -and [string]$bound['Status'] -ceq 'pending' -and -not $bound.ContainsKey('SkipReason')) {
            if ($entry.Contains('skipReason')) { $entry.Remove('skipReason') }
        }
        $entry['updatedAt'] = $nowIso
        $state.entries[$key] = $entry
        Write-PqCrossAuditState -State $state -Path $target -MaxTerminal $limit
        [pscustomobject]$entry
    })
}

function Get-PqPendingCrossAudits {
    param(
        [string]$Path = '',
        [string]$Repo = ''
    )
    $state = Read-PqCrossAuditState -Path $Path
    $items = [Collections.Generic.List[object]]::new()
    foreach ($k in $state.entries.Keys) {
        $e = $state.entries[$k]
        if ([string](Get-PqValue $e 'status' '') -cne 'pending') { continue }
        if ($Repo -and [string](Get-PqValue $e 'repo' '') -cne $Repo) { continue }
        $items.Add(@{ key = [string]$k; entry = $e })
    }
    if ($items.Count -eq 0) { return [object[]]@() }
    $sorted = @($items | Sort-Object -Property `
        @{ Expression = { ConvertTo-PqTimestamp ([string](Get-PqValue $_.entry 'queuedAt' '')) } }, `
        @{ Expression = { $_.key } })
    return [object[]]@($sorted | ForEach-Object { [pscustomobject]$_.entry })
}

function Get-PqCrossAuditSummary {
    param([string]$Path = '')
    $target = if ($Path) { $Path } else { Get-PqPath -Kind crossAudit }
    $present = [IO.File]::Exists($target) # native-guard: loop or polled path, the wrapper costs about 21 ms per call
    $state = if ($present) { Read-PqCrossAuditState -Path $target } else { @{ schemaVersion = '1.0'; entries = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal) } }
    $pending = [Collections.Generic.List[object]]::new()
    $skipped = [Collections.Generic.List[object]]::new()
    $capped = [Collections.Generic.List[object]]::new()
    $passedCount = 0
    $bouncedCount = 0
    $skippedNoReviewer = 0
    $skippedFailed = 0
    $skippedReopened = 0
    foreach ($k in $state.entries.Keys) {
        $e = $state.entries[$k]
        $st = [string](Get-PqValue $e 'status' '')
        switch ($st) {
            'pending' { $pending.Add(@{ key = [string]$k; entry = $e }) }
            'skipped' {
                $skipped.Add(@{ key = [string]$k; entry = $e })
                $why = [string](Get-PqValue $e 'skipReason' '')
                if ($why -ceq 'noQualifyingReviewer') { $skippedNoReviewer++ }
                elseif ($why -ceq 'auditFailed') { $skippedFailed++ }
                elseif ($why -ceq 'reopened') { $skippedReopened++ }
            }
            'capped' { $capped.Add(@{ key = [string]$k; entry = $e }) }
            'passed' { $passedCount++ }
            'bounced' { $bouncedCount++ }
        }
    }
    $sortAsc = {
        param($List)
        if ($List.Count -eq 0) { return [object[]]@() }
        return [object[]]@($List | Sort-Object -Property `
            @{ Expression = { ConvertTo-PqTimestamp ([string](Get-PqValue $_.entry 'queuedAt' '')) } }, `
            @{ Expression = { $_.key } } | ForEach-Object { [pscustomobject]$_.entry })
    }
    $sortDesc = {
        param($List)
        if ($List.Count -eq 0) { return [object[]]@() }
        return [object[]]@($List | Sort-Object -Descending -Property `
            @{ Expression = { ConvertTo-PqTimestamp ([string](Get-PqValue $_.entry 'updatedAt' '')) } }, `
            @{ Expression = { $_.key } } | ForEach-Object { [pscustomobject]$_.entry })
    }
    return [ordered]@{
        present           = $present
        pending           = $pending.Count
        skipped           = $skipped.Count
        skippedNoReviewer = $skippedNoReviewer
        skippedFailed     = $skippedFailed
        skippedReopened   = $skippedReopened
        capped            = $capped.Count
        passed            = $passedCount
        bounced           = $bouncedCount
        pendingItems      = (& $sortAsc $pending)
        skippedItems      = (& $sortDesc $skipped)
        cappedItems       = (& $sortDesc $capped)
    }
}

function Test-PqCrossAuditQualifies {
    param(
        [Parameter(Mandatory)]$Registry,
        [string]$StatusBefore = '',
        [string]$StatusAfter = '',
        [string]$Outcome = 'ok',
        [int]$Grade = 50,
        [int]$Bounces = 0,
        [switch]$IsCrossAudit,
        [string]$SpecPath = '',
        [AllowEmptyCollection()][AllowEmptyString()][string[]]$AuditLines,
        [string]$TicketId = '',
        [string[]]$FormerIds = @(),
        [string]$TicketIdPattern = '',
        [switch]$HasCompileCheck
    )
    $cfg = Get-PqCrossAuditConfig -Registry $Registry
    $effectiveGrade = if ($Grade -ge 0 -and $Grade -le 100) { $Grade } else { 50 }
    $makeResult = {
        param([bool]$Qualifies, [bool]$Capped, [string]$Trigger, [string]$Why, $Executed)
        [pscustomobject][ordered]@{
            qualifies  = $Qualifies
            capped     = $Capped
            trigger    = $Trigger
            why        = $Why
            grade      = $effectiveGrade
            executed   = $Executed
            bounces    = $Bounces
            maxBounces = $cfg.maxBounces
        }
    }

    if (-not $cfg.enabled) { return (& $makeResult $false $false '' 'disabled' $null) }
    if ($IsCrossAudit) { return (& $makeResult $false $false '' 'isCrossAudit' $null) }
    if ($Outcome -cne 'ok') { return (& $makeResult $false $false '' 'outcomeNotOk' $null) }
    if ($script:PqCrossAuditActiveStatuses -cnotcontains $StatusBefore) { return (& $makeResult $false $false '' 'statusBeforeNotActive' $null) }
    if ($script:PqCrossAuditClosingStatuses -cnotcontains $StatusAfter) { return (& $makeResult $false $false '' 'statusAfterNotClosing' $null) }

    $byGrade = ($effectiveGrade -ge $cfg.minGrade)
    $byCheckFree = $false
    $executed = $null
    if ($cfg.auditCheckFreeImplemented -and $StatusAfter -ceq 'Implemented') {
        $lines = $null
        if ($PSBoundParameters.ContainsKey('AuditLines')) {
            $lines = @($AuditLines)
        }
        elseif ($SpecPath -and [IO.File]::Exists($SpecPath)) { # native-guard: loop or polled path, the wrapper costs about 21 ms per call
            $lines = @(Get-PqLastAuditSectionLines -SpecPath $SpecPath)
        }
        if ($null -ne $lines) {
            $evArgs = @{
                Lines           = [string[]]$lines
                TargetStatus    = 'Implemented'
                HasCompileCheck = [bool]$HasCompileCheck
            }
            if ($TicketId) { $evArgs['TicketId'] = $TicketId }
            if ($FormerIds.Count -gt 0) { $evArgs['FormerIds'] = $FormerIds }
            if ($TicketIdPattern) { $evArgs['TicketIdPattern'] = $TicketIdPattern }
            $ev = Get-AuditEvidence @evArgs
            $executed = [int]$ev.Executed
            $byCheckFree = ($executed -eq 0)
        }
    }

    $trigger = if ($byGrade -and $byCheckFree) { 'both' }
        elseif ($byGrade) { 'grade' }
        elseif ($byCheckFree) { 'checkFreeImplemented' }
        else { '' }

    if (-not $trigger) { return (& $makeResult $false $false '' 'belowThreshold' $executed) }
    if ($Bounces -ge $cfg.maxBounces) { return (& $makeResult $false $true $trigger 'maxBounces' $executed) }
    return (& $makeResult $true $false $trigger $trigger $executed)
}

function Resolve-PqCrossAuditModel($Agent, $Route, [int]$Score, [string]$Level, [string]$Status) {
    $launch = Get-PqPickLaunch -Pick @{ agent = [string]$Agent.name; record = $Agent; route = $Route; score = $Score } -Status $Status -CrossAudit
    $model = [string]$launch.model
    if (-not $model -and [string]$Agent.name -ceq 'claude') {
        $map = Get-PqValue $Agent 'modelByComplexity'
        if (Test-PqObjectValue $map) { $model = [string](Get-PqValue $map $Level '') }
    }
    return @{ model = $model; effort = [string]$launch.effort; routeMax = [int]$launch.routeMax }
}

function Select-PqCrossAuditAgent {
    param(
        [Parameter(Mandatory)]$Registry,
        [Parameter(Mandatory)][string]$RepoPath,
        [string]$Level = '',
        [Alias('Grade')][int]$Score = -1,
        [string]$ImplementerAgent = '',
        [string]$ImplementerModel = '',
        [int]$ImplementerRouteMax = -1,
        [string[]]$Skip = @(),
        [string]$Status = 'Implemented',
        [string[]]$AllowedAgents = @()
    )
    $cfg = Get-PqCrossAuditConfig -Registry $Registry
    $score = Get-PqSelectScore $Score $Level
    $effectiveLevel = if ($Level) { $Level } else { Get-SzaGradeBand -Grade $score }
    $byName = @{}
    foreach ($a in @(Get-PqValue $Registry 'agents' @())) {
        $an = [string](Get-PqValue $a 'name' '')
        if ($an) { $byName[$an] = $a }
    }
    $order = @(@(Get-PqValue $Registry 'agentOrder' @()) | ForEach-Object { [string]$_ })
    $fallbacks = [Collections.Generic.List[object]]::new()
    $busy = [Collections.Generic.List[string]]::new()
    $hasTempUnavailable = $false

    # A declared lane requires a distinct reviewer even when stronger same-provider routes exist.
    foreach ($name in $order) {
        if ($AllowedAgents.Count -gt 0 -and $AllowedAgents -cnotcontains $name) { continue }
        if (-not $byName.ContainsKey($name)) { continue }
        $a = $byName[$name]
        if ($ImplementerAgent -and $name -ceq $ImplementerAgent) {
            $fallbacks.Add(@{ from = $name; why = 'sameAgent' })
            continue
        }
        $costTier = [string](Get-PqValue $a 'costTier' '')
        if ($costTier -ceq 'metered' -and -not $cfg.allowMetered) {
            $fallbacks.Add(@{ from = $name; why = 'meteredExcluded' })
            continue
        }
        $levels = @(Get-PqValue $a 'levels' @('light', 'medium', 'hard'))
        if ((Test-PqAgentNoOpus $a) -and -not (Test-PqHasKey $a 'routes')) {
            $levels = @($levels | Where-Object { $_ -cne 'hard' })
        }
        if ($levels -cnotcontains $effectiveLevel) {
            $fallbacks.Add(@{ from = $name; why = 'levelNotAllowed' })
            continue
        }
        $route = Get-PqAgentRoute $a $score
        if (-not $route.ok) {
            $fallbacks.Add(@{ from = $name; why = 'aboveCeiling' })
            continue
        }
        $resolved = Resolve-PqCrossAuditModel -Agent $a -Route $route -Score $score -Level $effectiveLevel -Status $Status
        if ($ImplementerModel -and $resolved.model -and [string]::Equals($resolved.model, $ImplementerModel, [StringComparison]::OrdinalIgnoreCase)) {
            $fallbacks.Add(@{ from = $name; why = 'sameModel' })
            continue
        }
        $prompt = Get-PqAgentPrompt -Agent $a -RepoPath $RepoPath
        if (-not $prompt.ok) {
            $fallbacks.Add(@{ from = $name; why = $prompt.why })
            continue
        }
        # Candidate is structurally eligible; check temporary availability.
        if (@($Skip) -ccontains $name -or (Test-PqOwnerWindow $name)) {
            $fallbacks.Add(@{ from = $name; why = 'stopped' })
            $hasTempUnavailable = $true
            continue
        }
        if (Test-PqAgentHeld (Get-PqAgentHold $name) $a) {
            $fallbacks.Add(@{ from = $name; why = 'limit' })
            $hasTempUnavailable = $true
            continue
        }
        if ((Get-PqClaudeModeVerdict -Record $a).blocked) {
            $fallbacks.Add(@{ from = $name; why = 'claudeMode' })
            $hasTempUnavailable = $true
            continue
        }
        $lm = Get-PqLocalMemoryVerdict -Record $a
        if ($lm.blocked) {
            $fallbacks.Add(@{ from = $name; why = 'localMemory'; detail = $lm.detail })
            $hasTempUnavailable = $true
            continue
        }
        $reserve = Get-PqWeeklyReserveVerdict -Agent $a
        if ($reserve.blocked) {
            $fallbacks.Add(@{ from = $name; why = 'weeklyReserve'; until = ([DateTimeOffset]$reserve.until).ToString('o'); used = $reserve.used; reserve = $reserve.reserve; mark = $reserve.mark })
            $hasTempUnavailable = $true
            continue
        }
        if ($busy.Count -gt 0 -and -not (Get-PqAgentSpillover $a)) {
            $fallbacks.Add(@{ from = $name; why = 'spilloverRefused'; behind = $busy.ToArray() })
            $hasTempUnavailable = $true
            continue
        }
        $max = [int](Get-PqValue $a 'maxParallel' 1)
        if ((Invoke-PqAgentLiveCount -Name $name -AgentRecord $a -Registry $Registry) -ge $max) {
            $fallbacks.Add(@{ from = $name; why = 'maxParallel' })
            $busy.Add($name)
            $hasTempUnavailable = $true
            continue
        }
        return @{
            agent      = $name
            record     = $a
            template   = $prompt.template
            fallbacks  = $fallbacks
            route      = $route
            score      = $score
            grade      = $score
            model      = $resolved.model
            effort     = $resolved.effort
            routeMax   = $resolved.routeMax
            tier       = 'distinctProvider'
            defer      = $false
            skipReason = ''
            crossAudit = $true
        }
    }

    # Preference 2: strictly stronger route row inside implementerAgent (only if still in agentOrder).
    if ($AllowedAgents.Count -eq 0 -and $cfg.allowSameProviderStronger -and $ImplementerAgent -and $byName.ContainsKey($ImplementerAgent) -and ($order -ccontains $ImplementerAgent)) {
        $impl = $byName[$ImplementerAgent]
        $implCostTier = [string](Get-PqValue $impl 'costTier' '')
        if ($implCostTier -ceq 'metered' -and -not $cfg.allowMetered) {
            $fallbacks.Add(@{ from = $ImplementerAgent; why = 'meteredExcluded' })
        }
        elseif (-not (Test-PqHasKey $impl 'routes')) {
            $fallbacks.Add(@{ from = $ImplementerAgent; why = 'noStrongerTier' })
        }
        else {
            $implMax = if ($ImplementerRouteMax -ge 0) { $ImplementerRouteMax } else { 100 }
            $strongRoute = $null
            $strongModel = ''
            $strongEffort = ''
            foreach ($row in @(Get-PqAgentRouteRows $impl)) {
                $rMax = [int](Get-PqValue $row 'max' -1)
                if ($rMax -le $implMax) { continue }
                $rModel = [string](Get-PqValue $row 'model' '')
                if (-not $rModel) { $rModel = [string](Get-PqValue $impl 'model' '') }
                if (-not $rModel) { continue }
                if ($ImplementerModel -and [string]::Equals($rModel, $ImplementerModel, [StringComparison]::OrdinalIgnoreCase)) { continue }
                $rEffort = [string](Get-PqValue $row 'effort' '')
                if (-not $rEffort -and $ImplementerAgent -cne 'claude') { $rEffort = [string](Get-PqValue $impl 'effort' '') }
                $strongRoute = @{ ok = $true; max = $rMax; model = $rModel; effort = $rEffort; parallel = ''; routed = $true }
                $strongModel = $rModel
                $strongEffort = $rEffort
                break
            }
            if ($null -eq $strongRoute) {
                $fallbacks.Add(@{ from = $ImplementerAgent; why = 'noStrongerTier' })
            }
            else {
                $prompt = Get-PqAgentPrompt -Agent $impl -RepoPath $RepoPath
                if (-not $prompt.ok) {
                    $fallbacks.Add(@{ from = $ImplementerAgent; why = $prompt.why })
                }
                elseif (@($Skip) -ccontains $ImplementerAgent -or (Test-PqOwnerWindow $ImplementerAgent)) {
                    $fallbacks.Add(@{ from = $ImplementerAgent; why = 'stopped' })
                    $hasTempUnavailable = $true
                }
                elseif (Test-PqAgentHeld (Get-PqAgentHold $ImplementerAgent) $impl) {
                    $fallbacks.Add(@{ from = $ImplementerAgent; why = 'limit' })
                    $hasTempUnavailable = $true
                }
                elseif ((Get-PqClaudeModeVerdict -Record $impl).blocked) {
                    $fallbacks.Add(@{ from = $ImplementerAgent; why = 'claudeMode' })
                    $hasTempUnavailable = $true
                }
                elseif (($lm = Get-PqLocalMemoryVerdict -Record $impl).blocked) {
                    $fallbacks.Add(@{ from = $ImplementerAgent; why = 'localMemory'; detail = $lm.detail })
                    $hasTempUnavailable = $true
                }
                else {
                    $reserve = Get-PqWeeklyReserveVerdict -Agent $impl
                    if ($reserve.blocked) {
                        $fallbacks.Add(@{ from = $ImplementerAgent; why = 'weeklyReserve'; until = ([DateTimeOffset]$reserve.until).ToString('o'); used = $reserve.used; reserve = $reserve.reserve; mark = $reserve.mark })
                        $hasTempUnavailable = $true
                    }
                    else {
                        $max = [int](Get-PqValue $impl 'maxParallel' 1)
                        if ((Invoke-PqAgentLiveCount -Name $ImplementerAgent -AgentRecord $impl -Registry $Registry) -ge $max) {
                            $fallbacks.Add(@{ from = $ImplementerAgent; why = 'maxParallel' })
                            $hasTempUnavailable = $true
                        }
                        else {
                            $launch = Get-PqPickLaunch -Pick @{ agent = $ImplementerAgent; record = $impl; route = $strongRoute; score = $score } -Status $Status -CrossAudit
                            return @{
                                agent      = $ImplementerAgent
                                record     = $impl
                                template   = $prompt.template
                                fallbacks  = $fallbacks
                                route      = $strongRoute
                                score      = $score
                                grade      = $score
                                model      = $(if ($launch.model) { [string]$launch.model } else { $strongModel })
                                effort     = $(if ($launch.effort) { [string]$launch.effort } else { $strongEffort })
                                routeMax   = [int]$launch.routeMax
                                tier       = 'sameProviderStronger'
                                defer      = $false
                                skipReason = ''
                                crossAudit = $true
                            }
                        }
                    }
                }
            }
        }
    }

    return @{
        agent      = $null
        record     = $null
        template   = $null
        fallbacks  = $fallbacks
        route      = $null
        score      = $score
        grade      = $score
        model      = ''
        effort     = ''
        routeMax   = -1
        tier       = ''
        defer      = $hasTempUnavailable
        skipReason = $(if ($hasTempUnavailable) { '' } else { 'noQualifyingReviewer' })
        crossAudit = $true
    }
}
