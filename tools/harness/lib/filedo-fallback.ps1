<#
.SYNOPSIS
    Fallback/full paths, probe cache, friction records, exe/JSON helpers (lazy-loaded by filedo-cli.ps1).
#>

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

function Read-SzaFileDoNativeText {
    param(
        [Parameter(Mandatory)][string]$FullPath,
        [bool]$StrictUtf8 = $false
    )
    $fs = [IO.FileStream]::new($FullPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try {
        $sr = [IO.StreamReader]::new($fs, [Text.UTF8Encoding]::new($false, $StrictUtf8), (-not $StrictUtf8))
        try {
            $text = $sr.ReadToEnd()
            if ($StrictUtf8 -and $text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
            return $text
        } finally { $sr.Dispose() }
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
            if ($null -eq $prior -and (Test-SzaFileDoMcpReady)) {
                $mcpOnly = if ($useKeepEol -or ($useEncoding -and $hasOnly)) { 'text' } else { '' }
                $mcpEnc = if ($useEncoding) { 'utf-8' } else { '' }
                $res = Invoke-SzaFileDoMcpReadText -FullPath $full -MaxBytes $limit -KeepEol:$useKeepEol -Only $mcpOnly -Encoding $mcpEnc -AllowExitCodes @(0, 2, 10, 11)
            }
            $usedMcp = ($null -ne $res)
            $resVia = if ($usedMcp) { [string]$res.Via } else { '' }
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
                if ($usedMcp) { $reason = $resVia }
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
                if ($usedMcp) { $reason = $resVia }
                $msg = if ($res.Json.PSObject.Properties['message'] -and $res.Json.message) { [string]$res.Json.message } else { 'encoding-refused' }
                throw [Text.DecoderFallbackException]::new("filedo read-text encoding-refused for '$Path': $msg")
            }
            if ($res.ExitCode -eq 10 -and $jsonReason -eq 'binary-file') {
                $binaryFallback = $true
                $way = 'fallback'
                $reason = 'binary-file'
                $exitCode = 0
            } elseif (-not $res.Ok -or $res.ExitCode -ne 0 -or -not $res.Json -or -not $res.Json.data -or -not $res.Json.data.PSObject.Properties['text']) {
                if ($usedMcp) { $reason = $resVia }
                $msg = if ($res.Friction) { $res.Friction } elseif ($res.Json -and $res.Json.PSObject.Properties['message']) { [string]$res.Json.message } else { '' }
                throw "filedo read-text failed for '$Path' (exit $($res.ExitCode)): $msg"
            } elseif ($PreserveEol) {
                $data = $res.Json.data
                if ($useKeepEol) {
                    $encName = if ($data.PSObject.Properties['encoding'] -and $null -ne $data.encoding -and $data.encoding.PSObject.Properties['name']) { ([string]$data.encoding.name).ToLowerInvariant() } else { '' }
                    $hasBroken = [bool]($data.PSObject.Properties['hasBroken'] -and $data.hasBroken)
                    $brokenOk = (-not $hasBroken) -or (Test-SzaFileDoControlCharsOnly $data)
                    if ($brokenOk -and (-not $encName -or $encName -in @('utf-8', 'ascii'))) {
                        if ($usedMcp) { $reason = $resVia }
                        return [string]$data.text
                    }
                    $way = 'fallback'
                    $reason = if (-not $brokenOk) { 'utf8-broken' } else { 'encoding-fallback' }
                    $exitCode = 0
                    return Read-SzaFileDoNativeText -FullPath $full -StrictUtf8 ([bool]$StrictUtf8)
                }
                $rebuilt = ConvertFrom-SzaFileDoReadTextData -Data $data
                if ($rebuilt.Exact) {
                    if ($usedMcp) { $reason = $resVia }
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
                    $brokenBad = $hasBroken -and -not (Test-SzaFileDoControlCharsOnly $data)
                    if ($brokenBad -or ($encName -and $encName -notin @('utf-8', 'ascii'))) {
                        $way = 'fallback'
                        $reason = if ($brokenBad) { 'utf8-broken' } else { 'encoding-fallback' }
                        $exitCode = 0
                        $rawStrict = Read-SzaFileDoNativeText -FullPath $full -StrictUtf8 $true
                        if ($NormalizeEol) { return $rawStrict.Replace("`r`n", "`n").Replace("`r", "`n") }
                        return $rawStrict
                    }
                }
                if ($usedMcp) { $reason = $resVia }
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
            if ($null -eq $Prior -and (Test-SzaFileDoMcpReady)) {
                $res = Invoke-SzaFileDoMcpExists -Paths @($full) -Resolve:$Resolve
                if ($null -ne $res) { $reason = [string]$res.Via }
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

function Test-SzaFileDoControlCharsOnly {
    param([AllowNull()]$Data)
    if ($null -eq $Data) { return $false }
    $dp = $Data.PSObject.Properties
    if (-not $dp['encoding'] -or $null -eq $Data.encoding) { return $false }
    $ep = $Data.encoding.PSObject.Properties
    $encName = if ($ep['name'] -and $null -ne $Data.encoding.name) { ([string]$Data.encoding.name).ToLowerInvariant() } else { '' }
    if ($encName -notin @('utf-8', 'ascii')) { return $false }
    if (-not $dp['broken'] -or $null -eq $Data.broken) { return $false }
    $broken = $Data.broken
    if ($broken -is [string] -or $broken -is [ValueType] -or $broken -is [Collections.IEnumerable]) { return $false }
    $hasCtrl = $false
    $ctrlCount = 0.0
    foreach ($prop in $broken.PSObject.Properties) {
        $name = $prop.Name
        $val = $prop.Value
        if ($name -ceq 'controlCharCount') {
            if (-not ($val -is [ValueType]) -or $val -is [bool] -or $val -is [char]) { return $false }
            $ctrlCount = [double]$val
            $hasCtrl = $true
        } elseif ($name -ceq 'controlCharLines') {
            if ($null -ne $val -and ($val -is [string] -or -not ($val -is [Collections.IEnumerable]))) { return $false }
        } elseif ($name -cin @('invalidUtf8Count', 'replacementCount', 'strayBomCount', 'loneSurrogateCount', 'c1Count', 'nulCount')) {
            if ($null -ne $val -and (-not ($val -is [ValueType]) -or $val -is [bool] -or $val -is [char] -or [double]$val -ne 0.0)) { return $false }
        } elseif ($name -cin @('invalidUtf8Lines', 'replacementLines', 'strayBomLines', 'loneSurrogateLines', 'c1Lines', 'nulLines')) {
            if ($null -ne $val -and ($val -is [string] -or -not ($val -is [Collections.IEnumerable]) -or @($val).Count -ne 0)) { return $false }
        } elseif ($name -ceq 'oddUtf16Bytes') {
            if ($null -ne $val -and (-not ($val -is [bool]) -or [bool]$val)) { return $false }
        } else {
            return $false
        }
    }
    return ($hasCtrl -and $ctrlCount -gt 0.0)
}
$szaFileDoExports = @(
    'Test-SzaFileDoControlCharsOnly',
    'Write-SzaFileDoFrictionRecord',
    'Get-SzaFileDoFrictionFixHint',
    'Invoke-SzaFileDoExe',
    'Find-SzaFileDoOnPath',
    'Resolve-SzaFileDoProbeCachePath',
    'Read-SzaFileDoProbeCache',
    'Write-SzaFileDoProbeCache',
    'Find-SzaFileDoCli',
    'Invoke-SzaFileDoJson',
    'Format-SzaFileDoWindowsArg',
    'New-SzaFileDoIoError',
    'Read-SzaFileDoNativeText',
    'Read-SzaFileDoTextFull',
    'Write-SzaFileDoTextFull',
    'Move-SzaFileDoReplaceFull',
    'Test-SzaFileDoPathFull'
)
