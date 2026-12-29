<#
.SYNOPSIS
    One headless pass of Meta's Muse Code: the pass prompt in, the agent's progress on stdout, an exit code out.

.DESCRIPTION
    Runs `muse exec --json` of the installed binary (%LOCALAPPDATA%\Programs\muse\muse-bin-<version>.exe, the version
    read from .muse-version). The muse.cmd shim is not used: it goes through cmd.exe and Windows PowerShell, which break
    the quoting of a prompt. Muse Code therefore updates when the owner runs `muse`, never in the middle of a pass.

    Every run is started with:
      --yolo                  no approval prompts, no sandbox, the workspace trusted, as the other robot records run;
      --contributor-mode off  the content of the pass is not used to train Meta's models;
    and with META_API_KEY taken off the child's environment: the key has priority over the account sign-in and bills by
    the token, so a pass spends the subscription or fails.

    The portfolio queue launches it as the `muse` agent record: `pwsh -File muse-exec-pass.ps1 -Model {model}
    -Effort {effort} -Prompt {prompt}`, with the repository as the working directory. Its stdout is the pass log, which
    the record's limitDetector pattern is matched against.

    Exit code: muse's own (0 the turn completed, 1 failed or cancelled, 2 usage error), and 3 when a failed run ended on
    an allowance or rate limit: its failure reason says so, or the run's own usage event shows a spent window, whose
    reset time the limit line then names.

.PARAMETER Prompt
    The pass prompt.
.PARAMETER Model
    A model id of `muse exec --list-models`; empty or `default` keeps the owner's default.
.PARAMETER Effort
    A value of `muse exec --reasoning-effort` (minimal .. ultra); empty or `default` keeps the owner's default.
.PARAMETER Exe
    The muse binary; by default the installed one.
.PARAMETER Provider
    `echo` answers offline and spends nothing; for checking this script.
