# The headless mode check of the Claude CLI (canon ticket CANONR-0681).
#
# Dot-sourced by agents.ps1; defines functions only, prints nothing.
#
# A headless `claude -p` that starts in a reduced ("bare") mode loads no plugin, no hooks, no CLAUDE.md and not the
# claude.ai sign-in, while the robots run with permission checks off. So when the CLI's version changes, one short
# stream-json call is read before the next pass: its `system`/`init` message must show the sza plugin loaded, no plugin
# error for it and the subscription's sign-in (apiKeySource `none`). Anything else - a missing or unknown init message
# included - holds every record that runs the `claude` command.
#
#   ConvertFrom-PqClaudeInitStream -Text <stream-json output>   @{ ok; why }
#   Invoke-PqClaudeModeProbe                                    one headless turn read through the function above
#   Update-PqClaudeMode -Registry <registry> [-Now <time>]      probes when due (dispatcher only), writes run\claude-mode.json
#   Get-PqClaudeModeVerdict -Record <agent or rater>            @{ blocked; why; version } from that file, never probes

# Set by pq.ps1: a test that loads the libraries never starts the real CLI.
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }
if (-not (Get-Variable -Name PqClaudeModeProbeEnabled -Scope Script -ErrorAction Ignore)) { $script:PqClaudeModeProbeEnabled = $false }
# Tests replace the probe (@{ ok; why }) and the version read (a string).
$script:PqClaudeModeProbeOverride = $null
$script:PqClaudeModeVersionOverride = $null
# A failed or unfinished check of the same version is repeated after this long.
$script:PqClaudeModeRetryMinutes = 15

function ConvertFrom-PqClaudeInitStream {
    param([string]$Text)
    $bad = { param($why) @{ ok = $false; why = $why } }
    $init = $null
    foreach ($line in ([string]$Text -split "`r?`n")) {
        $t = $line.Trim()
        if (-not $t.StartsWith('{')) { continue }
        try { $obj = ConvertFrom-Json -InputObject $t -DateKind String } catch { continue }
        if ([string](Get-PqValue $obj 'type' '') -ceq 'system' -and [string](Get-PqValue $obj 'subtype' '') -ceq 'init') { $init = $obj; break }
    }
    if ($null -eq $init) { return (& $bad 'could not verify: no init message') }
    if ($null -eq $init.PSObject.Properties['plugins'] -or $null -eq $init.PSObject.Properties['apiKeySource']) {
        return (& $bad 'could not verify: unknown init format')
    }
    if (@(@($init.plugins) | Where-Object { [string](Get-PqValue $_ 'name' '') -ceq 'sza' }).Count -eq 0) { return (& $bad 'the sza plugin is not loaded') }
    foreach ($e in @(Get-PqValue $init 'plugin_errors' @())) {
        if ($null -eq $e) { continue }
        $names = @('plugin', 'name', 'source') | ForEach-Object { [string](Get-PqValue $e $_ '') }
        if (@($names | Where-Object { $_ -match '^sza($|@)' }).Count -gt 0) {
            return (& $bad "the sza plugin reports an error: $(Get-PqValue $e 'message' (Get-PqValue $e 'type' 'unnamed'))")
        }
    }
    $source = [string]$init.apiKeySource
    if ($source -cne 'none') { return (& $bad "unexpected sign-in: apiKeySource '$source', expected 'none' (claude.ai)") }
    return @{ ok = $true; why = '' }
}

# True for a record that starts the `claude` command (claude, claude-api, zai and a Claude rater).
function Test-PqClaudeCommandRecord($Record) {
    if ($null -eq $Record) { return $false }
    $command = [string](Get-PqValue $Record 'command' '')
    if (-not $command) { $command = [string](Get-PqValue $Record 'name' '') }
    return ([IO.Path]::GetFileNameWithoutExtension($command) -ieq 'claude')
}

# A started process with an empty stdin, read to its end: the output, or $null when it did not start or end in time.
function Invoke-PqClaudeModeCli([string[]]$Arguments, [int]$TimeoutSeconds) {
    $exe = Find-PqApplication 'claude'
    if (-not $exe) { return $null }
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $exe
    foreach ($a in $Arguments) { $psi.ArgumentList.Add($a) }
    # A neutral folder; the subscription's own sign-in, never a key or endpoint of the owner's environment.
    $psi.WorkingDirectory = [IO.Path]::GetTempPath()
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    foreach ($name in @($psi.Environment.Keys | Where-Object { $_ -match '^(ANTHROPIC_|CLAUDE_CODE_USE_|SZA_PASS_|SZA_TICKET_SOURCE$)' })) { [void]$psi.Environment.Remove($name) }
    $proc = $null
    try { $proc = [Diagnostics.Process]::Start($psi) } catch { return $null }
    try {
        $proc.StandardInput.Close()
        $out = $proc.StandardOutput.ReadToEndAsync()
        $err = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit($TimeoutSeconds * 1000)) { try { $proc.Kill($true) } catch { }; return $null }
        [void]$err.Wait(2000)
        [void]$out.Wait(2000)
        return [string]$out.Result
    }
    finally { $proc.Dispose() }
}

