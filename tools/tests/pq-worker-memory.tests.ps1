#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for CANONR-1383: in-process pq worker cache clearing, GC compaction, privateMb telemetry,
    read-only worker memory snapshot, and bounded memory across repeated rank/clear cycles.

.DESCRIPTION
    Cases:
      1. Clear-SzaFileDoTextCache clears global:SzaFileDoTextStore; text store enforces the 16MB UTF-16 char cap
         with accurate subtraction on stale eviction and overwrite.
      2. Reset-PqPreflightCache clears PqDotSourceCache, SzaSpecCatalogJsonlCache, SzaProfileAppCache, and
         in-module caches while keeping the persistent PqPreflightModule instance intact.
      3. Invoke-PqTurnMemoryTrim clears PickerCache, RankSnapshots, text store, preflight caches, and compacts GC.
      4. Set-PqWorkerState and Update-PqWorkerSeen record privateMb (1 decimal) in run/worker-<k>.json;
         Get-PqWorkerMemorySnapshot returns live worker rows and skips dead PIDs.
      5. Repeated synthetic multi-repo Get-PqNextRank + Invoke-PqTurnMemoryTrim cycles keep text/jsonl caches empty
         and post-trim managed GC heap bounded.
      6. Read-SzaFileDoStreamLine chunked BaseStream line reader preserves leftover bytes across multi-frame reads,
         strips trailing CR (including split across 64 KB boundary), decodes multi-byte UTF-8 across chunk boundary,
         handles EOF/empty lines/timeout, keeps post-GC heap bounded across repeated 4 MB lines, and filedo-mcp.ps1
         contains zero ReadLineAsync calls while clearing LineState on close.
      7. Start-PqLoop captures headsCount before clearing rank/availProvSnap/availResSnap, trims right before
         Invoke-PqPassChild (after Close-SzaFileDoMcpClient), and trims once + re-evaluates Test-PqWorkerRecycleDue
         before emitting run.recycle on memory/both (skipping trim on age-only).

    Touches a throwaway scratch folder in %TEMP% and removes it in finally.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$harnessRoot = Join-Path $repoRoot 'tools\harness'
$lib = Join-Path $harnessRoot 'portfolio\lib'

