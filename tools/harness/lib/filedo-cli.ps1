<#
.SYNOPSIS
    Shared FileDO CLI wrapper with capability probing, friction detection, and native fallbacks.

.DESCRIPTION
    Dot-sourced helper library for canon tools and harness scripts (CANONR-0463).
    Works under both PowerShell 7 (pwsh) and Windows PowerShell 5.1 (powershell).
    Probes `filedo commands --compact --json` (else `filedo commands --json`) once per process, appends `nohist` only on operations
    that advertise it in `commands --json`, appends `--json`, detects unexpected exit codes
    or JSON/exitCode mismatches with concrete fix hints, and falls back cleanly to native
    PowerShell/.NET operations when `filedo.exe` is absent or lacks the operation.
    Set FILEDO_CLI_DISABLE=1 to force native fallback, FILEDO_CLI_FRICTION_LOG to a
    JSONL path to capture structured friction records, or FILEDO_CLI_STATS_LOG to a
    JSONL path to capture per-call timing/way/exit/reason records (defaults to
    filedo-stats.jsonl under SZA_PORTFOLIO_ROOT or %USERPROFILE%\.sza\portfolio when
    that folder exists; set to 0/off/none/false to disable). Safe under Set-StrictMode,
    which a dot-sourcing script may set.
    The hot path (cached probe, statistics row, read-text, write-text, move, exists) runs compiled on Windows: filedo-fast.cs,
    built once into %LOCALAPPDATA%\sza\filedo-fast. FILEDO_CLI_FAST=0 keeps everything in this script, and every
    answer that is not a clean success is handled here either way (CANONR-0915).
#>

function Get-SzaFileDoScriptVar {
    param([Parameter(Mandatory)][string]$Name)
    $v = $ExecutionContext.SessionState.PSVariable.Get("script:$Name")
    if ($null -eq $v) { return $null }
    return $v
}

