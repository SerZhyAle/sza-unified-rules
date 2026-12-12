#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-0407: resident watch-inbox.ps1 catches a packet landing in pieces within a few seconds even with
    PollSeconds 60, and records file-name hint provenance when routed from an attachment name.

.DESCRIPTION
    Runs against the real tools/harness/portfolio/watch-inbox.ps1 (resident mode with -PollSeconds 60) using
    a throwaway scratch spool, a throwaway portfolio registry (canon and lab-kettle at folder Kettle), and a
    stub spec-draft.ps1. Never touches the real inbox, registry, or any registered repository.

    Cases:
      resident-wait-seconds-fresh-vs-stale-incomplete - 2 s for fresh (< 60 s) incomplete folders, PollSeconds otherwise
      event-queue-retains-arrival-during-pass          - FileSystemWatcher event queue retains arrivals during a pass before Wait-Event
      resident-watcher-files-packet-after-incomplete-pass-and-file-name-hint
                                                       - incomplete folder seen by pass, rest lands right after; filed within seconds with file name hint tail

    Exit 0 when every case passes, 1 on any failure.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$libDir = Join-Path $SourceRoot 'tools\harness\portfolio\lib'
. (Join-Path $libDir 'inbox-ingest.ps1')
$watchScript = Join-Path $SourceRoot 'tools\harness\portfolio\watch-inbox.ps1'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

$clock = [Diagnostics.Stopwatch]::StartNew()
$utf8 = [Text.UTF8Encoding]::new($false)
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('inbox-pieces-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$spoolRoot = Join-Path $scratch 'inbox'
$portfolio = Join-Path $scratch 'portfolio'
$stubLog = Join-Path $scratch 'stub-calls.jsonl'
$stubCounter = Join-Path $scratch 'stub-counter.json'
$stubPath = Join-Path $scratch 'spec-draft.ps1'
$null = [IO.Directory]::CreateDirectory((Join-Path $portfolio 'log'))
$null = Initialize-InboxSpool $spoolRoot

$saved = @{}
foreach ($n in @('SZA_PORTFOLIO_ROOT', 'SZA_INBOX_ROOT', 'SZA_SPEC_DRAFT', 'SZA_PIECES_STUB_LOG', 'SZA_PIECES_COUNTER')) {
    $saved[$n] = [Environment]::GetEnvironmentVariable($n)
}

function New-FixtureRepo {
    param([string]$Key, [string]$Folder, [string]$Role = 'product')
    $dir = Join-Path $scratch $Folder
    $null = [IO.Directory]::CreateDirectory((Join-Path $dir 'PLAN'))
    return [ordered]@{ key = $Key; path = $dir; enabled = $true; maxWorkers = 1; concurrent = $false; role = $Role }
}

function Wait-ForDoneResult {
    param([Parameter(Mandatory)][string]$PacketId, [int]$TimeoutMs = 6000)
    $path = Join-Path (Join-Path (Join-Path $spoolRoot 'done') $PacketId) 'result.json'
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        if ([IO.File]::Exists($path)) {
            return @{
                elapsedMs = $sw.ElapsedMilliseconds
                result    = (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path, $utf8)) -AsHashtable)
            }
        }
        Start-Sleep -Milliseconds 25
    }
    throw "done/$PacketId/result.json did not appear within ${TimeoutMs} ms"
}

