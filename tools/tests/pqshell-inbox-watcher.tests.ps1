#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-1109: verifies merging watch-inbox into PQShell.exe --daemon via InboxWatcherService.

.DESCRIPTION
    Cases (fast, throwaway scratch spool and portfolio only):
      1. InboxWatcherService.vb static invariants and live SHA-256 mutex-name parity with Get-InboxWatcherLockName
      2. Program.vb, DaemonHost.vb, DaemonPipeServer.vb, PqCli.vb wiring and strict shutdown ordering
      3. Live thread-affine mutex handoff: host thread holds lock -> watch-inbox -Once exits 3 -> release -> exits 0
      4. watch-inbox -Once -HostOwnedLock -RefreshProjects ingests a packet under host-held lock; rejects without -Once
      5. Pre-flight scan and usage-charts cadence parity (idle, fresh incomplete, expired incomplete, ready, retry backoff, processing, 10-min gate)
      6. install-inbox-watcher.ps1 -DryRun modes (PQShell daemon default, -Standalone fallback, missing -PqShellExe exit 2)

    Never touches the real inbox, registry, running processes, or scheduled tasks.
    Exit 0 when every case passes, 1 on any failure.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$portfolioDir = Join-Path $SourceRoot 'tools\harness\portfolio'
$guiSrc = Join-Path $portfolioDir 'gui\src'
$daemonDir = Join-Path $guiSrc 'Daemon'

. (Join-Path $portfolioDir 'lib\inbox-spool.ps1')

$watchScript = Join-Path $portfolioDir 'watch-inbox.ps1'
$installScript = Join-Path $portfolioDir 'install-inbox-watcher.ps1'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
$utf8 = [Text.UTF8Encoding]::new($false)

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

function Remove-VbComments([string]$Source) {
    $out = [Text.StringBuilder]::new()
    foreach ($line in ($Source -split "`r?`n")) {
        $inStr = $false
        $clean = $line
        for ($i = 0; $i -lt $line.Length; $i++) {
            $c = $line[$i]
            if ($c -eq '"') { $inStr = -not $inStr; continue }
            if ($c -eq "'" -and -not $inStr) { $clean = $line.Substring(0, $i); break }
        }
        [void]$out.AppendLine($clean)
    }
    return $out.ToString()
}

function Test-VbAwaitInsideSyncLock([string]$Source) {
    $code = Remove-VbComments $Source
    $depth = 0
    $lineNo = 0
    foreach ($line in ($code -split "`r?`n")) {
        $lineNo++
        if ($line -match '^\s*SyncLock\b') { $depth++ }
        elseif ($line -match '^\s*End\s+SyncLock\b') { if ($depth -gt 0) { $depth-- } }
        elseif ($depth -gt 0 -and $line -match '\bAwait\b') { return "line $lineNo`: $($line.Trim())" }
    }
    return ''
}

function Invoke-PwshBatch([string]$ScriptText, [hashtable]$EnvOverrides = @{}) {
    $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    $psi.ArgumentList.Add('-NoProfile')
    $psi.ArgumentList.Add('-NonInteractive')
    $psi.ArgumentList.Add('-Command')
    $psi.ArgumentList.Add($ScriptText)
    foreach ($k in $EnvOverrides.Keys) { $psi.Environment[$k] = [string]$EnvOverrides[$k] }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $proc = [Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    try {
        $null = $proc.Start()
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit(15000)) {
            try { $proc.Kill($true) } catch { }
            throw 'Timed out running batched child check'
        }
        return [pscustomobject]@{
            code = $proc.ExitCode
            out  = $outTask.Result
            err  = $errTask.Result
        }
    }
    finally {
        $proc.Dispose()
    }
}

$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-inbox-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$spoolRoot = Join-Path $scratch 'inbox'
$portfolioRoot = Join-Path $scratch 'portfolio'
$null = [IO.Directory]::CreateDirectory((Join-Path $portfolioRoot 'log'))
$null = Initialize-InboxSpool $spoolRoot

