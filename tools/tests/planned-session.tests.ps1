# CANONR-0671: every known agent's argument template gets a session id, so its pass is reserved and managed.
$ErrorActionPreference = 'Stop'
$harness = Join-Path (Split-Path -Parent $PSScriptRoot) 'harness'
$script:failed = 0
function Assert-That($Condition, [string]$Name) {
    if (-not $Condition) { $script:failed++; Write-Host "FAIL $Name" -ForegroundColor Red }
}

$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $harness 'batch/run-spec-queue.ps1'), [ref]$null, [ref]$null)
$fn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-PlannedChildSessionId' }, $true)
. ([scriptblock]::Create($fn.Extent.Text))
. (Join-Path $harness 'batch/_pass-bookkeeping.ps1')
. (Join-Path $harness 'portfolio/lib/agents.ps1')
function Find-PqProviderCli([string]$Id) { @{ found = $true; command = 'cli'; prefix = @(); note = '' } }

$agents = @(
    @('anthropic', ''), @('anthropic-api', ''), @('openai', ''), @('gemini', ''), @('gemini', 'gemini-claude'),
    @('zai', ''), @('mistral', ''), @('meta', ''), @('gemini-plan', ''))
foreach ($agent in $agents) {
    $built = New-PqProviderRecord -Id $agent[0] -Agent $agent[1]
    Assert-That $built.ok "record $($agent[0]) $($agent[1])"
    if (-not $built.ok) { continue }
    $isClaude = [string]$built.record.command -eq 'claude'
    $id = Get-PlannedChildSessionId -Template $built.record.argsTemplate -IsClaudeCli $isClaude
    Assert-That $id "session id for $($built.record.name)"
}
# codex written the old way still gets an id; a Claude template that resumes a session does not.
Assert-That (Get-PlannedChildSessionId -Template @('exec', '-c', 'x=1', '{prompt}')) 'codex -c is --config'
foreach ($flag in '--resume', '-r', '--continue', '-c') {
    Assert-That (-not (Get-PlannedChildSessionId -Template @('-p', '{prompt}', $flag) -IsClaudeCli $true)) "claude $flag resumes"
}

$runDir = Join-Path ([IO.Path]::GetTempPath()) ('canonr0671-' + [guid]::NewGuid().ToString('N'))
try {
    Write-UnreservedLaunch -Id 'T1' -Instance 'x' -RunDir $runDir -Reason 'no-session-id' 3>$null
    $row = Get-Content -LiteralPath (Join-Path $runDir 'unreserved-launches.jsonl') -Raw | ConvertFrom-Json
    Assert-That ($row.ev -eq 'launch.unreserved' -and $row.id -eq 'T1') 'unreserved launch recorded'
} finally {
    Remove-Item -LiteralPath $runDir -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:failed) { Write-Host "$($script:failed) case(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'All cases passed'
exit 0
