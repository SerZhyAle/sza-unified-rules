#requires -Version 7.0
<#
.SYNOPSIS
    Portable local-llm memory watcher with active-pass stop-guard, enriched state.json, and safe install (CANONR-1614).

.DESCRIPTION
    Manages a local llama.cpp server for the pq provider 'local' and browser chat.
    Protects running 'local' pq passes and live owner windows from mid-pass kills while
    committed memory sits between StopAboveGb and CriticalAboveGb (and availableGb > CriticalFreeGb).
    Dot-source with -LibraryOnly in unit tests to load functions without running any verb.
#>
param(
    [ValidateSet('start', 'stop', 'status', 'watch', 'install')][string]$Verb = 'status',
    [int]$Port = 8931,
    [int]$StartBelowGb = 60,
    [int]$StopAboveGb = 78,
    [int]$CriticalAboveGb = 84,
    [int]$CriticalFreeGb = 2,
    [int]$LaunchMarginGb = 6,
    [int]$IdleSeconds = 600,
    [string]$PortfolioRoot = $(if (-not [string]::IsNullOrWhiteSpace($env:SZA_PORTFOLIO_ROOT)) { $env:SZA_PORTFOLIO_ROOT } else { Join-Path $HOME '.sza' 'portfolio' }),
    [string]$ExePath = $(if (-not [string]::IsNullOrWhiteSpace($env:SZA_LLAMA_SERVER_EXE)) { $env:SZA_LLAMA_SERVER_EXE } else { Join-Path $env:LOCALAPPDATA 'Programs' 'llama.cpp-trial' 'b13523' 'llama-server.exe' }),
    [string]$HomeDir = '',
    [switch]$LibraryOnly
)

$ErrorActionPreference = 'Stop'

function Resolve-LocalLlmHomeDir {
    param([string]$ExplicitHome = '')
    if (-not [string]::IsNullOrWhiteSpace($ExplicitHome)) { return $ExplicitHome }
    if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot) -and [IO.File]::Exists((Join-Path $PSScriptRoot 'models.ini'))) {
        return $PSScriptRoot
    }
    return (Join-Path $HOME '.sza' 'local-llm')
}

