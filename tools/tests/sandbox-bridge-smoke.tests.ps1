#requires -Version 7.0
<#
.SYNOPSIS
    Fast smoke and seed-worker regression suite for sandbox-bridge.ps1 (CANONR-1409).
.DESCRIPTION
    Exercises tools/harness/portfolio/android/sandbox-bridge.ps1 against a throwaway
    temp repository in a single live host start (running the full -Smoke Add-Type compile,
    TLS fingerprint handshake, pairing URI validation, and repo visibility checks plus
    the control loop) so any missing C# seam source, vendored package mismatch, strict-mode
    seed-worker regression, silent control-error swallow, or refresh phase/stepLine drop
    fails within the fast tier.
    Cases:
      1  sandbox-bridge compiles all seam/RemoteBridge sources, passes TLS/pairing/repo smoke checks,
         handles minimal slot-1 seed, preserves slot-2 phase/stepLine, and logs bad JSON errors
      2  FilePortfolioDataService and RemoteCommandDispatcher preserve seeded phase and stepLine on refresh
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$bridgeScript = Join-Path $repoRoot 'tools\harness\portfolio\android\sandbox-bridge.ps1'
$modernRoot = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern'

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

function Wait-ForFile([string]$Path, [int]$TimeoutMs = 4000) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        if ([IO.File]::Exists($Path)) { return $true }
        Start-Sleep -Milliseconds 50
    }
    return [IO.File]::Exists($Path)
}

$scratchRoot = Join-Path ([IO.Path]::GetTempPath()) "sza-sb-smoke-$PID-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
$tmpRepo = Join-Path $scratchRoot 'sandbox-a'

