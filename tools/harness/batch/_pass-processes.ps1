#requires -Version 7.0
<#
.SYNOPSIS
    What a queue pass started, how much memory one of its processes may take, and what it leaves behind.

.DESCRIPTION
    Dot-sourced by run-spec-queue.ps1. The pass's child is put into a Windows job object, so every process it
    starts is a member, whether or not its parent is still alive. The job carries a per-process memory cap and
    kill-on-close: a runner that is killed takes the pass's processes with it. At the pass's end the sweep
    reads the members and judges each one:

      shared        adb, an emulator, a pq worker or queue refresh, a key agent, and their children: kept
      build-daemon  a Gradle, Kotlin, MSBuild or C# compiler daemon and its children: stopped when the whole
                    group is idle, kept when it is busy (another session may be building with it)
      leftover      anything else: stopped

    Close-SzaPassJob then drops kill-on-close, so what the sweep kept runs on.

    A process the pass did not start is never a member. A process that asks to break away leaves the job and is
    neither capped nor swept. Windows only; elsewhere every function is a no-op.

    Environment (this process first, then the user value):
      SZA_PASS_PROCESS_MEMORY_GB  cap per process; default 16 or half of the physical memory if less; 0 = no cap
      SZA_PASS_SWEEP              stop (default), report, off
#>

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction Stop-SzaFileDoProcess)) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

$script:SzaPassSharedName = '^(adb|emulator|emulator64-.+|qemu-system-.+|conhost|gpg-agent|ssh-agent)(\.exe)?$'
# pq workers, and the queue refresh the status tool starts in the background and does not wait for.
$script:SzaPassSharedCommand = '[\\/]portfolio[\\/](pq|sync-project)\.ps1'
$script:SzaPassDaemonCommand = 'GradleDaemon|KotlinCompileDaemon|VBCSCompiler|MSBuild(\.dll|\.exe)"?\s.*[/-]nodemode:'

function Get-SzaPassSetting {
    param([Parameter(Mandatory)][string]$Name)
    $value = [Environment]::GetEnvironmentVariable($Name)
    if (-not $value) { $value = [Environment]::GetEnvironmentVariable($Name, 'User') }
    return [string]$value
}

function Get-SzaPassMemoryCapBytes {
    $raw = Get-SzaPassSetting -Name 'SZA_PASS_PROCESS_MEMORY_GB'
    $gb = 0.0
    if ($raw -and [double]::TryParse($raw, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$gb) -and $gb -ge 0) {
        return [uint64]($gb * 1GB)
    }
    $half = [uint64]([GC]::GetGCMemoryInfo().TotalAvailableMemoryBytes / 2)
    return [Math]::Min([uint64](16GB), $half)
}

