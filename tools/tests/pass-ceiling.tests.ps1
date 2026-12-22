#requires -Version 7.0
<#
    Fast cases of the pass ceiling (TASK-FLOW 0.56 section 32, HARNESS-PROFILE 0.26 rule 17). Pure functions of
    batch/_context-handoff.ps1, the profile reader against scratch profile files, Resolve-RunOutcome lifted out of the
    runner, and the runner read as text. No runner, no child process. Cases: thresholds; the ceiling by level; the
    chain's cumulative spend and the CLI budget left; the CLI's budget stop; profile defaults, overrides and refusals;
    outcome precedence; the runner's wiring (no marker at the ceiling, ceiling-hit, no relaunch, cap 2, 15 s probe,
    --max-budget-usd, the drop). Exit 0 on success, 1 on a failed assertion.
#>
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '../harness/batch/_context-handoff.ps1')
. (Join-Path $PSScriptRoot '../harness/_profile.ps1')

function Assert-Equal($Actual, $Expected, [string] $Case) {
    if ($Actual -cne $Expected) { throw "$Case expected [$Expected], got [$Actual]" }
    Write-Host "PASS $Case"
}

# --- thresholds -------------------------------------------------------------------------------------------------
$ceiling = @{ minutes = 45; usd = 15 }
Assert-Equal (Test-PassCeiling 44 14.99 $ceiling) $null 'below both ceilings'
Assert-Equal (Test-PassCeiling 45 $null $ceiling) 'minutes' 'elapsed ceiling with unknown cost'
Assert-Equal (Test-PassCeiling 44 $null $ceiling) $null 'unknown cost cannot reach the cost ceiling'
Assert-Equal (Test-PassCeiling 44 15 $ceiling) 'usd' 'exact cost ceiling'
Assert-Equal (Test-PassCeiling 46 16 $ceiling) 'minutes' 'both ceilings reached'
Assert-Equal (Test-PassCeiling 200 200 @{ minutes = 0; usd = $null }) $null 'individual ceilings disabled'
Assert-Equal (Test-PassCeiling 200 200 0) $null 'whole ceiling disabled by zero'
Assert-Equal (Test-PassCeiling 200 200 $null) $null 'whole ceiling disabled by null'

# --- the ceiling by level ---------------------------------------------------------------------------------------
$byLevel = [pscustomobject]@{ minutes = 45; usd = [pscustomobject]@{ light = 10; medium = 10; hard = 15 } }
Assert-Equal (Resolve-PassCeiling $byLevel 'light').usd 10.0 'light takes its own usd'
Assert-Equal (Resolve-PassCeiling $byLevel 'medium').usd 10.0 'medium takes its own usd'
Assert-Equal (Resolve-PassCeiling $byLevel 'hard').usd 15.0 'hard takes its own usd'
Assert-Equal (Resolve-PassCeiling $byLevel '').usd 15.0 'a ticket with no level takes hard'
Assert-Equal (Resolve-PassCeiling $byLevel 'weird').usd 15.0 'an unknown level takes hard'
Assert-Equal (Resolve-PassCeiling $byLevel 'light').minutes 45.0 'minutes is one number for every level'
Assert-Equal (Resolve-PassCeiling @{ minutes = 45; usd = 12 } 'light').usd 12.0 'one usd number applies to every level'
Assert-Equal (Resolve-PassCeiling @{ minutes = 45; usd = @{ light = $null; hard = 15 } } 'light').usd $null 'a null level turns its cost ceiling off'
Assert-Equal (Resolve-PassCeiling @{ minutes = 0; usd = 0 } 'hard').minutes $null 'zero minutes is off'
Assert-Equal (Resolve-PassCeiling 0 'hard') $null 'a zero object is off'
Assert-Equal (Resolve-PassCeiling $null 'hard') $null 'a null object is off'
Assert-Equal (Test-PassCeiling 30 10 (Resolve-PassCeiling $byLevel 'medium')) 'usd' 'a resolved medium ceiling stops at USD 10'
Assert-Equal (Test-PassCeiling 30 10 (Resolve-PassCeiling $byLevel 'hard')) $null 'a resolved hard ceiling goes on at USD 10'