function Invoke-PqClaudeModeProbe {
    if ($null -ne $script:PqClaudeModeProbeOverride) { return (& $script:PqClaudeModeProbeOverride) }
    # No --setting-sources or --tools here: the call must load what a pass loads.
    $out = Invoke-PqClaudeModeCli @('-p', 'Reply with the single word: ready', '--output-format', 'stream-json', '--verbose', '--model', 'haiku', '--max-turns', '1') 90
    if ($null -eq $out) { return @{ ok = $false; why = 'could not verify: the probe did not run or timed out' } }
    return (ConvertFrom-PqClaudeInitStream -Text $out)
}

function Get-PqClaudeCliVersion {
    if ($null -ne $script:PqClaudeModeVersionOverride) { return [string]$script:PqClaudeModeVersionOverride }
    $out = Invoke-PqClaudeModeCli @('--version') 30
    if ([string]$out -match '\d+\.\d+\.\d+\S*') { return $Matches[0] }
    return ''
}

function Get-PqClaudeModeFile { return (Join-Path (Get-PqPath -Kind run) 'claude-mode.json') }

function Write-PqClaudeModeState([string]$Version, [bool]$Ok, [string]$Why, [DateTimeOffset]$Now) {
    $file = Get-PqClaudeModeFile
    New-SzaFileDoDirectory -Path (Split-Path -Parent $file) -Permanent
    $row = [ordered]@{ version = $Version; ok = $Ok; why = $Why; checkedAtUnix = $Now.ToUnixTimeSeconds() }
    $tmp = "$file.$PID.tmp"
    Set-SzaFileDoText -Path $tmp -Content ($row | ConvertTo-Json -Compress) -Replace
    Move-SzaFileDoReplace -Source $tmp -Destination $file
}

function Read-PqClaudeModeState {
    $file = Get-PqClaudeModeFile
    if (-not [IO.File]::Exists($file)) { return $null } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
    return (Read-PqState $file)
}

function Update-PqClaudeMode {
    param([Parameter(Mandatory)]$Registry, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow)
    if (-not $script:PqClaudeModeProbeEnabled -and $null -eq $script:PqClaudeModeProbeOverride) { return }
    $records = @(@($Registry.agents) | Where-Object { @($Registry.agentOrder) -ccontains [string]$_.name })
    $records += @(Get-PqValue $Registry 'raters' @())
    if (@($records | Where-Object { Test-PqClaudeCommandRecord $_ }).Count -eq 0) { return }
    $version = Get-PqClaudeCliVersion
    $old = Read-PqClaudeModeState
    # An unreadable version keeps the last verdict; with none there is nothing verified.
    if (-not $version) { if ($null -ne $old) { return } else { $version = 'unknown' } }
    if ($null -ne $old -and [string](Get-PqValue $old 'version' '') -ceq $version) {
        if ((Get-PqValue $old 'ok' $false) -eq $true) { return }
        $age = $Now.ToUnixTimeSeconds() - [long](Get-PqValue $old 'checkedAtUnix' 0)
        if ($age -lt $script:PqClaudeModeRetryMinutes * 60) { return }
    }
    # Written before the call, so another worker does not launch an unverified pass meanwhile.
    Write-PqClaudeModeState $version $false 'could not verify: the probe is running' $Now
    $r = Invoke-PqClaudeModeProbe
    Write-PqClaudeModeState $version ((Get-PqValue $r 'ok' $false) -eq $true) ([string](Get-PqValue $r 'why' '')) $Now
}

function Get-PqClaudeModeVerdict {
    param($Record)
    $v = @{ blocked = $false; why = ''; version = '' }
    if (-not (Test-PqClaudeCommandRecord $Record)) { return $v }
    $state = Read-PqClaudeModeState
    if ($null -eq $state -or (Get-PqValue $state 'ok' $false) -eq $true) { return $v }
    $v.blocked = $true
    $v.why = [string](Get-PqValue $state 'why' '')
    $v.version = [string](Get-PqValue $state 'version' '')
    return $v
}
