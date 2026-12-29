#requires -Version 7.0
<# CANONR-1225 (child 5/5 of CANONR-1199), TASK-FLOW 0.89 section 64 item E, EVENTS.md section 27:
dispatcher drift guard activation, pass.launch domain fields, post-pass domain.drift event and runs.jsonl warning,
and neutral drift-requeue without ticket.dropped.

Touches only a throwaway directory under the system temp folder (SZA_PORTFOLIO_ROOT points there).
No real agent CLI or model is launched; case 1 runs a real pwsh stub child via Invoke-PqPassChild, case 2 tests
Get-PqPassDomainExport across all concurrency/claim/hook/cross-audit modes, and case 3 runs one Start-PqLoop batch
of three tickets covering hookBlock drift-requeue, postPassAudit, and a clean row without domainDrift.

Cases:
  1  Invoke-PqPassChild exports SZA_PASS_ALLOWED_DOMAINS (comma-separated, trimmed, deduped) and
     SZA_PASS_DOMAIN_MODE=disjoint when -AllowedDomains is non-empty, and removes inherited values when empty
  2  Get-PqPassDomainExport exports domains only in domain mode for hook-enforced non-cross-audit disjoint claims;
     returns empty for log-only, serial, exclusive, readonly, non-hook (downgraded to exclusive), and cross-audit
  3  Start-PqLoop end-to-end (3 tickets in one domain-mode run):
     - DEMO-0001 (hookBlock + drift-requeue): AllowedDomains exported, pass.launch domainMode/domains/buildDomains,
       domain.drift event (requeued=true), pass.end outcome=driftRequeue, runs.jsonl domainDrift, no ticket.dropped
     - DEMO-0002 (postPassAudit): domain.drift event (requeued=false), runs.jsonl domainDrift (unattributed=2)
     - DEMO-0003 (no domainDrift): no domain.drift event, runs.jsonl omits domainDrift
  4  Read-PqPassOutcome extracts domainDrift when present and returns null when absent
#>
[CmdletBinding()]
param([switch]$KeepScratch)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$pqLib = Join-Path (Split-Path -Parent $PSScriptRoot) 'harness/portfolio/lib'
foreach ($f in @('paths', 'events', 'ledger-watch', 'registry', 'picker', 'rank', 'loop', 'agents', 'occupancy', 'resources', 'queue-file', 'xrepo', 'stop', 'waiting', 'console')) {
    . (Join-Path $pqLib "$f.ps1")
}

$utf8 = [Text.UTF8Encoding]::new($false)
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-domain-drift-loop-' + [guid]::NewGuid().ToString('N'))
$portfolio = Join-Path $scratch 'portfolio'
$repoPath = Join-Path $scratch 'demo'
foreach ($d in @($portfolio, (Join-Path $portfolio 'log'), (Join-Path $portfolio 'run'), (Join-Path $repoPath 'PLAN'), (Join-Path $repoPath 'runs'))) {
    $null = [IO.Directory]::CreateDirectory($d)
}

$origPortfolio = $env:SZA_PORTFOLIO_ROOT
$origProject = $env:SZA_PROJECT_ROOT
$origAllowed = [Environment]::GetEnvironmentVariable('SZA_PASS_ALLOWED_DOMAINS')
$origMode = [Environment]::GetEnvironmentVariable('SZA_PASS_DOMAIN_MODE')
$env:SZA_PORTFOLIO_ROOT = $portfolio
$env:SZA_PROJECT_ROOT = $repoPath

$profileObj = [ordered]@{
    schema   = 1
    paths    = [ordered]@{ specsDir = 'PLAN'; specArchiveDir = 'PLAN/DONE'; journal = 'PLAN/spec-catalog.jsonl'; releaseQueue = 'PLAN/RELEASE_QUEUE.md'; queueRunsDir = 'runs'; leasesDir = 'leases' }
    grammar  = [ordered]@{ ticketIdPattern = '^DEMO-\d{4}$'; specFilePattern = '^PLAN/(DONE/)?DEMO-\d{4}_'; specFileTemplate = 'PLAN/{0}_{1}.md' }
    commands = [ordered]@{ compileCheck = '' }
    locks    = [ordered]@{
        domains   = @(
            [ordered]@{ name = 'Build.A'; type = 'Build'; rank = 1 }
            [ordered]@{ name = 'Code.A'; type = 'Code'; rank = 2 }
            [ordered]@{ name = 'Code.B'; type = 'Code'; rank = 3 }
        )
        pathRules = @(
            [ordered]@{ pattern = '^a/'; domain = 'Code.A' }
            [ordered]@{ pattern = '^b/'; domain = 'Code.B' }
        )
    }
}
[IO.File]::WriteAllText((Join-Path $repoPath '.sza-profile.json'), ($profileObj | ConvertTo-Json -Depth 6), $utf8)

