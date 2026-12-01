#requires -Version 7.0
<#
.SYNOPSIS
    Fast fixture tests for tools/harness/devlog/add_to_dev_log.ps1 (-Redact and append regression).

.DESCRIPTION
    Exercises add_to_dev_log.ps1 in-process (hashtable splatting) against throwaway project
    directories under temp/CANONR-0266/:
      1. Append baseline, recent-duplicate skip, and disabled paths.changelog in append and -Redact modes.
      2. Redact by -Timestamp across File and Description columns, preserving sibling rows, BOM, and CRLF/LF.
      3. Redact by -MatchTarget (unique match vs ambiguous multi-row exit 3 refusal).
      4. Redact by -LineNumber (valid data row vs header, separator, and out-of-range exit 2 refusals).
      5. -DryRun preview leaves file bytes unchanged.
      6. Default [redacted], empty -Replace, pipe escaping, and sequential second redaction.
      7. Validation refusals (exit 2) leave the changelog file untouched.
      8. -Help CLI documentation and Get-DevLogMutexName column-0 extraction compatibility.

    Exit codes: 0 all cases passed; 1 an assertion failed; 2 prerequisites unavailable.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$writer = Join-Path $repoRoot 'tools/harness/devlog/add_to_dev_log.ps1'
if (-not (Test-Path -LiteralPath $writer -PathType Leaf)) {
    Write-Output "devlog-redact-tests: COULD NOT VERIFY - missing $writer"
    exit 2
}

$savedRoot = $env:SZA_PROJECT_ROOT
$savedProfile = $env:SZA_PROFILE_PATH
$scratch = Join-Path $repoRoot ('temp/CANONR-0266/test-run-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $scratch -Force

$script:run = 0
$script:failed = 0

function Assert-That([bool]$Condition, [string]$Reason) {
    if (-not $Condition) { throw $Reason }
}

function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    try {
        & $Body
        Write-Output "PASS  $Name"
    }
    catch {
        $script:failed++
        Write-Output "FAIL  $Name - $($_.Exception.Message)"
    }
}

function Invoke-Writer {
    param(
        [string]$ProjectRoot,
        [hashtable]$Parameters
    )
    $env:SZA_PROJECT_ROOT = $ProjectRoot
    $env:SZA_PROFILE_PATH = $null
    $res = & {
        $ErrorActionPreference = 'Continue'
        $global:LASTEXITCODE = 0
        $out = @(& $writer @Parameters *>&1 | ForEach-Object { "$_" })
        [pscustomobject]@{ code = $LASTEXITCODE; output = ($out -join "`n") }
    }
    return $res
}

function New-FixtureProject([string]$Name, [string]$ChangelogRel = 'dev/CHANGELOG.md') {
    $root = Join-Path $scratch $Name
    $null = New-Item -ItemType Directory -Path $root -Force
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    $profile = @{ version = '1'; paths = @{ changelog = $ChangelogRel } } | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText((Join-Path $root '.sza-profile.json'), $profile, $utf8NoBom)
    return $root
}

function Write-RawFile([string]$Path, [string]$Text, [bool]$Bom = $false) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
    [System.IO.File]::WriteAllText($Path, $Text, [System.Text.UTF8Encoding]::new($Bom))
}

$today = (Get-Date).ToString('yyyy-MM-dd')

