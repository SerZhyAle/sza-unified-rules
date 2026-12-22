# CANONR-0681: the headless mode check of the Claude CLI. No agent is launched: the probe and the version are stubs.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$pqLib = Join-Path (Split-Path -Parent $PSScriptRoot) 'harness/portfolio/lib'
. (Join-Path $pqLib 'paths.ps1')
. (Join-Path $pqLib 'events.ps1')
. (Join-Path $pqLib 'registry.ps1')
. (Join-Path $pqLib 'loop.ps1')
. (Join-Path $pqLib 'agents.ps1')

function Get-PqAgentLiveCount([Parameter(Mandatory)][string]$Name) { return 0 }
function Get-PqAgentPrompt {
    param([Parameter(Mandatory)]$Agent, [Parameter(Mandatory)][string]$RepoPath)
    return @{ ok = $true; template = $null; why = $null }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-mode-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($scratch)
$origEnv = $env:SZA_PORTFOLIO_ROOT
$env:SZA_PORTFOLIO_ROOT = $scratch

# The init message of a real headless call of 2.1.356 (2026-12-22), cut to the fields read and one more.
$init = '{"type":"system","subtype":"init","model":"claude-haiku","permissionMode":"bypassPermissions","apiKeySource":"none","claude_code_version":"2.1.356","plugins":[{"name":"sza","source":"sza@sza-unified-rules","version":"2026.1222.3"},{"name":"cc-plugin-flag","path":"builtin","source":"cc-plugin-flag@builtin"}]}'

$failed = 0
function Test-Case([string]$Name, [scriptblock]$Body) {
    try { & $Body; Write-Host "PASS $Name" -ForegroundColor Green }
    catch { $script:failed++; Write-Host "FAIL $Name - $($_.Exception.Message)" -ForegroundColor Red }
}
function Assert-Eq($Actual, $Expected, [string]$What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}

$claude = [pscustomobject]@{ name = 'claude'; command = 'claude'; maxParallel = 1; levels = @('medium') }
$zai = [pscustomobject]@{ name = 'zai'; command = 'claude'; maxParallel = 1; levels = @('medium') }
$codex = [pscustomobject]@{ name = 'codex'; command = 'codex'; maxParallel = 1; levels = @('medium') }
$registry = [pscustomobject]@{ agents = @($claude, $zai, $codex); agentOrder = @('claude', 'zai', 'codex') }

try {
    Test-Case 'the recorded init message with the plugin passes' {
        Assert-Eq (ConvertFrom-PqClaudeInitStream -Text "noise`n$init`n{""type"":""result""}").ok 'True' 'ok'
    }
    Test-Case 'missing plugin, plugin error, other sign-in and unknown format hold with their reason' {
        Assert-Eq (ConvertFrom-PqClaudeInitStream -Text $init.Replace('"name":"sza"', '"name":"other"')).why 'the sza plugin is not loaded' 'missing'
        $broken = $init.Replace('"plugins":', '"plugin_errors":[{"plugin":"sza@sza-unified-rules","message":"hooks.json invalid"}],"plugins":')
        Assert-Eq (ConvertFrom-PqClaudeInitStream -Text $broken).why 'the sza plugin reports an error: hooks.json invalid' 'error'
        Assert-Eq (ConvertFrom-PqClaudeInitStream -Text $init.Replace('"apiKeySource":"none"', '"apiKeySource":"ANTHROPIC_API_KEY"')).ok 'False' 'sign-in'
        Assert-Eq (ConvertFrom-PqClaudeInitStream -Text '{"type":"system","subtype":"init","model":"x"}').why 'could not verify: unknown init format' 'format'
        Assert-Eq (ConvertFrom-PqClaudeInitStream -Text 'ready').why 'could not verify: no init message' 'no message'
    }
    Test-Case 'a new version is probed once; a failure holds the claude records only and is retried later' {
        $script:calls = 0
        $script:answer = @{ ok = $true; why = '' }
        $script:PqClaudeModeProbeOverride = { $script:calls++; return $script:answer }
        $script:PqClaudeModeVersionOverride = '2.1.356'
        $now = [DateTimeOffset]::UtcNow
        Update-PqClaudeMode -Registry $registry -Now $now
        Update-PqClaudeMode -Registry $registry -Now $now
        Assert-Eq $script:calls 1 'one probe per version'
        Assert-Eq (Get-PqClaudeModeVerdict -Record $claude).blocked 'False' 'good'
        $script:answer = @{ ok = $false; why = 'the sza plugin is not loaded' }
        $script:PqClaudeModeVersionOverride = '2.2.0'
        Update-PqClaudeMode -Registry $registry -Now $now
        Assert-Eq $script:calls 2 'the change is probed'
        Assert-Eq (Get-PqClaudeModeVerdict -Record $zai).why 'the sza plugin is not loaded' 'zai held'
        Assert-Eq (Get-PqClaudeModeVerdict -Record $codex).blocked 'False' 'codex goes on'
        $pick = Select-PqAgent -Registry $registry -RepoPath $scratch -Level 'medium'
        Assert-Eq $pick.agent 'codex' 'the other provider takes it'
        Assert-Eq (Get-PqNoAgentSummary -Pick $pick -Registry $registry).Contains('held, Claude CLI 2.2.0: the sza plugin is not loaded') 'True' 'summary'
        Update-PqClaudeMode -Registry $registry -Now $now.AddMinutes(5)
        Assert-Eq $script:calls 2 'no retry inside the wait'
        $script:answer = @{ ok = $true; why = '' }
        Update-PqClaudeMode -Registry $registry -Now $now.AddMinutes(16)
        Assert-Eq (Get-PqClaudeModeVerdict -Record $claude).blocked 'False' 'recovered'
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $origEnv
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}
if ($failed -gt 0) { Write-Host "$failed case(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'all cases passed' -ForegroundColor Green
exit 0
