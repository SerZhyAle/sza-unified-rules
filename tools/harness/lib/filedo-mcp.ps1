<#
.SYNOPSIS
    Resident `filedo engine serve` (NDJSON) and `filedo mcp` (JSON-RPC) stdio client for single-file
    read-text calls, listings, existence checks and process queries (CANONR-0822, CANONR-0833, CANONR-0894,
    CANONR-1111, CANONR-1208, CANONR-1209, CANONR-1210).

.DESCRIPTION
    Dot-sourced lazily by tools/harness/lib/filedo-cli.ps1. Keeps at most one resident FileDO child
    process per PowerShell process (stored in $global:SzaFileDoMcpClient so repeated dot-sources share it).
    Prefers `filedo engine serve` (WINDOWS-FILE-ENGINE v0.1 rule 9, schemaVersion 1 NDJSON) when the
    installed FileDO declares `engine serve` in `commands --json`, falling back to `filedo mcp` for older
    builds (or when FILEDO_CLI_ENGINE_SERVE=0 or engine serve trips its circuit breaker), and then to the
    one-shot CLI. Starts lazily once the process reaches the shared threshold (default 12, overridable via
    FILEDO_CLI_MCP_AFTER; opt-out via FILEDO_CLI_MCP=0 or FILEDO_CLI_DISABLE=1). Works under both PowerShell 7
    (pwsh) and Windows PowerShell 5.1, safe under Set-StrictMode -Version Latest.
#>

# A server start costs about 45 ms and each later call saves about 5-15 ms: short scripts stay one-shot.
# Global: a child script that inherits these functions has a script scope of its own.
$global:SzaFileDoMcpAfter = 12

# A failed resident client is left alone for this long, then tried again (Test-SzaFileDoMcpReady): one slow start
# on a loaded computer must not leave a process that runs for days on the one-shot CLI until its restart.
$global:SzaFileDoResidentRetryMinutes = 10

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
        if ($client.ContainsKey('LineState') -and $null -ne $client['LineState']) {
            $ls = $client['LineState']
            $ls['Buffer'] = $null
            $ls['Offset'] = 0
            $ls['Count'] = 0
            $ls['TimedOut'] = $false
            $client['LineState'] = $null
        }
    } catch { }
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
        # Parent death still closes the anonymous stdin pipe and lets the resident child exit on EOF.
    }
}

# Chunked UTF-8 line reader over BaseStream (avoids StreamReader ArrayPool<char>.Shared LOH retention).
function Read-SzaFileDoStreamLine {
    param(
        [Parameter(Mandatory)][IO.Stream]$Stream,
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][int]$TimeoutMs
    )
    if ($TimeoutMs -le 0) { return $null }
    if ($State.ContainsKey('TimedOut') -and [bool]$State['TimedOut']) { return $null }
    if (-not $State.ContainsKey('Buffer') -or $null -eq $State['Buffer']) {
        $State['Buffer'] = [byte[]]::new(65536)
        $State['Offset'] = 0
        $State['Count'] = 0
    }
    $buf = [byte[]]$State['Buffer']
    $offset = if ($State.ContainsKey('Offset')) { [int]$State['Offset'] } else { 0 }
    $count = if ($State.ContainsKey('Count')) { [int]$State['Count'] } else { 0 }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $ms = $null
    try {
        while ($true) {
            if ($count -gt 0) {
                $lfIdx = [Array]::IndexOf($buf, [byte]10, $offset, $count)
                if ($lfIdx -ge 0) {
                    $chunkLen = $lfIdx - $offset
                    $nextOffset = $lfIdx + 1
                    $nextCount = ($offset + $count) - $nextOffset
                    if ($nextCount -gt 0) {
                        $State['Offset'] = $nextOffset
                        $State['Count'] = $nextCount
                    } else {
                        $State['Offset'] = 0
                        $State['Count'] = 0
                    }
                    if ($null -eq $ms) {
                        $lineLen = $chunkLen
                        if ($lineLen -gt 0 -and $buf[$offset + $lineLen - 1] -eq 13) { $lineLen-- }
                        if ($lineLen -le 0) { return '' }
                        return [Text.Encoding]::UTF8.GetString($buf, $offset, $lineLen)
                    }
                    if ($chunkLen -gt 0) { $ms.Write($buf, $offset, $chunkLen) }
                    $msLen = [int]$ms.Length
                    if ($msLen -le 0) { return '' }
                    $raw = $ms.GetBuffer()
                    if ($raw[$msLen - 1] -eq 13) { $msLen-- }
                    if ($msLen -le 0) { return '' }
                    return [Text.Encoding]::UTF8.GetString($raw, 0, $msLen)
                }
                if ($null -eq $ms) { $ms = [IO.MemoryStream]::new() }
                $ms.Write($buf, $offset, $count)
                $offset = 0
                $count = 0
                $State['Offset'] = 0
                $State['Count'] = 0
            }
            $remaining = $TimeoutMs - [int]$sw.ElapsedMilliseconds
            if ($remaining -le 0) { return $null }
            $readTask = $Stream.ReadAsync($buf, 0, $buf.Length)
            if (-not $readTask.Wait($remaining)) {
                $State['TimedOut'] = $true
                return $null
            }
            $bytesRead = $readTask.Result
            if ($bytesRead -le 0) {
                if ($null -eq $ms -or $ms.Length -eq 0) { return $null }
                $msLen = [int]$ms.Length
                $raw = $ms.GetBuffer()
                if ($raw[$msLen - 1] -eq 13) { $msLen-- }
                if ($msLen -le 0) { return '' }
                return [Text.Encoding]::UTF8.GetString($raw, 0, $msLen)
            }
            $offset = 0
            $count = $bytesRead
        }
    } finally {
        if ($null -ne $ms) { $ms.Dispose() }
    }
}

