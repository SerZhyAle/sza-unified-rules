<#
.SYNOPSIS
    Tests plan-tick.ps1 compact Tactical Plan support without -Phase (CANONR-1338).

.DESCRIPTION
    Cases (all inside one throwaway project, in-process invocation to stay fast):
      1. -Checkbox without -Phase ticks only inside '## 4. Tactical Plan', keeps CRLF, ignores fenced examples and other sections.
      2. -Checkbox without -Phase runs **Check:** on -State Done (indented form); failure exits 1 without writing; no bleed across bullets.
      3. -Checkbox without -Phase supports InProgress ([~]), Done ([x]), NotDone ([ ]), and refuses Manual (exit 2).
      4. -Checkbox missing/ambiguous fragment exits 4 before running **Check:** or writing.
      5. -Steps without -Phase ticks Step N, Step N - ..., Step Na, and Step P.N bullets; runs '- **Check:**' on Done; keeps header untouched; no Step Log; Manual appends -Note.
      6. -Steps without -Phase: duplicate and missing steps exit 1 without writing.
      7. Subsections (###) stay inside Tactical Plan; ## Last Audit closes it; absent Tactical Plan exits 2; explicit -Phase stays strict (exit 2); -Reconcile without -Phase exits 2.
      8. Existing '# Phase 01' compact behavior stays unchanged (including -Checkbox -State InProgress refusal and companion folder without INDEX.md).
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$planTick = Join-Path $repoRoot 'tools/harness/spec_catalog/plan-tick.ps1'

$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ("plan-tick-compact-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$projectRoot = Join-Path $scratch 'proj'
New-Item -ItemType Directory -Path (Join-Path $projectRoot 'PLAN') -Force | Out-Null
'{}' | Set-Content (Join-Path $projectRoot '.sza-profile.json') -Encoding UTF8

$script:passed = 0
$script:failed = 0

function Assert-That {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Run-Case {
    param([string]$Name, [scriptblock]$Body)
    try {
        & $Body
        Write-Host "PASS: $Name" -ForegroundColor Green
        $script:passed++
    } catch {
        Write-Host "FAIL: $Name - $($_.Exception.Message)" -ForegroundColor Red
        $script:failed++
    }
}

function Invoke-PlanTick {
    param([string[]]$ArgsList)
    $splat = @{}
    for ($i = 0; $i -lt $ArgsList.Count; $i++) {
        $tok = $ArgsList[$i]
        if ($tok -match '^-([A-Za-z]+)$') {
            $name = $Matches[1]
            if ($i + 1 -lt $ArgsList.Count -and $ArgsList[$i + 1] -notmatch '^-[A-Za-z]') {
                $splat[$name] = $ArgsList[$i + 1]
                $i++
            } else {
                $splat[$name] = $true
            }
        }
    }
    $prevRoot = $env:SZA_PROJECT_ROOT
    $prevEap = $ErrorActionPreference
    $env:SZA_PROJECT_ROOT = $projectRoot
    $ErrorActionPreference = 'Continue'
    try {
        $global:LASTEXITCODE = 0
        $out = & $planTick @splat 2>&1 | Out-String
        return [PSCustomObject]@{ code = $LASTEXITCODE; output = $out }
    } finally {
        $ErrorActionPreference = $prevEap
        if ($null -eq $prevRoot) { Remove-Item Env:SZA_PROJECT_ROOT -ErrorAction SilentlyContinue }
        else { $env:SZA_PROJECT_ROOT = $prevRoot }
    }
}

try {
    Run-Case 'Checkbox without -Phase ticks only Tactical Plan, preserves CRLF, ignores fences and other sections' {
        $spec = Join-Path $projectRoot 'PLAN/S0001_checkbox.md'
        $lines = @(
            '# S0001_checkbox',
            '',
            '**Status:** Draft',
            '',
            '## 2. Done criteria',
            '',
            '- [ ] Execute tablet landscape load run',
            '',
            '## 4. Tactical Plan',
            '',
            '```markdown',
            '- [ ] Execute tablet landscape load run',
            '```',
            '',
            '- [ ] **Step 1: Execute tablet landscape load run**',
            '- [ ] Other plan item',
            '',
            '## Last Audit',
            '',
            '- [ ] Execute tablet landscape load run'
        )
        [IO.File]::WriteAllText($spec, ($lines -join "`r`n") + "`r`n", [Text.UTF8Encoding]::new($false))

        $r = Invoke-PlanTick @('-Id', 'S0001', '-Checkbox', 'Execute tablet landscape load run', '-State', 'Done', '-Json')
        Assert-That ($r.code -eq 0) "expected exit 0, got $($r.code): $($r.output)"
        $json = $r.output.Trim() | ConvertFrom-Json
        Assert-That ($json.shape -eq 'compact-plan') "expected shape compact-plan, got $($json.shape)"
        Assert-That ($json.changed -eq 1) "expected changed=1, got $($json.changed)"

        $raw = [IO.File]::ReadAllText($spec)
        Assert-That ($raw.Contains("`r`n")) 'CRLF line endings were not preserved'
        $after = $raw -split "`r`n"
        Assert-That ($after[6] -eq '- [ ] Execute tablet landscape load run') 'section 2 bullet changed'
        Assert-That ($after[11] -eq '- [ ] Execute tablet landscape load run') 'fenced example bullet changed'
        Assert-That ($after[14] -eq '- [x] **Step 1: Execute tablet landscape load run**') 'Tactical Plan bullet not ticked'
        Assert-That ($after[15] -eq '- [ ] Other plan item') 'unrelated bullet changed'
        Assert-That ($after[19] -eq '- [ ] Execute tablet landscape load run') 'Last Audit bullet changed'
    }

    Run-Case 'Checkbox without -Phase runs Check on Done without bleed across bullets' {
        $spec = Join-Path $projectRoot 'PLAN/S0002_checks.md'
        @'
# S0002_checks

## 4. Tactical plan

- [ ] **Step 1: Alpha without check**
- [ ] **Step 2: Beta fails**
  **Check:** `Write-Output 'beta-boom'; exit 7`
'@ | Set-Content $spec -Encoding UTF8

        $rFail = Invoke-PlanTick @('-Id', 'S0002', '-Checkbox', 'Beta fails', '-State', 'Done')
        Assert-That ($rFail.code -eq 1) "expected exit 1 on failing check, got $($rFail.code): $($rFail.output)"
        Assert-That ($rFail.output -match 'beta-boom') "missing check output: $($rFail.output)"
        Assert-That (([IO.File]::ReadAllText($spec)) -notmatch '\[x\]') 'file written despite failing check'

        $rAlpha = Invoke-PlanTick @('-Id', 'S0002', '-Checkbox', 'Alpha without check', '-State', 'Done')
        Assert-That ($rAlpha.code -eq 0) "Alpha should not inherit Beta's check, got $($rAlpha.code): $($rAlpha.output)"

        $text = [IO.File]::ReadAllText($spec)
        Assert-That ($text -match '\[x\] \*\*Step 1: Alpha without check\*\*') 'Alpha not ticked'
        Assert-That ($text -match '\[ \] \*\*Step 2: Beta fails\*\*') 'Beta should remain unchecked'
    }

    Run-Case 'Checkbox without -Phase supports InProgress/Done/NotDone and refuses Manual' {
        $spec = Join-Path $projectRoot 'PLAN/S0003_states.md'
        @'
# S0003_states

## Tactical Plan

- [ ] **Step 1: Run scenario**
'@ | Set-Content $spec -Encoding UTF8

        Assert-That ((Invoke-PlanTick @('-Id', 'S0003', '-Checkbox', 'Run scenario', '-State', 'InProgress')).code -eq 0) 'InProgress failed'
        Assert-That (([IO.File]::ReadAllText($spec)) -match '- \[~\] \*\*Step 1: Run scenario\*\*') 'did not write [~]'

        Assert-That ((Invoke-PlanTick @('-Id', 'S0003', '-Checkbox', 'Run scenario', '-State', 'Done')).code -eq 0) 'Done from [~] failed'
        Assert-That (([IO.File]::ReadAllText($spec)) -match '- \[x\] \*\*Step 1: Run scenario\*\*') 'did not write [x]'

        Assert-That ((Invoke-PlanTick @('-Id', 'S0003', '-Checkbox', 'Run scenario', '-State', 'NotDone')).code -eq 0) 'NotDone failed'
        Assert-That (([IO.File]::ReadAllText($spec)) -match '- \[ \] \*\*Step 1: Run scenario\*\*') 'did not write [ ]'

        $rMan = Invoke-PlanTick @('-Id', 'S0003', '-Checkbox', 'Run scenario', '-State', 'Manual', '-Note', 'device')
        Assert-That ($rMan.code -eq 2) "expected exit 2 for Checkbox Manual, got $($rMan.code)"
    }

    Run-Case 'Checkbox ambiguity exits 4 before running Check or writing' {
        $marker = Join-Path $scratch 'should-not-exist.txt'
        $markerEsc = $marker.Replace("'", "''")
        $spec = Join-Path $projectRoot 'PLAN/S0004_ambig.md'
        @"
# S0004_ambig

## 4. Tactical Plan

- [ ] Unique item
  **Check:** ``Set-Content -LiteralPath '$markerEsc' -Value 'ran'``
- [ ] Twin item one
- [ ] Twin item two
"@ | Set-Content $spec -Encoding UTF8

        $rMiss = Invoke-PlanTick @('-Id', 'S0004', '-Checkbox', 'nonexistent', '-State', 'Done')
        Assert-That ($rMiss.code -eq 4) "expected exit 4 for miss, got $($rMiss.code)"

        $rAmb = Invoke-PlanTick @('-Id', 'S0004', '-Checkbox', 'Unique item,Twin item', '-State', 'Done')
        Assert-That ($rAmb.code -eq 4) "expected exit 4 for ambiguity, got $($rAmb.code)"
        Assert-That (-not (Test-Path -LiteralPath $marker)) 'Check ran despite ambiguous fragment in same call'
        Assert-That (([IO.File]::ReadAllText($spec)) -notmatch '\[x\]') 'file modified despite exit 4'
    }

    Run-Case 'Steps without -Phase ticks Step N, N-, Na, P.N without touching header or adding Step Log' {
        $spec = Join-Path $projectRoot 'PLAN/S0005_steps.md'
        @'
# S0005_steps

**Status:** Draft

## 4. Tactical Plan (2026-12-27)

- [ ] **Step 1: First step**
- [ ] **Step 2 - Second step**
- **Check:** `exit 0`
- [ ] Step 3a: Letter suffix step
- [ ] **Step 1.2:** Dotted step
'@ | Set-Content $spec -Encoding UTF8

        $r1 = Invoke-PlanTick @('-Id', 'S0005', '-Steps', '1', '-State', 'InProgress')
        Assert-That ($r1.code -eq 0) "Step 1 InProgress failed: $($r1.output)"
        $r2 = Invoke-PlanTick @('-Id', 'S0005', '-Steps', '1,2,3a,1.2', '-State', 'Done', '-Json')
        Assert-That ($r2.code -eq 0) "batch Done failed: $($r2.output)"
        $json = $r2.output.Trim() | ConvertFrom-Json
        Assert-That ($json.shape -eq 'compact-plan' -and $json.doneAfter -eq 4 -and $json.totalSteps -eq 4 -and -not $json.indexUpdated) "unexpected JSON: $($r2.output)"

        $rMan = Invoke-PlanTick @('-Id', 'S0005', '-Steps', '3a', '-State', 'Manual', '-Note', 'needs watch')
        Assert-That ($rMan.code -eq 0) "Manual failed: $($rMan.output)"
        $rBack = Invoke-PlanTick @('-Id', 'S0005', '-Steps', '3a', '-State', 'NotDone')
        Assert-That ($rBack.code -eq 0) "NotDone from Manual failed: $($rBack.output)"

        $text = [IO.File]::ReadAllText($spec)
        Assert-That ($text -match '\*\*Status:\*\* Draft') 'spec header Status was altered'
        Assert-That ($text -notmatch '\*\*Step Log:\*\*') 'Step Log should not be inserted in compact-plan'
        Assert-That ($text -match '- \[x\] \*\*Step 1: First step\*\*') 'Step 1 not ticked'
        Assert-That ($text -match '- \[x\] \*\*Step 2 - Second step\*\*') 'Step 2 not ticked'
        Assert-That ($text -match '- \[ \] Step 3a: Letter suffix step - needs watch') 'Step 3a Manual->NotDone wrong'
        Assert-That ($text -match '- \[x\] \*\*Step 1\.2:\*\* Dotted step') 'Step 1.2 not ticked'
    }

    Run-Case 'Steps without -Phase: duplicate and missing steps exit 1 without writing' {
        $specMiss = Join-Path $projectRoot 'PLAN/S0006_stepmiss.md'
        @'
# S0006_stepmiss

## 4. Tactical Plan

- [ ] **Step 1: Only step**
'@ | Set-Content $specMiss -Encoding UTF8

        $rMiss = Invoke-PlanTick @('-Id', 'S0006', '-Steps', '1,9', '-State', 'Done')
        Assert-That ($rMiss.code -eq 1 -and $rMiss.output -match '-Checkbox') "missing step should exit 1 and mention -Checkbox: $($rMiss.output)"
        Assert-That (([IO.File]::ReadAllText($specMiss)) -notmatch '\[x\]') 'step 1 written despite missing step 9'

        $specDup = Join-Path $projectRoot 'PLAN/S0007_dup.md'
        @'
# S0007_dup

## 4. Tactical Plan

- [ ] **Step 1: First copy**
- [ ] **Step 1: Second copy**
'@ | Set-Content $specDup -Encoding UTF8
        $rDup = Invoke-PlanTick @('-Id', 'S0007', '-Steps', '1', '-State', 'Done')
        Assert-That ($rDup.code -eq 1 -and $rDup.output -match 'duplicate') "duplicate step should exit 1: $($rDup.output)"
    }

    Run-Case 'Subsections stay inside Tactical Plan; absent plan and strict -Phase and -Reconcile exit 2' {
        $specSub = Join-Path $projectRoot 'PLAN/S0008_sub.md'
        @'
# S0008_sub

## 4. Tactical Plan

### 4.3 Phases and steps

- [ ] **Step 1: Nested under h3**

## Last Audit

- [ ] **Step 2: Inside Last Audit**
'@ | Set-Content $specSub -Encoding UTF8

        Assert-That ((Invoke-PlanTick @('-Id', 'S0008', '-Steps', '1', '-State', 'Done')).code -eq 0) 'nested h3 step failed'
        Assert-That ((Invoke-PlanTick @('-Id', 'S0008', '-Steps', '2', '-State', 'Done')).code -eq 1) 'Last Audit step should not be matched'
        Assert-That ((Invoke-PlanTick @('-Id', 'S0008', '-Phase', '01', '-Steps', '1', '-State', 'Done')).code -eq 2) 'explicit -Phase 01 should stay strict'
        Assert-That ((Invoke-PlanTick @('-Id', 'S0008', '-Phase', '01', '-Checkbox', 'Nested', '-State', 'Done')).code -eq 2) 'explicit -Phase 01 -Checkbox should stay strict'
        Assert-That ((Invoke-PlanTick @('-Id', 'S0008', '-Steps', '1', '-State', 'Done', '-Reconcile')).code -eq 2) '-Reconcile without -Phase should exit 2'

        $specNone = Join-Path $projectRoot 'PLAN/S0009_noplan.md'
        @'
# S0009_noplan

## 1. Problem

No tactical plan here.
'@ | Set-Content $specNone -Encoding UTF8
        Assert-That ((Invoke-PlanTick @('-Id', 'S0009', '-Checkbox', 'Problem', '-State', 'Done')).code -eq 2) 'absent plan -Checkbox should exit 2'
        Assert-That ((Invoke-PlanTick @('-Id', 'S0009', '-Steps', '1', '-State', 'Done')).code -eq 2) 'absent plan -Steps should exit 2'
    }

    Run-Case 'Existing # Phase 01 behavior and companion folder without INDEX.md stay intact' {
        $specPhase = Join-Path $projectRoot 'PLAN/S0010_phase.md'
        New-Item -ItemType Directory -Path (Join-Path $projectRoot 'PLAN/S0010_phase') -Force | Out-Null
        @'
# S0010_phase

# Phase 01
- [ ] gate one
'@ | Set-Content $specPhase -Encoding UTF8

        Assert-That ((Invoke-PlanTick @('-Id', 'S0010', '-Phase', '01', '-Checkbox', 'gate one', '-State', 'InProgress')).code -eq 2) 'phase -Checkbox InProgress must stay refused'
        Assert-That ((Invoke-PlanTick @('-Id', 'S0010', '-Phase', '01', '-Checkbox', 'gate one', '-State', 'Done')).code -eq 0) 'phase -Checkbox Done failed'
        Assert-That ((Invoke-PlanTick @('-Id', 'S0010', '-Checkbox', 'gate one', '-Target', 'Index', '-State', 'Done')).code -eq 2) '-Target Index without INDEX.md must exit 2'
        Assert-That (([IO.File]::ReadAllText($specPhase)) -match '- \[x\] gate one') 'gate one not ticked'
    }
} finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "`nSummary: $passed passed, $failed failed" -ForegroundColor Cyan
if ($failed -gt 0) { exit 1 }
exit 0