. (Join-Path $harnessRoot 'lib\function-check.ps1')
. (Join-Path $harnessRoot 'lib\filedo-cli.ps1')
foreach ($f in 'paths.ps1','events.ps1','delivery.ps1','registry.ps1','queue-file.ps1','health.ps1','picker.ps1','rank.ps1','ledger-watch.ps1','xrepo.ps1','inbox.ps1','queue-order.ps1','inbox-spool.ps1','inbox-drain.ps1','discovery.ps1','loop.ps1','agents.ps1','stop.ps1','occupancy.ps1','resources.ps1','safety-net.ps1','waiting.ps1','console.ps1','analysis.ps1','releases.ps1') {
    . (Join-Path $lib $f)
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-worker-mem-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($scratch)
$origPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
$origReuse = $env:SZA_PQ_RANK_REUSE
$origDisable = $env:FILEDO_CLI_DISABLE
$origStats = $env:FILEDO_CLI_STATS_LOG

$passed = 0
function Assert-True([string]$Label, [bool]$Condition, [string]$Detail = '') {
    if (-not $Condition) { throw "$Label FAILED$(if ($Detail) { ": $Detail" })" }
    $script:passed++
}

try {
    $env:SZA_PORTFOLIO_ROOT = $scratch
    $env:SZA_PQ_RANK_REUSE = '0'
    $env:FILEDO_CLI_STATS_LOG = '0'
    Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue

    # Case 1: Clear-SzaFileDoTextCache and 16MB char cap with overwrite/stale accounting
    Write-Host 'Case 1: Clear-SzaFileDoTextCache and 16MB char cap...' -NoNewline
    $global:SzaFileDoTextStore = $null
    Clear-SzaFileDoTextCache
    Assert-True 'clear when already null leaves null' ($null -eq $global:SzaFileDoTextStore)

    $sampleFile = Join-Path $scratch 'sample.txt'
    [IO.File]::WriteAllText($sampleFile, 'hello', [Text.UTF8Encoding]::new($false))
    $fi = [IO.FileInfo]::new($sampleFile)
    $cmp = if ($env:OS -eq 'Windows_NT') { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }

    # Populate store via direct Seed if FileDO read-text is present; otherwise verify cap logic via text-ext directly
    $textExt = Join-Path $harnessRoot 'lib\filedo-text-ext.ps1'
    $extText = [IO.File]::ReadAllText($textExt)
    Assert-True 'filedo-text-ext defines Clear-SzaFileDoTextCache' ($extText -match 'function Clear-SzaFileDoTextCache')
    Assert-True 'filedo-text-ext exports Clear-SzaFileDoTextCache' ($extText -match "'Clear-SzaFileDoTextCache'")
    Assert-True 'filedo-text-ext lowers cap from 64MB to 16MB' ($extText -notmatch '64MB' -or ($extText -match '\$maxChars\s*=\s*\[long\]16MB' -and $extText -notmatch 'Chars\s*-gt\s*64MB'))
    Assert-True 'filedo-cli.ps1 stays <= 45000 bytes' ([IO.FileInfo]::new((Join-Path $harnessRoot 'lib\filedo-cli.ps1')).Length -le 45000)

    # Seed store directly and test Clear-SzaFileDoTextCache + overwrite/eviction accounting when read-text is available
    $global:SzaFileDoTextStore = @{ Map = [Collections.Generic.Dictionary[string, object]]::new($cmp); Chars = [long]5 }
    $global:SzaFileDoTextStore.Map[$fi.FullName] = [pscustomobject]@{ Text = 'hello'; HasBom = $false; Length = $fi.Length; Ticks = $fi.LastWriteTimeUtc.Ticks }
    Clear-SzaFileDoTextCache
    Assert-True 'Clear-SzaFileDoTextCache nulls store' ($null -eq $global:SzaFileDoTextStore)

    if (Test-SzaFileDoCliOperation 'read-text') {
        $textA = ('a' * 1024)
        $textB = ('b' * 2048)
        Set-SzaFileDoStoredText -Path $sampleFile -Text $textA
        Assert-True 'store tracks seeded length' ($global:SzaFileDoTextStore.Chars -eq 1024)
        Set-SzaFileDoStoredText -Path $sampleFile -Text $textB
        Assert-True 'overwrite subtracts previous entry length' ($global:SzaFileDoTextStore.Chars -eq 2048) "chars=$($global:SzaFileDoTextStore.Chars)"

        # Stale eviction subtracts entry length
        [IO.File]::WriteAllText($sampleFile, 'hello-updated', [Text.UTF8Encoding]::new($false))
        $staleHit = Get-SzaFileDoStoredText -FullPath $fi.FullName
        Assert-True 'stale entry returns null' ($null -eq $staleHit)
        Assert-True 'stale eviction subtracts entry length' ($global:SzaFileDoTextStore.Chars -eq 0) "chars=$($global:SzaFileDoTextStore.Chars)"

        # Over-cap reset keeps store <= 16MB chars
        $bigFile = Join-Path $scratch 'big.txt'
        [IO.File]::WriteAllText($bigFile, 'x', [Text.UTF8Encoding]::new($false))
        $bigChunk = ('x' * (10MB))
        Set-SzaFileDoStoredText -Path $sampleFile -Text $bigChunk
        Set-SzaFileDoStoredText -Path $bigFile -Text $bigChunk
        Assert-True 'over-cap store resets instead of exceeding 16MB chars' ($global:SzaFileDoTextStore.Chars -le [long]16MB -and $global:SzaFileDoTextStore.Map.Count -eq 1) "chars=$($global:SzaFileDoTextStore.Chars) count=$($global:SzaFileDoTextStore.Map.Count)"
        Clear-SzaFileDoTextCache
    }
    Write-Host ' PASS' -ForegroundColor Green

    # Case 2: Reset-PqPreflightCache clears caches while keeping PqPreflightModule alive
    Write-Host 'Case 2: Reset-PqPreflightCache clears caches in-place...' -NoNewline
    $modBefore = Get-PqPreflightModule -HarnessRoot $harnessRoot -InitRepoPath $repoRoot
    Assert-True 'preflight module initialized' ($null -ne $modBefore)
    $script:PqDotSourceCache['synthetic|key'] = @{ ticks = 1L; refs = @('a.ps1') }
    $global:SzaProfileAppCache = @{ Key = 'k'; Profile = [pscustomobject]@{} }
    if ($null -eq $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaSpecCatalogJsonlCache')) {
        $global:SzaSpecCatalogJsonlCache = [Collections.Concurrent.ConcurrentDictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    }
    $global:SzaSpecCatalogJsonlCache['k'] = @{ Ticks = 1L; Length = 1L; Records = @() }
    & $modBefore {
        $script:OwnerGateVerdictCache['x'] = $true
        $script:ReleaseQueueIdleMap = @{ a = 1 }
    }
    Reset-PqPreflightCache
    Assert-True 'PqPreflightModule instance kept alive' ([object]::ReferenceEquals($script:PqPreflightModule, $modBefore))
    Assert-True 'PqDotSourceCache cleared' ($script:PqDotSourceCache.Count -eq 0)
    Assert-True 'SzaProfileAppCache cleared' ($null -eq $global:SzaProfileAppCache)
    Assert-True 'SzaSpecCatalogJsonlCache cleared' ($global:SzaSpecCatalogJsonlCache.Count -eq 0)
    $modCounts = & $modBefore {
        @{
            og   = $script:OwnerGateVerdictCache.Count
            idle = ($null -eq $script:ReleaseQueueIdleMap)
            prof = ($null -eq $Script:SzaProfileCache)
        }
    }
    Assert-True 'in-module caches cleared' ($modCounts.og -eq 0 -and $modCounts.idle -and $modCounts.prof)
    Write-Host ' PASS' -ForegroundColor Green

    # Case 3: Invoke-PqTurnMemoryTrim clears caches and compacts/collects GC
    Write-Host 'Case 3: Invoke-PqTurnMemoryTrim clears caches and collects LOH...' -NoNewline
    $pickerCache = @{ a = 1; b = 2 }
    $rankSnaps = @{ r = @{} }
    $global:SzaFileDoTextStore = @{ Map = [Collections.Generic.Dictionary[string, object]]::new($cmp); Chars = [long]10 }
    $script:PqDotSourceCache['k2'] = @{ ticks = 2L; refs = @('b.ps1') }
    $gcBase = [GC]::GetTotalMemory($true)
    $bigBuf = [byte[]]::new(8MB)
    $bigBuf[0] = 7
    $gcWithBuf = [GC]::GetTotalMemory($false)
    $bigBuf = $null
    $gen2Before = [GC]::CollectionCount(2)
    Invoke-PqTurnMemoryTrim -PickerCache $pickerCache -RankSnapshots $rankSnaps
    $gen2After = [GC]::CollectionCount(2)
    $gcAfterTrim = [GC]::GetTotalMemory($false)
    Assert-True 'PickerCache cleared' ($pickerCache.Count -eq 0)
    Assert-True 'RankSnapshots cleared' ($rankSnaps.Count -eq 0)
    Assert-True 'SzaFileDoTextStore cleared' ($null -eq $global:SzaFileDoTextStore)
    Assert-True 'PqDotSourceCache cleared by trim' ($script:PqDotSourceCache.Count -eq 0)
    Assert-True 'Gen2 GC ran' ($gen2After -gt $gen2Before) "before=$gen2Before after=$gen2After"
    Assert-True 'Dead 8MB LOH buffer reclaimed' (($gcWithBuf - $gcAfterTrim) -ge 4MB -or $gcAfterTrim -le ($gcBase + 4MB)) "base=$gcBase with=$gcWithBuf after=$gcAfterTrim"
    Write-Host ' PASS' -ForegroundColor Green

    # Case 4: privateMb in worker-<k>.json and read-only Get-PqWorkerMemorySnapshot
    Write-Host 'Case 4: privateMb telemetry and Get-PqWorkerMemorySnapshot...' -NoNewline
    $emptySnap = @(Get-PqWorkerMemorySnapshot -Root (Join-Path $scratch 'absent'))
    Assert-True 'missing run dir returns empty snapshot' ($emptySnap.Count -eq 0)

    $directMb = Get-PqWorkerMemoryMb
    Assert-True 'Get-PqWorkerMemoryMb returns positive number with <= 1 decimal' ($null -ne $directMb -and $directMb -gt 0 -and ([Math]::Abs($directMb - [Math]::Round($directMb, 1)) -lt 1e-9)) "mb=$directMb"

    Set-PqWorkerState -Slot 1 -Repo 'demo' -Ticket 'DEMO-0001' -Agent 'gemini'
    $wf1 = Join-Path (Join-Path $scratch 'run') 'worker-1.json'
    $st1 = Read-PqState $wf1
    Assert-True 'Set-PqWorkerState writes privateMb' ($null -ne $st1.PSObject.Properties['privateMb'] -and [double]$st1.privateMb -gt 0)
    $priv1Text = [string]$st1.privateMb
    Assert-True 'Set-PqWorkerState rounds privateMb to <= 1 decimal' ($priv1Text -match '^\d+(\.\d)?$') "privateMb=$priv1Text"

    Update-PqWorkerSeen -Slot 1
    $st2 = Read-PqState $wf1
    Assert-True 'Update-PqWorkerSeen preserves/updates privateMb' ($null -ne $st2.PSObject.Properties['privateMb'] -and [double]$st2.privateMb -gt 0)

    $deadWf = Join-Path (Join-Path $scratch 'run') 'worker-9.json'
    [IO.File]::WriteAllText($deadWf, (@{ pid = 99999999; startedAt = '2026-11-10T12:00:00Z'; repository = 'dead'; ticket = 'DEAD-0001'; privateMb = 12.3 } | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
    $snaps = @(Get-PqWorkerMemorySnapshot -Root $scratch -IncludeLive)
    Assert-True 'snapshot returns live worker only' ($snaps.Count -eq 1 -and $snaps[0].slot -eq 1 -and $snaps[0].pid -eq $PID) "count=$($snaps.Count)"
    Assert-True 'snapshot carries privateMb and livePrivateMb' ($null -ne $snaps[0].privateMb -and $snaps[0].privateMb -gt 0 -and $null -ne $snaps[0].livePrivateMb -and $snaps[0].livePrivateMb -gt 0)
    Write-Host ' PASS' -ForegroundColor Green

    # Case 5: Repeated synthetic multi-repo rank/clear cycles stay bounded
    Write-Host 'Case 5: Repeated rank/clear cycles stay bounded...' -NoNewline
    $reposList = [Collections.Generic.List[object]]::new()
    for ($ri = 1; $ri -le 2; $ri++) {
        $rDir = Join-Path $scratch "repo$ri"
        $sDir = Join-Path $rDir 'specs'
        $aDir = Join-Path $sDir 'archive'
        [void][IO.Directory]::CreateDirectory($aDir)
        $profile = @{
            version = '1'
            envPrefix = "SYN$ri"
            paths = @{
                specsDir = 'specs'
                specArchiveDir = 'specs/archive'
                journal = 'specs/catalog.jsonl'
                journalArchive = 'specs/catalog-archive.jsonl'
                leasesDir = 'temp/leases'
                queueRunsDir = 'temp/runs'
            }
            grammar = @{
                ticketIdPattern = "SYN$ri-\\d{4}"
                specFilePattern = "^specs/SYN$ri-\\d{4}_[a-z0-9-]+\\.md$"
            }
        }
        [IO.File]::WriteAllText((Join-Path $rDir '.sza-profile.json'), ($profile | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
        $lines = [Collections.Generic.List[string]]::new()
        for ($ti = 1; $ti -le 25; $ti++) {
            $tid = "SYN$ri-{0:D4}" -f $ti
            $rel = "specs/${tid}_task-$ti.md"
            [IO.File]::WriteAllText((Join-Path $rDir $rel), "# $tid`n`n**Status:** Draft`n`nBody text for $tid.`n", [Text.UTF8Encoding]::new($false))
            $lines.Add((@{ id = $tid; name = "task-$ti"; title = "Task $ti"; status = 'Draft'; priority = 50; file = $rel; created = '2026-12-28'; updated = '2026-12-28 10:00' } | ConvertTo-Json -Compress))
        }
        [IO.File]::WriteAllText((Join-Path $sDir 'catalog.jsonl'), ($lines -join "`n") + "`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $sDir 'catalog-archive.jsonl'), '', [Text.UTF8Encoding]::new($false))
        $reposList.Add([pscustomobject]@{ key = "syn$ri"; path = $rDir; enabled = $true; rank = ($ri * 10); maxWorkers = 1; concurrent = $false; permissionMode = 'acceptEdits' })
    }
    $reg = [pscustomobject]@{ version = 1; maxWorkers = 1; pollSeconds = 30; repos = $reposList.ToArray(); agents = @() }
    [IO.File]::WriteAllText((Join-Path $scratch 'repos.json'), ($reg | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $scratch 'PORTFOLIO_QUEUE.md'), "# Queue`n", [Text.UTF8Encoding]::new($false))

    $loopPickerCache = @{}
    $loopRankSnaps = @{}
    $postTrimMb = [Collections.Generic.List[double]]::new()
    for ($cycle = 1; $cycle -le 4; $cycle++) {
        $null = Get-PqNextRank -Registry $reg -HarnessRoot $harnessRoot -Slots 1 -StopAfter 1 -PickerCache $loopPickerCache -RankSnapshots $loopRankSnaps
        Invoke-PqTurnMemoryTrim -PickerCache $loopPickerCache -RankSnapshots $loopRankSnaps
        Assert-True "cycle $cycle cleared text store" ($null -eq $global:SzaFileDoTextStore)
        Assert-True "cycle $cycle cleared jsonl cache" ($null -eq $global:SzaSpecCatalogJsonlCache -or $global:SzaSpecCatalogJsonlCache.Count -eq 0)
        $postTrimMb.Add([Math]::Round([GC]::GetTotalMemory($true) / 1MB, 1))
    }
    $growth = [Math]::Round($postTrimMb[$postTrimMb.Count - 1] - $postTrimMb[0], 1)
    Assert-True 'post-trim GC heap growth bounded across 4 cycles (<= 15 MB)' ($growth -le 15.0) "samples=$($postTrimMb -join ',') growth=${growth}MB"
    Write-Host " PASS (post-trim GC MB: $($postTrimMb -join ' -> '), delta=${growth}MB)" -ForegroundColor Green

    # Case 6: Read-SzaFileDoStreamLine chunked BaseStream reader and no ReadLineAsync
    Write-Host 'Case 6: Read-SzaFileDoStreamLine multi-frame, boundaries, timeout, and 4MB heap...' -NoNewline
    $mcpPath = Join-Path $harnessRoot 'lib\filedo-mcp.ps1'
    $mcpText = [IO.File]::ReadAllText($mcpPath)
    $mcpErrs = $null
    $mcpAst = [Management.Automation.Language.Parser]::ParseFile($mcpPath, [ref]$null, [ref]$mcpErrs)
    Assert-True 'filedo-mcp.ps1 parses cleanly' (@($mcpErrs).Count -eq 0) (@($mcpErrs | ForEach-Object Message) -join '; ')
    $rlCalls = @($mcpAst.FindAll({ param($n) $n -is [Management.Automation.Language.InvokeMemberExpressionAst] -and $n.Member.Extent.Text -eq 'ReadLineAsync' }, $true))
    Assert-True 'filedo-mcp.ps1 has zero ReadLineAsync calls' ($rlCalls.Count -eq 0 -and $mcpText -notmatch 'ReadLineAsync')
    Assert-True 'filedo-mcp.ps1 clears LineState in Close-SzaFileDoMcpClient' ($mcpText -match '(?s)function Close-SzaFileDoMcpClient.*?LineState.*?Buffer''\]\s*=\s*\$null')

    $utf8NoBom = [Text.UTF8Encoding]::new($false)
    # 6a. Multi-frame single chunk (leftover bytes preserved), CRLF, empty line, EOF without trailing LF
    $lsA = @{ Buffer = [byte[]]::new(65536); Offset = 0; Count = 0; TimedOut = $false }
    $framesBytes = $utf8NoBom.GetBytes("{`"id`":1}`n{`"id`":2}`r`n`n{`"id`":3}")
    $msA = [IO.MemoryStream]::new($framesBytes)
    try {
        $f1 = Read-SzaFileDoStreamLine -Stream $msA -State $lsA -TimeoutMs 2000
        Assert-True 'frame 1 read and leftover bytes preserved' ($f1 -ceq '{"id":1}' -and $lsA.Count -gt 0 -and $lsA.Offset -gt 0) "f1=[$f1] off=$($lsA.Offset) cnt=$($lsA.Count)"
        $f2 = Read-SzaFileDoStreamLine -Stream $msA -State $lsA -TimeoutMs 2000
        $f3 = Read-SzaFileDoStreamLine -Stream $msA -State $lsA -TimeoutMs 2000
        $f4 = Read-SzaFileDoStreamLine -Stream $msA -State $lsA -TimeoutMs 2000
        $f5 = Read-SzaFileDoStreamLine -Stream $msA -State $lsA -TimeoutMs 2000
        Assert-True 'frame 2 strips CR' ($f2 -ceq '{"id":2}') "f2=[$f2]"
        Assert-True 'frame 3 empty line returns empty string not null' ($null -ne $f3 -and $f3 -ceq '') "f3=[$f3]"
        Assert-True 'frame 4 EOF without LF returned' ($f4 -ceq '{"id":3}') "f4=[$f4]"
        Assert-True 'frame 5 true EOF returns null' ($null -eq $f5) "f5=[$f5]"
    } finally { $msA.Dispose() }

    # 6b. Split CR/LF and split 2-byte UTF-8 Cyrillic ('ё' = 0xD1 0x91) across the 65536-byte boundary
    $padCr = [byte[]]::new(65535)
    for ($i = 0; $i -lt $padCr.Length; $i++) { $padCr[$i] = [byte]97 }
    $splitCrBytes = [byte[]]::new(65535 + 2 + 5)
    [Array]::Copy($padCr, 0, $splitCrBytes, 0, 65535)
    $splitCrBytes[65535] = 13; $splitCrBytes[65536] = 10
    $tailB = $utf8NoBom.GetBytes("next`n")
    [Array]::Copy($tailB, 0, $splitCrBytes, 65537, $tailB.Length)
    $lsB = @{ Buffer = [byte[]]::new(65536); Offset = 0; Count = 0; TimedOut = $false }
    $msB = [IO.MemoryStream]::new($splitCrBytes)
    try {
        $l1 = Read-SzaFileDoStreamLine -Stream $msB -State $lsB -TimeoutMs 2000
        $l2 = Read-SzaFileDoStreamLine -Stream $msB -State $lsB -TimeoutMs 2000
        Assert-True 'split CR/LF across 64KB boundary stripped' ($l1.Length -eq 65535 -and -not $l1.EndsWith("`r") -and $l2 -ceq 'next') "len=$($l1.Length) l2=[$l2]"
    } finally { $msB.Dispose() }

    $splitUtf = [byte[]]::new(65535 + 2 + 1)
    [Array]::Copy($padCr, 0, $splitUtf, 0, 65535)
    $yo = $utf8NoBom.GetBytes('ё') # 2 bytes: index 65535 and 65536
    $splitUtf[65535] = $yo[0]; $splitUtf[65536] = $yo[1]; $splitUtf[65537] = 10
    $lsU = @{ Buffer = [byte[]]::new(65536); Offset = 0; Count = 0; TimedOut = $false }
    $msU = [IO.MemoryStream]::new($splitUtf)
    try {
        $lu = Read-SzaFileDoStreamLine -Stream $msU -State $lsU -TimeoutMs 2000
        Assert-True 'split multi-byte UTF-8 across 64KB boundary decoded intact' ($lu.Length -eq 65536 -and $lu[65535] -ceq [char]0x0451) "len=$($lu.Length)"
    } finally { $msU.Dispose() }

    # 6c. Timeout on stalled stream returns null and sets TimedOut
    Add-Type -TypeDefinition @"
using System;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
public sealed class SzaStallStream : Stream {
    public readonly TaskCompletionSource<int> Gate = new TaskCompletionSource<int>();
    public override bool CanRead => true;
    public override bool CanSeek => false;
    public override bool CanWrite => false;
    public override long Length => throw new NotSupportedException();
    public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
    public override void Flush() {}
    public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken) => Gate.Task;
    public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
    public override void SetLength(long value) => throw new NotSupportedException();
    public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
}
"@
    $stall = [SzaStallStream]::new()
    $lsT = @{ Buffer = [byte[]]::new(65536); Offset = 0; Count = 0; TimedOut = $false }
    $toRes = Read-SzaFileDoStreamLine -Stream $stall -State $lsT -TimeoutMs 40
    Assert-True 'stalled stream times out to null and flags TimedOut' ($null -eq $toRes -and [bool]$lsT['TimedOut'])
    Assert-True 'subsequent read after TimedOut returns null immediately' ($null -eq (Read-SzaFileDoStreamLine -Stream $stall -State $lsT -TimeoutMs 2000))
    $null = $stall.Gate.TrySetResult(0)
    $stall.Dispose()

    # 6d. Repeated 4 MB single-line frames stay flat post-GC
    $frame4mb = $utf8NoBom.GetBytes(('{"data":"' + ('x' * (4MB - 12)) + "`"}`n"))
    $lsBig = @{ Buffer = [byte[]]::new(65536); Offset = 0; Count = 0; TimedOut = $false }
    $msBig = [IO.MemoryStream]::new($frame4mb, $false)
    $bigSamples = [Collections.Generic.List[double]]::new()
    try {
        [Runtime.GCSettings]::LargeObjectHeapCompactionMode = [Runtime.GCLargeObjectHeapCompactionMode]::CompactOnce
        [GC]::Collect(2, [GCCollectionMode]::Aggressive, $true, $true)
        $bigBase = [Math]::Round([GC]::GetTotalMemory($true) / 1MB, 1)
        for ($bi = 1; $bi -le 3; $bi++) {
            $msBig.Position = 0
            $lsBig['Offset'] = 0; $lsBig['Count'] = 0; $lsBig['TimedOut'] = $false
            $gotBig = Read-SzaFileDoStreamLine -Stream $msBig -State $lsBig -TimeoutMs 5000
            Assert-True "4MB frame $bi length intact" ($null -ne $gotBig -and $gotBig.Length -eq ($frame4mb.Length - 1)) "len=$($gotBig.Length)"
            $gotBig = $null
            [Runtime.GCSettings]::LargeObjectHeapCompactionMode = [Runtime.GCLargeObjectHeapCompactionMode]::CompactOnce
            [GC]::Collect(2, [GCCollectionMode]::Aggressive, $true, $true)
            $bigSamples.Add([Math]::Round([GC]::GetTotalMemory($true) / 1MB, 1))
        }
        $bigDelta = [Math]::Round($bigSamples[$bigSamples.Count - 1] - $bigBase, 1)
        Assert-True '4MB repeated chunked reads keep post-GC heap flat (<= 10 MB)' ($bigDelta -le 10.0) "base=${bigBase}MB samples=$($bigSamples -join ',') delta=${bigDelta}MB"
    } finally {
        $msBig.Dispose()
        $frame4mb = $null
        $lsBig['Buffer'] = $null
    }
    Write-Host " PASS (4MB base=${bigBase}MB -> $($bigSamples -join ' -> ')MB)" -ForegroundColor Green

    # Case 7: loop.ps1 pre-pass trim and pre-recycle trim re-evaluation
    Write-Host 'Case 7: loop.ps1 pre-pass trim and pre-recycle trim re-evaluation...' -NoNewline
    $loopPath = Join-Path $lib 'loop.ps1'
    $loopText = [IO.File]::ReadAllText($loopPath)
    $loopErrs = $null
    $loopAst = [Management.Automation.Language.Parser]::ParseInput($loopText, [ref]$null, [ref]$loopErrs)
    Assert-True 'loop.ps1 parses cleanly' (@($loopErrs).Count -eq 0) (@($loopErrs | ForEach-Object Message) -join '; ')
    $startFn = @($loopAst.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Start-PqLoop' }, $true))[0]
    $startText = $startFn.Extent.Text

    $headsCapIdx = $startText.IndexOf('$headsCount = @(Get-PqValue $rank ''heads'' @()).Count')
    $clearRankIdx = $startText.IndexOf('$rank = $null', $headsCapIdx)
    $clearProvIdx = $startText.IndexOf('$availProvSnap = $null', $clearRankIdx)
    $clearResIdx = $startText.IndexOf('$availResSnap = $null', $clearProvIdx)
    $closeMcpIdx = $startText.IndexOf('Close-SzaFileDoMcpClient', $clearResIdx)
    $preTrimIdx = $startText.IndexOf('Invoke-PqTurnMemoryTrim -PickerCache $turnPickerCache -RankSnapshots $xrepoSnaps', $closeMcpIdx)
    $passChildIdx = $startText.IndexOf('$childRes = Invoke-PqPassChild', $preTrimIdx)
    Assert-True 'pre-pass captures headsCount, clears locals, closes MCP, trims, then calls Invoke-PqPassChild' (
        $headsCapIdx -gt 0 -and $clearRankIdx -gt $headsCapIdx -and $clearProvIdx -gt $clearRankIdx -and
        $clearResIdx -gt $clearProvIdx -and $closeMcpIdx -gt $clearResIdx -and $preTrimIdx -gt $closeMcpIdx -and
        $passChildIdx -gt $preTrimIdx -and $startText -match 'heads\s*=\s*\$headsCount'
    ) "idxs=$headsCapIdx,$clearRankIdx,$clearProvIdx,$clearResIdx,$closeMcpIdx,$preTrimIdx,$passChildIdx"

    $recycleIf = @($startFn.FindAll({ param($n) $n -is [Management.Automation.Language.IfStatementAst] -and $n.Clauses[0].Item1.Extent.Text -match 'SZA_PQ_SUPERVISED' -and $n.Clauses[0].Item2.Extent.Text -match 'run\.recycle' }, $true))
    Assert-True 'Start-PqLoop has 1 recycle guard block' ($recycleIf.Count -eq 1)
    $recCode = $recycleIf[0].Extent.Text
    $origRecycleDueFn = ${function:Test-PqWorkerRecycleDue}
    $origTrimFn = ${function:Invoke-PqTurnMemoryTrim}
    $origWriteEvFn = ${function:Write-PqEvent}
    $origSupervised = $env:SZA_PQ_SUPERVISED
    try {
        # 7a. Memory spike cleared by trim -> no recycle
        $script:recCalls = 0; $script:trimCalls = 0; $script:evCount = 0
        function Test-PqWorkerRecycleDue { param($Registry, $ElapsedHours, $PrivateMb) $script:recCalls++; if ($script:recCalls -eq 1) { return @{ due = $true; reason = 'memory'; ageHours = 0.1; privateMb = 1200.0; maxAgeHours = 6.0; maxMemoryMb = 1024.0 } } return @{ due = $false; reason = ''; ageHours = 0.1; privateMb = 400.0; maxAgeHours = 6.0; maxMemoryMb = 1024.0 } }
        function Invoke-PqTurnMemoryTrim { param($PickerCache, $RankSnapshots, [switch]$NoCollect) $script:trimCalls++ }
        function Write-PqEvent { param($Log, $Ev, $Run, $Worker, $D) $script:evCount++; return $null }
        $named = $null; $MaxTickets = 0; $drainCarry = $null; $stopPath = (Join-Path $scratch 'no-stop')
        $slot = 1; $Registry = @{}; $runSw = [Diagnostics.Stopwatch]::StartNew(); $log = $null; $runId = 'R-rec'; $passCount = 0; $exitCode = 0
        $turnPickerCache = @{}; $xrepoSnaps = @{}
        $env:SZA_PQ_SUPERVISED = '1'
        $origStopFn = ${function:Get-PqApplicableStop}
        function Get-PqApplicableStop { param($Stops, $Slot) return $null }
        $null = (. ([scriptblock]::Create("while (`$true) { $recCode; break }")) 6>&1)
        Assert-True 'transient memory spike trims once, re-evaluates, and skips recycle' ($script:trimCalls -eq 1 -and $script:recCalls -eq 2 -and $script:evCount -eq 0 -and $exitCode -eq 0) "trim=$($script:trimCalls) rec=$($script:recCalls) ev=$($script:evCount) exit=$exitCode"

        # 7b. Age-only recycle skips trim and still recycles
        $script:recCalls = 0; $script:trimCalls = 0; $script:evCount = 0; $exitCode = 0
        function Test-PqWorkerRecycleDue { param($Registry, $ElapsedHours, $PrivateMb) $script:recCalls++; return @{ due = $true; reason = 'age'; ageHours = 6.5; privateMb = 300.0; maxAgeHours = 6.0; maxMemoryMb = 1024.0 } }
        $null = (. ([scriptblock]::Create("while (`$true) { $recCode; break }")) 6>&1)
        Assert-True 'age-only recycle skips trim and exits 75' ($script:trimCalls -eq 0 -and $script:recCalls -eq 1 -and $script:evCount -eq 1 -and $exitCode -eq 75) "trim=$($script:trimCalls) rec=$($script:recCalls) ev=$($script:evCount) exit=$exitCode"

        # 7c. 'both' reason trims once and downgrades to 'age' after memory drops
        $script:recCalls = 0; $script:trimCalls = 0; $script:evCount = 0; $exitCode = 0; $script:lastRecEv = $null
        function Test-PqWorkerRecycleDue { param($Registry, $ElapsedHours, $PrivateMb) $script:recCalls++; if ($script:recCalls -eq 1) { return @{ due = $true; reason = 'both'; ageHours = 6.5; privateMb = 1200.0; maxAgeHours = 6.0; maxMemoryMb = 1024.0 } } return @{ due = $true; reason = 'age'; ageHours = 6.5; privateMb = 400.0; maxAgeHours = 6.0; maxMemoryMb = 1024.0 } }
        function Write-PqEvent { param($Log, $Ev, $Run, $Worker, $D) $script:evCount++; $script:lastRecEv = $D; return $null }
        $null = (. ([scriptblock]::Create("while (`$true) { $recCode; break }")) 6>&1)
        Assert-True 'both reason trims once, re-evaluates to age, and emits age' ($script:trimCalls -eq 1 -and $script:recCalls -eq 2 -and $script:evCount -eq 1 -and $script:lastRecEv.reason -ceq 'age' -and $exitCode -eq 75) "trim=$($script:trimCalls) rec=$($script:recCalls) reason=$($script:lastRecEv.reason)"
    } finally {
        Set-Item -Path 'Function:\Test-PqWorkerRecycleDue' -Value $origRecycleDueFn
        Set-Item -Path 'Function:\Invoke-PqTurnMemoryTrim' -Value $origTrimFn
        Set-Item -Path 'Function:\Write-PqEvent' -Value $origWriteEvFn
        if (Test-Path -LiteralPath 'Variable:\origStopFn') { Set-Item -Path 'Function:\Get-PqApplicableStop' -Value $origStopFn }
        if ($null -ne $origSupervised) { $env:SZA_PQ_SUPERVISED = $origSupervised } else { Remove-Item Env:SZA_PQ_SUPERVISED -ErrorAction Ignore }
    }
    Write-Host ' PASS' -ForegroundColor Green

    Write-Host "`npq-worker-memory: ALL $passed assertions across 7 cases PASSED." -ForegroundColor Green
    exit 0
}
finally {
    if ($null -ne $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')) {
        try { Close-SzaFileDoMcpClient } catch { }
    }
    $env:SZA_PORTFOLIO_ROOT = $origPortfolioRoot
    $env:SZA_PQ_RANK_REUSE = $origReuse
    if ($null -ne $origDisable) { $env:FILEDO_CLI_DISABLE = $origDisable } else { Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue }
    if ($null -ne $origStats) { $env:FILEDO_CLI_STATS_LOG = $origStats } else { Remove-Item Env:FILEDO_CLI_STATS_LOG -ErrorAction SilentlyContinue }
    if (-not $KeepScratch) {
        try { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
}