function ConvertTo-SzaFileDoJsonString {
    param([AllowNull()][string]$Value)
    if ($null -eq $Value) { return '""' }
    # Nearly every value needs no escaping; the per-character loop is slow while PowerShell interprets it.
    if ($Value -notmatch '[\x00-\x1F"\\]') { return '"' + $Value + '"' }
    $sb = [Text.StringBuilder]::new($Value.Length + 2)
    [void]$sb.Append('"')
    for ($i = 0; $i -lt $Value.Length; $i++) {
        $ch = $Value[$i]
        switch ($ch) {
            '"'  { [void]$sb.Append('\"') }
            '\'  { [void]$sb.Append('\\') }
            "`b" { [void]$sb.Append('\b') }
            "`f" { [void]$sb.Append('\f') }
            "`n" { [void]$sb.Append('\n') }
            "`r" { [void]$sb.Append('\r') }
            "`t" { [void]$sb.Append('\t') }
            default {
                $code = [int][char]$ch
                if ($code -lt 0x20) {
                    [void]$sb.Append('\u')
                    [void]$sb.Append($code.ToString('x4', [Globalization.CultureInfo]::InvariantCulture))
                } else {
                    [void]$sb.Append($ch)
                }
            }
        }
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

if ($null -eq (Get-SzaFileDoScriptVar 'SzaFileDoCliProbed')) {
    $script:SzaFileDoCliProbed = $false
}
if ($null -eq (Get-SzaFileDoScriptVar 'SzaFileDoCliCache')) {
    $script:SzaFileDoCliCache = $null
}
if ($null -eq (Get-SzaFileDoScriptVar 'SzaFileDoCliFallbackReason')) {
    $script:SzaFileDoCliFallbackReason = ''
}

function Get-SzaFileDoFast {
    # The compiled hot path as a type, or $null when it is off, not on Windows or could not be built.
    $held = $ExecutionContext.SessionState.PSVariable.Get('script:SzaFileDoFastType')
    if ($null -ne $held) { return $held.Value }
    $switch = [Environment]::GetEnvironmentVariable('FILEDO_CLI_FAST')
    $isOff = ($switch -and $switch.Trim() -in @('0', 'off', 'none', 'false'))
    if ($isOff) {
        $script:SzaFileDoFastType = $null
        return $null
    }
    $gHeld = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoFastTypeCache')
    if ($null -ne $gHeld -and $gHeld.Root -ceq $PSScriptRoot) {
        $script:SzaFileDoFastType = $gHeld.Type
        return $script:SzaFileDoFastType
    }
    $script:SzaFileDoFastType = $null
    try {
        # Not `$env:`: its first use in a process costs about 10 ms.
        $local = [Environment]::GetEnvironmentVariable('LOCALAPPDATA')
        if (-not $local -or [Environment]::GetEnvironmentVariable('OS') -ne 'Windows_NT') { return $null }
        $source = [IO.FileInfo]::new("$PSScriptRoot\filedo-fast.cs")
        if (-not $source.Exists) { return $null }
        # Size and write time name the build, so an edited source is compiled again.
        $dll = "$local\sza\filedo-fast\filedo-fast-$($source.Length)-$($source.LastWriteTimeUtc.Ticks).dll"
        if (-not [IO.File]::Exists($dll)) {
            if ([IO.File]::Exists("$dll.failed")) { return $null }
            $null = & "$PSScriptRoot\filedo-fast-build.ps1" -Source $source.FullName -Output $dll
        }
        $script:SzaFileDoFastType = [Reflection.Assembly]::LoadFrom($dll).GetType('SzaFileDo.Fast')
        $global:SzaFileDoFastTypeCache = @{ Root = $PSScriptRoot; Type = $script:SzaFileDoFastType }
    } catch {
        # Only speed is lost: this script does every step itself.
    }
    return $script:SzaFileDoFastType
}

function Reset-SzaFileDoCliCache {
    $script:SzaFileDoCliCache = $null
    $script:SzaFileDoCliProbed = $false
    $script:SzaFileDoCliFallbackReason = ''
    $global:SzaFileDoCliGlobalCache = $null
    $global:SzaFileDoFastTypeCache = $null
    $global:SzaFileDoTextStore = $null
    $global:SzaFileDoSingleReadCount = 0
    $global:SzaFileDoMcpBrokenExe = ''
    if (Test-Path -LiteralPath 'Function:\Close-SzaFileDoMcpClient') {
        Close-SzaFileDoMcpClient
    }
}

function Resolve-SzaFileDoStatsLogPath {
    $override = $env:FILEDO_CLI_STATS_LOG
    if (-not [string]::IsNullOrWhiteSpace($override)) {
        $trimmed = $override.Trim()
        if ($trimmed -iin @('0', 'off', 'none', 'false')) { return '' }
        return $trimmed
    }
    $pqRoot = $env:SZA_PORTFOLIO_ROOT
    if ([string]::IsNullOrWhiteSpace($pqRoot)) {
        $profileDir = $env:USERPROFILE
        if ([string]::IsNullOrWhiteSpace($profileDir)) { $profileDir = [Environment]::GetFolderPath('UserProfile') }
        if ([string]::IsNullOrWhiteSpace($profileDir)) { return '' }
        $pqRoot = [IO.Path]::Combine([IO.Path]::Combine($profileDir, '.sza'), 'portfolio')
    }
    if (-not [IO.Directory]::Exists($pqRoot)) { return '' }
    return [IO.Path]::Combine($pqRoot, 'filedo-stats.jsonl')
}

function Get-SzaFileDoFallbackReason {
    param([string]$Default = 'op-missing')
    if ($env:FILEDO_CLI_DISABLE -eq '1') { return 'disabled' }
    $rVar = Get-SzaFileDoScriptVar 'SzaFileDoCliFallbackReason'
    if ($null -ne $rVar -and -not [string]::IsNullOrEmpty([string]$rVar.Value)) { return [string]$rVar.Value }
    return $Default
}

function Get-SzaFileDoStatsRepoName {
    if (-not [string]::IsNullOrWhiteSpace($env:SZA_PROJECT_ROOT)) {
        try { return [IO.Path]::GetFileName($env:SZA_PROJECT_ROOT.TrimEnd('\', '/')) } catch { }
    }
    return ''
}

function Write-SzaFileDoStatRecord {
    param(
        [Parameter(Mandatory)][string]$Step,
        [Parameter(Mandatory)][ValidateSet('filedo', 'fallback')][string]$Way,
        [Nullable[double]]$Ms = $null,
        [int]$ExitCode = 0,
        [string]$Reason = '',
        [string]$Operation = '',
        [string]$Repo = ''
    )

    try {
        $fast = Get-SzaFileDoFast
        if ($null -ne $fast) {
            $fastMs = if ($null -eq $Ms) { [double]::NaN } else { [double]$Ms }
            if ($fast::WriteStat($Step, $Operation, $Way, $fastMs, $ExitCode, $Reason, $Repo)) { return }
        }
        $logPath = Resolve-SzaFileDoStatsLogPath
        if ([string]::IsNullOrWhiteSpace($logPath)) { return }
        if (-not [string]::IsNullOrWhiteSpace($env:FILEDO_CLI_STATS_LOG)) {
            $dir = [IO.Path]::GetDirectoryName($logPath)
            if ($dir -and -not [IO.Directory]::Exists($dir)) {
                [void][IO.Directory]::CreateDirectory($dir)
            }
        }
        $repoName = if (-not [string]::IsNullOrWhiteSpace($Repo)) { $Repo } else { Get-SzaFileDoStatsRepoName }
        $inv = [Globalization.CultureInfo]::InvariantCulture
        $msText = if ($null -eq $Ms) { 'null' } else { [Math]::Round([Math]::Max(0.0, [double]$Ms), 2).ToString($inv) }
        $line = '{"timestampUtc":' + (ConvertTo-SzaFileDoJsonString ([DateTime]::UtcNow.ToString('o', $inv))) +
            ',"step":' + (ConvertTo-SzaFileDoJsonString $Step) +
            ',"operation":' + (ConvertTo-SzaFileDoJsonString $Operation) +
            ',"way":' + (ConvertTo-SzaFileDoJsonString $Way) +
            ',"ms":' + $msText +
            ',"exitCode":' + $ExitCode.ToString($inv) +
            ',"reason":' + (ConvertTo-SzaFileDoJsonString $Reason) +
            ',"repo":' + (ConvertTo-SzaFileDoJsonString $repoName) +
            ',"pid":' + $PID.ToString($inv) + '}' + [Environment]::NewLine
        $utf8 = [Text.UTF8Encoding]::new($false)
        $cap = [long]0
        if (-not ([long]::TryParse([string]$env:FILEDO_CLI_STATS_MAX_BYTES, [ref]$cap) -and $cap -gt 0)) { $cap = [long](4MB) }
        $current = [IO.FileInfo]::new($logPath)
        if ($current.Exists -and $current.Length -ge $cap) {
            try {
                . (Join-Path $PSScriptRoot 'filedo-stats-store.ps1')
                Invoke-SzaStatsRotation $logPath
            } catch {
                # A failed rotation must not lose the row below.
            }
        }
        for ($attempt = 0; $attempt -lt 2; $attempt++) {
            try {
                [IO.File]::AppendAllText($logPath, $line, $utf8)
                break
            } catch [IO.IOException] {
                if ($attempt -eq 0) { Start-Sleep -Milliseconds 15 }
            }
        }
    } catch {
        # Never turn statistics telemetry into a caller failure.
    }
}

function Write-SzaFileDoFrictionRecord {
    param(
        [Parameter(Mandatory)][string]$Operation,
        [Parameter(Mandatory)][string[]]$Arguments,
        [Parameter(Mandatory)][int]$ExitCode,
        [Parameter(Mandatory)][string]$Friction,
        [string]$FixHint = '',
        [string]$RawTail = ''
    )

    $logPath = $env:FILEDO_CLI_FRICTION_LOG
    if ([string]::IsNullOrWhiteSpace($logPath)) { return }

    try {
        $dir = Split-Path -Parent $logPath
        if ($dir -and -not [IO.Directory]::Exists($dir)) {
            [void][IO.Directory]::CreateDirectory($dir)
        }
        $tail = if ($RawTail.Length -gt 600) { $RawTail.Substring($RawTail.Length - 600) } else { $RawTail }
        $row = [ordered]@{
            timestampUtc = [DateTime]::UtcNow.ToString('o')
            operation    = $Operation
            arguments    = @($Arguments)
            exitCode     = $ExitCode
            friction     = $Friction
            fixHint      = $FixHint
            outputTail   = $tail
        }
        $line = ($row | ConvertTo-Json -Compress -Depth 4) + [Environment]::NewLine
        [IO.File]::AppendAllText($logPath, $line, [Text.UTF8Encoding]::new($false))
    } catch {
        # Never turn friction telemetry into a caller failure.
    }
}

function Get-SzaFileDoFrictionFixHint {
    param(
        [string]$Operation,
        [int]$ExitCode,
        [string]$FrictionText,
        [string]$RawText
    )

    $combined = "$FrictionText $RawText"
    if ($combined -match 'nohist|Expected --name with one non-empty value') {
        return "Accept/ignore 'nohist' across all FileDO command families (query/vd) or filter by 'commands --json' options."
    }
    if ($combined -match 'non-JSON|JSON parse|empty output') {
        return "Ensure 'filedo $Operation --json' emits a single valid JSON object on stdout even on errors."
    }
    if ($combined -match 'ExitCode mismatch') {
        return "Align process exitCode with the JSON payload 'exitCode' field for 'filedo $Operation'."
    }
    if ($ExitCode -eq 10) {
        return "Verify CLI argument order/flags for 'filedo $Operation' against 'filedo commands --json' and consider accepting standard option aliases."
    }
    return "Inspect 'filedo $Operation' failure (exit $ExitCode) and log a FileDO fix ticket if unexpected."
}

function Invoke-SzaFileDoExe {
    # FileDO writes UTF-8, while PowerShell decodes a native program with the console encoding: an OEM console
    # (cp866) would damage every non-ASCII path in the answer.
    param(
        [Parameter(Mandatory)][string]$Exe,
        [Parameter(Mandatory)][string[]]$Arguments
    )
    $saved = $null
    try {
        $saved = [Console]::OutputEncoding
        [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
    } catch {
        $saved = $null
    }
    try {
        & $Exe @Arguments 2>&1
    } finally {
        if ($null -ne $saved) {
            try { [Console]::OutputEncoding = $saved } catch { }
        }
    }
}

function Find-SzaFileDoOnPath {
    # A direct PATH scan: Get-Command takes about three seconds to say that a program is not there (command
    # discovery over the installed modules), which every CI runner would pay. On Windows only names with an
    # extension count: a PATH entry may hold an extensionless 'filedo' (a Git Bash shim in ~/bin), and calling
    # it opens the "Select an app" dialog, which blocks the caller.
    $dirs = ([string]$env:PATH).Split([IO.Path]::PathSeparator)
    $sep = [IO.Path]::DirectorySeparatorChar
    $isWin = ($env:OS -eq 'Windows_NT')
    foreach ($dir in $dirs) {
        $d = $dir.Trim().Trim([char]34)
        if (-not $d) { continue }
        $prefix = $d.TrimEnd([char]92, [char]47) + $sep
        if ($isWin) {
            if ([IO.File]::Exists($prefix + 'filedo.exe')) { return ($prefix + 'filedo.exe') }
            if ([IO.File]::Exists($prefix + 'filedo.com')) { return ($prefix + 'filedo.com') }
            if ([IO.File]::Exists($prefix + 'filedo.cmd')) { return ($prefix + 'filedo.cmd') }
            if ([IO.File]::Exists($prefix + 'filedo.bat')) { return ($prefix + 'filedo.bat') }
        } else {
            if ([IO.File]::Exists($prefix + 'filedo')) { return ($prefix + 'filedo') }
        }
    }
    return $null
}

function Resolve-SzaFileDoProbeCachePath {
    param([Parameter(Mandatory)][string]$ExePath)
    $override = $env:FILEDO_CLI_PROBE_CACHE
    if (-not [string]::IsNullOrWhiteSpace($override)) {
        $trimmed = $override.Trim()
        if ($trimmed -iin @('0', 'off', 'none', 'false')) { return '' }
        return $trimmed
    }
    $base = if ($env:OS -eq 'Windows_NT') {
        if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
            [IO.Path]::Combine($env:LOCALAPPDATA, 'sza', 'filedo-cli-probe-cache')
        } else {
            [IO.Path]::Combine([IO.Path]::GetTempPath(), 'sza-filedo-cli-probe-cache')
        }
    } else {
        $homeDir = $env:HOME
        if ([string]::IsNullOrWhiteSpace($homeDir)) { $homeDir = [Environment]::GetFolderPath('UserProfile') }
        if (-not [string]::IsNullOrWhiteSpace($homeDir)) {
            [IO.Path]::Combine($homeDir, '.local', 'state', 'sza', 'filedo-cli-probe-cache')
        } else {
            [IO.Path]::Combine([IO.Path]::GetTempPath(), 'sza-filedo-cli-probe-cache')
        }
    }
    $keyText = if ($env:OS -eq 'Windows_NT') { $ExePath.ToLowerInvariant() } else { $ExePath }
    # One split and join: an interpreted loop over every invalid character costs more on first use.
    $safe = [string]::Join('_', $keyText.Split([IO.Path]::GetInvalidFileNameChars())).Replace([char]' ', [char]'_')
    if ($safe.Length -gt 120) {
        $safe = $safe.Substring(0, 40) + '__' + $safe.Substring($safe.Length - 78)
    }
    return [IO.Path]::Combine($base, "probe-$safe.tsv")
}

function Read-SzaFileDoProbeCache {
    param(
        [Parameter(Mandatory)][string]$CachePath,
        [Parameter(Mandatory)][string]$ExePath,
        [Parameter(Mandatory)][long]$Length,
        [Parameter(Mandatory)][long]$LastWriteTicks
    )
    if ([string]::IsNullOrWhiteSpace($CachePath) -or -not [IO.File]::Exists($CachePath)) { return $null }
    try {
        $lines = [IO.File]::ReadAllLines($CachePath, [Text.Encoding]::UTF8)
        if ($lines.Length -lt 6) { return $null }
        if ($lines[0] -cne 'sza-filedo-probe-v2') { return $null }
        $cmp = if ($env:OS -eq 'Windows_NT') { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
        if (-not [string]::Equals($lines[1], $ExePath, $cmp)) { return $null }
        $inv = [Globalization.CultureInfo]::InvariantCulture
        if ($lines[2] -cne $Length.ToString($inv)) { return $null }
        if ($lines[3] -cne $LastWriteTicks.ToString($inv)) { return $null }

        $opsArr = $lines[4].Split([char]9, [StringSplitOptions]::RemoveEmptyEntries)
        if ($opsArr.Length -eq 0) { return $null }
        $ops = [System.Collections.Generic.HashSet[string]]::new($opsArr, [System.StringComparer]::OrdinalIgnoreCase)
        $noHistArr = $lines[5].Split([char]9, [StringSplitOptions]::RemoveEmptyEntries)
        $noHistOps = [System.Collections.Generic.HashSet[string]]::new($noHistArr, [System.StringComparer]::OrdinalIgnoreCase)
        return @{
            Exe             = $ExePath
            Ops             = $ops
            NoHistOps       = $noHistOps
            Options         = @{}
            _RawOptionLines = $lines
        }
    } catch {
        return $null
    }
}

function Write-SzaFileDoProbeCache {
    param(
        [Parameter(Mandatory)][string]$CachePath,
        [Parameter(Mandatory)][string]$ExePath,
        [Parameter(Mandatory)][long]$Length,
        [Parameter(Mandatory)][long]$LastWriteTicks,
        [Parameter(Mandatory)][hashtable]$Cache
    )
    if ([string]::IsNullOrWhiteSpace($CachePath)) { return }
    $tmpPath = ''
    try {
        if ($ExePath.IndexOfAny([char[]]@("`t", "`r", "`n")) -ge 0) { return }
        $inv = [Globalization.CultureInfo]::InvariantCulture
        $sb = [Text.StringBuilder]::new(4096)
        [void]$sb.Append("sza-filedo-probe-v2`n")
        [void]$sb.Append($ExePath).Append("`n")
        [void]$sb.Append($Length.ToString($inv)).Append("`n")
        [void]$sb.Append($LastWriteTicks.ToString($inv)).Append("`n")

        $first = $true
        foreach ($opName in $Cache.Ops) {
            if ($opName.IndexOfAny([char[]]@("`t", "`r", "`n")) -ge 0) { return }
            if (-not $first) { [void]$sb.Append("`t") }
            $first = $false
            [void]$sb.Append($opName)
        }
        [void]$sb.Append("`n")

        $first = $true
        foreach ($opName in $Cache.NoHistOps) {
            if ($opName.IndexOfAny([char[]]@("`t", "`r", "`n")) -ge 0) { return }
            if (-not $first) { [void]$sb.Append("`t") }
            $first = $false
            [void]$sb.Append($opName)
        }
        [void]$sb.Append("`n")

        foreach ($opName in $Cache.Options.Keys) {
            if ($opName.IndexOfAny([char[]]@("`t", "`r", "`n")) -ge 0) { return }
            [void]$sb.Append($opName)
            foreach ($opt in $Cache.Options[$opName]) {
                $sOpt = [string]$opt
                if ($sOpt.IndexOfAny([char[]]@("`t", "`r", "`n")) -ge 0) { return }
                [void]$sb.Append("`t").Append($sOpt)
            }
            [void]$sb.Append("`n")
        }
        $dir = [IO.Path]::GetDirectoryName($CachePath)
        if ($dir -and -not [IO.Directory]::Exists($dir)) {
            [void][IO.Directory]::CreateDirectory($dir)
        }
        $tmpPath = "$CachePath.$PID." + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.tmp'
        [IO.File]::WriteAllText($tmpPath, $sb.ToString(), [Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($CachePath)) {
            try {
                [IO.File]::Replace($tmpPath, $CachePath, $null)
                $tmpPath = ''
                return
            } catch {
                [IO.File]::Delete($CachePath)
            }
        }
        [IO.File]::Move($tmpPath, $CachePath)
        $tmpPath = ''
    } catch {
        # Never fail a caller because the probe cache could not be updated.
    } finally {
        if ($tmpPath -and [IO.File]::Exists($tmpPath)) {
            try { [IO.File]::Delete($tmpPath) } catch { }
        }
    }
}

# PowerShell compiles a whole function on its first call, so the functions a short script uses hold the fast path
# only and leave the rest to a second function.
function Resolve-SzaFileDoCli {
    if ([Environment]::GetEnvironmentVariable('FILEDO_CLI_DISABLE') -eq '1') {
        $script:SzaFileDoCliFallbackReason = 'disabled'
        return $null
    }
    $probedVar = Get-SzaFileDoScriptVar 'SzaFileDoCliProbed'
    if ($null -ne $probedVar -and [bool]$probedVar.Value) {
        $cacheVar = Get-SzaFileDoScriptVar 'SzaFileDoCliCache'
        return $(if ($null -ne $cacheVar) { $cacheVar.Value } else { $null })
    }
    $gKey = [string][Environment]::GetEnvironmentVariable('FILEDO_CLI_EXE') + '|' +
        [string][Environment]::GetEnvironmentVariable('FILEDO_CLI_FAST') + '|' +
        [string][Environment]::GetEnvironmentVariable('FILEDO_CLI_PROBE_CACHE') + '|' +
        [string][Environment]::GetEnvironmentVariable('SZA_DELIVERY_ROOT') + '|' +
        [string][Environment]::GetEnvironmentVariable('PATH')
    $gCache = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoCliGlobalCache')
    if ($null -ne $gCache -and $gCache.Key -ceq $gKey) {
        $script:SzaFileDoCliProbed = $true
        $script:SzaFileDoCliCache = $gCache.Cache
        $script:SzaFileDoCliFallbackReason = [string]$gCache.Reason
        return $script:SzaFileDoCliCache
    }
    $script:SzaFileDoCliProbed = $true
    $script:SzaFileDoCliCache = $null
    $script:SzaFileDoCliFallbackReason = ''
    $fast = Get-SzaFileDoFast
    if ($null -ne $fast) {
        $script:SzaFileDoCliCache = $fast::Resolve()
        if ($null -ne $script:SzaFileDoCliCache) {
            $global:SzaFileDoCliGlobalCache = @{ Key = $gKey; Cache = $script:SzaFileDoCliCache; Reason = '' }
            return $script:SzaFileDoCliCache
        }
    }
    $found = Find-SzaFileDoCli
    $global:SzaFileDoCliGlobalCache = @{ Key = $gKey; Cache = $found; Reason = [string]$script:SzaFileDoCliFallbackReason }
    return $found
}

function Find-SzaFileDoCli {
    # Resolve-SzaFileDoCli without a compiled answer: finds the program, then reads the probe cache or probes it.
    $probeSw = [Diagnostics.Stopwatch]::StartNew()

    $candidates = [System.Collections.Generic.List[string]]::new()
    if (-not [string]::IsNullOrWhiteSpace($env:FILEDO_CLI_EXE)) {
        [void]$candidates.Add($env:FILEDO_CLI_EXE)
    }
    $onPath = Find-SzaFileDoOnPath
    if ($onPath) {
        [void]$candidates.Add($onPath)
    }
    if (-not [string]::IsNullOrWhiteSpace($env:SZA_DELIVERY_ROOT)) {
        [void]$candidates.Add([IO.Path]::Combine($env:SZA_DELIVERY_ROOT, 'filedo.exe'))
    }

    $exe = $null
    foreach ($c in $candidates) {
        if ($c -and [IO.File]::Exists($c)) {
            $exe = $c
            break
        }
    }
    if (-not $exe) {
        $probeSw.Stop()
        $script:SzaFileDoCliCache = $null
        $script:SzaFileDoCliFallbackReason = 'exe-missing'
        Write-SzaFileDoStatRecord -Step 'probe' -Way 'fallback' -Ms $probeSw.Elapsed.TotalMilliseconds -ExitCode -1 -Reason 'exe-missing' -Operation 'commands'
        return $null
    }

    $exeFull = $exe
    $exeLen = -1L
    $exeTicks = -1L
    $cachePath = ''
    try {
        $exeFull = [IO.Path]::GetFullPath($exe)
        $fi = [IO.FileInfo]::new($exeFull)
        $exeLen = $fi.Length
        $exeTicks = $fi.LastWriteTimeUtc.Ticks
        $cachePath = Resolve-SzaFileDoProbeCachePath -ExePath $exeFull
        if ($cachePath) {
            $cached = Read-SzaFileDoProbeCache -CachePath $cachePath -ExePath $exeFull -Length $exeLen -LastWriteTicks $exeTicks
            if ($null -ne $cached) {
                $probeSw.Stop()
                $script:SzaFileDoCliFallbackReason = ''
                $script:SzaFileDoCliCache = $cached
                Write-SzaFileDoStatRecord -Step 'probe' -Way 'filedo' -Ms $probeSw.Elapsed.TotalMilliseconds -ExitCode 0 -Reason 'cache' -Operation 'commands'
                return $script:SzaFileDoCliCache
            }
        }
    } catch {
        $cachePath = ''
    }

    $ops = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $noHistOps = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $options = @{}
    try {
        # The short list first (CANONR-0815). A FileDO without the option refuses it with exit 10,
        # which is an expected answer and not friction.
        $probeArgs = @('commands', '--compact', '--json')
        $raw = Invoke-SzaFileDoExe -Exe $exeFull -Arguments $probeArgs
        $code = $LASTEXITCODE
        if ($code -eq 10) {
            $probeArgs = @('commands', '--json')
            $raw = Invoke-SzaFileDoExe -Exe $exeFull -Arguments $probeArgs
            $code = $LASTEXITCODE
        }
        $text = if ($null -eq $raw) { '' } elseif ($raw -is [string]) { $raw.Trim() } else { ([string]::Join("`n", [object[]]$raw)).Trim() }
        if ($code -ne 0 -or -not $text) {
            $friction = "friction on 'commands --json': exit=$code"
            $hint = "Ensure 'filedo commands --json' returns exit 0 and valid JSON."
            Write-Warning "[filedo-cli] $friction | fix: $hint"
            Write-SzaFileDoFrictionRecord -Operation 'commands' -Arguments $probeArgs -ExitCode $code -Friction $friction -FixHint $hint -RawTail $text
            $probeSw.Stop()
            $script:SzaFileDoCliCache = $null
            $script:SzaFileDoCliFallbackReason = 'probe-failed'
            Write-SzaFileDoStatRecord -Step 'probe' -Way 'fallback' -Ms $probeSw.Elapsed.TotalMilliseconds -ExitCode $code -Reason 'probe-failed' -Operation 'commands'
            return $null
        }
        $manifest = $text | ConvertFrom-Json
        if ($manifest.PSObject.Properties['families']) {
            foreach ($fam in @($manifest.families)) {
                foreach ($op in @($fam.operations)) {
                    if ($op.name) {
                        $opName = [string]$op.name
                        [void]$ops.Add($opName)
                        if ($op.PSObject.Properties['options']) {
                            # A cast, not a pipeline: a pipeline per operation cost a quarter of a second here.
                            $options[$opName] = [string[]]@($op.options)
                            if (@($op.options) -contains 'nohist') { [void]$noHistOps.Add($opName) }
                        }
                    }
                }
            }
        }
        if ($manifest.PSObject.Properties['commands']) {
            foreach ($c in @($manifest.commands)) {
                if ($c.name) { [void]$ops.Add([string]$c.name) }
            }
        }
    } catch {
        $friction = "friction probing '$exeFull commands --json': $($_.Exception.Message)"
        $hint = "Ensure 'filedo commands --json' outputs valid UTF-8 JSON."
        Write-Warning "[filedo-cli] $friction | fix: $hint"
        Write-SzaFileDoFrictionRecord -Operation 'commands' -Arguments @('commands', '--json') -ExitCode -1 -Friction $friction -FixHint $hint -RawTail $_.Exception.Message
        $probeSw.Stop()
        $script:SzaFileDoCliCache = $null
        $script:SzaFileDoCliFallbackReason = 'probe-error'
        Write-SzaFileDoStatRecord -Step 'probe' -Way 'fallback' -Ms $probeSw.Elapsed.TotalMilliseconds -ExitCode -1 -Reason 'probe-error' -Operation 'commands'
        return $null
    }

    $probeSw.Stop()
    $script:SzaFileDoCliFallbackReason = ''
    $script:SzaFileDoCliCache = @{
        Exe       = $exeFull
        Ops       = $ops
        NoHistOps = $noHistOps
        Options   = $options
    }
    if ($cachePath -and $exeLen -ge 0 -and $exeTicks -ge 0) {
        Write-SzaFileDoProbeCache -CachePath $cachePath -ExePath $exeFull -Length $exeLen -LastWriteTicks $exeTicks -Cache $script:SzaFileDoCliCache
    }
    Write-SzaFileDoStatRecord -Step 'probe' -Way 'filedo' -Ms $probeSw.Elapsed.TotalMilliseconds -ExitCode 0 -Operation 'commands'
    return $script:SzaFileDoCliCache
}

function Test-SzaFileDoCliOption {
    # Whether the manifest declares an option of an operation. A build may accept an option it does not
    # declare; this answers for the declared ones only.
    param(
        [Parameter(Mandatory)][string]$Operation,
        [Parameter(Mandatory)][string]$Option
    )
    $cli = Resolve-SzaFileDoCli
    if ($null -eq $cli) { return $false }
    if ($cli.ContainsKey('_RawOptionLines')) {
        $rawLines = [string[]]$cli['_RawOptionLines']
        $opts = @{}
        for ($i = 6; $i -lt $rawLines.Length; $i++) {
            $ln = $rawLines[$i]
            if (-not $ln) { continue }
            $parts = $ln.Split([char]9)
            if ($parts.Length -lt 1 -or -not $parts[0]) { continue }
            if ($parts.Length -gt 1) {
                $optArr = [string[]]::new($parts.Length - 1)
                [Array]::Copy($parts, 1, $optArr, 0, $optArr.Length)
                $opts[$parts[0]] = $optArr
            } else {
                $opts[$parts[0]] = [string[]]@()
            }
        }
        $cli['Options'] = $opts
        $cli.Remove('_RawOptionLines')
    }
    if (-not $cli.Options.ContainsKey($Operation)) { return $false }
    return $cli.Options[$Operation] -contains $Option
}

function Test-SzaFileDoCliOperation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name
    )
    $cli = Resolve-SzaFileDoCli
    if ($null -eq $cli) { return $false }
    return $cli.Ops.Contains($Name)
}

function Invoke-SzaFileDoJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Operation,
        [Parameter(Mandatory)][string[]]$Arguments,
        [int[]]$AllowExitCodes = @(0),
        [string]$Step = '',
        [switch]$NoStat,
        [switch]$SkipNoHist,
        # A run of these arguments that already happened (ExitCode, Raw): it is judged, not repeated.
        $Prior = $null
    )
    $sw = if (-not $NoStat) { [Diagnostics.Stopwatch]::StartNew() } else { $null }
    $statStep = if (-not [string]::IsNullOrWhiteSpace($Step)) { $Step } else { $Operation }
    $cli = Resolve-SzaFileDoCli
    if ($null -eq $cli -or -not $cli.Ops.Contains($Operation)) {
        if ($null -ne $sw) {
            $sw.Stop()
            # Availability check only - caller has not run native work yet, so omit Ms.
            Write-SzaFileDoStatRecord -Step $statStep -Way 'fallback' -ExitCode -1 -Reason (Get-SzaFileDoFallbackReason 'op-missing') -Operation $Operation
        }
        return [pscustomobject]@{
            Available = $false
            Ok        = $false
            ExitCode  = -1
            Json      = $null
            Raw       = ''
            Friction  = $null
            FixHint   = $null
        }
    }

    $argv = [System.Collections.Generic.List[string]]::new()
    foreach ($a in $Arguments) {
        if ($null -ne $a -and $a -ne '') { [void]$argv.Add([string]$a) }
    }
    if (-not $SkipNoHist -and $cli.NoHistOps.Contains($Operation) -and ($argv -notcontains 'nohist') -and ($argv -notcontains 'no_history')) {
        [void]$argv.Add('nohist')
    }
    if ($argv -notcontains '--json') {
        [void]$argv.Add('--json')
    }

    if ($null -ne $Prior) {
        $rawLines = $Prior.Raw.TrimEnd().Split([char]10)
        $exitCode = $Prior.ExitCode
    } else {
        $rawLines = @(Invoke-SzaFileDoExe -Exe $cli.Exe -Arguments $argv.ToArray())
        $exitCode = $LASTEXITCODE
    }
    $rawText = if ($rawLines.Count -eq 0) { '' } else { [string]::Join("`n", $rawLines) }
    $lastLine = $null
    for ($i = $rawLines.Count - 1; $i -ge 0; $i--) {
        $t = ([string]$rawLines[$i]).Trim()
        if ($t) { $lastLine = $t; break }
    }

    $parsed = $null
    $parseErr = $null
    if ($lastLine -and $lastLine.StartsWith('{')) {
        try {
            $parsed = $lastLine | ConvertFrom-Json
        } catch {
            $parseErr = $_.Exception.Message
        }
    } elseif ($lastLine) {
        $parseErr = "non-JSON output: $lastLine"
    } else {
        $parseErr = 'empty output'
    }

    $friction = $null
    if ($parseErr) {
        $friction = "JSON parse friction on '$Operation' (exit $exitCode): $parseErr"
    } elseif ($parsed.PSObject.Properties['exitCode'] -and [int]$parsed.exitCode -ne $exitCode) {
        $friction = "ExitCode mismatch on '$Operation': process=$exitCode json=$($parsed.exitCode)"
    } elseif ($AllowExitCodes -notcontains $exitCode) {
        $msg = if ($parsed.PSObject.Properties['message'] -and $parsed.message) { [string]$parsed.message } else { $lastLine }
        $friction = "Command '$Operation' exited $($exitCode): $msg"
    }

    $fixHint = $null
    if ($friction) {
        $fixHint = Get-SzaFileDoFrictionFixHint -Operation $Operation -ExitCode $exitCode -FrictionText $friction -RawText $rawText
        Write-Warning "[filedo-cli] $friction | fix: $fixHint"
        Write-SzaFileDoFrictionRecord -Operation $Operation -Arguments $argv.ToArray() -ExitCode $exitCode -Friction $friction -FixHint $fixHint -RawTail $rawText
    }

    if ($null -ne $sw) {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step $statStep -Way 'filedo' -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Operation $Operation
    }

    $ok = ($AllowExitCodes -contains $exitCode) -and ($null -ne $parsed)
    return [pscustomobject]@{
        Available = $true
        Ok        = $ok
        ExitCode  = $exitCode
        Json      = $parsed
        Raw       = $rawText
        Friction  = $friction
        FixHint   = $fixHint
    }
}

function ConvertTo-SzaFileDoFullPath([string]$Path) {
    if ([IO.Path]::IsPathRooted($Path)) {
        return [IO.Path]::GetFullPath($Path)
    }
    return [IO.Path]::GetFullPath((Join-Path (Get-Location).Path $Path))
}

function Get-SzaFileDoSha256 {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$Upper
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $res = Invoke-SzaFileDoJson -Operation 'hash' -Arguments @('hash', $full) -NoStat
        if ($res.Available) {
            $way = 'filedo'
            $exitCode = $res.ExitCode
            if (-not $res.Ok -or -not $res.Json.data -or -not $res.Json.data.hash) {
                throw "filedo hash failed for '$Path' (exit $($res.ExitCode)): $($res.Friction)"
            }
            $hex = [string]$res.Json.data.hash
            if ($Upper) { return $hex.ToUpperInvariant() }
            return $hex.ToLowerInvariant()
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        $hex = (Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash
        if ($Upper) { return $hex.ToUpperInvariant() }
        return $hex.ToLowerInvariant()
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'hash' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'hash'
    }
}

function Get-SzaFileDoDirSha256Map {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$Upper
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $map = @{}
        $res = Invoke-SzaFileDoJson -Operation 'hash' -Arguments @('hash', $full) -NoStat
        if ($res.Available) {
            $way = 'filedo'
            $exitCode = $res.ExitCode
            if (-not $res.Ok -or -not $res.Json.data) {
                throw "filedo hash failed for folder '$Path' (exit $($res.ExitCode)): $($res.Friction)"
            }
            # .NET calls only: a cmdlet per entry costs more than the hashing answer itself (CANONR-0916).
            $sep = [IO.Path]::DirectorySeparatorChar
            foreach ($entry in @($res.Json.data.files)) {
                if (-not $entry -or -not $entry.path -or -not $entry.hash) { continue }
                $rel = ([string]$entry.path).Replace([char]'\', [char]'/')
                $hex = [string]$entry.hash
                $hex = if ($Upper) { $hex.ToUpperInvariant() } else { $hex.ToLowerInvariant() }
                $map[$rel] = $hex
                $map[[IO.Path]::GetFullPath([IO.Path]::Combine($full, $rel.Replace([char]'/', $sep)))] = $hex
            }
            return $map
        }

        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        if (Test-Path -LiteralPath $full -PathType Container) {
            $basePrefix = $full.TrimEnd('\', '/') + '\'
            foreach ($f in (Get-ChildItem -LiteralPath $full -Recurse -File)) {
                $rel = if ($f.FullName.StartsWith($basePrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $f.FullName.Substring($basePrefix.Length) -replace '\\', '/'
                } else {
                    $f.Name
                }
                $hex = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash
                $hex = if ($Upper) { $hex.ToUpperInvariant() } else { $hex.ToLowerInvariant() }
                $map[$rel] = $hex
                $map[$f.FullName] = $hex
            }
        }
        return $map
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'hash-dir' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'hash'
    }
}

function Copy-SzaFileDoItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination,
        [switch]$Replace,
        [switch]$Permanent
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $srcFull = ConvertTo-SzaFileDoFullPath $Source
        $dstFull = ConvertTo-SzaFileDoFullPath $Destination

        if (Test-SzaFileDoCliOperation 'copy') {
            $way = 'filedo'
            $srcIsDir = Test-Path -LiteralPath $srcFull -PathType Container
            if ($srcIsDir) {
                if (-not (Test-Path -LiteralPath $dstFull -PathType Container)) {
                    [void][IO.Directory]::CreateDirectory($dstFull)
                }
            } else {
                $dstParent = if (Test-Path -LiteralPath $dstFull -PathType Container) { $dstFull } else { Split-Path -Parent $dstFull }
                if ($dstParent -and -not (Test-Path -LiteralPath $dstParent -PathType Container)) {
                    [void][IO.Directory]::CreateDirectory($dstParent)
                }
            }

            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('copy')
            [void]$argsList.Add($srcFull)
            [void]$argsList.Add($dstFull)
            if ($Replace) { [void]$argsList.Add('replace') }
            if ($Permanent) { [void]$argsList.Add('--permanent') }
            $allow = if ($Replace) { @(0) } else { @(0, 2) }
            $res = Invoke-SzaFileDoJson -Operation 'copy' -Arguments $argsList.ToArray() -AllowExitCodes $allow -NoStat
            $exitCode = $res.ExitCode
            if (-not $res.Ok) {
                throw "filedo copy failed '$Source' -> '$Destination' (exit $($res.ExitCode)): $($res.Friction)"
            }
            return
        }

        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        if (Test-Path -LiteralPath $srcFull -PathType Container) {
            if (-not (Test-Path -LiteralPath $dstFull -PathType Container)) {
                [void][IO.Directory]::CreateDirectory($dstFull)
            }
            foreach ($child in @(Get-ChildItem -LiteralPath $srcFull -Force)) {
                Copy-Item -LiteralPath $child.FullName -Destination $dstFull -Recurse -Force:$Replace
            }
        } else {
            $dstParent = if (Test-Path -LiteralPath $dstFull -PathType Container) { $dstFull } else { Split-Path -Parent $dstFull }
            if ($dstParent -and -not (Test-Path -LiteralPath $dstParent -PathType Container)) {
                [void][IO.Directory]::CreateDirectory($dstParent)
            }
            Copy-Item -LiteralPath $srcFull -Destination $dstFull -Force:$Replace
        }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'copy' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'copy'
    }
}

function Move-SzaFileDoItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination,
        [switch]$Replace,
        [switch]$Permanent,
        [switch]$NoUndo
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $srcFull = ConvertTo-SzaFileDoFullPath $Source
        $dstFull = ConvertTo-SzaFileDoFullPath $Destination

        $dstParent = Split-Path -Parent $dstFull
        if ($dstParent -and -not (Test-Path -LiteralPath $dstParent -PathType Container)) {
            [void][IO.Directory]::CreateDirectory($dstParent)
        }

        if (Test-SzaFileDoCliOperation 'move') {
            $way = 'filedo'
            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('move')
            [void]$argsList.Add($srcFull)
            [void]$argsList.Add($dstFull)
            [void]$argsList.Add('--yes')
            if ($Replace) { [void]$argsList.Add('--replace') }
            if ($Permanent) { [void]$argsList.Add('--permanent') }
            if ($NoUndo -and (Test-SzaFileDoCliOption -Operation 'move' -Option '--no-undo')) { [void]$argsList.Add('--no-undo') }
            $res = Invoke-SzaFileDoJson -Operation 'move' -Arguments $argsList.ToArray() -AllowExitCodes @(0) -NoStat
            $exitCode = $res.ExitCode
            if (-not $res.Ok) {
                throw "filedo move failed '$Source' -> '$Destination' (exit $($res.ExitCode)): $($res.Friction)"
            }
            return
        }

        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        Move-Item -LiteralPath $srcFull -Destination $dstFull -Force:$Replace
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'move' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'move'
    }
}

function Remove-SzaFileDoItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$Permanent,
        [switch]$NoUndo,
        [switch]$IgnoreErrors
    )
    $full = ConvertTo-SzaFileDoFullPath $Path
    if (-not (Test-Path -LiteralPath $full)) {
        return
    }

    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        if (Test-SzaFileDoCliOperation 'delete') {
            $way = 'filedo'
            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('delete')
            [void]$argsList.Add($full)
            [void]$argsList.Add('--yes')
            if ($Permanent) { [void]$argsList.Add('--permanent') }
            if ($NoUndo -and (Test-SzaFileDoCliOption -Operation 'delete' -Option '--no-undo')) { [void]$argsList.Add('--no-undo') }
            $res = Invoke-SzaFileDoJson -Operation 'delete' -Arguments $argsList.ToArray() -AllowExitCodes @(0, 11) -NoStat
            $exitCode = $res.ExitCode
            if ($res.Ok -and -not (Test-Path -LiteralPath $full)) {
                return
            }
            if ($res.ExitCode -eq 11 -and -not (Test-Path -LiteralPath $full)) {
                return
            }
            if ($IgnoreErrors) {
                $way = 'fallback'
                $reason = 'filedo-failed'
                Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction SilentlyContinue
                return
            }
            throw "filedo delete failed for '$Path' (exit $($res.ExitCode)): $($res.Friction)"
        }

        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        if ($IgnoreErrors) {
            Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction SilentlyContinue
        } else {
            Remove-Item -LiteralPath $full -Recurse -Force
        }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'delete' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'delete'
    }
}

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
            if (Test-Path -LiteralPath 'Function:\Invoke-SzaFileDoMcpProcesses') {
                $res = Invoke-SzaFileDoMcpProcesses -Name $queryName
                if ($null -ne $res) { $reason = 'mcp' }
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

function Test-SzaFileDoListCanWalkWithoutService {
    # FileDO builds advertising both `--exclude-hidden` and `--links` on `list` also fix FILEDO-1094/FILEDO-1106
    # direct-walk parity, so stopped `filedoserv` no longer forces a native bypass.
    return (Test-SzaFileDoCliOption -Operation 'list' -Option '--exclude-hidden') -and
        (Test-SzaFileDoCliOption -Operation 'list' -Option '--links')
}

function Find-SzaFileDoFile {
    <#
    .SYNOPSIS
        Full paths of the files under -Root whose name matches -Name (`*.ext` or a literal name): the answer of
        `Get-ChildItem -LiteralPath <root> -Recurse -File -Filter <name>`, taken from `filedo list`.
    .DESCRIPTION
        Passes `--exclude-hidden` when advertised (FILEDO-1132). Older builds without `--exclude-hidden`/`--links`
        still bypass `filedo list` when `filedoserv` is stopped (reason `no-service`, FILEDO-1094/FILEDO-1108).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Name
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Root
        try {
            $svcRunning = Test-SzaFileDoService
            $canWalk = Test-SzaFileDoListCanWalkWithoutService
            if (-not $svcRunning -and -not $canWalk) {
                $reason = 'no-service'
            } elseif (-not (Test-SzaFileDoCliOperation 'list')) {
                $reason = Get-SzaFileDoFallbackReason 'op-missing'
            } else {
                $hasExcludeHidden = Test-SzaFileDoCliOption -Operation 'list' -Option '--exclude-hidden'
                $listArgs = @('list', $full)
                if ($env:FILEDO_CLI_NO_SERVICE -eq '1' -and (Test-SzaFileDoCliOption -Operation 'list' -Option '--full-walk')) {
                    $listArgs += '--full-walk'
                }
                $listArgs += @('--name', $Name, '--type', 'file')
                if ($hasExcludeHidden) { $listArgs += '--exclude-hidden' }
                $res = Invoke-SzaFileDoJson -Operation 'list' -Arguments $listArgs -NoStat
                # A partial answer (cut, incomplete or with unreadable entries) is not used.
                if ($res.Ok -and -not $res.Json.data.truncated -and -not $res.Json.data.incomplete -and [int]$res.Json.numbers.unreadableEntries -eq 0) {
                    $way = 'filedo'
                    $exitCode = $res.ExitCode
                    if ($hasExcludeHidden) {
                        return @(foreach ($entry in @($res.Json.data.files)) {
                                [IO.Path]::GetFullPath([IO.Path]::Combine($full, [string]$entry.path))
                            })
                    }
                    # Older FileDO builds list hidden entries; Get-ChildItem without -Force skips them.
                    $rootLength = $full.TrimEnd('\', '/').Length
                    $hidden = @{}
                    $found = foreach ($entry in @($res.Json.data.files)) {
                        $path = [IO.Path]::GetFullPath([IO.Path]::Combine($full, [string]$entry.path))
                        if (-not (Test-SzaFileDoHiddenUnderRoot -Path $path -RootLength $rootLength -Cache $hidden)) { $path }
                    }
                    return $found
                }
                $reason = if ($res.Ok) { 'partial-result' } else { 'filedo-failed' }
            }
        } catch {
            $reason = 'error'
            Write-Warning "[filedo-cli] list of '$Root' fell back to the native walk: $($_.Exception.Message)"
        }
        $way = 'fallback'
        $exitCode = 0
        Get-ChildItem -LiteralPath $full -Recurse -File -Filter $Name -ErrorAction SilentlyContinue | ForEach-Object FullName
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'find-file' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'list'
    }
}

function New-SzaFileDoZip {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination,
        [switch]$IncludeRoot
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $srcFull = ConvertTo-SzaFileDoFullPath $Source
        $dstFull = ConvertTo-SzaFileDoFullPath $Destination
        $dstParent = Split-Path -Parent $dstFull
        if ($dstParent -and -not (Test-Path -LiteralPath $dstParent -PathType Container)) {
            [void][IO.Directory]::CreateDirectory($dstParent)
        }
        if (Test-Path -LiteralPath $dstFull) {
            Remove-SzaFileDoItem -Path $dstFull -Permanent
        }

        # `filedo backup <dir> to <zip>` packs the folder's contents at the archive root; `--include-root` keeps
        # `<dir>/` as the top entry, and a build without it leaves -IncludeRoot to ZipFile.
        if (Test-SzaFileDoCliOperation 'backup') {
            if (-not $IncludeRoot -or (Test-SzaFileDoCliOption -Operation 'backup' -Option '--include-root')) {
                $way = 'filedo'
                $argsList = @('backup', $srcFull, 'to', $dstFull, 'y')
                if ($IncludeRoot) { $argsList += '--include-root' }
                $res = Invoke-SzaFileDoJson -Operation 'backup' -Arguments $argsList -NoStat
                $exitCode = $res.ExitCode
                if ($res.Ok -and (Test-Path -LiteralPath $dstFull -PathType Leaf)) {
                    return
                }
                throw "filedo backup failed '$Source' -> '$Destination' (exit $($res.ExitCode)): $($res.Friction)"
            }
            $reason = 'option-missing'
        } else {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        }

        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::CreateFromDirectory(
            $srcFull,
            $dstFull,
            [System.IO.Compression.CompressionLevel]::Optimal,
            [bool]$IncludeRoot
        )
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'zip' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'backup'
    }
}

