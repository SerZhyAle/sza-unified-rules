#requires -Version 7.0
<# Fast unit suite for CANONR-1379 (TASK-FLOW 0.93 section 68, EVENTS.md section 30):
default general-queue fallback for pq start -Repo <key>, -StrictRepo opt-out, persistent worker pin/mode state,
transcript occupancy exemption during fallback, cross-audit fallback ordering, and pq status / pq brief output.
Exit 0 on success, 1 on any failed assertion.

Cases:
  1. Argument validation (Test-PqStartTarget, Start-PqLoop -StrictRepo without -OnlyRepo, pq.ps1 CLI exit 2 without
     creating run/worker-*.json, static AST check of pq.ps1 param/forwarding/help).
  2. Pinned pick when ready (lower-rank pinned alpha beats beta), worker-<k>.json fields, run.start event, full sync.
  3. Fallback when pinned repo is empty/held/occupied + automatic return on next turn with rank cache enabled +
     cross-audit fallback ordering (pinned normal ticket beats general cross-audit; empty pin falls back to general
     cross-audit before general normal queue).
  4. -StrictRepo staying strict: exit 3 on -Drain when pinned repo empty, own-project sync only, no other-repo
     transcript scan, run.start strictRepo=true, worker-<k>.json strictRepo=true and workMode=pinned.
  5. Real transcript occupancy (temp USERPROFILE): alpha transcript skipped for alpha; during fallback beta transcript
     honored (repo.occupied for beta, not alpha) and gamma picked.
  6. Worker state preservation across Set-PqWorkerWait, Clear-PqWorkerWait, Request-PqWorkerAssignment, and drain carry;
     Get-PqWorkerFiles; AST-extracted Invoke-PqStatus (-Json and text, incl. legacy/unknown modes); Write-PqBriefWorkers.

Touches: portfolio/pq.ps1, portfolio/lib (paths, events, registry, queue-file, picker, rank, ledger-watch, xrepo,
loop, agents, stop, occupancy, resources, waiting, slot-wait, rank-cache, brief, releases), and a throwaway directory
under the system temp directory. Writes nothing else. #>

