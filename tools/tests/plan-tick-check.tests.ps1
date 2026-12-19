<#
.SYNOPSIS
    Tests plan-tick.ps1 **Check:** execution on -State Done (CANONR-0569).

.DESCRIPTION
    Cases:
      1. passing **Check:** in PHASE file ticks the step.
      2. failing **Check:** in PHASE file exits 1, names step/command/output, writes nothing.
      3. timed-out **Check:** (> 5s) exits 1, names step/command, writes nothing.
      4. step without **Check:** behaves as before and ticks.
      5. compact layout (# Phase 01 inside spec) runs **Check:** on -State Done.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$planTick = Join-Path $repoRoot 'tools/harness/spec_catalog/plan-tick.ps1'

$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ("plan-tick-check-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch -Force | Out-Null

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

function New-TestProject {
    param([string]$SubName)
    $p = Join-Path $scratch $SubName
    New-Item -ItemType Directory -Path (Join-Path $p 'PLAN') -Force | Out-Null
    '{}' | Set-Content (Join-Path $p '.sza-profile.json') -Encoding UTF8
    return $p
}

function Invoke-PlanTick {
    param([string]$ProjectRoot, [string[]]$ArgsList)
    $prev = $env:SZA_PROJECT_ROOT
    $env:SZA_PROJECT_ROOT = $ProjectRoot
    try {
        $out = & pwsh -NoProfile -File $planTick @ArgsList 2>&1 | Out-String
        return [PSCustomObject]@{ code = $LASTEXITCODE; output = $out }
    } finally {
        if ($null -eq $prev) { Remove-Item Env:SZA_PROJECT_ROOT -ErrorAction SilentlyContinue }
        else { $env:SZA_PROJECT_ROOT = $prev }
    }
}

try {
    Run-Case 'passing **Check:** in PHASE file ticks the step' {
        $p = New-TestProject 'pass-phase'
        $dir = Join-Path $p 'PLAN/S0001_demo'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $phaseFile = Join-Path $dir 'PHASE_01__init.md'
        @'
# Phase 01: Init
**Steps total:** 1
**Steps done:** 0

### Step 01.1: Passing step
**Status:** `[ ]` not done
**Check:** `Write-Output 'ok'`
'@ | Set-Content $phaseFile -Encoding UTF8

        $r = Invoke-PlanTick $p @('-Id', 'S0001', '-Phase', '01', '-Steps', '1', '-State', 'Done')
        Assert-That ($r.code -eq 0) "expected exit 0, got $($r.code): $($r.output)"
        $text = Get-Content $phaseFile -Raw
        Assert-That ($text -match '`\[x\]` done') 'step was not marked done'
    }

    Run-Case 'failing **Check:** exits 1, names step/command/output, writes nothing' {
        $p = New-TestProject 'fail-phase'
        $dir = Join-Path $p 'PLAN/S0002_demo'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $phaseFile = Join-Path $dir 'PHASE_01__init.md'
        @'
# Phase 01: Init
**Steps total:** 2
**Steps done:** 0

### Step 01.1: Passing step
**Status:** `[ ]` not done
**Check:** `Write-Output 'ok'`

### Step 01.2: Failing step
**Status:** `[ ]` not done
**Check:** `Write-Output 'boom-line'; exit 7`
'@ | Set-Content $phaseFile -Encoding UTF8

        $r = Invoke-PlanTick $p @('-Id', 'S0002', '-Phase', '01', '-Steps', '1,2', '-State', 'Done')
        Assert-That ($r.code -eq 1) "expected exit 1, got $($r.code): $($r.output)"
        Assert-That ($r.output -match '01\.2') "output did not name step 01.2: $($r.output)"
        Assert-That ($r.output -match 'boom-line') "output did not include last output line: $($r.output)"
        $text = Get-Content $phaseFile -Raw
        Assert-That ($text -notmatch '\[x\] done') 'a step was written despite failing check'
    }

    Run-Case 'timed-out **Check:** (> 5s) exits 1 and writes nothing' {
        $p = New-TestProject 'timeout-phase'
        $dir = Join-Path $p 'PLAN/S0003_demo'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $phaseFile = Join-Path $dir 'PHASE_01__init.md'
        @'
# Phase 01: Init
**Steps total:** 1
**Steps done:** 0

### Step 01.1: Slow step
**Status:** `[ ]` not done
**Check:** `Start-Sleep -Seconds 15`
'@ | Set-Content $phaseFile -Encoding UTF8

        $r = Invoke-PlanTick $p @('-Id', 'S0003', '-Phase', '01', '-Steps', '1', '-State', 'Done')
        Assert-That ($r.code -eq 1) "expected exit 1, got $($r.code): $($r.output)"
        Assert-That ($r.output -match '01\.1') "output did not name step 01.1: $($r.output)"
        Assert-That ($r.output -match 'Start-Sleep') "output did not name command: $($r.output)"
        $text = Get-Content $phaseFile -Raw
        Assert-That ($text -notmatch '\[x\] done') 'step was written despite timeout'
    }

    Run-Case 'step without **Check:** behaves as before' {
        $p = New-TestProject 'no-check'
        $dir = Join-Path $p 'PLAN/S0004_demo'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $phaseFile = Join-Path $dir 'PHASE_01__init.md'
        @'
# Phase 01: Init
**Steps total:** 1
**Steps done:** 0

### Step 01.1: Plain step
**Status:** `[ ]` not done
'@ | Set-Content $phaseFile -Encoding UTF8

        $r = Invoke-PlanTick $p @('-Id', 'S0004', '-Phase', '01', '-Steps', '1', '-State', 'Done')
        Assert-That ($r.code -eq 0) "expected exit 0, got $($r.code): $($r.output)"
        $text = Get-Content $phaseFile -Raw
        Assert-That ($text -match '`\[x\]` done') 'plain step was not marked done'
    }

    Run-Case 'compact layout runs **Check:** on -State Done' {
        $p = New-TestProject 'compact'
        $specFile = Join-Path $p 'PLAN/S0005_demo.md'
        @'
# S0005_demo

# Phase 01
**Steps total:** 2
**Steps done:** 0

### Step 01.1: Compact pass
**Status:** `[ ]` not done
**Check:** `Write-Output 'compact-ok'`

### Step 01.2: Compact fail
**Status:** `[ ]` not done
**Check:** `exit 2`
'@ | Set-Content $specFile -Encoding UTF8

        $rFail = Invoke-PlanTick $p @('-Id', 'S0005', '-Phase', '01', '-Steps', '2', '-State', 'Done')
        Assert-That ($rFail.code -eq 1) "expected exit 1 on compact fail, got $($rFail.code): $($rFail.output)"
        $rPass = Invoke-PlanTick $p @('-Id', 'S0005', '-Phase', '01', '-Steps', '1', '-State', 'Done')
        Assert-That ($rPass.code -eq 0) "expected exit 0 on compact pass, got $($rPass.code): $($rPass.output)"
        $text = Get-Content $specFile -Raw
        Assert-That ($text -match '`\[x\]` done') 'compact passing step was not marked done'
    }
} finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "`nSummary: $passed passed, $failed failed" -ForegroundColor Cyan
if ($failed -gt 0) { exit 1 }
exit 0