function Initialize-SzaPassJobType {
    if ('Sza.PassJob' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

namespace Sza
{
    public static class PassJob
    {
        const uint ProcessMemory = 0x100, BreakawayOk = 0x800, KillOnJobClose = 0x2000;
        const int ProcessIdList = 3, ExtendedLimits = 9, MaxIds = 4096;

        [StructLayout(LayoutKind.Sequential)]
        struct BasicLimits
        {
            public long PerProcessUserTimeLimit, PerJobUserTimeLimit;
            public uint LimitFlags;
            public UIntPtr MinimumWorkingSetSize, MaximumWorkingSetSize;
            public uint ActiveProcessLimit;
            public UIntPtr Affinity;
            public uint PriorityClass, SchedulingClass;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct IoCounters { public ulong A, B, C, D, E, F; }

        [StructLayout(LayoutKind.Sequential)]
        struct Limits
        {
            public BasicLimits Basic;
            public IoCounters Io;
            public UIntPtr ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemoryUsed, PeakJobMemoryUsed;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern IntPtr CreateJobObjectW(IntPtr attributes, string name);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool SetInformationJobObject(IntPtr job, int infoClass, ref Limits info, int length);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool QueryInformationJobObject(IntPtr job, int infoClass, ref Limits info, int length, IntPtr returned);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool QueryInformationJobObject(IntPtr job, int infoClass, IntPtr info, int length, IntPtr returned);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool CloseHandle(IntPtr handle);

        public static IntPtr Create()
        {
            IntPtr job = CreateJobObjectW(IntPtr.Zero, null);
            if (job == IntPtr.Zero) throw new Win32Exception();
            return job;
        }

        public static void SetLimits(IntPtr job, ulong processBytes, bool killOnClose)
        {
            var info = new Limits();
            info.Basic.LimitFlags = BreakawayOk | (killOnClose ? KillOnJobClose : 0);
            if (processBytes > 0)
            {
                info.Basic.LimitFlags |= ProcessMemory;
                info.ProcessMemoryLimit = (UIntPtr)processBytes;
            }
            if (!SetInformationJobObject(job, ExtendedLimits, ref info, Marshal.SizeOf<Limits>())) throw new Win32Exception();
        }

        public static void Assign(IntPtr job, IntPtr process)
        {
            if (!AssignProcessToJobObject(job, process)) throw new Win32Exception();
        }

        public static ulong PeakProcessBytes(IntPtr job)
        {
            var info = new Limits();
            if (!QueryInformationJobObject(job, ExtendedLimits, ref info, Marshal.SizeOf<Limits>(), IntPtr.Zero)) throw new Win32Exception();
            return (ulong)info.PeakProcessMemoryUsed;
        }

        public static int[] Members(IntPtr job)
        {
            // Two DWORD counts, then one pointer-sized id per process.
            int length = 8 + IntPtr.Size * MaxIds;
            IntPtr buffer = Marshal.AllocHGlobal(length);
            try
            {
                if (!QueryInformationJobObject(job, ProcessIdList, buffer, length, IntPtr.Zero)) throw new Win32Exception();
                int count = Marshal.ReadInt32(buffer, 4);
                var ids = new int[count];
                for (int i = 0; i < count; i++) ids[i] = (int)Marshal.ReadIntPtr(buffer, 8 + i * IntPtr.Size).ToInt64();
                return ids;
            }
            finally { Marshal.FreeHGlobal(buffer); }
        }
    }
}
'@
}

function Get-SzaPassAdbServerIds {
    <# Process ids of the adb server on this machine's adb port, by its `fork-server` command line. #>
    $port = if ($env:ANDROID_ADB_SERVER_PORT) { [regex]::Escape($env:ANDROID_ADB_SERVER_PORT) } else { '5037' }
    return @(Get-SzaFileDoProcesses -Name 'adb' -Details |
            Where-Object { [string]$_.CommandLine -match "tcp:(\S*:)?$port\b.*fork-server" } |
            ForEach-Object { [int]$_.ProcessId } | Sort-Object)
}

function Start-SzaPassAdbServer {
    <#
    .SYNOPSIS
        CANONR-1268: starts the adb server before the pass job takes the child, so the server is never a member.
    .DESCRIPTION
        Only in a repository whose own profile file has an `android` block; elsewhere $null. Never throws: a server
        that cannot be started does not stop the pass. Returns what Write-SzaPassAdbServerEnd compares with.
    #>
    param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$Ticket)
    try {
        $profilePath = if ($env:SZA_PROFILE_PATH) { $env:SZA_PROFILE_PATH } else { Join-Path $RepoPath '.sza-profile.json' }
        if (-not [IO.File]::Exists($profilePath)) { return $null }
        $doc = [IO.File]::ReadAllText($profilePath) | ConvertFrom-Json -AsHashtable
        if (-not $doc.ContainsKey('android')) { return $null }
        . (Join-Path $PSScriptRoot '..\devices\_android-core.ps1')
        $adb = Find-AndroidAdb
        if (-not $adb) {
            Write-Host ("  run-spec-queue: {0} adb not found; no adb server was started before the pass" -f $Ticket) -ForegroundColor DarkYellow
            return $null
        }
        Start-AndroidAdbServerDetached -AdbPath $adb
        $ids = @(Get-SzaPassAdbServerIds)
        Write-Host ("  run-spec-queue: {0} adb server at pass start: pid {1}" -f $Ticket, $(if ($ids) { $ids -join ', ' } else { 'none found' })) -ForegroundColor DarkGray
        return [pscustomobject]@{ Ids = $ids }
    } catch {
        Write-Host ("  run-spec-queue: {0} the adb server was not started before the pass - {1}" -f $Ticket, $_.Exception.Message) -ForegroundColor DarkYellow
        return $null
    }
}

function Write-SzaPassAdbServerEnd {
    <# The server's pid at the end of a pass, and whether it is still the one the pass started with. Never throws. #>
    param([Parameter(Mandatory)]$Watch, [Parameter(Mandatory)][string]$Ticket)
    try {
        $before = @($Watch.Ids) -join ', '
        $after = @(Get-SzaPassAdbServerIds) -join ', '
        $line = "  run-spec-queue: {0} adb server at pass end: pid {1}" -f $Ticket, $(if ($after) { $after } else { 'none found' })
        if ($before -ne $after) {
            Write-Host ("{0} - CHANGED during the pass (was {1})" -f $line, $(if ($before) { $before } else { 'none found' })) -ForegroundColor Yellow
        } else {
            Write-Host $line -ForegroundColor DarkGray
        }
    } catch {
        Write-Host ("  run-spec-queue: {0} the adb server was not read at pass end - {1}" -f $Ticket, $_.Exception.Message) -ForegroundColor DarkYellow
    }
}

function New-SzaPassJob {
    <#
    .SYNOPSIS
        An empty job with its limits set; $null where there is no job to give.
    .DESCRIPTION
        Made before the child is started: the first call compiles the interop type, which takes longer than a
        short-lived child lives.
    #>
    param([uint64]$MemoryCapBytes = (Get-SzaPassMemoryCapBytes))
    if (-not $IsWindows) { return $null }
    Initialize-SzaPassJobType
    $handle = [Sza.PassJob]::Create()
    try { [Sza.PassJob]::SetLimits($handle, $MemoryCapBytes, $true) }
    catch {
        [void][Sza.PassJob]::CloseHandle($handle)
        throw
    }
    return [pscustomobject]@{ Handle = $handle; MemoryCapBytes = $MemoryCapBytes; Closed = $false }
}

function Add-SzaPassJobProcess {
    <# Puts $Process into the job; what it starts from now on is born there. #>
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)][System.Diagnostics.Process]$Process)
    [Sza.PassJob]::Assign($Job.Handle, $Process.Handle)
}

