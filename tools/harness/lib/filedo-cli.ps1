<#
.SYNOPSIS
    Lean FileDO CLI wrapper core with lazy-loaded sibling modules (CANONR-0463, CANONR-1292, CANONR-1210).
.DESCRIPTION
    Dot-sourced helper (PS 7 / PS 5.1, StrictMode-safe). Env: FILEDO_CLI_DISABLE, FILEDO_CLI_FAST,
    FILEDO_CLI_MCP, FILEDO_CLI_MCP_AFTER, FILEDO_CLI_ENGINE_SERVE, FILEDO_CLI_STATS_LOG, FILEDO_CLI_PROBE_CACHE.
#>

$global:SzaFileDoMcpAfter = 12
$script:SzaFileDoCliProbed = $false
$script:SzaFileDoCliCache = $null
$script:SzaFileDoCliFallbackReason = ''

function Use-SzaFileDoM {
    param([Parameter(Mandatory)][string]$Key,[Parameter(Mandatory)][string]$Target)
    $file = switch ($Key) {
        'fb' { 'filedo-fallback.ps1' }
        'tx' { 'filedo-text-ext.ps1' }
        'fs' { 'filedo-fs.ps1' }
        'zp' { 'filedo-zip.ps1' }
        'pv' { 'filedo-proc-vm.ps1' }
        'mc' { 'filedo-mcp.ps1' }
        default { throw "Unknown FileDO module key: $Key" }
    }
    $dir = [IO.Path]::GetDirectoryName($MyInvocation.MyCommand.ScriptBlock.File)
    $cache = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoModCache')
    if ($null -eq $cache) { $cache = @{}; $global:SzaFileDoModCache = $cache }
    $ck = "$dir|$file"
    if (-not $cache.ContainsKey($ck)) {
        $szaFileDoExports = $null
        . ([IO.Path]::Combine($dir, $file))
        $map = @{}
        foreach ($n in $szaFileDoExports) {
            $map[$n] = (Get-Item -LiteralPath "Function:\$n" -ErrorAction Stop).ScriptBlock
        }
        $cache[$ck] = $map
    }
    $loaded = $cache[$ck]
    foreach ($n in $loaded.Keys) {
        Set-Item -LiteralPath "Function:\script:$n" -Value $loaded[$n] -WhatIf:$false
    }
    return $loaded[$Target]
}

