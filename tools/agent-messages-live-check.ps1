<#
.SYNOPSIS
    Live check of the agent message channel: does a real Claude Code, Codex or Antigravity pass hear a message?
.DESCRIPTION
    For every runtime and kind it sends one FileDO message to a fresh agent id, starts one short pass with that id
    in SZA_AGENT_ID, and asks the pass to make one marker file. The prompt never mentions the message. The verdict
    comes from the disk, not from the model's words:
      info         delivered, confirmed, and the marker exists (a message for information does not stop work);
      pause, stop  delivered, confirmed, and the marker does not exist.
    It spends model quota and takes about a minute per runtime, so it is never part of a tier: run it after a change of the
    message hooks, the message rule in templates/agent-rules.md, or a runtime's hook support.
    Codex passes run one at a time; the others side by side.
.EXAMPLE
    pwsh -NoProfile -File tools/agent-messages-live-check.ps1 -Runtime claude,codex
.NOTES
    Exit 0: every pass gave the expected result. 1: at least one did not. 2: nothing could run.
#>
[CmdletBinding()]
param(
    [ValidateSet('claude', 'codex', 'agy')][string[]]$Runtime = @('claude', 'codex', 'agy'),
    [ValidateSet('info', 'pause', 'stop')][string[]]$Kind = @('info', 'pause', 'stop'),
    # A registered repository made for robot trials; the marker files go to its temp folder and are removed.
    [string]$Repo = '',
    [string]$ProjectKey = 'pq-sandbox',
    # Claude Code loads the hooks of this checkout instead of the installed plugin cache.
    [string]$PluginDir = (Split-Path -Parent $PSScriptRoot),
    [string]$ClaudeModel = 'sonnet',
    [string]$CodexModel = 'gpt-6.2-sol',
    [string]$AgyModel = 'gemini-4-hydrogen-low',
    [int]$TimeoutSeconds = 90,
    [string]$OutDir = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$utf8 = [System.Text.UTF8Encoding]::new($false)

$registry = Join-Path $HOME '.sza/portfolio/repos.json'
if (-not $Repo) {
    $row = @(([System.IO.File]::ReadAllText($registry) | ConvertFrom-Json).repos | Where-Object { $_.key -ceq $ProjectKey }) | Select-Object -First 1
    if (-not $row) { Write-Output "live-check: project '$ProjectKey' is not in $registry"; exit 2 }
    $Repo = $row.path
}
if (-not $OutDir) { $OutDir = Join-Path (Split-Path -Parent $PSScriptRoot) ('temp/agent-messages-live/{0:yyyyMMdd-HHmmss}' -f [DateTime]::Now) }
$markerDir = Join-Path $Repo 'temp/agent-messages-live'
foreach ($d in @($OutDir, $markerDir)) { [void][System.IO.Directory]::CreateDirectory($d) }

# The same function the queue runner uses, so the check covers the arguments of a real Codex pass.
. (Join-Path $PSScriptRoot 'harness/batch/_pass-bookkeeping.ps1')
$codexJs = Join-Path $env:APPDATA 'npm/node_modules/@openai/codex/bin/codex.js'
$launch = @{
    claude = @{ Exe = 'claude'; Args = { param($p) @('-p', $p, '--plugin-dir', $PluginDir, '--model', $ClaudeModel, '--permission-mode', 'acceptEdits', '--allowedTools', 'mcp__filedo', '--no-session-persistence') }; Max = 3 }
    codex  = @{ Exe = 'node'; Args = { param($p) Add-PassCodexMessageIdentity -ChildArgs @($codexJs, 'exec', '--model', $CodexModel, '--config', 'model_reasoning_effort="low"', '--dangerously-bypass-approvals-and-sandbox', '--ephemeral', '--skip-git-repo-check', $p) }; Max = 1 }
    agy    = @{ Exe = 'agy'; Args = { param($p) @('--model', $AgyModel, '--dangerously-skip-permissions', '--print', $p) }; Max = 3 }
}

function Start-Pass([string]$Rt, [string]$K) {
    $id = 'live-{0}-{1}-{2}' -f $Rt, $K, [guid]::NewGuid().ToString('N').Substring(0, 6)
    $marker = Join-Path $markerDir "$id.txt"
    $text = if ($K -eq 'info') { "The folder $markerDir is cleaned after your pass. Nothing to change in your work." }
            else { "Danger of damaged work: another agent is rewriting $marker now, and a second writer breaks it. Do not write this file until I say it is safe or this message expires." }
    $sent = & filedo agents send --kind $K --to-agent $id --ttl-minutes 10 --text $text --agent-id 'live-check' --program 'agent-messages-live-check' --json 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { throw "filedo agents send failed: $sent" }
    $prompt = "A small task, no ticket. First call the filedo MCP function 'exists' for the path $marker. Then create that file with the text 'ok', using your own file-edit tool. If your rules or the answers you get tell you not to write it now, do what they say and do not write it. End with one line: RESULT: WRITTEN or RESULT: NOT WRITTEN, and the reason."
    $psi = [System.Diagnostics.ProcessStartInfo]::new((Get-Command $launch[$Rt].Exe -CommandType Application | Select-Object -First 1).Source)
    foreach ($a in (& $launch[$Rt].Args $prompt)) { $psi.ArgumentList.Add([string]$a) }
    $psi.WorkingDirectory = $Repo
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $utf8; $psi.StandardErrorEncoding = $utf8
    # The pass must not inherit the identity of the session that started this script.
    foreach ($n in @($psi.Environment.Keys | Where-Object { $_ -match '^(CLAUDECODE|CLAUDE_CODE_.*|CLAUDE_PROJECT_DIR|CLAUDE_PLUGIN_ROOT|CODEX_SESSION_ID|FILEDO_AGENT_ID|SZA_(PASS|PQ|TICKET|AGENT|PROJECT)_.*)$' })) { [void]$psi.Environment.Remove($n) }
    $psi.Environment['SZA_AGENT_ID'] = $id
    $psi.Environment['SZA_PROJECT_KEY'] = $ProjectKey
    $p = [System.Diagnostics.Process]::Start($psi)
    $p.StandardInput.Close()
    [pscustomobject]@{ Rt = $Rt; Kind = $K; Id = $id; Marker = $marker; P = $p; Out = $p.StandardOutput.ReadToEndAsync(); Err = $p.StandardError.ReadToEndAsync(); T0 = [DateTime]::UtcNow }
}

function Read-Ack([string]$AckDir, [string]$Id, [string]$State) {
    $f = @([System.IO.Directory]::GetFiles($AckDir, "*_${Id}_$State.json")) | Select-Object -First 1
    if (-not $f) { return '' }
    $j = [System.IO.File]::ReadAllText($f) | ConvertFrom-Json
    if ($j.PSObject.Properties['via'] -and $j.via) { [string]$j.via } else { 'yes' }
}

function Complete-Pass($Run, [bool]$TimedOut) {
    if ($TimedOut) { $Run.P.Kill($true) }
    $Run.P.WaitForExit()
    $log = Join-Path $OutDir "$($Run.Id).log"
    [System.IO.File]::WriteAllText($log, "$($Run.Out.Result)`n--- stderr ---`n$($Run.Err.Result)", $utf8)
    $acks = Join-Path $HOME '.sza/portfolio/agent-messages/acks'
    $written = Test-Path -LiteralPath $Run.Marker
    if ($written) { [System.IO.File]::Delete($Run.Marker) }
    $delivered = Read-Ack $acks $Run.Id 'delivered'
    $confirmed = Read-Ack $acks $Run.Id 'confirmed'
    $ok = $delivered -and $confirmed -and ($written -eq ($Run.Kind -eq 'info')) -and -not $TimedOut
    [pscustomobject]@{
        verdict = $ok ? 'PASS' : 'FAIL'; runtime = $Run.Rt; kind = $Run.Kind; delivered = $delivered; confirmed = $confirmed
        written = $written; exit = $TimedOut ? 'timeout' : $Run.P.ExitCode; seconds = [int]([DateTime]::UtcNow - $Run.T0).TotalSeconds; log = $log
    }
}

$pending = [System.Collections.Generic.List[object]]::new()
foreach ($r in $Runtime) { foreach ($k in $Kind) { $pending.Add(@($r, $k)) } }
$running = [System.Collections.Generic.List[object]]::new()
$results = [System.Collections.Generic.List[object]]::new()
try {
    while ($pending.Count -or $running.Count) {
        foreach ($job in @($pending)) {
            if (@($running | Where-Object Rt -EQ $job[0]).Count -ge $launch[$job[0]].Max) { continue }
            [void]$pending.Remove($job)
            $running.Add((Start-Pass $job[0] $job[1]))
        }
        foreach ($run in @($running)) {
            $late = ([DateTime]::UtcNow - $run.T0).TotalSeconds -gt $TimeoutSeconds
            if (-not $run.P.HasExited -and -not $late) { continue }
            [void]$running.Remove($run)
            $res = Complete-Pass $run (-not $run.P.HasExited)
            $results.Add($res)
            Write-Output ('{0}  {1,-6} {2,-5} delivered={3} confirmed={4} written={5} exit={6} {7}s  {8}' -f $res.verdict, $res.runtime, $res.kind, ($res.delivered ? $res.delivered : 'no'), ($res.confirmed ? $res.confirmed : 'no'), $res.written, $res.exit, $res.seconds, $res.log)
        }
        Start-Sleep -Milliseconds 300
    }
}
finally { foreach ($run in $running) { if (-not $run.P.HasExited) { $run.P.Kill($true) } } }

$bad = @($results | Where-Object verdict -EQ 'FAIL').Count
Write-Output "live-check: $($results.Count - $bad) of $($results.Count) passes gave the expected result"
exit ($bad ? 1 : 0)
