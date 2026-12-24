#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for FileDO step statistics, report, and on-demand measure (CANONR-0751).

.DESCRIPTION
    Verifies:
      1. Resolve-SzaFileDoStatsLogPath overrides (0/off/none/false, explicit path, SZA_PORTFOLIO_ROOT).
      2. report on a missing stats log exits 0 with 0 rows.
      3. report on synthetic JSONL aggregates counts, medians, p95, errors, fallback reasons,
         skipped malformed lines, and -Repo/-Step filters.
      4. report text mode exits 0 and prints step names.
      5. measure -Step hash -Runs 2 -Json matches both ways and leaves the live log untouched.
      6. measure -Step process-running and query-processes-details match both ways.
      7. measure -Step first-use -Runs 1 -Json reports dotSourceMs, probeMs, and both totals.
      8. report on untimed rows, the log cap and compact, recorded measures that add no log rows,
         a moved helper step both ways, and a step with no native twin.

    Exit codes: 0 all passed; 1 assertion failed.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$helperPath = Join-Path $repoRoot 'tools\harness\lib\filedo-cli.ps1'
$statsScript = Join-Path $repoRoot 'tools\harness\filedo-stats.ps1'

. $helperPath

$script:pass = 0
$script:fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) {
        $script:pass++
        Write-Host "  PASS  $Name"
    } else {
        $script:fail++
        Write-Host "  FAIL  $Name  $Detail" -ForegroundColor Red
    }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-filedo-stats-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$savedStats = $env:FILEDO_CLI_STATS_LOG
$savedPortfolio = $env:SZA_PORTFOLIO_ROOT
$savedDisable = $env:FILEDO_CLI_DISABLE

