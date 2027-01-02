#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-1524: the owner's window to the local models - the marker, the provider skip and the launcher.

.DESCRIPTION
    No agent process, no real registry, no network: the registry and markers live under a scratch SZA_PORTFOLIO_ROOT and
    the session program is a stub script. Cases:

      1. While a window is open the provider is passed over as `stopped`, in the pick and in the snapshot, and the next
         provider takes the ticket even when it refuses spillover; a cross-model audit passes it over too.
      2. A marker of a process that is gone holds nothing, and the next window removes it.
      3. The window waits for a running pass and returns after two quiet looks.
      4. The dry run names the launch: default permission mode, `ask` rules for every edit and command, the aliases
         pinned to the chosen model, no marker left.
      5. A launch runs the program in the project folder with the record's environment while the marker is there, and
         leaves neither marker nor environment behind.
#>
$ErrorActionPreference = 'Stop'
$harness = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness'
$pqLib = Join-Path $harness 'portfolio/lib'
$launcher = Join-Path $harness 'portfolio/local-chat.ps1'

. (Join-Path $harness 'batch/_limit-hold.ps1')
. (Join-Path $pqLib 'paths.ps1')
. (Join-Path $pqLib 'events.ps1')
. (Join-Path $pqLib 'registry.ps1')
. (Join-Path $pqLib 'loop.ps1')
. (Join-Path $pqLib 'agents.ps1')
. (Join-Path $pqLib 'cross-audit.ps1')

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-owner-window-' + [guid]::NewGuid().ToString('N'))
$project = Join-Path $scratch 'project'
$null = [IO.Directory]::CreateDirectory($project)
$origEnv = $env:SZA_PORTFOLIO_ROOT
$env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'portfolio'
$null = [IO.Directory]::CreateDirectory((Join-Path $env:SZA_PORTFOLIO_ROOT 'run'))
$origCommitReader = Get-Variable -Name PqCommitReader -Scope Global -ValueOnly -ErrorAction Ignore
$global:PqCommitReader = { @{ ok = $true; commitGb = 10.0; limitGb = 96.0; availableGb = 86.0 } }
$script:case = 0
function Check([bool]$Cond, [string]$What) { if (-not $Cond) { throw "case $($script:case): $What" } }
function Case([string]$Name) { $script:case++; Write-Host "Case $($script:case): $Name.." -NoNewline }