$script:origInvokePassChild = (Get-Command Invoke-PqPassChild).ScriptBlock
$script:origSyncQueues = (Get-Command Sync-PqRegisteredQueues).ScriptBlock
$script:origGetLedgerStatuses = (Get-Command Get-PqLedgerStatuses).ScriptBlock
$script:origGetTicketRecord = (Get-Command Get-PqTicketRecord).ScriptBlock
$script:origGetOccupancy = (Get-Command Get-PqRepoOccupancy).ScriptBlock
$script:origGetPrompt = (Get-Command Get-PqAgentPrompt).ScriptBlock
$script:PqClaudeWeeklyProbeOverride = $null
function Write-PqOwnerAction([string]$VerbName) { }
function Get-PqRegistryOrFail {
    $read = Read-PqRegistry
    if (-not $read.ok) { return $null }
    return $read
}

function Assert-Eq($Actual, $Expected, [string]$What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Assert-True([bool]$Cond, [string]$What) {
    if (-not $Cond) { throw $What }
}

function Read-AllEvents {
    $logDir = Join-Path $portfolio 'log'
    $list = [Collections.Generic.List[object]]::new()
    if (-not [IO.Directory]::Exists($logDir)) { return @() }
    foreach ($f in [IO.Directory]::GetFiles($logDir, 'events-*.jsonl')) {
        foreach ($line in [IO.File]::ReadAllLines($f, $utf8)) {
            if ($line.Trim()) { $list.Add((ConvertFrom-Json -InputObject $line -DateKind String)) }
        }
    }
    return @($list)
}

function Read-PortfolioRuns {
    $p = Join-Path $portfolio 'runs.jsonl'
    if (-not [IO.File]::Exists($p)) { return @() }
    return @([IO.File]::ReadAllLines($p, $utf8) | Where-Object { $_.Trim() } | ForEach-Object { ConvertFrom-Json -InputObject $_ -DateKind String })
}

function Make-Repo([bool]$Concurrent = $false, [string]$ConcurrencyMode = '') {
    $repo = [ordered]@{
        key            = 'demo'
        path           = $repoPath
        enabled        = $true
        hold           = $false
        rank           = 10
        maxWorkers     = $(if ($Concurrent -or $ConcurrencyMode -ceq 'domain') { 2 } else { 1 })
        concurrent     = $Concurrent
        permissionMode = 'bypassPermissions'
        role           = 'product'
    }
    if ($ConcurrencyMode) { $repo.concurrencyMode = $ConcurrencyMode }
    return [pscustomobject]$repo
}

function Make-Registry {
    $claude = [pscustomobject][ordered]@{
        name              = 'claude'
        command           = 'claude'
        model             = 'claude-sonnet-5-5'
        effort            = 'high'
        maxParallel       = 2
        costTier          = 'subscription'
        argsTemplate      = @('-p', '{prompt}')
        levels            = @('light', 'medium', 'hard')
        modelByComplexity = [pscustomobject]@{ light = 'sonnet'; medium = 'sonnet'; hard = 'opus' }
        promptForm        = 'slash'
        permissionMode    = 'bypassPermissions'
        contractFile      = 'CLAUDE.md'
        hookEnforced      = $true
        routes            = @([pscustomobject]@{ max = 100; model = 'claude-sonnet-5-5' })
    }
    return [pscustomobject]@{
        schemaVersion   = '1.0'
        gradeScale      = 100
        maxWorkers      = 2
        autoEnable      = $false
        pollSeconds     = 1
        robotDraftCap   = 20
        fill            = 'depth'
        queueOrder      = 'rank'
        occupiedMinutes = 10
        permissionMode  = 'bypassPermissions'
        resources       = [pscustomobject]@{ build = 2; emulator = 1 }
        agentOrder      = @('claude')
        agents          = @($claude)
        repos           = @(Make-Repo -Concurrent $false -ConcurrencyMode 'domain')
    }
}

$script:passed = 0
$script:failed = 0
function Test-Case([string]$Name, [scriptblock]$Body) {
    $caseSw = [Diagnostics.Stopwatch]::StartNew()
    try { & $Body; $script:passed++; Write-Host ("PASS $Name ({0} ms)" -f $caseSw.ElapsedMilliseconds) -ForegroundColor Green }
    catch { $script:failed++; Write-Host ("FAIL $Name ({0} ms) - $($_.Exception.Message)" -f $caseSw.ElapsedMilliseconds) -ForegroundColor Red }
}

try {
    Test-Case '1 Invoke-PqPassChild exports and clears SZA_PASS_ALLOWED_DOMAINS and SZA_PASS_DOMAIN_MODE' {
        $captureFile = Join-Path $scratch 'child-env.json'
        $stub = Join-Path $scratch 'env-stub.ps1'
        $stubCode = @"
param([string]`$RepoRoot, [string]`$Ids, [int]`$MaxTickets, [string]`$Instance, [string]`$ModelPolicy, [string]`$PermissionMode)
`$vars = [ordered]@{ allowed = `$env:SZA_PASS_ALLOWED_DOMAINS; mode = `$env:SZA_PASS_DOMAIN_MODE }
[IO.File]::WriteAllText('$($captureFile.Replace("'", "''"))', (`$vars | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new(`$false))
exit 0
"@
        [IO.File]::WriteAllText($stub, $stubCode, $utf8)

        $resOn = Invoke-PqPassChild -Script $stub -RepoPath $repoPath -TicketId 'DEMO-0001' -Instance 'pq1' -PermissionMode 'bypassPermissions' -AllowedDomains @(' Code.A ', '', 'Code.B', 'Code.A')
        Assert-Eq $resOn.code 0 'stub exit 0 (on)'
        $envOn = ConvertFrom-Json ([IO.File]::ReadAllText($captureFile, $utf8))
        Assert-Eq $envOn.allowed 'Code.A,Code.B' 'comma-separated trimmed unique domains'
        Assert-Eq $envOn.mode 'disjoint' 'SZA_PASS_DOMAIN_MODE=disjoint'

        $env:SZA_PASS_ALLOWED_DOMAINS = 'Code.LEAK'
        $env:SZA_PASS_DOMAIN_MODE = 'disjoint'
        try {
            $resOff = Invoke-PqPassChild -Script $stub -RepoPath $repoPath -TicketId 'DEMO-0001' -Instance 'pq1' -PermissionMode 'bypassPermissions'
            Assert-Eq $resOff.code 0 'stub exit 0 (off)'
        }
        finally {
            [Environment]::SetEnvironmentVariable('SZA_PASS_ALLOWED_DOMAINS', $null)
            [Environment]::SetEnvironmentVariable('SZA_PASS_DOMAIN_MODE', $null)
        }
        $envOff = ConvertFrom-Json ([IO.File]::ReadAllText($captureFile, $utf8))
        Assert-Eq ([string]$envOff.allowed) '' 'inherited SZA_PASS_ALLOWED_DOMAINS removed'
        Assert-Eq ([string]$envOff.mode) '' 'inherited SZA_PASS_DOMAIN_MODE removed'
    }

    Test-Case '2 Get-PqPassDomainExport matrix covers domain, log-only, serial, exclusive, readonly, non-hook, cross-audit' {
        $claimDisjoint = New-PqDomainClaim -Mode disjoint -Domains @('Code.A') -BuildDomains @('Build.A')
        $claimExclusive = New-PqDomainClaim -Mode exclusive
        $claimReadOnly = New-PqDomainClaim -Mode readonly
        $repoDomain = Make-Repo -Concurrent $false -ConcurrencyMode 'domain'
        $repoLogOnly = Make-Repo -Concurrent $true -ConcurrencyMode ''
        $repoSerial = Make-Repo -Concurrent $false -ConcurrencyMode ''

        $cases = @(
            @{ name = 'domain';      repo = $repoDomain;  claim = $claimDisjoint;  hook = $true;  ca = $false; expectMode = 'disjoint';  expectAllowed = 'Code.A' }
            @{ name = 'log-only';    repo = $repoLogOnly; claim = $claimDisjoint;  hook = $true;  ca = $false; expectMode = 'disjoint';  expectAllowed = '' }
            @{ name = 'serial';      repo = $repoSerial;  claim = $claimExclusive; hook = $true;  ca = $false; expectMode = 'exclusive'; expectAllowed = '' }
            @{ name = 'exclusive';   repo = $repoDomain;  claim = $claimExclusive; hook = $true;  ca = $false; expectMode = 'exclusive'; expectAllowed = '' }
            @{ name = 'readonly';    repo = $repoDomain;  claim = $claimReadOnly;  hook = $true;  ca = $false; expectMode = 'readonly';  expectAllowed = '' }
            @{ name = 'non-hook';    repo = $repoDomain;  claim = $claimDisjoint;  hook = $false; ca = $false; expectMode = 'exclusive'; expectAllowed = '' }
            @{ name = 'cross-audit'; repo = $repoDomain;  claim = $claimReadOnly;  hook = $true;  ca = $true;  expectMode = 'readonly';  expectAllowed = '' }
            @{ name = 'ca-disjoint'; repo = $repoDomain;  claim = $claimDisjoint;  hook = $true;  ca = $true;  expectMode = 'disjoint';  expectAllowed = '' }
        )
        foreach ($c in $cases) {
            $exp = Get-PqPassDomainExport -Repo $c.repo -Claim $c.claim -HookEnforced:($c.hook) -CrossAudit:($c.ca)
            Assert-Eq $exp.claim.domainMode $c.expectMode "$($c.name): effective domainMode"
            Assert-Eq (@($exp.allowedDomains) -join ',') $c.expectAllowed "$($c.name): allowedDomains"
            if ($c.expectMode -ceq 'exclusive') {
                Assert-Eq (@($exp.claim.domains) -join ',') 'Code' "$($c.name): exclusive domains=['Code']"
            }
        }
    }

    Test-Case '3 Start-PqLoop end-to-end: hookBlock drift-requeue emits domain.drift, pass.launch fields, runs.jsonl, no ticket.dropped' {
        $rel = 'PLAN/DEMO-0001_test.md'
        $body = "# DEMO-0001`n`n**Status:** In Progress`n**Created:** 2026-12-26`n**Complexity:** 30 - small`n**Domains:** Code.A`n`n## 0. Owner request (verbatim)`n`nFixture.`n"
        [IO.File]::WriteAllText((Join-Path $repoPath $rel), $body, $utf8)
        $catLine = ConvertTo-Json -InputObject ([ordered]@{ id = 'DEMO-0001'; status = 'In Progress'; name = 'Hook block requeue'; file = $rel; priority = 50; created = '2026-12-26'; updated = '2026-12-26' }) -Compress
        [IO.File]::WriteAllText((Join-Path $repoPath 'PLAN/spec-catalog.jsonl'), "$catLine`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $repoPath 'PLAN/RELEASE_QUEUE.md'), "1`nDEMO-0001`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $portfolio 'PORTFOLIO_QUEUE.md'), "1`ndemo:DEMO-0001`n", $utf8)

        $reg = Make-Registry
        [IO.File]::WriteAllText((Join-Path $portfolio 'repos.json'), ($reg | ConvertTo-Json -Depth 16), $utf8)
        $regCheck = Read-PqRegistry
        Assert-True $regCheck.ok ("repos.json valid: " + ((@($regCheck.errors) | ForEach-Object { $_.message }) -join '; '))

        $stubRunner = Join-Path $scratch 'noop-runner.ps1'
        [IO.File]::WriteAllText($stubRunner, "exit 0`n", $utf8)
        $script:capturedByTicket = @{}

        $selfProc = Get-SzaFileDoProcessStart -ProcessId $PID
        function Get-SzaFileDoProcessStart { param([int]$ProcessId) return $selfProc }
        function Get-PqTicketRecord {
            param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$Id, [string]$HarnessRoot, [int]$TimeoutSeconds = 120)
            $cp = Join-Path $RepoPath 'PLAN/spec-catalog.jsonl'
            if (-not [IO.File]::Exists($cp)) { return $null }
            foreach ($line in [IO.File]::ReadAllLines($cp, $utf8)) {
                if (-not $line.Trim()) { continue }
                $o = ConvertFrom-Json -InputObject $line -DateKind String
                if ($o.id -ceq $Id) { return $o }
            }
            return $null
        }
        function Get-PqLedgerStatuses {
            param([Parameter(Mandatory)][string]$RepoPath, [string]$HarnessRoot, [hashtable]$RankSnapshots, [string]$RepoKey, [switch]$SkipArchive)
            return @{ 'DEMO-0001' = 'In Progress' }
        }
        function Sync-PqRegisteredQueues { return @{ ok = $true; added = 0; updated = 0; removed = 0; unreadable = @() } }
        function Get-PqRepoOccupancy {
            param($Repo, $Registry, [string]$HarnessRoot, [switch]$SkipTranscript, [string]$TicketId)
            return @{ occupied = $false }
        }
        function Get-PqAgentPrompt {
            param([Parameter(Mandatory)]$Agent, [Parameter(Mandatory)][string]$RepoPath)
            return @{ ok = $true; template = 'run {id}'; why = $null }
        }
        function Get-PqTicketIds { param([string]$RepoPath) return [string[]]@('DEMO-0001') }
        function Get-PqRobotLook { param($Repos, [string[]]$Days, [int]$Cap = 20) return [pscustomobject]@{ repos = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal); rows = [ordered]@{} } }
        function Invoke-PqLedgerWatch { return 0 }
        function Get-PqDropMark { param($RepoPath, $TicketId) return $null }
        function Get-PqTicketVerify { param($RepoPath, $TicketId) return 'edit' }
        function Get-PqTicketLevelInfo {
            param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$TicketId, $Snapshot = $null)
            return [pscustomobject]@{ id = $TicketId; level = 'light'; why = 'declared'; captureDefault = $false; score = 3; grade = 30; numeric = $true; pinned = $false; spec = (Join-Path $RepoPath "PLAN/${TicketId}_test.md"); parallel = $false }
        }
        function Get-PqPickerHead {
            param([string]$RepoPath, [string]$HarnessRoot, [string[]]$Exclude = @(), [string]$ForceId = '', [switch]$AllowStageHeld, [hashtable]$Cache = $null, [switch]$RankProjection)
            $tid = if ($ForceId) { $ForceId } else { 'DEMO-0001' }
            if ($Exclude -ccontains $tid) { return @{ ok = $true; head = $null; payload = $null; why = 'empty' } }
            return @{ ok = $true; head = @{ id = $tid; status = 'In Progress'; priority = 50; title = 'Hook block requeue' }; payload = $null; why = $null }
        }
        function Invoke-PqPostPassCrossAudit { return $null }
        function Invoke-PqPassChild {
            param(
                [Parameter(Mandatory)][string]$Script, [Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$TicketId,
                [string]$TicketTitle = '', [string]$Instance = 'pq1', [Parameter(Mandatory)][string]$PermissionMode,
                [scriptblock]$OnStarted, [string[]]$AgentArgs = @(), [scriptblock]$OnTick, [scriptblock]$StopWatcher, [scriptblock]$OnBeat,
                [string]$Follow = '', [string]$FollowFallback = '', [string]$LogPath = '', [switch]$Compact, [string]$StatusBefore = '', [int]$Slot = 0, [int]$PassNum = 0,
                [string]$Agent = '', [int]$RouteMax = -1, [int]$AgentCeiling = -1, [int]$TicketGrade = -1,
                [switch]$CrossAudit, [string]$ImplAgent = '', [string]$ImplModel = '', [string]$CrossAuditTrigger = '',
                [int]$CrossAuditBounce = -1, [int]$Concurrent = -1, [string[]]$AllowedDomains = @(), [string]$PermitRepo = '', [string]$PermitPass = '',
                [AllowNull()]$AgentRecord = $null, [string]$HaltMode = '', [double]$HaltGraceSeconds = 0, [int]$HaltRunnerExitWaitMs = 5000
            )
            $script:capturedByTicket[$TicketId] = [ordered]@{
                bound   = $PSBoundParameters.ContainsKey('AllowedDomains')
                allowed = [string[]]@($AllowedDomains)
            }
            if ($OnStarted) { $null = & $OnStarted 2000000201 @($Script, '-Ids', $TicketId) }
            $drift = [ordered]@{ mode = 'hookBlock'; allowedDomains = @('Code.A'); touchedDomains = @('Code.B'); paths = @('b/file.ps1'); requeued = $true; unattributed = 0 }
            $jRow = [ordered]@{ id = $TicketId; outcome = 'drift-requeue'; exitCode = 0; model = 'claude-sonnet-5-5'; finishedAt = [DateTimeOffset]::UtcNow.ToString('o'); domainDrift = $drift }
            $jf = Join-Path (Join-Path $RepoPath 'runs') "runs-$Instance.jsonl"
            [IO.File]::AppendAllText($jf, ($jRow | ConvertTo-Json -Compress -Depth 6) + "`n", $utf8)
            return @{ code = 0; pid = 1001; killed = $false; halted = $false; failed = $false; error = '' }
        }
        try {
            $rc = Start-PqLoop -Registry $reg -MaxTickets 1 -RunnerScript $stubRunner -Drain -PollSeconds 1
        }
        finally {
            function Invoke-PqPassChild { & $script:origInvokePassChild @args }
            function Sync-PqRegisteredQueues { & $script:origSyncQueues @args }
            function Get-PqLedgerStatuses { & $script:origGetLedgerStatuses @args }
            function Get-PqTicketRecord { & $script:origGetTicketRecord @args }
            function Get-PqRepoOccupancy { & $script:origGetOccupancy @args }
            function Get-PqAgentPrompt { & $script:origGetPrompt @args }
        }
        Assert-Eq $rc 0 'Start-PqLoop exited 0'
        Assert-True $script:capturedByTicket['DEMO-0001'].bound 'DEMO-0001 passed -AllowedDomains'
        Assert-Eq (@($script:capturedByTicket['DEMO-0001'].allowed) -join ',') 'Code.A' 'DEMO-0001 AllowedDomains'

        $evs = @(Read-AllEvents)
        $runs = @(Read-PortfolioRuns)
        Assert-Eq $runs.Count 1 '1 portfolio run row'

        $l1 = @($evs | Where-Object { $_.ev -ceq 'pass.launch' -and $_.id -ceq 'DEMO-0001' })[0]
        Assert-Eq $l1.d.domainMode 'disjoint' 'pass.launch domainMode'
        Assert-Eq (@($l1.d.domains) -join ',') 'Code.A' 'pass.launch domains'
        Assert-Eq (@($l1.d.buildDomains) -join ',') 'Build.A' 'pass.launch buildDomains'

        $d1 = @($evs | Where-Object { $_.ev -ceq 'domain.drift' -and $_.id -ceq 'DEMO-0001' })
        Assert-Eq $d1.Count 1 'DEMO-0001 domain.drift count'
        Assert-Eq $d1[0].d.repo 'demo' 'd1.repo'
        Assert-Eq $d1[0].d.id 'DEMO-0001' 'd1.id'
        Assert-Eq $d1[0].d.mode 'hookBlock' 'd1.mode'
        Assert-Eq (@($d1[0].d.allowedDomains) -join ',') 'Code.A' 'd1.allowedDomains'
        Assert-Eq (@($d1[0].d.touchedDomains) -join ',') 'Code.B' 'd1.touchedDomains'
        Assert-Eq (@($d1[0].d.paths) -join ',') 'b/file.ps1' 'd1.paths'
        Assert-Eq $d1[0].d.requeued $true 'd1.requeued'
        $e1 = @($evs | Where-Object { $_.ev -ceq 'pass.end' -and $_.id -ceq 'DEMO-0001' })[0]
        Assert-Eq $e1.d.outcome 'driftRequeue' 'DEMO-0001 pass.end outcome=driftRequeue'
        Assert-Eq @($evs | Where-Object { $_.ev -ceq 'ticket.dropped' -and $_.id -ceq 'DEMO-0001' }).Count 0 'DEMO-0001 no ticket.dropped'
        $r1 = $runs[0]
        Assert-Eq $r1.outcome 'drift-requeue' 'r1 outcome'
        Assert-Eq $r1.domainDrift.mode 'hookBlock' 'r1 domainDrift.mode'
        Assert-Eq $r1.domainDrift.requeued $true 'r1 domainDrift.requeued'
        Assert-Eq $r1.domainDrift.unattributed 0 'r1 domainDrift.unattributed'
    }

    Test-Case '4 Get-PqDomainDriftEventData handles postPassAudit, hookBlock, and null' {
        Assert-True ($null -eq (Get-PqDomainDriftEventData -RepoKey 'demo' -TicketId 'DEMO-0003' -DomainDrift $null)) 'null domainDrift -> null event'
        $audit = [pscustomobject]@{
            mode           = 'postPassAudit'
            allowedDomains = @('Code.A')
            touchedDomains = @('Code.B')
            paths          = @('b/leaked.ps1')
            requeued       = $false
            unattributed   = 2
        }
        $dAudit = Get-PqDomainDriftEventData -RepoKey 'demo' -TicketId 'DEMO-0002' -DomainDrift $audit
        Assert-Eq $dAudit.repo 'demo' 'audit repo'
        Assert-Eq $dAudit.id 'DEMO-0002' 'audit id'
        Assert-Eq $dAudit.mode 'postPassAudit' 'audit mode'
        Assert-Eq (@($dAudit.allowedDomains) -join ',') 'Code.A' 'audit allowedDomains'
        Assert-Eq (@($dAudit.touchedDomains) -join ',') 'Code.B' 'audit touchedDomains'
        Assert-Eq (@($dAudit.paths) -join ',') 'b/leaked.ps1' 'audit paths'
        Assert-Eq $dAudit.requeued $false 'audit requeued'
        Assert-Eq (($dAudit.Keys) -join ',') 'repo,id,mode,allowedDomains,touchedDomains,paths,requeued' 'exact EVENTS.md section 27 keys'
    }

    Test-Case '5 Read-PqPassOutcome extracts domainDrift when present and returns null when absent' {
        function Get-PqTicketRecord { param($RepoPath, $Id, $HarnessRoot) return [pscustomobject]@{ id = $Id; status = 'In Progress' } }
        try {
            $jf = Join-Path (Join-Path $repoPath 'runs') 'runs-pqr.jsonl'
            $rowWith = [ordered]@{ id = 'DEMO-0010'; outcome = 'drift-requeue'; exitCode = 0; domainDrift = [ordered]@{ mode = 'hookBlock'; allowedDomains = @('Code.A'); touchedDomains = @('Code.B'); paths = @('b/x.ps1'); requeued = $true; unattributed = 0 } }
            [IO.File]::WriteAllText($jf, ($rowWith | ConvertTo-Json -Compress -Depth 6) + "`n", $utf8)
            $o1 = Read-PqPassOutcome -RepoPath $repoPath -Instance 'pqr' -TicketId 'DEMO-0010' -StatusBefore 'In Progress' -ChildExitCode 0
            Assert-True ($null -ne $o1.domainDrift) 'domainDrift extracted'
            Assert-Eq $o1.domainDrift.mode 'hookBlock' 'domainDrift mode'

            $rowWithout = [ordered]@{ id = 'DEMO-0011'; outcome = 'ok'; exitCode = 0 }
            [IO.File]::WriteAllText($jf, ($rowWithout | ConvertTo-Json -Compress) + "`n", $utf8)
            $o2 = Read-PqPassOutcome -RepoPath $repoPath -Instance 'pqr' -TicketId 'DEMO-0011' -StatusBefore 'In Progress' -ChildExitCode 0
            Assert-True ($null -eq $o2.domainDrift) 'domainDrift absent -> null'
        }
        finally {
            function Get-PqTicketRecord { & $script:origGetTicketRecord @args }
        }
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $origPortfolio
    $env:SZA_PROJECT_ROOT = $origProject
    [Environment]::SetEnvironmentVariable('SZA_PASS_ALLOWED_DOMAINS', $origAllowed)
    [Environment]::SetEnvironmentVariable('SZA_PASS_DOMAIN_MODE', $origMode)
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        [IO.Directory]::Delete($scratch, $true)
    }
}
Write-Host "pq-domain-drift-loop: $($script:passed) passed, $($script:failed) failed"
exit ([int]($script:failed -gt 0))