function Get-SzaPassMemberIds {
    param([Parameter(Mandatory)]$Job)
    return @([Sza.PassJob]::Members($Job.Handle) | Where-Object { $_ -ne $PID })
}

function Get-SzaPassMembers {
    <# The job's live processes, each with its kind and, for a daemon group, the pid of the daemon that heads it. #>
    param([Parameter(Mandatory)]$Job)
    $ids = @(Get-SzaPassMemberIds -Job $Job)
    if ($ids.Count -eq 0) { return @() }
    $byId = @{}
    foreach ($r in @(Get-SzaFileDoProcesses -Details)) {
        if ($ids -contains [int]$r.ProcessId) { $byId[[int]$r.ProcessId] = $r }
    }
    return @(foreach ($id in $byId.Keys) {
            $record = $byId[$id]
            $shared = $false
            $root = 0
            $seen = @{}
            $walk = $record
            while ($null -ne $walk -and -not $seen.ContainsKey([int]$walk.ProcessId)) {
                $seen[[int]$walk.ProcessId] = $true
                if ([string]$walk.Name -match $script:SzaPassSharedName -or [string]$walk.CommandLine -match $script:SzaPassSharedCommand) { $shared = $true }
                if ([string]$walk.CommandLine -match $script:SzaPassDaemonCommand) { $root = [int]$walk.ProcessId }
                $walk = $byId[[int]$walk.ParentProcessId]
            }
            [pscustomobject]@{
                ProcessId = [int]$id
                Name      = [string]$record.Name
                Kind      = if ($shared) { 'shared' } elseif ($root) { 'build-daemon' } else { 'leftover' }
                Root      = $root
            }
        })
}

