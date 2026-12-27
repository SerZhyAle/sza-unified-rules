<#
.SYNOPSIS
    Process query/start/stop/running, env names, program/service lookup, wait, and VM helpers (lazy-loaded by filedo-cli.ps1).
#>

function Test-SzaFileDoProcessRunning {
    # Moved back onto `filedo query processes` (CANONR-0751 withdraws CANONR-0738's speed gate), with
    # Get-Process as the fallback. Builds declaring `process stop --wait` accept bare image names (FILEDO-1131);
    # older builds keep the `.exe` suffix.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $short = $Name -replace '\.exe$', ''
        if (Test-SzaFileDoCliOperation 'query processes') {
            $acceptsBare = Test-SzaFileDoCliOption -Operation 'process stop' -Option '--wait'
            $queryName = if ($acceptsBare -or ($Name -match '\.exe$')) { $Name } else { "$Name.exe" }
            $res = $null
            if (Test-SzaFileDoMcpReady) {
                $res = Invoke-SzaFileDoMcpProcesses -Name $queryName
                if ($null -ne $res) { $reason = [string]$res.Via }
            }
            if ($null -eq $res) {
                $res = Invoke-SzaFileDoJson -Operation 'query processes' -Arguments @('query', 'processes', '--name', $queryName) -AllowExitCodes @(0) -NoStat
            }
            if ($res.Available -and $res.Ok -and $null -ne $res.Json -and $res.Json.PSObject.Properties['data'] -and $null -ne $res.Json.data -and $res.Json.data.PSObject.Properties['processes']) {
                $way = 'filedo'
                $exitCode = $res.ExitCode
                return (@($res.Json.data.processes).Count -gt 0)
            }
            $exitCode = $res.ExitCode
            $reason = if (-not $res.Available) { Get-SzaFileDoFallbackReason 'op-missing' } else { 'filedo-failed' }
        } else {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        }
        $nativeOk = [bool](Get-Process -Name $short -ErrorAction SilentlyContinue | Select-Object -First 1)
        $exitCode = 0
        return $nativeOk
    } catch {
        $exitCode = 1
        if (-not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'process-running' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'query processes'
    }
}

function Find-SzaFileDoProgram {
    # The full path of the program a typed name runs, or $null: `filedo query path <name>`, else Get-Command.
    # FileDO tries the PATHEXT extensions only, so a file with no extension is never its answer (CANONR-0817).
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        if (Test-SzaFileDoCliOperation 'query path') {
            $res = Invoke-SzaFileDoJson -Operation 'query path' -Arguments @('query', 'path', $Name) -NoStat
            $data = if ($res.Ok -and $res.Json.PSObject.Properties['data']) { $res.Json.data } else { $null }
            # An answer about the whole search path, not about the asked program, is not used.
            if ($data -and $data.PSObject.Properties['name'] -and [string]$data.name -ieq $Name -and $data.PSObject.Properties['matches']) {
                $way = 'filedo'
                $exitCode = $res.ExitCode
                foreach ($m in @($data.matches)) {
                    if ($m -and $m.wins) { return [IO.Path]::GetFullPath([string]$m.path) }
                }
                return $null
            }
            $reason = 'filedo-failed'
        } else {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        }
        $cmd = Get-Command -Name $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmd) { return $cmd.Source }
        return $null
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'find-program' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'query path'
    }
}

function Test-SzaFileDoService {
    # Whether the internal FileDO service runs. FILEDO_CLI_NO_SERVICE=1 answers no, which sends every step that
    # asks here to its native way.
    if ($env:FILEDO_CLI_NO_SERVICE -eq '1') { return $false }
    try {
        if (-not ('System.ServiceProcess.ServiceController' -as [type])) { Add-Type -AssemblyName System.ServiceProcess }
        return ([System.ServiceProcess.ServiceController]::new('filedoserv').Status -eq 'Running')
    } catch {
        return $false
    }
}

function Wait-SzaFileDoPid {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$ProcessId,
        [string]$Timeout = '10s'
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        # Exit 11 is 'target-missing': the process was gone before the wait began, so the wait is satisfied.
        $res = Invoke-SzaFileDoJson -Operation 'wait' -Arguments @('wait', '--pid', [string]$ProcessId, '--timeout', $Timeout) -AllowExitCodes @(0, 2, 11) -NoStat
        if ($res.Available) {
            $way = 'filedo'
            $exitCode = $res.ExitCode
            return ($res.ExitCode -eq 0 -or $res.ExitCode -eq 11)
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        try {
            $p = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
            if (-not $p) { return $true }
            $ms = 10000
            if ($Timeout -match '^(\d+)s$') { $ms = [int]$Matches[1] * 1000 }
            elseif ($Timeout -match '^(\d+)ms$') { $ms = [int]$Matches[1] }
            return $p.WaitForExit($ms)
        } catch {
            return $true
        }
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'wait-pid' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'wait'
    }
}