try {
    $null = [IO.Directory]::CreateDirectory((Join-Path $tmpRepo 'PLAN'))
    [IO.File]::WriteAllText((Join-Path $tmpRepo 'PLAN\spec-catalog.jsonl'), '', [Text.UTF8Encoding]::new($false))

    Run-Case '1. sandbox-bridge smoke checks + minimal slot-1 seed, slot-2 phase/stepLine, and error log' {
        $liveSandbox = Join-Path $scratchRoot 'live-sb'
        $stateFile = Join-Path $scratchRoot 'bridge-state.json'
        $stopFile = Join-Path $scratchRoot 'bridge.stop'
        $proc = Start-Process -FilePath 'pwsh' -ArgumentList @(
            '-NoProfile', '-File', $bridgeScript,
            '-RepoPaths', $tmpRepo,
            '-SandboxRoot', $liveSandbox,
            '-StateFile', $stateFile,
            '-StopFile', $stopFile,
            '-DurationSeconds', '20'
        ) -PassThru -WindowStyle Hidden
        try {
            Assert-That (Wait-ForFile -Path $stateFile -TimeoutMs 8000) 'sandbox-bridge did not write StateFile (Add-Type/TLS/pairing smoke failed)'
            $payload = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json
            Assert-That ([bool]$payload.listening) 'expected listening=true'
            Assert-That ([bool]$payload.tlsVerified) 'expected tlsVerified=true'
            Assert-That ($payload.boundPort -gt 0) "expected positive boundPort, got $($payload.boundPort)"
            Assert-That (@($payload.repos) -contains 'sandbox-a') "expected sandbox-a in repos: $($payload.repos -join ', ')"

            $controlDir = Join-Path $liveSandbox 'control'
            $runDir = Join-Path $liveSandbox 'portfolio\run'

            # Slot 1 with minimal JSON (omits quietMinutes, elapsedMinutes, alertLevel, alertReason, phase, stepLine)
            $seed1 = '{"slot":1,"repo":"sandbox-a","ticket":"S0001"}'
            [IO.File]::WriteAllText((Join-Path $controlDir 'seed-worker.cmd'), $seed1, [Text.UTF8Encoding]::new($false))
            $w1Path = Join-Path $runDir 'worker-1.json'
            Assert-That (Wait-ForFile -Path $w1Path -TimeoutMs 3000) 'worker-1.json was not created for minimal slot-1 seed'
            $w1 = Get-Content -LiteralPath $w1Path -Raw | ConvertFrom-Json
            Assert-That ($w1.repository -eq 'sandbox-a') "unexpected slot-1 repo: $($w1.repository)"
            Assert-That ($w1.ticket -eq 'S0001') "unexpected slot-1 ticket: $($w1.ticket)"
            Assert-That ($w1.phase -eq 'Implement') "unexpected slot-1 default phase: $($w1.phase)"
            Assert-That ($w1.stepLine -eq 'Working on S0001') "unexpected slot-1 default stepLine: $($w1.stepLine)"
            Assert-That (-not [IO.File]::Exists((Join-Path $controlDir 'control-errors.log'))) 'unexpected control-errors.log after valid slot-1 seed'

            # Slot 2 with explicit phase, stepLine, and quietMinutes=4
            $seed2 = '{"slot":2,"repo":"sandbox-a","ticket":"S0002","quietMinutes":4,"phase":"Auditing","stepLine":"Checking gate 2"}'
            [IO.File]::WriteAllText((Join-Path $controlDir 'seed-worker.cmd'), $seed2, [Text.UTF8Encoding]::new($false))
            $w2Path = Join-Path $runDir 'worker-2.json'
            Assert-That (Wait-ForFile -Path $w2Path -TimeoutMs 3000) 'worker-2.json was not created for slot-2 seed'
            $w2 = Get-Content -LiteralPath $w2Path -Raw | ConvertFrom-Json
            Assert-That ($w2.phase -eq 'Auditing') "unexpected slot-2 phase: $($w2.phase)"
            Assert-That ($w2.stepLine -eq 'Checking gate 2') "unexpected slot-2 stepLine: $($w2.stepLine)"
            Assert-That ($w2.alertLevel -eq 'warning') "unexpected slot-2 alertLevel: $($w2.alertLevel)"
            Assert-That ($w2.alertReason -eq 'Quiet for 4m') "unexpected slot-2 alertReason: $($w2.alertReason)"

            # Malformed JSON must log to control-errors.log instead of silently swallowing
            [IO.File]::WriteAllText((Join-Path $controlDir 'seed-worker.cmd'), '{not-valid-json', [Text.UTF8Encoding]::new($false))
            $errLog = Join-Path $controlDir 'control-errors.log'
            Assert-That (Wait-ForFile -Path $errLog -TimeoutMs 3000) 'control-errors.log was not created for malformed seed-worker.cmd'
            $errText = Get-Content -LiteralPath $errLog -Raw
            Assert-That ($errText.Contains('[seed-worker.cmd]')) "control-errors.log missing [seed-worker.cmd]: $errText"
        }
        finally {
            [IO.File]::WriteAllText($stopFile, 'stop', [Text.UTF8Encoding]::new($false))
            if (-not $proc.WaitForExit(4000)) {
                try { $proc.Kill() } catch { }
            }
        }
        Assert-That ($proc.ExitCode -eq 0) "sandbox-bridge exited $($proc.ExitCode)"
    }

    Run-Case '2. workers list refresh preserves seeded phase and stepLine and sandbox-bridge has no empty catch' {
        $sbText = Get-Content -LiteralPath $bridgeScript -Raw
        Assert-That ($sbText -notmatch 'catch\s*\{\s*\}\s*\r?\n\s*\$updated\s*=\s*\$true') 'sandbox-bridge.ps1 still has an empty catch in a control handler'
        Assert-That ($sbText.Contains('stepLine         = $stepTxt')) 'sandbox-bridge.ps1 workers.delta must include stepLine'

        $models = Get-Content -LiteralPath (Join-Path $modernRoot 'Data\PortfolioModels.cs') -Raw
        $dataSvc = Get-Content -LiteralPath (Join-Path $modernRoot 'Data\FilePortfolioDataService.cs') -Raw
        $disp = Get-Content -LiteralPath (Join-Path $modernRoot 'RemoteBridge\RemoteCommandDispatcher.cs') -Raw
        Assert-That ($models.Contains('public string Phase { get; set; }') -and $models.Contains('public string StepLine { get; set; }')) 'PortfolioWorkerItem missing Phase/StepLine'
        Assert-That ($dataSvc.Contains('Phase = GetString(el, "phase")') -and $dataSvc.Contains('StepLine = GetString(el, "stepLine")')) 'FilePortfolioDataService.ReadWorkersInternal must read phase and stepLine'
        Assert-That ($disp.Contains('phase = !string.IsNullOrWhiteSpace(w.Phase) ? w.Phase : (w.Alive ? "Running" : "Stopped")')) 'RemoteCommandDispatcher fallback must prefer seeded phase'
        Assert-That ($disp.Contains('stepLine = !string.IsNullOrWhiteSpace(w.StepLine) ? w.StepLine : ""')) 'RemoteCommandDispatcher fallback must emit seeded stepLine'
        Assert-That ($disp.Contains('stepLine = w.RecentEntries.Count > 0 ? w.RecentEntries[w.RecentEntries.Count - 1].Summary : ""')) 'RemoteCommandDispatcher observatory path must emit stepLine'
    }
}
finally {
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratchRoot)) {
        Remove-Item -LiteralPath $scratchRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$clock.Stop()
Write-Host ("sandbox-bridge-smoke: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
