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

function Reset-SzaFileDoCliCache {
    $script:SzaFileDoCliCache = $null
    $script:SzaFileDoCliProbed = $false
    $script:SzaFileDoCliFallbackReason = ''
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
        [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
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
    $safe = $keyText
    foreach ($ch in [IO.Path]::GetInvalidFileNameChars()) {
        $safe = $safe.Replace($ch, [char]'_')
    }
    $safe = $safe.Replace([char]' ', [char]'_')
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

function Resolve-SzaFileDoCli {
    if ($env:FILEDO_CLI_DISABLE -eq '1') {
        $script:SzaFileDoCliFallbackReason = 'disabled'
        return $null
    }
    $probedVar = Get-SzaFileDoScriptVar 'SzaFileDoCliProbed'
    if ($null -ne $probedVar -and [bool]$probedVar.Value) {
        $cacheVar = Get-SzaFileDoScriptVar 'SzaFileDoCliCache'
        return $(if ($null -ne $cacheVar) { $cacheVar.Value } else { $null })
    }
    $script:SzaFileDoCliProbed = $true
    $script:SzaFileDoCliCache = $null
    $script:SzaFileDoCliFallbackReason = ''
    $probeSw = [Diagnostics.Stopwatch]::StartNew()

    $candidates = New-Object System.Collections.Generic.List[string]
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

    $ops = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $noHistOps = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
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
        [switch]$NoStat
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

    $argv = New-Object System.Collections.Generic.List[string]
    foreach ($a in $Arguments) {
        if ($null -ne $a -and $a -ne '') { [void]$argv.Add([string]$a) }
    }
    if ($cli.NoHistOps.Contains($Operation) -and ($argv -notcontains 'nohist') -and ($argv -notcontains 'no_history')) {
        [void]$argv.Add('nohist')
    }
    if ($argv -notcontains '--json') {
        [void]$argv.Add('--json')
    }

    $rawLines = @(Invoke-SzaFileDoExe -Exe $cli.Exe -Arguments $argv.ToArray())
    $exitCode = $LASTEXITCODE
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
            foreach ($entry in @($res.Json.data.files)) {
                if (-not $entry -or -not $entry.path -or -not $entry.hash) { continue }
                $rel = ([string]$entry.path) -replace '\\', '/'
                $hex = [string]$entry.hash
                $hex = if ($Upper) { $hex.ToUpperInvariant() } else { $hex.ToLowerInvariant() }
                $map[$rel] = $hex
                $abs = [IO.Path]::GetFullPath((Join-Path $full ($rel -replace '/', '\')))
                $map[$abs] = $hex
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

            $argsList = New-Object System.Collections.Generic.List[string]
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
            $argsList = New-Object System.Collections.Generic.List[string]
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
            $argsList = New-Object System.Collections.Generic.List[string]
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
    # Get-Process as the fallback. FileDO matches image names including `.exe`.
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
        $exeName = if ($Name -match '\.exe$') { $Name } else { "$Name.exe" }
        if (Test-SzaFileDoCliOperation 'query processes') {
            $res = Invoke-SzaFileDoJson -Operation 'query processes' -Arguments @('query', 'processes', '--name', $exeName) -AllowExitCodes @(0) -NoStat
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

function Find-SzaFileDoFile {
    <#
    .SYNOPSIS
        Full paths of the files under -Root whose name matches -Name (`*.ext` or a literal name): the answer of
        `Get-ChildItem -LiteralPath <root> -Recurse -File -Filter <name>`, taken from the FileDO service index
        (`filedo list`) while the service runs, and natively otherwise.
    .DESCRIPTION
        Without the service, `filedo list --full-walk` misses folders ending with a dot or space (FILEDO-1094)
        and walks roughly 3x slower on large trees (FILEDO-1108), so the native walk is used and recorded with
        reason `no-service`.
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
            if (-not (Test-SzaFileDoService)) {
                $reason = 'no-service'
            } elseif (-not (Test-SzaFileDoCliOperation 'list')) {
                $reason = Get-SzaFileDoFallbackReason 'op-missing'
            } else {
                $res = Invoke-SzaFileDoJson -Operation 'list' -Arguments @('list', $full, '--name', $Name, '--type', 'file') -NoStat
                # A partial answer (cut, incomplete or with unreadable entries) is not used.
                if ($res.Ok -and -not $res.Json.data.truncated -and -not $res.Json.data.incomplete -and [int]$res.Json.numbers.unreadableEntries -eq 0) {
                    $way = 'filedo'
                    $exitCode = $res.ExitCode
                    # filedo lists hidden entries; Get-ChildItem without -Force neither lists them nor enters a
                    # hidden folder.
                    $rootLength = $full.TrimEnd('\', '/').Length
                    $hidden = @{}
                    $found = foreach ($entry in @($res.Json.data.files)) {
                        $path = [IO.Path]::GetFullPath([IO.Path]::Combine($full, [string]$entry.path))
                        $at = $path
                        $skip = $false
                        while (-not $skip -and $at -and $at.TrimEnd('\', '/').Length -gt $rootLength) {
                            if (-not $hidden.ContainsKey($at)) {
                                # An entry gone since it was listed is skipped as well.
                                try { $hidden[$at] = ([IO.File]::GetAttributes($at) -band [IO.FileAttributes]::Hidden) -ne 0 } catch { $hidden[$at] = $true }
                            }
                            $skip = $hidden[$at]
                            $at = [IO.Path]::GetDirectoryName($at)
                        }
                        if (-not $skip) { $path }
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
            $stored = @($Listed | Where-Object { & $matching $_.Name } | ForEach-Object { $_.Name }) | Select-Object -First 1
            if (-not $stored) { return $null }
            $tmp = Join-Path ([IO.Path]::GetTempPath()) ('sza-zip-entry-' + [guid]::NewGuid().ToString('N'))
            try {
                $res = Invoke-SzaFileDoJson -Operation 'archive extract' -Arguments @('archive', 'extract', $full, '--entry', $stored, '--out', $tmp) -NoStat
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
        With -Replace, existing files at destination are overwritten (`--replace`). `filedo archive extract`
        does not yet expose `--no-undo` (filedo:FILEDO-1130), so overwritten files go through Recycle Bin
        undo unless a future FileDO build advertises `--no-undo`. Compatible with PowerShell 5.1 and 7.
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
            $argsList = New-Object System.Collections.Generic.List[string]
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
        $argsList = New-Object System.Collections.Generic.List[string]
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
        $items = New-Object System.Collections.Generic.List[object]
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
            $argsList = New-Object System.Collections.Generic.List[string]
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

function Get-SzaFileDoChildFiles {
    <#
    .SYNOPSIS
        Files in -Path matching -Filter (optionally recursive) as [IO.FileInfo], using `filedo list`
        while the service runs and Get-ChildItem otherwise.
    .DESCRIPTION
        Reads [IO.FileInfo] for the returned paths so callers keep sub-second LastWriteTime/Length
        parity with Get-ChildItem (filedo:FILEDO-1106). Hidden entries are skipped to match
        Get-ChildItem without -Force (filedo:FILEDO-1132). Without the service, falls back to
        Get-ChildItem with reason `no-service` (filedo:FILEDO-1094, filedo:FILEDO-1108).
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
        if (-not (Test-SzaFileDoService)) {
            $reason = 'no-service'
        } elseif (-not (Test-SzaFileDoCliOperation 'list')) {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        } else {
            try {
                $argsList = New-Object System.Collections.Generic.List[string]
                [void]$argsList.Add('list')
                [void]$argsList.Add($full)
                if (-not $Recurse) {
                    [void]$argsList.Add('--depth')
                    [void]$argsList.Add('1')
                }
                if ($Filter -and $Filter -ne '*') {
                    [void]$argsList.Add('--name')
                    [void]$argsList.Add($Filter)
                }
                [void]$argsList.Add('--type')
                [void]$argsList.Add('file')
                $res = Invoke-SzaFileDoJson -Operation 'list' -Arguments $argsList.ToArray() -AllowExitCodes @(0, 11) -NoStat
                if ($res.Available -and $res.ExitCode -eq 11) {
                    $way = 'filedo'
                    $exitCode = 11
                    return @()
                }
                if ($res.Ok -and $res.ExitCode -eq 0 -and -not $res.Json.data.truncated -and -not $res.Json.data.incomplete -and [int]$res.Json.numbers.unreadableEntries -eq 0) {
                    $way = 'filedo'
                    $exitCode = 0
                    $rootLength = $full.TrimEnd('\', '/').Length
                    $hidden = @{}
                    $found = New-Object System.Collections.Generic.List[object]
                    foreach ($entry in @($res.Json.data.files)) {
                        if (-not $entry -or -not $entry.path) { continue }
                        $itemPath = [IO.Path]::GetFullPath([IO.Path]::Combine($full, [string]$entry.path))
                        if (-not $IncludeHidden -and (Test-SzaFileDoHiddenUnderRoot -Path $itemPath -RootLength $rootLength -Cache $hidden)) { continue }
                        try {
                            $fi = [IO.FileInfo]::new($itemPath)
                            if ($fi.Exists) { [void]$found.Add($fi) }
                        } catch { }
                    }
                    return $found.ToArray()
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
        Immediate child directory full paths of -Path using `filedo list --depth 1 --type dir`
        while the service runs, and native [IO.Directory]::EnumerateDirectories otherwise.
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
        if (-not (Test-SzaFileDoService)) {
            $reason = 'no-service'
        } elseif (-not (Test-SzaFileDoCliOperation 'list')) {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        } else {
            try {
                $argsList = New-Object System.Collections.Generic.List[string]
                [void]$argsList.Add('list')
                [void]$argsList.Add($full)
                [void]$argsList.Add('--depth')
                [void]$argsList.Add('1')
                if ($Filter -and $Filter -ne '*') {
                    [void]$argsList.Add('--name')
                    [void]$argsList.Add($Filter)
                }
                [void]$argsList.Add('--type')
                [void]$argsList.Add('dir')
                $res = Invoke-SzaFileDoJson -Operation 'list' -Arguments $argsList.ToArray() -AllowExitCodes @(0, 11) -NoStat
                if ($res.Available -and $res.ExitCode -eq 11) {
                    $way = 'filedo'
                    $exitCode = 11
                    return @()
                }
                if ($res.Ok -and $res.ExitCode -eq 0 -and -not $res.Json.data.truncated -and -not $res.Json.data.incomplete -and [int]$res.Json.numbers.unreadableEntries -eq 0) {
                    $way = 'filedo'
                    $exitCode = 0
                    $rootLength = $full.TrimEnd('\', '/').Length
                    $hidden = @{}
                    $found = New-Object System.Collections.Generic.List[string]
                    foreach ($entry in @($res.Json.data.entries)) {
                        if (-not $entry -or -not $entry.path) { continue }
                        $dirPath = [IO.Path]::GetFullPath([IO.Path]::Combine($full, [string]$entry.path))
                        if (-not $IncludeHidden -and (Test-SzaFileDoHiddenUnderRoot -Path $dirPath -RootLength $rootLength -Cache $hidden)) { continue }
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
        $out = New-Object System.Collections.Generic.List[string]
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
        [bool]$ExactStartTime = $false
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
    }
}

function Get-SzaFileDoProcesses {
    <#
    .SYNOPSIS
        Running process records via `filedo query processes` (fallback: Get-Process / Get-CimInstance).
    .DESCRIPTION
        FileDO emits `startedAt` truncated to whole seconds, so `ExactStartTime` is `$false` for
        FileDO rows; callers needing exact StartTime.Ticks must keep Get-Process.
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
            $argsList = New-Object System.Collections.Generic.List[string]
            [void]$argsList.Add('query')
            [void]$argsList.Add('processes')
            if ($ProcessId -gt 0) {
                [void]$argsList.Add('--pid')
                [void]$argsList.Add([string]$ProcessId)
            }
            $filterHere = ''
            if ($Name) {
                # FILEDO-1131: query processes --name requires the .exe suffix.
                $exeName = if ($Name -match '\.exe$') { $Name } else { "$Name.exe" }
                if ($Name -match '[*?]' -and -not (Test-SzaFileDoCliOption -Operation 'wait' -Option '--name')) {
                    $filterHere = $exeName
                } else {
                    [void]$argsList.Add('--name')
                    [void]$argsList.Add($exeName)
                }
            }
            if ($Details) { [void]$argsList.Add('--details') }
            $res = Invoke-SzaFileDoJson -Operation 'query processes' -Arguments $argsList.ToArray() -AllowExitCodes @(0) -NoStat
            if ($res.Available -and $res.Ok -and $null -ne $res.Json -and $res.Json.PSObject.Properties['data'] -and $null -ne $res.Json.data -and $res.Json.data.PSObject.Properties['processes']) {
                $way = 'filedo'
                $exitCode = $res.ExitCode
                $items = New-Object System.Collections.Generic.List[object]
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
                    $startedRaw = if ($props['startedAt']) { $p.startedAt } else { $null }
                    [void]$items.Add((New-SzaFileDoProcessRecord -ProcessId $pidVal -ParentProcessId $parentVal -Name $nameVal -Path $pathVal -CommandLine $cmdVal -CPU $cpuVal -StartedAtUtc (ConvertFrom-SzaFileDoIsoUtc $startedRaw)))
                }
                return $items.ToArray()
            }
            $exitCode = $res.ExitCode
            $reason = if (-not $res.Available) { Get-SzaFileDoFallbackReason 'op-missing' } else { 'filedo-failed' }
        } else {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        }

        $items = New-Object System.Collections.Generic.List[object]
        if ($ProcessId -gt 0) {
            $gp = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
            if ($null -eq $gp) { $exitCode = 0; return @() }
            $startedUtc = $null; $exact = $false; $parentVal = 0; $pathVal = ''; $cmdVal = ''; $cpuVal = $null
            try { $startedUtc = $gp.StartTime.ToUniversalTime(); $exact = $true } catch { $startedUtc = $null }
            try { if ($gp.Path) { $pathVal = [string]$gp.Path } } catch { }
            try { if ($gp.PSObject.Properties['Parent'] -and $gp.Parent) { $parentVal = [int]$gp.Parent.Id } } catch { }
            try { if ($null -ne $gp.CPU) { $cpuVal = [double]$gp.CPU } } catch { }
            if ($null -eq $startedUtc -or $Details) {
                try {
                    $cim = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$ProcessId" -Property CreationDate, ParentProcessId, CommandLine, ExecutablePath -ErrorAction Stop
                    if ($null -eq $cim) { $exitCode = 0; return @() }
                    if ($null -eq $startedUtc -and $null -ne $cim.CreationDate) { $startedUtc = ([datetime]$cim.CreationDate).ToUniversalTime() }
                    if ($parentVal -eq 0 -and $null -ne $cim.ParentProcessId) { $parentVal = [int]$cim.ParentProcessId }
                    if (-not $pathVal -and $null -ne $cim.ExecutablePath) { $pathVal = [string]$cim.ExecutablePath }
                    if ($null -ne $cim.CommandLine) { $cmdVal = [string]$cim.CommandLine }
                } catch { }
            }
            [void]$items.Add((New-SzaFileDoProcessRecord -ProcessId ([int]$gp.Id) -ParentProcessId $parentVal -Name ([string]($gp.ProcessName + '.exe')) -Path $pathVal -CommandLine $cmdVal -CPU $cpuVal -StartedAtUtc $startedUtc -ExactStartTime $exact))
            $exitCode = 0
            return $items.ToArray()
        }

        if ($Details) {
            $exeFilter = if ($Name) { if ($Name -match '\.exe$') { $Name } else { "$Name.exe" } } else { '' }
            foreach ($c in @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, ExecutablePath, CommandLine, KernelModeTime, UserModeTime, CreationDate -ErrorAction Stop)) {
                if ($exeFilter -and [string]$c.Name -notlike $exeFilter) { continue }
                $cpuVal = if ($null -ne $c.KernelModeTime -and $null -ne $c.UserModeTime) { ([double]$c.KernelModeTime + [double]$c.UserModeTime) / 10000000.0 } else { $null }
                $startedUtc = if ($null -ne $c.CreationDate) { ([datetime]$c.CreationDate).ToUniversalTime() } else { $null }
                [void]$items.Add((New-SzaFileDoProcessRecord -ProcessId ([int]$c.ProcessId) -ParentProcessId ([int]$c.ParentProcessId) -Name ([string]$c.Name) -Path ([string]$c.ExecutablePath) -CommandLine ([string]$c.CommandLine) -CPU $cpuVal -StartedAtUtc $startedUtc))
            }
            $exitCode = 0
            return $items.ToArray()
        }

        $gpList = if ($Name) { @(Get-Process -Name ($Name -replace '\.exe$', '') -ErrorAction SilentlyContinue) } else { @(Get-Process -ErrorAction SilentlyContinue) }
        foreach ($gp in $gpList) {
            $startedUtc = $null; $exact = $false; $parentVal = 0; $pathVal = ''; $cpuVal = $null
            try { $startedUtc = $gp.StartTime.ToUniversalTime(); $exact = $true } catch { }
            try { if ($gp.Path) { $pathVal = [string]$gp.Path } } catch { }
            try { if ($gp.PSObject.Properties['Parent'] -and $gp.Parent) { $parentVal = [int]$gp.Parent.Id } } catch { }
            try { if ($null -ne $gp.CPU) { $cpuVal = [double]$gp.CPU } } catch { }
            [void]$items.Add((New-SzaFileDoProcessRecord -ProcessId ([int]$gp.Id) -ParentProcessId $parentVal -Name ([string]($gp.ProcessName + '.exe')) -Path $pathVal -CPU $cpuVal -StartedAtUtc $startedUtc -ExactStartTime $exact))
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
            $argsList = New-Object System.Collections.Generic.List[string]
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
            return [pscustomobject]@{
                Path       = $full
                SizeBytes  = $sz
                ModTimeUtc = $mt
                ExactTime  = $false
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
        $exitCode = 0
        return [pscustomobject]@{
            Path       = $full
            SizeBytes  = $sz
            ModTimeUtc = $mt
            ExactTime  = $true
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
                $argsList = New-Object System.Collections.Generic.List[string]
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
        return [string[]][IO.File]::ReadAllLines($full, [Text.Encoding]::UTF8)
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
        Immediate child files and directories of -Path matching -Filter as [IO.FileInfo]/[IO.DirectoryInfo],
        using `filedo list --depth 1 --type all` while the service runs and Get-ChildItem otherwise.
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
        if (-not (Test-SzaFileDoService)) {
            $reason = 'no-service'
        } elseif (-not (Test-SzaFileDoCliOperation 'list')) {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        } else {
            try {
                $argsList = New-Object System.Collections.Generic.List[string]
                [void]$argsList.Add('list')
                [void]$argsList.Add($full)
                [void]$argsList.Add('--depth')
                [void]$argsList.Add('1')
                if ($Filter -and $Filter -ne '*') {
                    [void]$argsList.Add('--name')
                    [void]$argsList.Add($Filter)
                }
                [void]$argsList.Add('--type')
                [void]$argsList.Add('all')
                $res = Invoke-SzaFileDoJson -Operation 'list' -Arguments $argsList.ToArray() -AllowExitCodes @(0, 11) -NoStat
                if ($res.Available -and $res.ExitCode -eq 11) {
                    $way = 'filedo'
                    $exitCode = 11
                    return @()
                }
                if ($res.Ok -and $res.ExitCode -eq 0 -and -not $res.Json.data.truncated -and -not $res.Json.data.incomplete -and [int]$res.Json.numbers.unreadableEntries -eq 0) {
                    $way = 'filedo'
                    $exitCode = 0
                    $rootLength = $full.TrimEnd('\', '/').Length
                    $hidden = @{}
                    $found = New-Object System.Collections.Generic.List[object]
                    foreach ($entry in @($res.Json.data.entries)) {
                        if (-not $entry -or -not $entry.path) { continue }
                        $itemPath = [IO.Path]::GetFullPath([IO.Path]::Combine($full, [string]$entry.path))
                        if (-not $IncludeHidden -and (Test-SzaFileDoHiddenUnderRoot -Path $itemPath -RootLength $rootLength -Cache $hidden)) { continue }
                        try {
                            $isDir = ($entry.PSObject.Properties['isDir'] -and [bool]$entry.isDir)
                            $info = if ($isDir) { [IO.DirectoryInfo]::new($itemPath) } else { [IO.FileInfo]::new($itemPath) }
                            if ($info.Exists) {
                                Add-Member -InputObject $info -NotePropertyName PSIsContainer -NotePropertyValue ([bool]$isDir) -Force
                                [void]$found.Add($info)
                            }
                        } catch { }
                    }
                    return $found.ToArray()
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
                $rootLength = $full.TrimEnd('\', '/').Length
                $hidden = @{}
                $answers[$i] = @(foreach ($entry in @(if ($isDir) { $data.entries } else { $data.files })) {
                        if (-not $entry -or -not $entry.path) { continue }
                        $itemPath = [IO.Path]::GetFullPath([IO.Path]::Combine($full, [string]$entry.path))
                        if (-not $q['IncludeHidden'] -and (Test-SzaFileDoHiddenUnderRoot -Path $itemPath -RootLength $rootLength -Cache $hidden)) { continue }
                        if ($isDir) { $itemPath; continue }
                        $info = [IO.FileInfo]::new($itemPath)
                        if ($info.Exists) { $info }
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
        -PreserveEol reconstructs exact CRLF/LF and trailing newline, falling back on mixed/CR/non-UTF8 input.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$NormalizeEol,
        [switch]$PreserveEol,
        [int]$MaxBytes = 0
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
            $limit = [long]$MaxBytes
            if ($limit -le 0) {
                try {
                    $fileLen = [IO.FileInfo]::new($full).Length
                    if ($fileLen -gt 1048576) { $limit = [long]($fileLen + 4096) }
                } catch { }
            }
            $res = $null
            if (Test-Path -LiteralPath 'Function:\Invoke-SzaFileDoMcpReadText') {
                $res = Invoke-SzaFileDoMcpReadText -FullPath $full -MaxBytes $limit -AllowExitCodes @(0, 10, 11)
            }
            $usedMcp = ($null -ne $res)
            if (-not $usedMcp) {
                $argsList = New-Object System.Collections.Generic.List[string]
                [void]$argsList.Add('read-text')
                [void]$argsList.Add($full)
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
            if ($res.ExitCode -eq 10 -and $res.Json -and $res.Json.PSObject.Properties['reason'] -and [string]$res.Json.reason -eq 'binary-file') {
                $binaryFallback = $true
                $way = 'fallback'
                $reason = 'binary-file'
                $exitCode = 0
            } elseif (-not $res.Ok -or $res.ExitCode -ne 0 -or -not $res.Json -or -not $res.Json.data -or -not $res.Json.data.PSObject.Properties['text']) {
                if ($usedMcp) { $reason = 'mcp' }
                $msg = if ($res.Friction) { $res.Friction } elseif ($res.Json -and $res.Json.PSObject.Properties['message']) { [string]$res.Json.message } else { '' }
                throw "filedo read-text failed for '$Path' (exit $($res.ExitCode)): $msg"
            } elseif ($PreserveEol) {
                $rebuilt = ConvertFrom-SzaFileDoReadTextData -Data $res.Json.data
                if ($rebuilt.Exact) {
                    if ($usedMcp) { $reason = 'mcp' }
                    return $rebuilt.Text
                }
                $way = 'fallback'
                $reason = $rebuilt.Reason
                $exitCode = 0
                return [IO.File]::ReadAllText($full, [Text.Encoding]::UTF8)
            } else {
                if ($usedMcp) { $reason = 'mcp' }
                $text = [string]$res.Json.data.text
                if ($NormalizeEol -and $res.Json.data.PSObject.Properties['trailingNewline'] -and [string]$res.Json.data.trailingNewline -and [string]$res.Json.data.trailingNewline -ne 'none') {
                    $text += "`n"
                }
                return $text
            }
        }
        if (-not $binaryFallback) { $reason = Get-SzaFileDoFallbackReason 'op-missing' }
        $raw = [IO.File]::ReadAllText($full, [Text.Encoding]::UTF8)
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
        Reads UTF-8 text and BOM flag in one `filedo read-text` call with exact EOL preservation,
        falling back to [IO.File]::ReadAllBytes on mixed/CR/broken/non-UTF8 input or when disabled.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [int]$MaxBytes = 0
    )
    $stored = if ($MaxBytes -le 0) { Get-SzaFileDoStoredText (ConvertTo-SzaFileDoFullPath $Path) }
    if ($null -ne $stored) {
        $hasCrLf = $stored.Text.Contains("`r`n")
        $hasBareLf = $stored.Text.Replace("`r`n", '').Contains("`n")
        $mixed = ($hasCrLf -and $hasBareLf)
        return [pscustomobject]@{
            Text        = $stored.Text
            HasBom      = $stored.HasBom
            LineEndings = $(if ($mixed) { 'mixed' } elseif ($hasCrLf) { 'crlf' } elseif ($hasBareLf) { 'lf' } else { 'none' })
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
            $limit = [long]$MaxBytes
            if ($limit -le 0) {
                try {
                    $fileLen = [IO.FileInfo]::new($full).Length
                    if ($fileLen -gt 1048576) { $limit = [long]($fileLen + 4096) }
                } catch { }
            }
            $res = $null
            if (Test-Path -LiteralPath 'Function:\Invoke-SzaFileDoMcpReadText') {
                $res = Invoke-SzaFileDoMcpReadText -FullPath $full -MaxBytes $limit -AllowExitCodes @(0, 10, 11)
            }
            $usedMcp = ($null -ne $res)
            if (-not $usedMcp) {
                $argsList = New-Object System.Collections.Generic.List[string]
                [void]$argsList.Add('read-text')
                [void]$argsList.Add($full)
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
            if ($res.ExitCode -eq 10 -and $res.Json -and $res.Json.PSObject.Properties['reason'] -and [string]$res.Json.reason -eq 'binary-file') {
                $binaryFallback = $true
                $way = 'fallback'
                $reason = 'binary-file'
                $exitCode = 0
            } elseif (-not $res.Ok -or $res.ExitCode -ne 0 -or -not $res.Json -or -not $res.Json.data -or -not $res.Json.data.PSObject.Properties['text']) {
                if ($usedMcp) { $reason = 'mcp' }
                $msg = if ($res.Friction) { $res.Friction } elseif ($res.Json -and $res.Json.PSObject.Properties['message']) { [string]$res.Json.message } else { '' }
                throw "filedo read-text failed for '$Path' (exit $($res.ExitCode)): $msg"
            } else {
                $rebuilt = ConvertFrom-SzaFileDoReadTextData -Data $res.Json.data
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
        } else {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        }

        $bytes = [IO.File]::ReadAllBytes($full)
        $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        $off = if ($hasBom) { 3 } else { 0 }
        $text = [Text.UTF8Encoding]::new($false).GetString($bytes, $off, $bytes.Length - $off)
        $hasCrLf = $text.Contains("`r`n")
        $hasBareLf = ($text -replace "`r`n", '').Contains("`n")
        $mixed = ($hasCrLf -and $hasBareLf)
        $le = if ($mixed) { 'mixed' } elseif ($hasCrLf) { 'crlf' } elseif ($hasBareLf) { 'lf' } else { 'none' }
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
            $argsList = New-Object System.Collections.Generic.List[string]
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
    $sb = New-Object System.Text.StringBuilder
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

function Set-SzaFileDoText {
    <#
    .SYNOPSIS
        Writes exact UTF-8 (no BOM) text to -Path via `filedo write-text --stdin`, falling back to
        [IO.File]::WriteAllText with UTF8Encoding($false).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowEmptyString()][Parameter(Mandatory)][string]$Content,
        [switch]$Replace,
        # Adds to the end of the file; only for a caller that checked write-text declares --append.
        [switch]$Append,
        [switch]$Bom
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $cli = Resolve-SzaFileDoCli
        if ($null -ne $cli -and $cli.Ops.Contains('write-text')) {
            $way = 'filedo'
            $argv = New-Object System.Collections.Generic.List[string]
            [void]$argv.Add('write-text')
            [void]$argv.Add($full)
            [void]$argv.Add('--stdin')
            if ($Replace) { [void]$argv.Add('--replace') }
            if ($Append) { [void]$argv.Add('--append') }
            if ($Bom) { [void]$argv.Add('--bom') }
            if ($cli.NoHistOps.Contains('write-text')) { [void]$argv.Add('nohist') }
            [void]$argv.Add('--json')

            $psi = [Diagnostics.ProcessStartInfo]::new($cli.Exe)
            if ($psi.PSObject.Properties['ArgumentList']) {
                foreach ($a in $argv) { $psi.ArgumentList.Add($a) }
            } else {
                $psi.Arguments = (($argv | ForEach-Object { Format-SzaFileDoWindowsArg $_ }) -join ' ')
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
                $exitCode = $proc.ExitCode
                $rawText = [string]$outTask.Result + [string]$errTask.Result
            } finally {
                $proc.Dispose()
            }

            $lastLine = @(($rawText -split "`r?`n") | ForEach-Object { $_.Trim() } | Where-Object { $_ }) | Select-Object -Last 1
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
                throw "filedo write-text failed for '$Path' (exit $exitCode): $friction"
            }
            return
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        if ($Append) {
            [IO.File]::AppendAllText($full, $Content, [Text.UTF8Encoding]::new([bool]$Bom))
        } else {
            [IO.File]::WriteAllText($full, $Content, [Text.UTF8Encoding]::new($false))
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
        [Parameter(Mandatory)][string]$Content
    )
    $full = ConvertTo-SzaFileDoFullPath $Path
    if (Test-SzaFileDoCliOption -Operation 'write-text' -Option '--append') {
        $info = [IO.FileInfo]::new($full)
        try {
            Set-SzaFileDoText -Path $full -Content $Content -Append -Bom:(-not $info.Exists -or $info.Length -eq 0)
            return
        } catch {
            Write-Warning "[filedo-cli] append fell back to .NET: $($_.Exception.Message)"
        }
    }
    [IO.File]::AppendAllText($full, $Content, [Text.Encoding]::UTF8)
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

if (-not (Test-Path -LiteralPath 'Function:\Invoke-SzaFileDoMcpReadText')) {
    $szaFileDoMcpPath = Join-Path $PSScriptRoot 'filedo-mcp.ps1'
    if ([IO.File]::Exists($szaFileDoMcpPath)) {
        . $szaFileDoMcpPath
    }
}