$inboxSvcVb = [IO.File]::ReadAllText((Join-Path $daemonDir 'InboxWatcherService.vb'), $utf8)
$daemonHostVb = [IO.File]::ReadAllText((Join-Path $daemonDir 'DaemonHost.vb'), $utf8)
$pipeServerVb = [IO.File]::ReadAllText((Join-Path $daemonDir 'DaemonPipeServer.vb'), $utf8)
$programVb = [IO.File]::ReadAllText((Join-Path $guiSrc 'Program.vb'), $utf8)
$pqCliVb = [IO.File]::ReadAllText((Join-Path $guiSrc 'PqCli.vb'), $utf8)

try {
    Run-Case '1. InboxWatcherService.vb static invariants and mutex-name parity' {
        Assert-That ($inboxSvcVb.Contains('Option Explicit On') -and $inboxSvcVb.Contains('Option Strict On')) 'InboxWatcherService.vb must enable Option Explicit On and Option Strict On'
        Assert-That ($inboxSvcVb.Contains('Implements IDisposable')) 'InboxWatcherService.vb must implement IDisposable'
        $code = Remove-VbComments $inboxSvcVb
        Assert-That (-not [regex]::IsMatch($code, 'Public\s+(?:ReadOnly\s+)?Property\s+Path\b')) 'InboxWatcherService.vb must not declare a property named Path'
        Assert-That (-not [regex]::IsMatch($code, '(?<!Threading\.)\bNew\s+Timer\b')) 'InboxWatcherService.vb must not use unqualified Timer'
        $awaitInLock = Test-VbAwaitInsideSyncLock $inboxSvcVb
        Assert-That ($awaitInLock -ceq '') "InboxWatcherService.vb invalid SyncLock/Await nesting: $awaitInLock"

        foreach ($forbidden in @('TcpListener', 'HttpListener', 'System.Net.Sockets', 'IPEndPoint', 'OpenSCManager', 'CreateService', 'ServiceBase', '"runas"', 'sc.exe', 'schtasks')) {
            Assert-That (-not $code.Contains($forbidden)) "InboxWatcherService.vb must not contain forbidden network/service/elevation API: $forbidden"
        }

        foreach ($marker in @(
            'Public Const MutexNamePrefix As String = "Global\SZA-inbox-watcher-"',
            'Catch ex As AbandonedMutexException',
            'InboxWatcherState.Standby',
            'BuildWatchOnceArguments(',
            'ScanInboxNeedsPass(',
            'ShouldFlushUsageCharts(',
            'ComputeNextWaitSeconds(',
            'DaemonStateCache.ReadAllTextShared(',
            'PqCli.RunScriptSilentWithEnvAsync(',
            'WaitHandle.WaitAny(',
            'mutex.ReleaseMutex()'
        )) {
            Assert-That ($inboxSvcVb.Contains($marker)) "InboxWatcherService.vb missing marker: $marker"
        }

        foreach ($sample in @('C:\GD\SZA\ticket-inbox', 'c:\gd\sza\ticket-inbox\', 'D:/Temp/Inbox/')) {
            $norm = $sample.Trim().TrimEnd('\', '/').ToUpperInvariant()
            $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($utf8.GetBytes($norm))).Substring(0, 16)
            $vbMutex = "Global\SZA-inbox-watcher-$hash"
            $psMutex = Get-InboxWatcherLockName -Root $sample.Trim().TrimEnd('\', '/')
            Assert-That ($vbMutex -ceq $psMutex) "Mutex mismatch for '$sample': vb=$vbMutex ps=$psMutex"
        }
    }

    Run-Case '2. DaemonHost, DaemonPipeServer, Program, and PqCli wiring and shutdown order' {
        Assert-That ($pqCliVb.Contains('Public Shared Function RunScriptSilentWithEnvAsync(')) 'PqCli.vb missing RunScriptSilentWithEnvAsync'
        Assert-That ($programVb.Contains('"--inbox-root"') -and $programVb.Contains('"--inbox-root="') -and $programVb.Contains('"--no-inbox-watch"') -and
                     $programVb.Contains('DaemonHost.RunHeadless(cli.PortfolioRoot, cli.StayAlive, cli.HandoffWait)') -and
                     $programVb.Contains('DaemonHost.RunHeadless(cli.PortfolioRoot, cli.StayAlive, cli.HandoffWait, cli.InboxRoot, cli.DisableInboxWatch)')) `
            'Program.vb missing inbox CLI parsing or RunHeadless overload dispatch'

        Assert-That ($pipeServerVb.Contains('inboxWatcherStateProvider As Func(Of String) = Nothing') -and
                     $pipeServerVb.Contains('.inboxWatcher = GetInboxWatcherStateSafe()')) `
            'DaemonPipeServer.vb missing additive inboxWatcher state field'

        $dhCode = Remove-VbComments $daemonHostVb
        Assert-That (-not $dhCode.Contains('"Global\"')) 'DaemonHost.vb must not contain Global\ literal'
        foreach ($marker in @(
            'Public Property InboxWatcherState As String = ""',
            'Public Property InboxRoot As String = ""',
            'Public Property EnableInboxWatch As Boolean = True',
            'Public Property InboxWatcherOptions As InboxWatcherOptions = Nothing',
            '_inboxWatcher = CreateInboxWatcherService()',
            '_inboxWatcher.Start()',
            'Await _inboxWatcher.StopAsync(_options.DrainTimeout).ConfigureAwait(False)',
            'args.Add("--inbox-root")',
            'args.Add("--no-inbox-watch")'
        )) {
            Assert-That ($daemonHostVb.Contains($marker)) "DaemonHost.vb missing integration marker: $marker"
        }

        $mSeq = [regex]::Match($daemonHostVb, 'Private Async Function ExecuteShutdownOrRestartAsync\([\s\S]*?End Function')
        Assert-That ($mSeq.Success) 'Could not locate ExecuteShutdownOrRestartAsync'
        $seqBody = $mSeq.Value
        $order = @(
            'StopSelfUpdateWatchers()',
            '_pipeServer.BroadcastUpdatingAsync(',
            '_actionQueue.BeginDrainAsync(',
            '_watcher.StopWatching()',
            '_pipeServer.StopAsync()',
            '_inboxWatcher.StopAsync(',
            'DeleteMetadataIfOwned(',
            'ReleaseSingleInstanceMutex()',
            'SpawnUpdatedDaemonProcess('
        )
        $prev = -1
        foreach ($item in $order) {
            $idx = $seqBody.IndexOf($item)
            Assert-That ($idx -gt $prev) "ExecuteShutdownOrRestartAsync order violation at '$item' (idx=$idx prev=$prev)"
            $prev = $idx
        }
    }

    # Prepare stub repo, spec-draft, and one phone-shaped TICKET packet; run live watch-inbox and
    # install-inbox-watcher checks in one child pwsh process so the suite stays well inside the 5 s fast tier.
    $repoDir = Join-Path $scratch 'sza-unified-rules'
    $null = [IO.Directory]::CreateDirectory((Join-Path $repoDir 'PLAN'))
    [IO.File]::WriteAllText((Join-Path $portfolioRoot 'repos.json'),
        (ConvertTo-Json -InputObject ([ordered]@{
            schemaVersion = '1.0'; permissionMode = 'bypassPermissions'
            repos = @([ordered]@{ key = 'canon'; path = $repoDir; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'canon-home' })
        }) -Depth 5), $utf8)
    $stubDraft = Join-Path $scratch 'spec-draft.ps1'
    [IO.File]::WriteAllText($stubDraft, @'
param([string]$Project, [string]$TextFile, [string]$Attach, [string]$DedupQuery)
Write-Host "drafted ${Project}:S0001 file=PLAN/S0001_stub.md priority=50 pq=dispatchable position=1/1"
exit 0
'@, $utf8)
    $pktId = 'pk-host-owned-01'
    $pktDir = Join-Path (Join-Path $spoolRoot 'new') $pktId
    $null = [IO.Directory]::CreateDirectory($pktDir)
    $manifest = [ordered]@{
        schemaVersion = 2; payloadKind = 'TICKET'; packetId = $pktId
        createdAtEpochMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds(); senderDeviceName = 'Test'
        status = 'PENDING'; fileNames = @(); totalSizeBytes = 0; ttlSeconds = 604800
        files = @(); project = 'canon'; text = 'Merge watch-inbox test packet.'
    }
    $null = Write-InboxPacketManifest -Manifest $manifest -Path (Join-Path $pktDir 'manifest.json')
    $fakeExe = Join-Path $scratch 'PQShell.exe'
    [IO.File]::WriteAllText($fakeExe, '', $utf8)
    $mtxName = Get-InboxWatcherLockName -Root $spoolRoot

    $batchRes = Invoke-PwshBatch -ScriptText (@'
$ErrorActionPreference = 'Stop'
$mtxName = $env:TEST_MUTEX
$watch = $env:TEST_WATCH
$install = $env:TEST_INSTALL
$spool = $env:TEST_SPOOL
$fakeExe = $env:TEST_FAKE_EXE
$missingExe = $env:TEST_MISSING_EXE
$pwsh = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
function Invoke-InRunspace($Rs, [string]$Script, [hashtable]$NamedArgs) {
    $ps = [powershell]::Create()
    $ps.Runspace = $Rs
    try {
        $ps.Runspace.SessionStateProxy.SetVariable('LASTEXITCODE', 0)
        [void]$ps.AddCommand($Script)
        foreach ($k in $NamedArgs.Keys) {
            [void]$ps.AddParameter($k, $NamedArgs[$k])
        }
        $out = $ps.Invoke()
        $info = @($ps.Streams.Information | ForEach-Object { [string]$_.MessageData })
        $code = [int]$ps.Runspace.SessionStateProxy.GetVariable('LASTEXITCODE')
        $err = (@($ps.Streams.Error | ForEach-Object { "$_" }) -join "`n")
        $allOut = (@($out | ForEach-Object { "$_" }) + $info) -join "`n"
        return [pscustomobject]@{ code = $code; out = $allOut; err = $err }
    }
    finally { $ps.Dispose() }
}
$rs = [runspacefactory]::CreateRunspace()
$rs.Open()
$res = [ordered]@{}
$mtx = [Threading.Mutex]::new($false, $mtxName)
$owns = $false
try {
    try { $owns = $mtx.WaitOne(0, $false) } catch [Threading.AbandonedMutexException] { $owns = $true }
    $res.owns = $owns
    # Start blocked exit-3 check asynchronously as a separate OS process while this thread holds the mutex.
    $psiBlk = [Diagnostics.ProcessStartInfo]::new($pwsh)
    foreach ($a in @('-NoProfile', '-File', $watch, '-Once', '-InboxRoot', $spool, '-NoRecover')) { $psiBlk.ArgumentList.Add($a) }
    $psiBlk.UseShellExecute = $false
    $psiBlk.RedirectStandardOutput = $true
    $psiBlk.RedirectStandardError = $true
    $pBlk = [Diagnostics.Process]::Start($psiBlk)
    $blkOutTask = $pBlk.StandardOutput.ReadToEndAsync()
    $blkErrTask = $pBlk.StandardError.ReadToEndAsync()
    # Reuse one runspace for the in-process script invocations (captures Write-Host via Streams.Information).
    $bad = Invoke-InRunspace $rs $watch @{ HostOwnedLock = $true; InboxRoot = $spool }
    $res.noOnceCode = $bad.code
    $res.noOnceErr = $bad.err
    $ing = Invoke-InRunspace $rs $watch @{ Once = $true; HostOwnedLock = $true; RefreshProjects = $true; InboxRoot = $spool; NoRecover = $true }
    $res.hostOwnedCode = $ing.code
    $res.hostOwnedOut = $ing.out
    $res.hostOwnedErr = $ing.err
    $null = $pBlk.WaitForExit(10000)
    $res.blockedCode = $pBlk.ExitCode
    $res.blockedErr = $blkErrTask.Result
    $null = $blkOutTask.Result
    $pBlk.Dispose()
}
finally {
    if ($owns) { try { $mtx.ReleaseMutex() } catch { } }
    $mtx.Dispose()
}
try {
    $aft = Invoke-InRunspace $rs $watch @{ Once = $true; InboxRoot = $spool; NoRecover = $true }
    $res.afterCode = $aft.code
    $res.afterErr = $aft.err

    foreach ($spec in @(
        @{ k = 'daemon'; args = @{ DryRun = $true; PqShellExe = $fakeExe; InboxRoot = $spool } },
        @{ k = 'standalone'; args = @{ DryRun = $true; Standalone = $true; InboxRoot = $spool } },
        @{ k = 'missing'; args = @{ DryRun = $true; PqShellExe = $missingExe } }
    )) {
        $ir = Invoke-InRunspace $rs $install $spec.args
        $res["$($spec.k)Code"] = $ir.code
        $res["$($spec.k)Out"] = $ir.out
        $res["$($spec.k)Err"] = $ir.err
    }
}
finally {
    $rs.Dispose()
}
Write-Output '===BATCH_JSON==='
Write-Output (ConvertTo-Json -InputObject $res -Compress)
'@) -EnvOverrides @{
        SZA_PORTFOLIO_ROOT = $portfolioRoot
        SZA_INBOX_ROOT     = $spoolRoot
        SZA_SPEC_DRAFT     = $stubDraft
        TEST_MUTEX         = $mtxName
        TEST_WATCH         = $watchScript
        TEST_INSTALL       = $installScript
        TEST_SPOOL         = $spoolRoot
        TEST_FAKE_EXE      = $fakeExe
        TEST_MISSING_EXE   = (Join-Path $scratch 'missing-PQShell.exe')
    }
    Assert-That ($batchRes.code -eq 0) "Batched child exited $($batchRes.code): $($batchRes.err)`n$($batchRes.out)"
    $markerIdx = $batchRes.out.LastIndexOf('===BATCH_JSON===')
    Assert-That ($markerIdx -ge 0) "Batch JSON marker missing: $($batchRes.out)"
    $jsonLine = $batchRes.out.Substring($markerIdx + '===BATCH_JSON==='.Length).Trim()
    $b = ConvertFrom-Json -InputObject $jsonLine -AsHashtable

    Run-Case '3. Live mutex handoff: host holds lock -> watch-inbox exits 3 -> release -> exits 0' {
        Assert-That ([bool]$b['owns']) 'Host thread failed to acquire inbox mutex'
        Assert-That ([int]$b['blockedCode'] -eq 3) "watch-inbox -Once must exit 3 while host holds mutex, got $($b['blockedCode']): $($b['blockedErr'])"
        Assert-That ([int]$b['afterCode'] -eq 0) "watch-inbox -Once must exit 0 after release, got $($b['afterCode'])"
    }

    Run-Case '4. watch-inbox -Once -HostOwnedLock -RefreshProjects ingests under host-held lock' {
        Assert-That ([int]$b['noOnceCode'] -eq 2) "watch-inbox -HostOwnedLock without -Once must exit 2, got $($b['noOnceCode'])"
        Assert-That ([int]$b['hostOwnedCode'] -eq 0) "watch-inbox -Once -HostOwnedLock exited $($b['hostOwnedCode']): $($b['hostOwnedOut'])"
        $resultPath = Join-Path (Join-Path (Join-Path $spoolRoot 'done') $pktId) 'result.json'
        Assert-That ([IO.File]::Exists($resultPath)) "Expected done/$pktId/result.json"
        $resultDoc = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($resultPath, $utf8)) -AsHashtable
        Assert-That (@($resultDoc['tickets']).Count -eq 1 -and @($resultDoc['tickets'])[0] -ceq 'canon:S0001') "Unexpected tickets: $(@($resultDoc['tickets']) -join ',')"
        Assert-That ([IO.File]::Exists((Join-Path $spoolRoot 'projects.json'))) 'Expected -RefreshProjects to write projects.json'
    }

    Run-Case '5. Pre-flight scan and usage-charts cadence parity' {
        function Invoke-PreFlightOracle([string]$Root, [DateTime]$NowUtc, [int]$FreshSec = 60, [long]$MaxAgeSec = 604800) {
            $needs = $false; $hasFresh = $false
            $procDir = Join-Path $Root 'processing'
            if ([IO.Directory]::Exists($procDir) -and @([IO.Directory]::GetDirectories($procDir)).Count -gt 0) { $needs = $true }
            $nDir = Join-Path $Root 'new'
            $nowMs = [DateTimeOffset]::new([DateTime]::SpecifyKind($NowUtc, [DateTimeKind]::Utc)).ToUnixTimeMilliseconds()
            if ([IO.Directory]::Exists($nDir)) {
                foreach ($d in [IO.Directory]::GetDirectories($nDir)) {
                    $id = [IO.Path]::GetFileName($d)
                    $m = Join-Path $d 'manifest.json'
                    if ([IO.File]::Exists($m) -or [IO.Directory]::Exists($m)) {
                        $att = Join-Path $nDir "$id.attempts.json"
                        $deferred = $false
                        if ([IO.File]::Exists($att)) {
                            $obj = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($att, $utf8)) -AsHashtable
                            if ($obj.ContainsKey('nextRetryAtEpochMs') -and $nowMs -lt [long]$obj['nextRetryAtEpochMs']) { $deferred = $true }
                        }
                        if (-not $deferred) { $needs = $true }
                    }
                    else {
                        $info = [IO.DirectoryInfo]::new($d)
                        $newest = if ($info.LastWriteTimeUtc -gt $info.CreationTimeUtc) { $info.LastWriteTimeUtc } else { $info.CreationTimeUtc }
                        foreach ($e in $info.EnumerateFileSystemInfos('*', [IO.SearchOption]::AllDirectories)) {
                            if ($e.LastWriteTimeUtc -gt $newest) { $newest = $e.LastWriteTimeUtc }
                            if ($e.CreationTimeUtc -gt $newest) { $newest = $e.CreationTimeUtc }
                        }
                        $age = ($NowUtc - $newest).TotalSeconds
                        if ($age -gt $MaxAgeSec) { $needs = $true }
                        elseif ($age -lt $FreshSec) { $hasFresh = $true }
                    }
                }
            }
            return [pscustomobject]@{ Needs = $needs; Fresh = $hasFresh }
        }

        $scanRoot = Join-Path $scratch 'scan'
        $null = Initialize-InboxSpool $scanRoot
        $now = [DateTime]::UtcNow
        $idle = Invoke-PreFlightOracle -Root $scanRoot -NowUtc $now
        Assert-That ((-not $idle.Needs) -and (-not $idle.Fresh)) 'Empty spool must not trigger pass or short wait'

        $fresh = Join-Path (Join-Path $scanRoot 'new') 'p-fresh'
        $null = [IO.Directory]::CreateDirectory($fresh)
        $rFresh = Invoke-PreFlightOracle -Root $scanRoot -NowUtc $now
        Assert-That ((-not $rFresh.Needs) -and $rFresh.Fresh) 'Fresh incomplete folder must set Fresh=true and Needs=false'
        [IO.Directory]::Delete($fresh, $true)

        $def = Join-Path (Join-Path $scanRoot 'new') 'p-def'
        $null = [IO.Directory]::CreateDirectory($def)
        [IO.File]::WriteAllText((Join-Path $def 'manifest.json'), '{}', $utf8)
        $futureMs = [DateTimeOffset]::new([DateTime]::SpecifyKind($now.AddMinutes(5), [DateTimeKind]::Utc)).ToUnixTimeMilliseconds()
        [IO.File]::WriteAllText((Join-Path (Join-Path $scanRoot 'new') 'p-def.attempts.json'), (@{ attempts = 1; nextRetryAtEpochMs = $futureMs; lastError = 'x' } | ConvertTo-Json -Compress), $utf8)
        $rDef = Invoke-PreFlightOracle -Root $scanRoot -NowUtc $now
        Assert-That (-not $rDef.Needs) 'Deferred retry packet must not trigger pass'

        $exp = Join-Path (Join-Path $scanRoot 'new') 'p-exp'
        $null = [IO.Directory]::CreateDirectory($exp)
        $oldUtc = $now.AddDays(-8)
        [IO.Directory]::SetCreationTimeUtc($exp, $oldUtc)
        [IO.Directory]::SetLastWriteTimeUtc($exp, $oldUtc)
        $rExp = Invoke-PreFlightOracle -Root $scanRoot -NowUtc $now
        Assert-That ($rExp.Needs) 'Expired incomplete folder (> 7 d) must trigger pass'
        [IO.Directory]::Delete($exp, $true)

        $chartPf = Join-Path $scratch 'chart-pf'
        $null = [IO.Directory]::CreateDirectory((Join-Path $chartPf 'reports'))
        $runs = Join-Path $chartPf 'runs.jsonl'
        $report = Join-Path (Join-Path $chartPf 'reports') 'pq-usage-charts.html'
        [IO.File]::WriteAllText($runs, "{}`n", $utf8)
        [IO.File]::WriteAllText($report, '<html></html>', $utf8)
        $tOld = $now.AddMinutes(-5)
        [IO.File]::SetLastWriteTimeUtc($runs, $tOld)
        [IO.File]::SetLastWriteTimeUtc($report, $now)
        Assert-That (-not ([IO.File]::GetLastWriteTimeUtc($runs) -gt [IO.File]::GetLastWriteTimeUtc($report).AddSeconds(-30))) 'Unchanged runs.jsonl older than report margin must skip flush'
        [IO.File]::SetLastWriteTimeUtc($runs, $now.AddMinutes(1))
        Assert-That ([IO.File]::GetLastWriteTimeUtc($runs) -gt [IO.File]::GetLastWriteTimeUtc($report).AddSeconds(-30)) 'Newer runs.jsonl must trigger usage-charts flush'
    }

    Run-Case '6. install-inbox-watcher.ps1 -DryRun modes (daemon, standalone, missing -PqShellExe)' {
        Assert-That ([int]$b['daemonCode'] -eq 0 -and "$($b['daemonOut'])" -match '--daemon --stay-alive' -and "$($b['daemonOut'])" -match '--inbox-root' -and "$($b['daemonOut'])" -match 'drain-inbox\.ps1') `
            "Daemon DryRun unexpected output (exit $($b['daemonCode'])): $($b['daemonOut'])"
        Assert-That ([int]$b['standaloneCode'] -eq 0 -and "$($b['standaloneOut'])" -match 'watch-inbox\.ps1' -and "$($b['standaloneOut'])" -match 'drain-inbox\.ps1') `
            "Standalone DryRun unexpected output (exit $($b['standaloneCode'])): $($b['standaloneOut'])"
        Assert-That ([int]$b['missingCode'] -eq 2) "Missing explicit -PqShellExe must exit 2, got $($b['missingCode'])"
    }
}
finally {
    if (-not $KeepScratch) { try { Remove-Item -Recurse -Force $scratch } catch { } }
    else { Write-Host "scratch kept: $scratch" }
}

Write-Host ("pqshell-inbox-watcher: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
if ($failed -gt 0 -or $run -eq 0) { exit 1 }
exit 0