function Get-SzaFileDoZipEntry {
    <#
    .SYNOPSIS
        Every entry of a zip-format file (.zip, .msix, .aab, .apk): Name as stored (a folder keeps its
        trailing slash) and uncompressed Length. Throws when the file cannot be read as an archive.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        if (Test-SzaFileDoCliOperation 'archive list') {
            $way = 'filedo'
            $res = Invoke-SzaFileDoJson -Operation 'archive list' -Arguments @('archive', 'list', $full) -AllowExitCodes @(0, 11) -NoStat
            $exitCode = $res.ExitCode
            if (-not $res.Ok -or $res.ExitCode -ne 0) {
                $why = if ($res.Json -and $res.Json.PSObject.Properties['message']) { [string]$res.Json.message } else { [string]$res.Friction }
                throw "filedo archive list failed for '$Path' (exit $($res.ExitCode)): $why"
            }
            foreach ($e in @($res.Json.data.entries)) {
                if ($e) { [pscustomobject]@{ Name = [string]$e.path; Length = [long]$e.uncompressedSize } }
            }
            return
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($full)
        try {
            foreach ($e in $zip.Entries) { [pscustomobject]@{ Name = $e.FullName; Length = [long]$e.Length } }
        } finally {
            $zip.Dispose()
        }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'archive-list' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'archive list'
    }
}

function Get-SzaFileDoZipEntryText {
    <#
    .SYNOPSIS
        The text of one entry of a zip-format file (UTF-8, BOM honoured), or $null when there is no such
        entry. The name is matched exactly unless -IgnoreCase. A caller that already holds the
        Get-SzaFileDoZipEntry answer passes it as -Listed and saves a second listing.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Entry,
        [switch]$IgnoreCase,
        [object[]]$Listed
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $matching = { param($name) if ($IgnoreCase) { $name -ieq $Entry } else { $name -ceq $Entry } }
        if ((Test-SzaFileDoCliOperation 'archive list') -and (Test-SzaFileDoCliOperation 'archive extract')) {
            $way = 'filedo'
            # Listed first: `archive extract` answers a missing entry and a wrong command line with the same exit 10.
            if (-not $PSBoundParameters.ContainsKey('Listed')) { $Listed = @(Get-SzaFileDoZipEntry -Path $full) }
            $matched = @($Listed | Where-Object { & $matching $_.Name }) | Select-Object -First 1
            if ($null -eq $matched) { return $null }
            $stored = [string]$matched.Name
            if (Test-SzaFileDoCliOption -Operation 'archive extract' -Option '--base64') {
                $argsList = @('archive', 'extract', $full, '--entry', $stored, '--base64')
                if ($matched.PSObject.Properties['Length'] -and [long]$matched.Length -gt 1048576 -and
                    (Test-SzaFileDoCliOption -Operation 'archive extract' -Option '--max-bytes')) {
                    $argsList += @('--max-bytes', ([long]$matched.Length + 4096).ToString([Globalization.CultureInfo]::InvariantCulture))
                }
                $res = Invoke-SzaFileDoJson -Operation 'archive extract' -Arguments $argsList -NoStat
                $exitCode = $res.ExitCode
                $fileRow = $null
                if ($res.Ok -and $null -ne $res.Json -and $res.Json.PSObject.Properties['data'] -and
                    $null -ne $res.Json.data -and $res.Json.data.PSObject.Properties['files']) {
                    $fileRow = @($res.Json.data.files) | Select-Object -First 1
                }
                if (-not $res.Ok -or $null -eq $fileRow -or -not $fileRow.PSObject.Properties['base64'] -or $null -eq $fileRow.base64) {
                    throw "filedo archive extract --base64 failed for '$Entry' in '$Path' (exit $($res.ExitCode)): $($res.Friction)"
                }
                $bytes = [Convert]::FromBase64String([string]$fileRow.base64)
                $ms = [IO.MemoryStream]::new($bytes)
                try {
                    $reader = [IO.StreamReader]::new($ms, [Text.Encoding]::UTF8, $true)
                    try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
                } finally {
                    $ms.Dispose()
                }
            }
            $tmp = Join-Path ([IO.Path]::GetTempPath()) ('sza-zip-entry-' + [guid]::NewGuid().ToString('N'))
            try {
                $argsList = @('archive', 'extract', $full, '--entry', $stored, '--out', $tmp)
                if (Test-SzaFileDoCliOption -Operation 'archive extract' -Option '--permanent') {
                    $argsList += '--permanent'
                }
                $res = Invoke-SzaFileDoJson -Operation 'archive extract' -Arguments $argsList -NoStat
                $exitCode = $res.ExitCode
                if (-not $res.Ok) {
                    throw "filedo archive extract failed for '$Entry' in '$Path' (exit $($res.ExitCode)): $($res.Friction)"
                }
                return [IO.File]::ReadAllText($tmp)
            } finally {
                if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) }
            }
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($full)
        try {
            $found = @($zip.Entries | Where-Object { & $matching $_.FullName }) | Select-Object -First 1
            if (-not $found) { return $null }
            $reader = [IO.StreamReader]::new($found.Open(), [Text.Encoding]::UTF8, $true)
            try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
        } finally {
            $zip.Dispose()
        }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'archive-text' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'archive extract'
    }
}

function Expand-SzaFileDoZip {
    <#
    .SYNOPSIS
        Extracts all entries of a zip archive into -Destination using `filedo archive extract`,
        falling back to [IO.Compression.ZipFile]::ExtractToDirectory when FileDO is disabled or unavailable.
    .DESCRIPTION
        With -Replace, existing files at destination are overwritten (`--replace`), and `--no-undo` is
        passed when advertised so overwritten files skip Recycle Bin undo. Compatible with PowerShell 5.1 and 7.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Destination,
        [switch]$Replace
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $srcFull = ConvertTo-SzaFileDoFullPath $Path
        $dstFull = ConvertTo-SzaFileDoFullPath $Destination
        if (-not [IO.Directory]::Exists($dstFull)) {
            [void][IO.Directory]::CreateDirectory($dstFull)
        }
        if (Test-SzaFileDoCliOperation 'archive extract') {
            $way = 'filedo'
            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('archive')
            [void]$argsList.Add('extract')
            [void]$argsList.Add($srcFull)
            [void]$argsList.Add('to')
            [void]$argsList.Add($dstFull)
            if ($Replace) { [void]$argsList.Add('--replace') }
            if ($Replace -and (Test-SzaFileDoCliOption -Operation 'archive extract' -Option '--no-undo')) {
                [void]$argsList.Add('--no-undo')
            }
            $res = Invoke-SzaFileDoJson -Operation 'archive extract' -Arguments $argsList.ToArray() -AllowExitCodes @(0) -NoStat
            $exitCode = $res.ExitCode
            if (-not $res.Ok) {
                throw "filedo archive extract failed '$Path' -> '$Destination' (exit $($res.ExitCode)): $($res.Friction)"
            }
            return
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        if ($PSVersionTable.PSVersion.Major -ge 7) {
            [IO.Compression.ZipFile]::ExtractToDirectory($srcFull, $dstFull, [bool]$Replace)
        } else {
            $zip = [IO.Compression.ZipFile]::OpenRead($srcFull)
            try {
                $prefix = $dstFull.TrimEnd('\', '/') + '\'
                foreach ($entry in $zip.Entries) {
                    $target = [IO.Path]::GetFullPath((Join-Path $dstFull $entry.FullName))
                    if (-not $target.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -and $target -ine $dstFull.TrimEnd('\', '/')) {
                        throw "zip entry escapes destination: $($entry.FullName)"
                    }
                    if ($entry.FullName.EndsWith('/') -or $entry.FullName.EndsWith('\')) {
                        [void][IO.Directory]::CreateDirectory($target)
                        continue
                    }
                    $parent = Split-Path -Parent $target
                    if ($parent -and -not [IO.Directory]::Exists($parent)) {
                        [void][IO.Directory]::CreateDirectory($parent)
                    }
                    if ($Replace -or -not [IO.File]::Exists($target)) {
                        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, [bool]$Replace)
                    }
                }
            } finally {
                $zip.Dispose()
            }
        }
        $exitCode = 0
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'archive-extract' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'archive extract'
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

function Get-SzaFileDoTextInfo {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$OnlyMixed,
        [switch]$OnlyIssues
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $argsList = [System.Collections.Generic.List[string]]::new()
        [void]$argsList.Add('text-info')
        [void]$argsList.Add($full)
        if ($OnlyMixed) { [void]$argsList.Add('--only-mixed') }
        if ($OnlyIssues) { [void]$argsList.Add('--only-issues') }
        $res = Invoke-SzaFileDoJson -Operation 'text-info' -Arguments $argsList.ToArray() -AllowExitCodes @(0) -NoStat
        if ($res.Available) {
            $way = 'filedo'
            $exitCode = $res.ExitCode
            if (-not $res.Ok) {
                throw "filedo text-info failed for '$Path' (exit $($res.ExitCode)): $($res.Friction)"
            }
            return $res.Json.data
        }

        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        $items = [System.Collections.Generic.List[object]]::new()
        $targets = if (Test-Path -LiteralPath $full -PathType Container) {
            @(Get-ChildItem -LiteralPath $full -Recurse -File)
        } elseif (Test-Path -LiteralPath $full -PathType Leaf) {
            @(Get-Item -LiteralPath $full)
        } else {
            @()
        }
        foreach ($f in $targets) {
            $raw = [IO.File]::ReadAllText($f.FullName)
            $hasCrLf = $raw.Contains("`r`n")
            $hasBareLf = ($raw -replace "`r`n", '').Contains("`n")
            $mixed = ($hasCrLf -and $hasBareLf)
            $eol = if ($mixed) { 'mixed' } elseif ($hasCrLf) { 'crlf' } elseif ($hasBareLf) { 'lf' } else { 'none' }
            if ($OnlyMixed -and -not $mixed) { continue }
            [void]$items.Add([pscustomobject]@{
                path     = $f.FullName
                lineEnd  = $eol
                mixedEol = $mixed
            })
        }
        return [pscustomobject]@{ files = $items.ToArray() }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'text-info' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'text-info'
    }
}

function Invoke-SzaFileDoReplaceText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Path,
        [Parameter(Mandatory)][string]$OldFile,
        [Parameter(Mandatory)][string]$NewFile,
        [string]$Expect = '',
        [switch]$DryRun
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $oldFull = ConvertTo-SzaFileDoFullPath $OldFile
        $newFull = ConvertTo-SzaFileDoFullPath $NewFile

        if (Test-SzaFileDoCliOperation 'replace-text') {
            $way = 'filedo'
            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('replace-text')
            foreach ($p in $Path) {
                [void]$argsList.Add((ConvertTo-SzaFileDoFullPath $p))
            }
            [void]$argsList.Add('--old-file')
            [void]$argsList.Add($oldFull)
            [void]$argsList.Add('--new-file')
            [void]$argsList.Add($newFull)
            if (-not [string]::IsNullOrWhiteSpace($Expect)) {
                [void]$argsList.Add('--expect')
                [void]$argsList.Add($Expect)
            }
            if ($DryRun) { [void]$argsList.Add('--dry-run') }
            $res = Invoke-SzaFileDoJson -Operation 'replace-text' -Arguments $argsList.ToArray() -AllowExitCodes @(0) -NoStat
            $exitCode = $res.ExitCode
            if (-not $res.Ok) {
                throw "filedo replace-text failed (exit $($res.ExitCode)): $($res.Friction)"
            }
            return $res.Json.data
        }

        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        $oldText = [IO.File]::ReadAllText($oldFull)
        $newText = [IO.File]::ReadAllText($newFull)
        $total = 0
        foreach ($p in $Path) {
            $full = ConvertTo-SzaFileDoFullPath $p
            $raw = [IO.File]::ReadAllText($full)
            $idx = 0
            $count = 0
            while (($idx = $raw.IndexOf($oldText, $idx, [System.StringComparison]::Ordinal)) -ge 0) {
                $count++
                $idx += $oldText.Length
            }
            if ($Expect -and $Expect -ne 'all') {
                $want = [int]$Expect
                if ($count -ne $want) {
                    throw "replace-text expected $want match(es) in '$p', found $count"
                }
            } elseif ($count -eq 0) {
                throw "replace-text found 0 matches in '$p'"
            }
            $total += $count
            if (-not $DryRun) {
                $updated = $raw.Replace($oldText, $newText)
                [IO.File]::WriteAllText($full, $updated, [Text.UTF8Encoding]::new($false))
            }
        }
        return [pscustomobject]@{ replacements = $total; dryRun = [bool]$DryRun }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'replace-text' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'replace-text'
    }
}

function Test-SzaFileDoHiddenUnderRoot {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][int]$RootLength,
        [Parameter(Mandatory)][hashtable]$Cache
    )
    $at = $Path
    while ($at -and $at.TrimEnd('\', '/').Length -gt $RootLength) {
        if (-not $Cache.ContainsKey($at)) {
            # An entry gone since it was listed is skipped as well.
            try { $Cache[$at] = ([IO.File]::GetAttributes($at) -band [IO.FileAttributes]::Hidden) -ne 0 } catch { $Cache[$at] = $true }
        }
        if ($Cache[$at]) { return $true }
        $at = [IO.Path]::GetDirectoryName($at)
    }
    return $false
}

function ConvertTo-SzaFileDoInfos {
    # Listed entries as [IO.FileInfo] (and [IO.DirectoryInfo] with -MarkContainer, which also sets PSIsContainer);
    # one gone since it was listed is skipped. The per-entry pass runs compiled where it can: interpreted, it costs
    # more than the listing itself (CANONR-0916).
    param(
        [Parameter(Mandatory)][string]$Root,
        [AllowNull()]$Entries,
        [switch]$SkipHidden,
        [switch]$MarkContainer
    )
    $paths = [string[]]@(foreach ($entry in @($Entries)) { if ($entry -and $entry.path) { $entry.path } })
    $fast = Get-SzaFileDoFast
    $infos = if ($null -ne $fast) {
        $fast::Infos($Root, $paths, [bool]$MarkContainer, [bool]$SkipHidden)
    } else {
        $rootLength = $Root.TrimEnd('\', '/').Length
        $hidden = @{}
        foreach ($path in $paths) {
            $itemPath = [IO.Path]::GetFullPath([IO.Path]::Combine($Root, $path))
            if ($SkipHidden -and (Test-SzaFileDoHiddenUnderRoot -Path $itemPath -RootLength $rootLength -Cache $hidden)) { continue }
            try {
                $info = [IO.FileInfo]::new($itemPath)
                if ($MarkContainer -and -not $info.Exists) { $info = [IO.DirectoryInfo]::new($itemPath) }
                if ($info.Exists) { $info }
            } catch { }
        }
    }
    if (-not $MarkContainer) { return $infos }
    foreach ($info in $infos) {
        $info.PSObject.Properties.Add([psnoteproperty]::new('PSIsContainer', $info -is [IO.DirectoryInfo]))
        $info
    }
}

function ConvertFrom-SzaFileDoIsoUtc {
    param($Value)
    if ($null -eq $Value -or "$Value" -eq '') { return $null }
    try {
        if ($Value -is [datetime]) { return ([datetime]$Value).ToUniversalTime() }
        return [DateTimeOffset]::Parse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).UtcDateTime
    } catch {
        return $null
    }
}

# `filedo list` of one folder through the resident `filedo mcp`, else as its own process (CANONR-0833).
# MCP `list` rejects `links` and `exclude-hidden`, so when -IncludeLinks is set and MCP reports skipped links
# (or omits skippedLinks), the call re-runs via CLI with `--links`.
function Invoke-SzaFileDoList {
    param(
        [Parameter(Mandatory)][string]$FullPath,
        [int]$Depth = 0,
        [string]$Filter = '',
        [Parameter(Mandatory)][string]$Type,
        [switch]$ExcludeHidden,
        [switch]$IncludeLinks,
        [switch]$FullWalk
    )
    $hasLinks = $IncludeLinks -and (Test-SzaFileDoCliOption -Operation 'list' -Option '--links')
    if (-not $FullWalk -and (Test-Path -LiteralPath 'Function:\Invoke-SzaFileDoMcpList')) {
        $res = Invoke-SzaFileDoMcpList -FullPath $FullPath -Depth $Depth -Filter $Filter -Type $Type
        if ($null -ne $res) {
            $needsLinkRetry = $false
            if ($hasLinks -and $res.Ok -and $res.ExitCode -eq 0) {
                $nums = if ($res.Json -and $res.Json.PSObject.Properties['numbers']) { $res.Json.numbers } else { $null }
                if ($null -eq $nums -or -not $nums.PSObject.Properties['skippedLinks'] -or [int]$nums.skippedLinks -gt 0) {
                    $needsLinkRetry = $true
                }
            }
            if (-not $needsLinkRetry) { return $res }
        }
    }
    $argsList = @('list', $FullPath)
    if ($FullWalk -and (Test-SzaFileDoCliOption -Operation 'list' -Option '--full-walk')) { $argsList += '--full-walk' }
    if ($Depth -gt 0) { $argsList += @('--depth', "$Depth") }
    if ($Filter -and $Filter -ne '*') { $argsList += @('--name', $Filter) }
    $argsList += @('--type', $Type)
    if ($ExcludeHidden -and (Test-SzaFileDoCliOption -Operation 'list' -Option '--exclude-hidden')) { $argsList += '--exclude-hidden' }
    if ($hasLinks) { $argsList += '--links' }
    return Invoke-SzaFileDoJson -Operation 'list' -Arguments $argsList -AllowExitCodes @(0, 11) -NoStat
}

function Get-SzaFileDoChildFiles {
    <#
    .SYNOPSIS
        Files in -Path matching -Filter (optionally recursive) as [IO.FileInfo], using `filedo list`
        and falling back to Get-ChildItem when FileDO is unavailable or an older build lacks direct-walk flags.
    .DESCRIPTION
        Reads [IO.FileInfo] for the returned paths so callers keep sub-second LastWriteTime/Length
        parity with Get-ChildItem (filedo:FILEDO-1106). Passes `--exclude-hidden` on CLI when advertised
        (FILEDO-1132) and filters hidden entries client-side on MCP or older builds. Older builds without
        `--exclude-hidden`/`--links` still fall back to Get-ChildItem with reason `no-service`.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$Filter = '*',
        [switch]$Recurse,
        [switch]$IncludeHidden
    )
    $full = ConvertTo-SzaFileDoFullPath $Path
    if (-not [IO.Directory]::Exists($full)) { return @() }
    $statStep = if ($Recurse) { 'list-files-recurse' } else { 'list-files' }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $svcRunning = Test-SzaFileDoService
        $canWalk = Test-SzaFileDoListCanWalkWithoutService
        if (-not $svcRunning -and -not $canWalk) {
            $reason = 'no-service'
        } elseif (-not (Test-SzaFileDoCliOperation 'list')) {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        } else {
            try {
                $depth = if ($Recurse) { 0 } else { 1 }
                $hasExcludeHidden = (-not $IncludeHidden) -and (Test-SzaFileDoCliOption -Operation 'list' -Option '--exclude-hidden')
                $forceWalk = ($env:FILEDO_CLI_NO_SERVICE -eq '1')
                $res = Invoke-SzaFileDoList -FullPath $full -Depth $depth -Filter $Filter -Type 'file' -ExcludeHidden:(-not $IncludeHidden) -FullWalk:$forceWalk
                if ($res.Available -and $res.ExitCode -eq 11) {
                    $way = 'filedo'
                    $exitCode = 11
                    return @()
                }
                if ($res.Ok -and $res.ExitCode -eq 0 -and -not $res.Json.data.truncated -and -not $res.Json.data.incomplete -and [int]$res.Json.numbers.unreadableEntries -eq 0) {
                    $way = 'filedo'
                    $exitCode = 0
                    $usedMcp = [bool]($res.PSObject.Properties['Via'] -and $res.Via -eq 'mcp')
                    if ($usedMcp) { $reason = 'mcp' }
                    $needHiddenCheck = (-not $IncludeHidden) -and ($usedMcp -or -not $hasExcludeHidden)
                    return @(ConvertTo-SzaFileDoInfos -Root $full -Entries $res.Json.data.files -SkipHidden:$needHiddenCheck)
                }
                $reason = if ($res.Ok) { 'partial-result' } else { 'filedo-failed' }
            } catch {
                $reason = 'error'
                Write-Warning "[filedo-cli] list of '$Path' fell back to native: $($_.Exception.Message)"
            }
        }
        $way = 'fallback'
        $exitCode = 0
        if ($Recurse) {
            return @(Get-ChildItem -LiteralPath $full -Filter $Filter -Recurse -File -Force:$IncludeHidden -ErrorAction SilentlyContinue)
        }
        return @(Get-ChildItem -LiteralPath $full -Filter $Filter -File -Force:$IncludeHidden -ErrorAction SilentlyContinue)
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step $statStep -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'list'
    }
}

