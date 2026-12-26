# Domain claims of concurrent workers in one repository (TASK-FLOW 0.89 section 64 items B to D; CANONR-1198).
#
# Dot-source this file; it defines functions only, sets no preference and prints nothing.
#
#   New-PqDomainClaim              @{ domainMode; domains; buildDomains }: disjoint, exclusive (bare Code) or readonly.
#   Get-PqTicketDomainClaim        the claim of one ticket, resolved from its spec and plan; any doubt is exclusive.
#   ConvertTo-PqActiveDomainClaim  the claim a live worker-<k>.json holds; a record without `domains` is exclusive.
#   Get-PqBusyDomains              repository key -> claims of the live workers there, for the repositories in domain mode.
#   Get-PqDomainConflict           $null, or why a candidate's claim may not run beside the active ones. Pure.
#   Test-PqDomainAvailable         $null, or the in-rank refusal row of a candidate whose domains are busy.
#
# The ranker and the rank cache only look ahead with these; the decision is Request-PqWorkerAssignment's, under the
# state lock. Get-PqRepoConcurrencyMode (registry.ps1) says whether a conflict refuses (domain) or is noted (log-only).

. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
. (Join-Path $PSScriptRoot '..\..\locks\ticket-domains.ps1')

function New-PqDomainClaim {
    param(
        [ValidateSet('disjoint', 'exclusive', 'readonly')][string]$Mode = 'exclusive',
        [string[]]$Domains = @(),
        [string[]]$BuildDomains = @()
    )
    $code = [string[]]@()
    $build = [string[]]@()
    if ($Mode -ceq 'exclusive') { $code = [string[]]@('Code') }
    elseif ($Mode -ceq 'disjoint') {
        $code = [string[]]@(@($Domains) | Where-Object { $_ })
        $build = [string[]]@(@($BuildDomains) | Where-Object { $_ })
    }
    return @{ domainMode = $Mode; domains = $code; buildDomains = $build }
}

function Get-PqTicketDomainClaim {
    param(
        [Parameter(Mandatory)]$Repo,
        [Parameter(Mandatory)][string]$TicketId,
        # The spec file when the caller knows it; else it is looked up in the ledger (-Snapshots spares that read).
        [string]$SpecPath = '',
        # A pass that edits no code (a cross-model audit).
        [switch]$ReadOnly,
        [hashtable]$Snapshots = $null,
        # 'key:id' -> claim, for a caller that asks about the same tickets again within one turn.
        [hashtable]$Memo = $null
    )
    if ($ReadOnly) { return (New-PqDomainClaim -Mode readonly) }
    # A serial repository runs one worker, so what it touches is never compared.
    if ((Get-PqRepoConcurrencyMode $Repo) -ceq 'serial') { return (New-PqDomainClaim) }
    $key = [string](Get-PqValue $Repo 'key' '')
    $memoKey = "$key`:$TicketId"
    if ($null -ne $Memo -and $Memo.ContainsKey($memoKey)) { return $Memo[$memoKey] }
    $claim = New-PqDomainClaim
    try {
        $repoPath = [string](Get-PqValue $Repo 'path' '')
        if (-not $SpecPath) {
            $snap = $null
            if ($null -ne $Snapshots -and $Snapshots.ContainsKey($key)) {
                $cand = $Snapshots[$key]
                if ($cand -is [Management.Automation.PSCustomObject] -and $null -ne $cand.PSObject.Properties['tickets']) { $snap = $cand }
            }
            $SpecPath = [string](Get-PqTicketLevelInfo -RepoPath $repoPath -TicketId $TicketId -Snapshot $snap).spec
        }
        if ($repoPath -and $SpecPath) {
            $found = Resolve-SzaTicketLockDomains -RepoPath $repoPath -SpecPath $SpecPath
            if (-not $found.exclusive) {
                # A plan that names no code domain (`**Domains:** none`, spec files only) edits no code.
                $claim = if (@($found.domains).Count -eq 0) { New-PqDomainClaim -Mode readonly }
                else { New-PqDomainClaim -Mode disjoint -Domains $found.domains -BuildDomains $found.buildDomains }
            }
        }
    }
    catch { $claim = New-PqDomainClaim }
    if ($null -ne $Memo) { $Memo[$memoKey] = $claim }
    return $claim
}