function Wait-SzaFileDoPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidateSet('exists', 'absent', 'stable', 'unlocked')][string]$Condition,
        [string]$Timeout = '10s'
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $res = Invoke-SzaFileDoJson -Operation 'wait' -Arguments @('wait', $full, "--$Condition", '--timeout', $Timeout) -AllowExitCodes @(0, 2) -NoStat
        if ($res.Available) {
            $way = 'filedo'
            $exitCode = $res.ExitCode
            return ($res.ExitCode -eq 0)
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        $ms = 10000
        if ($Timeout -match '^(\d+)s$') { $ms = [int]$Matches[1] * 1000 }
        elseif ($Timeout -match '^(\d+)ms$') { $ms = [int]$Matches[1] }
        $deadline = [datetime]::UtcNow.AddMilliseconds($ms)
        while ([datetime]::UtcNow -lt $deadline) {
            $exists = Test-Path -LiteralPath $full
            if ($Condition -eq 'exists' -and $exists) { return $true }
            if ($Condition -eq 'absent' -and -not $exists) { return $true }
            Start-Sleep -Milliseconds 100
        }
        return $false
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'wait-path' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'wait'
    }
}

function New-SzaFileDoProcessRecord {
    param(
        [int]$ProcessId,
        [int]$ParentProcessId = 0,
        [string]$Name = '',
        [string]$Path = '',
        [string]$CommandLine = '',
        $CPU = $null,
        $StartedAtUtc = $null,
        [bool]$ExactStartTime = $false,
        $StartTicks = $null,
        $HandleCount = $null,
        $ThreadCount = $null,
        $PrivateBytes = $null,
        $WorkingSetBytes = $null
    )
    return [pscustomobject]@{
        ProcessId       = $ProcessId
        ParentProcessId = $ParentProcessId
        Name            = $Name
        Path            = $Path
        CommandLine     = $CommandLine
        CPU             = $CPU
        StartedAtUtc    = $StartedAtUtc
        ExactStartTime  = $ExactStartTime
        StartTicks      = $StartTicks
        HandleCount     = $HandleCount
        ThreadCount     = $ThreadCount
        PrivateBytes    = $PrivateBytes
        WorkingSetBytes = $WorkingSetBytes
    }
}

