#requires -Version 7.0
<#
.SYNOPSIS
    Fast direct-call proof of the model providers' shipped records (S0154) and agy integrations: the Google provider
    is one Antigravity sign-in with two quota-pool records (`gemini` for Hydrogen/Neon/Orchestrator and `gemini-claude`
    for the Claude and GPT pool).

.DESCRIPTION
    No agent process, no real registry, no network: the CLI probe is a stub and the registry / scratch files live
    under SZA_PORTFOLIO_ROOT / TEMP. Cases:

      1. The Google provider lists gemini-claude, gemini in that order, and `antigravity` / `agy` name it like `gemini`.
      2. New-PqProviderRecord builds each record with its own model slug (`gemini-4-neon-high`, `claude-sonnet-5-5-high`),
         default 0-9 routes (including `gemini-pro-orchestrator-neon` and `gemini-pro-orchestrator`), and `proven` detector.
      3. Set-PqAgentOrder on a registry that already holds `gemini` adds only `gemini-claude`, keeps the existing
         `gemini` record untouched (its custom routes included), keeps both together, and leaves a valid registry.
      4. A registry with only `gemini` still validates and the provider status row reads it.
      5. Audit cap: `Get-PqPickLaunch` and `Get-PqAgentPassArgs` cap `Implemented` and `BlockNeedUserTest` passes for
         `gemini` and `gemini-claude` at grade 4 (`gemini-4-neon-medium`, `claude-sonnet-5-5-medium`), while build
         statuses (`Approved`) and lower grades keep their routes.
      6. Live `agy` follower: `Find-PqAgyTranscript`, `Format-PqAgyRecord`, `New-PqPassFollower -Kind agy`,
         `Step-PqPassFollower`, and `Invoke-PqPassChild -Follow agy` (ValidateSet parity with `New-PqPassFollower -Kind`)
         read planner text, tool calls and non-zero command exits from `transcript_full.jsonl`.
      7. `Test-PqPassLogHasLimit`: matches a limit message in the last 40 lines of `<ticket>.<agent>.log` and ignores
         matches outside the tail.
      8. The meta provider builds the `muse` record, and an order with it adds that record alone.
      9. The muse pass script exits 3 on a limit reason and keeps muse's own code otherwise.
     10. The gemini-plan provider builds the OpenCode record; its detector reads the allowance, sign-in and plan texts, not a
         burst retry and not its own source.
#>
$ErrorActionPreference = 'Stop'
$harness = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness'
$pqLib = Join-Path $harness 'portfolio/lib'

. (Join-Path $harness 'batch/_limit-hold.ps1')
. (Join-Path $pqLib 'paths.ps1')
. (Join-Path $pqLib 'events.ps1')
. (Join-Path $pqLib 'registry.ps1')
. (Join-Path $pqLib 'picker.ps1')
. (Join-Path $pqLib 'loop.ps1')
. (Join-Path $pqLib 'ledger-watch.ps1')
. (Join-Path $pqLib 'occupancy.ps1')
. (Join-Path $pqLib 'console.ps1')
. (Join-Path $pqLib 'agents.ps1')

# The probe of the CLI on this machine is replaced: the shipped record is what is judged, not where agy is installed.
function Find-PqProviderCli([string]$Id) { return @{ found = $true; command = 'agy-stub.exe'; prefix = @(); note = '' } }

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-providers-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($scratch)
$origEnv = $env:SZA_PORTFOLIO_ROOT
$env:SZA_PORTFOLIO_ROOT = $scratch
$script:case = 0
function Check([bool]$Cond, [string]$What) { if (-not $Cond) { throw "case $($script:case): $What" } }
function Case([string]$Name) { $script:case++; Write-Host "Case $($script:case): $Name..." -NoNewline }