try {
    $stubReport = Join-Path $scratch 'session.json'
    $stub = Join-Path $scratch 'session-stub.ps1'
    [IO.File]::WriteAllText($stub, @"
[ordered]@{
    cwd = `$PWD.ProviderPath
    opus = `$env:ANTHROPIC_DEFAULT_OPUS_MODEL
    token = `$env:PQ_OWNER_WINDOW_TEST
    markers = @([IO.Directory]::EnumerateFiles((Join-Path `$env:SZA_PORTFOLIO_ROOT 'run'), 'owner-window__local__*.json')).Count
    arguments = @(`$args)
} | ConvertTo-Json | Set-Content -LiteralPath '$stubReport'
"@)
    $local = [ordered]@{
        name = 'local'; command = $stub; argsTemplate = @('-p', '{prompt}'); promptForm = 'slash'
        model = 'muse-glimmer'; effort = 'medium'; maxParallel = 1; costTier = 'subscription'
        env = [ordered]@{ PQ_OWNER_WINDOW_TEST = 'from-record'; ANTHROPIC_DEFAULT_OPUS_MODEL = 'muse-glimmer' }
        routes = @([ordered]@{ max = 14; model = 'qwen4'; effort = 'low' }, [ordered]@{ max = 24; model = 'muse-glimmer'; effort = 'medium' })
    }
    $other = [ordered]@{ name = 'other'; command = 'other-stub.exe'; argsTemplate = @('{prompt}'); promptForm = 'slash'; model = 'm'; effort = 'medium'; maxParallel = 1; costTier = 'metered' }
    $regPath = Get-PqPath -Kind registry
    [IO.File]::WriteAllText($regPath, (([ordered]@{ schemaVersion = '1.0'; gradeScale = 100; repos = @(); agents = @($local, $other); agentOrder = @('local', 'other') }) | ConvertTo-Json -Depth 12))
    $loaded = Read-PqRegistry -Path $regPath
    Check $loaded.ok "scratch registry: $(@($loaded.errors | ForEach-Object { $_.message }) -join '; ')"
    $registry = $loaded.registry

    Case 'an open window keeps the provider from the robots'
    $before = Select-PqAgent -Registry $registry -RepoPath $project -Level 'light' -Score 10
    Check ($before.agent -ceq 'local') "without a window the pick is '$($before.agent)'"
    $marker = Open-PqOwnerWindow -Agent 'local' -Project $project
    Check (Test-PqOwnerWindow 'local') 'the open window is not seen'
    Check (-not (Test-PqOwnerWindow 'other')) 'a window of one provider holds another'
    $pick = Select-PqAgent -Registry $registry -RepoPath $project -Level 'light' -Score 10
    Check ($pick.agent -ceq 'other' -and @($pick.fallbacks | Where-Object { $_.from -ceq 'local' -and $_.why -ceq 'stopped' }).Count -eq 1) "pick '$($pick.agent)' while the window is open"
    $snap = Get-PqLiveProviderSnapshot -Registry $registry
    $can = Test-PqProviderAvailableForCandidate -Snapshot $snap -Registry $registry -RepoPath $project -Level 'light' -Score 10
    Check ($can.ok -and $can.agent -ceq 'other') "snapshot answers '$($can.agent)' ($($can.why))"
    $audit = Select-PqCrossAuditAgent -Registry $registry -RepoPath $project -Level 'light' -Score 10 -ImplementerAgent 'nobody'
    Check ($audit.agent -cne 'local' -and @($audit.fallbacks | Where-Object { $_.from -ceq 'local' -and $_.why -ceq 'stopped' }).Count -eq 1) "audit pick '$($audit.agent)' while the window is open"
    Close-PqOwnerWindow $marker
    Check (-not (Test-PqOwnerWindow 'local')) 'the closed window still holds'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'a window closed by its cross holds nothing'
    $stale = Join-Path $env:SZA_PORTFOLIO_ROOT 'run' 'owner-window__local__999999999.json'
    [IO.File]::WriteAllText($stale, '{"agent":"local","pid":999999999,"startedAt":"2000-01-01T00:00:00.0000000Z"}')
    Check (-not (Test-PqOwnerWindow 'local')) 'a marker of a gone process holds the provider'
    $marker = Open-PqOwnerWindow -Agent 'local'
    Check (-not [IO.File]::Exists($stale)) 'the stale marker stays'
    Close-PqOwnerWindow $marker
    Write-Host ' PASS' -ForegroundColor Green

    Case 'the window waits for a running pass'
    $script:looks = 0
    function Get-PqAgentLiveCount { param($Name, $AgentRecord) $script:looks++; if ($script:looks -le 2) { 1 } else { 0 } }
    Wait-PqOwnerTurn -Agent 'local' -SettleMs 1 -PollMs 1 6>$null
    Check ($script:looks -eq 4) "looked $($script:looks) times, expected 2 busy and 2 quiet"
    Write-Host ' PASS' -ForegroundColor Green

    Case 'the dry run names a launch that asks before every edit and command'
    $plan = (& $launcher -Path $project -Model 'qwen4' -Terminal -DryRun) -join "`n" | ConvertFrom-Json
    $line = @($plan.arguments) -join ' '
    Check ($line -match '^--permission-mode default --model qwen4 --effort low --settings \S+') "arguments: $line"
    Check ($plan.env.ANTHROPIC_DEFAULT_OPUS_MODEL -ceq 'qwen4' -and $plan.env.ANTHROPIC_DEFAULT_HAIKU_MODEL -ceq 'qwen4') 'the aliases are not pinned to the chosen model'
    $rules = $plan.settings.permissions
    foreach ($tool in 'Edit', 'Write', 'NotebookEdit', 'Bash', 'PowerShell', 'mcp__filedo__write_text', 'mcp__filedo__delete', 'mcp__filedo__run_program') {
        Check (@($rules.ask) -ccontains $tool) "no ask rule for $tool"
    }
    Check (@($rules.allow) -ccontains 'mcp__filedo__read_text' -and @($rules.allow | Where-Object { @($rules.ask) -ccontains $_ }).Count -eq 0) 'reading is not free'
    Check ($rules.defaultMode -ceq 'default' -and $rules.disableBypassPermissionsMode -ceq 'disable') 'the bypass mode is open'
    Check (-not (Test-PqOwnerWindow 'local')) 'the dry run left a marker'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'a launch runs in the project folder with the record environment and cleans up'
    & $launcher -Path $project -Model 'muse-glimmer' -Terminal -SettleMs 1 6>$null
    $ran = [IO.File]::ReadAllText($stubReport) | ConvertFrom-Json
    Check ($ran.cwd -ceq $project -and $ran.token -ceq 'from-record' -and $ran.opus -ceq 'muse-glimmer') "session ran in '$($ran.cwd)' with '$($ran.token)'"
    Check ($ran.markers -eq 1) "markers during the session: $($ran.markers)"
    Check (@($ran.arguments) -ccontains '--settings') 'the settings file is not passed'
    Check (-not (Test-PqOwnerWindow 'local') -and -not $env:PQ_OWNER_WINDOW_TEST) 'the window left its marker or environment behind'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'the default launch is an editor window that talks to the local address only'
    $local.env['ANTHROPIC_BASE_URL'] = 'http://127.0.0.1:1'
    [IO.File]::WriteAllText($regPath, (([ordered]@{ schemaVersion = '1.0'; gradeScale = 100; repos = @(); agents = @($local, $other); agentOrder = @('local', 'other') }) | ConvertTo-Json -Depth 12))
    $edit = (& $launcher -Path $project -EditorPath 'editor-stub.exe' -DryRun) -join "`n" | ConvertFrom-Json
    Check ($edit.mode -ceq 'editor' -and $edit.env.ANTHROPIC_BASE_URL -ceq 'http://127.0.0.1:1' -and $edit.env.ANTHROPIC_MODEL -ceq 'muse-glimmer') "editor plan: $($edit.env | ConvertTo-Json -Compress)"
    Check ((@($edit.arguments) -join ' ') -like "*--user-data-dir*local-vscode*--new-window*") 'the editor does not get its own data folder'
    $passed = @($edit.settings.'claudeCode.environmentVariables' | Where-Object { $_.name -ceq 'ANTHROPIC_BASE_URL' })
    Check ($passed.Count -eq 1) 'the panel does not get the local address'
    Check (-not (Test-PqOwnerWindow 'local')) 'the dry run left a marker'
    Write-Host ' PASS' -ForegroundColor Green

    Write-Host "All $($script:case) cases passed." -ForegroundColor Green
}
finally {
    $global:PqCommitReader = $origCommitReader
    $env:SZA_PORTFOLIO_ROOT = $origEnv
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction Ignore
}