function Get-SzaFileDoProcesses {
    <#
    .SYNOPSIS
        Running process records via `filedo query processes` (fallback: Get-Process / Get-CimInstance).
    .DESCRIPTION
        Exposes `StartTicks`, `HandleCount`, `ThreadCount`, and `PrivateBytes` when present. When FileDO
        emits `startTicks`, `StartedAtUtc` is exact and `ExactStartTime` is `$true`.
        Builds declaring `process stop --wait` accept bare image names without `.exe` (FILEDO-1131);
        older builds keep the `.exe` suffix.
        -Name may hold `*` and `?`. An older FileDO answers such a name with exit 0 and no processes, so it
        gets the name only when its command list has `wait --name`, which is newer than the wildcard fix
        (FILEDO-1232); otherwise every process is listed and filtered here.
    #>
    [CmdletBinding()]
    param(
        [int]$ProcessId = 0,
        [string]$Name = '',
        [switch]$Details
    )
    $statStep = if ($Details) { 'query-processes-details' } else { 'query-processes' }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        if (Test-SzaFileDoCliOperation 'query processes') {
            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('query')
            [void]$argsList.Add('processes')
            if ($ProcessId -gt 0) {
                [void]$argsList.Add('--pid')
                [void]$argsList.Add([string]$ProcessId)
            }
            $filterHere = ''
            if ($Name) {
                $acceptsBare = Test-SzaFileDoCliOption -Operation 'process stop' -Option '--wait'
                $queryName = if ($acceptsBare -or ($Name -match '\.exe$')) { $Name } else { "$Name.exe" }
                if ($Name -match '[*?]' -and -not (Test-SzaFileDoCliOption -Operation 'wait' -Option '--name')) {
                    $filterHere = $queryName
                } else {
                    [void]$argsList.Add('--name')
                    [void]$argsList.Add($queryName)
                }
            }
            if ($Details) { [void]$argsList.Add('--details') }
            $res = $null
            if (Test-SzaFileDoMcpReady) {
                $mcpName = if ($Name -and -not $filterHere) { $queryName } else { '' }
                $res = Invoke-SzaFileDoMcpProcesses -ProcessId $ProcessId -Name $mcpName -Details:$Details
                if ($null -ne $res) { $reason = [string]$res.Via }
            }
            if ($null -eq $res) {
                $res = Invoke-SzaFileDoJson -Operation 'query processes' -Arguments $argsList.ToArray() -AllowExitCodes @(0) -NoStat
            }
            if ($res.Available -and $res.Ok -and $null -ne $res.Json -and $res.Json.PSObject.Properties['data'] -and $null -ne $res.Json.data -and $res.Json.data.PSObject.Properties['processes']) {
                $way = 'filedo'
                $exitCode = $res.ExitCode
                $items = [System.Collections.Generic.List[object]]::new()
                foreach ($p in @($res.Json.data.processes)) {
                    if ($null -eq $p) { continue }
                    $props = $p.PSObject.Properties
                    $pidVal = if ($props['pid'] -and $null -ne $p.pid) { [int]$p.pid } else { 0 }
                    $parentVal = if ($props['parentPid'] -and $null -ne $p.parentPid) { [int]$p.parentPid } else { 0 }
                    $nameVal = if ($props['name'] -and $null -ne $p.name) { [string]$p.name } else { '' }
                    if ($filterHere -and $nameVal -notlike $filterHere) { continue }
                    $pathVal = if ($props['path'] -and $null -ne $p.path) { [string]$p.path } else { '' }
                    $cmdVal = if ($props['commandLine'] -and $null -ne $p.commandLine) { [string]$p.commandLine } else { '' }
                    $cpuVal = if ($props['cpuSeconds'] -and $null -ne $p.cpuSeconds) { [double]$p.cpuSeconds } else { $null }
                    $startTicksVal = if ($props['startTicks'] -and $null -ne $p.startTicks -and [long]$p.startTicks -gt 0) { [long]$p.startTicks } else { $null }
                    $startedRaw = if ($props['startedAt']) { $p.startedAt } else { $null }
                    $startedUtc = if ($null -ne $startTicksVal) { [DateTime]::new($startTicksVal, [DateTimeKind]::Utc) } else { ConvertFrom-SzaFileDoIsoUtc $startedRaw }
                    $exactStart = ($null -ne $startTicksVal)
                    $handleVal = if ($props['handleCount'] -and $null -ne $p.handleCount) { [int]$p.handleCount } else { $null }
                    $threadVal = if ($props['threadCount'] -and $null -ne $p.threadCount) { [int]$p.threadCount } else { $null }
                    $privVal = if ($props['privateBytes'] -and $null -ne $p.privateBytes) { [long]$p.privateBytes } else { $null }
                    $wsVal = if ($props['workingSetBytes'] -and $null -ne $p.workingSetBytes) { [long]$p.workingSetBytes } else { $null }
                    [void]$items.Add((New-SzaFileDoProcessRecord -ProcessId $pidVal -ParentProcessId $parentVal -Name $nameVal -Path $pathVal -CommandLine $cmdVal -CPU $cpuVal -StartedAtUtc $startedUtc -ExactStartTime $exactStart -StartTicks $startTicksVal -HandleCount $handleVal -ThreadCount $threadVal -PrivateBytes $privVal -WorkingSetBytes $wsVal))
                }
                return $items.ToArray()
            }
            $exitCode = $res.ExitCode
            $reason = if (-not $res.Available) { Get-SzaFileDoFallbackReason 'op-missing' } else { 'filedo-failed' }
        } else {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        }

        $items = [System.Collections.Generic.List[object]]::new()
        if ($ProcessId -gt 0) {
            $gp = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
            if ($null -eq $gp) { $exitCode = 0; return @() }
            $startedUtc = $null; $exact = $false; $startTicksVal = $null; $parentVal = 0; $pathVal = ''; $cmdVal = ''; $cpuVal = $null
            $handleVal = $null; $threadVal = $null; $privVal = $null; $wsVal = $null
            try { $startedUtc = $gp.StartTime.ToUniversalTime(); $startTicksVal = $startedUtc.Ticks; $exact = $true } catch { $startedUtc = $null }
            try { if ($gp.Path) { $pathVal = [string]$gp.Path } } catch { }
            try { if ($gp.PSObject.Properties['Parent'] -and $gp.Parent) { $parentVal = [int]$gp.Parent.Id } } catch { }
            try { if ($null -ne $gp.CPU) { $cpuVal = [double]$gp.CPU } } catch { }
            try { $handleVal = [int]$gp.HandleCount } catch { }
            try { $threadVal = [int]$gp.Threads.Count } catch { }
            try { $privVal = [long]$gp.PrivateMemorySize64 } catch { }
            try { $wsVal = [long]$gp.WorkingSet64 } catch { }
            if ($null -eq $startedUtc -or $Details) {
                try {
                    $cim = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$ProcessId" -Property CreationDate, ParentProcessId, CommandLine, ExecutablePath, HandleCount, ThreadCount, PrivatePageCount, WorkingSetSize -ErrorAction Stop
                    if ($null -eq $cim) { $exitCode = 0; return @() }
                    if ($null -eq $startedUtc -and $null -ne $cim.CreationDate) { $startedUtc = ([datetime]$cim.CreationDate).ToUniversalTime() }
                    if ($parentVal -eq 0 -and $null -ne $cim.ParentProcessId) { $parentVal = [int]$cim.ParentProcessId }
                    if (-not $pathVal -and $null -ne $cim.ExecutablePath) { $pathVal = [string]$cim.ExecutablePath }
                    if ($null -ne $cim.CommandLine) { $cmdVal = [string]$cim.CommandLine }
                    if ($null -eq $handleVal -and $null -ne $cim.HandleCount) { $handleVal = [int]$cim.HandleCount }
                    if ($null -eq $threadVal -and $null -ne $cim.ThreadCount) { $threadVal = [int]$cim.ThreadCount }
                    if ($null -eq $privVal -and $null -ne $cim.PrivatePageCount) { $privVal = [long]$cim.PrivatePageCount }
                    if ($null -eq $wsVal -and $null -ne $cim.WorkingSetSize) { $wsVal = [long]$cim.WorkingSetSize }
                } catch { }
            }
            [void]$items.Add((New-SzaFileDoProcessRecord -ProcessId ([int]$gp.Id) -ParentProcessId $parentVal -Name ([string]($gp.ProcessName + '.exe')) -Path $pathVal -CommandLine $cmdVal -CPU $cpuVal -StartedAtUtc $startedUtc -ExactStartTime $exact -StartTicks $startTicksVal -HandleCount $handleVal -ThreadCount $threadVal -PrivateBytes $privVal -WorkingSetBytes $wsVal))
            $exitCode = 0
            return $items.ToArray()
        }

        if ($Details) {
            $exeFilter = if ($Name) { if ($Name -match '\.exe$') { $Name } else { "$Name.exe" } } else { '' }
            foreach ($c in @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, ExecutablePath, CommandLine, KernelModeTime, UserModeTime, CreationDate, HandleCount, ThreadCount, PrivatePageCount, WorkingSetSize -ErrorAction Stop)) {
                if ($exeFilter -and [string]$c.Name -notlike $exeFilter) { continue }
                $cpuVal = if ($null -ne $c.KernelModeTime -and $null -ne $c.UserModeTime) { ([double]$c.KernelModeTime + [double]$c.UserModeTime) / 10000000.0 } else { $null }
                $startedUtc = if ($null -ne $c.CreationDate) { ([datetime]$c.CreationDate).ToUniversalTime() } else { $null }
                $handleVal = if ($null -ne $c.HandleCount) { [int]$c.HandleCount } else { $null }
                $threadVal = if ($null -ne $c.ThreadCount) { [int]$c.ThreadCount } else { $null }
                $privVal = if ($null -ne $c.PrivatePageCount) { [long]$c.PrivatePageCount } else { $null }
                $wsVal = if ($null -ne $c.WorkingSetSize) { [long]$c.WorkingSetSize } else { $null }
                [void]$items.Add((New-SzaFileDoProcessRecord -ProcessId ([int]$c.ProcessId) -ParentProcessId ([int]$c.ParentProcessId) -Name ([string]$c.Name) -Path ([string]$c.ExecutablePath) -CommandLine ([string]$c.CommandLine) -CPU $cpuVal -StartedAtUtc $startedUtc -HandleCount $handleVal -ThreadCount $threadVal -PrivateBytes $privVal -WorkingSetBytes $wsVal))
            }
            $exitCode = 0
            return $items.ToArray()
        }

        $gpList = if ($Name) { @(Get-Process -Name ($Name -replace '\.exe$', '') -ErrorAction SilentlyContinue) } else { @(Get-Process -ErrorAction SilentlyContinue) }
        foreach ($gp in $gpList) {
            $startedUtc = $null; $exact = $false; $startTicksVal = $null; $parentVal = 0; $pathVal = ''; $cpuVal = $null
            $handleVal = $null; $threadVal = $null; $privVal = $null; $wsVal = $null
            try { $startedUtc = $gp.StartTime.ToUniversalTime(); $startTicksVal = $startedUtc.Ticks; $exact = $true } catch { }
            try { if ($gp.Path) { $pathVal = [string]$gp.Path } } catch { }
            try { if ($gp.PSObject.Properties['Parent'] -and $gp.Parent) { $parentVal = [int]$gp.Parent.Id } } catch { }
            try { if ($null -ne $gp.CPU) { $cpuVal = [double]$gp.CPU } } catch { }
            try { $handleVal = [int]$gp.HandleCount } catch { }
            try { $threadVal = [int]$gp.Threads.Count } catch { }
            try { $privVal = [long]$gp.PrivateMemorySize64 } catch { }
            try { $wsVal = [long]$gp.WorkingSet64 } catch { }
            [void]$items.Add((New-SzaFileDoProcessRecord -ProcessId ([int]$gp.Id) -ParentProcessId $parentVal -Name ([string]($gp.ProcessName + '.exe')) -Path $pathVal -CPU $cpuVal -StartedAtUtc $startedUtc -ExactStartTime $exact -StartTicks $startTicksVal -HandleCount $handleVal -ThreadCount $threadVal -PrivateBytes $privVal -WorkingSetBytes $wsVal))
        }
        $exitCode = 0
        return $items.ToArray()
    } catch {
        $exitCode = 1
        if (-not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step $statStep -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'query processes'
    }
}

