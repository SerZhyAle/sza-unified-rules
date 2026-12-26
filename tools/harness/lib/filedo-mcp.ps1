<#
.SYNOPSIS
    Resident `filedo mcp` stdio client for single-file read-text calls, listings, existence checks and process queries
    (CANONR-0822, CANONR-0833, CANONR-0894, CANONR-1111).

.DESCRIPTION
    Dot-sourced by tools/harness/lib/filedo-cli.ps1. Keeps at most one resident `filedo mcp`
    child process per PowerShell process (stored in $global:SzaFileDoMcpClient so repeated
    dot-sources share it). Starts lazily once the process reaches the read-and-list threshold
    (default 12, overridable via FILEDO_CLI_MCP_AFTER; opt-out via FILEDO_CLI_MCP=0 or
    FILEDO_CLI_DISABLE=1). Works under both PowerShell 7 (pwsh) and Windows PowerShell 5.1,
    safe under Set-StrictMode -Version Latest, and falls back to one-shot CLI on any error.
#>

# A server start costs about 45 ms and each later call saves about 5 ms: short scripts stay one-shot.
# Global: a child script that inherits these functions has a script scope of its own.
$global:SzaFileDoMcpAfter = 12

function Resolve-SzaFileDoMcpThreshold {
    if ($env:FILEDO_CLI_DISABLE -eq '1') { return 0 }
    $mode = $env:FILEDO_CLI_MCP
    if (-not [string]::IsNullOrWhiteSpace($mode)) {
        if ($mode.Trim() -iin @('0', 'off', 'none', 'false')) { return 0 }
    }
    $after = $env:FILEDO_CLI_MCP_AFTER
    if (-not [string]::IsNullOrWhiteSpace($after)) {
        $trimmed = $after.Trim()
        if ($trimmed -iin @('0', 'off', 'none', 'false')) { return 0 }
        $parsed = 0
        if ([int]::TryParse($trimmed, [ref]$parsed)) {
            if ($parsed -le 0) { return 0 }
            return $parsed
        }
    }
    return $global:SzaFileDoMcpAfter
}

function Close-SzaFileDoMcpClient {
    $client = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
    $global:SzaFileDoMcpClient = $null
    if ($null -eq $client) { return }
    try {
        if ($null -ne $client.Stdin) {
            try { $client.Stdin.Close() } catch { }
            try { $client.Stdin.Dispose() } catch { }
        }
    } catch { }
    try {
        $proc = $client.Process
        if ($null -ne $proc) {
            try {
                if (-not $proc.HasExited) {
                    if (-not $proc.WaitForExit(300)) {
                        try { $proc.Kill() } catch { }
                        try { $null = $proc.WaitForExit(200) } catch { }
                    }
                }
            } catch { }
            try { $proc.Dispose() } catch { }
        }
    } catch { }
}

function Register-SzaFileDoMcpExitHandler {
    $registered = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpExitRegistered')
    if ([bool]$registered) { return }
    $global:SzaFileDoMcpExitRegistered = $true
    try {
        $null = Register-EngineEvent -SourceIdentifier ([Management.Automation.PsEngineEvent]::Exiting) -Action {
            try {
                $c = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
                $global:SzaFileDoMcpClient = $null
                if ($null -ne $c) {
                    try {
                        if ($null -ne $c.Stdin) {
                            $c.Stdin.Close()
                            $c.Stdin.Dispose()
                        }
                    } catch { }
                    try {
                        if ($null -ne $c.Process) {
                            if (-not $c.Process.HasExited) {
                                if (-not $c.Process.WaitForExit(200)) { try { $c.Process.Kill() } catch { } }
                            }
                            $c.Process.Dispose()
                        }
                    } catch { }
                }
            } catch { }
        }
    } catch {
        # Parent death still closes the anonymous stdin pipe and lets `filedo mcp` exit on EOF.
    }
}

