# Local LLM committed-memory launch guard (CANONR-1612).
# Dot-sourced by agents.ps1. Prevents pq from launching a 'local' pass when host committed memory
# is above the watcher's start threshold (cold/unloaded server) or too close to the watcher's stop
# threshold (warm server with a model already loaded).
#
# Test overrides:
#   $global:PqCommitReader      - scriptblock returning @{ ok; commitGb; limitGb; availableGb }
#   $env:SZA_PQ_COMMIT_GB       - invariant number (GiB) for cross-process tests
#   $global:PqLocalLlmStatePath - path to watcher state.json
#   $env:SZA_LOCAL_LLM_STATE    - path to watcher state.json for cross-process tests
#   $global:PqLocalServerProbe  - scriptblock returning @{ serverLive; modelLoaded }

function Initialize-PqPerfInfoType {
    if ('SzaPqPerfInfo' -as [type]) { return $true }
    if (-not $IsWindows) { return $false }
    try {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class SzaPqPerfInfo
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

function Get-PqHostMemoryCommit {
    $reader = Get-Variable -Name PqCommitReader -Scope Global -ValueOnly -ErrorAction Ignore
    if ($reader -is [scriptblock]) {
        try {
            $res = & $reader
            if ($null -ne $res) { return $res }
        }
        catch { }
        return [ordered]@{ ok = $false; commitGb = $null; limitGb = $null; availableGb = $null }
    }
    if (-not [string]::IsNullOrWhiteSpace($env:SZA_PQ_COMMIT_GB)) {
        $n = 0.0
        if ([double]::TryParse($env:SZA_PQ_COMMIT_GB.Trim(), [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$n)) {
            return [ordered]@{ ok = $true; commitGb = $n; limitGb = $null; availableGb = $null }
        }
        return [ordered]@{ ok = $false; commitGb = $null; limitGb = $null; availableGb = $null }
    }
    if (-not (Initialize-PqPerfInfoType)) {
        return [ordered]@{ ok = $false; commitGb = $null; limitGb = $null; availableGb = $null }
    }
    try {
        [double]$commitGb = 0.0
        [double]$limitGb = 0.0
        [double]$availableGb = 0.0
        if ([SzaPqPerfInfo]::TryReadCommit([ref]$commitGb, [ref]$limitGb, [ref]$availableGb)) {
            return [ordered]@{
                ok          = $true
                commitGb    = $commitGb
                limitGb     = $limitGb
                availableGb = $availableGb
            }
        }
    }
    catch { }
    return [ordered]@{ ok = $false; commitGb = $null; limitGb = $null; availableGb = $null }
}

function Get-PqLocalLlmState {
    $statePath = Get-Variable -Name PqLocalLlmStatePath -Scope Global -ValueOnly -ErrorAction Ignore
    if ([string]::IsNullOrWhiteSpace([string]$statePath)) {
        $statePath = $env:SZA_LOCAL_LLM_STATE
    }
    if ([string]::IsNullOrWhiteSpace([string]$statePath)) {
        $statePath = Join-Path $HOME '.sza' 'local-llm' 'state.json'
    }

    $doc = $null
    $exists = $false
    if ([IO.File]::Exists([string]$statePath)) { # native-guard: polled path in agent selection
        $exists = $true
        try {
            $raw = [IO.File]::ReadAllText([string]$statePath) # native-guard: polled path in agent selection
            if (-not [string]::IsNullOrWhiteSpace($raw)) {
                $doc = ConvertFrom-Json -InputObject $raw -AsHashtable -ErrorAction Stop
            }
        }
        catch {
            $doc = $null
        }
    }

    $readDouble = {
        param($Table, [string]$Key, [double]$Default, [double]$MinValue)
        if ($null -eq $Table -or -not ($Table -is [Collections.IDictionary]) -or -not $Table.Contains($Key)) { return $Default }
        $v = $Table[$Key]
        $parsed = 0.0
        if ($null -ne $v -and [double]::TryParse([string]$v, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$parsed) -and $parsed -ge $MinValue) {
            return $parsed
        }
        return $Default
    }

    $startBelowGb = & $readDouble $doc 'startBelowGb' 60.0 1.0
    $stopAboveGb = & $readDouble $doc 'stopAboveGb' 78.0 1.0
    $launchMarginGb = & $readDouble $doc 'launchMarginGb' 6.0 0.0

    $serverPid = 0
    if ($null -ne $doc -and $doc -is [Collections.IDictionary]) {
        $rawPid = if ($doc.Contains('serverPid') -and $null -ne $doc['serverPid']) { $doc['serverPid'] } elseif ($doc.Contains('server') -and $null -ne $doc['server']) { $doc['server'] } elseif ($doc.Contains('pid') -and $null -ne $doc['pid']) { $doc['pid'] } else { $null }
        if ($null -ne $rawPid) { [void][int]::TryParse([string]$rawPid, [ref]$serverPid) }
    }
    [long]$serverTicks = 0
    if ($null -ne $doc -and $doc -is [Collections.IDictionary] -and $doc.Contains('serverTicks') -and $null -ne $doc['serverTicks']) {
        [void][long]::TryParse([string]$doc['serverTicks'], [ref]$serverTicks)
    }

    $serverLive = $false
    $modelLoaded = $false
    $probe = Get-Variable -Name PqLocalServerProbe -Scope Global -ValueOnly -ErrorAction Ignore
    if ($probe -is [scriptblock]) {
        try {
            $pRes = & $probe $doc
            if ($null -ne $pRes) {
                $serverLive = [bool](Get-PqValue $pRes 'serverLive' $false)
                $modelLoaded = [bool](Get-PqValue $pRes 'modelLoaded' $false)
            }
        }
        catch {
            $serverLive = $false
            $modelLoaded = $false
        }
    }
    else {
        if ($serverPid -gt 0) {
            try {
                $proc = [Diagnostics.Process]::GetProcessById($serverPid)
                if ($null -ne $proc -and -not $proc.HasExited) {
                    $ticksOk = $true
                    if ($serverTicks -gt 0) {
                        try {
                            $st = $proc.StartTime
                            $ticksOk = ($st.Ticks -eq $serverTicks -or $st.ToFileTimeUtc() -eq $serverTicks)
                        }
                        catch { $ticksOk = $true }
                    }
                    $serverLive = $ticksOk
                }
            }
            catch {
                $serverLive = $false
            }
        }
        if ($serverLive) {
            if ($null -ne $doc -and $doc -is [Collections.IDictionary] -and $doc.Contains('modelLoaded') -and $null -ne $doc['modelLoaded']) {
                $modelLoaded = [bool]$doc['modelLoaded']
            }
            else {
                try {
                    [long]$totalPaged = 0
                    foreach ($lp in @([Diagnostics.Process]::GetProcessesByName('llama-server'))) {
                        try { $totalPaged += [long]$lp.PagedMemorySize64 } catch { }
                    }
                    $modelLoaded = (($totalPaged / 1GB) -ge 4.0)
                }
                catch {
                    $modelLoaded = $false
                }
            }
        }
    }

    return [ordered]@{
        path           = [string]$statePath
        exists         = $exists
        startBelowGb   = $startBelowGb
        stopAboveGb    = $stopAboveGb
        launchMarginGb = $launchMarginGb
        serverPid      = $serverPid
        serverTicks    = $serverTicks
        serverLive     = $serverLive
        modelLoaded    = $modelLoaded
    }
}

function Get-PqLocalMemoryVerdict {
    param([AllowNull()]$Record)
    $empty = [ordered]@{
        blocked      = $false
        reason       = ''
        detail       = ''
        commitGb     = $null
        limitGb      = $null
        startBelowGb = $null
        stopAboveGb  = $null
        mode         = ''
    }
    if ($null -eq $Record) { return $empty }
    $name = [string](Get-PqValue $Record 'name' '')
    if ($name -cne 'local') { return $empty }

    $mem = Get-PqHostMemoryCommit
    if ($null -eq $mem -or -not [bool](Get-PqValue $mem 'ok' $false)) { return $empty }
    $commitGb = [double](Get-PqValue $mem 'commitGb' 0.0)
    $st = Get-PqLocalLlmState
    $startBelowGb = [double]$st.startBelowGb
    $stopAboveGb = [double]$st.stopAboveGb
    $launchMarginGb = [double]$st.launchMarginGb
    $isWarm = ([bool]$st.serverLive -and [bool]$st.modelLoaded)
    $commitRounded = [Math]::Round($commitGb, 1)

    if (-not $isWarm) {
        $ceiling = $startBelowGb
        if ($commitGb -gt $ceiling) {
            return [ordered]@{
                blocked      = $true
                reason       = 'memory-high'
                detail       = [string]::Format([Globalization.CultureInfo]::InvariantCulture, 'committed memory {0:0.0} GB exceeds watcher start gate {1:0.##} GB (stop gate {2:0.##} GB)', $commitGb, $startBelowGb, $stopAboveGb)
                commitGb     = $commitRounded
                limitGb      = $ceiling
                startBelowGb = $startBelowGb
                stopAboveGb  = $stopAboveGb
                mode         = 'cold'
            }
        }
        return [ordered]@{
            blocked      = $false
            reason       = ''
            detail       = ''
            commitGb     = $commitRounded
            limitGb      = $ceiling
            startBelowGb = $startBelowGb
            stopAboveGb  = $stopAboveGb
            mode         = 'cold'
        }
    }

    $ceiling = [Math]::Max($startBelowGb, $stopAboveGb - $launchMarginGb)
    if ($commitGb -gt $ceiling) {
        return [ordered]@{
            blocked      = $true
            reason       = 'memory-near-stop'
            detail       = [string]::Format([Globalization.CultureInfo]::InvariantCulture, 'committed memory {0:0.0} GB is close to watcher stop gate {1:0.##} GB (launch ceiling {2:0.##} GB)', $commitGb, $stopAboveGb, $ceiling)
            commitGb     = $commitRounded
            limitGb      = $ceiling
            startBelowGb = $startBelowGb
            stopAboveGb  = $stopAboveGb
            mode         = 'warm'
        }
    }
    return [ordered]@{
        blocked      = $false
        reason       = ''
        detail       = ''
        commitGb     = $commitRounded
        limitGb      = $ceiling
        startBelowGb = $startBelowGb
        stopAboveGb  = $stopAboveGb
        mode         = 'warm'
    }
}