function Get-SzaFileDoProcessStart {
    <#
    .SYNOPSIS
        Start time of one running process: $null when it is not running, else LocalTicks and Utc.
    .DESCRIPTION
        LocalTicks has the shape of (Get-Process).StartTime.Ticks, which lock and lease files store; FileDO
        `startTicks` is UTC and is converted here. LocalTicks 0 with Utc $null = running, start time unreadable.
        The own process is asked once: its start time cannot change.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][int]$ProcessId)
    # Global, not $script: - in a dot-sourced library that is the caller's script, where a child script has no
    # such variable and strict mode throws.
    if ($ProcessId -eq $PID) {
        $own = Get-Variable -Name SzaFileDoCliOwnStart -Scope Global -ValueOnly -ErrorAction Ignore
        if ($own) { return $own }
    }
    $records = @(Get-SzaFileDoProcesses -ProcessId $ProcessId -Details)
    if ($records.Count -eq 0) { return $null }
    $utc = $null
    $ticks = [long]0
    if ($null -ne $records[0].StartTicks) {
        $utc = [DateTime]::new([long]$records[0].StartTicks, [DateTimeKind]::Utc)
        $ticks = $utc.ToLocalTime().Ticks
    }
    $start = [pscustomobject]@{ LocalTicks = $ticks; Utc = $utc }
    if ($ProcessId -eq $PID -and $ticks -gt 0) { $global:SzaFileDoCliOwnStart = $start }
    return $start
}