$proc = $null
$errTask = $null
try {
    $repos = @(
        New-FixtureRepo -Key 'canon' -Folder 'sza-unified-rules' -Role 'canon-home'
        New-FixtureRepo -Key 'lab-kettle' -Folder 'Kettle'
    )
    [IO.File]::WriteAllText((Join-Path $portfolio 'repos.json'),
        (ConvertTo-Json -InputObject ([ordered]@{ schemaVersion = '1.0'; permissionMode = 'bypassPermissions'; repos = $repos }) -Depth 5), $utf8)

    [IO.File]::WriteAllText($stubPath, @'
param([string]$Project, [string]$TextFile, [string]$Attach, [string]$DedupQuery)
$ErrorActionPreference = 'Stop'
$state = @{}
if (Test-Path -LiteralPath $env:SZA_PIECES_COUNTER) {
    $state = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($env:SZA_PIECES_COUNTER)) -AsHashtable
}
$n = 1
if ($state.ContainsKey($Project)) { $n = [int]$state[$Project] + 1 }
$state[$Project] = $n
[IO.File]::WriteAllText($env:SZA_PIECES_COUNTER, (ConvertTo-Json -InputObject $state -Compress))
$text = [IO.File]::ReadAllText($TextFile, [Text.Encoding]::UTF8)
[ordered]@{ project = $Project; dedup = $DedupQuery; attach = $Attach; text = $text } |
    ConvertTo-Json -Depth 4 -Compress | Add-Content -LiteralPath $env:SZA_PIECES_STUB_LOG
$id = 'S{0:d4}' -f $n
Write-Host "drafted ${Project}:$id file=PLAN/${id}_stub.md priority=50 pq=dispatchable position=1/1"
exit 0
'@, $utf8)

    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $env:SZA_INBOX_ROOT = $spoolRoot
    $env:SZA_SPEC_DRAFT = $stubPath
    $env:SZA_PIECES_STUB_LOG = $stubLog
    $env:SZA_PIECES_COUNTER = $stubCounter

    Run-Case 'resident-wait-seconds-fresh-vs-stale-incomplete' {
        Assert-That ((Get-InboxResidentWaitSeconds -Packets @() -PollSeconds 60) -eq 60) 'empty list must wait PollSeconds'
        $freshDir = Join-Path (Join-Path $spoolRoot 'new') 'pk-unit-fresh'
        $staleDir = Join-Path (Join-Path $spoolRoot 'new') 'pk-unit-stale'
        $null = [IO.Directory]::CreateDirectory($freshDir)
        $null = [IO.Directory]::CreateDirectory($staleDir)
        [IO.File]::WriteAllText((Join-Path $freshDir 'part.bin'), 'x', $utf8)
        [IO.File]::WriteAllText((Join-Path $staleDir 'part.bin'), 'x', $utf8)
        $old = [DateTime]::UtcNow.AddSeconds(-120)
        [IO.File]::SetCreationTimeUtc((Join-Path $staleDir 'part.bin'), $old)
        [IO.File]::SetLastWriteTimeUtc((Join-Path $staleDir 'part.bin'), $old)
        [IO.Directory]::SetCreationTimeUtc($staleDir, $old)
        [IO.Directory]::SetLastWriteTimeUtc($staleDir, $old)
        try {
            $readyWait = Get-InboxResidentWaitSeconds -Packets @([pscustomobject]@{ path = $freshDir; manifestReady = $true }) -PollSeconds 60
            Assert-That ($readyWait -eq 60) "ready packet must wait 60 s, got $readyWait"
            $freshWait = Get-InboxResidentWaitSeconds -Packets @([pscustomobject]@{ path = $freshDir; manifestReady = $false }) -PollSeconds 60
            Assert-That ($freshWait -eq 2) "fresh incomplete packet must wait 2 s, got $freshWait"
            $staleWait = Get-InboxResidentWaitSeconds -Packets @([pscustomobject]@{ path = $staleDir; manifestReady = $false }) -PollSeconds 60
            Assert-That ($staleWait -eq 60) "stale incomplete packet must wait 60 s, got $staleWait"
        }
        finally {
            Remove-Item -LiteralPath $freshDir -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $staleDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    Run-Case 'event-queue-retains-arrival-during-pass' {
        $qDir = Join-Path $scratch 'queue-probe'
        $null = [IO.Directory]::CreateDirectory($qDir)
        $fsw = [IO.FileSystemWatcher]::new($qDir)
        $fsw.IncludeSubdirectories = $true
        $fsw.NotifyFilter = [IO.NotifyFilters]::DirectoryName -bor [IO.NotifyFilters]::FileName -bor [IO.NotifyFilters]::LastWrite
        $prefix = "SzaQueueProbe_${PID}_" + [guid]::NewGuid().ToString('N').Substring(0, 8)
        try {
            foreach ($evName in @('Created', 'Changed', 'Renamed', 'Error')) {
                $null = Register-ObjectEvent -InputObject $fsw -EventName $evName -SourceIdentifier "$prefix.$evName"
            }
            $fsw.EnableRaisingEvents = $true
            $null = Get-Event -SourceIdentifier "$prefix.*" -ErrorAction SilentlyContinue | Remove-Event -ErrorAction SilentlyContinue
            # Simulate a file arriving while an ingest pass runs, before Wait-Event is entered.
            [IO.File]::WriteAllText((Join-Path $qDir 'late.txt'), 'arrived mid-pass', $utf8)
            Start-Sleep -Milliseconds 50
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $ev = Wait-Event -SourceIdentifier "$prefix.*" -Timeout 10
            Assert-That ($null -ne $ev) 'Wait-Event missed an arrival queued during the pass'
            Assert-That ($sw.ElapsedMilliseconds -lt 500) "Wait-Event took $($sw.ElapsedMilliseconds) ms instead of waking immediately"
        }
        finally {
            try { $fsw.EnableRaisingEvents = $false } catch { }
            Get-EventSubscriber | Where-Object { $_.SourceIdentifier -like "$prefix.*" } | Unregister-Event -Force -ErrorAction SilentlyContinue
            Get-Event -SourceIdentifier "$prefix.*" -ErrorAction SilentlyContinue | Remove-Event -ErrorAction SilentlyContinue
            $fsw.Dispose()
            Remove-Item -LiteralPath $qDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # Start one real resident watch-inbox.ps1 with PollSeconds 60 for the live piece-by-piece case.
    $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    $psi.ArgumentList.Add('-NoProfile')
    $psi.ArgumentList.Add('-File')
    $psi.ArgumentList.Add($watchScript)
    $psi.ArgumentList.Add('-InboxRoot')
    $psi.ArgumentList.Add($spoolRoot)
    $psi.ArgumentList.Add('-PollSeconds')
    $psi.ArgumentList.Add('60')
    $psi.ArgumentList.Add('-NoRecover')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $proc = [Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    $null = $proc.Start()
    $errTask = $proc.StandardError.ReadToEndAsync()

    $listening = $false
    $waitListen = [Diagnostics.Stopwatch]::StartNew()
    $lineTask = $proc.StandardOutput.ReadLineAsync()
    while ($waitListen.ElapsedMilliseconds -lt 8000) {
        if ($lineTask.Wait(100)) {
            $line = $lineTask.Result
            if ($null -eq $line) { break }
            if ($line -like 'watch-inbox: listening on *') { $listening = $true; break }
            $lineTask = $proc.StandardOutput.ReadLineAsync()
        }
        if ($proc.HasExited) { break }
    }
    if (-not $listening) {
        $errText = if ($proc.HasExited) { $errTask.Result } else { '(still running)' }
        throw "resident watcher did not reach listening state (exited=$($proc.HasExited), err=$errText)"
    }
    # Drain remaining stdout asynchronously so the child process pipe never blocks.
    $outDrainTask = $proc.StandardOutput.ReadToEndAsync()

    Run-Case 'resident-watcher-files-packet-after-incomplete-pass-and-file-name-hint' {
        $id = 'pk-pieces-delayed'
        $dir = Join-Path (Join-Path $spoolRoot 'new') $id
        $null = [IO.Directory]::CreateDirectory($dir)
        # Let the folder-creation event wake a pass that sees no manifest yet and returns to Wait-Event.
        Start-Sleep -Milliseconds 300
        $imgName = 'Kettle_capture.png'
        $imgBytes = $utf8.GetBytes('fake png bytes')
        [IO.File]::WriteAllBytes((Join-Path $dir $imgName), $imgBytes)
        Start-Sleep -Milliseconds 30
        $manifest = [ordered]@{
            schemaVersion = 2; payloadKind = 'TICKET'; packetId = $id
            createdAtEpochMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds(); senderDeviceName = 'Pixel 9 (lab)'
            status = 'PENDING'; fileNames = @($imgName); totalSizeBytes = [long]$imgBytes.Length
            ttlSeconds = 604800
            files = @([ordered]@{ name = $imgName; size = [long]$imgBytes.Length
                    sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($imgBytes)).ToLowerInvariant()
                    mimeType = 'image/png'; role = 'screenshot' })
            project = $null; text = 'Lid latch is loose.'
        }
        $null = Write-InboxPacketManifest -Manifest $manifest -Path (Join-Path $dir 'manifest.json')
        $done = Wait-ForDoneResult -PacketId $id -TimeoutMs 6000
        Assert-That (@($done.result['tickets']).Count -eq 1 -and @($done.result['tickets'])[0] -cmatch '^lab-kettle:S\d{4}$') "unexpected tickets: $(@($done.result['tickets']) -join ',')"

        $calls = @([IO.File]::ReadAllLines($stubLog) | Where-Object { $_ } | ForEach-Object { ConvertFrom-Json -InputObject $_ -AsHashtable })
        $call = @($calls | Where-Object { $_.dedup -cmatch "\b$id\b" })
        Assert-That ($call.Count -eq 1) "expected 1 capture call for $id, got $($call.Count)"
        Assert-That ("$($call[0].text)".Contains('routed to lab-kettle by hint: file name (folder "Kettle")')) "missing file name hint tail: $($call[0].text)"
        Assert-That (-not "$($call[0].text)".Contains('by hint: folder "Kettle"')) 'old ambiguous folder hint phrasing still present'

        $events = @(Get-ChildItem -LiteralPath (Join-Path $portfolio 'log') -Filter 'events-*.jsonl' |
                ForEach-Object { (Read-PqDay -Path $_.FullName -EventName 'ingest.packet').events } |
                Where-Object { $_.d.outcome -ceq 'processed' -and $_.d.packetId -ceq $id })
        Assert-That ($events.Count -eq 1 -and $null -ne $events[0].d.hint) 'missing ingest.packet hint'
        $hintKeys = @($events[0].d.hint.PSObject.Properties | ForEach-Object { $_.Name })
        Assert-That ($events[0].d.hint.kind -ceq 'folder' -and $events[0].d.hint.text -ceq 'Kettle' -and $hintKeys.Count -eq 2) "ingest.packet hint must remain { kind, text } (keys: $($hintKeys -join ','))"
    }
}
finally {
    if ($null -ne $proc) {
        try { if (-not $proc.HasExited) { $proc.Kill($true); $null = $proc.WaitForExit(3000) } } catch { }
        $proc.Dispose()
    }
    foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    if (-not $KeepScratch) { try { Remove-Item -Recurse -Force $scratch } catch { } }
    else { Write-Host "scratch kept: $scratch" }
}

Write-Host ("{0} cases, {1} passed, {2} failed, {3:N1} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
if ($failed -gt 0 -or $run -eq 0) { exit 1 }
exit 0
