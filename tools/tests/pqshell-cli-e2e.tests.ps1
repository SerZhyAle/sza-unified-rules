#requires -Version 7.0
<#
.SYNOPSIS
    Subprocess CLI end-to-end checks split out of pqshell-state.tests.ps1 (CANONR-0659).
.DESCRIPTION
    Exercises nested pwsh invocations matching PQShell's CLI execution paths against a throwaway
    scratch folder under the system temp directory. Cases:
      1  pq dry-run -All -Json via -EncodedCommand + & preserves xrepo/lift scope and emits zero ANSI bytes (CANONR-0647)
      2  install-gui-shortcut.ps1 -DryRun subprocess honours SZA_DELIVERY_ROOT (CANONR-0260)
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$harnessRoot = Join-Path $repoRoot 'tools\harness'
$guiRoot = Join-Path $harnessRoot 'portfolio\gui'

$run = 0; $passed = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-cli-e2e-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)
$savedPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
$savedDeliveryRoot = $env:SZA_DELIVERY_ROOT
$utf8 = [Text.UTF8Encoding]::new($false)

try {
    Run-Case '1. pq dry-run -All -Json via -EncodedCommand + & preserves xrepo/lift scope and emits zero ANSI bytes (CANONR-0647)' {
        $pfRoot = Join-Path $scratch 'pf-c1'
        $repoA = Join-Path $scratch 'repo-alpha'
        $repoB = Join-Path $scratch 'repo-beta'
        foreach ($d in @($pfRoot, (Join-Path $repoA 'PLAN'), (Join-Path $repoB 'PLAN'))) {
            $null = [IO.Directory]::CreateDirectory($d)
        }
        [IO.File]::WriteAllText((Join-Path $repoA '.sza-profile.json'), '{}', $utf8)
        [IO.File]::WriteAllText((Join-Path $repoB '.sza-profile.json'), '{}', $utf8)
        [IO.File]::WriteAllText((Join-Path $repoA 'PLAN\S0001_blocked.md'), "# S0001_blocked`n`n**Status:** Draft`nBlocker: beta:S0001`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $repoB 'PLAN\S0001_root.md'), "# S0001_root`n`n**Status:** Draft`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $repoA 'PLAN\spec-catalog.jsonl'), '{"id":"S0001","name":"blocked","status":"Draft","priority":10,"file":"PLAN/S0001_blocked.md","created":"2026-12-21","updated":"2026-12-21 00:00","statusNote":"Blocker: beta:S0001"}' + "`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $repoB 'PLAN\spec-catalog.jsonl'), '{"id":"S0001","name":"root","status":"Draft","priority":10,"file":"PLAN/S0001_root.md","created":"2026-12-21","updated":"2026-12-21 00:00"}' + "`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $pfRoot 'PORTFOLIO_QUEUE.md'), "# Portfolio Queue`n`n## 1. Ready`n- alpha:S0001 - Blocked by beta`n- beta:S0001 - Root blocker`n", $utf8)
        $regObj = [ordered]@{
            version = 1; maxWorkers = 1; queueOrder = 'list'
            repos = @(
                [ordered]@{ key = 'alpha'; path = $repoA; enabled = $true; rank = 10; concurrent = $false }
                [ordered]@{ key = 'beta'; path = $repoB; enabled = $true; rank = 20; concurrent = $false }
            )
        }
        [IO.File]::WriteAllText((Join-Path $pfRoot 'repos.json'), ($regObj | ConvertTo-Json -Depth 5), $utf8)

        $pqScript = Join-Path $harnessRoot 'portfolio\pq.ps1'
        $cmdText = "[Console]::OutputEncoding = [Text.UTF8Encoding]::new(`$false); if (Get-Variable -Name PSStyle -ErrorAction Ignore) { `$PSStyle.OutputRendering = 'PlainText' }; & '$($pqScript.Replace("'", "''"))' 'dry-run' -All -Json; exit `$LASTEXITCODE"
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmdText))
        $env:SZA_PORTFOLIO_ROOT = $pfRoot
        $prevErr = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            $rawOut = & pwsh -NoProfile -NonInteractive -OutputFormat Text -EncodedCommand $encoded 2>&1
            $ec = $LASTEXITCODE
        }
        finally {
            $ErrorActionPreference = $prevErr
        }
        $outText = ($rawOut | ForEach-Object { [string]$_ }) -join "`n"
        Assert-That ($ec -eq 0) "EncodedCommand pq dry-run -All -Json exited $ec`: $outText"
        Assert-That ($outText.IndexOf([char]27) -lt 0) 'EncodedCommand output must not contain ANSI escape bytes'
        $parsed = $outText | ConvertFrom-Json
        Assert-That (@($parsed.walk).Count -ge 1) "Expected non-empty walk JSON, got: $outText"
        Assert-That (@($parsed.walk | Where-Object { $_.repo -ceq 'beta' -and $_.id -ceq 'S0001' }).Count -ge 1) `
            "Expected beta:S0001 in walk JSON, got: $outText"
        Assert-That (@($parsed.lifts | Where-Object { $_.blocked -ceq 'alpha:S0001' -and $_.root -ceq 'beta:S0001' }).Count -ge 1) `
            "Expected xrepo blocker lift alpha:S0001 -> beta:S0001 in lifts JSON, got: $outText"
    }

    Run-Case '2. install-gui-shortcut.ps1 -DryRun subprocess honours SZA_DELIVERY_ROOT (CANONR-0260)' {
        $shortcutPs1Path = Join-Path $guiRoot 'install-gui-shortcut.ps1'
        $customDeploy = Join-Path $scratch 'custom-delivery'
        $null = [IO.Directory]::CreateDirectory($customDeploy)
        $fakeExe = Join-Path $customDeploy 'PQShell.exe'
        [IO.File]::WriteAllBytes($fakeExe, [byte[]](0x4D, 0x5A))

        $env:SZA_DELIVERY_ROOT = $customDeploy
        $out = @(& pwsh -NoProfile -File $shortcutPs1Path -DryRun 2>&1 | ForEach-Object { "$_" })
        $code = $LASTEXITCODE
        Assert-That ($code -eq 0) "install-gui-shortcut.ps1 -DryRun exited $code ($($out -join ' '))"
        $expectedTarget = [IO.Path]::GetFullPath($fakeExe)
        Assert-That (($out -join "`n").Contains("-> $expectedTarget")) "Expected dry-run shortcut target '$expectedTarget', got: $($out -join ' | ')"
    }
}
finally {
    if ($null -eq $savedPortfolioRoot) { Remove-Item Env:\SZA_PORTFOLIO_ROOT -ErrorAction SilentlyContinue } else { $env:SZA_PORTFOLIO_ROOT = $savedPortfolioRoot }
    if ($null -eq $savedDeliveryRoot) { Remove-Item Env:\SZA_DELIVERY_ROOT -ErrorAction SilentlyContinue } else { $env:SZA_DELIVERY_ROOT = $savedDeliveryRoot }
    if (-not $KeepScratch) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
    else {
        Write-Host "Scratch kept at: $scratch" -ForegroundColor Yellow
    }
}

Write-Host ''
Write-Host ("pqshell-cli-e2e: {0} case(s), {1} passed, {2} failed, {3} s" -f $run, $passed, $failed, [math]::Round($clock.Elapsed.TotalSeconds, 2))
if ($failed -gt 0) { exit 1 }
exit 0