function Get-SzaFileDoEnvNames {
    <#
    .SYNOPSIS
        Environment variable names for the requested scope via `filedo query env` (values are never returned).
    #>
    [CmdletBinding()]
    param(
        [ValidateSet('process', 'user', 'machine')][string]$Scope = 'process'
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        if (Test-SzaFileDoCliOperation 'query env') {
            $res = Invoke-SzaFileDoJson -Operation 'query env' -Arguments @('query', 'env', '--scope', $Scope) -AllowExitCodes @(0) -NoStat
            if ($res.Available -and $res.Ok -and $null -ne $res.Json -and $res.Json.PSObject.Properties['data'] -and $null -ne $res.Json.data -and $res.Json.data.PSObject.Properties['variables']) {
                $way = 'filedo'
                $exitCode = $res.ExitCode
                return @($res.Json.data.variables | ForEach-Object { [string]$_.name })
            }
            $exitCode = $res.ExitCode
            $reason = if (-not $res.Available) { Get-SzaFileDoFallbackReason 'op-missing' } else { 'filedo-failed' }
        } else {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        }
        $target = switch ($Scope) {
            'user' { 'User' }
            'machine' { 'Machine' }
            default { 'Process' }
        }
        $exitCode = 0
        return @([Environment]::GetEnvironmentVariables($target).Keys | ForEach-Object { [string]$_ })
    } catch {
        $exitCode = 1
        if (-not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'query-env' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'query env'
    }
}

function ConvertTo-SzaFileDoDurationMs {
    param([Parameter(Mandatory)][string]$Duration)
    $t = $Duration.Trim()
    $inv = [Globalization.CultureInfo]::InvariantCulture
    if ($t -match '^(\d+(?:\.\d+)?)ms$') { return [Math]::Max(0, [int][Math]::Round([double]::Parse($Matches[1], $inv))) }
    if ($t -match '^(\d+(?:\.\d+)?)s$') { return [Math]::Max(0, [int][Math]::Round([double]::Parse($Matches[1], $inv) * 1000.0)) }
    if ($t -match '^(\d+(?:\.\d+)?)m$') { return [Math]::Max(0, [int][Math]::Round([double]::Parse($Matches[1], $inv) * 60000.0)) }
    if ($t -match '^(\d+(?:\.\d+)?)h$') { return [Math]::Max(0, [int][Math]::Round([double]::Parse($Matches[1], $inv) * 3600000.0)) }
    throw [ArgumentException]::new("Unsupported duration format '$Duration' (expected <n>ms, <n>s, <n>m, or <n>h).")
}

function Wait-SzaFileDoDuration {
    <#
    .SYNOPSIS
        Waits for -Duration via `filedo wait --for`, falling back to Start-Sleep.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Duration)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        if (Test-SzaFileDoCliOption -Operation 'wait' -Option '--for') {
            $res = Invoke-SzaFileDoJson -Operation 'wait' -Arguments @('wait', '--for', $Duration) -AllowExitCodes @(0) -NoStat
            if ($res.Available -and $res.Ok) {
                $way = 'filedo'
                $exitCode = $res.ExitCode
                return
            }
            $reason = if (-not $res.Available) { Get-SzaFileDoFallbackReason 'op-missing' } else { 'filedo-failed' }
        } else {
            $reason = if (Test-SzaFileDoCliOperation 'wait') { 'option-missing' } else { Get-SzaFileDoFallbackReason 'op-missing' }
        }
        $ms = ConvertTo-SzaFileDoDurationMs -Duration $Duration
        if ($ms -gt 0) { Start-Sleep -Milliseconds $ms }
        $exitCode = 0
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'wait-for' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'wait'
    }
}