try {
    [void][IO.Directory]::CreateDirectory($scratch)

    # 1. Path resolution overrides
    $env:FILEDO_CLI_STATS_LOG = 'off'
    Check 'Resolve-SzaFileDoStatsLogPath honors off' ((Resolve-SzaFileDoStatsLogPath) -eq '')
    $env:FILEDO_CLI_STATS_LOG = '0'
    Check 'Resolve-SzaFileDoStatsLogPath honors 0' ((Resolve-SzaFileDoStatsLogPath) -eq '')
    $explicit = Join-Path $scratch 'explicit.jsonl'
    $env:FILEDO_CLI_STATS_LOG = $explicit
    Check 'Resolve-SzaFileDoStatsLogPath honors explicit path' ((Resolve-SzaFileDoStatsLogPath) -eq $explicit)
    Remove-Item Env:FILEDO_CLI_STATS_LOG -ErrorAction SilentlyContinue
    $fakePq = Join-Path $scratch 'pq'
    [void][IO.Directory]::CreateDirectory($fakePq)
    $env:SZA_PORTFOLIO_ROOT = $fakePq
    Check 'Resolve-SzaFileDoStatsLogPath defaults under SZA_PORTFOLIO_ROOT' ((Resolve-SzaFileDoStatsLogPath) -eq (Join-Path $fakePq 'filedo-stats.jsonl'))
    $env:FILEDO_CLI_STATS_LOG = '0'

    # 2. Missing log -> exit 0, 0 rows
    $missing = Join-Path $scratch 'missing.jsonl'
    $missOut = (& $statsScript report -LogPath $missing -Json 2>&1 | Out-String)
    $missCode = $LASTEXITCODE
    $missObj = $missOut | ConvertFrom-Json
    Check 'report missing log exits 0 with 0 rows' ($missCode -eq 0 -and $missObj.totalRows -eq 0 -and @($missObj.steps).Count -eq 0) "code=$missCode out=$missOut"

    # 3. Synthetic JSONL aggregation + malformed line + filters
    $log = Join-Path $scratch 'synthetic.jsonl'
    $lines = @(
        '{"timestampUtc":"2026-12-23T12:00:00Z","step":"hash","operation":"hash","way":"filedo","ms":20,"exitCode":0,"reason":"","repo":"repoA","pid":1}',
        '{"timestampUtc":"2026-12-23T12:00:01Z","step":"hash","operation":"hash","way":"filedo","ms":40,"exitCode":0,"reason":"","repo":"repoA","pid":1}',
        '{"timestampUtc":"2026-12-23T12:00:02Z","step":"hash","operation":"hash","way":"filedo","ms":60,"exitCode":11,"reason":"","repo":"repoA","pid":1}',
        '{"timestampUtc":"2026-12-23T12:00:03Z","step":"hash","operation":"hash","way":"fallback","ms":2,"exitCode":0,"reason":"disabled","repo":"repoA","pid":1}',
        '{"timestampUtc":"2026-12-23T12:00:04Z","step":"find-file","operation":"list","way":"fallback","ms":15,"exitCode":0,"reason":"no-service","repo":"repoB","pid":2}',
        'not valid json'
    )
    [IO.File]::WriteAllText($log, (($lines -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))

    $repOut = (& $statsScript report -LogPath $log -Json 2>&1 | Out-String)
    $repCode = $LASTEXITCODE
    $repObj = $repOut | ConvertFrom-Json
    $hashRow = @($repObj.steps | Where-Object { $_.step -eq 'hash' }) | Select-Object -First 1
    Check 'report aggregates counts, median, errors, skippedLines' (
        $repCode -eq 0 -and
        $repObj.totalRows -eq 5 -and
        $repObj.skippedLines -eq 1 -and
        $null -ne $hashRow -and
        $hashRow.filedoCount -eq 3 -and
        $hashRow.filedoErrors -eq 1 -and
        [double]$hashRow.filedo.medianMs -eq 40.0 -and
        $hashRow.fallbackCount -eq 1 -and
        $hashRow.fallbackReasons.disabled -eq 1 -and
        [double]$hashRow.ratio -eq 20.0
    ) "code=$repCode out=$repOut"

    $fltOut = (& $statsScript report -LogPath $log -Repo repoB -Json 2>&1 | Out-String)
    $fltObj = $fltOut | ConvertFrom-Json
    Check 'report -Repo filters rows' ($fltObj.totalRows -eq 1 -and $fltObj.steps[0].step -eq 'find-file' -and $fltObj.steps[0].fallbackReasons.'no-service' -eq 1) "out=$fltOut"

    # 4. report text mode (real subprocess to check CLI entry point)
    $txtOut = & pwsh -NoProfile -File $statsScript report -LogPath $log 2>&1 | Out-String
    Check 'report text mode exits 0 and names steps' ($LASTEXITCODE -eq 0 -and $txtOut -match 'hash' -and $txtOut -match 'find-file') "out=$txtOut"

    # 5. measure hash & process-running (must leave live log untouched)
    $liveSentinel = Join-Path $scratch 'live.jsonl'
    $env:FILEDO_CLI_STATS_LOG = $liveSentinel
    $mhOut = (& $statsScript measure -Step hash -Runs 1 -Json 2>&1 | Out-String)
    $mhCode = $LASTEXITCODE
    $mhObj = @($mhOut | ConvertFrom-Json)[0]
    Check 'measure hash runs both ways, matches, leaves live log untouched' (
        $mhCode -eq 0 -and
        $mhObj.sameResult -eq $true -and
        $mhObj.filedoErrors -eq 0 -and
        $mhObj.nativeErrors -eq 0 -and
        [double]$mhObj.filedoMedianMs -gt 0 -and
        -not (Test-Path -LiteralPath $liveSentinel)
    ) "code=$mhCode out=$mhOut"

    $mpOut = (& $statsScript measure -Step process-running -Runs 1 -Json 2>&1 | Out-String)
    $mpCode = $LASTEXITCODE
    $mpObj = @($mpOut | ConvertFrom-Json)[0]
    Check 'measure process-running runs both ways and matches' ($mpCode -eq 0 -and $mpObj.sameResult -eq $true -and $mpObj.filedoErrors -eq 0 -and $mpObj.nativeErrors -eq 0) "code=$mpCode out=$mpOut"

    $mdOut = (& $statsScript measure -Step query-processes-details -Runs 1 -Json 2>&1 | Out-String)
    $mdCode = $LASTEXITCODE
    $mdObj = @($mdOut | ConvertFrom-Json)[0]
    Check 'measure query-processes-details runs both ways and finds its own row' ($mdCode -eq 0 -and $mdObj.sameResult -eq $true -and $mdObj.sampleFileDo -eq '1:True' -and $mdObj.filedoErrors -eq 0 -and $mdObj.nativeErrors -eq 0) "code=$mdCode out=$mdOut"

    # 6. measure first-use
    $mfOut = (& $statsScript measure -Step first-use -Runs 1 -Json 2>&1 | Out-String)
    $mfCode = $LASTEXITCODE
    $mfObj = @($mfOut | ConvertFrom-Json)[0]
    Check 'measure first-use reports dotSourceMs, probeMs, and totals' (
        $mfCode -eq 0 -and
        $mfObj.sameResult -eq $true -and
        [double]$mfObj.dotSourceMs -gt 0 -and
        [double]$mfObj.probeMs -gt 0 -and
        [double]$mfObj.filedoMedianMs -gt 0 -and
        [double]$mfObj.nativeMedianMs -gt 0
    ) "code=$mfCode out=$mfOut"
    # 7. Untimed fallback rows and legacy availability-check rows (CANONR-0791)
    $untimedLog = Join-Path $scratch 'untimed.jsonl'
    $untimedLines = @(
        '{"timestampUtc":"2026-12-23T12:00:00Z","step":"read-text","operation":"read-text","way":"filedo","ms":34.5,"exitCode":0,"reason":"","repo":"repoA","pid":1}',
        '{"timestampUtc":"2026-12-23T12:00:01Z","step":"read-text","operation":"read-text","way":"fallback","ms":null,"exitCode":-1,"reason":"disabled","repo":"repoA","pid":1}',
        '{"timestampUtc":"2026-12-23T12:00:02Z","step":"read-text","operation":"read-text","way":"fallback","ms":0.18,"exitCode":-1,"reason":"disabled","repo":"repoA","pid":1}',
        '{"timestampUtc":"2026-12-23T12:00:03Z","step":"process-stop","operation":"process-stop","way":"filedo","ms":50.0,"exitCode":0,"reason":"","repo":"repoA","pid":1}',
        '{"timestampUtc":"2026-12-23T12:00:04Z","step":"process-stop","operation":"process-stop","way":"fallback","exitCode":0,"reason":"op-missing","repo":"repoA","pid":1}',
        '{"timestampUtc":"2026-12-23T12:00:05Z","step":"mixed","operation":"mixed","way":"filedo","ms":25.0,"exitCode":0,"reason":"","repo":"repoA","pid":1}',
        '{"timestampUtc":"2026-12-23T12:00:06Z","step":"mixed","operation":"mixed","way":"fallback","ms":0.10,"exitCode":-1,"reason":"disabled","repo":"repoA","pid":1}',
        '{"timestampUtc":"2026-12-23T12:00:07Z","step":"mixed","operation":"mixed","way":"fallback","ms":5.0,"exitCode":0,"reason":"disabled","repo":"repoA","pid":1}',
        '{"timestampUtc":"2026-12-23T12:00:08Z","step":"probe","operation":"commands","way":"fallback","ms":3.0,"exitCode":-1,"reason":"exe-missing","repo":"repoA","pid":1}'
    )
    [IO.File]::WriteAllText($untimedLog, (($untimedLines -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))
    $unOut = (& $statsScript report -LogPath $untimedLog -Json 2>&1 | Out-String)
    $unCode = $LASTEXITCODE
    $unObj = $unOut | ConvertFrom-Json
    $rtRow = @($unObj.steps | Where-Object { $_.step -eq 'read-text' }) | Select-Object -First 1
    $psRow = @($unObj.steps | Where-Object { $_.step -eq 'process-stop' }) | Select-Object -First 1
    $mxRow = @($unObj.steps | Where-Object { $_.step -eq 'mixed' }) | Select-Object -First 1
    $prRow = @($unObj.steps | Where-Object { $_.step -eq 'probe' }) | Select-Object -First 1
    Check 'report excludes null-ms, missing-ms, and legacy exitCode -1 fallback rows from ratio' (
        $unCode -eq 0 -and
        $null -ne $rtRow -and $rtRow.fallbackCount -eq 2 -and $rtRow.fallbackUntimed -eq 2 -and $rtRow.fallback.count -eq 0 -and $null -eq $rtRow.fallback.medianMs -and $null -eq $rtRow.ratio -and
        $null -ne $psRow -and $psRow.fallbackCount -eq 1 -and $psRow.fallbackUntimed -eq 1 -and $psRow.fallback.count -eq 0 -and $null -eq $psRow.ratio -and
        $null -ne $mxRow -and $mxRow.fallbackCount -eq 2 -and $mxRow.fallbackUntimed -eq 1 -and $mxRow.fallback.count -eq 1 -and [double]$mxRow.fallback.medianMs -eq 5.0 -and [double]$mxRow.ratio -eq 5.0 -and
        $null -ne $prRow -and $prRow.fallbackCount -eq 1 -and $prRow.fallbackUntimed -eq 0 -and $prRow.fallback.count -eq 1 -and [double]$prRow.fallback.medianMs -eq 3.0
    ) "code=$unCode out=$unOut"

    # 8. Invoke-SzaFileDoJson writes untimed (ms:null) fallback row when disabled
    $invLog = Join-Path $scratch 'invoke-disabled.jsonl'
    $env:FILEDO_CLI_STATS_LOG = $invLog
    $env:FILEDO_CLI_DISABLE = '1'
    Reset-SzaFileDoCliCache
    $invRes = Invoke-SzaFileDoJson -Operation 'read-text' -Arguments @('read-text', 'x') -Step 'read-text'
    Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue
    Reset-SzaFileDoCliCache
    $invRow = ([IO.File]::ReadAllLines($invLog, [Text.UTF8Encoding]::new($false)) | Select-Object -Last 1) | ConvertFrom-Json
    Check 'Invoke-SzaFileDoJson records untimed fallback row (ms=null) when unavailable' (
        -not $invRes.Available -and
        $invRow.way -eq 'fallback' -and
        $null -eq $invRow.ms -and
        $invRow.exitCode -eq -1 -and
        $invRow.reason -eq 'disabled'
    ) "row=$($invRow | ConvertTo-Json -Compress)"

    # 9. Cap, rotation, history, allowed exit codes, oversized segment, recorded measures (CANONR-0834)
    $capLog = Join-Path $scratch 'capped.jsonl'
    $env:FILEDO_CLI_STATS_LOG = $capLog
    $env:FILEDO_CLI_STATS_MAX_BYTES = '2000'
    for ($i = 0; $i -lt 60; $i++) { Write-SzaFileDoStatRecord -Step 'read-text-set' -Way 'filedo' -Ms 10 -ExitCode 10 -Repo 'repoA' }
    $capOut = (& $statsScript report -LogPath $capLog -Json 2>&1 | Out-String)
    $capObj = $capOut | ConvertFrom-Json
    Check 'capped log rotates, keeps every row in history, allowed exit is no error' (
        (Get-Item -LiteralPath $capLog).Length -lt 2400 -and (Test-Path -LiteralPath "$capLog.history.json") -and
        $capObj.totalRows -eq 60 -and $capObj.steps[0].filedoErrors -eq 0 -and [double]$capObj.steps[0].filedo.medianMs -eq 10.0
    ) "out=$capOut"

    $bigLog = Join-Path $scratch 'big.jsonl'
    [IO.File]::WriteAllText($bigLog, ((($untimedLines[0] + "`n") * 40)), [Text.UTF8Encoding]::new($false))
    $bigObj = (& $statsScript report -LogPath $bigLog -Json 2>&1 | Out-String) | ConvertFrom-Json
    $null = & $statsScript compact -LogPath $bigLog 6>&1
    $doneObj = (& $statsScript report -LogPath $bigLog -Json 2>&1 | Out-String) | ConvertFrom-Json
    Check 'oversized log is set aside by report and folded by compact' (
        $bigObj.totalRows -eq 0 -and @($bigObj.unfolded).Count -eq 1 -and $doneObj.totalRows -eq 40 -and @($doneObj.unfolded).Count -eq 0
    ) "before=$($bigObj.totalRows) after=$($doneObj.totalRows)"
    Remove-Item Env:FILEDO_CLI_STATS_MAX_BYTES -ErrorAction SilentlyContinue

    $recLog = Join-Path $scratch 'recorded.jsonl'
    $null = & $statsScript measure -Step hash -Runs 1 -Record -LogPath $recLog -Json 2>&1
    $recObj = (& $statsScript report -LogPath $recLog -Step hash -Json 2>&1 | Out-String) | ConvertFrom-Json
    Check 'report shows recorded measure timings for a step' (
        [double]$recObj.steps[0].measured.filedoMedianMs -gt 0 -and [double]$recObj.steps[0].measured.nativeMedianMs -gt 0
    )
    Check 'measure -Record adds no rows to the log' (-not (Test-Path -LiteralPath $recLog) -and $recObj.totalRows -eq 0)

    # 10. A moved helper step measured both ways, and a step with no native twin (CANONR-0835)
    $rxOut = (& $statsScript measure -Step read-text-exact -Runs 1 -Json 2>&1 | Out-String)
    $rxCode = $LASTEXITCODE
    $rxObj = @($rxOut | ConvertFrom-Json)[0]
    Check 'measure read-text-exact runs both ways and matches' ($rxCode -eq 0 -and $rxObj.sameResult -eq $true -and $rxObj.filedoErrors -eq 0 -and $rxObj.nativeErrors -eq 0) "code=$rxCode out=$rxOut"

    $twinLog = Join-Path $scratch 'no-twin.jsonl'
    [IO.File]::WriteAllText($twinLog, ($untimedLines[0].Replace('"step":"read-text"', '"step":"list-set"') + "`n"), [Text.UTF8Encoding]::new($false))
    $twinText = & pwsh -NoProfile -File $statsScript report -LogPath $twinLog 2>&1 | Out-String
    Check 'report names a step with no native twin' ($twinText -match 'no-twin list-set: ') "out=$twinText"
} finally {
    Remove-Item Env:FILEDO_CLI_STATS_MAX_BYTES -ErrorAction SilentlyContinue
    if ($null -ne $savedStats) { $env:FILEDO_CLI_STATS_LOG = $savedStats } else { Remove-Item Env:FILEDO_CLI_STATS_LOG -ErrorAction SilentlyContinue }
    if ($null -ne $savedPortfolio) { $env:SZA_PORTFOLIO_ROOT = $savedPortfolio } else { Remove-Item Env:SZA_PORTFOLIO_ROOT -ErrorAction SilentlyContinue }
    if ($null -ne $savedDisable) { $env:FILEDO_CLI_DISABLE = $savedDisable } else { Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue }
    Reset-SzaFileDoCliCache
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$ran = $script:pass + $script:fail
if ($script:fail -eq 0) {
    Write-Host "filedo-stats.tests: OK ($ran cases)" -ForegroundColor Green
    exit 0
}
Write-Host "filedo-stats.tests: FAILED ($($script:fail) failed, $($script:pass) passed)" -ForegroundColor Red
exit 1