try {
    Test-Case '1. append baseline, duplicate skip, and empty paths.changelog in append and redact modes' {
        $root = New-FixtureProject 'case1-append' 'engineering/changes.md'
        $r1 = Invoke-Writer $root @{ FilePath = 'src/App.kt'; Target = 'S0100'; Description = 'Initial feature row'; Branch = 'main' }
        Assert-That ($r1.code -eq 0) "Expected exit 0, got $($r1.code): $($r1.output)"
        $logPath = Join-Path $root 'engineering/changes.md'
        Assert-That (Test-Path -LiteralPath $logPath) 'Expected changelog file to be created'
        $hash1 = (Get-FileHash -LiteralPath $logPath).Hash

        $rDup = Invoke-Writer $root @{ FilePath = 'src/App.kt'; Target = 'S0100'; Description = 'Initial feature row'; Branch = 'main' }
        Assert-That ($rDup.code -eq 0 -and $rDup.output -match 'SKIP duplicate') "Expected duplicate skip, got: $($rDup.output)"
        Assert-That ((Get-FileHash -LiteralPath $logPath).Hash -eq $hash1) 'Duplicate append modified file'

        $disabled = New-FixtureProject 'case1-disabled' ''
        $rDisAppend = Invoke-Writer $disabled @{ FilePath = 'a.ps1'; Target = 'T1'; Description = 'No log'; Branch = 'main' }
        Assert-That ($rDisAppend.code -eq 0 -and $rDisAppend.output -match 'NOT APPLICABLE') $rDisAppend.output
        $rDisRedact = Invoke-Writer $disabled @{ Redact = $true; LineNumber = 9; Find = 'x'; Reason = 'test' }
        Assert-That ($rDisRedact.code -eq 0 -and $rDisRedact.output -match 'NOT APPLICABLE') $rDisRedact.output
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $disabled 'dev'))) 'Disabled mode created dev dir'
    }

    Test-Case '2. redact by -Timestamp across File and Description preserves siblings, BOM, and CRLF/LF' {
        $root = New-FixtureProject 'case2-ts'
        $logPath = Join-Path $root 'dev/CHANGELOG.md'
        $rows = @(
            '# Development Changelog',
            '',
            '| DateTime | File | Target | Description |',
            '|----------|------|--------|-------------|',
            '| 2026-11-15 18:54:55 | `PLAN/S4650.md` | `S4650` | File proposal [set of 2: P:/Contracts/a.md, P:/Contracts/b.md] [branch: main] |',
            '| 2026-11-19 11:50:15 | `P:/Contracts/iconography/vocabulary.jsonl` | `S4690` | ICON-SET 0.42 update [set of 2: P:/Contracts/iconography/README.md, P:/Contracts/iconography/vocabulary.jsonl] [branch: main] |',
            '| 2026-11-22 22:16:01 | `PLAN/S4813.md` | `S4813` | Clean row [branch: main] |'
        )
        $crlfText = ($rows -join "`r`n") + "`r`n"
        Write-RawFile $logPath $crlfText $false

        $r = Invoke-Writer $root @{
            Redact    = $true
            Timestamp = '2026-11-19 11:50:15'
            Find      = 'P:/Contracts/'
            Replace   = '<contracts>/'
            Reason    = 'remove local catalog path'
        }
        Assert-That ($r.code -eq 0) "Expected exit 0, got $($r.code): $($r.output)"
        Assert-That ($r.output -match 'REDACT line 6 \| 2026-11-19 11:50:15 \| 3 occurrence\(s\)') "Unexpected output: $($r.output)"

        $bytes = [System.IO.File]::ReadAllBytes($logPath)
        Assert-That (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) 'Unexpected BOM added'
        $cr = @($bytes | Where-Object { $_ -eq 13 }).Count
        $lf = @($bytes | Where-Object { $_ -eq 10 }).Count
        Assert-That ($cr -eq 7 -and $lf -eq 7) "Expected CRLF line count 7, got CR=$cr LF=$lf"

        $afterLines = [System.IO.File]::ReadAllLines($logPath)
        Assert-That ($afterLines[4] -ceq $rows[4]) 'Sibling row 5 changed'
        Assert-That ($afterLines[6] -ceq $rows[6]) 'Sibling row 7 changed'
        $expectedLine6 = "| 2026-11-19 11:50:15 | ``<contracts>/iconography/vocabulary.jsonl`` | ``S4690`` | ICON-SET 0.42 update [set of 2: <contracts>/iconography/README.md, <contracts>/iconography/vocabulary.jsonl] [branch: main] [redacted ${today}: remove local catalog path] |"
        Assert-That ($afterLines[5] -ceq $expectedLine6) "Unexpected redacted row: $($afterLines[5])"

        # LF-only with UTF-8 BOM stays LF-only with BOM
        $lfRoot = New-FixtureProject 'case2-lf-bom'
        $lfPath = Join-Path $lfRoot 'dev/CHANGELOG.md'
        Write-RawFile $lfPath (($rows -join "`n") + "`n") $true
        $rLf = Invoke-Writer $lfRoot @{
            Redact    = $true
            Timestamp = '2026-11-15 18:54:55'
            Find      = 'P:/Contracts/'
            Replace   = '<contracts>/'
            Reason    = 'remove local path'
        }
        Assert-That ($rLf.code -eq 0) "LF BOM redact failed: $($rLf.output)"
        $lfBytes = [System.IO.File]::ReadAllBytes($lfPath)
        Assert-That ($lfBytes[0] -eq 0xEF -and $lfBytes[1] -eq 0xBB -and $lfBytes[2] -eq 0xBF) 'BOM was stripped'
        $lfCr = @($lfBytes | Where-Object { $_ -eq 13 }).Count
        Assert-That ($lfCr -eq 0) "LF file gained CR bytes: $lfCr"
    }

    Test-Case '3. redact by -MatchTarget (unique vs ambiguous exit 3)' {
        $root = New-FixtureProject 'case3-target'
        $logPath = Join-Path $root 'dev/CHANGELOG.md'
        $rows = @(
            '| DateTime | File | Target | Description |',
            '|----------|------|--------|-------------|',
            '| 2026-11-15 10:00:00 | `a.md` | `S1001` | Secret token_abc [branch: main] |',
            '| 2026-11-16 10:00:00 | `b.md` | `S1002` | Secret token_abc first [branch: main] |',
            '| 2026-11-17 10:00:00 | `c.md` | `S1002` | Secret token_abc second [branch: main] |'
        )
        Write-RawFile $logPath (($rows -join "`r`n") + "`r`n") $false

        $rUnique = Invoke-Writer $root @{ Redact = $true; MatchTarget = '`S1001`'; Find = 'token_abc'; Reason = 'scrub token' }
        Assert-That ($rUnique.code -eq 0) "Unique target failed: $($rUnique.output)"
        $linesAfter = [System.IO.File]::ReadAllLines($logPath)
        Assert-That ($linesAfter[2] -match '\[redacted\] \[branch: main\] \[redacted ') "Unexpected unique row: $($linesAfter[2])"

        $beforeHash = (Get-FileHash -LiteralPath $logPath).Hash
        $rAmbig = Invoke-Writer $root @{ Redact = $true; MatchTarget = 'S1002'; Find = 'token_abc'; Reason = 'scrub token' }
        Assert-That ($rAmbig.code -eq 3) "Expected exit 3 on ambiguous match, got $($rAmbig.code): $($rAmbig.output)"
        Assert-That ($rAmbig.output -match 'line 4' -and $rAmbig.output -match 'line 5') "Candidate lines missing: $($rAmbig.output)"
        Assert-That ((Get-FileHash -LiteralPath $logPath).Hash -eq $beforeHash) 'Ambiguous match modified file'
    }

    Test-Case '4. redact by -LineNumber (valid row vs header, separator, out-of-range)' {
        $root = New-FixtureProject 'case4-line'
        $logPath = Join-Path $root 'dev/CHANGELOG.md'
        $rows = @(
            '# Development Changelog',
            '| DateTime | File | Target | Description |',
            '|----------|------|--------|-------------|',
            '| 2026-11-18 09:00:00 | `a.md` | `S2001` | Contains bad_val [branch: main] |'
        )
        Write-RawFile $logPath (($rows -join "`r`n") + "`r`n") $false
        $hashBefore = (Get-FileHash -LiteralPath $logPath).Hash

        foreach ($badLine in @(1, 2, 3, 99)) {
            $rBad = Invoke-Writer $root @{ Redact = $true; LineNumber = $badLine; Find = 'bad_val'; Reason = 'test' }
            Assert-That ($rBad.code -eq 2) "Expected exit 2 for line $badLine, got $($rBad.code): $($rBad.output)"
            Assert-That ((Get-FileHash -LiteralPath $logPath).Hash -eq $hashBefore) "Refused line $badLine modified file"
        }

        $rGood = Invoke-Writer $root @{ Redact = $true; LineNumber = 4; Find = 'bad_val'; Replace = '[ok]'; Reason = 'clean up' }
        Assert-That ($rGood.code -eq 0) "Valid line 4 failed: $($rGood.output)"
        $lines = [System.IO.File]::ReadAllLines($logPath)
        Assert-That ($lines[3].Contains('[ok]') -and -not $lines[3].Contains('bad_val')) "Line 4 not updated: $($lines[3])"
    }

    Test-Case '5. -DryRun prints preview and leaves file bytes untouched' {
        $root = New-FixtureProject 'case5-dryrun'
        $logPath = Join-Path $root 'dev/CHANGELOG.md'
        $rows = @(
            '| DateTime | File | Target | Description |',
            '|----------|------|--------|-------------|',
            '| 2026-11-20 12:00:00 | `x.md` | `S3001` | Path P:\Contracts\foo [branch: main] |'
        )
        Write-RawFile $logPath (($rows -join "`r`n") + "`r`n") $false
        $hashBefore = (Get-FileHash -LiteralPath $logPath).Hash

        $r = Invoke-Writer $root @{
            Redact     = $true
            LineNumber = 3
            Find       = 'P:\Contracts\foo'
            Replace    = 'FOO-CONTRACT'
            Reason     = 'dry run check'
            DryRun     = $true
        }
        Assert-That ($r.code -eq 0) "DryRun failed: $($r.output)"
        Assert-That ($r.output -match 'DRY-RUN' -and $r.output -match 'BEFORE:' -and $r.output -match 'AFTER:') "DryRun output incomplete: $($r.output)"
        Assert-That ((Get-FileHash -LiteralPath $logPath).Hash -eq $hashBefore) 'DryRun modified file'
    }

    Test-Case '6. default [redacted], empty -Replace, pipe escaping, and sequential second redaction' {
        $root = New-FixtureProject 'case6-variants'
        $logPath = Join-Path $root 'dev/CHANGELOG.md'
        $rows = @(
            '| DateTime | File | Target | Description |',
            '|----------|------|--------|-------------|',
            '| 2026-11-21 08:00:00 | `a.md` | `S4001` | secret_one |',
            '| 2026-11-21 09:00:00 | `b.md` | `S4002` | keep secret_two secret_three [branch: main] |'
        )
        Write-RawFile $logPath (($rows -join "`r`n") + "`r`n") $false

        $r1 = Invoke-Writer $root @{ Redact = $true; LineNumber = 3; Find = 'secret_one'; Replace = ''; Reason = 'remove | all' }
        Assert-That ($r1.code -eq 0) "Empty replace failed: $($r1.output)"
        $l3 = ([System.IO.File]::ReadAllLines($logPath))[2]
        Assert-That ($l3 -ceq "| 2026-11-21 08:00:00 | ``a.md`` | ``S4001`` | [redacted ${today}: remove \| all] |") "Unexpected line 3: $l3"

        $r2 = Invoke-Writer $root @{ Redact = $true; MatchTarget = 'S4002'; Find = 'secret_two'; Replace = 'a|b'; Reason = 'first pass' }
        Assert-That ($r2.code -eq 0) "Pipe replace failed: $($r2.output)"
        $r3 = Invoke-Writer $root @{ Redact = $true; MatchTarget = 'S4002'; Find = 'secret_three'; Reason = 'second pass' }
        Assert-That ($r3.code -eq 0) "Second redaction failed: $($r3.output)"
        $l4 = ([System.IO.File]::ReadAllLines($logPath))[3]
        Assert-That ($l4.Contains('a\|b') -and $l4.Contains('[redacted]') -and $l4.Contains("[redacted ${today}: first pass] [redacted ${today}: second pass]")) "Unexpected line 4: $l4"
    }

    Test-Case '7. validation refusals (exit 2) leave changelog untouched' {
        $root = New-FixtureProject 'case7-refusals'
        $logPath = Join-Path $root 'dev/CHANGELOG.md'

        $rMissing = Invoke-Writer $root @{ Redact = $true; LineNumber = 1; Find = 'abc'; Reason = 'missing file' }
        Assert-That ($rMissing.code -eq 2) "Expected exit 2 on missing file, got $($rMissing.code)"

        $rows = @(
            '| DateTime | File | Target | Description |',
            '|----------|------|--------|-------------|',
            '| 2026-11-22 14:00:00 | `a.md` | `S5001` | Normal text [branch: main] |'
        )
        Write-RawFile $logPath (($rows -join "`r`n") + "`r`n") $false
        $hashBefore = (Get-FileHash -LiteralPath $logPath).Hash

        $badInvocations = @(
            @{ Redact = $true; Find = 'Normal'; Reason = 'no selector' },
            @{ Redact = $true; Timestamp = '2099-01-01 00:00:00'; Find = 'Normal'; Reason = 'zero match' },
            @{ Redact = $true; LineNumber = 3; Find = '2026-11-22'; Reason = 'timestamp is not searched' },
            @{ Redact = $true; LineNumber = 3; Find = ''; Reason = 'empty find' },
            @{ Redact = $true; LineNumber = 3; Find = 'Normal'; Reason = '   ' },
            @{ Redact = $true; LineNumber = 3; Find = 'Normal'; Replace = 'Normal'; Reason = 'noop' },
            @{ Redact = $true; LineNumber = 3; Find = 'Normal'; Replace = 'StillNormalHere'; Reason = 'retains find' },
            @{ Redact = $true; LineNumber = 3; Find = 'Normal'; Replace = 'Safe'; Reason = 'mentions Normal' },
            @{ Redact = $true; LineNumber = 3; Find = 'Normal'; Replace = 'Safe'; Reason = "line1`nline2" }
        )
        foreach ($inv in $badInvocations) {
            $res = Invoke-Writer $root $inv
            Assert-That ($res.code -eq 2) "Expected exit 2 for ($($inv.Keys -join ',')), got $($res.code): $($res.output)"
            Assert-That ((Get-FileHash -LiteralPath $logPath).Hash -eq $hashBefore) "Refusal modified file for ($($inv.Keys -join ','))"
        }
    }

    Test-Case '8. -Help CLI documentation and Get-DevLogMutexName extraction compatibility' {
        $helpOut = @(& pwsh -NoProfile -NonInteractive -File $writer -Help 2>&1 | ForEach-Object { "$_" }) -join "`n"
        $helpCode = $LASTEXITCODE
        Assert-That ($helpCode -eq 0) "Help exited $helpCode"
        foreach ($token in @('-Redact', '-Timestamp', '-MatchTarget', '-LineNumber', '-Find', '-Replace', '-Reason', '-DryRun')) {
            Assert-That ($helpOut.Contains($token)) "Help output missing $token"
        }

        $lines = [System.IO.File]::ReadAllLines($writer)
        $start = -1; $end = -1
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match '^function\s+Get-DevLogMutexName\b') { $start = $i; break }
        }
        Assert-That ($start -ge 0) 'Get-DevLogMutexName not declared at column 0'
        for ($j = $start + 1; $j -lt $lines.Count; $j++) {
            if ($lines[$j] -eq '}') { $end = $j; break }
        }
        Assert-That ($end -gt $start) 'Get-DevLogMutexName closing brace not at column 0'
        $fnText = $lines[$start..$end] -join "`n"
        $sample = 'C:\Sample Repo\Mixed Case'
        $mutexName = & ([scriptblock]::Create($fnText + "`nGet-DevLogMutexName -RepoRoot '$sample'"))
        $expectedHash = [System.BitConverter]::ToString(
            [System.Security.Cryptography.MD5]::HashData([System.Text.Encoding]::UTF8.GetBytes($sample.ToLowerInvariant()))
        ).Replace('-', '')
        Assert-That ($mutexName -ceq "Global\FMS-DevLog-$expectedHash") "Unexpected mutex name: $mutexName"
    }

    if ($run -eq 0) { throw 'No test cases executed' }
    $verdict = if ($failed) { 'FAIL' } else { 'PASS' }
    Write-Output "devlog-redact-tests: $verdict (run=$run skipped=0)"
    exit $(if ($failed) { 1 } else { 0 })
}
catch {
    Write-Output $_.Exception.Message
    Write-Output "devlog-redact-tests: COULD NOT VERIFY (run=$run skipped=0)"
    exit 2
}
finally {
    $env:SZA_PROJECT_ROOT = $savedRoot
    $env:SZA_PROFILE_PATH = $savedProfile
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}