function Stop-SzaFileDoProcess {
    <#
    .SYNOPSIS
        Stops a process via `filedo process stop --pid/--name --tree --force --wait`, falling back to
        taskkill/Stop-Process when FileDO is unavailable or lacks `process stop`.
    .DESCRIPTION
        FileDO requires `--name` or `--started` alongside `--pid` to guard against PID reuse. When only
        -ProcessId is supplied, the image name is looked up first; an already-gone process returns
        `AlreadyGone = $true` with `ExitCode = 11`. Any answer from FileDO (including exit 12 refusals
        with status `refused` / reason `name-mismatch` or `start-time-mismatch`, and legacy exit 1
        refusals or identity mismatches) is never bypassed via native kill. When FileDO is unavailable,
        the native path verifies `-Name` and/or `-Started` before stopping the process.
    #>
    [CmdletBinding()]
    param(
        [int]$ProcessId = 0,
        [string]$Name = '',
        [string]$Started = '',
        [switch]$Tree,
        [switch]$Force,
        [string]$Wait = '',
        [switch]$DryRun
    )
    if ($ProcessId -le 0 -and [string]::IsNullOrWhiteSpace($Name)) {
        throw [ArgumentException]::new('Stop-SzaFileDoProcess requires -ProcessId or -Name.')
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $targetName = $Name
        if ($ProcessId -gt 0 -and [string]::IsNullOrWhiteSpace($targetName) -and [string]::IsNullOrWhiteSpace($Started)) {
            $fdRecs = @(Get-SzaFileDoProcesses -ProcessId $ProcessId)
            if ($fdRecs.Count -eq 0) {
                $exitCode = 11
                $reason = 'already-gone'
                return [pscustomobject]@{ Ok = $true; AlreadyGone = $true; Refused = $false; ExitCode = 11; Data = $null }
            }
            $targetName = [string]$fdRecs[0].Name
        }
        $canWait = ([string]::IsNullOrWhiteSpace($Wait) -or (Test-SzaFileDoCliOption -Operation 'process stop' -Option '--wait'))
        if ((Test-SzaFileDoCliOperation 'process stop') -and $canWait) {
            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('process')
            [void]$argsList.Add('stop')
            if ($ProcessId -gt 0) {
                [void]$argsList.Add('--pid')
                [void]$argsList.Add([string]$ProcessId)
            }
            if (-not [string]::IsNullOrWhiteSpace($targetName)) {
                [void]$argsList.Add('--name')
                [void]$argsList.Add($targetName)
            }
            if (-not [string]::IsNullOrWhiteSpace($Started)) {
                [void]$argsList.Add('--started')
                [void]$argsList.Add($Started)
            }
            if ($Tree) { [void]$argsList.Add('--tree') }
            if ($Force) { [void]$argsList.Add('--force') }
            if (-not [string]::IsNullOrWhiteSpace($Wait)) {
                [void]$argsList.Add('--wait')
                [void]$argsList.Add($Wait)
            }
            if ($DryRun) { [void]$argsList.Add('--dry-run') }
            $res = Invoke-SzaFileDoJson -Operation 'process stop' -Arguments $argsList.ToArray() -AllowExitCodes @(0, 1, 2, 11, 12) -NoStat
            if ($res.Available) {
                $way = 'filedo'
                $exitCode = $res.ExitCode
                $data = if ($res.Json -and $res.Json.PSObject.Properties['data']) { $res.Json.data } else { $null }
                $hasRefusedRows = ($null -ne $data -and $data.PSObject.Properties['refused'] -and @($data.refused).Count -gt 0)
                $statusText = if ($res.Json -and $res.Json.PSObject.Properties['status']) { [string]$res.Json.status } else { '' }
                $reasonText = if ($res.Json -and $res.Json.PSObject.Properties['reason']) { [string]$res.Json.reason } else { '' }
                $msgText = if ($res.Json -and $res.Json.PSObject.Properties['message']) { [string]$res.Json.message } else { '' }
                $isRefused = ($res.ExitCode -eq 12) -or ($res.ExitCode -eq 1 -and ($hasRefusedRows -or $statusText -ieq 'refused' -or $reasonText -match 'mismatch|refused' -or $msgText -match 'identity mismatch|refused'))
                return [pscustomobject]@{
                    Ok          = ($res.ExitCode -eq 0 -or $res.ExitCode -eq 11)
                    AlreadyGone = ($res.ExitCode -eq 11)
                    Refused     = $isRefused
                    ExitCode    = $res.ExitCode
                    Data        = $data
                }
            }
        }
        $reason = if (Test-SzaFileDoCliOperation 'process stop') { 'option-missing' } else { Get-SzaFileDoFallbackReason 'op-missing' }
        $shortName = if ($targetName) { $targetName -replace '\.exe$', '' } else { '' }
        if ($ProcessId -gt 0) {
            $proc = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
            if ($null -eq $proc) {
                $exitCode = 11
                return [pscustomobject]@{ Ok = $true; AlreadyGone = $true; Refused = $false; ExitCode = 11; Data = $null }
            }
            if ($shortName -and ($proc.ProcessName -ine $shortName)) {
                $exitCode = 12
                $reason = 'name-mismatch'
                return [pscustomobject]@{ Ok = $false; AlreadyGone = $false; Refused = $true; ExitCode = 12; Data = [pscustomobject]@{ reason = 'name-mismatch' } }
            }
            if (-not [string]::IsNullOrWhiteSpace($Started)) {
                $expectedStart = [DateTimeOffset]::MinValue
                $actualStartUtc = $null
                $parsedOk = [DateTimeOffset]::TryParse($Started, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$expectedStart)
                if ($parsedOk) {
                    try { $actualStartUtc = $proc.StartTime.ToUniversalTime() } catch { $actualStartUtc = $null }
                }
                $startMismatch = $true
                if ($parsedOk -and $null -ne $actualStartUtc) {
                    $expTicks = $expectedStart.UtcDateTime.Ticks
                    $actTicks = $actualStartUtc.Ticks
                    if (($expTicks % 10000000L) -eq 0L) {
                        $startMismatch = (($actTicks - ($actTicks % 10000000L)) -ne $expTicks)
                    } else {
                        $startMismatch = ([Math]::Abs($actTicks - $expTicks) -gt 10000L)
                    }
                }
                if ($startMismatch) {
                    $exitCode = 12
                    $reason = 'start-time-mismatch'
                    return [pscustomobject]@{ Ok = $false; AlreadyGone = $false; Refused = $true; ExitCode = 12; Data = [pscustomobject]@{ reason = 'start-time-mismatch' } }
                }
            }
            if ($DryRun) {
                $exitCode = 0
                return [pscustomobject]@{ Ok = $true; AlreadyGone = $false; Refused = $false; ExitCode = 0; Data = $null }
            }
            if ($Tree) {
                $tkArgs = @('/PID', [string]$ProcessId, '/T')
                if ($Force) { $tkArgs += '/F' }
                & taskkill.exe @tkArgs 2>&1 | Out-Null
            } else {
                Stop-Process -Id $ProcessId -Force:$Force -ErrorAction SilentlyContinue
            }
            if (-not [string]::IsNullOrWhiteSpace($Wait)) {
                $ms = ConvertTo-SzaFileDoDurationMs -Duration $Wait
                try {
                    if (-not $proc.HasExited) {
                        if (-not $proc.WaitForExit($ms)) {
                            $exitCode = 2
                            return [pscustomobject]@{ Ok = $false; AlreadyGone = $false; Refused = $false; ExitCode = 2; Data = $null }
                        }
                    }
                } catch { }
            }
            $exitCode = 0
            return [pscustomobject]@{ Ok = $true; AlreadyGone = $false; Refused = $false; ExitCode = 0; Data = $null }
        }
        $procs = @(Get-Process -Name $shortName -ErrorAction SilentlyContinue)
        if ($procs.Count -eq 0) {
            $exitCode = 11
            return [pscustomobject]@{ Ok = $true; AlreadyGone = $true; Refused = $false; ExitCode = 11; Data = $null }
        }
        if ($DryRun) {
            $exitCode = 0
            return [pscustomobject]@{ Ok = $true; AlreadyGone = $false; Refused = $false; ExitCode = 0; Data = $null }
        }
        if ($Tree) {
            $tkName = if ($targetName -match '\.exe$') { $targetName } else { "$targetName.exe" }
            $tkArgs = @('/IM', $tkName, '/T')
            if ($Force) { $tkArgs += '/F' }
            & taskkill.exe @tkArgs 2>&1 | Out-Null
        } else {
            Stop-Process -Name $shortName -Force:$Force -ErrorAction SilentlyContinue
        }
        $exitCode = 0
        return [pscustomobject]@{ Ok = $true; AlreadyGone = $false; Refused = $false; ExitCode = 0; Data = $null }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'process-stop' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'process stop'
    }
}