function Read-SzaFileDoMcpResponse {
    param(
        [Parameter(Mandatory)][Diagnostics.Process]$Process,
        [Parameter(Mandatory)][int]$ExpectedId,
        [Parameter(Mandatory)][int]$TimeoutMs,
        [hashtable]$LineState = $null
    )
    if ($null -eq $LineState) { $LineState = @{ Buffer = [byte[]]::new(65536); Offset = 0; Count = 0; TimedOut = $false } }
    $stream = $Process.StandardOutput.BaseStream
    $deadline = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $remaining = $TimeoutMs - [int]$deadline.ElapsedMilliseconds
        if ($remaining -le 0) { return $null }
        $line = Read-SzaFileDoStreamLine -Stream $stream -State $LineState -TimeoutMs $remaining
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

function Start-SzaFileDoEngineClient {
    param(
        [Parameter(Mandatory)][string]$Exe
    )
    $proc = $null
    $stdin = $null
    try {
        $utf8 = [Text.UTF8Encoding]::new($false)
        $psi = [Diagnostics.ProcessStartInfo]::new($Exe, 'engine serve')
        $psi.UseShellExecute = $false
        $hasConsole = $false
        $fast = Get-SzaFileDoFast
        if ($null -ne $fast) { try { $hasConsole = [bool]$fast::HasConsole() } catch { } }
        $psi.CreateNoWindow = -not $hasConsole
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = $utf8
        $psi.StandardErrorEncoding = $utf8

        $proc = [Diagnostics.Process]::Start($psi)
        if ($null -eq $proc -or $proc.HasExited) { throw 'engine serve exited immediately' }
        # StreamWriter over BaseStream guarantees UTF-8 without BOM on both PS 5.1 (.NET Framework) and PS 7.
        $stdin = [IO.StreamWriter]::new($proc.StandardInput.BaseStream, $utf8)
        $stdin.AutoFlush = $true
        # Drain stderr on the .NET threadpool so the pipe buffer never fills and deadlocks the child.
        $errTask = $proc.StandardError.ReadToEndAsync()
        Register-SzaFileDoMcpExitHandler
        return @{
            Protocol  = 'engine'
            Exe       = $Exe
            Process   = $proc
            Stdin     = $stdin
            ErrTask   = $errTask
            LineState = @{ Buffer = [byte[]]::new(65536); Offset = 0; Count = 0; TimedOut = $false }
            NextId    = 1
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
        $hasConsole = $false
        $fast = Get-SzaFileDoFast
        if ($null -ne $fast) { try { $hasConsole = [bool]$fast::HasConsole() } catch { } }
        $psi.CreateNoWindow = -not $hasConsole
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

        $lineState = @{ Buffer = [byte[]]::new(65536); Offset = 0; Count = 0; TimedOut = $false }
        $initLine = '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"sza-filedo-cli","version":"1"}}}'
        $stdin.WriteLine($initLine)
        $resp = Read-SzaFileDoMcpResponse -Process $proc -ExpectedId 1 -TimeoutMs $InitTimeoutMs -LineState $lineState
        if ($null -eq $resp -or $resp.Json.PSObject.Properties['error'] -or -not $resp.Json.PSObject.Properties['result'] -or $null -eq $resp.Json.result) {
            throw 'invalid initialize response'
        }
        $stdin.WriteLine('{"jsonrpc":"2.0","method":"notifications/initialized"}')
        Register-SzaFileDoMcpExitHandler
        return @{
            Protocol  = 'mcp'
            Exe       = $Exe
            Process   = $proc
            Stdin     = $stdin
            ErrTask   = $errTask
            LineState = $lineState
            NextId    = 2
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

# The resident client for one more call, or $null when the call goes to the one-shot CLI. Single reads,
# listings, exists and process queries share one count towards the threshold. Prefers `engine serve` over `mcp`.
function Get-SzaFileDoMcpClient {
    param([switch]$NoCount)
    $threshold = Resolve-SzaFileDoMcpThreshold
    if ($threshold -le 0) {
        Close-SzaFileDoMcpClient
        return $null
    }

    $cli = Resolve-SzaFileDoCli
    if ($null -eq $cli) { return $null }

    $cmp = if ($env:OS -eq 'Windows_NT') { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $eMode = $env:FILEDO_CLI_ENGINE_SERVE
    $eOff = (-not [string]::IsNullOrWhiteSpace($eMode) -and ($eMode.Trim() -iin @('0', 'off', 'none', 'false')))
    $eBroken = [string]($ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoEngineBrokenExe'))
    $engineAllowed = (-not $eOff) -and $cli.Ops.Contains('engine serve') -and
        ([string]::IsNullOrEmpty($eBroken) -or -not [string]::Equals($eBroken, $cli.Exe, $cmp))

    $mBroken = [string]($ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpBrokenExe'))
    $mcpAllowed = $cli.Ops.Contains('mcp') -and
        ([string]::IsNullOrEmpty($mBroken) -or -not [string]::Equals($mBroken, $cli.Exe, $cmp))

    if (-not $engineAllowed -and -not $mcpAllowed) {
        Close-SzaFileDoMcpClient
        return $null
    }

    $wantProto = if ($engineAllowed) { 'engine' } else { 'mcp' }

    $prevCount = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoSingleReadCount')
    if ($NoCount) {
        $count = if ($null -eq $prevCount) { 0 } else { [int]$prevCount }
    } else {
        $count = if ($null -eq $prevCount) { 1 } else { ([int]$prevCount) + 1 }
        $global:SzaFileDoSingleReadCount = $count
    }

    $client = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
    if ($null -ne $client) {
        $cProto = if ($client.ContainsKey('Protocol')) { [string]$client['Protocol'] } else { 'mcp' }
        $alive = $false
        try {
            $alive = ($null -ne $client.Process -and -not $client.Process.HasExited -and
                [string]::Equals([string]$client.Exe, $cli.Exe, $cmp) -and $cProto -ceq $wantProto)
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
        if ($engineAllowed) {
            $client = Start-SzaFileDoEngineClient -Exe $cli.Exe
            if ($null -eq $client) {
                $global:SzaFileDoEngineBrokenExe = $cli.Exe
                $global:SzaFileDoResidentRetryAt = [DateTime]::UtcNow.AddMinutes($global:SzaFileDoResidentRetryMinutes)
                Write-Warning "[filedo-cli] resident 'filedo engine serve' failed to start; falling back"
            }
        }
        if ($null -eq $client -and $mcpAllowed) {
            $client = Start-SzaFileDoMcpClient -Exe $cli.Exe
            if ($null -eq $client) {
                $global:SzaFileDoMcpBrokenExe = $cli.Exe
                $global:SzaFileDoResidentRetryAt = [DateTime]::UtcNow.AddMinutes($global:SzaFileDoResidentRetryMinutes)
                Write-Warning "[filedo-cli] resident 'filedo mcp' failed to start; falling back to the one-shot CLI"
                return $null
            }
        }
        if ($null -eq $client) { return $null }
        $global:SzaFileDoMcpClient = $client
    }

    return $client
}

# One schemaVersion 1 NDJSON call of the resident `filedo engine serve` client: the raw result line and its
# parsed APP-COMMANDS envelope, or $null (the engine client is then closed and tripped for this executable).
function Invoke-SzaFileDoEngineCall {
    param(
        [Parameter(Mandatory)][hashtable]$Client,
        [Parameter(Mandatory)][string[]]$Arguments,
        [int]$TimeoutMs = 15000
    )
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $seq = [int]$Client.NextId
    $Client.NextId = $seq + 1
    $reqId = 'r' + $seq.ToString($inv)
    $argvJson = [string]::Join(',', [string[]]@($Arguments | ForEach-Object { ConvertTo-SzaFileDoJsonString $_ }))
    $request = '{"schemaVersion":1,"kind":"call","requestId":"' + $reqId + '","argv":[' + $argvJson + '],"streamEvents":false,"timeoutMs":' + $TimeoutMs.ToString($inv) + '}'

    $result = $null
    try {
        if (-not $Client.ContainsKey('LineState') -or $null -eq $Client['LineState']) {
            $Client['LineState'] = @{ Buffer = [byte[]]::new(65536); Offset = 0; Count = 0; TimedOut = $false }
        }
        $lineState = $Client['LineState']
        $stream = $Client.Process.StandardOutput.BaseStream
        $Client.Stdin.WriteLine($request)
        $deadline = [Diagnostics.Stopwatch]::StartNew()
        while ($true) {
            $remaining = $TimeoutMs - [int]$deadline.ElapsedMilliseconds
            if ($remaining -le 0) { break }
            $line = Read-SzaFileDoStreamLine -Stream $stream -State $lineState -TimeoutMs $remaining
            if ($null -eq $line) { break }
            $trimmed = $line.Trim()
            if (-not $trimmed) { continue }
            $parsed = $trimmed | ConvertFrom-Json
            if ($null -eq $parsed) { break }
            if (-not $parsed.PSObject.Properties['schemaVersion'] -or
                -not ($parsed.schemaVersion -is [int] -or $parsed.schemaVersion -is [long]) -or
                [int]$parsed.schemaVersion -ne 1) { break }
            if (-not $parsed.PSObject.Properties['kind'] -or $null -eq $parsed.kind) { break }
            if ([string]$parsed.kind -ceq 'result') {
                if (-not $parsed.PSObject.Properties['requestId'] -or [string]$parsed.requestId -cne $reqId) { break }
                if (-not $parsed.PSObject.Properties['exitCode'] -or $null -eq $parsed.exitCode) { break }
                $result = [pscustomobject]@{ Line = $trimmed; Parsed = $parsed }
                break
            }
            # Ignore event frames and unknown non-result frame kinds per WINDOWS-FILE-ENGINE section 3.
        }
    } catch {
        $result = $null
    }

    if ($null -eq $result) {
        Close-SzaFileDoMcpClient
        $global:SzaFileDoEngineBrokenExe = [string]$Client.Exe
        $global:SzaFileDoResidentRetryAt = [DateTime]::UtcNow.AddMinutes($global:SzaFileDoResidentRetryMinutes)
        return $null
    }
    return $result
}

# One tools/call of the resident MCP client: the raw answer line and its parsed CLI envelope, or $null (the
# client is then closed and not started again for this executable).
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
        if (-not $Client.ContainsKey('LineState') -or $null -eq $Client['LineState']) {
            $Client['LineState'] = @{ Buffer = [byte[]]::new(65536); Offset = 0; Count = 0; TimedOut = $false }
        }
        $Client.Stdin.WriteLine($request)
        $resp = Read-SzaFileDoMcpResponse -Process $Client.Process -ExpectedId $reqId -TimeoutMs $TimeoutMs -LineState $Client['LineState']
    } catch {
        $resp = $null
    }

    if ($null -eq $resp -or $resp.Json.PSObject.Properties['error'] -or -not $resp.Json.PSObject.Properties['result'] -or $null -eq $resp.Json.result) {
        Close-SzaFileDoMcpClient
        $global:SzaFileDoMcpBrokenExe = [string]$Client.Exe
        $global:SzaFileDoResidentRetryAt = [DateTime]::UtcNow.AddMinutes($global:SzaFileDoResidentRetryMinutes)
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
        $global:SzaFileDoMcpBrokenExe = [string]$Client.Exe
        $global:SzaFileDoResidentRetryAt = [DateTime]::UtcNow.AddMinutes($global:SzaFileDoResidentRetryMinutes)
        return $null
    }

    return [pscustomobject]@{ Line = $resp.Line; Parsed = $parsed }
}

# Whether the resident server advertises a tool (and its inputSchema property names), from one `tools/list` kept on
# the MCP client (or mapped against `commands --json` when the resident client is `engine serve`).
function Test-SzaFileDoMcpToolListed {
    param(
        [Parameter(Mandatory)][hashtable]$Client,
        [Parameter(Mandatory)][string]$Name,
        [int]$TimeoutMs = 5000
    )
    if ($Client.ContainsKey('Protocol') -and $Client['Protocol'] -ceq 'engine') {
        $cli = Resolve-SzaFileDoCli
        if ($null -eq $cli) { return $false }
        $opName = switch ($Name) {
            'read_text' { 'read-text' }
            'processes' { 'query processes' }
            default     { $Name }
        }
        return $cli.Ops.Contains($opName)
    }
    if (-not $Client.ContainsKey('Tools')) {
        $reqId = [int]$Client.NextId
        $Client.NextId = $reqId + 1
        $names = $null
        $opts = $null
        try {
            if (-not $Client.ContainsKey('LineState') -or $null -eq $Client['LineState']) {
                $Client['LineState'] = @{ Buffer = [byte[]]::new(65536); Offset = 0; Count = 0; TimedOut = $false }
            }
            $Client.Stdin.WriteLine('{"jsonrpc":"2.0","id":' + $reqId.ToString([Globalization.CultureInfo]::InvariantCulture) + ',"method":"tools/list","params":{}}')
            $resp = Read-SzaFileDoMcpResponse -Process $Client.Process -ExpectedId $reqId -TimeoutMs $TimeoutMs -LineState $Client['LineState']
            if ($null -ne $resp -and -not $resp.Json.PSObject.Properties['error']) {
                $toolList = @($resp.Json.result.tools)
                $names = @($toolList | ForEach-Object { [string]$_.name })
                $opts = @{}
                foreach ($t in $toolList) {
                    $tName = [string]$t.name
                    $propNames = @()
                    if ($null -ne $t.PSObject.Properties['inputSchema'] -and $null -ne $t.inputSchema -and
                        $null -ne $t.inputSchema.PSObject.Properties['properties'] -and $null -ne $t.inputSchema.properties) {
                        $propNames = @($t.inputSchema.properties.PSObject.Properties | ForEach-Object { [string]$_.Name })
                    }
                    $opts[$tName] = $propNames
                }
            }
        } catch {
            $names = $null
            $opts = $null
        }
        if ($null -eq $names) {
            Close-SzaFileDoMcpClient
            $global:SzaFileDoMcpBrokenExe = [string]$Client.Exe
            $global:SzaFileDoResidentRetryAt = [DateTime]::UtcNow.AddMinutes($global:SzaFileDoResidentRetryMinutes)
            return $false
        }
        $Client['Tools'] = $names
        $Client['ToolOptions'] = $opts
    }
    return ($Client['Tools'] -ccontains $Name)
}

# One `exists` call of the resident client for one or more full paths, or $null when the call goes to the one-shot
# CLI: below the threshold, opted out, missing operation, or an answer without `data.paths`.
function Invoke-SzaFileDoMcpExists {
    param(
        [Parameter(Mandatory)][string[]]$Paths,
        [switch]$Resolve,
        [int]$TimeoutMs = 15000
    )
    $client = Get-SzaFileDoMcpClient
    if ($null -eq $client) { return $null }

    if ($client.ContainsKey('Protocol') -and $client['Protocol'] -ceq 'engine') {
        $cli = Resolve-SzaFileDoCli
        if ($null -eq $cli -or -not $cli.Ops.Contains('exists') -or
            ($Resolve -and -not (Test-SzaFileDoCliOption -Operation 'exists' -Option '--resolve'))) { return $null }
        $argv = [Collections.Generic.List[string]]::new($Paths.Count + 4)
        $argv.Add('exists')
        foreach ($p in $Paths) { $argv.Add($p) }
        if ($Resolve) { $argv.Add('--resolve') }
        if ($cli.NoHistOps.Contains('exists')) { $argv.Add('nohist') }
        $argv.Add('--json')
        $answer = Invoke-SzaFileDoEngineCall -Client $client -Arguments $argv.ToArray() -TimeoutMs $TimeoutMs
        if ($null -ne $answer) {
            $parsed = $answer.Parsed
            if (@(0, 2, 11, 12, 14, 15, 16) -notcontains [int]$parsed.exitCode) { return $null }
            if (-not $parsed.PSObject.Properties['data'] -or $null -eq $parsed.data -or -not $parsed.data.PSObject.Properties['paths']) { return $null }
            return [pscustomobject]@{
                Available = $true
                Ok        = $true
                ExitCode  = [int]$parsed.exitCode
                Json      = $parsed
                Raw       = $answer.Line
                Via       = 'engine'
            }
        }
        $client = Get-SzaFileDoMcpClient -NoCount
        if ($null -eq $client -or ($client.ContainsKey('Protocol') -and $client['Protocol'] -ceq 'engine')) { return $null }
    }

    if (-not (Test-SzaFileDoMcpToolListed -Client $client -Name 'exists')) { return $null }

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

# One `query processes` call of the resident client, or $null when the call goes to the one-shot CLI.
function Invoke-SzaFileDoMcpProcesses {
    param(
        [int]$ProcessId = 0,
        [string]$Name = '',
        [switch]$Details,
        [int]$TimeoutMs = 15000
    )
    $client = Get-SzaFileDoMcpClient
    if ($null -eq $client) { return $null }

    if ($client.ContainsKey('Protocol') -and $client['Protocol'] -ceq 'engine') {
        $cli = Resolve-SzaFileDoCli
        if ($null -eq $cli -or -not $cli.Ops.Contains('query processes')) { return $null }
        $inv = [Globalization.CultureInfo]::InvariantCulture
        $argv = [Collections.Generic.List[string]]::new()
        $argv.Add('query')
        $argv.Add('processes')
        if ($ProcessId -gt 0) { $argv.Add('--pid'); $argv.Add($ProcessId.ToString($inv)) }
        if (-not [string]::IsNullOrEmpty($Name)) { $argv.Add('--name'); $argv.Add($Name) }
        if ($Details) { $argv.Add('--details') }
        if ($cli.NoHistOps.Contains('query processes')) { $argv.Add('nohist') }
        $argv.Add('--json')
        $answer = Invoke-SzaFileDoEngineCall -Client $client -Arguments $argv.ToArray() -TimeoutMs $TimeoutMs
        if ($null -ne $answer) {
            $parsed = $answer.Parsed
            if ([int]$parsed.exitCode -ne 0) { return $null }
            if (-not $parsed.PSObject.Properties['data'] -or $null -eq $parsed.data -or -not $parsed.data.PSObject.Properties['processes']) { return $null }
            return [pscustomobject]@{
                Available = $true
                Ok        = $true
                ExitCode  = 0
                Json      = $parsed
                Raw       = $answer.Line
                Via       = 'engine'
            }
        }
        $client = Get-SzaFileDoMcpClient -NoCount
        if ($null -eq $client -or ($client.ContainsKey('Protocol') -and $client['Protocol'] -ceq 'engine')) { return $null }
    }

    if (-not (Test-SzaFileDoMcpToolListed -Client $client -Name 'processes')) { return $null }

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
        [int]$TimeoutMs = 60000,
        [switch]$ExcludeHidden,
        [switch]$IncludeLinks
    )
    $client = Get-SzaFileDoMcpClient
    if ($null -eq $client) { return $null }

    if ($client.ContainsKey('Protocol') -and $client['Protocol'] -ceq 'engine') {
        $cli = Resolve-SzaFileDoCli
        if ($null -eq $cli -or -not $cli.Ops.Contains('list')) { return $null }
        $sentExcludeHidden = [bool]($ExcludeHidden -and (Test-SzaFileDoCliOption -Operation 'list' -Option '--exclude-hidden'))
        $sentLinks = [bool]($IncludeLinks -and (Test-SzaFileDoCliOption -Operation 'list' -Option '--links'))
        $inv = [Globalization.CultureInfo]::InvariantCulture
        $argv = [Collections.Generic.List[string]]::new()
        $argv.Add('list')
        $argv.Add($FullPath)
        if ($Depth -gt 0) { $argv.Add('--depth'); $argv.Add($Depth.ToString($inv)) }
        if ($Filter -and $Filter -ne '*') { $argv.Add('--name'); $argv.Add($Filter) }
        $argv.Add('--type'); $argv.Add($Type)
        if ($sentExcludeHidden) { $argv.Add('--exclude-hidden') }
        if ($sentLinks) { $argv.Add('--links') }
        if ($cli.NoHistOps.Contains('list')) { $argv.Add('nohist') }
        $argv.Add('--json')
        $answer = Invoke-SzaFileDoEngineCall -Client $client -Arguments $argv.ToArray() -TimeoutMs $TimeoutMs
        if ($null -ne $answer) {
            if (@(0, 11) -notcontains [int]$answer.Parsed.exitCode) { return $null }
            return [pscustomobject]@{
                Available     = $true
                Ok            = $true
                ExitCode      = [int]$answer.Parsed.exitCode
                Json          = $answer.Parsed
                Raw           = $answer.Line
                Via           = 'engine'
                ExcludeHidden = $sentExcludeHidden
                Links         = $sentLinks
            }
        }
        $client = Get-SzaFileDoMcpClient -NoCount
        if ($null -eq $client -or ($client.ContainsKey('Protocol') -and $client['Protocol'] -ceq 'engine')) { return $null }
    }

    $sentExcludeHidden = $false
    $sentLinks = $false
    if ($ExcludeHidden -or $IncludeLinks) {
        if (-not (Test-SzaFileDoMcpToolListed -Client $client -Name 'list')) { return $null }
        $optsMap = if ($client.ContainsKey('ToolOptions')) { $client['ToolOptions'] } else { $null }
        $props = if ($null -ne $optsMap -and $optsMap.ContainsKey('list')) { @($optsMap['list']) } else { @() }
        if (($props -ccontains 'links') -and ($props -ccontains 'exclude-hidden')) {
            $sentExcludeHidden = [bool]$ExcludeHidden
            $sentLinks = [bool]$IncludeLinks
        }
    }

    $json = '{"path":' + (ConvertTo-SzaFileDoJsonString $FullPath)
    if ($Depth -gt 0) { $json += ',"depth":' + $Depth.ToString([Globalization.CultureInfo]::InvariantCulture) }
    if ($Filter -and $Filter -ne '*') { $json += ',"name":[' + (ConvertTo-SzaFileDoJsonString $Filter) + ']' }
    $json += ',"type":"' + $Type + '"'
    if ($sentExcludeHidden) { $json += ',"exclude-hidden":true' }
    if ($sentLinks) { $json += ',"links":true' }
    $json += '}'

    $answer = Invoke-SzaFileDoMcpTool -Client $client -Name 'list' -ArgumentsJson $json -TimeoutMs $TimeoutMs
    # Any other exit code is left to the one-shot CLI, which reports the friction.
    if ($null -eq $answer -or @(0, 11) -notcontains [int]$answer.Parsed.exitCode) { return $null }
    return [pscustomobject]@{
        Available     = $true
        Ok            = $true
        ExitCode      = [int]$answer.Parsed.exitCode
        Json          = $answer.Parsed
        Raw           = $answer.Line
        Via           = 'mcp'
        ExcludeHidden = $sentExcludeHidden
        Links         = $sentLinks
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
        [int]$TimeoutMs = 15000,
        [switch]$KeepEol,
        [string]$Only = '',
        [string]$Encoding = ''
    )
    $client = Get-SzaFileDoMcpClient
    if ($null -eq $client) { return $null }

    $answer = $null
    $via = 'mcp'
    if ($client.ContainsKey('Protocol') -and $client['Protocol'] -ceq 'engine') {
        $cli = Resolve-SzaFileDoCli
        if ($null -eq $cli -or -not $cli.Ops.Contains('read-text')) { return $null }
        if ($KeepEol -and -not (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--keep-eol')) { return $null }
        if (-not [string]::IsNullOrEmpty($Only) -and -not (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--only')) { return $null }
        if (-not [string]::IsNullOrEmpty($Encoding) -and -not (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--encoding')) { return $null }
        if ($Offset -ge 0 -and -not (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--offset')) { return $null }

        $inv = [Globalization.CultureInfo]::InvariantCulture
        $argv = [Collections.Generic.List[string]]::new()
        $argv.Add('read-text')
        $argv.Add($FullPath)
        if ($Head -gt 0) {
            $argv.Add('--head'); $argv.Add($Head.ToString($inv))
        } elseif ($Tail -gt 0) {
            $argv.Add('--tail'); $argv.Add($Tail.ToString($inv))
        }
        if ($Offset -ge 0) { $argv.Add('--offset'); $argv.Add($Offset.ToString($inv)) }
        if ($MaxBytes -gt 0) { $argv.Add('--max-bytes'); $argv.Add($MaxBytes.ToString($inv)) }
        if ($KeepEol) { $argv.Add('--keep-eol') }
        if (-not [string]::IsNullOrEmpty($Only)) { $argv.Add('--only'); $argv.Add($Only) }
        if (-not [string]::IsNullOrEmpty($Encoding)) { $argv.Add('--encoding'); $argv.Add($Encoding) }
        if ($cli.NoHistOps.Contains('read-text')) { $argv.Add('nohist') }
        $argv.Add('--json')

        $answer = Invoke-SzaFileDoEngineCall -Client $client -Arguments $argv.ToArray() -TimeoutMs $TimeoutMs
        if ($null -ne $answer) {
            $via = 'engine'
        } else {
            $client = Get-SzaFileDoMcpClient -NoCount
            if ($null -eq $client -or ($client.ContainsKey('Protocol') -and $client['Protocol'] -ceq 'engine')) { return $null }
        }
    }

    if ($null -eq $answer) {
        if ($KeepEol -or -not [string]::IsNullOrEmpty($Only) -or -not [string]::IsNullOrEmpty($Encoding)) {
            if (-not (Test-SzaFileDoMcpToolListed -Client $client -Name 'read_text')) { return $null }
            $optsMap = if ($client.ContainsKey('ToolOptions')) { $client['ToolOptions'] } else { $null }
            $props = if ($null -ne $optsMap -and $optsMap.ContainsKey('read_text')) { @($optsMap['read_text']) } else { @() }
            if ($KeepEol -and ($props -cnotcontains 'keep-eol')) { return $null }
            if (-not [string]::IsNullOrEmpty($Only) -and ($props -cnotcontains 'only')) { return $null }
            if (-not [string]::IsNullOrEmpty($Encoding) -and ($props -cnotcontains 'encoding')) { return $null }
        }

        $inv = [Globalization.CultureInfo]::InvariantCulture
        $sb = [Text.StringBuilder]::new($FullPath.Length + 128)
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
        if ($KeepEol) {
            [void]$sb.Append(',"keep-eol":true')
        }
        if (-not [string]::IsNullOrEmpty($Only)) {
            [void]$sb.Append(',"only":').Append((ConvertTo-SzaFileDoJsonString $Only))
        }
        if (-not [string]::IsNullOrEmpty($Encoding)) {
            [void]$sb.Append(',"encoding":').Append((ConvertTo-SzaFileDoJsonString $Encoding))
        }
        [void]$sb.Append('}')

        $answer = Invoke-SzaFileDoMcpTool -Client $client -Name 'read_text' -ArgumentsJson $sb.ToString() -TimeoutMs $TimeoutMs
        if ($null -eq $answer) { return $null }
        $via = 'mcp'
    }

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
        Via       = $via
    }
}

$szaFileDoExports = @(
    'Resolve-SzaFileDoMcpThreshold',
    'Close-SzaFileDoMcpClient',
    'Register-SzaFileDoMcpExitHandler',
    'Read-SzaFileDoStreamLine',
    'Read-SzaFileDoMcpResponse',
    'Start-SzaFileDoEngineClient',
    'Start-SzaFileDoMcpClient',
    'Get-SzaFileDoMcpClient',
    'Invoke-SzaFileDoEngineCall',
    'Invoke-SzaFileDoMcpTool',
    'Test-SzaFileDoMcpToolListed',
    'Invoke-SzaFileDoMcpExists',
    'Invoke-SzaFileDoMcpProcesses',
    'Invoke-SzaFileDoMcpList',
    'Invoke-SzaFileDoMcpReadText'
)
