<#
.SYNOPSIS
    One headless pass of Mistral Vibe: the pass prompt in, the agent's progress on stdout, an exit code out.

.DESCRIPTION
    Mistral Vibe ships as a VS Code extension whose only binary is `vibe-acp.exe`, an Agent Client Protocol server
    (JSON-RPC over stdio) - there is no `vibe -p`. This script is the smallest ACP client that runs one prompt to its
    end: initialize, session/new in the current directory, the approve-everything mode, the model, session/prompt, and
    an answer to every permission request, so a repository pass never waits for a click. The sign-in is Vibe's own (the
    Windows Credential Manager entry the extension made); nothing is read or passed here.

    The portfolio queue launches it as the `mistral` agent record: `pwsh -File vibe-acp-pass.ps1 -Prompt {prompt}
    -Model {model} -Thinking {effort}`, with the repository as the working directory. Its stdout is the pass log, which
    the record's limitDetector pattern is matched against. Retained as the rollback/direct-launch client while
    `mistral` keeps `sessionHost.enabled: false` by default and live post-reset verification (filedo:FILEDO-1934)
    remains pending.

    Exit code: 0 the turn ended; 3 the provider answered with a usage or billing limit (402, 429, "Vibe budget
    exhausted"); 4 no message from the agent for -IdleMinutes; 5 hard wall-clock limit -MaxMinutes reached; 1 any other failure.

.PARAMETER Prompt
    The pass prompt.
.PARAMETER Model
    A value of Vibe's `model` option (`glm-5-3`, `zai-glm-5-3-flash`, ..); empty keeps the owner's default.
.PARAMETER Thinking
    `low` or `high`; anything else (`default`) keeps the owner's default.
.PARAMETER Mode
    Vibe session mode; `auto-approve` runs every tool without asking.
.PARAMETER Exe
    The vibe-acp binary; by default the newest one of an installed Mistral Vibe extension, else `vibe-acp` on PATH.
.PARAMETER IdleMinutes
    Minutes without any message from the agent before the pass is ended (default 10).
.PARAMETER MaxMinutes
    Hard wall-clock limit in minutes for the entire ACP pass before termination (default 35; 0 or less disables).
#>
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    [Parameter(Position = 0, Mandatory, ParameterSetName = 'Run')][Parameter(ParameterSetName = 'Help')][string]$Prompt,
    [Parameter(Position = 1)][string]$Model = '',
    [Parameter(Position = 2)][string]$Thinking = '',
    [Parameter(Position = 3)][string]$Mode = 'auto-approve',
    [Parameter(Position = 4)][string]$Exe = '',
    [Parameter(Position = 5)][int]$IdleMinutes = 10,
    [Parameter(Position = 6)][int]$MaxMinutes = 35,
    [Parameter(Mandatory, ParameterSetName = 'Help')][switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1') }
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

$limitPattern = '(?i)budget exhausted|billing_|payment required|\b402\b|\b429\b|rate limit|usage limit|check your subscription|quota'

function Find-VibeAcp {
    if ($Exe) { return $Exe }
    if ($env:VIBE_ACP_EXE) { return $env:VIBE_ACP_EXE }
    $extDirs = @('.vscode', '.vscode-insiders' | ForEach-Object { Join-Path $HOME "$_\extensions" })
    $extExists = @(Test-SzaFileDoPaths -Path $extDirs)
    $candidates = @(for ($i = 0; $i -lt $extDirs.Count; $i++) {
            if ($extExists[$i]) {
                Get-SzaFileDoChildDirectories -Path $extDirs[$i] -Filter 'mistralai.mistral-vibe-code-*' |
                    ForEach-Object { Join-Path $_ 'bin\vibe-acp.exe' }
            }
        })
    $found = @()
    if ($candidates.Count -gt 0) {
        $binExists = @(Test-SzaFileDoPaths -Path $candidates)
        $found = @(for ($i = 0; $i -lt $candidates.Count; $i++) {
                if ($binExists[$i]) { [pscustomobject]@{ FullName = $candidates[$i]; LastWriteTimeUtc = Get-SzaFileDoLastWriteTimeUtc $candidates[$i] } }
            })
    }
    $best = @($found) | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    if ($best) { return $best.FullName }
    $cmd = Get-Command vibe-acp -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    throw 'vibe-acp not found: install the Mistral Vibe extension in VS Code, or set VIBE_ACP_EXE'
}

function Write-Log([string]$Text) { [Console]::Out.WriteLine($Text); [Console]::Out.Flush() }

$cwd = (Get-Location).ProviderPath
$psi = [Diagnostics.ProcessStartInfo]::new((Find-VibeAcp))
$psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
$psi.UseShellExecute = $false; $psi.CreateNoWindow = $true; $psi.WorkingDirectory = $cwd
$utf8 = [Text.UTF8Encoding]::new($false)
$psi.StandardInputEncoding = $utf8; $psi.StandardOutputEncoding = $utf8; $psi.StandardErrorEncoding = $utf8
if (-not $psi.Environment.ContainsKey('SZA_AGENT_RUNTIME') -or [string]::IsNullOrWhiteSpace($psi.Environment['SZA_AGENT_RUNTIME'])) {
    $psi.Environment['SZA_AGENT_RUNTIME'] = 'mistral-vibe'
}
if ((-not $psi.Environment.ContainsKey('SZA_AGENT_MODEL') -or [string]::IsNullOrWhiteSpace($psi.Environment['SZA_AGENT_MODEL'])) -and $Model -and $Model -cne 'default') {
    $psi.Environment['SZA_AGENT_MODEL'] = $Model
}
$proc = [Diagnostics.Process]::Start($psi)
$stderrTask = $proc.StandardError.ReadToEndAsync()
$proc.StandardInput.NewLine = "`n"

$script:nextId = 0
$script:pending = $null
$script:agentText = [Text.StringBuilder]::new()
$script:startedUtc = [DateTime]::UtcNow
$script:sessionId = ''
$script:activeModel = $Model
$script:usageWritten = $false
$script:acpUsage = [ordered]@{ seen = $false; input = [int64]0; output = [int64]0; cacheRead = [int64]0; cacheWrite = [int64]0; requests = 0 }

function Get-AcpProp($Obj, [string]$Name) {
    if ($null -eq $Obj) { return $null }
    $p = $Obj.PSObject.Properties[$Name]
    if ($null -eq $p) { return $null }
    return $p.Value
}

function Update-AcpUsage {
    param($Update, $ResultUsage)
    if ($null -ne $Update) {
        $meta = Get-AcpProp $Update '_meta'
        if ($null -ne $meta) {
            $pTok = [int64](Get-AcpProp $meta 'promptTokens')
            $cTok = [int64](Get-AcpProp $meta 'completionTokens')
            $crTok = [int64](Get-AcpProp $meta 'cachedTokens')
            $steps = [int](Get-AcpProp $meta 'steps')
            $tot = [int64](Get-AcpProp $meta 'totalTokens')
            if (($pTok + $cTok + $crTok + $tot) -gt 0) {
                $script:acpUsage.seen = $true
                $script:acpUsage.cacheRead = [Math]::Max($script:acpUsage.cacheRead, $crTok)
                $uncached = [Math]::Max([int64]0, $pTok - $crTok)
                $script:acpUsage.input = [Math]::Max($script:acpUsage.input, $uncached)
                $script:acpUsage.output = [Math]::Max($script:acpUsage.output, $cTok)
                $script:acpUsage.requests = [Math]::Max($script:acpUsage.requests, [Math]::Max(1, $steps))
            }
        }
    }
    if ($null -ne $ResultUsage) {
        $inTok = [int64](Get-AcpProp $ResultUsage 'inputTokens')
        $outTok = [int64](Get-AcpProp $ResultUsage 'outputTokens')
        $thoughtTok = [int64](Get-AcpProp $ResultUsage 'thoughtTokens')
        $crTok = [int64](Get-AcpProp $ResultUsage 'cachedReadTokens')
        $cwTok = [int64](Get-AcpProp $ResultUsage 'cachedWriteTokens')
        $tot = [int64](Get-AcpProp $ResultUsage 'totalTokens')
        if (($inTok + $outTok + $thoughtTok + $crTok + $cwTok + $tot) -gt 0) {
            $script:acpUsage.seen = $true
            $uncached = if (($crTok + $cwTok) -gt 0 -and $tot -gt 0 -and (($inTok + $outTok + $thoughtTok) -eq $tot -or ($inTok + $outTok) -eq $tot)) {
                [Math]::Max([int64]0, $inTok - $crTok - $cwTok)
            } else {
                $inTok
            }
            $outTotal = if ($thoughtTok -gt 0 -and $tot -gt 0 -and ($inTok + $outTok + $thoughtTok) -eq $tot) {
                $outTok + $thoughtTok
            } else {
                $outTok
            }
            $script:acpUsage.input = [Math]::Max($script:acpUsage.input, $uncached)
            $script:acpUsage.output = [Math]::Max($script:acpUsage.output, $outTotal)
            $script:acpUsage.cacheRead = [Math]::Max($script:acpUsage.cacheRead, $crTok)
            $script:acpUsage.cacheWrite = [Math]::Max($script:acpUsage.cacheWrite, $cwTok)
            $script:acpUsage.requests = [Math]::Max(1, $script:acpUsage.requests)
        }
    }
}

function Write-AcpUsageFooter {
    if ($script:usageWritten -or -not $script:acpUsage.seen) { return }
    $total = $script:acpUsage.input + $script:acpUsage.output + $script:acpUsage.cacheRead + $script:acpUsage.cacheWrite
    if ($total -le 0 -and $script:acpUsage.requests -le 0) { return }
    $script:usageWritten = $true
    $payload = [ordered]@{
        session    = $script:sessionId
        model      = $script:activeModel
        input      = $script:acpUsage.input
        output     = $script:acpUsage.output
        cacheRead  = $script:acpUsage.cacheRead
        cacheWrite = $script:acpUsage.cacheWrite
        requests   = $script:acpUsage.requests
    }
    Write-Log ('[vibe] USAGE ' + ($payload | ConvertTo-Json -Compress))
}

function Send-Message($Object) {
    $proc.StandardInput.WriteLine(($Object | ConvertTo-Json -Depth 30 -Compress))
    $proc.StandardInput.Flush()
}

function Show-Update($Update) {
    $kind = [string]$Update.sessionUpdate
    switch ($kind) {
        'agent_message_chunk' {
            $text = ''
            if ($Update.content -and $Update.content.PSObject.Properties['text']) { $text = [string]$Update.content.text }
            [void]$script:agentText.Append($text)
            $s = $script:agentText.ToString()
            $cut = $s.LastIndexOf("`n")
            if ($cut -ge 0) {
                Write-Log $s.Substring(0, $cut).TrimEnd("`r")
                [void]$script:agentText.Clear(); [void]$script:agentText.Append($s.Substring($cut + 1))
            }
        }
        'tool_call' { Write-Log ("[tool] {0}" -f $Update.title) }
        'tool_call_update' {
            if ($Update.PSObject.Properties['status'] -and [string]$Update.status -ceq 'failed') { Write-Log ("[tool failed] {0}" -f $Update.toolCallId) }
        }
        'usage_update' { Update-AcpUsage -Update $Update }
        'config_option_update' {
            if (-not $script:activeModel) {
                foreach ($opt in @(Get-AcpProp $Update 'configOptions')) {
                    if ([string](Get-AcpProp $opt 'id') -ceq 'model' -or [string](Get-AcpProp $opt 'configId') -ceq 'model') {
                        $val = [string](Get-AcpProp $opt 'currentValue')
                        if (-not $val) { $val = [string](Get-AcpProp $opt 'value') }
                        if ($val) { $script:activeModel = $val }
                    }
                }
            }
        }
    }
}

function Receive-Request([string]$Method, $Params, [string]$Id) {
    # The agent asks the client: only a permission request is understood, and the answer is always "allow".
    if ($Method -ceq 'session/request_permission') {
        $opts = @($Params.options)
        $pick = $opts | Where-Object { $_.kind -ceq 'allow_always' } | Select-Object -First 1
        if (-not $pick) { $pick = $opts | Where-Object { $_.kind -ceq 'allow_once' } | Select-Object -First 1 }
        if (-not $pick) { $pick = $opts | Select-Object -First 1 }
        Send-Message @{ jsonrpc = '2.0'; id = $Id; result = @{ outcome = @{ outcome = 'selected'; optionId = [string]$pick.optionId } } }
        return
    }
    Send-Message @{ jsonrpc = '2.0'; id = $Id; error = @{ code = -32601; message = "method not supported: $Method" } }
}

# One request, answered when the response with its id arrives; notifications and agent requests are served meanwhile.
function Invoke-Acp([string]$Method, $Params) {
    $script:nextId++
    $id = $script:nextId
    Send-Message @{ jsonrpc = '2.0'; id = $id; method = $Method; params = $Params }
    $idleMs = [Math]::Max(1, $IdleMinutes) * 60000
    $deadlineUtc = if ($MaxMinutes -gt 0) { $script:startedUtc.AddMinutes($MaxMinutes) } else { [DateTime]::MaxValue }
    $lastMessage = [DateTime]::UtcNow
    while ($true) {
        if ([DateTime]::UtcNow -ge $deadlineUtc) { throw [OperationCanceledException]::new("wall-clock limit of $MaxMinutes minutes reached") }
        if (-not $script:pending) { $script:pending = $proc.StandardOutput.ReadLineAsync() }
        if (-not $script:pending.Wait(5000)) {
            if ([DateTime]::UtcNow -ge $deadlineUtc) { throw [OperationCanceledException]::new("wall-clock limit of $MaxMinutes minutes reached") }
            if (([DateTime]::UtcNow - $lastMessage).TotalMilliseconds -gt $idleMs) { throw [TimeoutException]::new("no message from the agent for $IdleMinutes minutes") }
            continue
        }
        $line = $script:pending.Result
        $script:pending = $null
        if ($null -eq $line) { throw 'vibe-acp closed its output before answering' }
        if (-not $line.Trim()) { continue }
        $lastMessage = [DateTime]::UtcNow
        $m = $line | ConvertFrom-Json
        $has = { param($n) $m.PSObject.Properties[$n] -ne $null }
        if (& $has 'method') {
            if (& $has 'id') { Receive-Request ([string]$m.method) $m.params ([string]$m.id) }
            elseif ([string]$m.method -ceq 'session/update') { Show-Update $m.params.update }
            continue
        }
        if ((& $has 'id') -and [string]$m.id -ceq [string]$id) {
            if (& $has 'error') {
                $detail = ($m.error | ConvertTo-Json -Depth 10 -Compress)
                throw [InvalidOperationException]::new("$Method failed: $detail")
            }
            return $m.result
        }
    }
}

$exit = 0
try {
    $null = Invoke-Acp 'initialize' @{ protocolVersion = 1; clientCapabilities = @{ fs = @{ readTextFile = $false; writeTextFile = $false }; terminal = $false } }
    # ACP session/new mcpServers is additive in Mistral Vibe (its own VS Code extension sends []): user-configured
    # [[mcp_servers]] in ~/.vibe/config.toml (including filedo) still load (verified via /mcp in CANONR-0762).
    $session = Invoke-Acp 'session/new' @{ cwd = $cwd; mcpServers = @() }
    $sid = [string]$session.sessionId
    $script:sessionId = $sid
    Write-Log "[vibe] session $sid in $cwd"
    $null = Invoke-Acp 'session/set_mode' @{ sessionId = $sid; modeId = $Mode }
    if ($Model) { $null = Invoke-Acp 'session/set_config_option' @{ sessionId = $sid; configId = 'model'; value = $Model } }
    if ($Thinking -cin @('low', 'high')) { $null = Invoke-Acp 'session/set_config_option' @{ sessionId = $sid; configId = 'thinking'; value = $Thinking } }
    $result = Invoke-Acp 'session/prompt' @{ sessionId = $sid; prompt = @(@{ type = 'text'; text = $Prompt }) }
    if ($script:agentText.Length) { Write-Log $script:agentText.ToString() }
    Update-AcpUsage -ResultUsage (Get-AcpProp $result 'usage')
    Write-AcpUsageFooter
    Write-Log "[vibe] stopReason $($result.stopReason)"
}
catch {
    $message = $_.Exception.Message
    if ($script:agentText.Length) { Write-Log $script:agentText.ToString() }
    Write-AcpUsageFooter
    # A limit gets its own marker line, so the record's limitDetector matches this and never a word of the agent's prose.
    if ($_.Exception -is [OperationCanceledException]) { $exit = 5; Write-Log "[vibe] ERROR: $message" }
    elseif ($_.Exception -is [TimeoutException]) { $exit = 4; Write-Log "[vibe] ERROR: $message" }
    elseif ($message -match $limitPattern) { $exit = 3; Write-Log "[vibe] LIMIT reached: $message" }
    else { $exit = 1; Write-Log "[vibe] ERROR: $message" }
}
finally {
    try { $proc.StandardInput.Close() } catch { }
    if (-not $proc.WaitForExit(5000)) { try { $proc.Kill($true) } catch { } }
}
exit $exit