[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'
$pqLib = Join-Path $harness 'portfolio/lib'
$pqScript = Join-Path $harness 'portfolio/pq.ps1'

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-pin-fb-' + [guid]::NewGuid().ToString('N'))
$portfolio = Join-Path $scratch 'portfolio'
$fakeProfile = Join-Path $scratch 'userprofile'
$alphaPath = Join-Path $scratch 'alpha'
$betaPath = Join-Path $scratch 'beta'
$gammaPath = Join-Path $scratch 'gamma'

foreach ($d in @(
        $portfolio,
        (Join-Path $portfolio 'run'),
        (Join-Path $portfolio 'log'),
        $fakeProfile,
        (Join-Path $alphaPath 'PLAN'), (Join-Path $alphaPath 'temp/spec-queue'),
        (Join-Path $betaPath 'PLAN'), (Join-Path $betaPath 'temp/spec-queue'),
        (Join-Path $gammaPath 'PLAN'), (Join-Path $gammaPath 'temp/spec-queue')
    )) {
    $null = [IO.Directory]::CreateDirectory($d)
}

$utf8 = [Text.UTF8Encoding]::new($false)
$priorRoot = $env:SZA_PORTFOLIO_ROOT
$priorProject = $env:SZA_PROJECT_ROOT
$priorProfile = $env:USERPROFILE
$env:SZA_PORTFOLIO_ROOT = $portfolio
$env:SZA_PROJECT_ROOT = $alphaPath
$env:USERPROFILE = $fakeProfile

foreach ($f in @('paths', 'events', 'registry', 'queue-file', 'picker', 'rank', 'ledger-watch', 'xrepo', 'discovery', 'loop', 'agents', 'stop', 'occupancy', 'resources', 'waiting', 'slot-wait', 'rank-cache', 'brief', 'releases')) {
    . (Join-Path $pqLib "$f.ps1")
}
function Write-PqOwnerAction { param($Verb) }
function Write-PqError([string]$Name, [string]$Message) { $script:lastPqError = "$Name`: $Message" }
function Get-PqHostInfo { return @{ cpu = 4; ramGb = 16; os = 'test' } }
function Invoke-PqTurnMemoryTrim { param($PickerCache, $RankSnapshots, [switch]$NoCollect) }
function Invoke-PqLoopDirtyDrain { param($Registry, $HarnessRoot, $DebounceMs, $MaxWaitMs, [switch]$Immediate, [switch]$Log) }
function Invoke-PqUsageFlush { param($Root, [switch]$OncePerUtcDay) return @{ ran = $false; ok = $true } }
function Invoke-PqLogArchive { param($Root) return @{ files = 0; days = 0 } }
function Get-PqWorkerMemoryMb { return 50.0 }
function Update-PqClaudeMode { param($Registry) }

$script:passed = 0
$script:failed = 0
function Assert-True([bool]$Cond, [string]$Msg) {
    if (-not $Cond) { throw $Msg }
}
function Assert-Eq($Actual, $Expected, [string]$Msg) {
    if ("$Actual" -cne "$Expected") { throw "$Msg - expected [$Expected], got [$Actual]" }
}
function Test-Case([string]$Name, [scriptblock]$Body) {
    $swCase = [Diagnostics.Stopwatch]::StartNew()
    try {
        & $Body
        $script:passed++
        Write-Host ("PASS ({0:F2}s) {1}" -f $swCase.Elapsed.TotalSeconds, $Name) -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host ("FAIL ({0:F2}s) {1} - {2}" -f $swCase.Elapsed.TotalSeconds, $Name, $_.Exception.Message) -ForegroundColor Red
    }
}

function Reset-Portfolio {
    foreach ($sub in @('run', 'log')) {
        $dir = Join-Path $portfolio $sub
        if ([IO.Directory]::Exists($dir)) {
            foreach ($f in [IO.Directory]::GetFiles($dir)) { [IO.File]::Delete($f) }
        }
    }
    foreach ($name in @('STOP', 'PAUSE', 'runs.jsonl')) {
        $p = Join-Path $portfolio $name
        if ([IO.File]::Exists($p)) { [IO.File]::Delete($p) }
    }
    if ([IO.Directory]::Exists($fakeProfile)) {
        Remove-Item -LiteralPath $fakeProfile -Recurse -Force -ErrorAction SilentlyContinue
    }
    $null = [IO.Directory]::CreateDirectory($fakeProfile)
    $script:PqDefaultLog = $null
    $script:PqSkipSaid = @{}
}

function Write-RepoSeed([string]$RepoPath, [string]$Id, [string]$Status = 'Approved', [int]$Grade = 20) {
    $prof = Join-Path $RepoPath '.sza-profile.json'
    if (-not [IO.File]::Exists($prof)) { [IO.File]::WriteAllText($prof, '{"version":"1"}', $utf8) }
    $spec = Join-Path $RepoPath "PLAN\${Id}_test.md"
    [IO.File]::WriteAllText($spec, "# ${Id}_test`n`n**Status:** $Status`n**Complexity:** $Grade - low`n", $utf8)
    $cat = Join-Path $RepoPath 'PLAN\spec-catalog.jsonl'
    $row = ([ordered]@{ id = $Id; name = "test-$Id"; status = $Status; priority = 50; file = "PLAN/${Id}_test.md"; created = '2026-12-28'; updated = '2026-12-28 10:00' } | ConvertTo-Json -Compress) + "`n"
    [IO.File]::AppendAllText($cat, $row, $utf8)
}

function Clear-RepoCatalog([string]$RepoPath) {
    $cat = Join-Path $RepoPath 'PLAN\spec-catalog.jsonl'
    [IO.File]::WriteAllText($cat, '', $utf8)
}

function Write-TestRegistry([int]$RankCacheTtl = 0, [bool]$CrossAuditEnabled = $false) {
    $reg = [ordered]@{
        schemaVersion       = '1.0'
        gradeScale          = 100
        maxWorkers          = 2
        pollSeconds         = 1
        fill                = 'depth'
        queueOrder          = 'rank'
        occupiedMinutes     = 5
        rankCacheTtlSeconds = $RankCacheTtl
        permissionMode      = 'bypassPermissions'
        crossModelAudit     = [ordered]@{
            enabled                   = $CrossAuditEnabled
            minGrade                  = 50
            auditCheckFreeImplemented = $true
            allowSameProviderStronger = $true
            allowMetered              = $false
            maxBounces                = 2
        }
        agentOrder          = @('gemini', 'codex')
        agents              = @(
            [ordered]@{
                name         = 'gemini'
                command      = 'agy'
                model        = 'gemini-4-neon-high'
                effort       = 'default'
                maxParallel  = 1
                argsTemplate = @()
                routes       = @([ordered]@{ min = 0; max = 100; model = 'gemini-4-neon-high' })
            }
            [ordered]@{
                name         = 'codex'
                command      = 'codex'
                model        = 'gpt-6.2-sol'
                effort       = 'default'
                maxParallel  = 1
                argsTemplate = @()
                routes       = @([ordered]@{ min = 0; max = 100; model = 'gpt-6.2-sol' })
            }
        )
        repos = @(
            [ordered]@{ key = 'beta';  path = $betaPath;  enabled = $true; hold = $false; rank = 10; concurrent = $false; maxWorkers = 1; permissionMode = 'bypassPermissions' }
            [ordered]@{ key = 'gamma'; path = $gammaPath; enabled = $true; hold = $false; rank = 20; concurrent = $false; maxWorkers = 1; permissionMode = 'bypassPermissions' }
            [ordered]@{ key = 'alpha'; path = $alphaPath; enabled = $true; hold = $false; rank = 30; concurrent = $false; maxWorkers = 1; permissionMode = 'bypassPermissions' }
        )
    }
    [IO.File]::WriteAllText((Join-Path $portfolio 'repos.json'), ($reg | ConvertTo-Json -Depth 12), $utf8)
    [IO.File]::WriteAllText((Join-Path $portfolio 'PORTFOLIO_QUEUE.md'), "# Queue`n`n## 1`n", $utf8)
    return (Read-PqRegistry).registry
}

function Write-ManualTranscript([string]$RepoPath) {
    $sanitized = [regex]::Replace($RepoPath, '[^A-Za-z0-9]', '-')
    $dir = Join-Path (Join-Path (Join-Path $fakeProfile '.claude') 'projects') $sanitized
    $null = [IO.Directory]::CreateDirectory($dir)
    $tx = Join-Path $dir 'manual-session.jsonl'
    [IO.File]::WriteAllText($tx, '{"type":"user","message":{"content":"owner working"}}', $utf8)
    [IO.File]::SetLastWriteTimeUtc($tx, [DateTime]::UtcNow.AddSeconds(-10))
}

function Read-AllEvents {
    $evDir = Join-Path $portfolio 'log'
    $rows = [Collections.Generic.List[object]]::new()
    if (-not [IO.Directory]::Exists($evDir)) { return @() }
    foreach ($f in [IO.Directory]::GetFiles($evDir, '*.jsonl')) {
        foreach ($line in [IO.File]::ReadAllLines($f)) {
            if (-not $line.Trim()) { continue }
            $rows.Add((ConvertFrom-Json -InputObject $line -DateKind String))
        }
    }
    return @($rows)
}

function New-MockPassOutcome {
    return @{
        model        = 'gemini-4-neon-high'
        complexity   = '20'
        statusAfter  = 'Implemented'
        moved        = $true
        progressed   = $true
        outcome      = 'ok'
        exitCode     = 0
        launches     = 1
        limits       = 0
        usage        = $null
        costUsd      = $null
        finalSummary = 'done'
        finalChecks  = ''
        finalNext    = ''
        finalLines   = @()
        changedFiles = 0
        logFile      = ''
        domainDrift  = $null
    }
}

function New-MockCand([string]$Repo, [string]$Id, [string]$Status = 'Approved') {
    return [ordered]@{
        repo     = $Repo
        id       = $Id
        rule     = 'queueFile'
        source   = 'queueFile'
        score    = 20
        package  = 1
        row      = 1
        priority = 50
        status   = $Status
        title    = "Title $Id"
        verify   = 'edit'
    }
}

$realFns = @{
    Sync       = (Get-Item Function:Sync-PqRegisteredQueues).ScriptBlock
    Discovery  = (Get-Item Function:Invoke-PqDiscovery).ScriptBlock
    Watch      = (Get-Item Function:Invoke-PqLedgerWatch).ScriptBlock
    OwnerAct   = (Get-Item Function:Write-PqOwnerAction).ScriptBlock
    CodeMax    = (Get-Item Function:Get-PqCodeMaxWriteTime).ScriptBlock
    NextRank   = (Get-Item Function:Get-PqNextRank).ScriptBlock
    PassChild  = (Get-Item Function:Invoke-PqPassChild).ScriptBlock
    Outcome    = (Get-Item Function:Read-PqPassOutcome).ScriptBlock
    TransOcc   = (Get-Item Function:Get-PqTranscriptOccupiedRepos).ScriptBlock
    SelectCA   = (Get-Item Function:Select-PqPendingCrossAuditCandidate).ScriptBlock
    PickAgent  = (Get-Item Function:Select-PqAgent).ScriptBlock
    RepoOcc    = (Get-Item Function:Get-PqRepoOccupancy).ScriptBlock
}

function Restore-MockedFns {
    Set-Item Function:Sync-PqRegisteredQueues -Value $realFns.Sync
    Set-Item Function:Invoke-PqDiscovery -Value $realFns.Discovery
    Set-Item Function:Invoke-PqLedgerWatch -Value $realFns.Watch
    Set-Item Function:Write-PqOwnerAction -Value $realFns.OwnerAct
    Set-Item Function:Get-PqCodeMaxWriteTime -Value $realFns.CodeMax
    Set-Item Function:Get-PqNextRank -Value $realFns.NextRank
    Set-Item Function:Invoke-PqPassChild -Value $realFns.PassChild
    Set-Item Function:Read-PqPassOutcome -Value $realFns.Outcome
    Set-Item Function:Get-PqTranscriptOccupiedRepos -Value $realFns.TransOcc
    Set-Item Function:Select-PqPendingCrossAuditCandidate -Value $realFns.SelectCA
    Set-Item Function:Select-PqAgent -Value $realFns.PickAgent
    Set-Item Function:Get-PqRepoOccupancy -Value $realFns.RepoOcc
}

try {
    # Seed all three repos
    Clear-RepoCatalog $alphaPath; Write-RepoSeed $alphaPath 'A-0001'
    Clear-RepoCatalog $betaPath;  Write-RepoSeed $betaPath  'B-0001'; Write-RepoSeed $betaPath 'B-0002'
    Clear-RepoCatalog $gammaPath; Write-RepoSeed $gammaPath 'G-0001'

    # ---- Case 1: Argument validation & pq.ps1 static check ----
    Test-Case '1. -StrictRepo argument refusals (Test-PqStartTarget, Start-PqLoop, CLI exit 2, pq.ps1 AST)' {
        Reset-Portfolio
        $reg = Write-TestRegistry

        $vNoRepo = Test-PqStartTarget -Registry $reg -StrictRepo
        Assert-True (-not $vNoRepo.ok -and $vNoRepo.name -ceq 'ArgumentInvalid') "expected ArgumentInvalid without -Repo, got $($vNoRepo.name)"

        $vWithTicket = Test-PqStartTarget -Registry $reg -Ticket 'alpha:A-0001' -StrictRepo
        Assert-True (-not $vWithTicket.ok -and $vWithTicket.name -ceq 'ArgumentConflict') "expected ArgumentConflict with -Ticket, got $($vWithTicket.name)"

        $vBoth = Test-PqStartTarget -Registry $reg -Ticket 'alpha:A-0001' -Repo 'alpha' -StrictRepo
        Assert-True (-not $vBoth.ok -and $vBoth.name -ceq 'ArgumentConflict') "expected ArgumentConflict with -Ticket and -Repo, got $($vBoth.name)"

        $vUnknown = Test-PqStartTarget -Registry $reg -Repo 'unknown' -StrictRepo
        Assert-True (-not $vUnknown.ok -and $vUnknown.name -ceq 'UnknownRepoKey') "expected UnknownRepoKey, got $($vUnknown.name)"

        $vOk = Test-PqStartTarget -Registry $reg -Repo 'alpha' -StrictRepo
        Assert-True ($vOk.ok) 'expected valid -Repo alpha -StrictRepo'

        $rcLoop = Start-PqLoop -Registry $reg -StrictRepo 6>$null
        Assert-Eq $rcLoop 2 'Start-PqLoop -StrictRepo without -OnlyRepo returns 2'
        Assert-Eq ([IO.Directory]::GetFiles((Join-Path $portfolio 'run'), 'worker-*.json').Count) 0 'no worker slot taken on invalid Start-PqLoop'

        # CLI checks via a single child pwsh invocation (hashtable splat so -StrictRepo binds as a switch, not $Target)
        $cliScript = @"
`$ErrorActionPreference = 'Continue'
`$env:SZA_PORTFOLIO_ROOT = '$($portfolio.Replace("'", "''"))'
`$pq = '$($pqScript.Replace("'", "''"))'
`$origErr = [Console]::Error
foreach (`$pair in @(
    @{ Name = 'alone';  Params = @{ Verb = 'start'; StrictRepo = `$true } },
    @{ Name = 'ticket'; Params = @{ Verb = 'start'; StrictRepo = `$true; Ticket = 'alpha:A-0001' } }
)) {
    `$sw = [IO.StringWriter]::new()
    try {
        [Console]::SetError(`$sw)
        `$p = `$pair.Params
        `$null = & `$pq @p
        `$code = `$LASTEXITCODE
    }
    finally {
        [Console]::SetError(`$origErr)
    }
    `$errText = (`$sw.ToString().Trim() -replace '[\r\n]+', ' | ')
    Write-Output "CLI|`$(`$pair.Name)|`$code|`$errText"
}
"@
        $cliLines = @(& pwsh -NoProfile -Command $cliScript | Where-Object { $_ -like 'CLI|*' })
        Assert-Eq $cliLines.Count 2 'both CLI refusal checks ran'
        foreach ($row in $cliLines) {
            $parts = $row -split '\|', 4
            $cName = $parts[1]; $cCode = [int]$parts[2]; $cErr = $parts[3]
            $pat = if ($cName -ceq 'alone') { 'pq: ArgumentInvalid - ' } else { 'pq: ArgumentConflict - ' }
            Assert-Eq $cCode 2 "CLI $cName exit code"
            Assert-True ($cErr -match $pat) "CLI $cName stderr matched '$pat', got: $cErr"
        }
        Assert-Eq ([IO.Directory]::GetFiles((Join-Path $portfolio 'run'), 'worker-*.json').Count) 0 'CLI refusals took no worker slot'

        # Static AST check of pq.ps1
        $pqTokens = $null; $pqErrors = $null
        $pqAst = [Management.Automation.Language.Parser]::ParseFile($pqScript, [ref]$pqTokens, [ref]$pqErrors)
        Assert-Eq $pqErrors.Count 0 'pq.ps1 parses cleanly'
        $hasStrictParam = @($pqAst.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -ceq 'StrictRepo' -and $_.StaticType.Name -cin @('switch', 'SwitchParameter') }).Count -eq 1
        Assert-True $hasStrictParam 'pq.ps1 declares [switch]$StrictRepo'
        $startFn = $pqAst.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Invoke-PqStart' }, $true)
        $startTxt = $startFn.Extent.Text
        Assert-True ($startTxt -match 'Test-PqStartTarget[^\r\n]*-StrictRepo:\$StrictRepo') 'Invoke-PqStart forwards -StrictRepo to Test-PqStartTarget'
        Assert-True ($startTxt -match 'if \(\$StrictRepo\) \{ \$a\.StrictRepo = \$true \}') 'Invoke-PqStart forwards -StrictRepo to Start-PqLoop'
        $pqRaw = [IO.File]::ReadAllText($pqScript)
        Assert-True ($pqRaw -match '-Repo <key> \[-StrictRepo\]') 'pq -Help documents -StrictRepo'
    }

    # ---- Case 2: Pinned pick when ready ----
    Test-Case '2. pinned pick beats higher-rank repo, writes worker state, run.start strictRepo=false, full sync' {
        Reset-Portfolio
        $reg = Write-TestRegistry
        $script:syncKeys = [Collections.Generic.List[string]]::new()
        $script:workerAtPass = $null
        $script:ranPicks = [Collections.Generic.List[string]]::new()

        try {
            function Get-PqCodeMaxWriteTime { return [datetime]::MinValue }
            function Invoke-PqDiscovery { param($Registry, $Seen, $HarnessRoot, $Log, $Run, $Worker) return $null }
            function Invoke-PqLedgerWatch { param($Registry, $Log, $Run, $Worker, $Repos, $LivePasses, $PathsCache) return $null }
            function Write-PqOwnerAction { param($Verb) }
            function Sync-PqRegisteredQueues { param($Path, $Registry, $Key, [switch]$Log) $script:syncKeys.Add([string]$Key); return $null }
            function Get-PqTranscriptOccupiedRepos { param($Registry, $HarnessRoot, $SkipRepos) return [ordered]@{} }
            function Get-PqRepoOccupancy { param($Repo, $Registry, $HarnessRoot, [switch]$NoLease, [switch]$NoLock, [switch]$SkipTranscript, [string]$TicketId) return @{ occupied = $false; by = $null; holderKind = $null; ageSeconds = 0; freeInSeconds = 0; detail = '' } }
            function Get-PqNextRank {
                param($Registry, $HarnessRoot, $Exclude, $Occupied, $Slots, $StopAfter, $NamedTicket, $OnlyRepo, [switch]$FirstHead, $HeadFilter, $HeadLift, $AvailabilityFilter, $PickerCache, $RankSnapshots)
                if ($OnlyRepo -ceq 'alpha') {
                    return @{ candidates = @((New-MockCand 'alpha' 'A-0001')); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); availabilityRefused = @(); ms = 1 }
                }
                return @{ candidates = @((New-MockCand 'beta' 'B-0001')); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); availabilityRefused = @(); ms = 1 }
            }
            function Invoke-PqPassChild {
                param($Script, $RepoPath, $TicketId, $TicketTitle, $Instance, $PermissionMode, $OnStarted, $AgentArgs, $OnTick, $StopWatcher, $OnBeat, $Follow, $LogPath, [switch]$Compact, $StatusBefore, $Slot, $PassNum, $Agent, $PermitRepo, $PermitPass, $RouteMax, $AgentCeiling, $TicketGrade, [switch]$CrossAudit, $ImplAgent, $ImplModel, $CrossAuditTrigger, $CrossAuditBounce, $Concurrent, $AllowedDomains)
                $script:ranPicks.Add("$Instance`:$TicketId")
                $script:workerAtPass = Read-PqState (Join-Path $portfolio 'run\worker-1.json')
                return @{ code = 0; pid = 12345; killed = $false; halted = $false; failed = $false; error = '' }
            }
            function Read-PqPassOutcome {
                param($RepoPath, $Instance, $TicketId, $StatusBefore, $ChildExitCode, $HarnessRoot, $JournalOffset)
                return (New-MockPassOutcome)
            }

            $rc = Start-PqLoop -Registry $reg -OnlyRepo 'alpha' -MaxTickets 1 -Until ([DateTime]::Now.AddSeconds(15)) 6>$null
            Assert-Eq $rc 0 'pinned start exit code'
            Assert-Eq ($script:ranPicks -join ',') 'pq1:A-0001' 'alpha beats higher-rank beta'
            Assert-Eq $script:workerAtPass.pinnedRepo 'alpha' 'worker pinnedRepo'
            Assert-Eq $script:workerAtPass.strictRepo $false 'worker strictRepo'
            Assert-Eq $script:workerAtPass.workMode 'pinned' 'worker workMode'
            Assert-True ($script:syncKeys.Count -ge 1 -and $script:syncKeys[0] -ceq '') "expected full queue sync (-Key ''), got: $($script:syncKeys -join '|')"

            $startEv = @(Read-AllEvents | Where-Object { $_.ev -ceq 'run.start' }) | Select-Object -First 1
            Assert-True ($null -ne $startEv) 'run.start event emitted'
            Assert-Eq $startEv.d.target 'repo:alpha' 'run.start target'
            Assert-Eq $startEv.d.strictRepo $false 'run.start strictRepo=false'
        }
        finally { Restore-MockedFns }
    }

    # ---- Case 3: Fallback + next-turn return (with rank cache) + cross-audit ordering ----
    Test-Case '3. fallback to general queue, return to pinned repo with rank cache, and cross-audit ordering' {
        Reset-Portfolio
        $reg = Write-TestRegistry -RankCacheTtl 30
        $script:alphaReady = $false
        $script:seenModes = [Collections.Generic.List[string]]::new()
        $script:ranTickets = [Collections.Generic.List[string]]::new()

        try {
            function Get-PqCodeMaxWriteTime { return [datetime]::MinValue }
            function Invoke-PqDiscovery { param($Registry, $Seen, $HarnessRoot, $Log, $Run, $Worker) return $null }
            function Invoke-PqLedgerWatch { param($Registry, $Log, $Run, $Worker, $Repos, $LivePasses, $PathsCache) return $null }
            function Write-PqOwnerAction { param($Verb) }
            function Sync-PqRegisteredQueues { param($Path, $Registry, $Key, [switch]$Log) return $null }
            function Get-PqTranscriptOccupiedRepos { param($Registry, $HarnessRoot, $SkipRepos) return [ordered]@{} }
            function Get-PqRepoOccupancy { param($Repo, $Registry, $HarnessRoot, [switch]$NoLease, [switch]$NoLock, [switch]$SkipTranscript, [string]$TicketId) return @{ occupied = $false; by = $null; holderKind = $null; ageSeconds = 0; freeInSeconds = 0; detail = '' } }
            function Get-PqNextRank {
                param($Registry, $HarnessRoot, $Exclude, $Occupied, $Slots, $StopAfter, $NamedTicket, $OnlyRepo, [switch]$FirstHead, $HeadFilter, $HeadLift, $AvailabilityFilter, $PickerCache, $RankSnapshots)
                if ($OnlyRepo -ceq 'alpha') {
                    if ($script:alphaReady) {
                        return @{ candidates = @((New-MockCand 'alpha' 'A-0001')); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); availabilityRefused = @(); ms = 1 }
                    }
                    return @{ candidates = @(); events = @(); skipped = @([ordered]@{ repo = 'alpha'; why = 'noCandidate' }); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); availabilityRefused = @(); ms = 1 }
                }
                return @{ candidates = @((New-MockCand 'beta' 'B-0001'), (New-MockCand 'beta' 'B-0002')); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); availabilityRefused = @(); ms = 1 }
            }
            function Invoke-PqPassChild {
                param($Script, $RepoPath, $TicketId, $TicketTitle, $Instance, $PermissionMode, $OnStarted, $AgentArgs, $OnTick, $StopWatcher, $OnBeat, $Follow, $LogPath, [switch]$Compact, $StatusBefore, $Slot, $PassNum, $Agent, $PermitRepo, $PermitPass, $RouteMax, $AgentCeiling, $TicketGrade, [switch]$CrossAudit, $ImplAgent, $ImplModel, $CrossAuditTrigger, $CrossAuditBounce, $Concurrent, $AllowedDomains)
                $st = Read-PqState (Join-Path $portfolio 'run\worker-1.json')
                $script:seenModes.Add("$($st.pinnedRepo)|$($st.workMode)|$($st.repository):$($st.ticket)")
                $script:ranTickets.Add($TicketId)
                # Turn 2: alpha becomes ready after fallback pass runs!
                $script:alphaReady = $true
                return @{ code = 0; pid = 12345; killed = $false; halted = $false; failed = $false; error = '' }
            }
            function Read-PqPassOutcome {
                param($RepoPath, $Instance, $TicketId, $StatusBefore, $ChildExitCode, $HarnessRoot, $JournalOffset)
                return (New-MockPassOutcome)
            }

            $rc = Start-PqLoop -Registry $reg -OnlyRepo 'alpha' -MaxTickets 2 -Until ([DateTime]::Now.AddSeconds(15)) 6>$null
            Assert-Eq $rc 0 'two-turn fallback+return exit code'
            Assert-Eq ($script:seenModes -join ';') 'alpha|fallback|beta:B-0001;alpha|pinned|alpha:A-0001' 'fallback then immediate return to alpha despite cached beta:B-0002'

            # 3b: Cross-audit fallback ordering
            Reset-Portfolio
            $regCa = Write-TestRegistry -CrossAuditEnabled $true
            $script:caCalls = [Collections.Generic.List[string]]::new()
            $script:caAlphaReady = $true
            $script:caRan = [Collections.Generic.List[string]]::new()
            function Select-PqPendingCrossAuditCandidate {
                param($Registry, $HarnessRoot, $Occupied, $StoppedRepos, $QueueHeldRepos, $StopRepos, $StopAgents, $StopTickets, $CapRepos, $Exclude, $OnlyRepo, $PinnedRepo, $Log, $RunId, $Slot)
                $script:caCalls.Add("only=$OnlyRepo|pin=$PinnedRepo")
                if (-not $OnlyRepo) {
                    return @{
                        entry  = [pscustomobject]@{ repo = 'beta'; id = 'B-0099'; implementerAgent = 'gemini'; implementerModel = 'neon'; trigger = 'grade'; bounces = 0 }
                        repo   = $regCa.repos[0]
                        record = [pscustomobject]@{ id = 'B-0099'; name = 'ca-beta'; status = 'Implemented'; priority = 50 }
                        pick   = @{ agent = 'codex'; model = 'gpt-6.2-sol'; effort = 'default'; template = ''; route = $null; score = 60; why = 'crossAudit'; fallbacks = @(); record = @($regCa.agents | Where-Object { $_.name -ceq 'codex' })[0]; routeMax = 100 }
                    }
                }
                return $null
            }
            function Get-PqNextRank {
                param($Registry, $HarnessRoot, $Exclude, $Occupied, $Slots, $StopAfter, $NamedTicket, $OnlyRepo, [switch]$FirstHead, $HeadFilter, $HeadLift, $AvailabilityFilter, $PickerCache, $RankSnapshots)
                if ($OnlyRepo -ceq 'alpha' -and $script:caAlphaReady) {
                    return @{ candidates = @((New-MockCand 'alpha' 'A-0001')); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); availabilityRefused = @(); ms = 1 }
                }
                if (-not $OnlyRepo) {
                    return @{ candidates = @((New-MockCand 'gamma' 'G-0001')); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); availabilityRefused = @(); ms = 1 }
                }
                return @{ candidates = @(); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); availabilityRefused = @(); ms = 1 }
            }
            function Invoke-PqPassChild {
                param($Script, $RepoPath, $TicketId, $TicketTitle, $Instance, $PermissionMode, $OnStarted, $AgentArgs, $OnTick, $StopWatcher, $OnBeat, $Follow, $LogPath, [switch]$Compact, $StatusBefore, $Slot, $PassNum, $Agent, $PermitRepo, $PermitPass, $RouteMax, $AgentCeiling, $TicketGrade, [switch]$CrossAudit, $ImplAgent, $ImplModel, $CrossAuditTrigger, $CrossAuditBounce, $Concurrent, $AllowedDomains)
                $script:caRan.Add($TicketId)
                $script:caAlphaReady = $false
                return @{ code = 0; pid = 12345; killed = $false; halted = $false; failed = $false; error = '' }
            }
            $rcCa = Start-PqLoop -Registry $regCa -OnlyRepo 'alpha' -MaxTickets 2 -Until ([DateTime]::Now.AddSeconds(15)) 6>$null
            Assert-Eq $rcCa 0 'cross-audit fallback exit code'
            Assert-Eq ($script:caRan -join ',') 'A-0001,B-0099' 'pinned normal ticket beats general cross-audit; empty pin falls back to general cross-audit'
            Assert-True (@($script:caCalls | Where-Object { $_ -ceq 'only=|pin=alpha' }).Count -ge 1) 'general cross-audit keeps PinnedRepo=alpha for transcript exemption'
        }
        finally { Restore-MockedFns }
    }

    # ---- Case 4: -StrictRepo stays strict ----
    Test-Case '4. -StrictRepo never falls back, syncs own project only, skips transcript scan, logs strictRepo=true' {
        Reset-Portfolio
        $reg = Write-TestRegistry
        $script:strictSyncKeys = [Collections.Generic.List[string]]::new()
        $script:strictTranscriptCalls = 0
        $script:strictPasses = 0
        $script:strictWorker = $null

        try {
            function Get-PqCodeMaxWriteTime { return [datetime]::MinValue }
            function Invoke-PqDiscovery { param($Registry, $Seen, $HarnessRoot, $Log, $Run, $Worker) return $null }
            function Invoke-PqLedgerWatch { param($Registry, $Log, $Run, $Worker, $Repos, $LivePasses, $PathsCache) return $null }
            function Write-PqOwnerAction { param($Verb) }
            function Sync-PqRegisteredQueues { param($Path, $Registry, $Key, [switch]$Log) $script:strictSyncKeys.Add([string]$Key); return $null }
            function Get-PqTranscriptOccupiedRepos { param($Registry, $HarnessRoot, $SkipRepos) $script:strictTranscriptCalls++; return [ordered]@{} }
            function Get-PqRepoOccupancy { param($Repo, $Registry, $HarnessRoot, [switch]$NoLease, [switch]$NoLock, [switch]$SkipTranscript, [string]$TicketId) return @{ occupied = $false; by = $null; holderKind = $null; ageSeconds = 0; freeInSeconds = 0; detail = '' } }
            function Get-PqNextRank {
                param($Registry, $HarnessRoot, $Exclude, $Occupied, $Slots, $StopAfter, $NamedTicket, $OnlyRepo, [switch]$FirstHead, $HeadFilter, $HeadLift, $AvailabilityFilter, $PickerCache, $RankSnapshots)
                if ($OnlyRepo -ceq 'alpha') {
                    return @{ candidates = @(); events = @(); skipped = @([ordered]@{ repo = 'alpha'; why = 'noCandidate' }); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); availabilityRefused = @(); ms = 1 }
                }
                return @{ candidates = @((New-MockCand 'beta' 'B-0001')); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); availabilityRefused = @(); ms = 1 }
            }
            function Invoke-PqPassChild {
                param($Script, $RepoPath, $TicketId, $TicketTitle, $Instance, $PermissionMode, $OnStarted, $AgentArgs, $OnTick, $StopWatcher, $OnBeat, $Follow, $LogPath, [switch]$Compact, $StatusBefore, $Slot, $PassNum, $Agent, $PermitRepo, $PermitPass, $RouteMax, $AgentCeiling, $TicketGrade, [switch]$CrossAudit, $ImplAgent, $ImplModel, $CrossAuditTrigger, $CrossAuditBounce, $Concurrent, $AllowedDomains)
                $script:strictPasses++
                $script:strictWorker = Read-PqState (Join-Path $portfolio 'run\worker-1.json')
                return @{ code = 0; pid = 12345; killed = $false; halted = $false; failed = $false; error = '' }
            }
            function Read-PqPassOutcome {
                param($RepoPath, $Instance, $TicketId, $StatusBefore, $ChildExitCode, $HarnessRoot, $JournalOffset)
                return (New-MockPassOutcome)
            }

            $rcEmpty = Start-PqLoop -Registry $reg -OnlyRepo 'alpha' -StrictRepo -Drain -Until ([DateTime]::Now.AddSeconds(15)) 6>$null
            Assert-Eq $rcEmpty 3 'strict empty -Drain exits 3'
            Assert-Eq $script:strictPasses 0 'strict launched zero passes'
            Assert-Eq $script:strictTranscriptCalls 0 'strict made zero transcript scans'
            Assert-True ($script:strictSyncKeys.Count -ge 1 -and $script:strictSyncKeys[0] -ceq 'alpha') "strict synced only alpha, got: $($script:strictSyncKeys -join '|')"
            $startEv = @(Read-AllEvents | Where-Object { $_.ev -ceq 'run.start' }) | Select-Object -First 1
            Assert-Eq $startEv.d.target 'repo:alpha' 'strict run.start target'
            Assert-Eq $startEv.d.strictRepo $true 'strict run.start strictRepo=true'

            # Strict when pinned repo IS ready
            function Get-PqNextRank {
                param($Registry, $HarnessRoot, $Exclude, $Occupied, $Slots, $StopAfter, $NamedTicket, $OnlyRepo, [switch]$FirstHead, $HeadFilter, $HeadLift, $AvailabilityFilter, $PickerCache, $RankSnapshots)
                return @{ candidates = @((New-MockCand 'alpha' 'A-0001')); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); availabilityRefused = @(); ms = 1 }
            }
            $rcReady = Start-PqLoop -Registry $reg -OnlyRepo 'alpha' -StrictRepo -MaxTickets 1 -Until ([DateTime]::Now.AddSeconds(15)) 6>$null
            Assert-Eq $rcReady 0 'strict ready exit 0'
            Assert-Eq $script:strictWorker.pinnedRepo 'alpha' 'strict worker pinnedRepo'
            Assert-Eq $script:strictWorker.strictRepo $true 'strict worker strictRepo'
            Assert-Eq $script:strictWorker.workMode 'pinned' 'strict worker workMode'
        }
        finally { Restore-MockedFns }
    }

    # ---- Case 5: Real transcript occupancy during pinned & fallback ----
    Test-Case '5. real transcripts skipped for pinned alpha, honored for fallback beta (picks gamma)' {
        Reset-Portfolio
        $reg = Write-TestRegistry
        Write-ManualTranscript $alphaPath
        Write-ManualTranscript $betaPath
        $script:occRuns = [Collections.Generic.List[string]]::new()
        $script:occAlphaReady = $true

        try {
            function Get-PqCodeMaxWriteTime { return [datetime]::MinValue }
            function Invoke-PqDiscovery { param($Registry, $Seen, $HarnessRoot, $Log, $Run, $Worker) return $null }
            function Invoke-PqLedgerWatch { param($Registry, $Log, $Run, $Worker, $Repos, $LivePasses, $PathsCache) return $null }
            function Write-PqOwnerAction { param($Verb) }
            function Sync-PqRegisteredQueues { param($Path, $Registry, $Key, [switch]$Log) return $null }
            function Get-PqRepoOccupancy { param($Repo, $Registry, $HarnessRoot, [switch]$NoLease, [switch]$NoLock, [switch]$SkipTranscript, [string]$TicketId) & $realFns.RepoOcc -Repo $Repo -Registry $Registry -HarnessRoot $HarnessRoot -NoLease -NoLock -SkipTranscript:$SkipTranscript -TicketId $TicketId }
            function Get-PqNextRank {
                param($Registry, $HarnessRoot, $Exclude, $Occupied, $Slots, $StopAfter, $NamedTicket, $OnlyRepo, [switch]$FirstHead, $HeadFilter, $HeadLift, $AvailabilityFilter, $PickerCache, $RankSnapshots)
                if ($OnlyRepo -ceq 'alpha') {
                    if ($script:occAlphaReady) {
                        return @{ candidates = @((New-MockCand 'alpha' 'A-0001')); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); availabilityRefused = @(); ms = 1 }
                    }
                    return @{ candidates = @(); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); availabilityRefused = @(); ms = 1 }
                }
                foreach ($pair in @(@('beta', 'B-0001'), @('gamma', 'G-0001'))) {
                    if (@($Occupied) -cnotcontains $pair[0]) {
                        return @{ candidates = @((New-MockCand $pair[0] $pair[1])); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); availabilityRefused = @(); ms = 1 }
                    }
                }
                return @{ candidates = @(); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @(); thrashHeld = @(); headRefused = @(); lifts = @(); availabilityRefused = @(); ms = 1 }
            }
            function Invoke-PqPassChild {
                param($Script, $RepoPath, $TicketId, $TicketTitle, $Instance, $PermissionMode, $OnStarted, $AgentArgs, $OnTick, $StopWatcher, $OnBeat, $Follow, $LogPath, [switch]$Compact, $StatusBefore, $Slot, $PassNum, $Agent, $PermitRepo, $PermitPass, $RouteMax, $AgentCeiling, $TicketGrade, [switch]$CrossAudit, $ImplAgent, $ImplModel, $CrossAuditTrigger, $CrossAuditBounce, $Concurrent, $AllowedDomains)
                $st = Read-PqState (Join-Path $portfolio 'run\worker-1.json')
                $script:occRuns.Add("$($st.repository):$TicketId`:$($st.workMode)")
                $script:occAlphaReady = $false
                return @{ code = 0; pid = 12345; killed = $false; halted = $false; failed = $false; error = '' }
            }
            function Read-PqPassOutcome {
                param($RepoPath, $Instance, $TicketId, $StatusBefore, $ChildExitCode, $HarnessRoot, $JournalOffset)
                return (New-MockPassOutcome)
            }

            $rc = Start-PqLoop -Registry $reg -OnlyRepo 'alpha' -MaxTickets 2 -Until ([DateTime]::Now.AddSeconds(15)) 6>$null
            Assert-Eq $rc 0 'transcript occupancy run exit 0'
            Assert-Eq ($script:occRuns -join ',') 'alpha:A-0001:pinned,gamma:G-0001:fallback' 'alpha transcript skipped, beta transcript honored so gamma picked'

            $occEvents = @(Read-AllEvents | Where-Object { $_.ev -ceq 'repo.occupied' } | ForEach-Object { [string]$_.repo })
            Assert-True ($occEvents -ccontains 'beta') "expected repo.occupied for beta, got: $($occEvents -join ',')"
            Assert-True ($occEvents -cnotcontains 'alpha') "alpha must not emit repo.occupied, got: $($occEvents -join ',')"
        }
        finally { Restore-MockedFns }
    }

    # ---- Case 6: Worker state preservation, Get-PqWorkerFiles, Invoke-PqStatus, Write-PqBriefWorkers ----
    Test-Case '6. worker state preservation across wait/assign/carry, Get-PqWorkerFiles, pq status & pq brief' {
        Reset-Portfolio
        $reg = Write-TestRegistry
        $slot = Get-PqWorkerSlot -Registry $reg -PinnedRepo 'alpha' -StrictRepo:$false
        Assert-Eq $slot 1 'allocated slot 1'
        $wf1 = Join-Path $portfolio 'run\worker-1.json'
        $s0 = Read-PqState $wf1
        Assert-Eq "$($s0.pinnedRepo)|$($s0.strictRepo)|$($s0.workMode)" 'alpha|False|idle' 'slot init idle pinned state'

        $null = Set-PqWorkerWait -Slot 1 -Agents @('gemini')
        $sWait = Read-PqState $wf1
        Assert-Eq "$($sWait.pinnedRepo)|$($sWait.strictRepo)|$($sWait.workMode)|$($sWait.waitAgent)" 'alpha|False|idle|gemini' 'Set-PqWorkerWait preserves pin'

        Clear-PqWorkerWait -Slot 1
        $sClear = Read-PqState $wf1
        Assert-Eq "$($sClear.pinnedRepo)|$($sClear.strictRepo)|$($sClear.workMode)" 'alpha|False|idle' 'Clear-PqWorkerWait preserves pin'

        Assert-True (Request-PqWorkerAssignment -Slot 1 -Repo $reg.repos[0] -Ticket 'B-0001' -Title 'Beta' -Agent 'gemini' -AgentMax 1) 'assign beta fallback'
        $sFb = Read-PqState $wf1
        Assert-Eq "$($sFb.pinnedRepo)|$($sFb.strictRepo)|$($sFb.workMode)" 'alpha|False|fallback' 'fallback assignment sets workMode=fallback'

        Set-PqWorkerState -Slot 1 -Repo $null -Ticket $null
        $sBetween = Read-PqState $wf1
        Assert-Eq "$($sBetween.pinnedRepo)|$($sBetween.strictRepo)|$($sBetween.workMode)" 'alpha|False|idle' 'clearing assignment restores workMode=idle while keeping pin'

        Assert-True (Request-PqWorkerAssignment -Slot 1 -Repo $reg.repos[2] -Ticket 'A-0001' -Title 'Alpha' -Agent 'gemini' -AgentMax 1) 'assign alpha pinned'
        $sPin = Read-PqState $wf1
        Assert-Eq "$($sPin.pinnedRepo)|$($sPin.strictRepo)|$($sPin.workMode)" 'alpha|False|pinned' 'pinned assignment sets workMode=pinned'

        Set-PqWorkerState -Slot 1 -Repo $null -Ticket $null -Carry 'beta:B-0001' -CarryAgent 'gemini'
        $sCarry = Read-PqState $wf1
        Assert-Eq "$($sCarry.pinnedRepo)|$($sCarry.strictRepo)|$($sCarry.workMode)|$($sCarry.drainCarry)" 'alpha|False|idle|beta:B-0001' 'drain carry preserves pin and sets idle'

        $gwf = @(Get-PqWorkerFiles)
        Assert-Eq $gwf.Count 1 'Get-PqWorkerFiles returns 1 worker'
        Assert-Eq "$($gwf[0].pinnedRepo)|$($gwf[0].strictRepo)|$($gwf[0].workMode)" 'alpha|False|idle' 'Get-PqWorkerFiles exposes pin/mode fields'

        # AST-extract Invoke-PqStatus (matching pq-worker-reliability.tests.ps1 isolation)
        $pqTokens = $null; $pqErrors = $null
        $pqAst = [Management.Automation.Language.Parser]::ParseFile($pqScript, [ref]$pqTokens, [ref]$pqErrors)
        $statusFn = $pqAst.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Invoke-PqStatus' }, $true)
        . ([scriptblock]::Create($statusFn.Extent.Text))
        function Read-PqRegistryIfAny { return $null }
        function Read-PqCliEvents { param([switch]$Today, [string]$EventName) return @() }
        function Get-PqDeviceLeases { return @{ leases = @() } }
        function Resolve-InboxSpoolRoot { param($x) return '' }
        function Get-InboxSpoolAge { param($Root) return $null }
        function Get-InboxDrainSummary { param($Root) return $null }
        function Get-PqLastDeliveries { return @() }
        function Format-InboxSpoolStatusLines { param($Spool) return @() }

        $liveStart = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')
        $nowIso = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
        $writeW = {
            param([int]$Slot, [hashtable]$Extra)
            $o = [ordered]@{ pid = $PID; startedAt = $liveStart; repository = 'alpha'; ticket = 'A-0001'; title = ''; agent = 'gemini'; since = $nowIso; seen = $nowIso }
            foreach ($k in $Extra.Keys) { $o[$k] = $Extra[$k] }
            [IO.File]::WriteAllText((Join-Path $portfolio "run\worker-$Slot.json"), ($o | ConvertTo-Json -Compress), $utf8)
        }

        $cases = @(
            @{ Extra = @{ pinnedRepo = 'alpha'; strictRepo = $false; workMode = 'pinned' };   ExpectStatus = 'pinned=alpha [pinned]';           ExpectBrief = '[pinned=alpha]';           JPin = 'alpha'; JStrict = $false; JMode = 'pinned' },
            @{ Extra = @{ repository = 'beta'; ticket = 'B-0001'; pinnedRepo = 'alpha'; strictRepo = $false; workMode = 'fallback' }; ExpectStatus = 'pinned=alpha [general fallback]'; ExpectBrief = '[pinned=alpha, fallback]'; JPin = 'alpha'; JStrict = $false; JMode = 'fallback' },
            @{ Extra = @{ repository = $null; ticket = $null; pinnedRepo = 'alpha'; strictRepo = $false; workMode = 'idle' };     ExpectStatus = 'pinned=alpha [idle]';             ExpectBrief = '[pinned=alpha, idle]';     JPin = 'alpha'; JStrict = $false; JMode = 'idle' },
            @{ Extra = @{ pinnedRepo = 'alpha'; strictRepo = $true; workMode = 'pinned' };    ExpectStatus = 'pinned=alpha [strict, pinned]';   ExpectBrief = '[pinned=alpha, strict]';   JPin = 'alpha'; JStrict = $true;  JMode = 'pinned' },
            @{ Extra = @{ repository = $null; ticket = $null; pinnedRepo = 'alpha'; strictRepo = $true; workMode = 'idle' };      ExpectStatus = 'pinned=alpha [strict, idle]';     ExpectBrief = '[pinned=alpha, strict, idle]'; JPin = 'alpha'; JStrict = $true; JMode = 'idle' },
            @{ Extra = @{};                                                                    ExpectStatus = '';                                ExpectBrief = '';                         JPin = $null;   JStrict = $false; JMode = $null },
            @{ Extra = @{ pinnedRepo = 'alpha'; strictRepo = $false };                         ExpectStatus = '';                                ExpectBrief = '';                         JPin = 'alpha'; JStrict = $false; JMode = $null },
            @{ Extra = @{ pinnedRepo = 'alpha'; strictRepo = $false; workMode = 'mystery' };   ExpectStatus = '';                                ExpectBrief = '';                         JPin = 'alpha'; JStrict = $false; JMode = 'mystery' },
            @{ Extra = @{ pinnedRepo = 'alpha'; strictRepo = $true; workMode = 'fallback' };   ExpectStatus = '';                                ExpectBrief = '';                         JPin = 'alpha'; JStrict = $true;  JMode = 'fallback' }
        )

        foreach ($c in $cases) {
            & $writeW 1 $c.Extra
            $Json = $true; $Next = $false
            $jRaw = (Invoke-PqStatus | Where-Object { $_ -is [string] }) -join "`n"
            $jObj = ConvertFrom-Json -InputObject $jRaw -DateKind String
            $jw = $jObj.workers[0]
            Assert-Eq $jw.pinnedRepo $c.JPin "status -Json pinnedRepo ($($c.ExpectStatus))"
            Assert-Eq $jw.strictRepo $c.JStrict "status -Json strictRepo ($($c.ExpectStatus))"
            Assert-Eq $jw.workMode $c.JMode "status -Json workMode ($($c.ExpectStatus))"

            $Json = $false
            $tLine = @(Invoke-PqStatus | Where-Object { $_ -is [string] -and $_ -match '^\s+slot 1\b' })[0]
            $bLine = @(Write-PqBriefWorkers | Where-Object { $_ -match '^\s+1:' })[0]
            if ($c.ExpectStatus) {
                Assert-True ($tLine.Contains($c.ExpectStatus)) "status text expected '$($c.ExpectStatus)', got: $tLine"
                Assert-True ($bLine.Contains($c.ExpectBrief)) "brief text expected '$($c.ExpectBrief)', got: $bLine"
            }
            else {
                Assert-True (-not $tLine.Contains('pinned=')) "status legacy line must omit pinned=, got: $tLine"
                Assert-True (-not $bLine.Contains('[pinned=')) "brief legacy line must omit [pinned=], got: $bLine"
            }
        }
    }
}
finally {
    Restore-MockedFns
    $env:SZA_PORTFOLIO_ROOT = $priorRoot
    $env:SZA_PROJECT_ROOT = $priorProject
    $env:USERPROFILE = $priorProfile
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "pq-pinned-fallback: passed=$($script:passed) failed=$($script:failed)"
if ($script:failed -gt 0) { exit 1 }
exit 0
