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
         default 0-100 routes (including `gemini-pro-orchestrator-neon` and `gemini-pro-orchestrator`), and `proven` detector.
      3. Set-PqAgentOrder on a registry that already holds `gemini` adds only `gemini-claude`, keeps the existing
         `gemini` record untouched (its custom routes included), keeps both together, and leaves a valid registry.
      4. A registry with only `gemini` still validates and the provider status row reads it.
      5. Audit cap: `Get-PqPickLaunch` and `Get-PqAgentPassArgs` cap `Implemented` and `BlockNeedUserTest` passes for
         `gemini` and `gemini-claude` at grade 40 (`gemini-4-neon-medium`, `claude-sonnet-5-5-medium`), while build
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
     11. Legacy registry (no `gradeScale`): `Read-PqRegistry` converts `routes[].max` (`max*10+9`, 9 as 100) and `escalateBy`
         (`*10`) in memory without mutating the document; `max 4` takes grade 45 and refuses 55; undeclared is 50 and no-routes
         ceiling is 100; registry writers never write converted values into a registry without `gradeScale`.
     12. `gradeScale: 100` registry: validates and loads 0-100 routes and `escalateBy` verbatim (grade 5 routes as 5, not 55),
         and registry writers preserve `gradeScale: 100`.
     13. Invalid `gradeScale` is refused with `GradeScaleInvalid`, and out-of-range `routes[].max` / `escalateBy` are refused
         on both legacy and `gradeScale: 100` registries.
     14. `Set-PqAgentSettings` with `gradeScale: 100` on a legacy registry converts the document first: a converted route row
         keeps its other keys, a record the settings do not name is converted too, and a second apply writes nothing.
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
. (Join-Path $pqLib 'stop.ps1')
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
        Check ($built[$n].halt -ceq 'sessionInterrupt') "$n halt is '$($built[$n].halt)'"
        $wantProfile = if ($n -ceq 'gemini-claude') { 'gemini-claude-pq' } else { 'gemini-pq' }
        Check ($null -ne $built[$n].sessionHost -and $built[$n].sessionHost.enabled -eq $false -and $built[$n].sessionHost.profile -ceq $wantProfile -and $built[$n].sessionHost.graceSeconds -eq 60) "$n sessionHost default metadata mismatch"
    }
    Check ((Get-PqAgentRoute $built['gemini'] 5).model -ceq 'gemini-helium-medium') 'grade 5 should route to helium-medium'
    Check ((Get-PqAgentRoute $built['gemini'] 25).model -ceq 'gemini-helium-high') 'grade 25 should route to helium-high'
    Check ((Get-PqAgentRoute $built['gemini'] 45).model -ceq 'gemini-4-neon-medium') 'grade 45 should route to neon-medium'
    Check ((Get-PqAgentRoute $built['gemini'] 55).model -ceq 'gemini-4-neon-high') 'grade 55 should route to neon-high'
    Check ((Get-PqAgentRoute $built['gemini'] 85).model -ceq 'gemini-pro-orchestrator-neon') 'grade 85 should route to orchestrator-neon'
    Check ((Get-PqAgentRoute $built['gemini'] 100).model -ceq 'gemini-pro-orchestrator') 'grade 100 should route to orchestrator-carbon'
    Check ((Get-PqAgentRoute $built['gemini-claude'] 100).model -ceq 'claude-opus-5-5-high') 'gemini-claude grade 100 should route to opus-high'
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
    $pickClaudeOrder = Select-PqAgent -Registry $regAudit -RepoPath $scratch -Level 'medium' -Score 55
    Check ($pickClaudeOrder.agent -ceq 'gemini-claude') "expected gemini-claude first for grade 55, got '$($pickClaudeOrder.agent)'"
    $pick9 = @{ agent = 'gemini'; record = $built['gemini']; route = (Get-PqAgentRoute $built['gemini'] 100); score = 100; template = $null }
    Check ((Get-PqPickLaunch $pick9 'Approved').model -ceq 'gemini-pro-orchestrator') 'Approved should keep orchestrator'
    foreach ($auditStatus in @('Implemented', 'BlockNeedUserTest')) {
        $launch = Get-PqPickLaunch $pick9 $auditStatus
        Check ($launch.model -ceq 'gemini-4-neon-medium') "$auditStatus gemini capped to '$($launch.model)'"
        $passArgs = Get-PqAgentPassArgs $pick9 $auditStatus
        Check ($passArgs[$passArgs.IndexOf('-Model') + 1] -ceq 'gemini-4-neon-medium') "$auditStatus passArgs -Model is not capped"
    }
    $pick2 = @{ agent = 'gemini'; record = $built['gemini']; route = (Get-PqAgentRoute $built['gemini'] 25); score = 25; template = $null }
    Check ((Get-PqPickLaunch $pick2 'Implemented').model -ceq 'gemini-helium-high') 'grade 25 audit should stay helium-high'
    $pickClaude9 = @{ agent = 'gemini-claude'; record = $built['gemini-claude']; route = (Get-PqAgentRoute $built['gemini-claude'] 100); score = 100; template = $null }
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
    Check ((Get-PqAgentCeiling $muse) -eq 59) "ceiling is $(Get-PqAgentCeiling $muse)"
    Check ('[muse] LIMIT reached: usage limit' -match $muse.limitDetector.pattern) 'the detector misses the pass script''s limit line'
    Check ($null -ne $muse.sessionHost -and $muse.sessionHost.enabled -eq $false -and -not [string]::IsNullOrWhiteSpace([string]$muse.sessionHost.reason) -and $null -eq $muse.sessionHost.PSObject.Properties['profile']) 'muse direct-only sessionHost reason missing'
    $museChk = Test-PqRegistry -Registry ([pscustomobject][ordered]@{ schemaVersion = '1.0'; gradeScale = 100; repos = @(); agents = @($muse); agentOrder = @('muse') })
    Check $museChk.ok "muse direct-only record failed registry validation: $(@($museChk.errors | ForEach-Object { $_.message }) -join '; ')"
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
    Check ((Get-PqAgentRoute $plan 25).model -ceq 'gemini-4-hydrogen' -and (Get-PqAgentRoute $plan 75).model -ceq 'gemini-4-neon' -and (Get-PqAgentRoute $plan 100).model -ceq 'gemini-4-carbon') 'the grade routes moved'
    foreach ($held in "You've reached your monthly Google AI Ultra allowance in third-party apps. It resets in 5d 3h.",
        'Your Google AI Ultra sign-in expired. Run /connect to sign in with Google again.',
        'Sign in again to keep using your Google AI Ultra plan', "Your Google account doesn't have an eligible Google AI Ultra plan.",
        'Error: Model unavailable: google-ai-plan/gemini-4-neon') {
        Check ($held -match $plan.limitDetector.pattern) "the detector misses: $held"
    }
    Check (-not ('Google is limiting requests right now. Retrying shortly.' -match $plan.limitDetector.pattern)) 'a burst retry must not hold the provider'
    Check (-not ($plan.limitDetector.pattern -match $plan.limitDetector.pattern)) 'the detector matches its own source'
    Check ($null -ne $plan.sessionHost -and $plan.sessionHost.enabled -eq $false -and -not [string]::IsNullOrWhiteSpace([string]$plan.sessionHost.reason) -and $null -eq $plan.sessionHost.PSObject.Properties['profile']) 'gemini-plan direct-only sessionHost reason missing'
    $mistral = (New-PqProviderRecord 'mistral').record
    Check ($mistral.halt -ceq 'sessionInterrupt' -and $null -ne $mistral.sessionHost -and $mistral.sessionHost.enabled -eq $false -and $mistral.sessionHost.profile -ceq 'mistral-pq' -and $mistral.sessionHost.graceSeconds -eq 60) 'mistral sessionHost default metadata mismatch'
    Check ('[vibe] LIMIT reached: 402' -match $mistral.limitDetector.pattern -and 'billing_vibe_budget_exhausted' -match $mistral.limitDetector.pattern) 'mistral detector missed ACP billing or [vibe] LIMIT reached text'
    $acpRegChk = Test-PqRegistry -Registry ([pscustomobject][ordered]@{ schemaVersion = '1.0'; gradeScale = 100; repos = @(); agents = @($plan, $mistral); agentOrder = @('gemini-plan', 'mistral') })
    Check $acpRegChk.ok "gemini-plan/mistral records failed registry validation: $(@($acpRegChk.errors | ForEach-Object { $_.message }) -join '; ')"
    $span = Get-PqSpanLimitTime -Text 'allowance in third-party apps. It resets in 5d 3h.' -Now ([DateTimeOffset]::Parse('2026-12-20T00:00:00Z'))
    Check ($null -ne $span -and $span.UtcDateTime.ToString('yyyy-MM-dd HH:mm') -ceq '2026-12-25 03:00') "reset read as '$span'"
    Write-Host ' PASS' -ForegroundColor Green

    Case 'the local provider builds a one-pass record for light grades, and a stopped server holds it'
    $local = (New-PqProviderRecord 'local').record
    Check ((Resolve-PqProvider 'llama').id -ceq 'local' -and $local.name -ceq 'local' -and $local.maxParallel -eq 1) "record is $($local.name) x$($local.maxParallel)"
    Check ((Get-PqAgentRoute $local 10).model -ceq 'qwen4' -and (Get-PqAgentRoute $local 24).model -ceq 'muse-glimmer' -and (Get-PqAgentCeiling $local) -eq 24) 'the grade routes moved'
    Check ('API Error: Connection refused (ECONNREFUSED)' -match $local.limitDetector.pattern -and -not ($local.limitDetector.pattern -match $local.limitDetector.pattern)) 'the detector misses a stopped server or matches its own source'
    $localChk = Test-PqRegistry -Registry ([pscustomobject][ordered]@{ schemaVersion = '1.0'; gradeScale = 100; repos = @(); agents = @($local); agentOrder = @('local') })
    Check $localChk.ok "local record failed registry validation: $(@($localChk.errors | ForEach-Object { $_.message }) -join '; ')"
    Write-Host ' PASS' -ForegroundColor Green

    Case 'legacy registry converts max and escalateBy in memory, takes grade 45, refuses 55, and writers never write converted values'
    $legacyRegPath = Join-Path $scratch 'legacy-repos.json'
    $legacyRepoDir = Join-Path $scratch 'repo-legacy'
    $null = [IO.Directory]::CreateDirectory($legacyRepoDir)
    $legacyDoc = [ordered]@{
        schemaVersion = '1.0'
        escalateBy = 2
        agents = @(
            [ordered]@{
                name = 'zai'; command = 'claude'; model = 'glm'; effort = 'high'; maxParallel = 2
                routes = @([ordered]@{ max = 4; effort = 'medium' })
            }
            [ordered]@{
                name = 'claude'; command = 'claude'; maxParallel = 5
                modelByComplexity = [ordered]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' }
                routes = @([ordered]@{ max = 5; model = 'sonnet' }, [ordered]@{ max = 9; model = 'opus' })
            }
        )
        agentOrder = @('zai')
        repos = @([ordered]@{ key = 'demo'; path = $legacyRepoDir; enabled = $true })
    }
    [IO.File]::WriteAllText($legacyRegPath, ($legacyDoc | ConvertTo-Json -Depth 12))
    $loaded = Read-PqRegistry -Path $legacyRegPath
    Check $loaded.ok "legacy registry failed to load: $(@($loaded.errors | ForEach-Object { $_.name + ': ' + $_.message }) -join '; ')"
    $zaiLoaded = @($loaded.registry.agents | Where-Object { $_.name -ceq 'zai' })[0]
    $claudeLoaded = @($loaded.registry.agents | Where-Object { $_.name -ceq 'claude' })[0]
    Check ($zaiLoaded.routes[0].max -eq 49) "legacy max 4 should convert to 49, got $($zaiLoaded.routes[0].max)"
    Check ($claudeLoaded.routes[0].max -eq 59 -and $claudeLoaded.routes[1].max -eq 100) "legacy max 5/9 should convert to 59/100, got $($claudeLoaded.routes[0].max)/$($claudeLoaded.routes[1].max)"
    Check ($loaded.registry.escalateBy -eq 20) "legacy escalateBy 2 should convert to 20, got $($loaded.registry.escalateBy)"
    $zaiRaw = @($loaded.document.agents | Where-Object { $_.name -ceq 'zai' })[0]
    Check ($zaiRaw.routes[0].max -eq 4 -and $loaded.document.escalateBy -eq 2) 'Read-PqRegistry mutated raw document'
    $pick45 = Select-PqAgent -Registry $loaded.registry -RepoPath $scratch -Level 'medium' -Grade 45
    Check ($pick45.agent -ceq 'zai' -and $pick45.route.max -eq 49) "legacy max 4 should take grade 45, got agent='$($pick45.agent)'"
    $pick55 = Select-PqAgent -Registry $loaded.registry -RepoPath $scratch -Level 'medium' -Grade 55
    Check ($null -eq $pick55.agent -and (@($pick55.fallbacks | Where-Object { $_.why -ceq 'aboveCeiling' }).Count -eq 1)) "legacy max 4 should refuse grade 55 with aboveCeiling, got agent='$($pick55.agent)'"
    Check ((Get-PqSelectScore -1 '') -eq 50) "undeclared ticket should select at 50, got $(Get-PqSelectScore -1 '')"
    $noRoutes = [pscustomobject]@{ name = 'claude'; command = 'claude'; maxParallel = 5 }
    Check ((Get-PqAgentCeiling $noRoutes) -eq 100 -and (Get-PqAgentRoute $noRoutes 100).ok) 'agent without routes should have ceiling 100'
    $holdRes = Set-PqRepoHold -Key 'demo' -Hold $true -RegistryPath $legacyRegPath
    Check ($holdRes.ok -and $holdRes.changed) "Set-PqRepoHold failed: $($holdRes.error) $($holdRes.message)"
    $diskAfterHold = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($legacyRegPath))
    $zaiDisk = @($diskAfterHold.agents | Where-Object { $_.name -ceq 'zai' })[0]
    Check (-not (Test-PqHasKey $diskAfterHold 'gradeScale')) 'writer added gradeScale to legacy registry'
    Check ($zaiDisk.routes[0].max -eq 4 -and $diskAfterHold.escalateBy -eq 2) "writer wrote converted values into legacy registry: max=$($zaiDisk.routes[0].max) escalateBy=$($diskAfterHold.escalateBy)"
    Write-Host ' PASS' -ForegroundColor Green

    Case 'gradeScale 100 registry loads verbatim, routes single-digit grade 5 without scaling, and writers keep gradeScale'
    $g100Path = Join-Path $scratch 'g100-repos.json'
    $g100Doc = [ordered]@{
        schemaVersion = '1.0'
        gradeScale = 100
        escalateBy = 20
        agents = @(
            [ordered]@{
                name = 'claude'; command = 'claude'; maxParallel = 5
                modelByComplexity = [ordered]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' }
                routes = @(
                    [ordered]@{ max = 19; model = 'haiku' }
                    [ordered]@{ max = 45; model = 'sonnet'; effort = 'medium' }
                    [ordered]@{ max = 100; model = 'opus'; effort = 'high' }
                )
            }
        )
        agentOrder = @('claude')
        repos = @([ordered]@{ key = 'demo'; path = $legacyRepoDir; enabled = $true })
    }
    [IO.File]::WriteAllText($g100Path, ($g100Doc | ConvertTo-Json -Depth 12))
    $r100 = Read-PqRegistry -Path $g100Path
    Check $r100.ok "gradeScale 100 registry failed to load: $(@($r100.errors | ForEach-Object { $_.name + ': ' + $_.message }) -join '; ')"
    $cl100 = @($r100.registry.agents | Where-Object { $_.name -ceq 'claude' })[0]
    Check ($cl100.routes[0].max -eq 19 -and $cl100.routes[1].max -eq 45 -and $cl100.routes[2].max -eq 100 -and $r100.registry.escalateBy -eq 20) 'gradeScale 100 values changed on load'
    $p5 = Select-PqAgent -Registry $r100.registry -RepoPath $scratch -Level 'light' -Grade 5
    Check ($p5.agent -ceq 'claude' -and $p5.route.model -ceq 'haiku') "grade 5 should route to haiku (<=19), got '$($p5.route.model)'"
    $p45 = Select-PqAgent -Registry $r100.registry -RepoPath $scratch -Level 'medium' -Grade 45
    Check ($p45.agent -ceq 'claude' -and $p45.route.model -ceq 'sonnet') "grade 45 should route to sonnet (<=45), got '$($p45.route.model)'"
    $p55 = Select-PqAgent -Registry $r100.registry -RepoPath $scratch -Level 'medium' -Grade 55
    Check ($p55.agent -ceq 'claude' -and $p55.route.model -ceq 'opus') "grade 55 should route to opus (<=100), got '$($p55.route.model)'"
    $ord100 = Set-PqAgentOrder -Names @('meta', 'anthropic') -RegistryPath $g100Path
    Check $ord100.ok "Set-PqAgentOrder on gradeScale 100 failed: $($ord100.error) $($ord100.message)"
    $disk100 = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($g100Path))
    $muse100 = @($disk100.agents | Where-Object { $_.name -ceq 'muse' })[0]
    Check ($disk100.gradeScale -eq 100) "gradeScale 100 was lost on write: $($disk100.gradeScale)"
    Check ($muse100.routes[1].max -eq 59) "added muse record in gradeScale 100 registry should have max 59, got $($muse100.routes[1].max)"
    Write-Host ' PASS' -ForegroundColor Green

    Case 'invalid gradeScale is refused with GradeScaleInvalid and out-of-range values are refused on both scales'
    foreach ($badScale in @(10, 9, 0, -100, '100', $true)) {
        $badDoc = [pscustomobject][ordered]@{ schemaVersion = '1.0'; gradeScale = $badScale; repos = @() }
        $chk = Test-PqRegistry -Registry $badDoc
        Check (-not $chk.ok -and (@($chk.errors | Where-Object { $_.name -ceq 'GradeScaleInvalid' }).Count -eq 1)) "gradeScale '$badScale' should fail with GradeScaleInvalid"
    }
    $legacyOverflow = [pscustomobject][ordered]@{
        schemaVersion = '1.0'; escalateBy = 10; repos = @()
        agents = @([pscustomobject][ordered]@{ name = 'zai'; command = 'claude'; model = 'glm'; effort = 'high'; routes = @([pscustomobject]@{ max = 10 }) })
    }
    $chkLegacy = Test-PqRegistry -Registry $legacyOverflow
    Check (-not $chkLegacy.ok -and (@($chkLegacy.errors | Where-Object { $_.name -ceq 'AgentRoutesInvalid' }).Count -ge 1) -and (@($chkLegacy.errors | Where-Object { $_.name -ceq 'EscalateByRange' }).Count -ge 1)) 'legacy registry must refuse max 10 and escalateBy 10'
    $g100Overflow = [pscustomobject][ordered]@{
        schemaVersion = '1.0'; gradeScale = 100; escalateBy = 101; repos = @()
        agents = @([pscustomobject][ordered]@{ name = 'zai'; command = 'claude'; model = 'glm'; effort = 'high'; routes = @([pscustomobject]@{ max = 101 }) })
    }
    $chk100 = Test-PqRegistry -Registry $g100Overflow
    Check (-not $chk100.ok -and (@($chk100.errors | Where-Object { $_.name -ceq 'AgentRoutesInvalid' }).Count -ge 1) -and (@($chk100.errors | Where-Object { $_.name -ceq 'EscalateByRange' }).Count -ge 1)) 'gradeScale 100 registry must refuse max 101 and escalateBy 101'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'settings that set gradeScale 100 move a legacy registry to the new scale first: converted rows keep their other keys'
    $movePath = Join-Path $scratch 'move-repos.json'
    $moveDoc = [ordered]@{
        schemaVersion = '1.0'
        escalateBy = 2
        agents = @(
            [ordered]@{ name = 'zai'; command = 'claude'; model = 'glm'; effort = 'high'; maxParallel = 2
                routes = @([ordered]@{ max = 4; effort = 'medium'; note = 'keep me' }) }
            [ordered]@{ name = 'claude'; command = 'claude'; maxParallel = 5
                modelByComplexity = [ordered]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' }
                routes = @([ordered]@{ max = 9; model = 'opus' }) }
        )
        agentOrder = @('zai', 'claude')
        repos = @([ordered]@{ key = 'demo'; path = $legacyRepoDir; enabled = $true })
    }
    [IO.File]::WriteAllText($movePath, ($moveDoc | ConvertTo-Json -Depth 12))
    # The shape the Routes dialog sends: the values it showed (converted), for the one agent it lists here.
    $edit = '{"gradeScale":100,"routes":{"zai":[{"max":49,"effort":"medium"}]},"escalateBy":20}' | ConvertFrom-Json
    $moved = Set-PqAgentSettings -Settings $edit -RegistryPath $movePath
    Check ($moved.ok -and $moved.changed) "Set-PqAgentSettings failed: $($moved.error) $($moved.message)"
    $disk = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($movePath))
    $zaiMoved = @($disk.agents | Where-Object { $_.name -ceq 'zai' })[0]
    $claudeMoved = @($disk.agents | Where-Object { $_.name -ceq 'claude' })[0]
    Check ($disk.gradeScale -eq 100 -and $disk.escalateBy -eq 20) "gradeScale/escalateBy: $($disk.gradeScale)/$($disk.escalateBy)"
    Check ($zaiMoved.routes[0].max -eq 49 -and $zaiMoved.routes[0].note -ceq 'keep me') "the converted row lost its other keys: $($zaiMoved.routes[0] | ConvertTo-Json -Compress)"
    Check ($claudeMoved.routes[0].max -eq 100) "a record the settings do not name must be converted too, got max $($claudeMoved.routes[0].max)"
    $again = Set-PqAgentSettings -Settings $edit -RegistryPath $movePath
    Check ($again.ok -and -not $again.changed) 'the same settings on a gradeScale 100 registry must write nothing'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'Get-PqProviderStatus emits per-pool hold/resetSource metadata and cached Claude weekly reading without probing'
    $runDir = Join-Path $scratch 'run'
    $holdsDir = Join-Path $scratch 'holds'
    $null = [IO.Directory]::CreateDirectory($runDir)
    $null = [IO.Directory]::CreateDirectory($holdsDir)
    $futureUntil = [DateTimeOffset]::UtcNow.AddHours(4).ToString('o')
    $holdJson = @{ agent = 'gemini-claude'; until = $futureUntil; source = 'log'; detector = 'proven'; resetSource = 'log'; writtenAt = [DateTimeOffset]::UtcNow.ToString('o'); pass = 'R1.1' } | ConvertTo-Json -Compress
    [IO.File]::WriteAllText((Join-Path $holdsDir 'gemini-claude.json'), $holdJson)
    $readUnix = [DateTimeOffset]::UtcNow.AddMinutes(-3).ToUnixTimeSeconds()
    $resetUnix = [DateTimeOffset]::UtcNow.AddDays(3).ToUnixTimeSeconds()
    $weeklyJson = @{ ok = $true; why = ''; readAtUnix = $readUnix; used = 61.5; resetsAtUnix = $resetUnix } | ConvertTo-Json -Compress
    [IO.File]::WriteAllText((Join-Path $runDir 'claude-weekly.json'), $weeklyJson)
    $script:probeCalls = 0
    $origOverride = $script:PqClaudeWeeklyProbeOverride
    $script:PqClaudeWeeklyProbeOverride = { $script:probeCalls++; return @{ ok = $false; used = $null; resetsAt = $null; why = 'mustNotProbe' } }
    try {
        $multiReg = [pscustomobject]@{
            repos = @()
            agents = @($claude, $built['gemini-claude'], $built['gemini'])
            agentOrder = @('gemini-claude', 'gemini', 'claude')
        }
        $rows = @(Get-PqProviderStatus -Registry $multiReg)
        $gRow = @($rows | Where-Object { $_.id -ceq 'gemini' })[0]
        Check (-not $gRow.held) 'gemini provider must remain unheld while only gemini-claude is held'
        Check (@($gRow.pools).Count -eq 2) "expected 2 pools for gemini, got $(@($gRow.pools).Count)"
        $gcPool = @($gRow.pools | Where-Object { $_.agent -ceq 'gemini-claude' })[0]
        $gemPool = @($gRow.pools | Where-Object { $_.agent -ceq 'gemini' })[0]
        Check ($gcPool.held -and $gcPool.resetSource -ceq 'log' -and $null -ne $gcPool.holdUntil -and $gcPool.holdPass -ceq 'R1.1') 'gemini-claude pool hold metadata missing'
        Check (-not $gemPool.held -and $gemPool.orderPosition -eq 2) "gemini pool should be ready at position 2 (held=$($gemPool.held), pos=$($gemPool.orderPosition))"
        $aRow = @($rows | Where-Object { $_.id -ceq 'anthropic' })[0]
        Check ($script:probeCalls -eq 0) "expected 0 probes when weeklyReservePercent is off, got $($script:probeCalls)"
        Check ($aRow.reserve.used -eq 61.5 -and $null -ne $aRow.reserve.readAt -and -not $aRow.reserve.blocked) "expected cached 61.5% weekly reading with readAt and blocked=false (used=$($aRow.reserve.used), readAt=$($aRow.reserve.readAt))"
    }
    finally {
        $script:PqClaudeWeeklyProbeOverride = $origOverride
    }
    Write-Host ' PASS' -ForegroundColor Green

    Case 'the openai codex shipped record carries default-off sessionHost metadata and sessionInterrupt halt'
    $codexBuilt = New-PqProviderRecord 'openai'
    Check $codexBuilt.ok "no record for openai: $($codexBuilt.why)"
    $codexRec = $codexBuilt.record
    Check ($codexRec.halt -ceq 'sessionInterrupt') "codex halt is '$($codexRec.halt)'"
    Check ($null -ne $codexRec.sessionHost -and $codexRec.sessionHost.enabled -eq $false -and $codexRec.sessionHost.profile -ceq 'codex-pq' -and $codexRec.sessionHost.graceSeconds -eq 60) 'codex sessionHost default metadata mismatch'
    $codexReg = [pscustomobject][ordered]@{ schemaVersion = '1.0'; gradeScale = 100; repos = @(); agents = @($codexRec); agentOrder = @('codex') }
    $codexChk = Test-PqRegistry -Registry $codexReg
    Check $codexChk.ok "codex default record failed registry validation: $(@($codexChk.errors | ForEach-Object { $_.message }) -join '; ')"
    Check (-not (Test-PqAgentSessionInterrupt -AgentRecord $codexRec)) 'disabled codex sessionHost must not report sessionInterrupt active'
    $codexOn = ($codexRec | ConvertTo-Json -Depth 8 | ConvertFrom-Json)
    $codexOn.sessionHost.enabled = $true
    Check (Test-PqAgentSessionInterrupt -AgentRecord $codexOn) 'enabled codex sessionHost must report sessionInterrupt active'
    $codexPick = @{ agent = 'codex'; record = $codexRec; route = (Get-PqAgentRoute $codexRec 50); score = 50; template = $null }
    $codexPassArgs = Get-PqAgentPassArgs $codexPick 'Approved'
    $agentJsonIdx = $codexPassArgs.IndexOf('-AgentJson')
    Check ($agentJsonIdx -ge 0) 'codex pass args missing -AgentJson'
    $forwarded = ConvertFrom-Json -InputObject $codexPassArgs[$agentJsonIdx + 1]
    Check ($null -ne $forwarded.sessionHost -and $forwarded.sessionHost.profile -ceq 'codex-pq' -and $forwarded.sessionHost.enabled -eq $false -and $forwarded.sessionHost.graceSeconds -eq 60) 'Get-PqAgentPassArgs dropped codex sessionHost'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'the claude, claude-api, and zai shipped records carry default-off sessionHost metadata, sessionInterrupt halt, and forwarding'
    $cfSpecs = @(
        @{ id = 'anthropic'; name = 'claude'; profile = 'claude-pq'; isClaude = $true }
        @{ id = 'anthropic-api'; name = 'claude-api'; profile = 'claude-api-pq'; isClaude = $false }
        @{ id = 'zai'; name = 'zai'; profile = 'zai-pq'; isClaude = $false }
    )
    $cfRecs = @()
    foreach ($sp in $cfSpecs) {
        $builtCf = New-PqProviderRecord $sp.id
        Check $builtCf.ok "no record for $($sp.id): $($builtCf.why)"
        $recCf = $builtCf.record
        Check ($recCf.name -ceq $sp.name) "expected name $($sp.name), got $($recCf.name)"
        Check ($recCf.halt -ceq 'sessionInterrupt') "$($sp.name) halt is '$($recCf.halt)'"
        Check ($null -ne $recCf.sessionHost -and $recCf.sessionHost.enabled -eq $false -and $recCf.sessionHost.profile -ceq $sp.profile -and $recCf.sessionHost.graceSeconds -eq 60) "$($sp.name) sessionHost default metadata mismatch"
        Check (-not (Test-PqAgentSessionInterrupt -AgentRecord $recCf)) "disabled $($sp.name) sessionHost must not report sessionInterrupt active"
        $recOn = ($recCf | ConvertTo-Json -Depth 8 | ConvertFrom-Json)
        $recOn.sessionHost.enabled = $true
        Check (Test-PqAgentSessionInterrupt -AgentRecord $recOn) "enabled $($sp.name) sessionHost must report sessionInterrupt active"
        $pickCf = @{ agent = $sp.name; record = $recCf; route = (Get-PqAgentRoute $recCf 50); score = 50; template = $null }
        $passArgsCf = if ($sp.isClaude) { @(Get-PqClaudePassArgs $pickCf 'Approved') } else { @(Get-PqAgentPassArgs $pickCf 'Approved') }
        $ajIdx = $passArgsCf.IndexOf('-AgentJson')
        Check ($ajIdx -ge 0) "$($sp.name) pass args missing -AgentJson"
        $fwdCf = ConvertFrom-Json -InputObject $passArgsCf[$ajIdx + 1]
        Check ($null -ne $fwdCf.sessionHost -and $fwdCf.sessionHost.profile -ceq $sp.profile -and $fwdCf.sessionHost.enabled -eq $false -and $fwdCf.sessionHost.graceSeconds -eq 60) "$($sp.name) pass args dropped sessionHost"
        if ($sp.name -ceq 'zai') {
            Check ($fwdCf.limitResetOffset -ceq '+08:00') "zai pass args dropped limitResetOffset (got '$($fwdCf.limitResetOffset)')"
            Check ($fwdCf.env.ANTHROPIC_AUTH_TOKEN -ceq '%ZAI_API_KEY%') 'zai pass args lost %ZAI_API_KEY% placeholder'
        }
        if ($sp.name -ceq 'claude-api') {
            Check ($fwdCf.env.ANTHROPIC_API_KEY -ceq '%ANTHROPIC_CREDITS_API_KEY%') 'claude-api pass args lost %ANTHROPIC_CREDITS_API_KEY% placeholder'
        }
        $cfRecs += $recCf
    }
    $cfReg = [pscustomobject][ordered]@{ schemaVersion = '1.0'; gradeScale = 100; repos = @(); agents = $cfRecs; agentOrder = @('claude', 'claude-api', 'zai') }
    $cfChk = Test-PqRegistry -Registry $cfReg
    Check $cfChk.ok "claude-family default records failed registry validation: $(@($cfChk.errors | ForEach-Object { $_.message }) -join '; ')"
    Write-Host ' PASS' -ForegroundColor Green

    Write-Host ''
    Write-Host "All $($script:case) test cases passed successfully." -ForegroundColor Green
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $origEnv
    if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}