function Get-SzaFileDoChildDirectories {
    <#
    .SYNOPSIS
        Immediate child directory full paths of -Path (including junctions, matching Get-ChildItem)
        using `filedo list --depth 1 --type dir`, and native [IO.Directory]::EnumerateDirectories otherwise.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$Filter = '',
        [switch]$IncludeHidden
    )
    $full = ConvertTo-SzaFileDoFullPath $Path
    if (-not [IO.Directory]::Exists($full)) { return @() }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $svcRunning = Test-SzaFileDoService
        $canWalk = Test-SzaFileDoListCanWalkWithoutService
        if (-not $svcRunning -and -not $canWalk) {
            $reason = 'no-service'
        } elseif (-not (Test-SzaFileDoCliOperation 'list')) {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        } else {
            try {
                $hasExcludeHidden = (-not $IncludeHidden) -and (Test-SzaFileDoCliOption -Operation 'list' -Option '--exclude-hidden')
                $forceWalk = ($env:FILEDO_CLI_NO_SERVICE -eq '1')
                $res = Invoke-SzaFileDoList -FullPath $full -Depth 1 -Filter $Filter -Type 'dir' -ExcludeHidden:(-not $IncludeHidden) -IncludeLinks -FullWalk:$forceWalk
                if ($res.Available -and $res.ExitCode -eq 11) {
                    $way = 'filedo'
                    $exitCode = 11
                    return @()
                }
                if ($res.Ok -and $res.ExitCode -eq 0 -and -not $res.Json.data.truncated -and -not $res.Json.data.incomplete -and [int]$res.Json.numbers.unreadableEntries -eq 0) {
                    $way = 'filedo'
                    $exitCode = 0
                    $usedMcp = [bool]($res.PSObject.Properties['Via'] -and $res.Via -eq 'mcp')
                    if ($usedMcp) { $reason = 'mcp' }
                    $needHiddenCheck = (-not $IncludeHidden) -and ($usedMcp -or -not $hasExcludeHidden)
                    $rootLength = $full.TrimEnd('\', '/').Length
                    $hidden = @{}
                    $found = [System.Collections.Generic.List[string]]::new()
                    foreach ($entry in @($res.Json.data.entries)) {
                        if (-not $entry -or -not $entry.path) { continue }
                        $dirPath = [IO.Path]::GetFullPath([IO.Path]::Combine($full, [string]$entry.path))
                        if ($needHiddenCheck -and (Test-SzaFileDoHiddenUnderRoot -Path $dirPath -RootLength $rootLength -Cache $hidden)) { continue }
                        [void]$found.Add($dirPath)
                    }
                    return $found.ToArray()
                }
                $reason = if ($res.Ok) { 'partial-result' } else { 'filedo-failed' }
            } catch {
                $reason = 'error'
                Write-Warning "[filedo-cli] dir list of '$Path' fell back to native: $($_.Exception.Message)"
            }
        }
        $way = 'fallback'
        $exitCode = 0
        $pattern = if ($Filter) { $Filter } else { '*' }
        $out = [System.Collections.Generic.List[string]]::new()
        foreach ($dirPath in [IO.Directory]::EnumerateDirectories($full, $pattern)) {
            if (-not $IncludeHidden) {
                try {
                    if (([IO.File]::GetAttributes($dirPath) -band [IO.FileAttributes]::Hidden) -ne 0) { continue }
                } catch { continue }
            }
            [void]$out.Add($dirPath)
        }
        return $out.ToArray()
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'list-dirs' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'list'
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
            if (Test-Path -LiteralPath 'Function:\Invoke-SzaFileDoMcpProcesses') {
                $mcpName = if ($Name -and -not $filterHere) { $queryName } else { '' }
                $res = Invoke-SzaFileDoMcpProcesses -ProcessId $ProcessId -Name $mcpName -Details:$Details
                if ($null -ne $res) { $reason = 'mcp' }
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

function New-SzaFileDoDirectory {
    <#
    .SYNOPSIS
        Ensures directory -Path exists via `filedo mkdir [--permanent] --json`, falling back to
        [IO.Directory]::CreateDirectory when FileDO is unavailable or disabled.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$Permanent
    )
    $full = ConvertTo-SzaFileDoFullPath $Path
    if ([IO.Directory]::Exists($full)) { return }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        if (Test-SzaFileDoCliOperation 'mkdir') {
            $way = 'filedo'
            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('mkdir')
            [void]$argsList.Add($full)
            if ($Permanent) { [void]$argsList.Add('--permanent') }
            $res = Invoke-SzaFileDoJson -Operation 'mkdir' -Arguments $argsList.ToArray() -AllowExitCodes @(0) -NoStat
            $exitCode = $res.ExitCode
            if (-not $res.Ok) {
                throw "filedo mkdir failed for '$Path' (exit $($res.ExitCode)): $($res.Friction)"
            }
            return
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        [void][IO.Directory]::CreateDirectory($full)
        $exitCode = 0
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'mkdir' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'mkdir'
    }
}

function Get-SzaFileDoFileInfo {
    <#
    .SYNOPSIS
        Returns size and modification time for one path via `filedo <path> info --json` (or $null
        when absent), falling back to [IO.FileInfo].
    .DESCRIPTION
        FileDO `info` emits `modTime` truncated to whole seconds (filedo:FILEDO-1106), so callers
        requiring sub-second timestamps must keep native [IO.File]::GetLastWriteTimeUtc.
        `SizeBytes` is exact.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        if (Test-SzaFileDoCliOperation 'info') {
            $way = 'filedo'
            $res = Invoke-SzaFileDoJson -Operation 'info' -Arguments @($full, 'info') -AllowExitCodes @(0, 11) -NoStat
            $exitCode = $res.ExitCode
            if ($res.ExitCode -eq 11) { return $null }
            if (-not $res.Ok -or -not $res.Json -or -not $res.Json.data) {
                throw "filedo info failed for '$Path' (exit $($res.ExitCode)): $($res.Friction)"
            }
            $d = $res.Json.data
            $sz = if ($d.PSObject.Properties['sizeBytes'] -and $null -ne $d.sizeBytes) { [long]$d.sizeBytes } else { 0L }
            $mt = if ($d.PSObject.Properties['modTime']) { ConvertFrom-SzaFileDoIsoUtc $d.modTime } else { $null }
            $prodVerText = $null
            $fileVerText = $null
            if ($d.PSObject.Properties['binary'] -and $null -ne $d.binary) {
                $bp = $d.binary.PSObject.Properties
                if ($bp['productVersionText']) { $prodVerText = [string]$d.binary.productVersionText }
                if ($bp['fileVersionText']) { $fileVerText = [string]$d.binary.fileVersionText }
            }
            return [pscustomobject]@{
                Path               = $full
                SizeBytes          = $sz
                ModTimeUtc         = $mt
                ExactTime          = $false
                ProductVersionText = $prodVerText
                FileVersionText    = $fileVerText
            }
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        if (-not [IO.File]::Exists($full) -and -not [IO.Directory]::Exists($full)) {
            $exitCode = 11
            return $null
        }
        $fi = [IO.FileInfo]::new($full)
        $sz = if ($fi.Exists) { [long]$fi.Length } else { 0L }
        $mt = if ($fi.Exists) { $fi.LastWriteTimeUtc } else { [IO.Directory]::GetLastWriteTimeUtc($full) }
        $prodVerText = $null
        $fileVerText = $null
        if ($fi.Exists -and $fi.Extension -iin @('.exe', '.dll', '.sys', '.ocx')) {
            try {
                $vi = [Diagnostics.FileVersionInfo]::GetVersionInfo($full)
                $prodVerText = $vi.ProductVersion
                $fileVerText = $vi.FileVersion
            } catch { }
        }
        $exitCode = 0
        return [pscustomobject]@{
            Path               = $full
            SizeBytes          = $sz
            ModTimeUtc         = $mt
            ExactTime          = $true
            ProductVersionText = $prodVerText
            FileVersionText    = $fileVerText
        }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'info' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'info'
    }
}

# Many files with one call (CANONR-0818). A loop over files calls Add-SzaFileDoTextCache once; Get-SzaFileDoText,
# Get-SzaFileDoTextLines and Get-SzaFileDoTextExact then answer from the store while the file's size and write
# time are unchanged. Only that call fills the store, so a read outside such a loop behaves as before. The store
# is global: the scripts of one process share it.

function Get-SzaFileDoStoredText {
    param([Parameter(Mandatory)][string]$FullPath)
    $store = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoTextStore')
    if ($null -eq $store -or -not (Test-SzaFileDoCliOperation 'read-text')) { return $null }
    $entry = $null
    if (-not $store.Map.TryGetValue($FullPath, [ref]$entry)) { return $null }
    $fi = [IO.FileInfo]::new($FullPath)
    if ($fi.Exists -and $fi.Length -eq $entry.Length -and $fi.LastWriteTimeUtc.Ticks -eq $entry.Ticks) { return $entry }
    [void]$store.Map.Remove($FullPath)
    return $null
}

function Set-SzaFileDoStoredText {
    # Seeds the in-process FileDO text store from a text already read through FileDO (auto-invalidated on Length/Ticks change).
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [bool]$HasBom = $false
    )
    try {
        if (-not (Test-SzaFileDoCliOperation 'read-text')) { return }
        $full = ConvertTo-SzaFileDoFullPath $Path
        $fi = [IO.FileInfo]::new($full)
        if (-not $fi.Exists -or $fi.Length -gt 16MB) { return }
        $comparer = if ($env:OS -eq 'Windows_NT') { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
        $store = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoTextStore')
        if ($null -eq $store -or $store.Chars -gt 64MB) {
            $store = @{ Map = [Collections.Generic.Dictionary[string, object]]::new($comparer); Chars = [long]0 }
            $global:SzaFileDoTextStore = $store
        }
        $store.Map[$full] = [pscustomobject]@{
            Text   = $Text
            HasBom = $HasBom
            Length = $fi.Length
            Ticks  = $fi.LastWriteTimeUtc.Ticks
        }
        $store.Chars += $Text.Length
    } catch { }
}

function ConvertTo-SzaFileDoLines {
    # The lines `read-text` numbers: CRLF, LF and CR end a line, a final one adds none, an empty file has none.
    param([AllowEmptyString()][string]$Text)
    if ($Text.Length -eq 0) { return @() }
    $t = $Text.Replace("`r`n", "`n").Replace("`r", "`n")
    if ($t.Length -gt 0 -and $t[$t.Length - 1] -eq [char]10) { $t = $t.Substring(0, $t.Length - 1) }
    return $t.Split([char]10)
}

function Add-SzaFileDoTextCache {
    <#
    .SYNOPSIS
        Reads many text files with one `filedo read-text` call and holds their exact texts for the three readers.
    .DESCRIPTION
        Call it once before a loop that reads the files. A path that is absent, already held, over 16 MiB, not clean
        UTF-8 or not read by the call is left to the single read. Does nothing where FileDO cannot do this (disabled,
        absent, no --only or --keep-eol). Never throws. A build that declares --items-from takes a list file; an
        older one takes the files as arguments, in groups that fit the command line.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyCollection()][AllowEmptyString()][string[]]$Path)
    try {
        if ($null -eq $Path -or $Path.Count -lt 2) { return }
        if (-not (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--keep-eol') -or
            -not (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--only')) { return }
        $comparer = if ($env:OS -eq 'Windows_NT') { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
        $store = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoTextStore')
        if ($null -eq $store -or $store.Chars -gt 64MB) {
            # A long-lived worker: start over rather than grow without a bound.
            $store = @{ Map = [Collections.Generic.Dictionary[string, object]]::new($comparer); Chars = [long]0 }
            $global:SzaFileDoTextStore = $store
        }

        $wanted = [Collections.Generic.Dictionary[string, object]]::new($comparer)
        foreach ($p in $Path) {
            if ([string]::IsNullOrWhiteSpace($p)) { continue }
            try { $full = ConvertTo-SzaFileDoFullPath $p; $fi = [IO.FileInfo]::new($full) } catch { continue }
            if (-not $fi.Exists -or $fi.Length -gt 16MB -or $wanted.ContainsKey($full)) { continue }
            $held = $null
            if ($store.Map.TryGetValue($full, [ref]$held) -and $held.Length -eq $fi.Length -and $held.Ticks -eq $fi.LastWriteTimeUtc.Ticks) { continue }
            # Size and time are taken before the read: a write during it makes the entry stale, never wrong.
            $wanted[$full] = @{ Length = $fi.Length; Ticks = $fi.LastWriteTimeUtc.Ticks }
        }
        if ($wanted.Count -lt 2) { return }

        # --max-bytes counts the output of all files of one call, so a group is bounded by their bytes too.
        $asList = Test-SzaFileDoCliOption -Operation 'read-text' -Option '--items-from'
        $groups = [Collections.Generic.List[object]]::new()
        $group = [Collections.Generic.List[string]]::new()
        $bytes = [long]0
        $chars = 0
        foreach ($full in $wanted.Keys) {
            $length = [long]$wanted[$full].Length
            if ($group.Count -gt 0 -and (($bytes + $length) -gt 16MB -or
                    (-not $asList -and ($group.Count -ge 300 -or ($chars + $full.Length + 3) -gt 30000)))) {
                $groups.Add($group.ToArray()); $group.Clear(); $bytes = 0; $chars = 0
            }
            $group.Add($full); $bytes += $length; $chars += $full.Length + 3
        }
        if ($group.Count -gt 0) { $groups.Add($group.ToArray()) }

        foreach ($names in $groups) {
            $listFile = ''
            try {
                $argsList = [Collections.Generic.List[string]]::new()
                $argsList.Add('read-text')
                if ($asList) {
                    $listFile = [IO.Path]::GetTempFileName()
                    [IO.File]::WriteAllLines($listFile, [string[]]$names, [Text.UTF8Encoding]::new($false))
                    $argsList.Add('--items-from'); $argsList.Add($listFile)
                } else {
                    $argsList.AddRange([string[]]$names)
                }
                $argsList.AddRange([string[]]@('--only', 'text', '--keep-eol', '--max-bytes', '64MB'))
                # A file that cannot be read makes the call exit non-zero; the others are in the answer all the same.
                $res = Invoke-SzaFileDoJson -Operation 'read-text' -Arguments $argsList.ToArray() -AllowExitCodes @(0, 2, 10, 11, 12, 14, 15) -Step 'read-text-set'
            } finally {
                if ($listFile -and [IO.File]::Exists($listFile)) { [IO.File]::Delete($listFile) }
            }
            if (-not $res.Json -or -not $res.Json.PSObject.Properties['data'] -or $null -eq $res.Json.data) { continue }
            $data = $res.Json.data
            # One file is answered as `data` itself.
            $parts = @(if ($data.PSObject.Properties['parts']) { $data.parts } else { $data })
            foreach ($part in $parts) {
                $props = $part.PSObject.Properties
                # A text that reads as a date comes back as [datetime] from ConvertFrom-Json and is not held.
                if ($props['error'] -or -not $props['path'] -or -not $props['text'] -or $part.text -isnot [string]) { continue }
                if (($props['hasBroken'] -and $part.hasBroken) -or ($props['truncated'] -and $part.truncated)) { continue }
                if (-not $props['encoding'] -or [string]$part.encoding.name -notin @('utf-8', 'ascii')) { continue }
                $full = [string]$part.path
                if (-not $wanted.ContainsKey($full)) { continue }
                $store.Map[$full] = [pscustomobject]@{
                    Text   = [string]$part.text
                    HasBom = [bool]$part.encoding.bom
                    Length = $wanted[$full].Length
                    Ticks  = $wanted[$full].Ticks
                }
                $store.Chars += $part.text.Length
            }
        }
    } catch {
        Write-Warning "[filedo-cli] reading a set of files fell back to single reads: $($_.Exception.Message)"
    }
}

function Get-SzaFileDoTextLines {
    <#
    .SYNOPSIS
        Reads a UTF-8 text file (or its first -Head / last -Tail lines) as [string[]] via
        `filedo read-text`, falling back to Get-Content / [IO.File]::ReadAllLines.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [int]$Head = 0,
        [int]$Tail = 0
    )
    $stored = Get-SzaFileDoStoredText (ConvertTo-SzaFileDoFullPath $Path)
    if ($null -ne $stored) {
        $lines = [string[]]@(ConvertTo-SzaFileDoLines $stored.Text)
        if ($Head -gt 0) { return [string[]]@($lines | Select-Object -First $Head) }
        if ($Tail -gt 0) { return [string[]]@($lines | Select-Object -Last $Tail) }
        return $lines
    }
    $statStep = if ($Head -gt 0) { 'read-text-head' } elseif ($Tail -gt 0) { 'read-text-tail' } else { 'read-text' }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $binaryFallback = $false
        if (Test-SzaFileDoCliOperation 'read-text') {
            $way = 'filedo'
            $limit = [long]0
            if ($Head -le 0 -and $Tail -le 0) {
                try {
                    $fileLen = [IO.FileInfo]::new($full).Length
                    if ($fileLen -gt 1048576) { $limit = [long]($fileLen + 4096) }
                } catch { }
            }
            $res = $null
            if (Test-Path -LiteralPath 'Function:\Invoke-SzaFileDoMcpReadText') {
                $res = Invoke-SzaFileDoMcpReadText -FullPath $full -Head $Head -Tail $Tail -MaxBytes $limit -AllowExitCodes @(0, 10)
            }
            $usedMcp = ($null -ne $res)
            if (-not $usedMcp) {
                $argsList = [System.Collections.Generic.List[string]]::new()
                [void]$argsList.Add('read-text')
                [void]$argsList.Add($full)
                if ($Head -gt 0) {
                    [void]$argsList.Add('--head')
                    [void]$argsList.Add([string]$Head)
                } elseif ($Tail -gt 0) {
                    [void]$argsList.Add('--tail')
                    [void]$argsList.Add([string]$Tail)
                } elseif ($limit -gt 0) {
                    [void]$argsList.Add('--max-bytes')
                    [void]$argsList.Add([string]$limit)
                }
                $res = Invoke-SzaFileDoJson -Operation 'read-text' -Arguments $argsList.ToArray() -AllowExitCodes @(0, 10) -NoStat
            }
            $exitCode = $res.ExitCode
            if ($res.ExitCode -eq 10 -and $res.Json -and $res.Json.PSObject.Properties['reason'] -and [string]$res.Json.reason -eq 'binary-file') {
                $binaryFallback = $true
                $way = 'fallback'
                $reason = 'binary-file'
                $exitCode = 0
            } elseif (-not $res.Ok -or $res.ExitCode -ne 0 -or -not $res.Json -or -not $res.Json.data -or (-not $res.Json.data.PSObject.Properties['lines'] -and -not ($usedMcp -and $res.Json.data.PSObject.Properties['text']))) {
                if ($usedMcp) { $reason = 'mcp' }
                $msg = if ($res.Friction) { $res.Friction } elseif ($res.Json -and $res.Json.PSObject.Properties['message']) { [string]$res.Json.message } else { '' }
                throw "filedo read-text failed for '$Path' (exit $($res.ExitCode)): $msg"
            } else {
                if ($usedMcp) { $reason = 'mcp' }
                if ($res.Json.data.PSObject.Properties['lines']) {
                    return [string[]]@($res.Json.data.lines)
                }
                if ($res.Json.data.PSObject.Properties['selectedLines'] -and [int]$res.Json.data.selectedLines -eq 0) {
                    return [string[]]@()
                }
                return [string[]]([string]$res.Json.data.text).Split([char]10)
            }
        }
        if (-not $binaryFallback) { $reason = Get-SzaFileDoFallbackReason 'op-missing' }
        $exitCode = 0
        if ($Head -gt 0) {
            return [string[]]@(Get-Content -LiteralPath $full -TotalCount $Head -Encoding UTF8)
        }
        if ($Tail -gt 0) {
            return [string[]]@(Get-Content -LiteralPath $full -Tail $Tail -Encoding UTF8)
        }
        # Shared with a writer: the callers read logs a robot is still appending.
        $reader = [IO.StreamReader]::new([IO.FileStream]::new($full, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite), [Text.Encoding]::UTF8)
        try {
            $all = [Collections.Generic.List[string]]::new()
            while ($null -ne ($line = $reader.ReadLine())) { $all.Add($line) }
            return [string[]]$all.ToArray()
        } finally { $reader.Dispose() }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step $statStep -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'read-text'
    }
}

function Get-SzaFileDoChildItems {
    <#
    .SYNOPSIS
        Immediate child files and directories of -Path matching -Filter (including junctions, matching
        Get-ChildItem) as [IO.FileInfo]/[IO.DirectoryInfo], using `filedo list --depth 1 --type all`
        and falling back to Get-ChildItem when FileDO is unavailable or an older build lacks direct-walk flags.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$Filter = '*',
        [switch]$IncludeHidden
    )
    $full = ConvertTo-SzaFileDoFullPath $Path
    if (-not [IO.Directory]::Exists($full)) { return @() }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $svcRunning = Test-SzaFileDoService
        $canWalk = Test-SzaFileDoListCanWalkWithoutService
        if (-not $svcRunning -and -not $canWalk) {
            $reason = 'no-service'
        } elseif (-not (Test-SzaFileDoCliOperation 'list')) {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        } else {
            try {
                $hasExcludeHidden = (-not $IncludeHidden) -and (Test-SzaFileDoCliOption -Operation 'list' -Option '--exclude-hidden')
                $forceWalk = ($env:FILEDO_CLI_NO_SERVICE -eq '1')
                $res = Invoke-SzaFileDoList -FullPath $full -Depth 1 -Filter $Filter -Type 'all' -ExcludeHidden:(-not $IncludeHidden) -IncludeLinks -FullWalk:$forceWalk
                if ($res.Available -and $res.ExitCode -eq 11) {
                    $way = 'filedo'
                    $exitCode = 11
                    return @()
                }
                if ($res.Ok -and $res.ExitCode -eq 0 -and -not $res.Json.data.truncated -and -not $res.Json.data.incomplete -and [int]$res.Json.numbers.unreadableEntries -eq 0) {
                    $way = 'filedo'
                    $exitCode = 0
                    $usedMcp = [bool]($res.PSObject.Properties['Via'] -and $res.Via -eq 'mcp')
                    if ($usedMcp) { $reason = 'mcp' }
                    $needHiddenCheck = (-not $IncludeHidden) -and ($usedMcp -or -not $hasExcludeHidden)
                    return @(ConvertTo-SzaFileDoInfos -Root $full -Entries $res.Json.data.entries -SkipHidden:$needHiddenCheck -MarkContainer)
                }
                $reason = if ($res.Ok) { 'partial-result' } else { 'filedo-failed' }
            } catch {
                $reason = 'error'
                Write-Warning "[filedo-cli] mixed list of '$Path' fell back to native: $($_.Exception.Message)"
            }
        }
        $way = 'fallback'
        $exitCode = 0
        return @(Get-ChildItem -LiteralPath $full -Filter $Filter -Force:$IncludeHidden -ErrorAction SilentlyContinue)
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'list-items' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'list'
    }
}