function Get-SzaPassProcessFigure {
    <# Resident memory and CPU time of one live process; zeros for one that is gone or closed to us. #>
    param([Parameter(Mandatory)][int]$ProcessId)
    try {
        if (Test-SzaFunction Get-SzaFileDoProcesses) {
            $rec = @(Get-SzaFileDoProcesses -ProcessId $ProcessId -Details) | Select-Object -First 1
            if ($null -eq $rec) { return @{ Bytes = 0L; Seconds = 0.0 } }
            $bytes = if ($null -ne $rec.WorkingSetBytes) { [long]$rec.WorkingSetBytes } else { 0L }
            $secs = if ($null -ne $rec.CPU) { [double]$rec.CPU } else { 0.0 }
            return @{ Bytes = $bytes; Seconds = $secs }
        }
        $p = [System.Diagnostics.Process]::GetProcessById($ProcessId)
        return @{ Bytes = [long]$p.WorkingSet64; Seconds = $p.TotalProcessorTime.TotalSeconds }
    } catch {
        return @{ Bytes = 0L; Seconds = 0.0 }
    }
}

function Stop-SzaPassMember {
    param([Parameter(Mandatory)]$Member)
    # Not the tree: a shared process may be a child of a leftover, and every member is judged by itself.
    try {
        $r = Stop-SzaFileDoProcess -ProcessId $Member.ProcessId -Name $Member.Name -Force
        if ($r.Ok) { return 'stopped' }
        if ($r.Refused) { return 'failed' }
    } catch { }
    if (@(Get-SzaFileDoProcesses -ProcessId $Member.ProcessId).Count -eq 0) { return 'stopped' }
    return 'failed'
}

function Invoke-SzaPassSweep {
    <#
    .SYNOPSIS
        Judges what is still in the job, stops it in mode 'stop', and returns one row per process.
    .PARAMETER GraceSeconds
        How long processes that are already on their way out get to leave before they are judged.
    .PARAMETER IdleSeconds
        Length of the CPU sample that tells an idle build daemon from a busy one.
    #>
    param(
        [Parameter(Mandatory)]$Job,
        [ValidateSet('stop', 'report')][string]$Mode = 'stop',
        [int]$GraceSeconds = 5,
        [double]$IdleSeconds = 2,
        [double]$BusyCpuSeconds = 0.3
    )
    $deadline = [DateTime]::UtcNow.AddSeconds($GraceSeconds)
    while (@(Get-SzaPassMemberIds -Job $Job).Count -gt 0 -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 250 }

    $rows = [System.Collections.Generic.List[object]]::new()
    $done = @{}
    $add = {
        param($member, $bytes, $action)
        $done[$member.ProcessId] = $true
        $rows.Add([pscustomobject]@{ ProcessId = $member.ProcessId; Name = $member.Name; Kind = $member.Kind; MB = [int]($bytes / 1MB); Action = $action })
    }

    # Leftovers first: a build a leftover client still runs is cancelled by stopping the client, and its daemon
    # is idle by the time it is sampled. A second look catches what was started while the first ran.
    foreach ($look in 1, 2) {
        foreach ($m in @(Get-SzaPassMembers -Job $Job | Where-Object { $_.Kind -eq 'leftover' -and -not $done[$_.ProcessId] })) {
            $bytes = (Get-SzaPassProcessFigure -ProcessId $m.ProcessId).Bytes
            & $add $m $bytes $(if ($Mode -eq 'stop') { Stop-SzaPassMember -Member $m } else { 'reported' })
        }
        if ($Mode -ne 'stop') { break }
    }

    $members = @(Get-SzaPassMembers -Job $Job | Where-Object { -not $done[$_.ProcessId] })
    foreach ($group in @($members | Where-Object Kind -EQ 'build-daemon' | Group-Object Root)) {
        $before = 0.0
        foreach ($m in $group.Group) { $before += (Get-SzaPassProcessFigure -ProcessId $m.ProcessId).Seconds }
        $idleMs = [int]($IdleSeconds * 1000)
        if ($idleMs -ge 1000) { Wait-SzaFileDoDuration -Duration "${idleMs}ms" }
        elseif ($idleMs -gt 0) { Start-Sleep -Milliseconds $idleMs }
        $after = 0.0
        $bytesById = @{}
        foreach ($m in $group.Group) {
            $figure = Get-SzaPassProcessFigure -ProcessId $m.ProcessId
            $after += $figure.Seconds
            $bytesById[$m.ProcessId] = $figure.Bytes
        }
        $busy = ($after - $before) -ge $BusyCpuSeconds
        foreach ($m in $group.Group) {
            $action = if ($busy) { 'busy' } elseif ($Mode -eq 'stop') { Stop-SzaPassMember -Member $m } else { 'reported' }
            & $add $m $bytesById[$m.ProcessId] $action
        }
    }
    foreach ($m in @($members | Where-Object Kind -EQ 'shared')) {
        & $add $m (Get-SzaPassProcessFigure -ProcessId $m.ProcessId).Bytes 'kept'
    }
    return @($rows)
}

