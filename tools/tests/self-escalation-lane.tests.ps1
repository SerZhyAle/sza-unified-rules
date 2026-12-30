#requires -Version 7.0
<#
    Fast cases of TASK-FLOW 0.73 section 49 item A (CANONR-0619): active launch lane context and brief prompt
    injection across providers. Pure functions of batch/_pass-bookkeeping.ps1 (Get-PassLaneLine, Add-PassLanePrompt)
    and portfolio/lib/agents.ps1 (Get-PqPickLaunch routeMax, agy audit-cap, fallback ceilings), Invoke-PqPassChild
    env var wiring (export and inherited-value removal) and console encoding (UTF-8 kept over a FileDO call), and run-spec-queue.ps1 standalone fallback and prompt/system
    prompt wiring. Uses a throwaway scratch directory; no external CLI. Exit 0 on success, 1 on any failure.
#>
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$harness = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('self-escalation-lane-' + [guid]::NewGuid().ToString('N'))
$repo = Join-Path $scratch 'demo-repo'
$null = [IO.Directory]::CreateDirectory($repo)
$utf8 = [Text.UTF8Encoding]::new($false)
$priorProject = $env:SZA_PROJECT_ROOT
$priorRouteMax = $env:SZA_PQ_ROUTE_MAX
$priorAgentCeiling = $env:SZA_PQ_AGENT_CEILING
$priorTicketGrade = $env:SZA_PQ_TICKET_GRADE
$priorStablePrefix = $env:SZA_PQ_STABLE_PREFIX
$env:SZA_PROJECT_ROOT = $repo
[IO.File]::WriteAllText((Join-Path $repo '.sza-profile.json'), '{}', $utf8)

. (Join-Path $harness 'batch/_pass-bookkeeping.ps1')
. (Join-Path $harness 'portfolio/lib/paths.ps1')
. (Join-Path $harness 'portfolio/lib/registry.ps1')
. (Join-Path $harness 'portfolio/lib/picker.ps1')
. (Join-Path $harness 'portfolio/lib/ledger-watch.ps1')
. (Join-Path $harness 'portfolio/lib/loop.ps1')
. (Join-Path $harness 'portfolio/lib/agents.ps1')

$script:failed = 0
function Assert-Equal($Actual, $Expected, [string]$Case) {
    if ("$Actual" -cne "$Expected") { $script:failed++; Write-Host "FAIL $Case - expected [$Expected], got [$Actual]" -ForegroundColor Red }
    else { Write-Host "PASS $Case" }
}
function Assert-True([bool]$Condition, [string]$Case) {
    if (-not $Condition) { $script:failed++; Write-Host "FAIL $Case" -ForegroundColor Red }
    else { Write-Host "PASS $Case" }
}

