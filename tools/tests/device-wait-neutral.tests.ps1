#requires -Version 7.0
<#
.SYNOPSIS
    Tests for CANONR-1283 (TASK-FLOW 0.91 section 66 item D): the `device-wait` run outcome and the re-pick hold.
    Cases:
      1. run-spec-queue.ps1 Resolve-RunOutcome -DeviceWait: unmoved exit 0 is device-wait (also a short pass); a moved
         status, a non-zero exit and a usage limit keep their own outcome.
      2. run-spec-queue.ps1 Read-DeviceWait consumes the marker of this pass only and ignores an older one.
      3. _idle-runs, offer-limit and rater read device-wait as neutral; loop.ps1 keeps and maps it.
      4. portfolio/lib/device-wait.ps1 holds the ticket while no slot is free and drops the hold once one is.
    Touches only a throwaway scratch directory under %TEMP%.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'
$batch = Join-Path $harness 'batch/run-spec-queue.ps1'

. (Join-Path $harness 'spec_catalog/lib/complexity-grade.ps1')
. (Join-Path $harness 'batch/_idle-runs.ps1')
. (Join-Path $harness 'portfolio/lib/paths.ps1')
. (Join-Path $harness 'portfolio/lib/events.ps1')
. (Join-Path $harness 'portfolio/lib/registry.ps1')
. (Join-Path $harness 'portfolio/lib/ledger-watch.ps1')
. (Join-Path $harness 'portfolio/lib/picker.ps1')
. (Join-Path $harness 'portfolio/lib/agents.ps1')
. (Join-Path $harness 'portfolio/lib/loop.ps1')

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Reason) { if (-not $Condition) { throw $Reason } }
function Test-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    } catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('device-wait-neutral-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path $scratch -Force
$savedPortfolio = $env:SZA_PORTFOLIO_ROOT

try {
    . (Join-Path $harness 'lib/filedo-cli.ps1')
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($batch, [ref]$tokens, [ref]$errors)
    Assert-That ($errors.Count -eq 0) "run-spec-queue.ps1 parse errors: $($errors.Count)"
    foreach ($fnName in @('Resolve-RunOutcome', 'Read-DeviceWait')) {
        $fnAst = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fnName }, $false)
        Assert-That ($null -ne $fnAst) "missing function $fnName in run-spec-queue.ps1"
        . ([scriptblock]::Create($fnAst.Extent.Text))
    }

    Test-Case '1. Resolve-RunOutcome -DeviceWait' {
        $base = @{ Outcome = 'ok'; ExitCode = 0; StatusBefore = 'In Progress'; StatusAfter = 'In Progress'; ElapsedSeconds = 700 }
        $v = Resolve-RunOutcome @base -DeviceWait
        Assert-That ($v.Outcome -ceq 'device-wait' -and -not $v.Moved) "unmoved: $($v.Outcome)"
        $short = Resolve-RunOutcome -Outcome ok -ExitCode 0 -StatusBefore 'Approved' -StatusAfter 'Approved' -ElapsedSeconds 30 -DeviceWait
        Assert-That ($short.Outcome -ceq 'device-wait') "short pass: $($short.Outcome)"
        $moved = Resolve-RunOutcome -Outcome ok -ExitCode 0 -StatusBefore 'In Progress' -StatusAfter 'Implemented' -ElapsedSeconds 700 -DeviceWait
        Assert-That ($moved.Outcome -ceq 'ok') "moved: $($moved.Outcome)"
        $bad = Resolve-RunOutcome -Outcome ok -ExitCode 1 -StatusBefore 'Approved' -StatusAfter 'Approved' -ElapsedSeconds 700 -DeviceWait
        Assert-That ($bad.Outcome -ceq 'child-failed') "non-zero exit: $($bad.Outcome)"
        $limit = Resolve-RunOutcome @base -DeviceWait -LimitHit
        Assert-That ($limit.Outcome -ceq 'limit-hit') "limit: $($limit.Outcome)"
    }

    Test-Case '2. Read-DeviceWait consumes the marker of this pass only' {
        $tempDir = Join-Path $scratch 'temp'
        $runDir = Join-Path $scratch 'run'
        $null = New-Item -ItemType Directory -Path (Join-Path $tempDir 'T1'), $runDir -Force
        $marker = Join-Path $tempDir 'T1/device-wait.json'
        [IO.File]::WriteAllText($marker, '{"id":"T1"}')
        Assert-That (Read-DeviceWait -Id 'T1' -Since (Get-Date).AddMinutes(-1)) 'fresh marker must count'
        Assert-That (-not (Test-Path -LiteralPath $marker)) 'marker must be consumed'
        [IO.File]::WriteAllText($marker, '{"id":"T1"}')
        Assert-That (-not (Read-DeviceWait -Id 'T1' -Since (Get-Date).AddMinutes(1))) 'older marker must not count'
        Assert-That (-not (Test-Path -LiteralPath $marker)) 'stale marker must be consumed too'
    }

    Test-Case '3. queue scripts read device-wait as neutral and keep it' {
        Assert-That ($script:IdleRunNeutralOutcomes -ccontains 'device-wait') 'idle-runs'
        Assert-That ($script:PqNotAnOffer -ccontains 'device-wait') 'offer-limit'
        Assert-That ($script:PqRaterNeutralOutcomes -ccontains 'device-wait') 'rater'
        Assert-That ((ConvertTo-PqPassEndOutcome 'device-wait') -ceq 'deviceWait') 'pass.end spelling'
    }

    Test-Case '4. the hold lasts through cooldown and while no emulator slot is free' {
        $env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'portfolio'
        Set-PqDeviceWaitHold -Repo 'demo' -Id 'T1'
        $held = @(Get-PqDeviceWaitHeld -SlotFree { $false })
        Assert-That ($held.Count -eq 1 -and $held[0] -ceq 'demo:T1') "held: $($held -join ',')"
        Assert-That (@(Get-PqDeviceWaitHeld -SlotFree { $true }).Count -eq 1) 'a brief free slot must not drop a fresh hold during cooldown'
        $afterCooldown = [DateTime]::UtcNow.AddSeconds(601)
        Assert-That (@(Get-PqDeviceWaitHeld -SlotFree { $false } -Now $afterCooldown).Count -eq 1) 'busy slot after cooldown must keep the hold'
        Assert-That (@(Get-PqDeviceWaitHeld -SlotFree { $true } -Now $afterCooldown).Count -eq 0) 'a free slot after cooldown releases'
        Assert-That (@(Get-PqDeviceWaitHeld -SlotFree { $false } -Now $afterCooldown).Count -eq 0) 'the released hold is gone'
        Set-PqDeviceWaitHold -Repo 'demo' -Id 'T2'
        Assert-That (@(Get-PqDeviceWaitHeld -Now $afterCooldown).Count -eq 0) 'the real slot check finds an empty lease store free after cooldown'
        $legacyFile = Join-Path (Get-PqDeviceWaitDir) 'demo.LEGACY.json'
        [IO.File]::WriteAllText($legacyFile, '{"repo":"demo","id":"LEGACY"}')
        Assert-That (@(Get-PqDeviceWaitHeld -SlotFree { $true }).Count -eq 0) 'legacy hold without timestamp still releases when a slot is free'
    }
} finally {
    $env:SZA_PORTFOLIO_ROOT = $savedPortfolio
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host "device-wait-neutral: $passed/$run passed, $failed failed"
if ($failed -gt 0 -or $run -eq 0) { exit 1 }
exit 0