function Get-SzaFileDoListingSet {
    <#
    .SYNOPSIS
        Several listings at once. Each query is @{ Path; Filter; Type = 'file' (default) | 'dir'; Recurse; IncludeHidden };
        element N of the answer is what Get-SzaFileDoChildFiles or Get-SzaFileDoChildDirectories returns for query N.
    .DESCRIPTION
        One `filedo chain --with-data` answers up to 20 queries for one process start (CANONR-0808, FILEDO-1196).
        A query it does not answer in full is asked by itself, as is everything where FileDO cannot do this:
        no service, a build without `--with-data`, a brace in a path or filter, a cut answer. -Recurse applies to
        files only. Assign the result: `$found = Get-SzaFileDoListingSet -Query $queries`.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][hashtable[]]$Query)
    $answers = [object[]]::new($Query.Count)
    if ($Query.Count -gt 1 -and (Test-SzaFileDoService) -and (Test-SzaFileDoCliOption 'chain' '--with-data')) {
        # A brace would be read as a reference to an earlier step; a missing folder is answered without FileDO.
        $asked = @(for ($i = 0; $i -lt $Query.Count; $i++) {
                if ("$($Query[$i]['Path'])$($Query[$i]['Filter'])" -match '[{}]') { continue }
                if ([IO.Directory]::Exists((ConvertTo-SzaFileDoFullPath $Query[$i]['Path']))) { $i } else { $answers[$i] = @() }
            })
        for ($from = 0; $from -lt $asked.Count; $from += 20) {
            $part = @($asked[$from..([Math]::Min($from + 20, $asked.Count) - 1)])
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $steps = @(foreach ($i in $part) {
                    $q = $Query[$i]
                    $line = @('list', (ConvertTo-SzaFileDoFullPath $q['Path']))
                    if ($q['Type'] -eq 'dir' -or -not $q['Recurse']) { $line += @('--depth', '1') }
                    if ($q['Filter'] -and $q['Filter'] -ne '*') { $line += @('--name', [string]$q['Filter']) }
                    $line += @('--type', $(if ($q['Type'] -eq 'dir') { 'dir' } else { 'file' }), 'nohist')
                    @{ args = $line }
                })
            $file = [IO.Path]::GetTempFileName()
            try {
                [IO.File]::WriteAllText($file, (ConvertTo-Json -InputObject $steps -Depth 4), [Text.UTF8Encoding]::new($false))
                # A step that matches nothing (11) makes the chain itself exit non-zero; the steps are read one by one.
                $res = Invoke-SzaFileDoJson -Operation 'chain' -Arguments @('chain', '--file', $file, '--continue-on-error', '--with-data') -AllowExitCodes @(0, 1, 11) -NoStat
            } catch {
                Write-Warning "[filedo-cli] listing set fell back to single calls: $($_.Exception.Message)"
                break
            } finally {
                [IO.File]::Delete($file)
            }
            if (-not $res.Ok -or -not $res.Json.PSObject.Properties['data'] -or -not $res.Json.data.PSObject.Properties['steps']) { break }
            foreach ($step in @($res.Json.data.steps)) {
                $i = $part[$step.step - 1]
                if ($step.exitCode -eq 11) { $answers[$i] = @(); continue }
                if ($step.exitCode -ne 0 -or -not $step.PSObject.Properties['data']) { continue }
                $data = $step.data
                if ($data.PSObject.Properties['dataCut'] -or ($data.PSObject.Properties['truncated'] -and $data.truncated) -or ($data.PSObject.Properties['incomplete'] -and $data.incomplete)) { continue }
                $q = $Query[$i]
                $isDir = $q['Type'] -eq 'dir'
                $full = ConvertTo-SzaFileDoFullPath $q['Path']
                if (-not $isDir) {
                    $answers[$i] = @(ConvertTo-SzaFileDoInfos -Root $full -Entries $data.files -SkipHidden:(-not $q['IncludeHidden']))
                    continue
                }
                $rootLength = $full.TrimEnd('\', '/').Length
                $hidden = @{}
                $answers[$i] = @(foreach ($entry in @($data.entries)) {
                        if (-not $entry -or -not $entry.path) { continue }
                        $itemPath = [IO.Path]::GetFullPath([IO.Path]::Combine($full, [string]$entry.path))
                        if (-not $q['IncludeHidden'] -and (Test-SzaFileDoHiddenUnderRoot -Path $itemPath -RootLength $rootLength -Cache $hidden)) { continue }
                        $itemPath
                    })
            }
            Write-SzaFileDoStatRecord -Step 'list-set' -Way 'filedo' -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $res.ExitCode -Operation 'chain'
        }
    }
    for ($i = 0; $i -lt $Query.Count; $i++) {
        if ($null -ne $answers[$i]) { continue }
        $q = $Query[$i]
        $single = @{ Path = $q['Path']; IncludeHidden = [bool]$q['IncludeHidden'] }
        if ($q['Filter']) { $single['Filter'] = $q['Filter'] }
        $answers[$i] = @(if ($q['Type'] -eq 'dir') { Get-SzaFileDoChildDirectories @single } else { Get-SzaFileDoChildFiles @single -Recurse:([bool]$q['Recurse']) })
    }
    return , $answers
}

function ConvertFrom-SzaFileDoReadTextData {
    # Reconstructs exact text when FileDO reports uniform UTF-8 LF/CRLF/none endings with no broken bytes.
    # Returns @{ Exact = $true; Text = ...; HasBom = ...; LineEndings = ...; Mixed = ... } or @{ Exact = $false; Reason = ... }.
    param([Parameter(Mandatory)]$Data)
    $props = $Data.PSObject.Properties
    $hasBom = $false
    $encName = ''
    if ($props['encoding'] -and $null -ne $Data.encoding) {
        $ep = $Data.encoding.PSObject.Properties
        if ($ep['bom']) { $hasBom = [bool]$Data.encoding.bom }
        if ($ep['name']) { $encName = ([string]$Data.encoding.name).ToLowerInvariant() }
    }
    $mixed = [bool]($props['mixed'] -and $Data.mixed)
    $hasBroken = [bool]($props['hasBroken'] -and $Data.hasBroken)
    $le = if ($props['lineEndings']) { ([string]$Data.lineEndings).ToLowerInvariant() } else { 'none' }
    $trail = if ($props['trailingNewline']) { ([string]$Data.trailingNewline).ToLowerInvariant() } else { 'none' }
    if ($encName -and $encName -ne 'utf-8' -and $encName -ne 'ascii') {
        return [pscustomobject]@{ Exact = $false; Reason = 'encoding-fallback' }
    }
    if ($hasBroken) {
        return [pscustomobject]@{ Exact = $false; Reason = 'utf8-broken' }
    }
    if ($mixed) {
        return [pscustomobject]@{ Exact = $false; Reason = 'eol-mixed' }
    }
    if (($le -notin @('lf', 'crlf', 'none')) -or ($trail -notin @('lf', 'crlf', 'none'))) {
        return [pscustomobject]@{ Exact = $false; Reason = 'eol-cr' }
    }
    $text = [string]$Data.text
    if ($le -eq 'crlf') {
        $text = $text.Replace("`n", "`r`n")
    }
    if ($trail -eq 'crlf') {
        $text += "`r`n"
    } elseif ($trail -eq 'lf') {
        $text += "`n"
    }
    return [pscustomobject]@{
        Exact       = $true
        Text        = $text
        HasBom      = $hasBom
        LineEndings = $le
        Mixed       = $false
        Reason      = ''
    }
}

function Get-SzaFileDoText {
    <#
    .SYNOPSIS
        Reads a UTF-8 text file as [string] via `filedo read-text`, falling back to [IO.File]::ReadAllText.
        -NormalizeEol normalizes CRLF/CR to LF while preserving whether a trailing newline was present.
        -PreserveEol keeps exact mixed/CR/CRLF/LF EOLs on builds with `--keep-eol --only`, keeping legacy
        reconstruction only for older builds or MCP responses.
        -StrictUtf8 passes `--encoding utf-8` when advertised and throws on invalid UTF-8.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$NormalizeEol,
        [switch]$PreserveEol,
        [switch]$StrictUtf8,
        [int]$MaxBytes = 0
    )
    $prior = $null
    $session = $ExecutionContext.SessionState.PSVariable
    if ($MaxBytes -le 0 -and $null -eq $session.GetValue('global:SzaFileDoTextStore') -and $null -ne ($cli = Resolve-SzaFileDoCli) -and
        $null -ne ($fast = Get-SzaFileDoFast)) {
        # A plain read counts towards the resident server and goes to it once that is due.
        $after = if ($PreserveEol -or $StrictUtf8) { 0 } else { $fast::McpThreshold([int]$session.GetValue('global:SzaFileDoMcpAfter')) }
        $count = if ($after -gt 0) { [int]$session.GetValue('global:SzaFileDoSingleReadCount') + 1 } else { 0 }
        if ($after -le 0 -or ($count -lt $after -and $null -eq $session.GetValue('global:SzaFileDoMcpClient'))) {
            $prior = $fast::ReadText($cli, $PWD.ProviderPath, $Path, $PreserveEol, $NormalizeEol, $StrictUtf8)
            if ($null -ne $prior) {
                if ($after -gt 0) { $global:SzaFileDoSingleReadCount = $count }
                if ($prior.Ok) { return $prior.Text }
            }
        }
    }
    return Read-SzaFileDoTextFull @PSBoundParameters -Prior $prior
}

function Read-SzaFileDoNativeText {
    param(
        [Parameter(Mandatory)][string]$FullPath,
        [bool]$StrictUtf8 = $false
    )
    $fs = [IO.FileStream]::new($FullPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try {
        $sr = [IO.StreamReader]::new($fs, [Text.UTF8Encoding]::new($false, $StrictUtf8), $true)
        try { return $sr.ReadToEnd() } finally { $sr.Dispose() }
    } finally {
        $fs.Dispose()
    }
}

function Read-SzaFileDoTextFull {
    # Get-SzaFileDoText in full. -Prior is the fast path's run when its answer was not a clean success.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$NormalizeEol,
        [switch]$PreserveEol,
        [switch]$StrictUtf8,
        [int]$MaxBytes = 0,
        $Prior = $null
    )
    $stored = if ($MaxBytes -le 0) { Get-SzaFileDoStoredText (ConvertTo-SzaFileDoFullPath $Path) }
    if ($null -ne $stored) {
        if ($PreserveEol) { return $stored.Text }
        $text = $stored.Text.Replace("`r`n", "`n").Replace("`r", "`n")
        # The plain answer of `read-text` drops the final line end; -NormalizeEol keeps it.
        if (-not $NormalizeEol -and $text.Length -gt 0 -and $text[$text.Length - 1] -eq [char]10) { $text = $text.Substring(0, $text.Length - 1) }
        return $text
    }
    $statStep = if ($PreserveEol) { 'read-text-exact' } else { 'read-text-raw' }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $binaryFallback = $false
        if (Test-SzaFileDoCliOperation 'read-text') {
            $way = 'filedo'
            $hasKeepEol = Test-SzaFileDoCliOption -Operation 'read-text' -Option '--keep-eol'
            $hasOnly = Test-SzaFileDoCliOption -Operation 'read-text' -Option '--only'
            $hasEncoding = Test-SzaFileDoCliOption -Operation 'read-text' -Option '--encoding'
            $useKeepEol = ($PreserveEol -and $hasKeepEol -and $hasOnly)
            $useEncoding = ($StrictUtf8 -and $hasEncoding)
            $limit = [long]$MaxBytes
            if ($limit -le 0) {
                try {
                    $fileLen = [IO.FileInfo]::new($full).Length
                    if ($fileLen -gt 1048576) { $limit = [long]($fileLen + 4096) }
                } catch { }
            }
            $res = $null
            if ($null -eq $prior -and -not $useKeepEol -and -not $useEncoding -and (Test-Path -LiteralPath 'Function:\Invoke-SzaFileDoMcpReadText')) {
                $res = Invoke-SzaFileDoMcpReadText -FullPath $full -MaxBytes $limit -AllowExitCodes @(0, 2, 10, 11)
            }
            $usedMcp = ($null -ne $res)
            if (-not $usedMcp) {
                $argsList = [System.Collections.Generic.List[string]]::new()
                [void]$argsList.Add('read-text')
                [void]$argsList.Add($full)
                if ($hasOnly) {
                    [void]$argsList.Add('--only')
                    [void]$argsList.Add('text')
                }
                if ($useKeepEol) { [void]$argsList.Add('--keep-eol') }
                if ($useEncoding) {
                    [void]$argsList.Add('--encoding')
                    [void]$argsList.Add('utf-8')
                }
                if ($limit -gt 0) {
                    [void]$argsList.Add('--max-bytes')
                    [void]$argsList.Add([string]$limit)
                }
                $res = Invoke-SzaFileDoJson -Operation 'read-text' -Arguments $argsList.ToArray() -AllowExitCodes @(0, 2, 10, 11) -NoStat -Prior $prior
            }
            $exitCode = $res.ExitCode
            if ($res.ExitCode -eq 11) {
                if ($usedMcp) { $reason = 'mcp' }
                throw [IO.FileNotFoundException]::new("File not found: '$Path'", $full)
            }
            $jsonReason = if ($res.ExitCode -in @(2, 10) -and $res.Json -and $res.Json.PSObject.Properties['reason']) { [string]$res.Json.reason } else { '' }
            if ($res.ExitCode -eq 2 -and $jsonReason -eq 'file-in-use' -and -not (Test-SzaFileDoCliOption -Operation 'move' -Option '--exact')) {
                $way = 'fallback'
                $reason = 'file-in-use-old-build'
                $exitCode = 0
                $rawOld = Read-SzaFileDoNativeText -FullPath $full -StrictUtf8 ([bool]$StrictUtf8)
                if ($NormalizeEol -and -not $PreserveEol) { return $rawOld.Replace("`r`n", "`n").Replace("`r", "`n") }
                return $rawOld
            }
            if ($res.ExitCode -eq 10 -and $jsonReason -eq 'encoding-refused') {
                $msg = if ($res.Json.PSObject.Properties['message'] -and $res.Json.message) { [string]$res.Json.message } else { 'encoding-refused' }
                throw [Text.DecoderFallbackException]::new("filedo read-text encoding-refused for '$Path': $msg")
            }
            if ($res.ExitCode -eq 10 -and $jsonReason -eq 'binary-file') {
                $binaryFallback = $true
                $way = 'fallback'
                $reason = 'binary-file'
                $exitCode = 0
            } elseif (-not $res.Ok -or $res.ExitCode -ne 0 -or -not $res.Json -or -not $res.Json.data -or -not $res.Json.data.PSObject.Properties['text']) {
                if ($usedMcp) { $reason = 'mcp' }
                $msg = if ($res.Friction) { $res.Friction } elseif ($res.Json -and $res.Json.PSObject.Properties['message']) { [string]$res.Json.message } else { '' }
                throw "filedo read-text failed for '$Path' (exit $($res.ExitCode)): $msg"
            } elseif ($PreserveEol) {
                $data = $res.Json.data
                if ($useKeepEol -and -not $usedMcp) {
                    $encName = if ($data.PSObject.Properties['encoding'] -and $null -ne $data.encoding -and $data.encoding.PSObject.Properties['name']) { ([string]$data.encoding.name).ToLowerInvariant() } else { '' }
                    $hasBroken = [bool]($data.PSObject.Properties['hasBroken'] -and $data.hasBroken)
                    if (-not $hasBroken -and (-not $encName -or $encName -in @('utf-8', 'ascii'))) {
                        return [string]$data.text
                    }
                    $way = 'fallback'
                    $reason = if ($hasBroken) { 'utf8-broken' } else { 'encoding-fallback' }
                    $exitCode = 0
                    return Read-SzaFileDoNativeText -FullPath $full -StrictUtf8 ([bool]$StrictUtf8)
                }
                $rebuilt = ConvertFrom-SzaFileDoReadTextData -Data $data
                if ($rebuilt.Exact) {
                    if ($usedMcp) { $reason = 'mcp' }
                    return $rebuilt.Text
                }
                $way = 'fallback'
                $reason = $rebuilt.Reason
                $exitCode = 0
                return Read-SzaFileDoNativeText -FullPath $full -StrictUtf8 ([bool]$StrictUtf8)
            } else {
                $data = $res.Json.data
                if ($StrictUtf8 -and -not $useEncoding) {
                    $encName = if ($data.PSObject.Properties['encoding'] -and $null -ne $data.encoding -and $data.encoding.PSObject.Properties['name']) { ([string]$data.encoding.name).ToLowerInvariant() } else { '' }
                    $hasBroken = [bool]($data.PSObject.Properties['hasBroken'] -and $data.hasBroken)
                    if ($hasBroken -or ($encName -and $encName -notin @('utf-8', 'ascii'))) {
                        $way = 'fallback'
                        $reason = if ($hasBroken) { 'utf8-broken' } else { 'encoding-fallback' }
                        $exitCode = 0
                        $rawStrict = Read-SzaFileDoNativeText -FullPath $full -StrictUtf8 $true
                        if ($NormalizeEol) { return $rawStrict.Replace("`r`n", "`n").Replace("`r", "`n") }
                        return $rawStrict
                    }
                }
                if ($usedMcp) { $reason = 'mcp' }
                $text = [string]$data.text
                if ($NormalizeEol -and $data.PSObject.Properties['trailingNewline'] -and [string]$data.trailingNewline -and [string]$data.trailingNewline -ne 'none') {
                    $text += "`n"
                }
                return $text
            }
        }
        if (-not $binaryFallback) { $reason = Get-SzaFileDoFallbackReason 'op-missing' }
        $raw = Read-SzaFileDoNativeText -FullPath $full -StrictUtf8 ([bool]$StrictUtf8)
        $exitCode = 0
        if ($NormalizeEol -and -not $PreserveEol) {
            return $raw.Replace("`r`n", "`n").Replace("`r", "`n")
        }
        return $raw
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step $statStep -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'read-text'
    }
}

function Get-SzaFileDoTextExact {
    <#
    .SYNOPSIS
        Reads UTF-8 text and BOM flag in one `filedo read-text` call with exact EOL preservation.
        Uses `--keep-eol --only text` when advertised so mixed/CR EOLs stay on FileDO; keeps legacy
        reconstruction for older builds and MCP responses. -StrictUtf8 throws on invalid UTF-8.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$StrictUtf8,
        [int]$MaxBytes = 0
    )
    $stored = if ($MaxBytes -le 0) { Get-SzaFileDoStoredText (ConvertTo-SzaFileDoFullPath $Path) }
    if ($null -ne $stored) {
        $noCrLf = $stored.Text.Replace("`r`n", '')
        $hasCrLf = $stored.Text.Contains("`r`n")
        $hasBareLf = $noCrLf.Contains("`n")
        $hasBareCr = $noCrLf.Contains("`r")
        $mixed = (([int]$hasCrLf + [int]$hasBareLf + [int]$hasBareCr) -gt 1)
        return [pscustomobject]@{
            Text        = $stored.Text
            HasBom      = $stored.HasBom
            LineEndings = $(if ($mixed) { 'mixed' } elseif ($hasCrLf) { 'crlf' } elseif ($hasBareLf) { 'lf' } elseif ($hasBareCr) { 'cr' } else { 'none' })
            Mixed       = $mixed
        }
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $binaryFallback = $false
        if (Test-SzaFileDoCliOperation 'read-text') {
            $way = 'filedo'
            $hasKeepEol = Test-SzaFileDoCliOption -Operation 'read-text' -Option '--keep-eol'
            $hasOnly = Test-SzaFileDoCliOption -Operation 'read-text' -Option '--only'
            $hasEncoding = Test-SzaFileDoCliOption -Operation 'read-text' -Option '--encoding'
            $useKeepEol = ($hasKeepEol -and $hasOnly)
            $useEncoding = ($StrictUtf8 -and $hasEncoding)
            $limit = [long]$MaxBytes
            if ($limit -le 0) {
                try {
                    $fileLen = [IO.FileInfo]::new($full).Length
                    if ($fileLen -gt 1048576) { $limit = [long]($fileLen + 4096) }
                } catch { }
            }
            $res = $null
            if (-not $useKeepEol -and -not $useEncoding -and (Test-Path -LiteralPath 'Function:\Invoke-SzaFileDoMcpReadText')) {
                $res = Invoke-SzaFileDoMcpReadText -FullPath $full -MaxBytes $limit -AllowExitCodes @(0, 10, 11)
            }
            $usedMcp = ($null -ne $res)
            if (-not $usedMcp) {
                $argsList = [System.Collections.Generic.List[string]]::new()
                [void]$argsList.Add('read-text')
                [void]$argsList.Add($full)
                if ($hasOnly) {
                    [void]$argsList.Add('--only')
                    [void]$argsList.Add('text')
                }
                if ($useKeepEol) { [void]$argsList.Add('--keep-eol') }
                if ($useEncoding) {
                    [void]$argsList.Add('--encoding')
                    [void]$argsList.Add('utf-8')
                }
                if ($limit -gt 0) {
                    [void]$argsList.Add('--max-bytes')
                    [void]$argsList.Add([string]$limit)
                }
                $res = Invoke-SzaFileDoJson -Operation 'read-text' -Arguments $argsList.ToArray() -AllowExitCodes @(0, 10, 11) -NoStat
            }
            $exitCode = $res.ExitCode
            if ($res.ExitCode -eq 11) {
                if ($usedMcp) { $reason = 'mcp' }
                throw [IO.FileNotFoundException]::new("File not found: '$Path'", $full)
            }
            $jsonReason = if ($res.ExitCode -eq 10 -and $res.Json -and $res.Json.PSObject.Properties['reason']) { [string]$res.Json.reason } else { '' }
            if ($res.ExitCode -eq 10 -and $jsonReason -eq 'encoding-refused') {
                $msg = if ($res.Json.PSObject.Properties['message'] -and $res.Json.message) { [string]$res.Json.message } else { 'encoding-refused' }
                throw [Text.DecoderFallbackException]::new("filedo read-text encoding-refused for '$Path': $msg")
            }
            if ($res.ExitCode -eq 10 -and $jsonReason -eq 'binary-file') {
                $binaryFallback = $true
                $way = 'fallback'
                $reason = 'binary-file'
                $exitCode = 0
            } elseif (-not $res.Ok -or $res.ExitCode -ne 0 -or -not $res.Json -or -not $res.Json.data -or -not $res.Json.data.PSObject.Properties['text']) {
                if ($usedMcp) { $reason = 'mcp' }
                $msg = if ($res.Friction) { $res.Friction } elseif ($res.Json -and $res.Json.PSObject.Properties['message']) { [string]$res.Json.message } else { '' }
                throw "filedo read-text failed for '$Path' (exit $($res.ExitCode)): $msg"
            } else {
                $data = $res.Json.data
                if ($useKeepEol -and -not $usedMcp) {
                    $dp = $data.PSObject.Properties
                    $hasBom = $false
                    $encName = ''
                    if ($dp['encoding'] -and $null -ne $data.encoding) {
                        $ep = $data.encoding.PSObject.Properties
                        if ($ep['bom']) { $hasBom = [bool]$data.encoding.bom }
                        if ($ep['name']) { $encName = ([string]$data.encoding.name).ToLowerInvariant() }
                    }
                    $hasBroken = [bool]($dp['hasBroken'] -and $data.hasBroken)
                    if (-not $hasBroken -and (-not $encName -or $encName -in @('utf-8', 'ascii'))) {
                        $le = if ($dp['lineEndings']) { ([string]$data.lineEndings).ToLowerInvariant() } else { 'none' }
                        $mixed = [bool]($dp['mixed'] -and $data.mixed)
                        return [pscustomobject]@{
                            Text        = [string]$data.text
                            HasBom      = $hasBom
                            LineEndings = $le
                            Mixed       = $mixed
                        }
                    }
                    $way = 'fallback'
                    $reason = if ($hasBroken) { 'utf8-broken' } else { 'encoding-fallback' }
                } else {
                    $rebuilt = ConvertFrom-SzaFileDoReadTextData -Data $data
                    if ($rebuilt.Exact) {
                        if ($usedMcp) { $reason = 'mcp' }
                        return [pscustomobject]@{
                            Text        = $rebuilt.Text
                            HasBom      = $rebuilt.HasBom
                            LineEndings = $rebuilt.LineEndings
                            Mixed       = $false
                        }
                    }
                    $way = 'fallback'
                    $reason = $rebuilt.Reason
                }
            }
        } else {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        }

        $bytes = [IO.File]::ReadAllBytes($full)
        $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        $off = if ($hasBom) { 3 } else { 0 }
        $text = [Text.UTF8Encoding]::new($false, [bool]$StrictUtf8).GetString($bytes, $off, $bytes.Length - $off)
        $noCrLf = $text.Replace("`r`n", '')
        $hasCrLf = $text.Contains("`r`n")
        $hasBareLf = $noCrLf.Contains("`n")
        $hasBareCr = $noCrLf.Contains("`r")
        $mixed = (([int]$hasCrLf + [int]$hasBareLf + [int]$hasBareCr) -gt 1)
        $le = if ($mixed) { 'mixed' } elseif ($hasCrLf) { 'crlf' } elseif ($hasBareLf) { 'lf' } elseif ($hasBareCr) { 'cr' } else { 'none' }
        $exitCode = 0
        return [pscustomobject]@{
            Text        = $text
            HasBom      = $hasBom
            LineEndings = $le
            Mixed       = $mixed
        }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'read-text-exact-meta' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'read-text'
    }
}