function Get-SzaFileDoVms {
    <#
    .SYNOPSIS
        Lists Hyper-V guests unelevated via `filedo query vm`, falling back to `Hyper-V\Get-VM` when available.
    #>
    [CmdletBinding()]
    param([string]$Name = '')
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        if (Test-SzaFileDoCliOperation 'query vm') {
            $argsList = @('query', 'vm')
            if (-not [string]::IsNullOrWhiteSpace($Name) -and (Test-SzaFileDoCliOption -Operation 'query vm' -Option '--name')) {
                $argsList += @('--name', $Name)
            }
            $res = Invoke-SzaFileDoJson -Operation 'query vm' -Arguments $argsList -AllowExitCodes @(0) -NoStat
            if ($res.Available -and $res.Ok -and $res.Json -and $res.Json.data -and $res.Json.data.PSObject.Properties['guests']) {
                $way = 'filedo'
                $exitCode = $res.ExitCode
                $out = [System.Collections.Generic.List[object]]::new()
                foreach ($g in @($res.Json.data.guests)) {
                    if ($null -eq $g) { continue }
                    $gp = $g.PSObject.Properties
                    $gName = if ($gp['name']) { [string]$g.name } else { '' }
                    if (-not [string]::IsNullOrWhiteSpace($Name) -and $gName -notlike $Name) { continue }
                    [void]$out.Add([pscustomobject]@{
                        Name           = $gName
                        Id             = if ($gp['id']) { [string]$g.id } else { '' }
                        State          = if ($gp['state']) { [string]$g.state } else { '' }
                        UptimeSeconds  = if ($gp['uptimeSeconds']) { [long]$g.uptimeSeconds } else { 0L }
                        MemoryBytes    = if ($gp['memoryBytes']) { [long]$g.memoryBytes } else { 0L }
                        ProcessorCount = if ($gp['processorCount']) { [int]$g.processorCount } else { 0 }
                        Generation     = if ($gp['generation']) { [int]$g.generation } else { 0 }
                        Addresses      = if ($gp['addresses']) { @($g.addresses) } else { @() }
                        Disks          = if ($gp['disks']) { @($g.disks) } else { @() }
                    })
                }
                return $out.ToArray()
            }
            $reason = if (-not $res.Available) { Get-SzaFileDoFallbackReason 'op-missing' } else { 'filedo-failed' }
        } else {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        }
        $out = [System.Collections.Generic.List[object]]::new()
        try {
            $vmArgs = @{}
            if (-not [string]::IsNullOrWhiteSpace($Name)) { $vmArgs['Name'] = $Name }
            foreach ($vm in @(Hyper-V\Get-VM @vmArgs -ErrorAction Stop)) {
                [void]$out.Add([pscustomobject]@{
                    Name           = [string]$vm.Name
                    Id             = [string]$vm.Id
                    State          = [string]$vm.State
                    UptimeSeconds  = [long]$vm.Uptime.TotalSeconds
                    MemoryBytes    = [long]$vm.MemoryAssigned
                    ProcessorCount = [int]$vm.ProcessorCount
                    Generation     = [int]$vm.Generation
                    Addresses      = @()
                    Disks          = @()
                })
            }
        } catch { }
        $exitCode = 0
        return $out.ToArray()
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'query-vm' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'query vm'
    }
}