function Close-SzaPassJob {
    <# Lets go of the job without taking its processes down: kill-on-close is for a runner that never gets here. #>
    param([Parameter(Mandatory)]$Job)
    if ($Job.Closed) { return }
    [Sza.PassJob]::SetLimits($Job.Handle, $Job.MemoryCapBytes, $false)
    [void][Sza.PassJob]::CloseHandle($Job.Handle)
    $Job.Closed = $true
}

function Complete-SzaPassJob {
    <#
    .SYNOPSIS
        The end of a pass: sweep, say what was found, let the job go. Never throws.
    #>
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)][string]$Ticket)
    try {
        $mode = Get-SzaPassSetting -Name 'SZA_PASS_SWEEP'
        if ($mode -ne 'off') {
            $rows = @(Invoke-SzaPassSweep -Job $Job -Mode $(if ($mode -eq 'report') { 'report' } else { 'stop' }))
            if ($rows.Count -gt 0) {
                Write-Host ("  run-spec-queue: {0} left {1} process(es) running:" -f $Ticket, $rows.Count) -ForegroundColor DarkYellow
                foreach ($row in ($rows | Sort-Object MB -Descending)) {
                    Write-Host ("    {0,-8} {1} pid {2}, {3} MB ({4})" -f $row.Action, $row.Name, $row.ProcessId, $row.MB, $row.Kind) -ForegroundColor DarkYellow
                }
            }
        }
        $peak = [Sza.PassJob]::PeakProcessBytes($Job.Handle)
        if ($Job.MemoryCapBytes -gt 0 -and $peak -ge 0.95 * $Job.MemoryCapBytes) {
            Write-Host ("  run-spec-queue: {0} a process of this pass reached the memory cap of {1:N1} GB" -f $Ticket, ($Job.MemoryCapBytes / 1GB)) -ForegroundColor Red
        }
    } catch {
        Write-Host ("  run-spec-queue: {0} processes of the pass were not swept - {1}" -f $Ticket, $_.Exception.Message) -ForegroundColor DarkYellow
    } finally {
        try { Close-SzaPassJob -Job $Job }
        catch { Write-Host ("  run-spec-queue: {0} the pass job was not released - {1}" -f $Ticket, $_.Exception.Message) -ForegroundColor DarkYellow }
    }
}