function Read-SzaFileDoMcpResponse {
    param(
        [Parameter(Mandatory)][Diagnostics.Process]$Process,
        [Parameter(Mandatory)][int]$ExpectedId,
        [Parameter(Mandatory)][int]$TimeoutMs
    )
    $deadline = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $remaining = $TimeoutMs - [int]$deadline.ElapsedMilliseconds
        if ($remaining -le 0) { return $null }
        $readTask = $Process.StandardOutput.ReadLineAsync()
        if (-not $readTask.Wait($remaining)) { return $null }
        $line = $readTask.Result
        if ($null -eq $line) { return $null }
        $trimmed = $line.Trim()
        if (-not $trimmed) { continue }
        $parsed = $null
        try {
            $parsed = $trimmed | ConvertFrom-Json
        } catch {
            return $null
        }
        if ($null -eq $parsed) { return $null }
        if ($parsed.PSObject.Properties['id'] -and $null -ne $parsed.id) {
            if ([int]$parsed.id -eq $ExpectedId) {
                return [pscustomobject]@{ Line = $trimmed; Json = $parsed }
            }
            return $null
        }
        # Skip server-initiated JSON-RPC notifications while waiting for the response matching ExpectedId.
    }
}

function Start-SzaFileDoMcpClient {
    param(
        [Parameter(Mandatory)][string]$Exe,
        [int]$InitTimeoutMs = 5000
    )
    $proc = $null
    $stdin = $null
    try {
        $utf8 = [Text.UTF8Encoding]::new($false)
        $psi = [Diagnostics.ProcessStartInfo]::new($Exe, 'mcp')
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = $utf8
        $psi.StandardErrorEncoding = $utf8

        $proc = [Diagnostics.Process]::Start($psi)
        if ($null -eq $proc) { return $null }
        # StreamWriter over BaseStream guarantees UTF-8 without BOM on both PS 5.1 (.NET Framework) and PS 7.
        $stdin = [IO.StreamWriter]::new($proc.StandardInput.BaseStream, $utf8)
        $stdin.AutoFlush = $true
        # Drain stderr on the .NET threadpool so the pipe buffer never fills and deadlocks the child.
        $errTask = $proc.StandardError.ReadToEndAsync()

        $initLine = '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"sza-filedo-cli","version":"1"}}}'
        $stdin.WriteLine($initLine)
        $resp = Read-SzaFileDoMcpResponse -Process $proc -ExpectedId 1 -TimeoutMs $InitTimeoutMs
        if ($null -eq $resp -or $resp.Json.PSObject.Properties['error'] -or -not $resp.Json.PSObject.Properties['result'] -or $null -eq $resp.Json.result) {
            throw 'invalid initialize response'
        }
        $stdin.WriteLine('{"jsonrpc":"2.0","method":"notifications/initialized"}')
        Register-SzaFileDoMcpExitHandler
        return @{
            Exe     = $Exe
            Process = $proc
            Stdin   = $stdin
            ErrTask = $errTask
            NextId  = 2
        }
    } catch {
        try { if ($null -ne $stdin) { $stdin.Close(); $stdin.Dispose() } } catch { }
        try {
            if ($null -ne $proc) {
                if (-not $proc.HasExited) {
                    try { $proc.Kill() } catch { }
                    try { $null = $proc.WaitForExit(200) } catch { }
                }
                $proc.Dispose()
            }
        } catch { }
        return $null
    }
}