# --- the chain and the CLI budget ------------------------------------------------------------------------------
$first = Get-PassCeilingSpend $null 10 $null
Assert-Equal $first.minutes 10.0 'the first launch adds its minutes'
Assert-Equal $first.usd $null 'no known cost stays unknown'
$second = Get-PassCeilingSpend ([pscustomobject]@{ minutes = 20; usd = 3.5 }) 5 1.5
Assert-Equal $second.minutes 25.0 'minutes add up over the chain'
Assert-Equal $second.usd 5.0 'known costs add up over the chain'
Assert-Equal (Get-PassCeilingSpend ([pscustomobject]@{ minutes = 20; usd = 3.5 }) 5 $null).usd 3.5 'an unknown launch cost adds nothing'
Assert-Equal (Get-PassCeilingSpend ([pscustomobject]@{ minutes = 20; usd = $null }) 5 2).usd 2.0 'a known cost after an unknown one is a lower bound'
Assert-Equal (Test-PassCeiling $second.minutes $second.usd ([pscustomobject]@{ minutes = 25; usd = $null })) 'minutes' 'the chain reaches the minutes ceiling together'
$resolvedHard = Resolve-PassCeiling $byLevel 'hard'
Assert-Equal (Get-PassCeilingBudget $resolvedHard $null) 15.0 'a fresh chain gets the whole cost ceiling'
Assert-Equal (Get-PassCeilingBudget $resolvedHard ([pscustomobject]@{ minutes = 20; usd = 3.5 })) 11.5 'a relaunch gets what is left'
Assert-Equal (Get-PassCeilingBudget $resolvedHard ([pscustomobject]@{ minutes = 20; usd = 15.2 })) 0.01 'a chain at its line still passes a valid budget'
Assert-Equal (Get-PassCeilingBudget ([pscustomobject]@{ minutes = 45; usd = $null }) $null) $null 'no cost ceiling, no budget'

# --- the CLI's budget stop -------------------------------------------------------------------------------------
Assert-Equal (Test-BudgetStop 11.5 1 "working`nError: Exceeded USD budget (11.5)`n" $null) $true 'the CLI text message'
Assert-Equal (Test-BudgetStop 11.5 1 '{"type":"result","subtype":"error_max_budget_usd","errors":["Reached maximum budget ($11.5)"]}' $null) $true 'the CLI JSON message'
Assert-Equal (Test-BudgetStop 11.5 0 "Error: Exceeded USD budget (11.5)" $null) $false 'a clean exit is no budget stop'
Assert-Equal (Test-BudgetStop $null 1 "Error: Exceeded USD budget (11.5)" $null) $false 'no budget given, no budget stop'
Assert-Equal (Test-BudgetStop 11.5 1 '' 11.6) $true 'a measured cost at the budget'
Assert-Equal (Test-BudgetStop 11.5 1 '' 3) $false 'a failed child under its budget'
$early = "Error: Exceeded USD budget (1)`n" + ((1..50 | ForEach-Object { "line $_" }) -join "`n")
Assert-Equal (Test-BudgetStop 11.5 1 $early $null) $false 'the words far above the tail are no budget stop'

# --- profile defaults, overrides and refusals ------------------------------------------------------------------
$scratch = Join-Path (Get-SzaPath 'tempDir') ('pass-ceiling-tests-' + [guid]::NewGuid())
$prior = $env:SZA_PROFILE_PATH
try {
    $env:SZA_PROFILE_PATH = $scratch
    foreach ($case in @(
        @{ json = '{}'; minutes = 45; light = 10; medium = 10; hard = 15 },
        @{ json = '{"runner":{"passCeiling":{"minutes":2.5}}}'; minutes = 2.5; light = 10; medium = 10; hard = 15 },
        @{ json = '{"runner":{"passCeiling":{"usd":{"hard":20}}}}'; minutes = 45; light = 10; medium = 10; hard = 20 },
        @{ json = '{"runner":{"passCeiling":{"usd":12}}}'; minutes = 45; usd = 12 },
        @{ json = '{"runner":{"passCeiling":{"minutes":null,"usd":0}}}'; minutes = $null; usd = 0 },
        @{ json = '{"runner":{"passCeiling":null}}'; whole = $null },
        @{ json = '{"runner":{"passCeiling":0}}'; whole = 0 },
        @{ json = '{"runner":{"passCeiling":{"minutes":"2"}}}'; error = 'runner.passCeiling.minutes' },
        @{ json = '{"runner":{"passCeiling":{"usd":-1}}}'; error = 'runner.passCeiling.usd' },
        @{ json = '{"runner":{"passCeiling":{"usd":{"Hard":5}}}}'; error = 'runner.passCeiling.usd.Hard' },
        @{ json = '{"runner":{"passCeiling":{"usd":{"medium":"3"}}}}'; error = 'runner.passCeiling.usd.medium' },
        @{ json = '{"runner":{"passCeiling":{"usd":"15"}}}'; error = 'runner.passCeiling.usd' },
        @{ json = '{"runner":{"passCeiling":false}}'; error = 'runner.passCeiling' },
        @{ json = '{"runner":{"passCeiling":[]}}'; error = 'runner.passCeiling' }
    )) {
        [IO.File]::WriteAllText($scratch, $case.json)
        $Script:SzaProfileCache = $null
        if ($case.ContainsKey('error')) {
            $message = ''
            try { $null = Get-SzaProfile } catch { $message = $_.Exception.Message }
            Assert-Equal ($message.Contains($case.error)) $true "reject $($case.json)"
        } else {
            $actual = Get-SzaProfileValue 'runner.passCeiling'
            if ($case.ContainsKey('whole')) {
                Assert-Equal $actual $case.whole "read $($case.json)"
            } else {
                Assert-Equal $actual.minutes $case.minutes "minutes from $($case.json)"
                if ($case.ContainsKey('usd')) {
                    Assert-Equal $actual.usd $case.usd "usd from $($case.json)"
                } else {
                    foreach ($level in 'light', 'medium', 'hard') {
                        Assert-Equal (Resolve-PassCeiling $actual $level).usd ([double]$case[$level]) "usd $level from $($case.json)"
                    }
                }
            }
        }
    }
} finally {
    $env:SZA_PROFILE_PATH = $prior
    $Script:SzaProfileCache = $null
    Remove-Item -LiteralPath $scratch -ErrorAction SilentlyContinue
}