function Invoke-SzaFileDoVmAction {
    <#
    .SYNOPSIS
        Runs `filedo vm <start|stop|save|restart|resume> <guest>` when available.
        Returns Handled=$false when FileDO is absent, lacks the verb, or refuses with exit 12 (switch-off/permission)
        so the caller can fall back to elevated Hyper-V.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][ValidateSet('start', 'stop', 'save', 'restart', 'resume')][string]$Action,
        [switch]$Force,
        [string]$Wait = ''
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $op = "vm $Action"
    $step = "vm-$Action"
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $canRun = (Test-SzaFileDoCliOperation $op) -and (-not $Force -or (Test-SzaFileDoCliOption -Operation $op -Option '--force'))
        if (-not $canRun) {
            $reason = if (Test-SzaFileDoCliOperation $op) { 'option-missing' } else { Get-SzaFileDoFallbackReason 'op-missing' }
            return [pscustomobject]@{ Handled = $false; Ok = $false; Reason = $reason; Message = '' }
        }
        $argv = @('vm', $Action, $Name)
        if ($Force) { $argv += '--force' }
        if (-not [string]::IsNullOrWhiteSpace($Wait) -and (Test-SzaFileDoCliOption -Operation $op -Option '--wait')) {
            $argv += @('--wait', $Wait)
        }
        # FileDO 2612260100 declares `nohist` on `vm *` in `commands --json`, yet rejects it with exit 10.
        $res = Invoke-SzaFileDoJson -Operation $op -Arguments $argv -AllowExitCodes @(0, 12) -NoStat -SkipNoHist
        $exitCode = $res.ExitCode
        $jsonReason = ''
        $jsonMsg = ''
        if ($null -ne $res.Json) {
            if ($res.Json.PSObject.Properties['reason'] -and $res.Json.reason) { $jsonReason = [string]$res.Json.reason }
            if ($res.Json.PSObject.Properties['message'] -and $res.Json.message) { $jsonMsg = [string]$res.Json.message }
        }
        if ($res.Available -and $res.Ok -and $res.ExitCode -eq 0) {
            $way = 'filedo'
            return [pscustomobject]@{ Handled = $true; Ok = $true; Reason = ''; Message = '' }
        }
        if ($res.Available -and $res.ExitCode -eq 12) {
            $way = 'fallback'
            $reason = if ($jsonReason) { $jsonReason } else { 'permission-denied' }
            return [pscustomobject]@{ Handled = $false; Ok = $false; Reason = $jsonReason; Message = $jsonMsg }
        }
        if ($res.Available -and $null -ne $res.Json) {
            $way = 'filedo'
            $reason = $jsonReason
            return [pscustomobject]@{ Handled = $true; Ok = $false; Reason = $jsonReason; Message = $jsonMsg }
        }
        $way = 'fallback'
        $reason = 'filedo-failed'
        return [pscustomobject]@{ Handled = $false; Ok = $false; Reason = $reason; Message = $jsonMsg }
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step $step -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation $op
    }
}

$szaFileDoExports = @(
    'Test-SzaFileDoProcessRunning',
    'Find-SzaFileDoProgram',
    'Test-SzaFileDoService',
    'Wait-SzaFileDoPid',
    'Wait-SzaFileDoPath',
    'New-SzaFileDoProcessRecord',
    'Get-SzaFileDoProcesses',
    'Get-SzaFileDoProcessStart',
    'Get-SzaFileDoEnvNames',
    'ConvertTo-SzaFileDoDurationMs',
    'Wait-SzaFileDoDuration',
    'Stop-SzaFileDoProcess',
    'Get-SzaFileDoVms',
    'Invoke-SzaFileDoVmAction'
)