function Initialize-LocalLlmPerfInfoType {
    if ('SzaLocalLlmPerfInfo' -as [type]) { return $true }
    if (-not $IsWindows) { return $false }
    try {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class SzaLocalLlmPerfInfo
{
    [StructLayout(LayoutKind.Sequential)]
    private struct PERFORMANCE_INFORMATION
    {
        public uint cb;
        public UIntPtr CommitTotal;
        public UIntPtr CommitLimit;
        public UIntPtr CommitPeak;
        public UIntPtr PhysicalTotal;
        public UIntPtr PhysicalAvailable;
        public UIntPtr SystemCache;
        public UIntPtr KernelTotal;
        public UIntPtr KernelPaged;
        public UIntPtr KernelNonpaged;
        public UIntPtr PageSize;
        public uint HandleCount;
        public uint ProcessCount;
        public uint ThreadCount;
    }

    [DllImport("psapi.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetPerformanceInfo(out PERFORMANCE_INFORMATION pPerformanceInformation, uint cb);

    public static bool TryReadCommit(out double commitGb, out double limitGb, out double availableGb)
    {
        commitGb = 0.0;
        limitGb = 0.0;
        availableGb = 0.0;
        PERFORMANCE_INFORMATION info = new PERFORMANCE_INFORMATION();
        uint size = (uint)Marshal.SizeOf(typeof(PERFORMANCE_INFORMATION));
        info.cb = size;
        if (!GetPerformanceInfo(out info, size))
        {
            return false;
        }
        double pageSize = (double)info.PageSize.ToUInt64();
        if (pageSize <= 0.0)
        {
            return false;
        }
        const double GiB = 1073741824.0;
        double commitBytes = (double)info.CommitTotal.ToUInt64() * pageSize;
        double limitBytes = (double)info.CommitLimit.ToUInt64() * pageSize;
        double availBytes = limitBytes > commitBytes ? (limitBytes - commitBytes) : 0.0;
        commitGb = commitBytes / GiB;
        limitGb = limitBytes / GiB;
        availableGb = availBytes / GiB;
        return true;
    }
}
'@ -ErrorAction Stop
        return $true
    }
    catch {
        return $false
    }
}

function Get-LocalLlmMemoryInfo {
    if (Initialize-LocalLlmPerfInfoType) {
        try {
            [double]$commitGb = 0.0
            [double]$limitGb = 0.0
            [double]$availableGb = 0.0
            if ([SzaLocalLlmPerfInfo]::TryReadCommit([ref]$commitGb, [ref]$limitGb, [ref]$availableGb)) {
                return [ordered]@{
                    ok          = $true
                    commitGb    = $commitGb
                    limitGb     = $limitGb
                    availableGb = $availableGb
                }
            }
        }
        catch { }
    }
    try {
        $commitGb = (Get-Counter '\Memory\Committed Bytes' -ErrorAction Stop).CounterSamples[0].CookedValue / 1GB
        return [ordered]@{
            ok          = $true
            commitGb    = [double]$commitGb
            limitGb     = $null
            availableGb = 999.0
        }
    }
    catch {
        return [ordered]@{
            ok          = $false
            commitGb    = 0.0
            limitGb     = $null
            availableGb = 999.0
        }
    }
}

function Test-LocalLlmProcessAlive {
    param(
        [int]$ProcessId,
        [string]$StartedAt = ''
    )
    if ($ProcessId -le 0) { return $false }
    try {
        $proc = [Diagnostics.Process]::GetProcessById($ProcessId)
        if ($null -eq $proc -or $proc.HasExited) { return $false }
        if (-not [string]::IsNullOrWhiteSpace($StartedAt)) {
            $parsed = [DateTimeOffset]::MinValue
            if ([DateTimeOffset]::TryParse($StartedAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) {
                $actualUtc = $proc.StartTime.ToUniversalTime()
                $delta = [Math]::Abs(($actualUtc - $parsed.UtcDateTime).TotalSeconds)
                if ($delta -gt 2.0) { return $false }
            }
        }
        return $true
    }
    catch {
        return $false
    }
}

function Get-LocalLlmActiveUse {
    param(
        [Parameter(Mandatory)][string]$PortfolioRoot
    )
    $workers = [System.Collections.Generic.List[object]]::new()
    $ownerWindows = [System.Collections.Generic.List[object]]::new()
    $runDir = Join-Path $PortfolioRoot 'run'
    if ([IO.Directory]::Exists($runDir)) {
        foreach ($file in @([IO.Directory]::EnumerateFiles($runDir, 'worker-*.json'))) {
            try {
                $raw = [IO.File]::ReadAllText($file)
                if ([string]::IsNullOrWhiteSpace($raw)) { continue }
                $doc = ConvertFrom-Json -InputObject $raw -AsHashtable -ErrorAction Stop
                if ($null -eq $doc) { continue }
                $agent = if ($doc.Contains('agent')) { [string]$doc['agent'] } else { '' }
                $ticket = if ($doc.Contains('ticket')) { [string]$doc['ticket'] } else { '' }
                if ($agent -cne 'local' -or [string]::IsNullOrWhiteSpace($ticket)) { continue }
                $pidVal = 0
                if ($doc.Contains('pid') -and $null -ne $doc['pid']) { [void][int]::TryParse([string]$doc['pid'], [ref]$pidVal) }
                $startedAt = if ($doc.Contains('startedAt') -and $null -ne $doc['startedAt']) { [string]$doc['startedAt'] } else { '' }
                if (-not (Test-LocalLlmProcessAlive -ProcessId $pidVal -StartedAt $startedAt)) { continue }
                $repo = if ($doc.Contains('repository') -and $null -ne $doc['repository']) { [string]$doc['repository'] } elseif ($doc.Contains('repo') -and $null -ne $doc['repo']) { [string]$doc['repo'] } else { '' }
                $backend = if ($doc.Contains('launchBackend') -and $null -ne $doc['launchBackend']) { [string]$doc['launchBackend'] } else { 'direct' }
                $workers.Add([ordered]@{
                    kind          = 'worker'
                    pid           = $pidVal
                    startedAt     = $startedAt
                    repository    = $repo
                    ticket        = $ticket
                    launchBackend = $backend
                    file          = $file
                })
            }
            catch { }
        }
        foreach ($file in @([IO.Directory]::EnumerateFiles($runDir, 'owner-window__local__*.json'))) {
            try {
                $raw = [IO.File]::ReadAllText($file)
                if ([string]::IsNullOrWhiteSpace($raw)) { continue }
                $doc = ConvertFrom-Json -InputObject $raw -AsHashtable -ErrorAction Stop
                if ($null -eq $doc) { continue }
                $pidVal = 0
                if ($doc.Contains('pid') -and $null -ne $doc['pid']) { [void][int]::TryParse([string]$doc['pid'], [ref]$pidVal) }
                $startedAt = if ($doc.Contains('startedAt') -and $null -ne $doc['startedAt']) { [string]$doc['startedAt'] } else { '' }
                if (-not (Test-LocalLlmProcessAlive -ProcessId $pidVal -StartedAt $startedAt)) { continue }
                $project = if ($doc.Contains('project') -and $null -ne $doc['project']) { [string]$doc['project'] } else { '' }
                $ownerWindows.Add([ordered]@{
                    kind          = 'owner-window'
                    pid           = $pidVal
                    startedAt     = $startedAt
                    project       = $project
                    ticket        = ''
                    launchBackend = 'owner-window'
                    file          = $file
                })
            }
            catch { }
        }
    }
    $primary = if ($workers.Count -gt 0) { $workers[0] } elseif ($ownerWindows.Count -gt 0) { $ownerWindows[0] } else { $null }
    return [ordered]@{
        active       = ($workers.Count -gt 0 -or $ownerWindows.Count -gt 0)
        workers      = @($workers.ToArray())
        ownerWindows = @($ownerWindows.ToArray())
        primary      = $primary
    }
}

function Get-LocalLlmWatchAction {
    param(
        [bool]$ServerRunning,
        [double]$CommitGb,
        [double]$AvailableGb = 999.0,
        [double]$StartBelowGb = 60,
        [double]$StopAboveGb = 78,
        [double]$CriticalAboveGb = 84,
        [double]$CriticalFreeGb = 2,
        [AllowNull()]$ActiveUse = $null
    )
    if (-not $ServerRunning -and $CommitGb -le $StartBelowGb) {
        return [ordered]@{
            action     = 'start'
            reason     = 'commit-below-start'
            politeHalt = $false
            activePass = $null
        }
    }
    if ($ServerRunning -and $CommitGb -gt $StopAboveGb) {
        $hasActive = ($null -ne $ActiveUse -and [bool]$ActiveUse.active)
        if (-not $hasActive) {
            return [ordered]@{
                action     = 'stop-idle'
                reason     = 'commit-above-stop-idle'
                politeHalt = $false
                activePass = $null
            }
        }
        $primary = $ActiveUse.primary
        if ($CommitGb -gt $CriticalAboveGb -or $AvailableGb -le $CriticalFreeGb) {
            $backend = if ($null -ne $primary -and $primary.Contains('launchBackend')) { [string]$primary['launchBackend'] } else { '' }
            $politeHalt = ($backend -ceq 'filedoHost')
            $reason = if ($AvailableGb -le $CriticalFreeGb) { 'critical-free-memory' } else { 'critical-commit-memory' }
            return [ordered]@{
                action     = 'stop-critical'
                reason     = $reason
                politeHalt = $politeHalt
                activePass = $primary
            }
        }
        return [ordered]@{
            action     = 'defer-active-pass'
            reason     = 'active-pass-protected'
            politeHalt = $false
            activePass = $primary
        }
    }
    return [ordered]@{
        action     = 'none'
        reason     = 'within-thresholds'
        politeHalt = $false
        activePass = $(if ($null -ne $ActiveUse) { $ActiveUse.primary } else { $null })
    }
}

function Write-LocalLlmCriticalHalt {
    param(
        [Parameter(Mandatory)][string]$PortfolioRoot,
        [string]$Reason = 'critical-memory'
    )
    $runDir = Join-Path $PortfolioRoot 'run'
    if (-not [IO.Directory]::Exists($runDir)) {
        $null = [IO.Directory]::CreateDirectory($runDir)
    }
    $stopPath = Join-Path $runDir 'STOP-agent__local'
    $payload = [ordered]@{
        kind   = 'agent'
        target = 'local'
        level  = 'halt'
        by     = 'local-llm-watcher'
        at     = (Get-Date).ToUniversalTime().ToString('o')
        reason = $Reason
    }
    [IO.File]::WriteAllText($stopPath, ($payload | ConvertTo-Json -Depth 4))
    return $stopPath
}

function Get-LocalLlmModelLoaded {
    param([AllowNull()]$ServerProcess = $null)
    if ($null -eq $ServerProcess) { return $false }
    try {
        if ($ServerProcess.HasExited) { return $false }
        [long]$totalPaged = 0
        foreach ($lp in @([Diagnostics.Process]::GetProcessesByName('llama-server'))) {
            try { $totalPaged += [long]$lp.PagedMemorySize64 } catch { }
        }
        return (($totalPaged / 1GB) -ge 4.0)
    }
    catch {
        return $false
    }
}

function Save-LocalLlmState {
    param(
        [Parameter(Mandatory)][string]$StatePath,
        [AllowNull()]$Watcher = $null,
        [AllowNull()]$Server = $null,
        [double]$StartBelowGb = 60,
        [double]$StopAboveGb = 78,
        [double]$CriticalAboveGb = 84,
        [double]$CriticalFreeGb = 2,
        [double]$LaunchMarginGb = 6,
        [bool]$ModelLoaded = $false,
        [bool]$StopDeferred = $false,
        [AllowNull()]$ActivePass = $null,
        [Nullable[double]]$CommitGb = $null
    )
    $dir = Split-Path -Parent $StatePath
    if (-not [string]::IsNullOrWhiteSpace($dir) -and -not [IO.Directory]::Exists($dir)) {
        $null = [IO.Directory]::CreateDirectory($dir)
    }
    $watcherId = if ($null -ne $Watcher) { [int]$Watcher.Id } else { $null }
    $watcherTicks = if ($null -ne $Watcher) { [long]$Watcher.StartTime.Ticks } else { $null }
    $serverId = if ($null -ne $Server) { [int]$Server.Id } else { $null }
    $serverTicks = if ($null -ne $Server) { [long]$Server.StartTime.Ticks } else { $null }
    $activeSummary = $null
    if ($null -ne $ActivePass) {
        $activeSummary = [ordered]@{
            kind          = if ($ActivePass.Contains('kind')) { [string]$ActivePass['kind'] } else { '' }
            pid           = if ($ActivePass.Contains('pid')) { [int]$ActivePass['pid'] } else { 0 }
            repository    = if ($ActivePass.Contains('repository')) { [string]$ActivePass['repository'] } else { '' }
            ticket        = if ($ActivePass.Contains('ticket')) { [string]$ActivePass['ticket'] } else { '' }
            launchBackend = if ($ActivePass.Contains('launchBackend')) { [string]$ActivePass['launchBackend'] } else { '' }
        }
    }
    $doc = [ordered]@{
        watcher         = $watcherId
        watcherTicks    = $watcherTicks
        server          = $serverId
        serverPid       = $serverId
        serverTicks     = $serverTicks
        startBelowGb    = $StartBelowGb
        stopAboveGb     = $StopAboveGb
        criticalAboveGb = $CriticalAboveGb
        criticalFreeGb  = $CriticalFreeGb
        launchMarginGb  = $LaunchMarginGb
        serverRunning   = ($null -ne $Server)
        modelLoaded     = $ModelLoaded
        stopDeferred    = $StopDeferred
        activePass      = $activeSummary
        commitGb        = $(if ($null -ne $CommitGb) { [Math]::Round([double]$CommitGb, 1) } else { $null })
        updatedAt       = (Get-Date).ToUniversalTime().ToString('o')
    }
    [IO.File]::WriteAllText($StatePath, ($doc | ConvertTo-Json -Depth 6))
}

function Get-LocalLlmOwnProcess {
    param($Id, $Ticks)
    if (-not $Id) { return $null }
    $p = Get-Process -Id ([int]$Id) -ErrorAction Ignore
    if ($p -and $Ticks -and $p.StartTime.Ticks -eq [long]$Ticks) { return $p }
    return $null
}

function Install-LocalLlmWatcher {
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$TargetDir,
        [Parameter(Mandatory)][string]$PortfolioRoot
    )
    if (-not [IO.Directory]::Exists($TargetDir)) {
        $null = [IO.Directory]::CreateDirectory($TargetDir)
    }
    $targetPath = Join-Path $TargetDir 'local-llm.ps1'
    $backupPath = Join-Path $TargetDir 'local-llm.ps1.bak'
    $backedUp = $false
    if ([IO.File]::Exists($targetPath)) {
        $srcFull = [IO.Path]::GetFullPath($SourcePath)
        $dstFull = [IO.Path]::GetFullPath($targetPath)
        if ($srcFull -ine $dstFull) {
            [IO.File]::Copy($targetPath, $backupPath, $true)
            $backedUp = $true
        }
    }
    $srcFull2 = [IO.Path]::GetFullPath($SourcePath)
    $dstFull2 = [IO.Path]::GetFullPath($targetPath)
    if ($srcFull2 -ine $dstFull2) {
        [IO.File]::Copy($SourcePath, $targetPath, $true)
    }
    $activeUse = Get-LocalLlmActiveUse -PortfolioRoot $PortfolioRoot
    return [ordered]@{
        targetPath     = $targetPath
        backupPath     = $(if ($backedUp) { $backupPath } else { $null })
        backedUp       = $backedUp
        activeLocalUse = [bool]$activeUse.active
        restartPending = [bool]$activeUse.active
        activePass     = $activeUse.primary
    }
}

if ($LibraryOnly) { return }

$home_ = Resolve-LocalLlmHomeDir -ExplicitHome $HomeDir
$statePath = Join-Path $home_ 'state.json'
$logPath = Join-Path $home_ 'local-llm.log'

function Write-LocalLlmLog([string]$Text) {
    $dir = Split-Path -Parent $logPath
    if (-not [IO.Directory]::Exists($dir)) { $null = [IO.Directory]::CreateDirectory($dir) }
    Add-Content -LiteralPath $logPath -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Text"
}

function Read-LocalLlmState {
    try {
        if (-not [IO.File]::Exists($statePath)) { return $null }
        Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    }
    catch { $null }
}

switch ($Verb) {
    'install' {
        $res = Install-LocalLlmWatcher -SourcePath $PSCommandPath -TargetDir $home_ -PortfolioRoot $PortfolioRoot
        $msg = "installed: $($res.targetPath)"
        if ($res.backedUp) { $msg += " (backup: $($res.backupPath))" }
        if ($res.restartPending) {
            $label = if ($null -ne $res.activePass -and $res.activePass.ticket) { $res.activePass.ticket } else { 'owner-window' }
            $msg += "; restart pending (active local use: $label)"
        }
        else {
            $msg += '; no active local pass (safe to restart watcher)'
        }
        Write-Output $msg
    }
    'start' {
        $s = Read-LocalLlmState
        if ($s -and (Get-LocalLlmOwnProcess $s.watcher $s.watcherTicks)) { 'already running'; exit 0 }
        $a = "-NoProfile -File `"$PSCommandPath`" watch -Port $Port -StartBelowGb $StartBelowGb -StopAboveGb $StopAboveGb -CriticalAboveGb $CriticalAboveGb -CriticalFreeGb $CriticalFreeGb -LaunchMarginGb $LaunchMarginGb -IdleSeconds $IdleSeconds -PortfolioRoot `"$PortfolioRoot`" -ExePath `"$ExePath`" -HomeDir `"$home_`""
        $w = Start-Process pwsh -PassThru -WindowStyle Hidden -ArgumentList $a
        "watcher started, pid $($w.Id); chat: http://127.0.0.1:$Port"
    }
    'stop' {
        $s = Read-LocalLlmState
        if (-not $s) { 'not running'; exit 0 }
        foreach ($p in @((Get-LocalLlmOwnProcess $s.watcher $s.watcherTicks), (Get-LocalLlmOwnProcess $s.server $s.serverTicks))) {
            if ($p) { $p.Kill($true) }
        }
        Remove-Item -LiteralPath $statePath -ErrorAction Ignore
        'stopped'
    }
    'status' {
        $s = Read-LocalLlmState
        $mem = Get-LocalLlmMemoryInfo
        $up = try { (Invoke-RestMethod "http://127.0.0.1:$Port/health" -TimeoutSec 3).status } catch { 'no answer' }
        $watcherUp = [bool]($s -and (Get-LocalLlmOwnProcess $s.watcher $s.watcherTicks))
        $deferred = if ($s -and $s.PSObject.Properties['stopDeferred'] -and $s.stopDeferred) { ', stopDeferred=true' } else { '' }
        "watcher: $watcherUp, server: $up, commit $([int]$mem.commitGb) GB (start <= $StartBelowGb, stop > $StopAboveGb, critical > $CriticalAboveGb)$deferred"
        if ($up -eq 'ok') {
            (Invoke-RestMethod "http://127.0.0.1:$Port/models" -TimeoutSec 5).data | ForEach-Object { "  $($_.id): $($_.status.value)" }
        }
    }
    'watch' {
        $me = Get-Process -Id $PID
        $server = $null
        $deferredLogged = $false
        $args_ = @(
            '--models-preset', (Join-Path $home_ 'models.ini'),
            '--models-max', '1',
            '--sleep-idle-seconds', $IdleSeconds,
            '--cors-origins', 'localhost',
            '--host', '127.0.0.1',
            '--port', $Port,
            '--log-file', (Join-Path $home_ 'server.log')
        )
        Save-LocalLlmState -StatePath $statePath -Watcher $me -Server $null -StartBelowGb $StartBelowGb -StopAboveGb $StopAboveGb -CriticalAboveGb $CriticalAboveGb -CriticalFreeGb $CriticalFreeGb -LaunchMarginGb $LaunchMarginGb -ModelLoaded $false -StopDeferred $false
        while ($true) {
            $mem = Get-LocalLlmMemoryInfo
            $commit = [double]$mem.commitGb
            $avail = [double]$mem.availableGb
            if ($server -and $server.HasExited) {
                Write-LocalLlmLog "server ended, exit $($server.ExitCode)"
                $server = $null
                $deferredLogged = $false
            }
            $activeUse = Get-LocalLlmActiveUse -PortfolioRoot $PortfolioRoot
            $decision = Get-LocalLlmWatchAction -ServerRunning ($null -ne $server) -CommitGb $commit -AvailableGb $avail -StartBelowGb $StartBelowGb -StopAboveGb $StopAboveGb -CriticalAboveGb $CriticalAboveGb -CriticalFreeGb $CriticalFreeGb -ActiveUse $activeUse

            $stopDeferred = $false
            switch ($decision.action) {
                'start' {
                    $server = Start-Process $ExePath -ArgumentList $args_ -PassThru -WindowStyle Hidden
                    $deferredLogged = $false
                    Write-LocalLlmLog "server started, pid $($server.Id), commit $([Math]::Round($commit, 1)) GB"
                }
                'stop-idle' {
                    Write-LocalLlmLog "commit $([Math]::Round($commit, 1)) GB, stopping idle server to free memory"
                    $server.Kill($true)
                    $null = $server.WaitForExit(15000)
                    $server = $null
                    $deferredLogged = $false
                }
                'defer-active-pass' {
                    $stopDeferred = $true
                    if (-not $deferredLogged) {
                        $label = if ($null -ne $decision.activePass -and $decision.activePass.ticket) { $decision.activePass.ticket } else { 'owner-window' }
                        Write-LocalLlmLog "commit $([Math]::Round($commit, 1)) GB > $StopAboveGb GB, deferring stop for active local use ($label)"
                        $deferredLogged = $true
                    }
                }
                'stop-critical' {
                    $label = if ($null -ne $decision.activePass -and $decision.activePass.ticket) { $decision.activePass.ticket } else { 'owner-window' }
                    if ($decision.politeHalt) {
                        $null = Write-LocalLlmCriticalHalt -PortfolioRoot $PortfolioRoot -Reason 'critical-memory'
                        Write-LocalLlmLog "critical memory (commit $([Math]::Round($commit, 1)) GB, free $([Math]::Round($avail, 1)) GB) with filedoHost pass ($label); wrote STOP-agent__local halt and waiting up to 15s"
                        $deadline = [DateTime]::UtcNow.AddSeconds(15)
                        while ([DateTime]::UtcNow -lt $deadline) {
                            Start-Sleep -Seconds 1
                            $mCheck = Get-LocalLlmMemoryInfo
                            if ($mCheck.availableGb -le 1.0) { break }
                            $uCheck = Get-LocalLlmActiveUse -PortfolioRoot $PortfolioRoot
                            if (-not $uCheck.active) { break }
                        }
                    }
                    else {
                        Write-LocalLlmLog "critical memory (commit $([Math]::Round($commit, 1)) GB, free $([Math]::Round($avail, 1)) GB) with active local use ($label); stopping server to prevent OOM"
                    }
                    $server.Kill($true)
                    $null = $server.WaitForExit(15000)
                    $server = $null
                    $deferredLogged = $false
                }
                default {
                    $deferredLogged = $false
                }
            }
            $modelLoaded = Get-LocalLlmModelLoaded -ServerProcess $server
            Save-LocalLlmState -StatePath $statePath -Watcher $me -Server $server -StartBelowGb $StartBelowGb -StopAboveGb $StopAboveGb -CriticalAboveGb $CriticalAboveGb -CriticalFreeGb $CriticalFreeGb -LaunchMarginGb $LaunchMarginGb -ModelLoaded $modelLoaded -StopDeferred $stopDeferred -ActivePass $activeUse.primary -CommitGb $commit
            Start-Sleep -Seconds 5
        }
    }
}