function ConvertTo-PqActiveDomainClaim($State, [int]$Slot = 0) {
    $mode = [string](Get-PqValue $State 'domainMode' '')
    $domains = @(@(Get-PqValue $State 'domains' $null) | Where-Object { $_ })
    $builds = @(@(Get-PqValue $State 'buildDomains' $null) | Where-Object { $_ })
    # A worker of an older version, an unknown mode or a disjoint claim that names nothing: all of the code is taken.
    $claim = if (-not (Test-PqHasKey $State 'domains')) { New-PqDomainClaim }
    elseif ($mode -ceq 'readonly') { New-PqDomainClaim -Mode readonly }
    elseif ($mode -ceq 'disjoint' -and $domains.Count -gt 0 -and $domains -cnotcontains 'Code') { New-PqDomainClaim -Mode disjoint -Domains $domains -BuildDomains $builds }
    else { New-PqDomainClaim }
    $claim.slot = $Slot
    $claim.ticket = [string](Get-PqValue $State 'ticket' '')
    return $claim
}

function Get-PqBusyDomains {
    param([Parameter(Mandatory)]$Registry, [int]$ExceptSlot = 0)
    $busy = @{}
    $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($r in @($Registry.repos)) {
        if ((Get-PqRepoConcurrencyMode $r) -ceq 'domain') { $null = $keys.Add([string](Get-PqValue $r 'key' '')) }
    }
    if ($keys.Count -eq 0) { return $busy }
    $runDir = Join-Path (Get-PqRoot) 'run'
    if (-not [IO.Directory]::Exists($runDir)) { return $busy } # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
    foreach ($file in @(Get-SzaFileDoChildFiles -Path $runDir -Filter 'worker-*.json' -IncludeHidden | ForEach-Object { $_.FullName })) {
        $slot = 0
        if ([IO.Path]::GetFileNameWithoutExtension($file) -match '^worker-(\d+)$') { $slot = [int]$Matches[1] }
        if ($ExceptSlot -gt 0 -and $slot -eq $ExceptSlot) { continue }
        $state = Read-PqState $file
        $key = [string](Get-PqValue $state 'repository' '')
        if (-not $keys.Contains($key) -or -not (Test-PqStateOwner $state)) { continue }
        if (-not $busy.ContainsKey($key)) { $busy[$key] = [Collections.Generic.List[object]]::new() }
        $busy[$key].Add((ConvertTo-PqActiveDomainClaim $state $slot))
    }
    return $busy
}

function Get-PqDomainConflict {
    param([Parameter(Mandatory)]$Claim, $Active = @())
    $code = @($Claim.domains)
    $builds = @($Claim.buildDomains)
    foreach ($a in @($Active)) {
        if ($null -eq $a) { continue }
        $reason = ''
        $hit = @()
        if ($a.domainMode -ceq 'exclusive') { $reason = 'activeExclusive'; $hit = @($a.domains) }
        # A read-only pass, on either side, takes no code domain; only an exclusive one keeps it out.
        elseif ($a.domainMode -ceq 'readonly' -or $Claim.domainMode -ceq 'readonly') { continue }
        elseif ($Claim.domainMode -ceq 'exclusive') { $reason = 'candidateExclusive'; $hit = @($a.domains) }
        else {
            $hit = @($code | Where-Object { @($a.domains) -ccontains $_ })
            if ($hit.Count -gt 0) { $reason = 'codeOverlap' }
            else {
                # Build.<Name> compiles Code.<Name> (CANONR-0516), so neither may run while the other is edited or built.
                $hit = @($builds | Where-Object { @($a.domains) -ccontains ($_ -creplace '^Build\.', 'Code.') -or @($a.buildDomains) -ccontains $_ }) +
                    @(@($a.buildDomains) | Where-Object { $code -ccontains ($_ -creplace '^Build\.', 'Code.') })
                if ($hit.Count -gt 0) { $reason = 'buildOverlap' }
            }
        }
        if ($reason) { return @{ reason = $reason; slot = [int]$a.slot; ticket = [string]$a.ticket; domains = [string[]]@($hit | Select-Object -Unique) } }
    }
    return $null
}

function Test-PqDomainAvailable {
    param([Parameter(Mandatory)]$Repo, [Parameter(Mandatory)][string]$TicketId, [hashtable]$Busy = @{}, [hashtable]$Snapshots = $null, [hashtable]$Memo = $null)
    $key = [string](Get-PqValue $Repo 'key' '')
    if (-not $Busy.ContainsKey($key) -or (Get-PqRepoConcurrencyMode $Repo) -cne 'domain') { return $null }
    $claim = Get-PqTicketDomainClaim -Repo $Repo -TicketId $TicketId -Snapshots $Snapshots -Memo $Memo
    $conflict = Get-PqDomainConflict -Claim $claim -Active $Busy[$key]
    if ($null -eq $conflict) { return $null }
    # `resource` names the ticket that holds the domains: the skip is told again only when the holder changes.
    return @{ kind = 'domain'; resource = $conflict.ticket; held = 0; cap = 0; verify = ''; busyAgents = [string[]]@(); why = 'domainConflict' }
}