# --- outcome precedence ----------------------------------------------------------------------------------------
$runner = Join-Path $PSScriptRoot '../harness/batch/run-spec-queue.ps1'
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($runner, [ref]$tokens, [ref]$errors)
Assert-Equal $errors.Count 0 'runner parses'
$resolve = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Resolve-RunOutcome'
}, $false)
. ([scriptblock]::Create($resolve.Extent.Text))
$verdictArgs = @{ Outcome = 'ceiling-hit'; ExitCode = 1; StatusBefore = 'In Progress'; StatusAfter = 'In Progress' }
Assert-Equal (Resolve-RunOutcome @verdictArgs).Outcome 'ceiling-hit' 'ceiling-hit survives a stopped child exit code'
Assert-Equal (Resolve-RunOutcome @verdictArgs -LimitHit).Outcome 'limit-hit' 'provider limit takes precedence'
Assert-Equal (Resolve-RunOutcome @verdictArgs -ProviderErrorHit).Outcome 'provider-error' 'provider outage takes precedence'
$moved = Resolve-RunOutcome -Outcome 'ceiling-hit' -ExitCode 1 -StatusBefore 'Approved' -StatusAfter 'In Progress'
Assert-Equal "$($moved.Outcome) $($moved.Moved)" 'ceiling-hit True' 'a launch that moved before the ceiling stays ceiling-hit, moved'

# --- the runner's wiring, read as text -------------------------------------------------------------------------
$text = Get-Content -LiteralPath $runner -Raw
$library = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../harness/batch/_context-handoff.ps1') -Raw
Assert-Equal ($text.Contains('Write-CeilingHandoffMarker') -or $library.Contains('Write-CeilingHandoffMarker')) $false 'no handoff marker is written at the ceiling'
Assert-Equal ([regex]::Matches($text, "\`$outcome = 'context-handoff'").Count) 1 'only a child''s own marker makes a handoff'
Assert-Equal ($text -match "elseif \(\`$ceilingBoundary\) \{[^}]*\`$outcome = 'ceiling-hit'") $true 'the ceiling records ceiling-hit'
Assert-Equal ($text -match '(?m)^\$handoffCap = 2$') $true 'a child''s handoffs are capped at 2'
Assert-Equal ($text -match '(?m)^\$passCostProbeSeconds = 15$' -and $text.Contains('AddSeconds($passCostProbeSeconds)')) $true 'the running cost is read every 15 seconds'
Assert-Equal ($text.Contains("'--max-budget-usd', `$cliBudget.ToString(") -and $text.Contains("Test-ChildHelpLists '--max-budget-usd'")) $true 'a priced Claude child gets the CLI budget'
Assert-Equal ($text.Contains('Test-BudgetStop -Budget $cliBudget')) $true 'the CLI budget stop is read after the exit'
Assert-Equal ($text -match '(?m)^\s*if\s*\([^\r\n]*-or\s+\$outcome\s+-in\s+@\(''context-handoff'',\s*''ceiling-hit''\)\)+\s*\{\s*\$processed\.Add\(\$id\)\s*\}') $true 'a ceiling-hit ticket is dropped for the rest of the run'
Assert-Equal ($text.Contains('Get-PassCeilingSpend -Spent $chainSpent -Minutes $launchMinutes -Usd $runningUsd')) $true 'the ceiling measures the chain'