try {
    # --- 1. Get-PassLaneLine: length, content, and routeMax = 100 wording ---------------------------------------
    $line = Get-PassLaneLine -Provider 'gemini-claude' -Model 'claude-sonnet-4-6-20260514' -RouteMax 69 -TicketGrade 50 -AgentCeiling 80
    Assert-True ($line.Length -le 320) "brief line length <= 320 (got $($line.Length))"
    Assert-True ($line -notmatch '[\r\n]') 'brief line is a single line'
    Assert-True ($line.Contains('gemini-claude/claude-sonnet-4-6-20260514')) 'line names active provider and model'
    Assert-True ($line.Contains('grade 50, ceiling 69')) 'line names ticket grade and route ceiling'
    Assert-True ($line.Contains('files or layers exceed it') -and $line.Contains('2 repairs fail') -and $line -notmatch 'unprovable') 'line names the two honest-yield triggers, never an unprovable criterion'
    Assert-True ($line.Contains('raise **Complexity:** by >=20 and >69') -and $line.Contains('never lower') -and $line.Contains('Partial/Broken') -and $line.Contains('## Last Audit')) 'line names escalation action for routeMax < 100'

    $line100 = Get-PassLaneLine -Provider 'claude' -Model 'opus' -RouteMax 100 -TicketGrade 80
    Assert-True ($line100.Length -le 320) "routeMax=100 line length <= 320 (got $($line100.Length))"
    Assert-True ($line100.Contains('ceiling 100') -and $line100.Contains('raise **Complexity:** by >=20 (max 100, never lower)') -and -not $line100.Contains('>100')) 'routeMax=100 omits >100 wording'

    # --- 2. Add-PassLanePrompt: plain/file prompts vs slash prompts across providers ----------------------------
    foreach ($plain in @(
        'You have no slash commands. Open skills/spec-to-audit/SKILL.md and follow it for T0001.',
        'Run T0001 to done.'
    )) {
        Assert-Equal (Add-PassLanePrompt -Prompt $plain -Line $line) "$plain $line" "plain/file prompt receives lane line [$($plain.Substring(0, 18))]"
    }
    foreach ($slash in @('/sza:spec-to-audit T0001', '/spec-all T0001', '  /sza:spec-all T0001')) {
        Assert-Equal (Add-PassLanePrompt -Prompt $slash -Line $line) $slash "slash prompt stays untouched [$slash]"
    }
    Assert-Equal (Add-PassLanePrompt -Prompt 'Run T0001.' -Line '') 'Run T0001.' 'empty lane line leaves prompt unchanged'

    # --- 3. Get-PqPickLaunch: active routeMax, agy audit-cap, and fallback ceilings -----------------------------
    $agyRecord = [pscustomobject]@{
        name = 'gemini'
        model = 'gemini-default'
        effort = 'medium'
        routes = @(
            [pscustomobject]@{ max = 39; model = 'gemini-flash'; effort = 'low' },
            [pscustomobject]@{ max = 69; model = 'gemini-pro'; effort = 'medium' },
            [pscustomobject]@{ max = 90; model = 'gemini-ultra'; effort = 'high' }
        )
    }
    $agyPick = @{
        agent = 'gemini'
        record = $agyRecord
        score = 80
        route = @{ ok = $true; max = 90; model = 'gemini-ultra'; effort = 'high' }
    }
    $agyBuild = Get-PqPickLaunch -Pick $agyPick -Status 'In Progress'
    Assert-Equal $agyBuild.routeMax 90 'agy build pass keeps active routeMax 90'
    Assert-Equal $agyBuild.model 'gemini-ultra' 'agy build pass keeps active model'

    # Audit status caps agy at PqAgyAuditMaxScore (40), which falls into the max=69 row
    $agyAudit = Get-PqPickLaunch -Pick $agyPick -Status 'Implemented'
    Assert-Equal $agyAudit.routeMax 69 'agy audit-cap returns capped routeMax 69 for score 80'
    Assert-Equal $agyAudit.model 'gemini-pro' 'agy audit-cap selects capped model'

    # When agy has a row with max=40, audit-cap hits 40
    $agyRecord40 = [pscustomobject]@{
        name = 'gemini-claude'
        routes = @(
            [pscustomobject]@{ max = 40; model = 'sonnet-audit'; effort = 'low' },
            [pscustomobject]@{ max = 85; model = 'opus-build'; effort = 'high' }
        )
    }
    $agyPick40 = @{
        agent = 'gemini-claude'
        record = $agyRecord40
        score = 75
        route = @{ ok = $true; max = 85; model = 'opus-build'; effort = 'high' }
    }
    $agyAudit40 = Get-PqPickLaunch -Pick $agyPick40 -Status 'BlockNeedUserTest'
    Assert-Equal $agyAudit40.routeMax 40 'gemini-claude audit-cap returns routeMax 40'

    # Fallback to Get-PqAgentCeiling when pick.route is absent
    $noRoutePick = @{ agent = 'codex'; record = $agyRecord; score = 50; route = $null }
    Assert-Equal (Get-PqPickLaunch -Pick $noRoutePick -Status 'In Progress').routeMax 90 'missing route falls back to Get-PqAgentCeiling (90)'

    # Fallback to 100 when record has no routes
    $plainRecord = [pscustomobject]@{ name = 'codex'; model = 'codex-1'; effort = '' }
    $plainPick = @{ agent = 'codex'; record = $plainRecord; score = 50; route = $null }
    Assert-Equal (Get-PqPickLaunch -Pick $plainPick -Status 'In Progress').routeMax 100 'record without routes falls back to routeMax 100'

    # Claude on audit status returns routeMax fallback (ceiling or 100)
    $claudeRecord = [pscustomobject]@{ name = 'claude'; routes = @([pscustomobject]@{ max = 69; model = 'sonnet' }) }
    $claudePick = @{ agent = 'claude'; record = $claudeRecord; score = 50; route = @{ ok = $true; max = 69; model = 'sonnet' } }
    $claudeAudit = Get-PqPickLaunch -Pick $claudePick -Status 'Implemented'
    Assert-Equal $claudeAudit.model '' 'claude audit keeps empty model'
    Assert-Equal $claudeAudit.routeMax 69 'claude audit returns agent ceiling as routeMax'

    # --- 4. Invoke-PqPassChild env var export and inherited-value removal ---------------------------------------
    $probeOut = Join-Path $scratch 'probe-env.json'
    $probeScript = Join-Path $scratch 'probe-child.ps1'
    $probeBody = @"
param([string]`$RepoRoot, [string]`$Ids, [int]`$MaxTickets, [string]`$Instance, [string]`$ModelPolicy, [string]`$PermissionMode)
@{
    routeMax = `$env:SZA_PQ_ROUTE_MAX
    agentCeiling = `$env:SZA_PQ_AGENT_CEILING
    ticketGrade = `$env:SZA_PQ_TICKET_GRADE
} | ConvertTo-Json -Compress | Set-Content -LiteralPath '$probeOut' -Encoding UTF8
exit 0
"@
    [IO.File]::WriteAllText($probeScript, $probeBody, $utf8)

    $env:SZA_PQ_ROUTE_MAX = '11'
    $env:SZA_PQ_AGENT_CEILING = '22'
    $env:SZA_PQ_TICKET_GRADE = '33'

    $r1 = Invoke-PqPassChild -Script $probeScript -RepoPath $repo -TicketId 'T0001' -PermissionMode 'bypassPermissions' -Agent 'codex' -RouteMax 69 -AgentCeiling 80 -TicketGrade 45
    Assert-Equal $r1.code 0 'Invoke-PqPassChild probe (set) exits 0'
    $j1 = Get-Content -LiteralPath $probeOut -Raw | ConvertFrom-Json
    Assert-Equal $j1.routeMax '69' 'Invoke-PqPassChild exports SZA_PQ_ROUTE_MAX'
    Assert-Equal $j1.agentCeiling '80' 'Invoke-PqPassChild exports SZA_PQ_AGENT_CEILING'
    Assert-Equal $j1.ticketGrade '45' 'Invoke-PqPassChild exports SZA_PQ_TICKET_GRADE'

    $r2 = Invoke-PqPassChild -Script $probeScript -RepoPath $repo -TicketId 'T0001' -PermissionMode 'bypassPermissions' -Agent 'codex'
    Assert-Equal $r2.code 0 'Invoke-PqPassChild probe (unset) exits 0'
    $j2 = Get-Content -LiteralPath $probeOut -Raw | ConvertFrom-Json
    Assert-True ([string]::IsNullOrEmpty([string]$j2.routeMax)) 'Invoke-PqPassChild removes inherited SZA_PQ_ROUTE_MAX when unset'
    Assert-True ([string]::IsNullOrEmpty([string]$j2.agentCeiling)) 'Invoke-PqPassChild removes inherited SZA_PQ_AGENT_CEILING when unset'
    Assert-True ([string]::IsNullOrEmpty([string]$j2.ticketGrade)) 'Invoke-PqPassChild removes inherited SZA_PQ_TICKET_GRADE when unset'

    # --- 4b. A FileDO call of the wait loop leaves the shared console in UTF-8 while the pass runs ---------------
    $savedEncoding = [Console]::OutputEncoding
    try {
        [Text.Encoding]::RegisterProvider([Text.CodePagesEncodingProvider]::Instance)
        [Console]::OutputEncoding = [Text.Encoding]::GetEncoding(866)
        $script:cpDuringPass = 0
        $r3 = Invoke-PqPassChild -Script $probeScript -RepoPath $repo -TicketId 'T0001' -PermissionMode 'bypassPermissions' -OnStarted {
            $null = Invoke-SzaFileDoExe -Exe $env:ComSpec -Arguments @('/c', 'ver')
            $script:cpDuringPass = [Console]::OutputEncoding.CodePage
        }
        Assert-Equal $r3.code 0 'Invoke-PqPassChild probe (cp866 console) exits 0'
        Assert-Equal $script:cpDuringPass 65001 'a FileDO call during the pass keeps the console in UTF-8'
    }
    finally { [Console]::OutputEncoding = $savedEncoding }

    # --- 5. run-spec-queue.ps1 standalone fallback and wiring ---------------------------------------------------
    $runnerText = Get-Content -LiteralPath (Join-Path $harness 'batch/run-spec-queue.ps1') -Raw
    Assert-True ($runnerText.Contains('$env:SZA_PQ_ROUTE_MAX') -and $runnerText.Contains('$env:SZA_PQ_AGENT_CEILING') -and $runnerText.Contains('$env:SZA_PQ_TICKET_GRADE')) 'runner reads SZA_PQ_* lane env vars'
    Assert-True ($runnerText.Contains("'light'  { 39 }") -and $runnerText.Contains("'medium' { 69 }") -and $runnerText.Contains('default  { 100 }')) 'runner defines standalone band ceiling fallbacks (39/69/100)'
    Assert-True ($runnerText.Contains('Get-TicketComplexityGrade -Ticket $ticket') -and $runnerText.Contains('else { 50 }')) 'runner falls back to parsed spec grade or 50'
    Assert-True ($runnerText.Contains('Add-PassLanePrompt -Prompt $prompt -Line $laneLine')) 'runner injects lane line into plain/file prompts'
    Assert-True ($runnerText.Contains('@($gradeAsk, $splitAsk, $laneAsk, $finalAsk)')) 'runner injects $laneAsk into $tailAsk for slash prompts'
    Assert-True ($runnerText.Contains('if ($laneAsk) { Write-Host "  active lane')) 'runner logs graceful skip notice when --append-system-prompt is absent'

    $loopText = Get-Content -LiteralPath (Join-Path $harness 'portfolio/lib/loop.ps1') -Raw
    Assert-True ($loopText.Contains('-RouteMax $pickRouteMax -AgentCeiling $pickAgentCeiling -TicketGrade $pickScore')) 'Start-PqLoop passes routeMax, agentCeiling, and ticketGrade to Invoke-PqPassChild'

    # --- 6. CANONR-1264: the flag, its help-text condition and the off switch ------------------------------------
    $env:SZA_PQ_STABLE_PREFIX = $null
    $flag = '--exclude-dynamic-system-prompt-sections'
    Assert-Equal (@(Add-PassStablePrefixFlag -ChildArgs @('-p', 'x') -HelpLists $true) -join '|') "-p|x|$flag" 'a CLI listing the flag gets it'
    Assert-Equal (@(Add-PassStablePrefixFlag -ChildArgs @('-p', $flag) -HelpLists $true) -join '|') "-p|$flag" 'the flag is never given twice'
    Assert-Equal (@(Add-PassStablePrefixFlag -ChildArgs @('-p', 'x') -HelpLists $false) -join '|') '-p|x' 'a CLI not listing the flag gets none'
    $env:SZA_PQ_STABLE_PREFIX = '0'
    Assert-Equal (@(Add-PassStablePrefixFlag -ChildArgs @('-p', 'x') -HelpLists $true) -join '|') '-p|x' 'SZA_PQ_STABLE_PREFIX=0 keeps the earlier arguments'
    $env:SZA_PQ_STABLE_PREFIX = $null

    # --- 7. CANONR-1505: a Codex launch hands the pass identity to its FileDO server ------------------------------
    $toml = Join-Path $scratch 'codex-config.toml'
    $idArg = "mcp_servers.filedo.env_vars=['SZA_AGENT_ID','SZA_PROJECT_KEY','SZA_PASS_TICKET']"
    [IO.File]::WriteAllText($toml, "model = `"x`"`n[mcp_servers.filedo]`ncommand = `"filedo`"`nargs = [`"mcp`"]`n`n[mcp_servers.other]`nenv_vars = [`"A`"]`n")
    Assert-Equal (@(Add-PassCodexMessageIdentity -ChildArgs @('exec', 'x') -ConfigPath $toml) -join '|') "exec|x|--config|$idArg" 'a Codex launch names the identity variables'
    Assert-Equal (@(Add-PassCodexMessageIdentity -ChildArgs @('exec', 'x', '--config', $idArg) -ConfigPath $toml) -join '|') "exec|x|--config|$idArg" 'the identity is never given twice'
    [IO.File]::WriteAllText($toml, "[mcp_servers.filedo]`ncommand = `"filedo`"`nenv_vars = [`"A`"]`n")
    Assert-Equal (@(Add-PassCodexMessageIdentity -ChildArgs @('exec', 'x') -ConfigPath $toml) -join '|') 'exec|x' 'env_vars of the owner config stay as they are'
    [IO.File]::WriteAllText($toml, "[mcp_servers.other]`ncommand = `"y`"`n")
    Assert-Equal (@(Add-PassCodexMessageIdentity -ChildArgs @('exec', 'x') -ConfigPath $toml) -join '|') 'exec|x' 'no filedo server, no argument'

}
finally {
    $env:SZA_PROJECT_ROOT = $priorProject
    $env:SZA_PQ_ROUTE_MAX = $priorRouteMax
    $env:SZA_PQ_AGENT_CEILING = $priorAgentCeiling
    $env:SZA_PQ_TICKET_GRADE = $priorTicketGrade
    $env:SZA_PQ_STABLE_PREFIX = $priorStablePrefix
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:failed -gt 0) { Write-Host "$($script:failed) case(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'All cases passed'
exit 0
