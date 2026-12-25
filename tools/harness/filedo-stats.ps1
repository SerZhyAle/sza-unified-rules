#requires -Version 7.0
<#
.SYNOPSIS
    Report recorded FileDO helper statistics or measure a step both ways on demand (CANONR-0751).

.DESCRIPTION
    Reads the JSONL log written by tools/harness/lib/filedo-cli.ps1 (FILEDO_CLI_STATS_LOG or
    filedo-stats.jsonl under SZA_PORTFOLIO_ROOT / %USERPROFILE%\.sza\portfolio) and summarizes
    each step's FileDO and fallback call counts, timings (min/median/p95/max ms), non-zero exit
    counts, and fallback reasons.

    The log is bounded (lib/filedo-stats-store.ps1): older rows live on as per-step totals in
    `<log>.history.json`, which `report` includes. `compact` folds segments too large to parse on a
    caller's time. `measure -Record` also keeps each step's latest two-way medians in
    `<log>.measures.json`, which `report` shows beside the live timings; a measure never adds rows to
    the log. A step with no native twin is shown as `no-twin`, with the reason under the table. Exit
    codes a step allows are not counted as errors.

    `measure` benchmarks one helper step (or `all`) both ways on demand (alternating FileDO and
    FILEDO_CLI_DISABLE=1) over isolated scratch fixtures without doubling live calls. Pass -Fresh
    to run each measurement in a fresh pwsh process so dot-source and capability-probe costs are
    included. `first-use` always runs in fresh pwsh processes and breaks down process start,
    dot-source, capability probe, and first call.

    Exit codes: 0 ok; 1 measurement failure; 2 invalid arguments.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('report', 'measure', 'compact')]
    [string]$Action = 'report',

    [string]$LogPath = '',
    [string]$Repo = '',

    [ValidateSet(
        '', 'first-use', 'probe', 'hash', 'hash-dir', 'copy', 'move', 'delete',
        'process-running', 'find-file', 'zip', 'archive-list', 'archive-text',
        'wait-pid', 'wait-path', 'text-info', 'replace-text',
        'info', 'list-dirs', 'list-files', 'list-files-recurse', 'list-items', 'mkdir', 'query-env', 'query-processes', 'query-processes-details',
        'read-text','read-text-exact', 'read-text-exact-meta', 'read-text-head', 'read-text-offset', 'read-text-raw',
        'touch', 'write-text', 'archive-extract', 'read-text-tail',
        'find-program', 'real-path', 'read-bytes', 'wait-for', 'all'
    )]
    [string]$Step = '',

    [ValidateRange(1, 50)]
    [int]$Runs = 5,

    [string]$Target = '',
    [string]$Name = '',
    [switch]$Fresh,
    [switch]$Record,
    [switch]$Json
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$helperPath = Join-Path $PSScriptRoot 'lib\filedo-cli.ps1'
$storePath = Join-Path $PSScriptRoot 'lib\filedo-stats-store.ps1'
# native-guard: checks that the FileDO library itself is present, before it loads
if (-not (Test-Path -LiteralPath $helperPath -PathType Leaf)) {
    Write-Error "filedo-stats: missing helper $helperPath"
    exit 2
}

function Get-Percentile([double[]]$Values, [double]$Fraction) {
    if ($null -eq $Values -or $Values.Count -eq 0) { return $null }
    $sorted = @($Values | Sort-Object)
    if ($sorted.Count -eq 1) { return [Math]::Round([double]$sorted[0], 2) }
    $pos = ($sorted.Count - 1) * $Fraction
    $lo = [int][Math]::Floor($pos)
    $hi = [int][Math]::Ceiling($pos)
    if ($lo -eq $hi) { return [Math]::Round([double]$sorted[$lo], 2) }
    $weight = $pos - $lo
    return [Math]::Round(([double]$sorted[$lo] * (1.0 - $weight)) + ([double]$sorted[$hi] * $weight), 2)
}

function Get-StatsSummary([double[]]$Values) {
    if ($null -eq $Values -or $Values.Count -eq 0) {
        return [ordered]@{ count = 0; minMs = $null; medianMs = $null; p95Ms = $null; maxMs = $null }
    }
    $sorted = @($Values | Sort-Object)
    return [ordered]@{
        count    = $sorted.Count
        minMs    = [Math]::Round([double]$sorted[0], 2)
        medianMs = Get-Percentile -Values $sorted -Fraction 0.5
        p95Ms    = Get-Percentile -Values $sorted -Fraction 0.95
        maxMs    = [Math]::Round([double]$sorted[$sorted.Count - 1], 2)
    }
}