function Set-SzaFileDoFileTime {
    <#
    .SYNOPSIS
        Sets LastWriteTimeUtc of -Path via `filedo touch --date`, falling back to [IO.File]::SetLastWriteTimeUtc.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][datetime]$LastWriteTimeUtc,
        [switch]$Permanent,
        [switch]$NoUndo
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $utc = $LastWriteTimeUtc.ToUniversalTime()
        if (Test-SzaFileDoCliOperation 'touch') {
            $way = 'filedo'
            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('touch')
            [void]$argsList.Add($full)
            [void]$argsList.Add('--date')
            [void]$argsList.Add($utc.ToString('o', [Globalization.CultureInfo]::InvariantCulture))
            if ($Permanent -and (Test-SzaFileDoCliOption -Operation 'touch' -Option '--permanent')) { [void]$argsList.Add('--permanent') }
            if ($NoUndo -and (Test-SzaFileDoCliOption -Operation 'touch' -Option '--no-undo')) { [void]$argsList.Add('--no-undo') }
            $res = Invoke-SzaFileDoJson -Operation 'touch' -Arguments $argsList.ToArray() -AllowExitCodes @(0) -NoStat
            $exitCode = $res.ExitCode
            if (-not $res.Ok) {
                throw "filedo touch failed for '$Path' (exit $($res.ExitCode)): $($res.Friction)"
            }
            return
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        [IO.File]::SetLastWriteTimeUtc($full, $utc)
        $exitCode = 0
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'touch' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'touch'
    }
}

function Format-SzaFileDoWindowsArg([string]$Arg) {
    if ($null -eq $Arg -or $Arg.Length -eq 0) { return '""' }
    if ($Arg -notmatch '[\s"]') { return $Arg }
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append('"')
    $bs = 0
    for ($i = 0; $i -lt $Arg.Length; $i++) {
        $ch = $Arg[$i]
        if ($ch -eq '\') {
            $bs++
        } elseif ($ch -eq '"') {
            [void]$sb.Append('\', $bs * 2 + 1)
            [void]$sb.Append('"')
            $bs = 0
        } else {
            if ($bs -gt 0) { [void]$sb.Append('\', $bs); $bs = 0 }
            [void]$sb.Append($ch)
        }
    }
    if ($bs -gt 0) { [void]$sb.Append('\', $bs * 2) }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Resolve-SzaFileDoEncoding {
    param(
        [string]$Name = 'utf-8',
        [switch]$Bom
    )
    $norm = if ([string]::IsNullOrWhiteSpace($Name)) { 'utf-8' } else { $Name.Trim().ToLowerInvariant() }
    switch ($norm) {
        'utf-8'    { return [Text.UTF8Encoding]::new([bool]$Bom) }
        'utf8'     { return [Text.UTF8Encoding]::new([bool]$Bom) }
        'utf-16'   { return [Text.UnicodeEncoding]::new($false, [bool]$Bom) }
        'utf-16le' { return [Text.UnicodeEncoding]::new($false, [bool]$Bom) }
        'utf16le'  { return [Text.UnicodeEncoding]::new($false, [bool]$Bom) }
        'utf-16be' { return [Text.UnicodeEncoding]::new($true, [bool]$Bom) }
        'utf16be'  { return [Text.UnicodeEncoding]::new($true, [bool]$Bom) }
        'ascii'    { return [Text.ASCIIEncoding]::new() }
        'us-ascii' { return [Text.ASCIIEncoding]::new() }
        default {
            try { [Text.Encoding]::RegisterProvider([Text.CodePagesEncodingProvider]::Instance) } catch { }
            return [Text.Encoding]::GetEncoding($norm)
        }
    }
}

function Invoke-SzaFileDoStdin {
    # One FileDO call with -Content as UTF-8 on standard input.
    param(
        [Parameter(Mandatory)][string]$Exe,
        [Parameter(Mandatory)][string[]]$Arguments,
        [AllowEmptyString()][Parameter(Mandatory)][string]$Content
    )
    $fast = Get-SzaFileDoFast
    if ($null -ne $fast -and $Exe.EndsWith('.exe', [StringComparison]::OrdinalIgnoreCase)) { return $fast::Run($Exe, $Arguments, $Content) }
    $psi = [Diagnostics.ProcessStartInfo]::new($Exe)
    if ($psi.PSObject.Properties['ArgumentList']) {
        foreach ($a in $Arguments) { $psi.ArgumentList.Add($a) }
    } else {
        $psi.Arguments = (($Arguments | ForEach-Object { Format-SzaFileDoWindowsArg $_ }) -join ' ')
    }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $utf8NoBom = [Text.UTF8Encoding]::new($false)
    $psi.StandardOutputEncoding = $utf8NoBom
    $psi.StandardErrorEncoding = $utf8NoBom

    $proc = [Diagnostics.Process]::Start($psi)
    try {
        $bytes = $utf8NoBom.GetBytes($Content)
        if ($bytes.Length -gt 0) {
            $proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
            $proc.StandardInput.BaseStream.Flush()
        }
        $proc.StandardInput.Close()
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        $proc.WaitForExit()
        return [pscustomobject]@{ ExitCode = $proc.ExitCode; Raw = ([string]$outTask.Result + [string]$errTask.Result) }
    } finally {
        $proc.Dispose()
    }
}

function Get-SzaFileDoLastLine([string]$Text) {
    # Last non-blank line, trimmed, or $null. A loop: a cold pipeline costs more than the FileDO call.
    $lines = $Text.Split([char]10)
    for ($i = $lines.Length - 1; $i -ge 0; $i--) {
        $t = $lines[$i].Trim()
        if ($t) { return $t }
    }
    return $null
}

function Set-SzaFileDoText {
    <#
    .SYNOPSIS
        Writes text to -Path via `filedo write-text --stdin`, falling back to [IO.File]::WriteAllText.
        -Encoding and -Bom are gated on `write-text --encoding` and `--bom`.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowEmptyString()][Parameter(Mandatory)][string]$Content,
        [switch]$Replace,
        # Adds to the end of the file; only for a caller that checked write-text declares --append.
        [switch]$Append,
        [string]$Encoding = 'utf-8',
        [switch]$Bom,
        [switch]$TypedError
    )
    $prior = $null
    if (-not $Bom -and -not $PSBoundParameters.ContainsKey('Encoding') -and $null -ne ($cli = Resolve-SzaFileDoCli) -and
        $null -ne ($fast = Get-SzaFileDoFast)) {
        $prior = $fast::WriteText($cli, $PWD.ProviderPath, $Path, $Content, $Replace, $Append)
        if ($null -ne $prior -and $prior.Ok) { return }
    }
    Write-SzaFileDoTextFull @PSBoundParameters -Prior $prior
}

function Write-SzaFileDoTextFull {
    # Set-SzaFileDoText in full. -Prior is the fast path's run when its answer was not a clean success.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowEmptyString()][Parameter(Mandatory)][string]$Content,
        [switch]$Replace,
        [switch]$Append,
        [string]$Encoding = 'utf-8',
        [switch]$Bom,
        [switch]$TypedError,
        $Prior = $null
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $encNorm = if ([string]::IsNullOrWhiteSpace($Encoding)) { 'utf-8' } else { $Encoding.Trim().ToLowerInvariant() }
        $isUtf8 = ($encNorm -eq 'utf-8' -or $encNorm -eq 'utf8')
        $cli = Resolve-SzaFileDoCli
        $hasEncoding = ($null -ne $cli -and (Test-SzaFileDoCliOption -Operation 'write-text' -Option '--encoding'))
        $hasBom = ($null -ne $cli -and (Test-SzaFileDoCliOption -Operation 'write-text' -Option '--bom'))
        $canUseFileDo = ($null -ne $cli -and $cli.Ops.Contains('write-text') -and
            ($isUtf8 -or $hasEncoding) -and (-not $Bom -or $hasBom))
        if ($canUseFileDo) {
            $way = 'filedo'
            $argv = [System.Collections.Generic.List[string]]::new()
            [void]$argv.Add('write-text')
            [void]$argv.Add($full)
            [void]$argv.Add('--stdin')
            if ($Replace) { [void]$argv.Add('--replace') }
            if ($Append) { [void]$argv.Add('--append') }
            if ($hasEncoding -and (-not $isUtf8 -or $PSBoundParameters.ContainsKey('Encoding'))) {
                [void]$argv.Add('--encoding')
                [void]$argv.Add($encNorm)
            }
            if ($Bom) { [void]$argv.Add('--bom') }
            if ($cli.NoHistOps.Contains('write-text')) { [void]$argv.Add('nohist') }
            [void]$argv.Add('--json')

            $run = if ($null -ne $prior) { $prior } else { Invoke-SzaFileDoStdin -Exe $cli.Exe -Arguments $argv.ToArray() -Content $Content }
            $exitCode = $run.ExitCode
            $rawText = $run.Raw

            $lastLine = Get-SzaFileDoLastLine $rawText
            $parsed = $null
            $parseErr = $null
            if ($lastLine -and $lastLine.StartsWith('{')) {
                try { $parsed = $lastLine | ConvertFrom-Json } catch { $parseErr = $_.Exception.Message }
            } elseif ($lastLine) {
                $parseErr = "non-JSON output: $lastLine"
            } else {
                $parseErr = 'empty output'
            }
            $friction = $null
            if ($parseErr) {
                $friction = "JSON parse friction on 'write-text' (exit $exitCode): $parseErr"
            } elseif ($parsed.PSObject.Properties['exitCode'] -and [int]$parsed.exitCode -ne $exitCode) {
                $friction = "ExitCode mismatch on 'write-text': process=$exitCode json=$($parsed.exitCode)"
            } elseif ($exitCode -ne 0) {
                $msg = if ($parsed.PSObject.Properties['message'] -and $parsed.message) { [string]$parsed.message } else { $lastLine }
                $friction = "Command 'write-text' exited $($exitCode): $msg"
            }
            if ($friction) {
                $hint = Get-SzaFileDoFrictionFixHint -Operation 'write-text' -ExitCode $exitCode -FrictionText $friction -RawText $rawText
                Write-Warning "[filedo-cli] $friction | fix: $hint"
                Write-SzaFileDoFrictionRecord -Operation 'write-text' -Arguments $argv.ToArray() -ExitCode $exitCode -Friction $friction -FixHint $hint -RawTail $rawText
            }
            if ($exitCode -ne 0 -or $null -eq $parsed) {
                if ($TypedError) {
                    $answer = if ($null -ne $parsed -and $parsed.PSObject.Properties['reason']) { [string]$parsed.reason } else { '' }
                    throw (New-SzaFileDoIoError -Message "filedo write-text failed for '$Path' (exit $exitCode): $friction" -ExitCode $exitCode -Reason $answer)
                }
                throw "filedo write-text failed for '$Path' (exit $exitCode): $friction"
            }
            return
        }
        $reason = if ($null -ne $cli -and $cli.Ops.Contains('write-text')) { 'option-missing' } else { Get-SzaFileDoFallbackReason 'op-missing' }
        $dotEnc = Resolve-SzaFileDoEncoding -Name $encNorm -Bom:$Bom
        if ($Append) {
            [IO.File]::AppendAllText($full, $Content, $dotEnc)
        } else {
            [IO.File]::WriteAllText($full, $Content, $dotEnc)
        }
        $exitCode = 0
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'write-text' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'write-text'
    }
}

function Set-SzaFileDoBytes {
    <#
    .SYNOPSIS
        Writes exact bytes over -Path via `filedo write-text --stdin --base64 --replace`, falling back to
        [IO.File]::WriteAllBytes. For a file with one writer; failures throw as the native call does.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowEmptyCollection()][Parameter(Mandatory)][byte[]]$Bytes
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $cli = Resolve-SzaFileDoCli
        if ($Bytes.Length -gt 0 -and $null -ne $cli -and $cli.Ops.Contains('write-text') -and
            (Test-SzaFileDoCliOption -Operation 'write-text' -Option '--base64')) {
            $way = 'filedo'
            $argv = @('write-text', $full, '--stdin', '--base64', '--replace')
            if ($cli.NoHistOps.Contains('write-text')) { $argv += 'nohist' }
            $argv += '--json'
            $run = Invoke-SzaFileDoStdin -Exe $cli.Exe -Arguments $argv -Content ([Convert]::ToBase64String($Bytes))
            $exitCode = $run.ExitCode
            if ($exitCode -ne 0) {
                throw (New-SzaFileDoIoError -Message "filedo write-text failed for '$full' (exit $exitCode): $($run.Raw)" -ExitCode $exitCode -Reason $run.Raw)
            }
            return
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        [IO.File]::WriteAllBytes($full, $Bytes) # native-guard: the fallback of this wrapper
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'write-bytes' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'write-text'
    }
}

function New-SzaFileDoIoError {
    # The exception type the native file call would raise for a FileDO failure.
    param([string]$Message, [int]$ExitCode, [string]$Reason = '')
    if ($ExitCode -eq 12 -or "$Reason $Message" -match '(?i)access.{0,3}denied|access is denied') {
        return [UnauthorizedAccessException]::new($Message)
    }
    # ERROR_SHARING_VIOLATION, so a caller that retries a held target still sees it as one.
    if ("$Reason $Message" -match '(?i)file-in-use|in use by another') { return [IO.IOException]::new($Message, -2147024864) }
    return [IO.IOException]::new($Message)
}

function Get-SzaFileDoWriteTimeMap {
    # Full path -> LastWriteTimeUtc of each existing file or folder in -Path, one listing call per parent folder.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([AllowEmptyCollection()][string[]]$Path = @())
    $map = @{}
    $full = @(foreach ($p in $Path) { if ($p) { ConvertTo-SzaFileDoFullPath $p } })
    if (-not $full.Count) { return $map }
    $parents = @($full | ForEach-Object { [IO.Path]::GetDirectoryName($_) } | Where-Object { $_ } | Sort-Object -Unique)
    $listed = @{}
    $queries = [hashtable[]]@(foreach ($dir in $parents) { @{ Path = $dir; IncludeHidden = $true } })
    if ($queries.Count) {
        $found = Get-SzaFileDoListingSet -Query $queries
        foreach ($set in $found) { foreach ($info in @($set)) { if ($info) { $listed[$info.FullName] = $info.LastWriteTimeUtc } } }
    }
    foreach ($f in $full) {
        if ($listed.ContainsKey($f)) { $map[$f] = $listed[$f] }
        elseif ([IO.File]::Exists($f) -or [IO.Directory]::Exists($f)) { $map[$f] = Get-SzaFileDoLastWriteTimeUtc $f }
    }
    return $map
}

function New-SzaFileDoTextFile {
    <#
    .SYNOPSIS
        Creates -Path with -Content only when it does not exist: $true when this call created it, $false when the
        file was already there. `filedo write-text` without --replace, falling back to a CreateNew stream.
        Other failures throw as the native call does.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowEmptyString()][string]$Content = '',
        [string]$Encoding = 'utf-8',
        [switch]$Bom
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        # FileDO answers 'conflict' for a folder too, so that case never reaches it.
        if ([IO.Directory]::Exists($full)) { throw [UnauthorizedAccessException]::new("Access to the path '$full' is denied.") }
        $parent = [IO.Path]::GetDirectoryName($full)
        if ($parent -and -not [IO.Directory]::Exists($parent)) {
            throw [IO.DirectoryNotFoundException]::new("Could not find a part of the path '$full'.")
        }
        $encNorm = if ([string]::IsNullOrWhiteSpace($Encoding)) { 'utf-8' } else { $Encoding.Trim().ToLowerInvariant() }
        $isUtf8 = ($encNorm -eq 'utf-8' -or $encNorm -eq 'utf8')
        $cli = Resolve-SzaFileDoCli
        if ($null -ne $cli -and $cli.Ops.Contains('write-text') -and
            ($isUtf8 -or (Test-SzaFileDoCliOption -Operation 'write-text' -Option '--encoding')) -and
            (-not $Bom -or (Test-SzaFileDoCliOption -Operation 'write-text' -Option '--bom'))) {
            $way = 'filedo'
            $argv = @('write-text', $full, '--stdin')
            if (-not $isUtf8) { $argv += @('--encoding', $encNorm) }
            if ($Bom) { $argv += '--bom' }
            if ($cli.NoHistOps.Contains('write-text')) { $argv += 'nohist' }
            $argv += '--json'
            $run = Invoke-SzaFileDoStdin -Exe $cli.Exe -Arguments $argv -Content $Content
            $exitCode = $run.ExitCode
            $lastLine = Get-SzaFileDoLastLine $run.Raw
            $parsed = $null
            if ($lastLine -and $lastLine.StartsWith('{')) {
                try { $parsed = $lastLine | ConvertFrom-Json } catch { $parsed = $null }
            }
            $answer = if ($null -ne $parsed -and $parsed.PSObject.Properties['reason']) { [string]$parsed.reason } else { '' }
            if ($exitCode -eq 0 -and $null -ne $parsed) { return $true }
            if ($exitCode -eq 10 -and $answer -eq 'conflict') { $reason = 'conflict'; return $false }
            $friction = "Command 'write-text' exited $($exitCode): $lastLine"
            $hint = Get-SzaFileDoFrictionFixHint -Operation 'write-text' -ExitCode $exitCode -FrictionText $friction -RawText $run.Raw
            Write-Warning "[filedo-cli] $friction | fix: $hint"
            Write-SzaFileDoFrictionRecord -Operation 'write-text' -Arguments $argv -ExitCode $exitCode -Friction $friction -FixHint $hint -RawTail $run.Raw
            throw (New-SzaFileDoIoError -Message "filedo write-text failed for '$full' (exit $exitCode): $lastLine" -ExitCode $exitCode -Reason $answer)
        }

        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        $dotEnc = Resolve-SzaFileDoEncoding -Name $encNorm -Bom:$Bom
        $bytes = [byte[]]($dotEnc.GetPreamble() + $dotEnc.GetBytes($Content))
        try {
            $stream = [IO.FileStream]::new($full, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        } catch [IO.IOException] {
            if ([IO.File]::Exists($full)) { $reason = 'conflict'; return $false }
            throw
        }
        try {
            $stream.Write($bytes, 0, $bytes.Length)
        } finally {
            $stream.Dispose()
        }
        return $true
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'create-new' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'write-text'
    }
}

function Move-SzaFileDoReplace {
    <#
    .SYNOPSIS
        Renames the file -Source over -Destination atomically, with no Recycle Bin copy and no undo record.
        `filedo move --replace --permanent`, falling back to [IO.File]::Move / Replace. Failures throw
        IOException or UnauthorizedAccessException, as the native call does.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination
    )
    $prior = $null
    if ($null -ne ($cli = Resolve-SzaFileDoCli) -and $null -ne ($fast = Get-SzaFileDoFast)) {
        $prior = $fast::MoveReplace($cli, $PWD.ProviderPath, $Source, $Destination)
        if ($null -ne $prior -and $prior.Ok) { return }
    }
    Move-SzaFileDoReplaceFull -Source $Source -Destination $Destination -Prior $prior
}