try {
    Case 'the Google provider names two quota-pool records in order, and its aliases resolve'
    $google = Resolve-PqProvider 'gemini'
    Check ($null -ne $google) 'gemini does not resolve'
    $names = (Get-PqProviderAgents $google) -join ','
    Check ($names -ceq 'gemini-claude,gemini') "expected gemini-claude,gemini, got '$names'"
    foreach ($alias in 'google', 'antigravity', 'agy', 'Antigravity') {
        $r = Resolve-PqProvider $alias
        Check ($null -ne $r -and $r.id -ceq 'gemini') "alias '$alias' does not resolve to the gemini provider"
    }
    Write-Host ' PASS' -ForegroundColor Green

    Case 'each record carries its own model, routes and proven detector over the same agy arguments'
    $built = @{}
    foreach ($agent in '', 'gemini-claude') {
        $b = New-PqProviderRecord 'gemini' $agent
        Check $b.ok "no record for '$agent': $($b.why)"
        $built[[string]$b.record.name] = $b.record
    }
    Check ((@($built.Keys | Sort-Object) -join ',') -ceq 'gemini,gemini-claude') "record names: $(@($built.Keys) -join ',')"
    Check ($built['gemini'].model -ceq 'gemini-4-neon-high') "gemini model is '$($built['gemini'].model)'"
    Check ($built['gemini-claude'].model -ceq 'claude-sonnet-5-5-high') "gemini-claude model is '$($built['gemini-claude'].model)'"
    $shape = (@($built['gemini'].argsTemplate) -join ' ')
    Check ($shape -ceq '--model {model} --dangerously-skip-permissions --print {prompt}') "argsTemplate is '$shape'"
    foreach ($n in $built.Keys) {
        Check ((@($built[$n].argsTemplate) -join ' ') -ceq $shape) "$n runs another argument shape"
        Check ($built[$n].command -ceq 'agy-stub.exe') "$n runs '$($built[$n].command)'"
        Check ($built[$n].limitDetector.pattern -ceq $built['gemini'].limitDetector.pattern) "$n has its own limit pattern"
        Check ($built[$n].limitDetector.status -ceq 'proven') "$n detector status is '$($built[$n].limitDetector.status)'"
        Check ($built[$n].maxParallel -eq 2) "$n maxParallel is $($built[$n].maxParallel)"
        Check ($null -ne $built[$n].PSObject.Properties['routes']) "$n ships no grade routes"
    }
    Check ((Get-PqAgentRoute $built['gemini'] 0).model -ceq 'gemini-helium-medium') 'grade 0 should route to helium-medium'
    Check ((Get-PqAgentRoute $built['gemini'] 2).model -ceq 'gemini-helium-high') 'grade 2 should route to helium-high'
    Check ((Get-PqAgentRoute $built['gemini'] 5).model -ceq 'gemini-4-neon-high') 'grade 5 should route to neon-high'
    Check ((Get-PqAgentRoute $built['gemini'] 8).model -ceq 'gemini-pro-orchestrator-neon') 'grade 8 should route to orchestrator-neon'
    Check ((Get-PqAgentRoute $built['gemini'] 9).model -ceq 'gemini-pro-orchestrator') 'grade 9 should route to orchestrator-carbon'
    Check ((Get-PqAgentRoute $built['gemini-claude'] 9).model -ceq 'claude-opus-5-5-high') 'gemini-claude grade 9 should route to opus-high'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'applying the order adds only the missing record and touches nothing else'
    $regPath = Join-Path $scratch 'repos.json'
    $customRoutes = @([pscustomobject]@{ max = 6; model = 'gemini-4-neon-medium' })
    $keptRec = $built['gemini'] | Select-Object *
    $keptRec | Add-Member -NotePropertyName model -NotePropertyValue 'gemini-4-hydrogen-high' -Force
    $keptRec | Add-Member -NotePropertyName routes -NotePropertyValue $customRoutes -Force
    $claude = (New-PqProviderRecord 'anthropic').record
    $doc = [ordered]@{ schemaVersion = '1.0'; repos = @(); agents = @($claude, $keptRec); agentOrder = @('claude', 'gemini') }
    [IO.File]::WriteAllText($regPath, ($doc | ConvertTo-Json -Depth 20))
    $res = Set-PqAgentOrder -Names @('anthropic', 'gemini') -RegistryPath $regPath
    Check $res.ok "Set-PqAgentOrder failed: $($res.error) $($res.message)"
    Check $res.changed 'the order was reported unchanged though a record was added'
    $after = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($regPath))
    Check ((@($after.agentOrder) -join ',') -ceq 'claude,gemini-claude,gemini') "agentOrder is '$(@($after.agentOrder) -join ',')'"
    Check ((@($after.agents | ForEach-Object { $_.name }) -join ',') -ceq 'claude,gemini,gemini-claude') "records are '$(@($after.agents | ForEach-Object { $_.name }) -join ',')'"
    $kept = @($after.agents | Where-Object { $_.name -ceq 'gemini' })[0]
    Check ($kept.model -ceq 'gemini-4-hydrogen-high' -and @($kept.routes).Count -eq 1 -and $kept.routes[0].max -eq 6) 'the existing gemini record was rewritten (its route is gone)'
    $added = @($after.agents | Where-Object { $_.name -ceq 'gemini-claude' })[0]
    Check ($added.model -ceq 'claude-sonnet-5-5-high') "the added record runs '$($added.model)'"
    Check (@($added.routes).Count -eq 6) "the added record routes count is $(@($added.routes).Count)"
    $second = Set-PqAgentOrder -Names @('anthropic', 'gemini') -RegistryPath $regPath
    Check ($second.ok -and -not $second.changed) 'a second apply changed the registry again'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'a registry with only gemini validates and reads cleanly'
    $old = [ordered]@{ schemaVersion = '1.0'; repos = @(); agents = @($claude, $keptRec); agentOrder = @('claude', 'gemini') }
    $oldObj = ConvertFrom-Json -InputObject ($old | ConvertTo-Json -Depth 20)
    $check = Test-PqRegistry -Registry $oldObj
    Check $check.ok "the single-record registry no longer validates: $(@($check.errors | ForEach-Object { $_.message }) -join '; ')"
    $row = @(Get-PqProviderStatus -Registry $oldObj | Where-Object { $_.id -ceq 'gemini' })[0]
    Check ($row.position -eq 2 -and $row.record -and -not $row.held) "the status row is position=$($row.position) record=$($row.record) held=$($row.held)"
    Write-Host ' PASS' -ForegroundColor Green

    Case 'audit cap restricts Implemented and BlockNeedUserTest for agy records without touching build grades'
    $regAudit = [pscustomobject]@{ agents = @($built['gemini'], $built['gemini-claude']); agentOrder = @(Get-PqProviderAgents $google) }
    $pickClaudeOrder = Select-PqAgent -Registry $regAudit -RepoPath $scratch -Level 'medium' -Score 5
    Check ($pickClaudeOrder.agent -ceq 'gemini-claude') "expected gemini-claude first for grade 5, got '$($pickClaudeOrder.agent)'"
    $pick9 = @{ agent = 'gemini'; record = $built['gemini']; route = (Get-PqAgentRoute $built['gemini'] 9); score = 9; template = $null }
    Check ((Get-PqPickLaunch $pick9 'Approved').model -ceq 'gemini-pro-orchestrator') 'Approved should keep orchestrator'
    foreach ($auditStatus in @('Implemented', 'BlockNeedUserTest')) {
        $launch = Get-PqPickLaunch $pick9 $auditStatus
        Check ($launch.model -ceq 'gemini-4-neon-medium') "$auditStatus gemini capped to '$($launch.model)'"
        $passArgs = Get-PqAgentPassArgs $pick9 $auditStatus
        Check ($passArgs[$passArgs.IndexOf('-Model') + 1] -ceq 'gemini-4-neon-medium') "$auditStatus passArgs -Model is not capped"
    }
    $pick2 = @{ agent = 'gemini'; record = $built['gemini']; route = (Get-PqAgentRoute $built['gemini'] 2); score = 2; template = $null }
    Check ((Get-PqPickLaunch $pick2 'Implemented').model -ceq 'gemini-helium-high') 'grade 2 audit should stay helium-high'
    $pickClaude9 = @{ agent = 'gemini-claude'; record = $built['gemini-claude']; route = (Get-PqAgentRoute $built['gemini-claude'] 9); score = 9; template = $null }
    Check ((Get-PqPickLaunch $pickClaude9 'Implemented').model -ceq 'claude-sonnet-5-5-medium') 'gemini-claude audit should cap at sonnet-medium'
    Check ((Get-PqPickLaunch $pickClaude9 'Approved').model -ceq 'claude-opus-5-5-high') 'gemini-claude Approved should stay opus-high'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'live agy follower locates transcript_full.jsonl and formats planner text, tools and errors'
    $fakeRepo = Join-Path $scratch 'repo-agy'
    $null = [IO.Directory]::CreateDirectory($fakeRepo)
    $brainRoot = Join-Path $scratch 'agy-brain'
    $logDir = Join-Path $brainRoot 'conv-1\.system_generated\logs'
    $null = [IO.Directory]::CreateDirectory($logDir)
    $txPath = Join-Path $logDir 'transcript_full.jsonl'
    $nowUtc = [DateTime]::UtcNow
    $uLine = (@{ type = 'USER_INPUT'; created_at = $nowUtc.ToString('o'); content = "Repo $fakeRepo ticket CANONR-0999" } | ConvertTo-Json -Compress)
    $pLine = (@{ type = 'PLANNER_RESPONSE'; content = 'Checking files'; tool_calls = @(@{ name = 'read_file'; args = @{ Path = 'tools/a.ps1' } }) } | ConvertTo-Json -Compress -Depth 6)
    $gLine = (@{ type = 'GENERIC'; content = "Command exited with code 2`n" } | ConvertTo-Json -Compress)
    [IO.File]::WriteAllText($txPath, "$uLine`n$pLine`n$gLine`n")
    $follower = New-PqPassFollower -RepoPath $fakeRepo -TicketId 'CANONR-0999' -Since $nowUtc -Kind 'agy' -BrainRoot $brainRoot
    $lines = @(Step-PqPassFollower -State $follower)
    Check ($lines.Count -eq 3) "expected 3 follower lines, got $($lines.Count): $($lines -join ' | ')"
    Check ($lines[0] -ceq '> Checking files') "line 0 was '$($lines[0])'"
    Check ($lines[1] -ceq '. read_file tools/a.ps1') "line 1 was '$($lines[1])'"
    Check ($lines[2] -ceq '! exit code 2') "line 2 was '$($lines[2])'"
    $followSet = @((Get-Command Invoke-PqPassChild).Parameters['Follow'].Attributes | Where-Object { $_ -is [Management.Automation.ValidateSetAttribute] } | Select-Object -First 1).ValidValues
    $kindSet = @((Get-Command New-PqPassFollower).Parameters['Kind'].Attributes | Where-Object { $_ -is [Management.Automation.ValidateSetAttribute] } | Select-Object -First 1).ValidValues
    foreach ($k in $kindSet) {
        Check ($followSet -contains $k) "Invoke-PqPassChild -Follow ValidateSet is missing '$k'"
    }
    $stubRunner = Join-Path $scratch 'stub-runner.ps1'
    [IO.File]::WriteAllText($stubRunner, "param([Parameter(ValueFromRemainingArguments)]`$Rest)`nexit 0`n")
    $passRes = Invoke-PqPassChild -Script $stubRunner -RepoPath $fakeRepo -TicketId 'CANONR-0999' -PermissionMode 'acceptEdits' -Follow 'agy'
    Check (-not $passRes.failed -and $passRes.code -eq 0) "Invoke-PqPassChild -Follow agy failed (failed=$($passRes.failed), code=$($passRes.code))"
    Write-Host ' PASS' -ForegroundColor Green

    Case 'Test-PqPassLogHasLimit checks the last 40 lines of the pass log'
    $runsRepo = Join-Path $scratch 'repo-runs'
    $runsDir = Join-Path $runsRepo 'temp\runs'
    $null = [IO.Directory]::CreateDirectory($runsDir)
    [IO.File]::WriteAllText((Join-Path $runsRepo '.sza-profile.json'), '{"paths":{"queueRunsDir":"temp/runs"}}')
    $logFile = Join-Path $runsDir 'CANONR-0999.gemini.log'
    [IO.File]::WriteAllText($logFile, "working..`nIndividual quota reached. Resets in 10h.`n")
    Check (Test-PqPassLogHasLimit -RepoPath $runsRepo -TicketId 'CANONR-0999' -Record $built['gemini']) 'limit in tail should match'
    $tail45 = (1..45 | ForEach-Object { "ok line $_" }) -join "`n"
    [IO.File]::WriteAllText($logFile, "Individual quota reached.`n$tail45`n")
    Check (-not (Test-PqPassLogHasLimit -RepoPath $runsRepo -TicketId 'CANONR-0999' -Record $built['gemini'])) 'limit outside last 40 lines should not match'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'the meta provider builds the muse record, and an order with it adds that record alone'
    foreach ($alias in 'meta', 'muse', 'Muse Code') {
        $r = Resolve-PqProvider $alias
        Check ($null -ne $r -and $r.id -ceq 'meta') "alias '$alias' does not resolve to the meta provider"
    }
    $muse = (New-PqProviderRecord 'meta').record
    Check ($muse.name -ceq 'muse' -and $muse.model -ceq 'muse-spark-1.3' -and $muse.costTier -ceq 'subscription') "record is $($muse.name) $($muse.model) $($muse.costTier)"
    Check ((@($muse.argsTemplate) -join ' ') -ceq '-NoProfile -File {harnessRoot}\portfolio\muse-exec-pass.ps1 -Model {model} -Effort {effort} -Prompt {prompt}') "argsTemplate is '$(@($muse.argsTemplate) -join ' ')'"
    Check ((Get-PqAgentCeiling $muse) -eq 5) "ceiling is $(Get-PqAgentCeiling $muse)"
    Check ('[muse] LIMIT reached: usage limit' -match $muse.limitDetector.pattern) 'the detector misses the pass script''s limit line'
    [IO.File]::WriteAllText($regPath, (([ordered]@{ schemaVersion = '1.0'; repos = @(); agents = @($claude); agentOrder = @('claude') }) | ConvertTo-Json -Depth 20))
    $res = Set-PqAgentOrder -Names @('meta', 'anthropic') -RegistryPath $regPath
    Check $res.ok "Set-PqAgentOrder failed: $($res.error) $($res.message)"
    $after = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($regPath))
    Check ((@($after.agentOrder) -join ',') -ceq 'muse,claude') "agentOrder is '$(@($after.agentOrder) -join ',')'"
    Write-Host ' PASS' -ForegroundColor Green

    Case 'the muse pass script answers 3 on a limit reason and keeps muse''s own code otherwise'
    $passScript = Join-Path $harness 'portfolio/muse-exec-pass.ps1'
    $stub = Join-Path $scratch 'muse-stub.ps1'
    foreach ($row in @(@{ reason = 'usage limit reached'; code = 3 }, @{ reason = 'tool crashed'; code = 1 })) {
        [IO.File]::WriteAllText($stub, @"
'{"payload_type":"run.output.delta","payload":{"text":"notes on the rate limit"}}'
'{"payload_type":"run.terminal.failed","payload":{"terminal":"failed","reason":"$($row.reason)"}}'
exit 1
"@)
        $out = @(& pwsh -NoProfile -File $passScript -Exe $stub -Prompt 'x') -join "`n"
        Check ($LASTEXITCODE -eq $row.code) "reason '$($row.reason)' exits $LASTEXITCODE, expected $($row.code): $out"
        Check (($out -match '\[muse\] LIMIT reached') -eq ($row.code -eq 3)) "limit line for '$($row.reason)': $out"
    }
    # A spent window of the usage event is a limit whatever the reason says, and names its reset to the hold reader.
    $resetAt = [DateTimeOffset]::UtcNow.AddHours(2).ToUnixTimeMilliseconds()
    [IO.File]::WriteAllText($stub, @"
'{"payload_type":"tool.result","payload":{"text":"{\"command\":\"git status\",\"exit_code\":1}","correlation_facts":{"tool_name":"powershell","outcome":"success"}}}'
'{"payload_type":"run.usage","payload":{"models":[],"allowance":{"window":{"used_percent":100,"resets_at_ms":$resetAt},"weekly":{"used_percent":3,"resets_at_ms":$resetAt}}}}'
'{"payload_type":"run.terminal.failed","payload":{"terminal":"failed","reason":"stream closed"}}'
exit 1
"@)
    $out = @(& pwsh -NoProfile -File $passScript -Exe $stub -Prompt 'x') -join "`n"
    Check ($LASTEXITCODE -eq 3) "a spent window exits $LASTEXITCODE`: $out"
    Check ($out -match '(?m)^\. powershell git status$' -and $out -match '(?m)^! exit code 1$') "tool lines: $out"
    $until = ConvertFrom-LimitRetryText $out
    Check ($null -ne $until -and [Math]::Abs($until - $resetAt / 1000) -le 60) "the hold reader reads '$until' from: $out"
    Write-Host ' PASS' -ForegroundColor Green

    Case 'the gemini-plan provider builds the OpenCode record, and its detector reads the texts that must hold it'
    foreach ($alias in 'gemini-plan', 'opencode') {
        $r = Resolve-PqProvider $alias
        Check ($null -ne $r -and $r.id -ceq 'gemini-plan') "alias '$alias' does not resolve to the gemini-plan provider"
    }
    $plan = (New-PqProviderRecord 'gemini-plan').record
    Check ($plan.name -ceq 'gemini-plan' -and $plan.maxParallel -eq 1 -and $plan.env.OPENCODE_DISABLE_AUTOUPDATE -ceq '1') "record is $($plan.name) x$($plan.maxParallel)"
    Check ((@($plan.argsTemplate) -join ' ') -ceq 'run --standalone --archived --auto --title pq-pass --model google-ai-plan/{model}#{effort} {prompt}') "argsTemplate is '$(@($plan.argsTemplate) -join ' ')'"
    Check ((Get-PqAgentRoute $plan 2).model -ceq 'gemini-4-hydrogen' -and (Get-PqAgentRoute $plan 7).model -ceq 'gemini-4-neon' -and (Get-PqAgentRoute $plan 9).model -ceq 'gemini-4-carbon') 'the grade routes moved'
    foreach ($held in "You've reached your monthly Google AI Ultra allowance in third-party apps. It resets in 5d 3h.",
        'Your Google AI Ultra sign-in expired. Run /connect to sign in with Google again.',
        'Sign in again to keep using your Google AI Ultra plan', "Your Google account doesn't have an eligible Google AI Ultra plan.",
        'Error: Model unavailable: google-ai-plan/gemini-4-neon') {
        Check ($held -match $plan.limitDetector.pattern) "the detector misses: $held"
    }
    Check (-not ('Google is limiting requests right now. Retrying shortly.' -match $plan.limitDetector.pattern)) 'a burst retry must not hold the provider'
    Check (-not ($plan.limitDetector.pattern -match $plan.limitDetector.pattern)) 'the detector matches its own source'
    $span = Get-PqSpanLimitTime -Text 'allowance in third-party apps. It resets in 5d 3h.' -Now ([DateTimeOffset]::Parse('2026-12-20T00:00:00Z'))
    Check ($null -ne $span -and $span.UtcDateTime.ToString('yyyy-MM-dd HH:mm') -ceq '2026-12-25 03:00') "reset read as '$span'"
    Write-Host ' PASS' -ForegroundColor Green

    Write-Host ''
    Write-Host "All $($script:case) test cases passed successfully." -ForegroundColor Green
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $origEnv
    if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}