function Format-Ms($Value) {
    if ($null -eq $Value) { return '-' }
    return ([double]$Value).ToString('0.00', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-HistogramSummary($Histogram) {
    $keys = @($Histogram.Keys | Sort-Object)
    $count = 0
    foreach ($k in $keys) { $count += $Histogram[$k] }
    if ($count -eq 0) { return (Get-StatsSummary -Values @()) }
    $at = {
        param([int]$Index)
        $seen = 0
        foreach ($k in $keys) {
            $seen += $Histogram[$k]
            if ($Index -lt $seen) { return [double]$k }
        }
    }
    $percentile = {
        param([double]$Fraction)
        $pos = ($count - 1) * $Fraction
        $lo = & $at ([int][Math]::Floor($pos))
        $hi = & $at ([int][Math]::Ceiling($pos))
        return [Math]::Round($lo + ($hi - $lo) * ($pos - [Math]::Floor($pos)), 2)
    }
    return [ordered]@{
        count    = $count
        minMs    = [Math]::Round([double]$keys[0], 2)
        medianMs = & $percentile 0.5
        p95Ms    = & $percentile 0.95
        maxMs    = [Math]::Round([double]$keys[$keys.Count - 1], 2)
    }
}

# Steps that `measure` cannot run both ways.
$script:NoNativeTwin = @{
    'list'             = 'raw FileDO call; its caller owns the native way'
    'list-files-batch' = 'PQShell batch listing, not a step of this helper'
    'list-set'         = 'batch of listings in one FileDO chain; natively each listing is its own step'
    'read-text-set'    = 'cache filler; natively the files are read one by one'
    'write-text-atomic' = 'written by the Python helper only'
}

function Read-Measures([string]$Path) {
    $map = @{}
    $file = "$Path.measures.json"
    # native-guard: wrapper would append telemetry rows to the stats log being reported
    if ([IO.File]::Exists($file)) {
        foreach ($p in ([IO.File]::ReadAllText($file) | ConvertFrom-Json).PSObject.Properties) { $map[$p.Name] = $p.Value }
    }
    return $map
}

function Invoke-Report {
    . $helperPath
    . $storePath
    $path = if (-not [string]::IsNullOrWhiteSpace($LogPath)) { $LogPath } else { Resolve-SzaFileDoStatsLogPath }
    if ([string]::IsNullOrWhiteSpace($path)) {
        if ($Json) {
            [ordered]@{ logPath = ''; totalRows = 0; skippedLines = 0; steps = @() } | ConvertTo-Json -Depth 5
        } else {
            Write-Host 'filedo-stats report: no stats log configured (set FILEDO_CLI_STATS_LOG or create portfolio root)'
        }
        return
    }

    $agg = New-SzaStatsAggregate
    $measures = @{}
    $unfolded = @()
    # native-guard: wrapper would append telemetry rows to the stats log being reported
    if ([IO.Directory]::Exists([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($path)))) {
        Invoke-SzaStatsRotation $path
        Add-SzaStatsHistory $agg $path
        Add-SzaStatsFile $agg "$path.1"
        Add-SzaStatsFile $agg $path
        $measures = Read-Measures $path
        $unfolded = @(Get-SzaStatsUnfolded $path)
    }

    $byStep = @{}
    $totalRows = 0
    foreach ($e in $agg.Entries.Values) {
        if ($Repo -and $e.repo -ine $Repo) { continue }
        if ($Step -and $e.step -ine $Step) { continue }
        $totalRows += $e.rows
        if (-not $byStep.ContainsKey($e.step)) { $byStep[$e.step] = New-Object System.Collections.Generic.List[object] }
        $byStep[$e.step].Add($e)
    }
    foreach ($name in $measures.Keys) {
        if ((-not $Step -or $name -ieq $Step) -and -not $byStep.ContainsKey($name)) { $byStep[$name] = New-Object System.Collections.Generic.List[object] }
    }

    $stepsOut = New-Object System.Collections.Generic.List[object]
    foreach ($name in @($byStep.Keys | Sort-Object)) {
        $total = New-SzaStatsAggregate
        $t = Get-SzaStatsEntry $total $name ''
        foreach ($e in $byStep[$name]) {
            foreach ($n in 'rows', 'fbCount', 'fbUntimed', 'fdErr', 'fbErr') { $t[$n] += $e[$n] }
            foreach ($n in 'fd', 'fb') {
                foreach ($pair in $e[$n].GetEnumerator()) { Add-SzaStatsValue $t[$n] $pair.Key $pair.Value }
            }
            foreach ($r in $e.reasons.Keys) { $t.reasons[$r] = $e.reasons[$r] + [int]$t.reasons[$r] }
        }
        $fdSum = Get-HistogramSummary $t.fd
        $fbSum = Get-HistogramSummary $t.fb
        $ratio = if ($null -ne $fdSum.medianMs -and $null -ne $fbSum.medianMs -and $fbSum.medianMs -gt 0) {
            [Math]::Round($fdSum.medianMs / $fbSum.medianMs, 2)
        } else { $null }
        [void]$stepsOut.Add([ordered]@{
            step            = [string]$name
            total           = $t.rows
            filedoCount     = $fdSum.count
            filedoErrors    = $t.fdErr
            filedo          = $fdSum
            fallbackCount   = $t.fbCount
            fallbackUntimed = $t.fbUntimed
            fallbackErrors  = $t.fbErr
            fallback        = $fbSum
            ratio           = $ratio
            fallbackReasons = $t.reasons
            measured        = $measures[$name]
            noNativeTwin    = $script:NoNativeTwin[$name]
        })
    }

    $result = [ordered]@{
        logPath      = $path
        totalRows    = $totalRows
        skippedLines = $agg.Skipped
        unfolded     = @($unfolded)
        steps        = $stepsOut.ToArray()
    }
    if ($Json) {
        $result | ConvertTo-Json -Depth 6
        return
    }
    # native-guard: wrapper would append telemetry rows to the stats log being reported
    if (-not [IO.File]::Exists($path) -and $totalRows -eq 0) {
        Write-Host "filedo-stats report: log not found ($path) - 0 rows"
    } else {
        Write-Host "filedo-stats report: $path ($totalRows rows, $($agg.Skipped) skipped)"
    }
    if ($unfolded.Count) { Write-Host "  $($unfolded.Count) oversized segment(s) not included - run: filedo-stats.ps1 compact" }
    if ($stepsOut.Count -eq 0) { return }
    Write-Host ('{0,-18} {1,7} {2,9} {3,9} {4,9} {5,6} {6,7} {7,9} {8,6} {9,9} {10,9}  {11}' -f 'step', 'fd#', 'fd-med', 'fd-p95', 'fd-max', 'fdErr', 'fb#', 'fb-med', 'ratio', 'meas-fd', 'meas-nat', 'fallback-reasons')
    foreach ($s in $stepsOut) {
        $whyText = (@($s.fallbackReasons.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ',')
        $mfd = if ($s.measured) { $s.measured.filedoMedianMs } else { $null }
        $mnat = if ($s.measured) { $s.measured.nativeMedianMs } else { $null }
        $mfdText = if ($s.noNativeTwin) { 'no-twin' } else { Format-Ms $mfd }
        $mnatText = if ($s.noNativeTwin) { 'no-twin' } else { Format-Ms $mnat }
        Write-Host ('{0,-18} {1,7} {2,9} {3,9} {4,9} {5,6} {6,7} {7,9} {8,6} {9,9} {10,9}  {11}' -f `
            $s.step, $s.filedoCount, (Format-Ms $s.filedo.medianMs), (Format-Ms $s.filedo.p95Ms), (Format-Ms $s.filedo.maxMs),
            $s.filedoErrors, $s.fallbackCount, (Format-Ms $s.fallback.medianMs), (Format-Ms $s.ratio), $mfdText, $mnatText, $whyText)
    }
    foreach ($s in $stepsOut) {
        if ($s.noNativeTwin) { Write-Host "  no-twin $($s.step): $($s.noNativeTwin)" }
    }
}

function Invoke-Compact {
    . $helperPath
    . $storePath
    $path = if (-not [string]::IsNullOrWhiteSpace($LogPath)) { $LogPath } else { Resolve-SzaFileDoStatsLogPath }
    if ([string]::IsNullOrWhiteSpace($path)) { Write-Host 'filedo-stats compact: no stats log configured'; return }
    Invoke-SzaStatsRotation $path
    $done = 0
    foreach ($segment in @(Get-SzaStatsUnfolded $path)) {
        $lock = Lock-SzaStatsLog $path
        if ($null -eq $lock) { Write-Host 'filedo-stats compact: log is locked by another process'; exit 1 }
        try {
            Save-SzaStatsHistory $path $segment
            [IO.File]::Delete($segment)
            $done++
        } finally {
            $lock.Dispose()
        }
    }
    Write-Host "filedo-stats compact: $done segment(s) folded into $path.history.json"
}

function Invoke-FreshPwshMeasure([string]$ScriptText, [bool]$DisableFileDo, [string]$StatsTarget) {
    $savedDisable = $env:FILEDO_CLI_DISABLE
    $savedStats = $env:FILEDO_CLI_STATS_LOG
    try {
        if ($DisableFileDo) { $env:FILEDO_CLI_DISABLE = '1' } else { Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue }
        $env:FILEDO_CLI_STATS_LOG = $StatsTarget
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $out = & pwsh -NoProfile -Command $ScriptText 2>&1
        $code = $LASTEXITCODE
        $sw.Stop()
        return [pscustomobject]@{ ExitCode = $code; TotalMs = $sw.Elapsed.TotalMilliseconds; Output = (($out | ForEach-Object { [string]$_ }) -join "`n").Trim() }
    } finally {
        if ($null -ne $savedDisable) { $env:FILEDO_CLI_DISABLE = $savedDisable } else { Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue }
        if ($null -ne $savedStats) { $env:FILEDO_CLI_STATS_LOG = $savedStats } else { Remove-Item Env:FILEDO_CLI_STATS_LOG -ErrorAction SilentlyContinue }
    }
}

function Quote-PsLiteral([string]$Value) {
    return "'" + $Value.Replace("'", "''") + "'"
}

function Measure-FirstUse([string]$StatsTarget) {
    $hp = Quote-PsLiteral $helperPath
    $procName = if ($Name) { $Name } else { 'pwsh' }
    $pn = Quote-PsLiteral $procName
    $startSamples = New-Object System.Collections.Generic.List[double]
    $dotSamples = New-Object System.Collections.Generic.List[double]
    $probeSamples = New-Object System.Collections.Generic.List[double]
    $callSamples = New-Object System.Collections.Generic.List[double]
    $totalFdSamples = New-Object System.Collections.Generic.List[double]
    $totalFbSamples = New-Object System.Collections.Generic.List[double]
    $same = $true
    $fdErr = 0
    $fbErr = 0

    $scriptBody = @"
`$t0 = [Diagnostics.Stopwatch]::StartNew()
. $hp
`$t0.Stop()
`$dotMs = `$t0.Elapsed.TotalMilliseconds
`$t1 = [Diagnostics.Stopwatch]::StartNew()
`$cli = Resolve-SzaFileDoCli
`$t1.Stop()
`$probeMs = `$t1.Elapsed.TotalMilliseconds
`$t2 = [Diagnostics.Stopwatch]::StartNew()
`$res = Test-SzaFileDoProcessRunning -Name $pn
`$t2.Stop()
`$callMs = `$t2.Elapsed.TotalMilliseconds
[ordered]@{ dotMs = `$dotMs; probeMs = `$probeMs; callMs = `$callMs; result = [string]`$res; hasCli = (`$null -ne `$cli) } | ConvertTo-Json -Compress
"@

    for ($i = 0; $i -lt $Runs; $i++) {
        $base = Invoke-FreshPwshMeasure -ScriptText '1 | Out-Null' -DisableFileDo $false -StatsTarget $StatsTarget
        [void]$startSamples.Add($base.TotalMs)

        $fd = Invoke-FreshPwshMeasure -ScriptText $scriptBody -DisableFileDo $false -StatsTarget $StatsTarget
        $fb = Invoke-FreshPwshMeasure -ScriptText $scriptBody -DisableFileDo $true -StatsTarget $StatsTarget
        [void]$totalFdSamples.Add($fd.TotalMs)
        [void]$totalFbSamples.Add($fb.TotalMs)
        if ($fd.ExitCode -ne 0) { $fdErr++ }
        if ($fb.ExitCode -ne 0) { $fbErr++ }
        try {
            $fdObj = ($fd.Output -split "`r?`n" | Select-Object -Last 1) | ConvertFrom-Json
            $fbObj = ($fb.Output -split "`r?`n" | Select-Object -Last 1) | ConvertFrom-Json
            [void]$dotSamples.Add([double]$fdObj.dotMs)
            [void]$probeSamples.Add([double]$fdObj.probeMs)
            [void]$callSamples.Add([double]$fdObj.callMs)
            if ([string]$fdObj.result -ne [string]$fbObj.result) { $same = $false }
        } catch {
            $same = $false
        }
    }

    $fdMed = Get-Percentile -Values $totalFdSamples.ToArray() -Fraction 0.5
    $fbMed = Get-Percentile -Values $totalFbSamples.ToArray() -Fraction 0.5
    $ratio = if ($null -ne $fdMed -and $null -ne $fbMed -and $fbMed -gt 0) { [Math]::Round($fdMed / $fbMed, 2) } else { $null }
    return [ordered]@{
        step           = 'first-use'
        runs           = $Runs
        fresh          = $true
        pwshStartMs    = Get-Percentile -Values $startSamples.ToArray() -Fraction 0.5
        dotSourceMs    = Get-Percentile -Values $dotSamples.ToArray() -Fraction 0.5
        probeMs        = Get-Percentile -Values $probeSamples.ToArray() -Fraction 0.5
        firstCallMs    = Get-Percentile -Values $callSamples.ToArray() -Fraction 0.5
        filedoMedianMs = $fdMed
        nativeMedianMs = $fbMed
        ratio          = $ratio
        sameResult     = $same
        filedoErrors   = $fdErr
        nativeErrors   = $fbErr
    }
}

function Get-MeasureCommand([string]$StepName, [string]$Scratch, [int]$Iter, [string]$Mode) {
    $srcDir = Join-Path $Scratch 'src'
    $f1 = Join-Path $srcDir 'alpha.txt'
    $f2 = Join-Path $srcDir 'nested\beta.txt'
    $zipPath = Join-Path $Scratch 'sample.zip'
    $oldFile = Join-Path $Scratch 'old.txt'
    $newFile = Join-Path $Scratch 'new.txt'
    $tag = "$Mode-$Iter"
    $targetPath = if ($Target) { $Target } else { $f1 }
    $dirPath = if ($Target) { $Target } else { $srcDir }
    $findFilter = if ($Name) { $Name } else { '*.toml' }
    $procName = if ($Name) { $Name } else { 'pwsh' }

    switch ($StepName) {
        'probe' {
            return 'Reset-SzaFileDoCliCache; [string]($null -ne (Resolve-SzaFileDoCli))'
        }
        'hash' {
            return "Get-SzaFileDoSha256 -Path $(Quote-PsLiteral $targetPath)"
        }
        'hash-dir' {
            return "`$m = Get-SzaFileDoDirSha256Map -Path $(Quote-PsLiteral $dirPath); [string]`$m.Count"
        }
        'copy' {
            $dst = Join-Path $Scratch "copy-$tag.txt"
            return "Copy-SzaFileDoItem -Source $(Quote-PsLiteral $f1) -Destination $(Quote-PsLiteral $dst) -Replace -Permanent; [string](Test-Path -LiteralPath $(Quote-PsLiteral $dst) -PathType Leaf)"
        }
        'move' {
            $srcTmp = Join-Path $Scratch "move-src-$tag.txt"
            $dstTmp = Join-Path $Scratch "move-dst-$tag.txt"
            [IO.File]::WriteAllText($srcTmp, "move-payload`n", [Text.UTF8Encoding]::new($false))
            return "Move-SzaFileDoItem -Source $(Quote-PsLiteral $srcTmp) -Destination $(Quote-PsLiteral $dstTmp) -Replace -Permanent; [string]((Test-Path -LiteralPath $(Quote-PsLiteral $dstTmp) -PathType Leaf) -and -not (Test-Path -LiteralPath $(Quote-PsLiteral $srcTmp)))"
        }
        'delete' {
            $delTmp = Join-Path $Scratch "del-$tag.txt"
            [IO.File]::WriteAllText($delTmp, "delete-payload`n", [Text.UTF8Encoding]::new($false))
            return "Remove-SzaFileDoItem -Path $(Quote-PsLiteral $delTmp) -Permanent; [string](-not (Test-Path -LiteralPath $(Quote-PsLiteral $delTmp)))"
        }
        'process-running' {
            return "[string](Test-SzaFileDoProcessRunning -Name $(Quote-PsLiteral $procName))"
        }
        'find-file' {
            return "`$f = @(Find-SzaFileDoFile -Root $(Quote-PsLiteral $dirPath) -Name $(Quote-PsLiteral $findFilter) | Sort-Object); [string]`$f.Count"
        }
        'zip' {
            $zDst = Join-Path $Scratch "zip-$tag.zip"
            return "New-SzaFileDoZip -Source $(Quote-PsLiteral $srcDir) -Destination $(Quote-PsLiteral $zDst); [string](Test-Path -LiteralPath $(Quote-PsLiteral $zDst) -PathType Leaf)"
        }
        'archive-list' {
            $zp = if ($Target) { $Target } else { $zipPath }
            return "`$e = @(Get-SzaFileDoZipEntry -Path $(Quote-PsLiteral $zp) | Sort-Object Name); (`$e | ForEach-Object { `"`$(`$_.Name):`$(`$_.Length)`" }) -join '|'"
        }
        'archive-text' {
            $zp = if ($Target) { $Target } else { $zipPath }
            $en = if ($Name) { $Name } else { 'alpha.txt' }
            return "[string](Get-SzaFileDoZipEntryText -Path $(Quote-PsLiteral $zp) -Entry $(Quote-PsLiteral $en))"
        }
        'wait-pid' {
            return "[string](Wait-SzaFileDoPid -ProcessId 999999 -Timeout '2s')"
        }
        'wait-path' {
            return "[string](Wait-SzaFileDoPath -Path $(Quote-PsLiteral $f1) -Condition exists -Timeout '2s')"
        }
        'text-info' {
            return "`$ti = Get-SzaFileDoTextInfo -Path $(Quote-PsLiteral $f2); [string](@(`$ti.files).Count)"
        }
        'replace-text' {
            $rtTmp = Join-Path $Scratch "rt-$tag.txt"
            [IO.File]::WriteAllText($rtTmp, "beta-content`n", [Text.UTF8Encoding]::new($false))
            return "`$r = Invoke-SzaFileDoReplaceText -Path @($(Quote-PsLiteral $rtTmp)) -OldFile $(Quote-PsLiteral $oldFile) -NewFile $(Quote-PsLiteral $newFile) -Expect '1' -DryRun; [string](`$r.dryRun)"
        }
        'info' {
            return "`$i = Get-SzaFileDoFileInfo -Path $(Quote-PsLiteral $f1); [string]`$i.SizeBytes"
        }
        'list-dirs' {
            return "(@(Get-SzaFileDoChildDirectories -Path $(Quote-PsLiteral $srcDir)) | Sort-Object) -join '|'"
        }
        'list-files' {
            return "(@(Get-SzaFileDoChildFiles -Path $(Quote-PsLiteral $srcDir)) | ForEach-Object FullName | Sort-Object) -join '|'"
        }
        'list-files-recurse' {
            return "(@(Get-SzaFileDoChildFiles -Path $(Quote-PsLiteral $srcDir) -Recurse) | ForEach-Object FullName | Sort-Object) -join '|'"
        }
        'list-items' {
            return "(@(Get-SzaFileDoChildItems -Path $(Quote-PsLiteral $srcDir)) | ForEach-Object FullName | Sort-Object) -join '|'"
        }
        'mkdir' {
            $mk = Quote-PsLiteral (Join-Path $Scratch "mkdir-$tag")
            return "New-SzaFileDoDirectory -Path $mk -Permanent; [string][IO.Directory]::Exists($mk)"
        }
        'query-env' {
            # The two ways differ by FILEDO_CLI_DISABLE itself.
            return "(@(Get-SzaFileDoEnvNames) | Where-Object { `$_ -notlike 'FILEDO_CLI_*' } | Sort-Object) -join '|'"
        }
        'query-processes' {
            return "[string](@(Get-SzaFileDoProcesses -Name $(Quote-PsLiteral $procName)).Count -gt 0)"
        }
        'query-processes-details' {
            # The process set and the readable paths differ between the ways, so only the own row is compared.
            return "`$me = @(Get-SzaFileDoProcesses -Details).Where({ `$_.ProcessId -eq `$PID }); `"`$(`$me.Count):`$([bool]`$me[0].Path)`""
        }
        'find-program' {
            return "[string](Find-SzaFileDoProgram -Name pwsh)"
        }
        'real-path' {
            return "Resolve-SzaFileDoRealPath -Path $(Quote-PsLiteral $f1)"
        }
        'read-bytes' {
            return "[Convert]::ToBase64String((Read-SzaFileDoBytes -Path $(Quote-PsLiteral $f1)))"
        }
        'wait-for' {
            return "Wait-SzaFileDoDuration -Duration '20ms'; 'done'"
        }
        'read-text' {
            return "(Get-SzaFileDoTextLines -Path $(Quote-PsLiteral $f1)) -join '|'"
        }
        'read-text-head' {
            return "(Get-SzaFileDoTextLines -Path $(Quote-PsLiteral $f1) -Head 1) -join '|'"
        }
        'read-text-tail' {
            return "(Get-SzaFileDoTextLines -Path $(Quote-PsLiteral $f1) -Tail 1) -join '|'"
        }
        'archive-extract' {
            $xd = Join-Path $Scratch "extract-$tag"
            return "Expand-SzaFileDoZip -Path $(Quote-PsLiteral $zipPath) -Destination $(Quote-PsLiteral $xd); [IO.File]::ReadAllText($(Quote-PsLiteral (Join-Path $xd 'alpha.txt')))"
        }
        'read-text-raw' {
            return "Get-SzaFileDoText -Path $(Quote-PsLiteral $f1)"
        }
        'read-text-exact' {
            return "Get-SzaFileDoText -Path $(Quote-PsLiteral $f1) -PreserveEol"
        }
        'read-text-exact-meta' {
            return "`$r = Get-SzaFileDoTextExact -Path $(Quote-PsLiteral $f1); `"`$(`$r.Text)|`$(`$r.HasBom)|`$(`$r.LineEndings)`""
        }
        'read-text-offset' {
            # The helper answers $null without FileDO, and its caller then reads the tail itself.
            $p = Quote-PsLiteral $f1
            return "`$t = Read-SzaFileDoTailText -Path $p -Start 0 -Length ([IO.FileInfo]::new($p).Length); if (`$null -eq `$t) { `$t = [IO.File]::ReadAllText($p) }; `$t"
        }
        'touch' {
            $tt = Join-Path $Scratch "touch-$tag.txt"
            [IO.File]::WriteAllText($tt, "touch-payload`n", [Text.UTF8Encoding]::new($false))
            $q = Quote-PsLiteral $tt
            return "Set-SzaFileDoFileTime -Path $q -LastWriteTimeUtc ([datetime]::new(2020, 1, 2, 3, 4, 5, [DateTimeKind]::Utc)) -Permanent -NoUndo; [IO.File]::GetLastWriteTimeUtc($q).ToString('o')"
        }
        'write-text' {
            $wt = Quote-PsLiteral (Join-Path $Scratch "write-$tag.txt")
            return "Set-SzaFileDoText -Path $wt -Content 'written-content'; [IO.File]::ReadAllText($wt)"
        }
        default {
            throw "Unsupported measure step: $StepName"
        }
    }
}

function Invoke-StepMeasure([string]$StepName, [string]$Scratch, [string]$StatsTarget) {
    if ($StepName -eq 'first-use') {
        return (Measure-FirstUse -StatsTarget $StatsTarget)
    }
    $fdSamples = New-Object System.Collections.Generic.List[double]
    $fbSamples = New-Object System.Collections.Generic.List[double]
    $fdErr = 0
    $fbErr = 0
    $same = $true
    $lastFd = ''
    $lastFb = ''

    $hp = Quote-PsLiteral $helperPath
    if (-not $Fresh) {
        . $helperPath
        $savedStatsWarm = $env:FILEDO_CLI_STATS_LOG
        $savedDisableWarm = $env:FILEDO_CLI_DISABLE
        try {
            $env:FILEDO_CLI_STATS_LOG = $StatsTarget
            Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue
            Reset-SzaFileDoCliCache
            $null = Resolve-SzaFileDoCli

            for ($i = 0; $i -lt $Runs; $i++) {
                $modes = if (($i % 2) -eq 0) { @('filedo', 'native') } else { @('native', 'filedo') }
                foreach ($m in $modes) {
                    $cmd = Get-MeasureCommand -StepName $StepName -Scratch $Scratch -Iter $i -Mode $m
                    if ($m -eq 'native') { $env:FILEDO_CLI_DISABLE = '1' } else { Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue }
                    if ($StepName -eq 'probe' -and $m -eq 'filedo') { Reset-SzaFileDoCliCache }
                    $sw = [Diagnostics.Stopwatch]::StartNew()
                    $val = ''
                    $ok = $true
                    try {
                        $val = ([scriptblock]::Create($cmd).Invoke() | Out-String).Trim()
                    } catch {
                        $ok = $false
                        $val = "ERROR: $($_.Exception.Message)"
                    }
                    $sw.Stop()
                    if ($m -eq 'filedo') {
                        [void]$fdSamples.Add($sw.Elapsed.TotalMilliseconds)
                        if (-not $ok) { $fdErr++ }
                        $lastFd = $val
                    } else {
                        [void]$fbSamples.Add($sw.Elapsed.TotalMilliseconds)
                        if (-not $ok) { $fbErr++ }
                        $lastFb = $val
                    }
                }
                if ($StepName -ne 'probe' -and $lastFd -cne $lastFb) { $same = $false }
            }
        } finally {
            if ($null -ne $savedDisableWarm) { $env:FILEDO_CLI_DISABLE = $savedDisableWarm } else { Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue }
            if ($null -ne $savedStatsWarm) { $env:FILEDO_CLI_STATS_LOG = $savedStatsWarm } else { Remove-Item Env:FILEDO_CLI_STATS_LOG -ErrorAction SilentlyContinue }
        }
    } else {
        for ($i = 0; $i -lt $Runs; $i++) {
            $modes = if (($i % 2) -eq 0) { @('filedo', 'native') } else { @('native', 'filedo') }
            foreach ($m in $modes) {
                $cmd = Get-MeasureCommand -StepName $StepName -Scratch $Scratch -Iter $i -Mode $m
                $body = ". $hp; $cmd"
                $res = Invoke-FreshPwshMeasure -ScriptText $body -DisableFileDo ($m -eq 'native') -StatsTarget $StatsTarget
                if ($m -eq 'filedo') {
                    [void]$fdSamples.Add($res.TotalMs)
                    if ($res.ExitCode -ne 0) { $fdErr++ }
                    $lastFd = $res.Output
                } else {
                    [void]$fbSamples.Add($res.TotalMs)
                    if ($res.ExitCode -ne 0) { $fbErr++ }
                    $lastFb = $res.Output
                }
            }
            if ($StepName -ne 'probe' -and $lastFd -cne $lastFb) { $same = $false }
        }
    }

    $fdMed = Get-Percentile -Values $fdSamples.ToArray() -Fraction 0.5
    $fbMed = Get-Percentile -Values $fbSamples.ToArray() -Fraction 0.5
    $ratio = if ($null -ne $fdMed -and $null -ne $fbMed -and $fbMed -gt 0) { [Math]::Round($fdMed / $fbMed, 2) } else { $null }
    return [ordered]@{
        step           = $StepName
        runs           = $Runs
        fresh          = [bool]$Fresh
        filedoMedianMs = $fdMed
        filedoMinMs    = Get-Percentile -Values $fdSamples.ToArray() -Fraction 0.0
        filedoMaxMs    = Get-Percentile -Values $fdSamples.ToArray() -Fraction 1.0
        nativeMedianMs = $fbMed
        nativeMinMs    = Get-Percentile -Values $fbSamples.ToArray() -Fraction 0.0
        nativeMaxMs    = Get-Percentile -Values $fbSamples.ToArray() -Fraction 1.0
        ratio          = $ratio
        sameResult     = $same
        filedoErrors   = $fdErr
        nativeErrors   = $fbErr
        sampleFileDo   = $lastFd
        sampleNative   = $lastFb
    }
}

function Invoke-Measure {
    if ([string]::IsNullOrWhiteSpace($Step)) {
        Write-Host 'filedo-stats measure: -Step is required (e.g. first-use, hash, process-running, all)' -ForegroundColor Red
        exit 2
    }
    # Benchmark calls never reach the log; -Record only writes the medians beside it.
    $recordPath = ''
    if ($Record) {
        . $helperPath
        $recordPath = if (-not [string]::IsNullOrWhiteSpace($LogPath)) { $LogPath } else { Resolve-SzaFileDoStatsLogPath }
    }

    $scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-filedo-measure-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        [void][IO.Directory]::CreateDirectory($scratch)
        $srcDir = Join-Path $scratch 'src'
        $nestedDir = Join-Path $srcDir 'nested'
        [void][IO.Directory]::CreateDirectory($nestedDir)
        [IO.File]::WriteAllText((Join-Path $srcDir 'alpha.txt'), "alpha-content`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $srcDir 'build.toml'), "[v]`na=1`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $nestedDir 'beta.txt'), "beta-content`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $scratch 'old.txt'), 'beta-content', [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $scratch 'new.txt'), 'beta-updated', [Text.UTF8Encoding]::new($false))
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::CreateFromDirectory($srcDir, (Join-Path $scratch 'sample.zip'))

        $stepList = if ($Step -eq 'all') {
            @('first-use', 'probe', 'hash', 'hash-dir', 'copy', 'move', 'delete', 'process-running', 'find-file', 'zip', 'archive-list', 'archive-text', 'wait-pid', 'wait-path', 'text-info', 'replace-text',
                'info', 'list-dirs', 'list-files', 'list-files-recurse', 'list-items', 'mkdir', 'query-env', 'query-processes', 'query-processes-details',
                'read-text', 'read-text-exact', 'read-text-exact-meta', 'read-text-head', 'read-text-offset', 'read-text-raw',
                'touch', 'write-text', 'archive-extract', 'read-text-tail',
                'find-program', 'real-path', 'read-bytes', 'wait-for')
        } else {
            @($Step)
        }

        $results = New-Object System.Collections.Generic.List[object]
        $hadError = $false
        foreach ($s in $stepList) {
            $m = Invoke-StepMeasure -StepName $s -Scratch $scratch -StatsTarget '0'
            [void]$results.Add($m)
            if ($m.filedoErrors -gt 0 -or $m.nativeErrors -gt 0 -or -not $m.sameResult) { $hadError = $true }
        }

        if ($recordPath) {
            $measures = Read-Measures $recordPath
            foreach ($r in $results) {
                $measures[[string]$r.step] = [ordered]@{
                    filedoMedianMs = $r.filedoMedianMs; nativeMedianMs = $r.nativeMedianMs; ratio = $r.ratio
                    runs = $r.runs; sameResult = $r.sameResult; recordedUtc = [DateTime]::UtcNow.ToString('o')
                }
            }
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($recordPath)))
            [IO.File]::WriteAllText("$recordPath.measures.json", ($measures | ConvertTo-Json -Depth 4), [Text.UTF8Encoding]::new($false))
        }

        if ($Json) {
            ConvertTo-Json -InputObject @($results.ToArray()) -Depth 5
        } else {
            Write-Host ('{0,-18} {1,10} {2,10} {3,7} {4,6} {5,6} {6,6}' -f 'step', 'filedo-ms', 'native-ms', 'ratio', 'same', 'fdErr', 'fbErr')
            foreach ($r in $results) {
                Write-Host ('{0,-18} {1,10} {2,10} {3,7} {4,6} {5,6} {6,6}' -f `
                    $r.step, (Format-Ms $r.filedoMedianMs), (Format-Ms $r.nativeMedianMs), (Format-Ms $r.ratio), $r.sameResult, $r.filedoErrors, $r.nativeErrors)
                if ($r.step -eq 'first-use') {
                    Write-Host ("  first-use breakdown (ms): pwsh-start={0} dot-source={1} probe={2} first-call={3}" -f `
                        (Format-Ms $r.pwshStartMs), (Format-Ms $r.dotSourceMs), (Format-Ms $r.probeMs), (Format-Ms $r.firstCallMs))
                }
            }
        }
        if ($hadError) { exit 1 }
    } finally {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($Action -eq 'report') {
    Invoke-Report
} elseif ($Action -eq 'compact') {
    Invoke-Compact
} else {
    Invoke-Measure
}
exit 0