function Move-SzaFileDoReplaceFull {
    # Move-SzaFileDoReplace in full. -Prior is the fast path's run when its answer was not a clean success.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination,
        $Prior = $null
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $src = ConvertTo-SzaFileDoFullPath $Source
        $dst = ConvertTo-SzaFileDoFullPath $Destination
        # FileDO would move the source into an existing folder, and would create a missing parent.
        if ([IO.Directory]::Exists($dst)) { throw [UnauthorizedAccessException]::new("Access to the path '$dst' is denied.") }
        if ($null -eq $prior -and -not [IO.File]::Exists($src)) { throw [IO.FileNotFoundException]::new("Could not find file '$src'.", $src) }
        $parent = [IO.Path]::GetDirectoryName($dst)
        if ($parent -and -not [IO.Directory]::Exists($parent)) {
            throw [IO.DirectoryNotFoundException]::new("Could not find a part of the path '$dst'.")
        }

        if ((Test-SzaFileDoCliOperation 'move') -and (Test-SzaFileDoCliOption -Operation 'move' -Option '--permanent')) {
            $way = 'filedo'
            $argv = @('move', $src, $dst, '--replace', '--permanent', '--yes')
            if (Test-SzaFileDoCliOption -Operation 'move' -Option '--no-undo') { $argv += '--no-undo' }
            $res = Invoke-SzaFileDoJson -Operation 'move' -Arguments $argv -NoStat -Prior $prior
            $exitCode = $res.ExitCode
            if (-not $res.Ok) {
                $answer = if ($null -ne $res.Json -and $res.Json.PSObject.Properties['reason']) { [string]$res.Json.reason } else { '' }
                throw (New-SzaFileDoIoError -Message "filedo move failed '$src' -> '$dst' (exit $exitCode): $($res.Raw)" -ExitCode $exitCode -Reason $answer)
            }
            # A source FileDO left behind (equal files are not copied again) is renamed natively below.
            if (-not [IO.File]::Exists($src)) { return }
            $way = 'fallback'
            $reason = 'source-left'
        } else {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        }

        if ($PSVersionTable.PSVersion.Major -ge 6) {
            [IO.File]::Move($src, $dst, $true)
        } elseif ([IO.File]::Exists($dst)) {
            [IO.File]::Replace($src, $dst, [NullString]::Value)
        } else {
            [IO.File]::Move($src, $dst)
        }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'move-replace' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'move'
    }
}

function Move-SzaFileDoExact {
    <#
    .SYNOPSIS
        Renames one file or folder -Source to exactly -Destination without nesting or overwriting.
        Uses `filedo move --exact` when advertised, falling back to [IO.Directory]::Move / [IO.File]::Move.
        Requires the destination parent folder to exist (matching .NET Move semantics).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $src = ConvertTo-SzaFileDoFullPath $Source
        $dst = ConvertTo-SzaFileDoFullPath $Destination
        $parent = [IO.Path]::GetDirectoryName($dst)
        if ($parent -and -not [IO.Directory]::Exists($parent)) {
            throw [IO.DirectoryNotFoundException]::new("Could not find a part of the path '$dst'.")
        }

        if ((Test-SzaFileDoCliOperation 'move') -and (Test-SzaFileDoCliOption -Operation 'move' -Option '--exact')) {
            $way = 'filedo'
            $argv = @('move', $src, $dst, '--exact', '--yes')
            if (Test-SzaFileDoCliOption -Operation 'move' -Option '--permanent') { $argv += '--permanent' }
            if (Test-SzaFileDoCliOption -Operation 'move' -Option '--no-undo') { $argv += '--no-undo' }
            $res = Invoke-SzaFileDoJson -Operation 'move' -Arguments $argv -AllowExitCodes @(0, 10, 11) -NoStat
            $exitCode = $res.ExitCode
            if ($res.Available -and $res.Ok -and $exitCode -eq 0) {
                return
            }
            $answer = if ($null -ne $res.Json -and $res.Json.PSObject.Properties['reason']) { [string]$res.Json.reason } else { '' }
            throw (New-SzaFileDoIoError -Message "filedo move --exact failed '$src' -> '$dst' (exit $exitCode): $($res.Raw)" -ExitCode $exitCode -Reason $answer)
        }

        $reason = if (Test-SzaFileDoCliOperation 'move') { 'option-missing' } else { Get-SzaFileDoFallbackReason 'op-missing' }
        if ([IO.Directory]::Exists($src)) {
            [IO.Directory]::Move($src, $dst)
        } else {
            [IO.File]::Move($src, $dst)
        }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'move-exact' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'move'
    }
}

function Set-SzaFileDoTextAtomic {
    <#
    .SYNOPSIS
        Replaces -Path with -Content atomically, safe for several writers. On FileDO builds with
        concurrent write-text --replace (probed via `move --exact`, landed in 2612260100), uses one
        `write-text --stdin --replace` call; older builds and no-FileDO use a unique staging file + rename.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowEmptyString()][Parameter(Mandatory)][string]$Content,
        [string]$Encoding = 'utf-8',
        [switch]$Bom
    )
    $full = ConvertTo-SzaFileDoFullPath $Path
    $encNorm = if ([string]::IsNullOrWhiteSpace($Encoding)) { 'utf-8' } else { $Encoding.Trim().ToLowerInvariant() }
    $isUtf8 = ($encNorm -eq 'utf-8' -or $encNorm -eq 'utf8')
    $cli = Resolve-SzaFileDoCli
    $canDirectReplace = ($null -ne $cli -and $cli.Ops.Contains('write-text') -and
        (Test-SzaFileDoCliOption -Operation 'move' -Option '--exact') -and
        ($isUtf8 -or (Test-SzaFileDoCliOption -Operation 'write-text' -Option '--encoding')) -and
        (-not $Bom -or (Test-SzaFileDoCliOption -Operation 'write-text' -Option '--bom')))
    if ($canDirectReplace) {
        if ([IO.Directory]::Exists($full)) { throw [UnauthorizedAccessException]::new("Access to the path '$full' is denied.") }
        $parent = [IO.Path]::GetDirectoryName($full)
        if ($parent -and -not [IO.Directory]::Exists($parent)) {
            throw [IO.DirectoryNotFoundException]::new("Could not find a part of the path '$full'.")
        }
        $writeArgs = @{ Path = $full; Content = $Content; Replace = $true; TypedError = $true }
        if ($PSBoundParameters.ContainsKey('Encoding')) { $writeArgs['Encoding'] = $Encoding }
        if ($Bom) { $writeArgs['Bom'] = $true }
        Set-SzaFileDoText @writeArgs
        return
    }
    $staging = "$full.$PID.$([guid]::NewGuid().ToString('N').Substring(0, 8)).tmp"
    try {
        $null = New-SzaFileDoTextFile -Path $staging -Content $Content -Encoding $Encoding -Bom:$Bom
        Move-SzaFileDoReplace -Source $staging -Destination $full
    } finally {
        if ([IO.File]::Exists($staging)) {
            try { [IO.File]::Delete($staging) } catch { }
        }
    }
}

function Get-SzaFileDoLastWriteTimeUtc {
    <#
    .SYNOPSIS
        [IO.File]::GetLastWriteTimeUtc through `filedo list` of the parent (`info` truncates to seconds). A missing
        file answers 1601-01-01 UTC, as the native call does.
    #>
    [CmdletBinding()]
    [OutputType([datetime])]
    param(
        [Parameter(Mandatory)][string]$Path
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $leaf = [IO.Path]::GetFileName($full)
        $parent = [IO.Path]::GetDirectoryName($full)
        # --name is a mask: a leaf holding mask characters would match other names.
        if (-not $leaf -or -not $parent -or $leaf.IndexOfAny([char[]]'*?[]') -ge 0) {
            $reason = 'unsupported-path'
        } elseif (-not (Test-SzaFileDoCliOperation 'list')) {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        } else {
            $argv = @('list', $parent, '--name', $leaf, '--depth', '1', '--type', 'all')
            # The disk itself, not the service index, which can lag a write made just now.
            if (Test-SzaFileDoCliOption -Operation 'list' -Option '--full-walk') { $argv += '--full-walk' }
            $res = Invoke-SzaFileDoJson -Operation 'list' -Arguments $argv -AllowExitCodes @(0, 11) -NoStat
            $exitCode = $res.ExitCode
            if ($res.Ok -and $exitCode -eq 0) {
                $data = $res.Json.data
                $rows = @()
                foreach ($name in 'entries', 'files') {
                    if ($data.PSObject.Properties[$name]) { $rows += @($data.$name) }
                }
                foreach ($row in $rows) {
                    if ($null -eq $row) { continue }
                    $rowName = if ($row.PSObject.Properties['name']) { [string]$row.name } else { [string]$row.path }
                    if ($rowName -ine $leaf) { continue }
                    $time = ConvertFrom-SzaFileDoIsoUtc $row.modTime
                    if ($null -ne $time) { $way = 'filedo'; return $time }
                }
            }
            # Absent, skipped (a link) or refused: the native call gives the answer and the exception.
            $reason = 'not-listed'
        }
        return [IO.File]::GetLastWriteTimeUtc($full)
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'mtime' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'list'
    }
}