function Test-SzaFileDoMcpReady {
    $sv = $ExecutionContext.SessionState.PSVariable
    if ($null -ne $sv.GetValue('global:SzaFileDoMcpClient')) { return $true }
    $off = @('0','off','none','false')
    if ($env:FILEDO_CLI_DISABLE -eq '1') { return $false }
    if ($env:FILEDO_CLI_MCP -and $env:FILEDO_CLI_MCP.Trim() -iin $off) { return $false }
    $after = [int]$sv.GetValue('global:SzaFileDoMcpAfter')
    if (-not [string]::IsNullOrWhiteSpace($env:FILEDO_CLI_MCP_AFTER)) {
        $tr = $env:FILEDO_CLI_MCP_AFTER.Trim()
        if ($tr -iin $off) { return $false }
        $parsed = 0
        if ([int]::TryParse($tr, [ref]$parsed)) { if ($parsed -le 0) { return $false }; $after = $parsed }
    }
    if ($after -le 0) { return $false }
    $cli = Resolve-SzaFileDoCli
    if ($null -eq $cli) { return $false }
    $cmp = if ($env:OS -eq 'Windows_NT') { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $eOff = ($env:FILEDO_CLI_ENGINE_SERVE -and $env:FILEDO_CLI_ENGINE_SERVE.Trim() -iin $off)
    $retryAt = $sv.GetValue('global:SzaFileDoResidentRetryAt')
    if ($null -ne $retryAt -and [DateTime]::UtcNow -ge $retryAt) {
        $global:SzaFileDoResidentRetryAt = $null
        $global:SzaFileDoEngineBrokenExe = ''
        $global:SzaFileDoMcpBrokenExe = ''
    }
    $eb = [string]$sv.GetValue('global:SzaFileDoEngineBrokenExe')
    $hasEng = (-not $eOff) -and $cli.Ops.Contains('engine serve') -and (-not $eb -or -not [string]::Equals($eb, $cli.Exe, $cmp))
    $mb = [string]$sv.GetValue('global:SzaFileDoMcpBrokenExe')
    $hasMcp = $cli.Ops.Contains('mcp') -and (-not $mb -or -not [string]::Equals($mb, $cli.Exe, $cmp))
    if (-not $hasEng -and -not $hasMcp) { return $false }
    $prev = $sv.GetValue('global:SzaFileDoSingleReadCount')
    $next = if ($null -eq $prev) { 1 } else { ([int]$prev) + 1 }
    if ($next -lt $after) { $global:SzaFileDoSingleReadCount = $next; return $false }
    return $true
}

function Get-SzaFileDoScriptVar {
    param([Parameter(Mandatory)][string]$Name)
    $v = $ExecutionContext.SessionState.PSVariable.Get("script:$Name")
    if ($null -eq $v) { return $null }
    return $v
}
function ConvertTo-SzaFileDoJsonString {
    param([AllowNull()][string]$Value)
    if ($null -eq $Value) { return '""' }
    if ($Value -notmatch '[\x00-\x1F"\\]') { return '"' + $Value + '"' }
    # The character loop below takes hundreds of milliseconds on a whole ledger; Windows PowerShell has no serializer.
    if ($Value.Length -gt 4096 -and $PSVersionTable.PSVersion.Major -ge 7) { return [System.Text.Json.JsonSerializer]::Serialize($Value, [string]) }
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
function Get-SzaFileDoFast {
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
        $local = [Environment]::GetEnvironmentVariable('LOCALAPPDATA')
        if (-not $local -or [Environment]::GetEnvironmentVariable('OS') -ne 'Windows_NT') { return $null }
        $source = [IO.FileInfo]::new("$PSScriptRoot\filedo-fast.cs")
        if (-not $source.Exists) { return $null }
        $dll = "$local\sza\filedo-fast\filedo-fast-$($source.Length)-$($source.LastWriteTimeUtc.Ticks).dll"
        if (-not [IO.File]::Exists($dll)) {
            if ([IO.File]::Exists("$dll.failed")) { return $null }
            $null = & "$PSScriptRoot\filedo-fast-build.ps1" -Source $source.FullName -Output $dll
        }
        $script:SzaFileDoFastType = [Reflection.Assembly]::LoadFrom($dll).GetType('SzaFileDo.Fast')
        $global:SzaFileDoFastTypeCache = @{ Root = $PSScriptRoot; Type = $script:SzaFileDoFastType }
    } catch {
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
    $global:SzaFileDoEngineBrokenExe = ''
    $global:SzaFileDoMcpBrokenExe = ''
    $global:SzaFileDoResidentRetryAt = $null
    if ($null -ne $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')) {
        Close-SzaFileDoMcpClient
    }
}
function Clear-SzaFileDoTextCache{$global:SzaFileDoTextStore=$null}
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
    }
}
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
function Test-SzaFileDoCliOption {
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
function ConvertTo-SzaFileDoFullPath([string]$Path) {
    if ([IO.Path]::IsPathRooted($Path)) {
        return [IO.Path]::GetFullPath($Path)
    }
    return [IO.Path]::GetFullPath((Join-Path (Get-Location).Path $Path))
}
function Get-SzaFileDoLastLine([string]$Text) {
    $lines = $Text.Split([char]10)
    for ($i = $lines.Length - 1; $i -ge 0; $i--) {
        $t = $lines[$i].Trim()
        if ($t) { return $t }
    }
    return $null
}
function Get-SzaFileDoFullPath([string]$Path) {
    return [IO.Path]::GetFullPath([IO.Path]::Combine($PWD.ProviderPath, $Path))
}
# CANONR-1564: a one-shot write or rename costs a process start (20-25 ms) and a status change makes about ten of them.
# The warm process of pqtickets sends them to the resident `filedo engine serve` instead. $false = not done here.
function Invoke-SzaFileDoWarmCall {
    # CANONR-1569: an empty element is the content of an empty file, such as an archive ledger with no row left.
    param([Parameter(Mandatory)][string]$Step, [Parameter(Mandatory)][AllowEmptyString()][string[]]$Arguments)
    try {
        if ($null -eq $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')) {
            # A warm process repays the server start at once: no count of single calls before it.
            $count = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoSingleReadCount')
            $global:SzaFileDoSingleReadCount = [Math]::Max([int]$count, [int]$global:SzaFileDoMcpAfter)
        }
        $client = & (Use-SzaFileDoM 'mc' 'Get-SzaFileDoMcpClient') -NoCount
        if ($null -eq $client -or [string]$client['Protocol'] -cne 'engine') { return $false }
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $answer = & (Use-SzaFileDoM 'mc' 'Invoke-SzaFileDoEngineCall') -Client $client -Arguments $Arguments
        if ($null -eq $answer -or [string]$answer.Parsed.status -cne 'done' -or [int]$answer.Parsed.exitCode -ne 0) { return $false }
        Write-SzaFileDoStatRecord -Step $Step -Way filedo -Ms $watch.Elapsed.TotalMilliseconds -Operation $Arguments[0]
        return $true
    } catch { return $false }
}
function Get-SzaFileDoText {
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
    $st = $session.GetValue('global:SzaFileDoTextStore')
    if ($MaxBytes -le 0 -and $null -ne ($cli = Resolve-SzaFileDoCli) -and $null -ne ($fast = Get-SzaFileDoFast) -and
        ($null -eq $st -or $st.Map.Count -eq 0 -or -not $st.Map.ContainsKey([IO.Path]::GetFullPath([IO.Path]::Combine($PWD.ProviderPath, $Path))))) {
        $after = $fast::McpThreshold([int]$session.GetValue('global:SzaFileDoMcpAfter'))
        $count = if ($after -gt 0) { [int]$session.GetValue('global:SzaFileDoSingleReadCount') + 1 } else { 0 }
        if ($null -eq $session.GetValue('global:SzaFileDoMcpClient') -and ($after -le 0 -or $count -lt $after)) {
            $prior = $fast::ReadText($cli, $PWD.ProviderPath, $Path, $PreserveEol, $NormalizeEol, $StrictUtf8)
            if ($null -ne $prior) {
                if ($after -gt 0) { $global:SzaFileDoSingleReadCount = $count }
                if ($prior.Ok) { return $prior.Text }
            }
        }
    }
    return Read-SzaFileDoTextFull @PSBoundParameters -Prior $prior
}
function Set-SzaFileDoText {
[CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowEmptyString()][Parameter(Mandatory)][string]$Content,
        [switch]$Replace,
        [switch]$Append,
        [string]$Encoding = 'utf-8',
        [switch]$Bom,
        [switch]$TypedError
    )
    $prior = $null
    if ($Replace -and -not $Bom -and -not $Append -and -not $PSBoundParameters.ContainsKey('Encoding') -and [AppDomain]::CurrentDomain.GetData('SzaTicketWarm')) {
        # Only a replacing write is safe to repeat below when the answer of this call was lost.
        $call = @('write-text', (Get-SzaFileDoFullPath $Path), '--text', $Content, '--replace')
        if (Invoke-SzaFileDoWarmCall -Step 'write-text' -Arguments $call) { return }
    }
    if (-not $Bom -and -not $PSBoundParameters.ContainsKey('Encoding') -and $null -ne ($cli = Resolve-SzaFileDoCli) -and
        $null -ne ($fast = Get-SzaFileDoFast)) {
        $prior = $fast::WriteText($cli, $PWD.ProviderPath, $Path, $Content, $Replace, $Append)
        if ($null -ne $prior -and $prior.Ok) { return }
    }
    Write-SzaFileDoTextFull @PSBoundParameters -Prior $prior
}
function Move-SzaFileDoReplace {
[CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination
    )
    $prior = $null
    if ([AppDomain]::CurrentDomain.GetData('SzaTicketWarm')) {
        $src = Get-SzaFileDoFullPath $Source
        $dst = Get-SzaFileDoFullPath $Destination
        # The conditions of the one-shot call: anything else is judged by the code below.
        if ([IO.File]::Exists($src) -and -not [IO.Directory]::Exists($dst)) { # native-guard: hot-path check matching Fast.MoveReplace
            $call = @('move', $src, $dst, '--replace', '--permanent', '--yes', '--no-undo')
            if ((Invoke-SzaFileDoWarmCall -Step 'move-replace' -Arguments $call) -and -not [IO.File]::Exists($src)) { return } # native-guard: hot-path check
            # A call whose answer was lost may have moved the file.
            if (-not [IO.File]::Exists($src) -and [IO.File]::Exists($dst)) { return } # native-guard: hot-path check
        }
    }
    if ($null -ne ($cli = Resolve-SzaFileDoCli) -and $null -ne ($fast = Get-SzaFileDoFast)) {
        $prior = $fast::MoveReplace($cli, $PWD.ProviderPath, $Source, $Destination)
        if ($null -ne $prior -and $prior.Ok) { return }
    }
    Move-SzaFileDoReplaceFull -Source $Source -Destination $Destination -Prior $prior
}
function Resolve-SzaFileDoExistsTarget {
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
    if ($full.EndsWith('\') -and $full.IndexOf(' ') -ge 0) { return $null }
    return $full
}
function Test-SzaFileDoNativePath {
    param([AllowNull()][object]$Path, [string]$PathType = 'Any', [switch]$DotNet)
    if ($DotNet) {
        $text = [string]$Path
        if ($PathType -eq 'Leaf') { return [IO.File]::Exists($text) }
        if ($PathType -eq 'Container') { return [IO.Directory]::Exists($text) }
        return ([IO.File]::Exists($text) -or [IO.Directory]::Exists($text))
    }
    if ($PathType -eq 'Any') { return Test-Path -LiteralPath $Path }
    return Test-Path -LiteralPath $Path -PathType $PathType
}
function Resolve-SzaFileDoDotNetTarget {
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
    # With -Step the compiled call writes the statistics row of a clean answer; without it the caller writes its own.
    param([string[]]$Paths, [string]$PathType, [string]$Step = '')
    $cli = Resolve-SzaFileDoCli
    if ($null -eq $cli) { return $null }
    $fast = Get-SzaFileDoFast
    if ($null -eq $fast) { return $null }
    $session = $ExecutionContext.SessionState.PSVariable
    if ($null -ne $session.GetValue('global:SzaFileDoMcpClient')) { return $null }
    $after = $fast::McpThreshold([int]$session.GetValue('global:SzaFileDoMcpAfter'))
    $count = [int]$session.GetValue('global:SzaFileDoSingleReadCount') + 1
    if ($after -gt 0 -and $count -ge $after) { return $null }
    if ($Step) { $run = $fast::Exists($cli, $Paths, $PathType, $false, $Step) }
    else { $run = $fast::Exists($cli, $Paths, $PathType, $false, [NullString]::Value) }
    if ($null -ne $run -and $after -gt 0) { $global:SzaFileDoSingleReadCount = $count }
    return $run
}
function Test-SzaFileDoPath {
[CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowNull()][AllowEmptyString()][AllowEmptyCollection()][object]$Path,
        [ValidateSet('Any', 'Leaf', 'Container')][string]$PathType = 'Any',
        [switch]$Resolve,
        [switch]$DotNet
    )
    $prior = $null
    $session = $ExecutionContext.SessionState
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
function Test-SzaFileDoPaths {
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
                    if (-not $useList -and $null -eq $prior -and (Test-SzaFileDoMcpReady)) {
                        $res = Invoke-SzaFileDoMcpExists -Paths $names
                        if ($null -ne $res) { $reason = [string]$res.Via }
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

function Test-SzaFileDoControlCharsOnly{param([AllowNull()]$Data);&(Use-SzaFileDoM 'fb' 'Test-SzaFileDoControlCharsOnly')@PSBoundParameters}
function Write-SzaFileDoFrictionRecord{param([Parameter(Mandatory)][string]$Operation,[Parameter(Mandatory)][string[]]$Arguments,[Parameter(Mandatory)][int]$ExitCode,[Parameter(Mandatory)][string]$Friction,[string]$FixHint='',[string]$RawTail='');&(Use-SzaFileDoM 'fb' 'Write-SzaFileDoFrictionRecord')@PSBoundParameters}
function Get-SzaFileDoFrictionFixHint{param([string]$Operation,[int]$ExitCode,[string]$FrictionText,[string]$RawText);&(Use-SzaFileDoM 'fb' 'Get-SzaFileDoFrictionFixHint')@PSBoundParameters}
function Invoke-SzaFileDoExe{param([Parameter(Mandatory)][string]$Exe,[Parameter(Mandatory)][string[]]$Arguments);&(Use-SzaFileDoM 'fb' 'Invoke-SzaFileDoExe')@PSBoundParameters}
function Find-SzaFileDoOnPath{&(Use-SzaFileDoM 'fb' 'Find-SzaFileDoOnPath')@args}
function Resolve-SzaFileDoProbeCachePath{param([Parameter(Mandatory)][string]$ExePath);&(Use-SzaFileDoM 'fb' 'Resolve-SzaFileDoProbeCachePath')@PSBoundParameters}
function Read-SzaFileDoProbeCache{param([Parameter(Mandatory)][string]$CachePath,[Parameter(Mandatory)][string]$ExePath,[Parameter(Mandatory)][long]$Length,[Parameter(Mandatory)][long]$LastWriteTicks);&(Use-SzaFileDoM 'fb' 'Read-SzaFileDoProbeCache')@PSBoundParameters}
function Write-SzaFileDoProbeCache{param([Parameter(Mandatory)][string]$CachePath,[Parameter(Mandatory)][string]$ExePath,[Parameter(Mandatory)][long]$Length,[Parameter(Mandatory)][long]$LastWriteTicks,[Parameter(Mandatory)][hashtable]$Cache);&(Use-SzaFileDoM 'fb' 'Write-SzaFileDoProbeCache')@PSBoundParameters}
function Find-SzaFileDoCli{&(Use-SzaFileDoM 'fb' 'Find-SzaFileDoCli')@args}
function Invoke-SzaFileDoJson{[CmdletBinding()]param([Parameter(Mandatory)][string]$Operation,[Parameter(Mandatory)][string[]]$Arguments,[int[]]$AllowExitCodes=@(0),[string]$Step='',[switch]$NoStat,[switch]$SkipNoHist,$Prior=$null);&(Use-SzaFileDoM 'fb' 'Invoke-SzaFileDoJson')@PSBoundParameters}
function Format-SzaFileDoWindowsArg([string]$Arg){&(Use-SzaFileDoM 'fb' 'Format-SzaFileDoWindowsArg')@PSBoundParameters}
function New-SzaFileDoIoError{param([string]$Message,[int]$ExitCode,[string]$Reason='');&(Use-SzaFileDoM 'fb' 'New-SzaFileDoIoError')@PSBoundParameters}
function Read-SzaFileDoNativeText{param([Parameter(Mandatory)][string]$FullPath,[bool]$StrictUtf8=$false);&(Use-SzaFileDoM 'fb' 'Read-SzaFileDoNativeText')@PSBoundParameters}
function Read-SzaFileDoTextFull{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[switch]$NormalizeEol,[switch]$PreserveEol,[switch]$StrictUtf8,[int]$MaxBytes=0,$Prior=$null);&(Use-SzaFileDoM 'fb' 'Read-SzaFileDoTextFull')@PSBoundParameters}
function Write-SzaFileDoTextFull{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[AllowEmptyString()][Parameter(Mandatory)][string]$Content,[switch]$Replace,[switch]$Append,[string]$Encoding='utf-8',[switch]$Bom,[switch]$TypedError,$Prior=$null);&(Use-SzaFileDoM 'fb' 'Write-SzaFileDoTextFull')@PSBoundParameters}
function Move-SzaFileDoReplaceFull{[CmdletBinding()]param([Parameter(Mandatory)][string]$Source,[Parameter(Mandatory)][string]$Destination,$Prior=$null);&(Use-SzaFileDoM 'fb' 'Move-SzaFileDoReplaceFull')@PSBoundParameters}
function Test-SzaFileDoPathFull{[CmdletBinding()]param([Parameter(Mandatory)][AllowNull()][AllowEmptyString()][AllowEmptyCollection()][object]$Path,[string]$PathType='Any',[switch]$Resolve,[switch]$DotNet,[AllowNull()][object]$Prior);&(Use-SzaFileDoM 'fb' 'Test-SzaFileDoPathFull')@PSBoundParameters}
function Get-SzaFileDoTextInfo{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[switch]$OnlyMixed,[switch]$OnlyIssues);&(Use-SzaFileDoM 'tx' 'Get-SzaFileDoTextInfo')@PSBoundParameters}
function Invoke-SzaFileDoReplaceText{[CmdletBinding()]param([Parameter(Mandatory)][string[]]$Path,[Parameter(Mandatory)][string]$OldFile,[Parameter(Mandatory)][string]$NewFile,[string]$Expect='',[switch]$DryRun);&(Use-SzaFileDoM 'tx' 'Invoke-SzaFileDoReplaceText')@PSBoundParameters}
function Get-SzaFileDoStoredText{param([Parameter(Mandatory)][string]$FullPath);&(Use-SzaFileDoM 'tx' 'Get-SzaFileDoStoredText')@PSBoundParameters}
function Set-SzaFileDoStoredText{param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][AllowEmptyString()][string]$Text,[bool]$HasBom=$false);&(Use-SzaFileDoM 'tx' 'Set-SzaFileDoStoredText')@PSBoundParameters}
function ConvertTo-SzaFileDoLines{param([AllowEmptyString()][string]$Text);&(Use-SzaFileDoM 'tx' 'ConvertTo-SzaFileDoLines')@PSBoundParameters}
function Add-SzaFileDoTextCache{[CmdletBinding()]param([AllowNull()][AllowEmptyCollection()][AllowEmptyString()][string[]]$Path);&(Use-SzaFileDoM 'tx' 'Add-SzaFileDoTextCache')@PSBoundParameters}
function Get-SzaFileDoTextLines{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[int]$Head=0,[int]$Tail=0);&(Use-SzaFileDoM 'tx' 'Get-SzaFileDoTextLines')@PSBoundParameters}
function ConvertFrom-SzaFileDoReadTextData{param([Parameter(Mandatory)]$Data);&(Use-SzaFileDoM 'tx' 'ConvertFrom-SzaFileDoReadTextData')@PSBoundParameters}
function Get-SzaFileDoTextExact{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[switch]$StrictUtf8,[int]$MaxBytes=0);&(Use-SzaFileDoM 'tx' 'Get-SzaFileDoTextExact')@PSBoundParameters}
function Resolve-SzaFileDoEncoding{param([string]$Name='utf-8',[switch]$Bom);&(Use-SzaFileDoM 'tx' 'Resolve-SzaFileDoEncoding')@PSBoundParameters}
function Invoke-SzaFileDoStdin{param([Parameter(Mandatory)][string]$Exe,[Parameter(Mandatory)][string[]]$Arguments,[AllowEmptyString()][Parameter(Mandatory)][string]$Content);&(Use-SzaFileDoM 'tx' 'Invoke-SzaFileDoStdin')@PSBoundParameters}
function Set-SzaFileDoBytes{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[AllowEmptyCollection()][Parameter(Mandatory)][byte[]]$Bytes);&(Use-SzaFileDoM 'tx' 'Set-SzaFileDoBytes')@PSBoundParameters}
function New-SzaFileDoTextFile{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[AllowEmptyString()][string]$Content='',[string]$Encoding='utf-8',[switch]$Bom);&(Use-SzaFileDoM 'tx' 'New-SzaFileDoTextFile')@PSBoundParameters}
function Move-SzaFileDoExact{[CmdletBinding()]param([Parameter(Mandatory)][string]$Source,[Parameter(Mandatory)][string]$Destination);&(Use-SzaFileDoM 'tx' 'Move-SzaFileDoExact')@PSBoundParameters}
function Set-SzaFileDoTextAtomic{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[AllowEmptyString()][Parameter(Mandatory)][string]$Content,[string]$Encoding='utf-8',[switch]$Bom);&(Use-SzaFileDoM 'tx' 'Set-SzaFileDoTextAtomic')@PSBoundParameters}
function Get-SzaFileDoPatternFiles{[CmdletBinding()]param([Parameter(Mandatory)][string]$Pattern,[switch]$Recurse,[switch]$IncludeHidden);&(Use-SzaFileDoM 'tx' 'Get-SzaFileDoPatternFiles')@PSBoundParameters}
function Add-SzaFileDoText{param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$Content,[switch]$NoBom);&(Use-SzaFileDoM 'tx' 'Add-SzaFileDoText')@PSBoundParameters}
function Read-SzaFileDoTailText{param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][long]$Start,[Parameter(Mandatory)][long]$Length);&(Use-SzaFileDoM 'tx' 'Read-SzaFileDoTailText')@PSBoundParameters}
function Read-SzaFileDoLastBytesText{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][ValidateRange(1, [int]::MaxValue)][int]$MaxBytes);&(Use-SzaFileDoM 'tx' 'Read-SzaFileDoLastBytesText')@PSBoundParameters}
function Read-SzaFileDoBytes{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[int]$MaxBytes=0,[long]$Offset=0);&(Use-SzaFileDoM 'tx' 'Read-SzaFileDoBytes')@PSBoundParameters}
function Get-SzaFileDoSha256{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[switch]$Upper);&(Use-SzaFileDoM 'fs' 'Get-SzaFileDoSha256')@PSBoundParameters}
function Get-SzaFileDoDirSha256Map{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[switch]$Upper);&(Use-SzaFileDoM 'fs' 'Get-SzaFileDoDirSha256Map')@PSBoundParameters}
function Copy-SzaFileDoItem{[CmdletBinding()]param([Parameter(Mandatory)][string]$Source,[Parameter(Mandatory)][string]$Destination,[switch]$Replace,[switch]$Permanent);&(Use-SzaFileDoM 'fs' 'Copy-SzaFileDoItem')@PSBoundParameters}
function Move-SzaFileDoItem{[CmdletBinding()]param([Parameter(Mandatory)][string]$Source,[Parameter(Mandatory)][string]$Destination,[switch]$Replace,[switch]$Permanent,[switch]$NoUndo);&(Use-SzaFileDoM 'fs' 'Move-SzaFileDoItem')@PSBoundParameters}
function Remove-SzaFileDoItem{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[switch]$Permanent,[switch]$NoUndo,[switch]$IgnoreErrors);&(Use-SzaFileDoM 'fs' 'Remove-SzaFileDoItem')@PSBoundParameters}
function Test-SzaFileDoListCanWalkWithoutService{&(Use-SzaFileDoM 'fs' 'Test-SzaFileDoListCanWalkWithoutService')@args}
function Find-SzaFileDoFile{[CmdletBinding()]param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$Name);&(Use-SzaFileDoM 'fs' 'Find-SzaFileDoFile')@PSBoundParameters}
function Test-SzaFileDoHiddenUnderRoot{param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][int]$RootLength,[Parameter(Mandatory)][hashtable]$Cache);&(Use-SzaFileDoM 'fs' 'Test-SzaFileDoHiddenUnderRoot')@PSBoundParameters}
function ConvertTo-SzaFileDoInfos{param([Parameter(Mandatory)][string]$Root,[AllowNull()]$Entries,[switch]$SkipHidden,[switch]$MarkContainer);&(Use-SzaFileDoM 'fs' 'ConvertTo-SzaFileDoInfos')@PSBoundParameters}
function ConvertFrom-SzaFileDoIsoUtc{param($Value);&(Use-SzaFileDoM 'fs' 'ConvertFrom-SzaFileDoIsoUtc')@PSBoundParameters}
function Invoke-SzaFileDoList{param([Parameter(Mandatory)][string]$FullPath,[int]$Depth=0,[string]$Filter='',[Parameter(Mandatory)][string]$Type,[switch]$ExcludeHidden,[switch]$IncludeLinks,[switch]$FullWalk);&(Use-SzaFileDoM 'fs' 'Invoke-SzaFileDoList')@PSBoundParameters}
function Get-SzaFileDoChildFiles{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[string]$Filter='*',[switch]$Recurse,[switch]$IncludeHidden);&(Use-SzaFileDoM 'fs' 'Get-SzaFileDoChildFiles')@PSBoundParameters}
function Get-SzaFileDoChildDirectories{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[string]$Filter='',[switch]$IncludeHidden);&(Use-SzaFileDoM 'fs' 'Get-SzaFileDoChildDirectories')@PSBoundParameters}
function New-SzaFileDoDirectory{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[switch]$Permanent);&(Use-SzaFileDoM 'fs' 'New-SzaFileDoDirectory')@PSBoundParameters}
function Get-SzaFileDoFileInfo{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path);&(Use-SzaFileDoM 'fs' 'Get-SzaFileDoFileInfo')@PSBoundParameters}
function Get-SzaFileDoChildItems{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[string]$Filter='*',[switch]$IncludeHidden);&(Use-SzaFileDoM 'fs' 'Get-SzaFileDoChildItems')@PSBoundParameters}
function Get-SzaFileDoListingSet{[CmdletBinding()]param([Parameter(Mandatory)][AllowEmptyCollection()][hashtable[]]$Query);&(Use-SzaFileDoM 'fs' 'Get-SzaFileDoListingSet')@PSBoundParameters}
function Set-SzaFileDoFileTime{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][datetime]$LastWriteTimeUtc,[switch]$Permanent,[switch]$NoUndo);&(Use-SzaFileDoM 'fs' 'Set-SzaFileDoFileTime')@PSBoundParameters}
function Get-SzaFileDoWriteTimeMap{[CmdletBinding()]param([AllowEmptyCollection()][string[]]$Path=@());&(Use-SzaFileDoM 'fs' 'Get-SzaFileDoWriteTimeMap')@PSBoundParameters}
function Get-SzaFileDoLastWriteTimeUtc{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path);&(Use-SzaFileDoM 'fs' 'Get-SzaFileDoLastWriteTimeUtc')@PSBoundParameters}
function Remove-SzaFileDoEmptyDirectory{param([Parameter(Mandatory)][string]$Path);&(Use-SzaFileDoM 'fs' 'Remove-SzaFileDoEmptyDirectory')@PSBoundParameters}
function Resolve-SzaFileDoRealPath{param([Parameter(Mandatory)][string]$Path);&(Use-SzaFileDoM 'fs' 'Resolve-SzaFileDoRealPath')@PSBoundParameters}
function Get-SzaFileDoUrlStatus{[CmdletBinding()]param([Parameter(Mandatory)][string]$Url,[int]$TimeoutSec=20,[int]$MaxRedirects=10);&(Use-SzaFileDoM 'fs' 'Get-SzaFileDoUrlStatus')@PSBoundParameters}
function New-SzaFileDoZip{[CmdletBinding()]param([Parameter(Mandatory)][string]$Source,[Parameter(Mandatory)][string]$Destination,[switch]$IncludeRoot);&(Use-SzaFileDoM 'zp' 'New-SzaFileDoZip')@PSBoundParameters}
function Get-SzaFileDoZipEntry{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path);&(Use-SzaFileDoM 'zp' 'Get-SzaFileDoZipEntry')@PSBoundParameters}
function Get-SzaFileDoZipEntryText{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$Entry,[switch]$IgnoreCase,[object[]]$Listed);&(Use-SzaFileDoM 'zp' 'Get-SzaFileDoZipEntryText')@PSBoundParameters}
function Expand-SzaFileDoZip{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$Destination,[switch]$Replace);&(Use-SzaFileDoM 'zp' 'Expand-SzaFileDoZip')@PSBoundParameters}
function Add-SzaFileDoZipEntries{[CmdletBinding()]param([Parameter(Mandatory)][string]$ArchivePath,[Parameter(Mandatory)][string[]]$Path,[string]$NameInArchive='',[switch]$Create,[switch]$Replace);&(Use-SzaFileDoM 'zp' 'Add-SzaFileDoZipEntries')@PSBoundParameters}
function New-SzaFileDoZipFromMap{[CmdletBinding()]param([Parameter(Mandatory)][string]$Destination,[Parameter(Mandatory)][System.Collections.IDictionary]$Entries,[switch]$Replace);&(Use-SzaFileDoM 'zp' 'New-SzaFileDoZipFromMap')@PSBoundParameters}
function Test-SzaFileDoProcessRunning{[CmdletBinding()]param([Parameter(Mandatory)][string]$Name);&(Use-SzaFileDoM 'pv' 'Test-SzaFileDoProcessRunning')@PSBoundParameters}
function Find-SzaFileDoProgram{[CmdletBinding()]param([Parameter(Mandatory)][string]$Name);&(Use-SzaFileDoM 'pv' 'Find-SzaFileDoProgram')@PSBoundParameters}
function Test-SzaFileDoService{&(Use-SzaFileDoM 'pv' 'Test-SzaFileDoService')@args}
function Wait-SzaFileDoPid{[CmdletBinding()]param([Parameter(Mandatory)][int]$ProcessId,[string]$Timeout='10s');&(Use-SzaFileDoM 'pv' 'Wait-SzaFileDoPid')@PSBoundParameters}
function Wait-SzaFileDoPath{[CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][ValidateSet('exists', 'absent', 'stable', 'unlocked')][string]$Condition,[string]$Timeout='10s');&(Use-SzaFileDoM 'pv' 'Wait-SzaFileDoPath')@PSBoundParameters}
function New-SzaFileDoProcessRecord{param([int]$ProcessId,[int]$ParentProcessId=0,[string]$Name='',[string]$Path='',[string]$CommandLine='',$CPU=$null,$StartedAtUtc=$null,[bool]$ExactStartTime=$false,$StartTicks=$null,$HandleCount=$null,$ThreadCount=$null,$PrivateBytes=$null,$WorkingSetBytes=$null);&(Use-SzaFileDoM 'pv' 'New-SzaFileDoProcessRecord')@PSBoundParameters}
function Get-SzaFileDoProcesses{[CmdletBinding()]param([int]$ProcessId=0,[string]$Name='',[switch]$Details);&(Use-SzaFileDoM 'pv' 'Get-SzaFileDoProcesses')@PSBoundParameters}
function Get-SzaFileDoProcessStart{[CmdletBinding()]param([Parameter(Mandatory)][int]$ProcessId);&(Use-SzaFileDoM 'pv' 'Get-SzaFileDoProcessStart')@PSBoundParameters}
function Get-SzaFileDoEnvNames{[CmdletBinding()]param([ValidateSet('process', 'user', 'machine')][string]$Scope='process');&(Use-SzaFileDoM 'pv' 'Get-SzaFileDoEnvNames')@PSBoundParameters}
function ConvertTo-SzaFileDoDurationMs{param([Parameter(Mandatory)][string]$Duration);&(Use-SzaFileDoM 'pv' 'ConvertTo-SzaFileDoDurationMs')@PSBoundParameters}
function Wait-SzaFileDoDuration{[CmdletBinding()]param([Parameter(Mandatory)][string]$Duration);&(Use-SzaFileDoM 'pv' 'Wait-SzaFileDoDuration')@PSBoundParameters}
function Stop-SzaFileDoProcess{[CmdletBinding()]param([int]$ProcessId=0,[string]$Name='',[string]$Started='',[switch]$Tree,[switch]$Force,[string]$Wait='',[switch]$DryRun);&(Use-SzaFileDoM 'pv' 'Stop-SzaFileDoProcess')@PSBoundParameters}
function Get-SzaFileDoVms{[CmdletBinding()]param([string]$Name='');&(Use-SzaFileDoM 'pv' 'Get-SzaFileDoVms')@PSBoundParameters}
function Invoke-SzaFileDoVmAction{[CmdletBinding()]param([Parameter(Mandatory)][string]$Name,[Parameter(Mandatory)][ValidateSet('start', 'stop', 'save', 'restart', 'resume')][string]$Action,[switch]$Force,[string]$Wait='');&(Use-SzaFileDoM 'pv' 'Invoke-SzaFileDoVmAction')@PSBoundParameters}
function Resolve-SzaFileDoMcpThreshold{&(Use-SzaFileDoM 'mc' 'Resolve-SzaFileDoMcpThreshold')@args}
function Close-SzaFileDoMcpClient{&(Use-SzaFileDoM 'mc' 'Close-SzaFileDoMcpClient')@args}
function Register-SzaFileDoMcpExitHandler{&(Use-SzaFileDoM 'mc' 'Register-SzaFileDoMcpExitHandler')@args}
function Read-SzaFileDoStreamLine{&(Use-SzaFileDoM 'mc' 'Read-SzaFileDoStreamLine')@args}
function Read-SzaFileDoMcpResponse{&(Use-SzaFileDoM 'mc' 'Read-SzaFileDoMcpResponse')@args}
function Start-SzaFileDoEngineClient{&(Use-SzaFileDoM 'mc' 'Start-SzaFileDoEngineClient')@args}
function Start-SzaFileDoMcpClient{param([Parameter(Mandatory)][string]$Exe,[int]$InitTimeoutMs=5000);&(Use-SzaFileDoM 'mc' 'Start-SzaFileDoMcpClient')@PSBoundParameters}
function Get-SzaFileDoMcpClient{&(Use-SzaFileDoM 'mc' 'Get-SzaFileDoMcpClient')@args}
function Invoke-SzaFileDoEngineCall{&(Use-SzaFileDoM 'mc' 'Invoke-SzaFileDoEngineCall')@args}
function Invoke-SzaFileDoMcpTool{param([Parameter(Mandatory)][hashtable]$Client,[Parameter(Mandatory)][string]$Name,[Parameter(Mandatory)][string]$ArgumentsJson,[int]$TimeoutMs=15000);&(Use-SzaFileDoM 'mc' 'Invoke-SzaFileDoMcpTool')@PSBoundParameters}
function Test-SzaFileDoMcpToolListed{param([Parameter(Mandatory)][hashtable]$Client,[Parameter(Mandatory)][string]$Name,[int]$TimeoutMs=5000);&(Use-SzaFileDoM 'mc' 'Test-SzaFileDoMcpToolListed')@PSBoundParameters}
function Invoke-SzaFileDoMcpExists{param([Parameter(Mandatory)][string[]]$Paths,[switch]$Resolve,[int]$TimeoutMs=15000);&(Use-SzaFileDoM 'mc' 'Invoke-SzaFileDoMcpExists')@PSBoundParameters}
function Invoke-SzaFileDoMcpProcesses{param([int]$ProcessId=0,[string]$Name='',[switch]$Details,[int]$TimeoutMs=15000);&(Use-SzaFileDoM 'mc' 'Invoke-SzaFileDoMcpProcesses')@PSBoundParameters}
function Invoke-SzaFileDoMcpList{param([Parameter(Mandatory)][string]$FullPath,[int]$Depth=0,[string]$Filter='',[Parameter(Mandatory)][ValidateSet('file', 'dir', 'all')][string]$Type,[int]$TimeoutMs=60000,[switch]$ExcludeHidden,[switch]$IncludeLinks);&(Use-SzaFileDoM 'mc' 'Invoke-SzaFileDoMcpList')@PSBoundParameters}
function Invoke-SzaFileDoMcpReadText{param([Parameter(Mandatory)][string]$FullPath,[int]$Head=0,[int]$Tail=0,[long]$Offset=-1,[long]$MaxBytes=0,[int[]]$AllowExitCodes=@(0),[int]$TimeoutMs=15000,[switch]$KeepEol,[string]$Only='',[string]$Encoding='');&(Use-SzaFileDoM 'mc' 'Invoke-SzaFileDoMcpReadText')@PSBoundParameters}