# The resident client for one more call, or $null when the call goes to the one-shot CLI. Single reads and
# listings share one count towards the threshold.
function Get-SzaFileDoMcpClient {
    $threshold = Resolve-SzaFileDoMcpThreshold
    if ($threshold -le 0) {
        Close-SzaFileDoMcpClient
        return $null
    }

    $cli = Resolve-SzaFileDoCli
    if ($null -eq $cli -or -not $cli.Ops.Contains('mcp')) { return $null }

    $cmp = if ($env:OS -eq 'Windows_NT') { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $brokenExe = [string]($ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpBrokenExe'))
    if (-not [string]::IsNullOrEmpty($brokenExe) -and [string]::Equals($brokenExe, $cli.Exe, $cmp)) {
        return $null
    }

    $prevCount = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoSingleReadCount')
    $count = if ($null -eq $prevCount) { 1 } else { ([int]$prevCount) + 1 }
    $global:SzaFileDoSingleReadCount = $count

    $client = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
    if ($null -ne $client) {
        $alive = $false
        try {
            $alive = ($null -ne $client.Process -and -not $client.Process.HasExited -and [string]::Equals([string]$client.Exe, $cli.Exe, $cmp))
        } catch {
            $alive = $false
        }
        if (-not $alive) {
            Close-SzaFileDoMcpClient
            $client = $null
        }
    }

    if ($null -eq $client) {
        if ($count -lt $threshold) { return $null }
        $client = Start-SzaFileDoMcpClient -Exe $cli.Exe
        if ($null -eq $client) {
            $global:SzaFileDoMcpBrokenExe = $cli.Exe
            Write-Warning "[filedo-cli] resident 'filedo mcp' failed to start; falling back to the one-shot CLI"
            return $null
        }
        $global:SzaFileDoMcpClient = $client
    }

    return $client
}

# One tools/call of the resident client: the raw answer line and its parsed CLI envelope, or $null (the client is
# then closed and not started again for this executable).
function Invoke-SzaFileDoMcpTool {
    param(
        [Parameter(Mandatory)][hashtable]$Client,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$ArgumentsJson,
        [int]$TimeoutMs = 15000
    )
    $reqId = [int]$Client.NextId
    $Client.NextId = $reqId + 1
    $request = '{"jsonrpc":"2.0","id":' + $reqId.ToString([Globalization.CultureInfo]::InvariantCulture) +
        ',"method":"tools/call","params":{"name":"' + $Name + '","arguments":' + $ArgumentsJson + '}}'

    $resp = $null
    try {
        $client.Stdin.WriteLine($request)
        $resp = Read-SzaFileDoMcpResponse -Process $client.Process -ExpectedId $reqId -TimeoutMs $TimeoutMs
    } catch {
        $resp = $null
    }

    if ($null -eq $resp -or $resp.Json.PSObject.Properties['error'] -or -not $resp.Json.PSObject.Properties['result'] -or $null -eq $resp.Json.result) {
        Close-SzaFileDoMcpClient
        $global:SzaFileDoMcpBrokenExe = [string]$client.Exe
        return $null
    }

    $result = $resp.Json.result
    $parsed = $null
    if ($result.PSObject.Properties['structuredContent'] -and $null -ne $result.structuredContent) {
        $parsed = $result.structuredContent
    } elseif ($result.PSObject.Properties['content']) {
        $first = @($result.content | Select-Object -First 1)
        if ($first.Count -gt 0 -and $first[0].PSObject.Properties['text'] -and $first[0].text) {
            try { $parsed = [string]$first[0].text | ConvertFrom-Json } catch { $parsed = $null }
        }
    }

    if ($null -eq $parsed -or -not $parsed.PSObject.Properties['exitCode']) {
        Close-SzaFileDoMcpClient
        $global:SzaFileDoMcpBrokenExe = [string]$client.Exe
        return $null
    }

    return [pscustomobject]@{ Line = $resp.Line; Parsed = $parsed }
}

# Whether the resident server advertises a tool, from one `tools/list` kept on the client. A failed listing
# closes the client, as a failed tool call does.
function Test-SzaFileDoMcpToolListed {
    param(
        [Parameter(Mandatory)][hashtable]$Client,
        [Parameter(Mandatory)][string]$Name,
        [int]$TimeoutMs = 5000
    )
    if (-not $Client.ContainsKey('Tools')) {
        $reqId = [int]$Client.NextId
        $Client.NextId = $reqId + 1
        $names = $null
        try {
            $Client.Stdin.WriteLine('{"jsonrpc":"2.0","id":' + $reqId.ToString([Globalization.CultureInfo]::InvariantCulture) + ',"method":"tools/list","params":{}}')
            $resp = Read-SzaFileDoMcpResponse -Process $Client.Process -ExpectedId $reqId -TimeoutMs $TimeoutMs
            if ($null -ne $resp -and -not $resp.Json.PSObject.Properties['error']) {
                $names = @($resp.Json.result.tools | ForEach-Object { [string]$_.name })
            }
        } catch {
            $names = $null
        }
        if ($null -eq $names) {
            Close-SzaFileDoMcpClient
            $global:SzaFileDoMcpBrokenExe = [string]$Client.Exe
            return $false
        }
        $Client['Tools'] = $names
    }
    return ($Client['Tools'] -ccontains $Name)
}

# One `exists` call of the resident client for one or more full paths, or $null when the call goes to the one-shot
# CLI: below the threshold, opted out, a FileDO that does not list `exists`, or an answer without `data.paths`.
function Invoke-SzaFileDoMcpExists {
    param(
        [Parameter(Mandatory)][string[]]$Paths,
        [switch]$Resolve,
        [int]$TimeoutMs = 15000
    )
    $client = Get-SzaFileDoMcpClient
    if ($null -eq $client -or -not (Test-SzaFileDoMcpToolListed -Client $client -Name 'exists')) { return $null }

    $json = '{"paths":[' + [string]::Join(',', [string[]]@($Paths | ForEach-Object { ConvertTo-SzaFileDoJsonString $_ })) + ']'
    if ($Resolve) { $json += ',"resolve":true' }
    $json += '}'

    $answer = Invoke-SzaFileDoMcpTool -Client $client -Name 'exists' -ArgumentsJson $json -TimeoutMs $TimeoutMs
    if ($null -eq $answer) { return $null }
    $parsed = $answer.Parsed
    if (@(0, 2, 11, 12, 14, 15, 16) -notcontains [int]$parsed.exitCode) { return $null }
    if (-not $parsed.PSObject.Properties['data'] -or $null -eq $parsed.data -or -not $parsed.data.PSObject.Properties['paths']) { return $null }
    return [pscustomobject]@{
        Available = $true
        Ok        = $true
        ExitCode  = [int]$parsed.exitCode
        Json      = $parsed
        Raw       = $answer.Line
        Via       = 'mcp'
    }
}

# One `processes` call of the resident client, or $null when the call goes to the one-shot CLI: below the
# threshold, opted out, a FileDO that does not list `processes`, or an answer without `data.processes`.
function Invoke-SzaFileDoMcpProcesses {
    param(
        [int]$ProcessId = 0,
        [string]$Name = '',
        [switch]$Details,
        [int]$TimeoutMs = 15000
    )
    $client = Get-SzaFileDoMcpClient
    if ($null -eq $client -or -not (Test-SzaFileDoMcpToolListed -Client $client -Name 'processes')) { return $null }

    $parts = [Collections.Generic.List[string]]::new()
    if ($ProcessId -gt 0) {
        [void]$parts.Add('"pid":[' + $ProcessId.ToString([Globalization.CultureInfo]::InvariantCulture) + ']')
    }
    if (-not [string]::IsNullOrEmpty($Name)) {
        [void]$parts.Add('"name":[' + (ConvertTo-SzaFileDoJsonString $Name) + ']')
    }
    if ($Details) {
        [void]$parts.Add('"details":true')
    }
    $json = '{' + [string]::Join(',', $parts) + '}'

    $answer = Invoke-SzaFileDoMcpTool -Client $client -Name 'processes' -ArgumentsJson $json -TimeoutMs $TimeoutMs
    if ($null -eq $answer) { return $null }
    $parsed = $answer.Parsed
    if ([int]$parsed.exitCode -ne 0) { return $null }
    if (-not $parsed.PSObject.Properties['data'] -or $null -eq $parsed.data -or -not $parsed.data.PSObject.Properties['processes']) { return $null }
    return [pscustomobject]@{
        Available = $true
        Ok        = $true
        ExitCode  = 0
        Json      = $parsed
        Raw       = $answer.Line
        Via       = 'mcp'
    }
}

function Invoke-SzaFileDoMcpList {
    param(
        [Parameter(Mandatory)][string]$FullPath,
        [int]$Depth = 0,
        [string]$Filter = '',
        [Parameter(Mandatory)][ValidateSet('file', 'dir', 'all')][string]$Type,
        [int]$TimeoutMs = 60000
    )
    $client = Get-SzaFileDoMcpClient
    if ($null -eq $client) { return $null }

    $json = '{"path":' + (ConvertTo-SzaFileDoJsonString $FullPath)
    if ($Depth -gt 0) { $json += ',"depth":' + $Depth.ToString([Globalization.CultureInfo]::InvariantCulture) }
    if ($Filter -and $Filter -ne '*') { $json += ',"name":[' + (ConvertTo-SzaFileDoJsonString $Filter) + ']' }
    $json += ',"type":"' + $Type + '"}'

    $answer = Invoke-SzaFileDoMcpTool -Client $client -Name 'list' -ArgumentsJson $json -TimeoutMs $TimeoutMs
    # Any other exit code is left to the one-shot CLI, which reports the friction.
    if ($null -eq $answer -or @(0, 11) -notcontains [int]$answer.Parsed.exitCode) { return $null }
    return [pscustomobject]@{
        Available = $true
        Ok        = $true
        ExitCode  = [int]$answer.Parsed.exitCode
        Json      = $answer.Parsed
        Raw       = $answer.Line
        Via       = 'mcp'
    }
}

function Invoke-SzaFileDoMcpReadText {
    param(
        [Parameter(Mandatory)][string]$FullPath,
        [int]$Head = 0,
        [int]$Tail = 0,
        [long]$Offset = -1,
        [long]$MaxBytes = 0,
        [int[]]$AllowExitCodes = @(0),
        [int]$TimeoutMs = 15000
    )
    $client = Get-SzaFileDoMcpClient
    if ($null -eq $client) { return $null }

    $inv = [Globalization.CultureInfo]::InvariantCulture
    $sb = [Text.StringBuilder]::new($FullPath.Length + 100)
    [void]$sb.Append('{"files":[{"path":')
    [void]$sb.Append((ConvertTo-SzaFileDoJsonString $FullPath))
    [void]$sb.Append('}]')
    if ($Head -gt 0) {
        [void]$sb.Append(',"head":').Append($Head.ToString($inv))
    } elseif ($Tail -gt 0) {
        [void]$sb.Append(',"tail":').Append($Tail.ToString($inv))
    }
    if ($Offset -ge 0) {
        [void]$sb.Append(',"offset":"').Append($Offset.ToString($inv)).Append('"')
    }
    if ($MaxBytes -gt 0) {
        [void]$sb.Append(',"max-bytes":"').Append($MaxBytes.ToString($inv)).Append('"')
    }
    [void]$sb.Append('}')

    $answer = Invoke-SzaFileDoMcpTool -Client $client -Name 'read_text' -ArgumentsJson $sb.ToString() -TimeoutMs $TimeoutMs
    if ($null -eq $answer) { return $null }
    $parsed = $answer.Parsed

    $exitCode = [int]$parsed.exitCode
    $friction = $null
    $fixHint = $null
    if ($AllowExitCodes -notcontains $exitCode) {
        $msg = if ($parsed.PSObject.Properties['message'] -and $parsed.message) { [string]$parsed.message } else { $answer.Line }
        $friction = "Command 'read-text' exited $($exitCode): $msg"
        $fixHint = Get-SzaFileDoFrictionFixHint -Operation 'read-text' -ExitCode $exitCode -FrictionText $friction -RawText $answer.Line
        Write-Warning "[filedo-cli] $friction | fix: $fixHint"
        Write-SzaFileDoFrictionRecord -Operation 'read-text' -Arguments @('read-text', $FullPath) -ExitCode $exitCode -Friction $friction -FixHint $fixHint -RawTail $answer.Line
    }

    $ok = ($AllowExitCodes -contains $exitCode)
    return [pscustomobject]@{
        Available = $true
        Ok        = $ok
        ExitCode  = $exitCode
        Json      = $parsed
        Raw       = $answer.Line
        Friction  = $friction
        FixHint   = $fixHint
        Via       = 'mcp'
    }
}