function Get-SzaFileDoPatternFiles {
    <#
    .SYNOPSIS
        Files matching a literal or wildcard path pattern (e.g. `docs/*.md` or `site/*/*.html`),
        backed by `Get-SzaFileDoChildFiles` / `Get-SzaFileDoFileInfo` with native fallback when disabled.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Pattern,
        [switch]$Recurse,
        [switch]$IncludeHidden
    )
    if ([string]::IsNullOrWhiteSpace($Pattern)) { return @() }
    $norm = $Pattern.Replace('/', '\')
    if (-not [IO.Path]::IsPathRooted($norm)) {
        $base = (Get-Location).Path.TrimEnd('\', '/')
        $norm = $base + '\' + $norm.TrimStart('\')
    }

    $parts = $norm.Split('\')
    $firstWild = -1
    for ($i = 0; $i -lt $parts.Length; $i++) {
        if ($parts[$i] -match '[\*\?\[\]]') {
            $firstWild = $i
            break
        }
    }

    if ($firstWild -lt 0) {
        try { $full = [IO.Path]::GetFullPath($norm) } catch { return @() }
        if ([IO.Directory]::Exists($full)) {
            return @(Get-SzaFileDoChildFiles -Path $full -Recurse:$Recurse -IncludeHidden:$IncludeHidden)
        }
        $info = Get-SzaFileDoFileInfo -Path $full
        if ($null -ne $info -and [IO.File]::Exists($info.Path)) {
            return @([IO.FileInfo]::new($info.Path))
        }
        return @()
    }

    if ($firstWild -eq 0) { return @() }
    $prefix = ($parts[0..($firstWild - 1)] -join '\')
    if ($prefix -match '^[A-Za-z]:$') { $prefix += '\' }
    if ($prefix -eq '') { $prefix = '\' }
    try { $baseDir = [IO.Path]::GetFullPath($prefix) } catch { return @() }
    if (-not [IO.Directory]::Exists($baseDir)) { return @() }

    if ($firstWild -eq ($parts.Length - 1)) {
        $leafPattern = $parts[$firstWild]
        if ($leafPattern -notmatch '[\[\]]') {
            return @(Get-SzaFileDoChildFiles -Path $baseDir -Filter $leafPattern -Recurse:$Recurse -IncludeHidden:$IncludeHidden)
        }
        $leafWild = [Management.Automation.WildcardPattern]::new($leafPattern, [Management.Automation.WildcardOptions]::IgnoreCase)
        return @(Get-SzaFileDoChildFiles -Path $baseDir -Filter '*' -Recurse:$Recurse -IncludeHidden:$IncludeHidden | Where-Object { $leafWild.IsMatch($_.Name) })
    }

    $leaf = $parts[$parts.Length - 1]
    $filter = if ($leaf -and $leaf -notmatch '[\[\]]') { $leaf } else { '*' }
    $rest = ($parts[$firstWild..($parts.Length - 1)] -join '\')
    $fullWild = $baseDir.TrimEnd('\', '/') + '\' + $rest
    $candidates = @(Get-SzaFileDoChildFiles -Path $baseDir -Filter $filter -Recurse -IncludeHidden:$IncludeHidden)
    if ($Recurse) {
        $dirWild = [Management.Automation.WildcardPattern]::new($fullWild, [Management.Automation.WildcardOptions]::IgnoreCase)
        return @($candidates | Where-Object { $dirWild.IsMatch($_.FullName) })
    }
    $esc = [regex]::Escape($fullWild) -replace '\\\*', '[^\\]*' -replace '\\\?', '[^\\]'
    $segRx = [regex]::new('^' + $esc + '$', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    return @($candidates | Where-Object { $segRx.IsMatch($_.FullName) })
}

function Add-SzaFileDoText {
    # Appends exact UTF-8 text, with a BOM on a new or empty file as [IO.File]::AppendAllText(.., [Text.Encoding]::UTF8)
    # writes it. A FileDO without --append, or a refused append (nothing written), takes that native call.
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Content,
        # For files that were always written without a BOM (the JSONL journals).
        [switch]$NoBom
    )
    $full = ConvertTo-SzaFileDoFullPath $Path
    if (Test-SzaFileDoCliOption -Operation 'write-text' -Option '--append') {
        $info = [IO.FileInfo]::new($full)
        try {
            Set-SzaFileDoText -Path $full -Content $Content -Append -Bom:(-not $NoBom -and (-not $info.Exists -or $info.Length -eq 0))
            return
        } catch {
            Write-Warning "[filedo-cli] append fell back to .NET: $($_.Exception.Message)"
        }
    }
    $encoding = if ($NoBom) { [Text.UTF8Encoding]::new($false) } else { [Text.Encoding]::UTF8 }
    [IO.File]::AppendAllText($full, $Content, $encoding)
}

function Remove-SzaFileDoEmptyDirectory {
    # Removes a folder only while it is empty; returns $false when it was kept. Exit 10 'conflict' is that expected
    # answer, not friction.
    param([Parameter(Mandatory)][string]$Path)
    $full = ConvertTo-SzaFileDoFullPath $Path
    if (Test-SzaFileDoCliOption -Operation 'delete' -Option '--empty-only') {
        $res = Invoke-SzaFileDoJson -Operation 'delete' -Step 'delete-empty-dir' -AllowExitCodes @(0, 10) `
            -Arguments @('delete', $full, '--empty-only', '--permanent', '--no-undo', '--yes')
        if ($res.Ok -and $res.ExitCode -eq 0) { return $true }
        if ($res.Ok -and $res.Json.reason -eq 'conflict') { return $false }
    }
    try { [IO.Directory]::Delete($full, $false); return $true } catch { return $false }
}

function Resolve-SzaFileDoRealPath {
    # (Resolve-Path -LiteralPath).Path by way of `exists --resolve`, which also follows junctions and takes the
    # on-disk letter case. A missing path, or an answer on another root (subst, mapped drive), takes Resolve-Path.
    param([Parameter(Mandatory)][string]$Path)
    if (Test-SzaFileDoCliOption -Operation 'exists' -Option '--resolve') {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $res = Invoke-SzaFileDoJson -Operation 'exists' -Step 'real-path' -AllowExitCodes @(0, 11) `
            -Arguments @('exists', $full, '--resolve')
        if ($res.Ok -and $res.ExitCode -eq 0) {
            $entry = @($res.Json.data.paths)[0]
            if ($entry.exists -and $entry.PSObject.Properties['finalPath'] -and $entry.finalPath -and
                [string]::Equals([IO.Path]::GetPathRoot([string]$entry.finalPath), [IO.Path]::GetPathRoot($full), [StringComparison]::OrdinalIgnoreCase)) {
                return [string]$entry.finalPath
            }
        }
    }
    return (Resolve-Path -LiteralPath $Path).Path
}

function Read-SzaFileDoTailText {
    # The text from -Start bytes to the end of a file another process may be writing (`read-text --offset`, FileDO
    # moves a mid-character offset to the next one). $null = FileDO cannot answer the same (no option, binary,
    # broken UTF-8, another encoding): the caller then reads the file itself.
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][long]$Start,
        [Parameter(Mandatory)][long]$Length
    )
    if (-not (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--offset')) { return $null }
    # The default cap is 1 MiB; the slack covers what the writer adds meanwhile.
    $cap = [Math]::Max([long]0, $Length - $Start) + 4MB
    $full = ConvertTo-SzaFileDoFullPath $Path
    $res = $null
    if (Test-Path -LiteralPath 'Function:\Invoke-SzaFileDoMcpReadText') {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $res = Invoke-SzaFileDoMcpReadText -FullPath $full -Offset $Start -MaxBytes $cap -AllowExitCodes @(0, 10, 11)
        $sw.Stop()
        if ($null -ne $res) {
            Write-SzaFileDoStatRecord -Step 'read-text-offset' -Way 'filedo' -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $res.ExitCode -Reason 'mcp' -Operation 'read-text'
        }
    }
    if ($null -eq $res) {
        $res = Invoke-SzaFileDoJson -Operation 'read-text' -Step 'read-text-offset' -AllowExitCodes @(0, 10, 11) `
            -Arguments @('read-text', $full, '--offset', "$Start", '--max-bytes', "$cap")
    }
    if (-not $res.Ok -or $res.ExitCode -ne 0) { return $null }
    $data = $res.Json.data
    if ($null -eq $data -or $data.hasBroken -or $data.truncated) { return $null }
    if ($data.encoding.name -and $data.encoding.name -notin @('utf-8', 'ascii')) { return $null }
    return [string]$data.text
}

function Read-SzaFileDoLastBytesText {
    <#
    .SYNOPSIS
        Reads UTF-8 text of at most the last -MaxBytes bytes of -Path via `filedo read-text --offset -N --only text`,
        falling back to a delete-shared [IO.FileStream] seek/read when FileDO is absent, older, or cannot decode cleanly.
        Returns [pscustomobject]@{ Text = [string]; StartOffset = [long] }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidateRange(1, [int]::MaxValue)][int]$MaxBytes
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        if ((Test-SzaFileDoCliOption -Operation 'read-text' -Option '--offset') -and
            (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--only')) {
            $cap = [long]$MaxBytes + 4096
            $res = Invoke-SzaFileDoJson -Operation 'read-text' -Step 'read-text-tail-bytes' -AllowExitCodes @(0, 2, 10, 11) -NoStat `
                -Arguments @('read-text', $full, '--offset', "-$MaxBytes", '--only', 'text', '--max-bytes', "$cap")
            $exitCode = $res.ExitCode
            if ($res.Available -and $res.ExitCode -eq 11) {
                $way = 'filedo'
                throw [IO.FileNotFoundException]::new("File not found: '$Path'", $full)
            }
            if ($res.Available -and $res.Ok -and $res.ExitCode -eq 0 -and $res.Json -and $res.Json.data) {
                $data = $res.Json.data
                $encName = if ($data.PSObject.Properties['encoding'] -and $null -ne $data.encoding -and $data.encoding.PSObject.Properties['name']) { ([string]$data.encoding.name).ToLowerInvariant() } else { '' }
                $hasBroken = [bool]($data.PSObject.Properties['hasBroken'] -and $data.hasBroken)
                $truncated = [bool]($data.PSObject.Properties['truncated'] -and $data.truncated)
                if (-not $hasBroken -and -not $truncated -and (-not $encName -or $encName -in @('utf-8', 'ascii'))) {
                    $way = 'filedo'
                    $startOffset = if ($data.PSObject.Properties['offset']) { [long]$data.offset } else { [long]0 }
                    return [pscustomobject]@{ Text = [string]$data.text; StartOffset = $startOffset }
                }
                $reason = if ($hasBroken) { 'utf8-broken' } elseif ($truncated) { 'truncated' } else { 'encoding-fallback' }
            } elseif ($res.Available) {
                $reason = if ($res.Json -and $res.Json.PSObject.Properties['reason'] -and $res.Json.reason) { [string]$res.Json.reason } else { "exit-$($res.ExitCode)" }
            } else {
                $reason = Get-SzaFileDoFallbackReason 'op-missing'
            }
        } else {
            $reason = Get-SzaFileDoFallbackReason 'option-missing'
        }
        $fs = [IO.FileStream]::new($full, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try {
            $start = [Math]::Max([long]0, $fs.Length - $MaxBytes)
            $take = [int]($fs.Length - $start)
            $null = $fs.Seek($start, [IO.SeekOrigin]::Begin)
            $buf = [byte[]]::new($take)
            $n = 0
            while ($n -lt $take) {
                $r = $fs.Read($buf, $n, $take - $n)
                if ($r -le 0) { break }
                $n += $r
            }
            $text = [Text.Encoding]::UTF8.GetString($buf, 0, $n)
            if ($start -eq 0 -and $text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
            $exitCode = 0
            return [pscustomobject]@{ Text = $text; StartOffset = $start }
        } finally {
            $fs.Dispose()
        }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'read-text-tail-bytes' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'read-text'
    }
}

function Get-SzaFileDoUrlStatus {
    <#
    .SYNOPSIS
        Checks an HTTP(S) URL status code via `filedo fetch check`, falling back to Invoke-WebRequest HEAD->GET
        when FileDO is absent, disabled, or lacks `fetch check`. Returns 0 on network, TLS, or timeout failure.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Url,
        [int]$TimeoutSec = 20,
        [int]$MaxRedirects = 10
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        if (Test-SzaFileDoCliOperation 'fetch check') {
            $res = Invoke-SzaFileDoJson -Operation 'fetch check' -Step 'fetch-check' -AllowExitCodes @(0, 1, 2, 15) -NoStat `
                -Arguments @('fetch', 'check', $Url, '--timeout', "${TimeoutSec}s", '--max-redirects', "$MaxRedirects")
            if ($res.Available) {
                $way = 'filedo'
                $exitCode = $res.ExitCode
                if ($res.ExitCode -eq 0 -and $res.Json -and $res.Json.data -and $res.Json.data.PSObject.Properties['statusCode']) {
                    return [int]$res.Json.data.statusCode
                }
                if ($res.ExitCode -in @(1, 2, 15)) {
                    if ($res.Json -and $res.Json.PSObject.Properties['reason'] -and $res.Json.reason) { $reason = [string]$res.Json.reason }
                    return 0
                }
                $way = 'fallback'
                $reason = if ($res.Json -and $res.Json.PSObject.Properties['reason'] -and $res.Json.reason) { [string]$res.Json.reason } else { "exit-$($res.ExitCode)" }
            } else {
                $reason = Get-SzaFileDoFallbackReason 'op-missing'
            }
        } else {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        }
        $exitCode = 0
        foreach ($method in 'Head', 'Get') {
            try {
                $response = Invoke-WebRequest -Uri $Url -Method $method -MaximumRedirection $MaxRedirects -TimeoutSec $TimeoutSec `
                    -SkipHttpErrorCheck -ErrorAction Stop
                $code = [int]$response.StatusCode
                if ($method -eq 'Head' -and $code -in 403, 405, 501) { continue }
                return $code
            } catch {
                return 0
            }
        }
        return 0
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'fetch-check' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'fetch check'
    }
}

function Read-SzaFileDoBytes {
    <#
    .SYNOPSIS
        Reads exact raw bytes from -Path via `filedo read-text --base64` (without `--only text`),
        falling back to [IO.File]::ReadAllBytes when FileDO is unavailable or lacks `--base64`.
    #>
    [CmdletBinding()]
    [OutputType([byte[]])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [int]$MaxBytes = 0,
        # Bytes from this position on, for a reader that follows a growing file.
        [long]$Offset = 0
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        if ((Test-SzaFileDoCliOption -Operation 'read-text' -Option '--base64') -and
            ($Offset -le 0 -or (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--offset')) -and
            ($MaxBytes -le 0 -or (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--length'))) {
            $way = 'filedo'
            $limit = [long]$MaxBytes
            if ($limit -le 0) {
                try {
                    $fileLen = [IO.FileInfo]::new($full).Length
                    if ($fileLen -gt 1048576) { $limit = [long]($fileLen + 4096) }
                } catch { }
            }
            $ms = [IO.MemoryStream]::new()
            $from = [Math]::Max([long]0, $Offset)
            $needFallback = $false
            try {
                while ($true) {
                    $argsList = [System.Collections.Generic.List[string]]::new()
                    [void]$argsList.Add('read-text')
                    [void]$argsList.Add($full)
                    [void]$argsList.Add('--base64')
                    if ($from -gt 0) {
                        [void]$argsList.Add('--offset')
                        [void]$argsList.Add([string]$from)
                    }
                    # --max-bytes refuses a longer file; --length takes its first bytes.
                    if ($MaxBytes -gt 0) {
                        [void]$argsList.Add('--length')
                        [void]$argsList.Add([string]$MaxBytes)
                    }
                    if ($limit -gt 0) {
                        [void]$argsList.Add('--max-bytes')
                        [void]$argsList.Add([string]$limit)
                    }
                    $res = Invoke-SzaFileDoJson -Operation 'read-text' -Arguments $argsList.ToArray() -AllowExitCodes @(0, 11) -NoStat
                    $exitCode = $res.ExitCode
                    if ($res.ExitCode -eq 11) {
                        throw [IO.FileNotFoundException]::new("File not found: '$Path'", $full)
                    }
                    if (-not $res.Ok -or $res.ExitCode -ne 0 -or -not $res.Json -or -not $res.Json.data -or -not $res.Json.data.PSObject.Properties['base64']) {
                        $msg = if ($res.Friction) { $res.Friction } elseif ($res.Json -and $res.Json.PSObject.Properties['message']) { [string]$res.Json.message } else { '' }
                        throw "filedo read-text --base64 failed for '$Path' (exit $($res.ExitCode)): $msg"
                    }
                    $d = $res.Json.data
                    $b64 = [string]$d.base64
                    if ($b64.Length -gt 0) {
                        $chunk = [Convert]::FromBase64String($b64)
                        if ($chunk.Length -gt 0) { $ms.Write($chunk, 0, $chunk.Length) }
                    }
                    if ($MaxBytes -gt 0) { break }
                    $eof = if ($d.PSObject.Properties['endOfFile']) { [bool]$d.endOfFile } else { $true }
                    if ($eof) { break }
                    $nextOff = if ($d.PSObject.Properties['nextOffset']) { [long]$d.nextOffset } else { $from }
                    if ($nextOff -le $from) {
                        $needFallback = $true
                        break
                    }
                    $from = $nextOff
                }
                if (-not $needFallback) {
                    return , $ms.ToArray()
                }
                $way = 'fallback'
                $reason = 'partial-result'
            } finally {
                $ms.Dispose()
            }
        } else {
            $reason = if (Test-SzaFileDoCliOperation 'read-text') { 'option-missing' } else { Get-SzaFileDoFallbackReason 'op-missing' }
        }
        $stream = [IO.FileStream]::new($full, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            $start = [Math]::Min($stream.Length, [Math]::Max([long]0, $Offset))
            $take = $stream.Length - $start
            if ($MaxBytes -gt 0) { $take = [Math]::Min($take, [long]$MaxBytes) }
            $null = $stream.Seek($start, [IO.SeekOrigin]::Begin)
            $bytes = [byte[]]::new($take)
            $got = 0
            while ($got -lt $take) {
                $n = $stream.Read($bytes, $got, $take - $got)
                if ($n -le 0) { break }
                $got += $n
            }
            if ($got -lt $take) { [Array]::Resize([ref]$bytes, $got) }
        } finally {
            $stream.Dispose()
        }
        $exitCode = 0
        return , $bytes
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'read-bytes' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'read-text'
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

function Resolve-SzaFileDoExistsTarget {
    # The full path `filedo exists` is asked about, resolved as Test-Path -LiteralPath resolves it (~, PSDrives,
    # the PowerShell location), or $null when only Test-Path can answer: $null, a list, a blank string, another
    # provider, an unknown drive, or a path that a command line or a list file would change.
    param([AllowNull()][object]$Path)
    if ($null -eq $Path -or ($Path -isnot [string] -and $Path -is [Collections.IEnumerable])) { return $null }
    $text = [string]$Path
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    $provider = $null
    $drive = $null
    try {
        $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($text, [ref]$provider, [ref]$drive)
    } catch {
        return $null
    }
    if ($provider.Name -ne 'FileSystem' -or [string]::IsNullOrWhiteSpace($full)) { return $null }
    if ($full -ne $full.Trim() -or $full.IndexOfAny([char[]]@("`r", "`n", '"')) -ge 0) { return $null }
    # Legacy native argument passing turns a quoted trailing backslash into a quote.
    if ($full.EndsWith('\') -and $full.IndexOf(' ') -ge 0) { return $null }
    return $full
}

function Test-SzaFileDoNativePath {
    # The reference answer, on the caller's own value: the same errors for $null, the same array for a list.
    param([AllowNull()][object]$Path, [string]$PathType = 'Any', [switch]$DotNet)
    if ($DotNet) {
        # What [IO.File]::Exists and [IO.Directory]::Exists answer for the same argument.
        $text = [string]$Path
        if ($PathType -eq 'Leaf') { return [IO.File]::Exists($text) }
        if ($PathType -eq 'Container') { return [IO.Directory]::Exists($text) }
        return ([IO.File]::Exists($text) -or [IO.Directory]::Exists($text))
    }
    if ($PathType -eq 'Any') { return Test-Path -LiteralPath $Path }
    return Test-Path -LiteralPath $Path -PathType $PathType
}

function Resolve-SzaFileDoDotNetTarget {
    # The full path .NET would look at (process folder, '~' and PSDrives as plain text), or $null when .NET must
    # answer itself: a blank or invalid string, a file path ending in a separator, an unsafe command line.
    param([AllowNull()][object]$Path, [string]$PathType)
    $text = [string]$Path
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    if ($PathType -eq 'Leaf' -and ($text.EndsWith('\') -or $text.EndsWith('/'))) { return $null }
    try { $full = [IO.Path]::GetFullPath($text) } catch { return $null }
    if ($full -ne $full.Trim() -or $full.IndexOfAny([char[]]@("`r", "`n", '"')) -ge 0) { return $null }
    if ($full.EndsWith('\') -and $full.IndexOf(' ') -ge 0) { return $null }
    return $full
}

function ConvertFrom-SzaFileDoExistsEntry {
    # $true or $false for one entry of `filedo exists`, $null when only Test-Path can answer (exists is null for
    # what Windows would not tell about; kind 'link' does not say file or folder).
    param([AllowNull()][object]$Entry, [string]$PathType = 'Any')
    if ($null -eq $Entry -or -not $Entry.PSObject.Properties['exists'] -or $null -eq $Entry.exists) { return $null }
    if (-not [bool]$Entry.exists) { return $false }
    if ($PathType -eq 'Any') { return $true }
    $kind = if ($Entry.PSObject.Properties['kind']) { [string]$Entry.kind } else { '' }
    if ($kind -eq 'file') { return ($PathType -eq 'Leaf') }
    if ($kind -in @('folder', 'dir', 'directory')) { return ($PathType -eq 'Container') }
    return $null
}

function Invoke-SzaFileDoFastExists {
    # One compiled `exists` call for a set of full paths, or $null when it was not made: no compiled path, or the
    # call is due to the resident server. It counts towards that server, and the caller writes the statistics row.
    param([string[]]$Paths, [string]$PathType)
    $cli = Resolve-SzaFileDoCli
    if ($null -eq $cli) { return $null }
    $fast = Get-SzaFileDoFast
    if ($null -eq $fast) { return $null }
    $session = $ExecutionContext.SessionState.PSVariable
    # An open session answers by itself, and an opt-out has to close it: the script path does both.
    if ($null -ne $session.GetValue('global:SzaFileDoMcpClient')) { return $null }
    $after = $fast::McpThreshold([int]$session.GetValue('global:SzaFileDoMcpAfter'))
    $count = [int]$session.GetValue('global:SzaFileDoSingleReadCount') + 1
    if ($after -gt 0 -and $count -ge $after) { return $null }
    # A plain $null would reach the method as an empty step name.
    $run = $fast::Exists($cli, $Paths, $PathType, $false, [NullString]::Value)
    if ($null -ne $run -and $after -gt 0) { $global:SzaFileDoSingleReadCount = $count }
    return $run
}

function Test-SzaFileDoPath {
    <#
    .SYNOPSIS
        Tests whether -Path exists via `filedo exists`, answering as Test-Path -LiteralPath does.
    .DESCRIPTION
        Whatever FileDO cannot answer the same way goes to Test-Path: $null (the same binding error), a list, a
        blank string, a non-filesystem drive, an 'unknown' or 'link' answer, and a machine without FileDO.
        -DotNet answers as [IO.File]::Exists (Leaf) and [IO.Directory]::Exists (Container) do instead: the path is
        the argument as a string, resolved from the process folder, and nothing raises.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowNull()][AllowEmptyString()][AllowEmptyCollection()][object]$Path,
        [ValidateSet('Any', 'Leaf', 'Container')][string]$PathType = 'Any',
        [switch]$Resolve,
        [switch]$DotNet
    )
    $prior = $null
    $session = $ExecutionContext.SessionState
    # An open session answers by itself, and an opt-out has to close it: the full form does both.
    if ($null -eq $session.PSVariable.GetValue('global:SzaFileDoMcpClient') -and $null -ne ($cli = Resolve-SzaFileDoCli) -and
        $null -ne ($fast = Get-SzaFileDoFast)) {
        $count = [int]$session.PSVariable.GetValue('global:SzaFileDoSingleReadCount') + 1
        $prior = $fast::TestPath($cli, $session.Path, $Path, $PathType, $Resolve, $DotNet, $count, [int]$session.PSVariable.GetValue('global:SzaFileDoMcpAfter'))
        if ($null -ne $prior) {
            $global:SzaFileDoSingleReadCount = $count
            if ($prior.Ok) { return $prior.Answers[0] }
        }
    }
    return Test-SzaFileDoPathFull @PSBoundParameters -Prior $prior
}

function Test-SzaFileDoPathFull {
    # Test-SzaFileDoPath in full. -Prior is the fast path's run when its answer was not a clean success.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowNull()][AllowEmptyString()][AllowEmptyCollection()][object]$Path,
        [string]$PathType = 'Any',
        [switch]$Resolve,
        [switch]$DotNet,
        [AllowNull()][object]$Prior
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = if ($DotNet) { Resolve-SzaFileDoDotNetTarget -Path $Path -PathType $PathType } else { Resolve-SzaFileDoExistsTarget $Path }
        if ($null -eq $full) {
            $reason = 'native-path'
        } elseif ((Test-SzaFileDoCliOperation 'exists') -and (-not $Resolve -or (Test-SzaFileDoCliOption -Operation 'exists' -Option '--resolve'))) {
            $res = $null
            if ($null -eq $Prior -and (Test-Path -LiteralPath 'Function:\Invoke-SzaFileDoMcpExists')) {
                $res = Invoke-SzaFileDoMcpExists -Paths @($full) -Resolve:$Resolve
                if ($null -ne $res) { $reason = 'mcp' }
            }
            if ($null -eq $res) {
                $argsList = @('exists', $full)
                if ($Resolve) { $argsList += '--resolve' }
                $res = Invoke-SzaFileDoJson -Operation 'exists' -Arguments $argsList -AllowExitCodes @(0, 2, 10, 11, 12, 14, 15, 16) -NoStat -Prior $Prior
            }
            if ($res.Available -and $res.Json -and $res.Json.PSObject.Properties['data'] -and $res.Json.data -and $res.Json.data.PSObject.Properties['paths']) {
                $answer = ConvertFrom-SzaFileDoExistsEntry -Entry (@($res.Json.data.paths) | Select-Object -First 1) -PathType $PathType
                if ($null -ne $answer) {
                    $way = 'filedo'
                    $exitCode = $res.ExitCode
                    return $answer
                }
                $reason = 'unknown-answer'
            } else {
                $reason = if (-not $res.Available) { Get-SzaFileDoFallbackReason 'op-missing' } else { 'filedo-failed' }
            }
        } else {
            $reason = if (Test-SzaFileDoCliOperation 'exists') { 'option-missing' } else { Get-SzaFileDoFallbackReason 'op-missing' }
        }
        return Test-SzaFileDoNativePath -Path $Path -PathType $PathType -DotNet:$DotNet
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'exists' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'exists'
    }
}

function Test-SzaFileDoPaths {
    <#
    .SYNOPSIS
        Test-SzaFileDoPath for many paths with one `filedo exists` call; one [bool] per path, in input order.
    .DESCRIPTION
        A long list goes through --items-from. A path FileDO cannot answer the same way is asked of Test-Path, as
        in Test-SzaFileDoPath. A $null or empty list answers nothing. Wrap the call in @() to index or count it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowNull()][AllowEmptyString()][AllowEmptyCollection()][object[]]$Path,
        [ValidateSet('Any', 'Leaf', 'Container')][string]$PathType = 'Any'
    )
    if ($null -eq $Path -or $Path.Count -eq 0) { return }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $answers = [object[]]::new($Path.Count)
        $slots = [Collections.Generic.List[int]]::new()
        $targets = [Collections.Generic.List[string]]::new()
        for ($i = 0; $i -lt $Path.Count; $i++) {
            $full = Resolve-SzaFileDoExistsTarget $Path[$i]
            if ($null -ne $full) { $slots.Add($i); $targets.Add($full) }
        }

        if ($targets.Count -eq 0) {
            $reason = 'native-path'
        } elseif (-not (Test-SzaFileDoCliOperation 'exists')) {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        } else {
            $chars = 0
            foreach ($t in $targets) { $chars += $t.Length + 3 }
            $useList = ($targets.Count -gt 300 -or $chars -gt 30000) -and (Test-SzaFileDoCliOption -Operation 'exists' -Option '--items-from')
            $start = 0
            while ($start -lt $targets.Count) {
                $end = $start
                $chars = 0
                while ($end -lt $targets.Count -and ($useList -or $end -eq $start -or
                        (($end - $start) -lt 300 -and ($chars + $targets[$end].Length + 3) -le 30000))) {
                    $chars += $targets[$end].Length + 3
                    $end++
                }
                $names = [string[]]$targets.GetRange($start, $end - $start).ToArray()
                $listFile = ''
                try {
                    $res = $null
                    $prior = if ($useList) { $null } else { Invoke-SzaFileDoFastExists -Paths $names -PathType $PathType }
                    if ($null -ne $prior -and $null -ne $prior.Answers) {
                        for ($j = 0; $j -lt $names.Count; $j++) { $answers[$slots[$start + $j]] = $prior.Answers[$j] }
                        $way = 'filedo'
                        $exitCode = 0
                        $start = $end
                        continue
                    }
                    # A list too long for one command line stays on the one-shot --items-from form.
                    if (-not $useList -and $null -eq $prior -and (Test-Path -LiteralPath 'Function:\Invoke-SzaFileDoMcpExists')) {
                        $res = Invoke-SzaFileDoMcpExists -Paths $names
                        if ($null -ne $res) { $reason = 'mcp' }
                    }
                    if ($null -eq $res) {
                        if ($useList) {
                            $listFile = [IO.Path]::GetTempFileName()
                            [IO.File]::WriteAllLines($listFile, $names, [Text.UTF8Encoding]::new($false))
                            $argsList = [string[]]@('exists', '--items-from', $listFile)
                        } else {
                            $argsList = [string[]](@('exists') + $names)
                        }
                        $res = Invoke-SzaFileDoJson -Operation 'exists' -Arguments $argsList -AllowExitCodes @(0, 2, 10, 11, 12, 14, 15, 16) -NoStat -Prior $prior
                    }
                    $entries = @()
                    if ($res.Json -and $res.Json.PSObject.Properties['data'] -and $res.Json.data -and $res.Json.data.PSObject.Properties['paths']) {
                        $entries = @($res.Json.data.paths)
                    }
                    # Entries are matched by position, so an answer of another length is not used at all.
                    if ($entries.Count -eq $names.Count) {
                        for ($j = 0; $j -lt $entries.Count; $j++) {
                            $answers[$slots[$start + $j]] = ConvertFrom-SzaFileDoExistsEntry -Entry $entries[$j] -PathType $PathType
                        }
                        $way = 'filedo'
                        $exitCode = $res.ExitCode
                    } else {
                        $reason = 'filedo-failed'
                    }
                } catch {
                    $reason = 'error'
                    Write-Warning "[filedo-cli] a set of existence checks fell back to Test-Path: $($_.Exception.Message)"
                } finally {
                    if ($listFile -and [IO.File]::Exists($listFile)) { [IO.File]::Delete($listFile) }
                }
                $start = $end
            }
        }

        for ($i = 0; $i -lt $Path.Count; $i++) {
            if ($null -eq $answers[$i]) { $answers[$i] = [bool](Test-SzaFileDoNativePath -Path $Path[$i] -PathType $PathType) }
            [bool]$answers[$i]
        }
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'exists-set' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'exists'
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

function Add-SzaFileDoZipEntries {
    <#
    .SYNOPSIS
        Adds one or more files into a zip archive via `filedo archive add [--create] [--name-in-archive] [--replace]`,
        falling back to [IO.Compression.ZipFile].
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ArchivePath,
        [Parameter(Mandatory)][string[]]$Path,
        [string]$NameInArchive = '',
        [switch]$Create,
        [switch]$Replace
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $arcFull = ConvertTo-SzaFileDoFullPath $ArchivePath
        $arcParent = Split-Path -Parent $arcFull
        if ($arcParent -and -not [IO.Directory]::Exists($arcParent)) {
            [void][IO.Directory]::CreateDirectory($arcParent)
        }
        $fullPaths = @($Path | ForEach-Object { ConvertTo-SzaFileDoFullPath $_ })
        $useRename = (-not [string]::IsNullOrWhiteSpace($NameInArchive) -and $fullPaths.Count -eq 1)
        $hasOp = Test-SzaFileDoCliOperation 'archive add'
        $canCreate = (-not $Create -or (Test-SzaFileDoCliOption -Operation 'archive add' -Option '--create'))
        $canRename = (-not $useRename -or (Test-SzaFileDoCliOption -Operation 'archive add' -Option '--name-in-archive'))
        $canReplace = (-not $Replace -or (Test-SzaFileDoCliOption -Operation 'archive add' -Option '--replace'))
        if ($hasOp -and $canCreate -and $canRename -and $canReplace) {
            $way = 'filedo'
            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('archive')
            [void]$argsList.Add('add')
            [void]$argsList.Add($arcFull)
            foreach ($fp in $fullPaths) { [void]$argsList.Add($fp) }
            if ($Create) { [void]$argsList.Add('--create') }
            if ($useRename) {
                [void]$argsList.Add('--name-in-archive')
                [void]$argsList.Add(($NameInArchive -replace '\\', '/'))
            }
            if ($Replace) { [void]$argsList.Add('--replace') }
            $res = Invoke-SzaFileDoJson -Operation 'archive add' -Arguments $argsList.ToArray() -AllowExitCodes @(0) -NoStat
            $exitCode = $res.ExitCode
            if (-not $res.Ok) {
                throw "filedo archive add failed for '$ArchivePath' (exit $($res.ExitCode)): $($res.Friction)"
            }
            return
        }
        $reason = if ($hasOp) { 'option-missing' } else { Get-SzaFileDoFallbackReason 'op-missing' }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $mode = if ([IO.File]::Exists($arcFull)) { [IO.Compression.ZipArchiveMode]::Update } elseif ($Create) { [IO.Compression.ZipArchiveMode]::Create } else { throw [IO.FileNotFoundException]::new("Archive not found: '$ArchivePath'", $arcFull) }
        $zip = [IO.Compression.ZipFile]::Open($arcFull, $mode)
        try {
            foreach ($fp in $fullPaths) {
                $entryName = if ($useRename) { $NameInArchive -replace '\\', '/' } else { [IO.Path]::GetFileName($fp) }
                if ($Replace -and $mode -eq [IO.Compression.ZipArchiveMode]::Update) {
                    $existing = $zip.GetEntry($entryName)
                    if ($null -ne $existing) { $existing.Delete() }
                }
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $fp, $entryName, [IO.Compression.CompressionLevel]::Optimal)
            }
        } finally {
            $zip.Dispose()
        }
        $exitCode = 0
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'archive-add' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'archive add'
    }
}

function New-SzaFileDoZipFromMap {
    <#
    .SYNOPSIS
        Creates a zip archive from an entry-name -> source-file map via `filedo archive add --create --names-from`,
        falling back to [IO.Compression.ZipFile].
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Entries,
        [switch]$Replace
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $dstFull = ConvertTo-SzaFileDoFullPath $Destination
        $dstParent = Split-Path -Parent $dstFull
        if ($dstParent -and -not [IO.Directory]::Exists($dstParent)) {
            [void][IO.Directory]::CreateDirectory($dstParent)
        }
        if ($Replace -and [IO.File]::Exists($dstFull)) {
            Remove-SzaFileDoItem -Path $dstFull -Permanent -NoUndo
        }
        $pairs = [System.Collections.Generic.List[object]]::new()
        $hasUnsafeDelim = $false
        foreach ($entryKey in $Entries.Keys) {
            $entryNorm = ([string]$entryKey) -replace '\\', '/'
            $srcFull = ConvertTo-SzaFileDoFullPath ([string]$Entries[$entryKey])
            if ("$srcFull$entryNorm" -match "[\|\r\n]") { $hasUnsafeDelim = $true }
            [void]$pairs.Add(@{ Entry = $entryNorm; Source = $srcFull })
        }
        $canUseFileDo = ($pairs.Count -gt 0 -and -not $hasUnsafeDelim -and
            (Test-SzaFileDoCliOperation 'archive add') -and
            (Test-SzaFileDoCliOption -Operation 'archive add' -Option '--create') -and
            (Test-SzaFileDoCliOption -Operation 'archive add' -Option '--names-from'))
        if ($canUseFileDo) {
            $way = 'filedo'
            $mapFile = [IO.Path]::GetTempFileName()
            try {
                $lines = @($pairs | ForEach-Object { "$($_.Source)|$($_.Entry)" })
                [IO.File]::WriteAllLines($mapFile, $lines, [Text.UTF8Encoding]::new($false))
                $res = Invoke-SzaFileDoJson -Operation 'archive add' -Arguments @('archive', 'add', $dstFull, '--create', '--names-from', $mapFile) -AllowExitCodes @(0) -NoStat
                $exitCode = $res.ExitCode
                if (-not $res.Ok) {
                    throw "filedo archive add --names-from failed for '$Destination' (exit $($res.ExitCode)): $($res.Friction)"
                }
                return
            } finally {
                if ([IO.File]::Exists($mapFile)) { [IO.File]::Delete($mapFile) }
            }
        }
        $reason = if ($pairs.Count -eq 0) { 'empty-map' } elseif ($hasUnsafeDelim) { 'delimiter-fallback' } elseif (Test-SzaFileDoCliOperation 'archive add') { 'option-missing' } else { Get-SzaFileDoFallbackReason 'op-missing' }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::Open($dstFull, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($p in $pairs) {
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $p.Source, $p.Entry, [IO.Compression.CompressionLevel]::Optimal)
            }
        } finally {
            $zip.Dispose()
        }
        $exitCode = 0
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'archive-add-map' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'archive add'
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

# Loaded without asking whether it is there already: a cold Test-Path costs as much as the file.
$szaFileDoMcpPath = "$PSScriptRoot\filedo-mcp.ps1"
if ([IO.File]::Exists($szaFileDoMcpPath)) {
    . $szaFileDoMcpPath
}