#>
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    [Parameter(Position = 0, Mandatory, ParameterSetName = 'Run')][Parameter(ParameterSetName = 'Help')][string]$Prompt,
    [Parameter(Position = 1)][string]$Model = '',
    [Parameter(Position = 2)][string]$Effort = '',
    [Parameter(Position = 3)][string]$Exe = '',
    [Parameter(Position = 4)][string]$Provider = '',
    [Parameter(Mandatory, ParameterSetName = 'Help')][switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1') }
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

# Read only from the run's own failure reason and muse's own stderr lines, never from the model's text.
$limitPattern = '(?i)usage limit|rate limit|limit (was )?(reached|exceeded)|allowance|quota|too many requests|\b429\b'

function Find-Muse {
    if ($Exe) { return $Exe }
    $dir = Join-Path $env:LOCALAPPDATA 'Programs\muse'
    $state = Join-Path $dir '.muse-version'
    if (Test-SzaFileDoPath -Path $state) {
        $bin = Join-Path $dir "muse-bin-$((Get-SzaFileDoText -Path $state).Trim()).exe"
        if (Test-SzaFileDoPath -Path $bin) { return $bin }
    }
    throw 'Muse Code not found: irm https://dev.meta.ai/install.ps1 | iex'
}

function Write-Log([string]$Line) { [Console]::Out.WriteLine($Line); [Console]::Out.Flush() }

$script:text = [Text.StringBuilder]::new()
$script:limit = ''
$script:allowance = $null

# " Resets in 4h59m0s." of the latest reset among the spent windows (the span form pq's hold reads), else ''.
function Get-SpentReset {
    $latest = 0
    foreach ($w in @($script:allowance.window, $script:allowance.weekly)) {
        if ($w -and $w.used_percent -ge 100 -and [long]$w.resets_at_ms -gt $latest) { $latest = [long]$w.resets_at_ms }
    }
    $left = [TimeSpan]::FromMilliseconds($latest - [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())
    if ($left.TotalSeconds -le 0) { return '' }
    return " Resets in $([int][Math]::Floor($left.TotalHours))h$($left.Minutes)m$($left.Seconds)s."
}

function Clear-Text {
    if ($script:text.Length) { Write-Log $script:text.ToString().TrimEnd(); $null = $script:text.Clear() }
}

function Read-MuseLine([string]$Line) {
    if (-not $Line.StartsWith('{')) {
        Clear-Text
        Write-Log $Line
        if ($Line -match '^muse:' -and $Line -match $limitPattern) { $script:limit = $Line }
        return
    }
    try { $e = $Line | ConvertFrom-Json -Depth 64 } catch { Write-Log $Line; return }
    $p = $e.payload
    switch -Wildcard ([string]$e.payload_type) {
        'run.output.delta' {
            $null = $script:text.Append([string]$p.text)
            if ([string]$p.text -match '\n') { Clear-Text }
        }
        'tool.result' {
            Clear-Text
            $name = [string]$p.correlation_facts.tool_name
            $what = [string]$p.edit_facts.path
            $exitCode = 0
            # A shell tool answers a JSON document with the command and its exit code.
            if (([string]$p.text).StartsWith('{')) {
                try { $r = $p.text | ConvertFrom-Json -Depth 16; $what = [string]$r.command; $exitCode = [int]$r.exit_code } catch { }
            }
            $what = ($what -split '\r?\n')[0]
            Write-Log ". $name $what".TrimEnd()
            if ($exitCode -ne 0) { Write-Log "! exit code $exitCode" }
            elseif ([string]$p.correlation_facts.outcome -cne 'success') { Write-Log "! $($p.correlation_facts.outcome)" }
        }
        'run.usage' {
            foreach ($m in @($p.models)) {
                if ($m.model) { Write-Log "[muse] usage $($m.model): in $($m.input_tokens) cached $($m.cached_tokens) out $($m.output_tokens)" }
            }
            if ($null -ne $p.allowance) {
                $script:allowance = $p.allowance
                Write-Log "[muse] subscription used: window $($p.allowance.window.used_percent)%, weekly $($p.allowance.weekly.used_percent)%"
            }
        }
        'run.terminal.*' {
            Clear-Text
            $reason = if ($p.reason -is [string]) { $p.reason } elseif ($null -ne $p.reason) { $p.reason | ConvertTo-Json -Compress -Depth 16 } else { '' }
            Write-Log "[muse] run $($p.terminal) $reason".TrimEnd()
            if ([string]$p.terminal -cne 'completed' -and $reason -match $limitPattern) { $script:limit = $reason }
        }
    }
}

$bin = Find-Muse
$museArgs = @('exec', '--json', '--yolo', '--contributor-mode', 'off')
if ($Provider) { $museArgs += @('--provider', $Provider) }
if ($Model -and $Model -cne 'default') { $museArgs += @('--model', $Model) }
if ($Effort -and $Effort -cne 'default') { $museArgs += @('--reasoning-effort', $Effort) }
$museArgs += @('--', $Prompt)

Remove-Item Env:META_API_KEY -ErrorAction SilentlyContinue
$env:MUSE_CONTRIBUTOR_MODE = '0'
if ([string]::IsNullOrWhiteSpace($env:SZA_AGENT_RUNTIME)) { $env:SZA_AGENT_RUNTIME = 'muse-code' }
if ([string]::IsNullOrWhiteSpace($env:SZA_AGENT_MODEL) -and $Model -and $Model -cne 'default') { $env:SZA_AGENT_MODEL = $Model }

# A native command that writes to stderr must not end this script.
$ErrorActionPreference = 'Continue'
& $bin @museArgs 2>&1 | ForEach-Object { Read-MuseLine "$_" }
$code = $LASTEXITCODE
Clear-Text

$reset = if ($script:allowance) { Get-SpentReset } else { '' }
if ($code -ne 0 -and ($script:limit -or $reset)) {
    $why = if ($script:limit) { $script:limit } else { 'the subscription allowance is spent' }
    Write-Log "[muse] LIMIT reached: $why$reset"
    exit 3
}
exit $code
