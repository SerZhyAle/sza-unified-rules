#requires -Version 7.0
<#
.SYNOPSIS
    Fast CLI UX fixture tests for tools/check-compliance.ps1 (CANONR-0646).

.DESCRIPTION
    Exercises CLI output, check-ID discovery, help wording, and unborn-repo SZA-LAY07 hints
    over scratch Git repositories under the system temp folder. Covers:
      1. Text-mode violation run exits 1 with the clean summary line and empty stderr (no duplicate Write-Error).
      2. -ListChecks prints grouped valid check IDs (noting FLOW opt-in) and -ListChecks -Json returns { checks: [...] }.
      3. Unknown check IDs in -Only / -Skip exit 2 while listing valid check IDs and pointing to -ListChecks.
      4. -Help omits internal S0015 ticket reference, explains FLOW is opt-in via -CheckTaskFlow, and documents -ListChecks.
      5. Unborn repo (no commits, untracked local-only files) SZA-LAY07 suggests adding to .gitignore before the
         first commit (not git rm --cached); staged unborn files, committed tracked files, and -IncludeUntracked
         untracked files each emit the accurate hint.

    Exit codes: 0 all cases passed; 1 assertion failed.
#>
param(
    [switch]$KeepScratch
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$gate = Join-Path $repoRoot 'tools/check-compliance.ps1'
$utf8 = [System.Text.UTF8Encoding]::new($false)

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-compliance-cli-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $scratch -Force
$script:passed = 0
$script:failed = 0

function Write-Utf8([string]$Path, [string]$Text) {
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}

function Invoke-GateProcess([string[]]$GateArgs) {
    $psi = [System.Diagnostics.ProcessStartInfo]::new('pwsh')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.ArgumentList.Add('-NoProfile')
    $psi.ArgumentList.Add('-File')
    $psi.ArgumentList.Add($gate)
    foreach ($a in $GateArgs) { $psi.ArgumentList.Add($a) }
    $p = [System.Diagnostics.Process]::Start($psi)
    $stdout = $p.StandardOutput.ReadToEnd()
    $stderr = $p.StandardError.ReadToEnd()
    $p.WaitForExit()
    return [pscustomobject]@{ code = $p.ExitCode; stdout = $stdout; stderr = $stderr }
}

function Invoke-GateJson([string]$Dir, [string]$Only = '', [switch]$IncludeUntracked) {
    $params = @{ RepoRoot = $Dir; Json = $true }
    if ($Only) { $params.Only = $Only }
    if ($IncludeUntracked) { $params.IncludeUntracked = $true }
    $raw = (& $gate @params 2>&1 | Out-String)
    return [pscustomobject]@{ code = $LASTEXITCODE; report = ($raw | ConvertFrom-Json) }
}

function Test-Case([string]$Name, [scriptblock]$Body) {
    try {
        & $Body
        $script:passed++
        Write-Host "PASS  $Name"
    }
    catch {
        $script:failed++
        Write-Host "FAIL  $Name - $_" -ForegroundColor Red
    }
}

function Assert([bool]$Cond, [string]$Msg) {
    if (-not $Cond) { throw $Msg }
}

try {
    Test-Case '1. text-mode violation exits 1 with clean summary and empty stderr' {
        $d = Join-Path $scratch 'c1-text-stderr'
        $null = New-Item -ItemType Directory -Path $d -Force
        Write-Utf8 (Join-Path $d 'README.md') "# Demo`n"
        $res = Invoke-GateProcess @('-RepoRoot', $d, '-Only', 'SZA-CANON01')
        Assert ($res.code -eq 1) "expected exit 1, got $($res.code)"
        Assert ($res.stdout -match 'FAIL SZA-CANON01') "missing FAIL line in stdout: $($res.stdout)"
        Assert ($res.stdout -match 'check-compliance: c1-text-stderr - 1 error\(s\), 0 warning\(s\)') "missing clean summary line: $($res.stdout)"
        Assert ([string]::IsNullOrWhiteSpace($res.stderr)) "expected empty stderr, got: $($res.stderr)"
    }

    Test-Case '2. -ListChecks prints grouped check IDs and -ListChecks -Json returns checks array' {
        $txt = (& $gate -ListChecks 6>&1 | Out-String)
        Assert ($LASTEXITCODE -eq 0) "expected exit 0 for -ListChecks, got $LASTEXITCODE"
        Assert ($txt -match 'CANON\s+SZA-CANON01') "missing CANON group in -ListChecks: $txt"
        Assert ($txt -match 'FLOW\s+SZA-FLOW01, SZA-FLOW02, SZA-FLOW03 \(opt-in via -CheckTaskFlow\)') "missing FLOW opt-in note in -ListChecks: $txt"
        Assert ($txt -match 'LAY\s+.*SZA-LAY07') "missing SZA-LAY07 in -ListChecks: $txt"

        $jRaw = (& $gate -ListChecks -Json 2>&1 | Out-String)
        Assert ($LASTEXITCODE -eq 0) "expected exit 0 for -ListChecks -Json, got $LASTEXITCODE"
        $jObj = $jRaw | ConvertFrom-Json
        Assert ($null -ne $jObj.checks -and $jObj.checks.Count -ge 45) "expected >= 45 checks in JSON, got $($jObj.checks.Count)"
        Assert ($jObj.checks -contains 'SZA-CANON01' -and $jObj.checks -contains 'SZA-LAY07' -and $jObj.checks -contains 'SZA-FLOW01') 'missing expected check IDs in JSON'
    }

    Test-Case '3. unknown check ID in -Only and -Skip exits 2 and lists valid IDs + -ListChecks tip' {
        foreach ($flag in @('Only', 'Skip')) {
            $p = @{ $flag = 'SZA-NOPE99' }
            $out = (& $gate @p 6>&1 | Out-String)
            Assert ($LASTEXITCODE -eq 2) "expected exit 2 for -$flag SZA-NOPE99, got $LASTEXITCODE"
            Assert ($out -match 'unknown check id.*SZA-NOPE99') "missing unknown id message for -${flag}: $out"
            Assert ($out -match 'Valid check ids:.*SZA-CANON01.*SZA-LAY07') "missing valid check ids list for -${flag}: $out"
            Assert ($out -match '-ListChecks') "missing -ListChecks tip for -${flag}: $out"
        }
    }

    Test-Case '4. -Help omits S0015, explains FLOW opt-in, and documents -ListChecks' {
        $help = (& $gate -Help 6>&1 | Out-String)
        Assert ($LASTEXITCODE -eq 0) "expected exit 0 for -Help, got $LASTEXITCODE"
        Assert ($help -notmatch 'S0015') "internal ticket reference S0015 still present in -Help"
        Assert ($help -match 'FLOW\s+.*opt-in via -CheckTaskFlow') "missing plain opt-in wording for FLOW in -Help"
        Assert ($help -match '-ListChecks') "missing -ListChecks in -Help"
    }

    Test-Case '5. SZA-LAY07 hint adapts to unborn untracked vs staged/committed vs -IncludeUntracked' {
        $stamp = '{"schemaVersion":"1.0","role":"product","canon":{"version":"2026.12.21.1","coreDigest":"sha256:0","model":"reference"},"overlay":"C","ledgerShape":1}'

        # 5a: freshly initialized git repo, no commits, no git add (untracked local-only files)
        $dUnborn = Join-Path $scratch 'c5a-unborn-untracked'
        $null = New-Item -ItemType Directory -Path $dUnborn -Force
        $null = & git -C $dUnborn init -q 2>&1
        Write-Utf8 (Join-Path $dUnborn '.sza-canon.json') $stamp
        Write-Utf8 (Join-Path $dUnborn 'CLAUDE.md') "# Local`n"
        Write-Utf8 (Join-Path $dUnborn 'PLAN/spec-catalog.jsonl') "{}`n"
        $r5a = Invoke-GateJson $dUnborn -Only 'SZA-LAY07'
        Assert ($r5a.code -eq 1) "5a expected exit 1, got $($r5a.code)"
        $claude5a = @($r5a.report.findings | Where-Object { $_.id -eq 'SZA-LAY07' -and $_.path -eq 'CLAUDE.md' }) | Select-Object -First 1
        Assert ($null -ne $claude5a) '5a missing SZA-LAY07 finding for CLAUDE.md'
        Assert ($claude5a.message -match '^non-ignored ') "5a expected non-ignored wording, got: $($claude5a.message)"
        Assert ($claude5a.fix -match 'Add to \.gitignore before the first commit') "5a expected pre-first-commit .gitignore hint, got: $($claude5a.fix)"
        Assert ($claude5a.fix -notmatch 'git rm --cached') "5a must not suggest git rm --cached for untracked file: $($claude5a.fix)"

        # 5b: freshly initialized git repo, no commits, CLAUDE.md staged in index
        $null = & git -C $dUnborn add -f -- CLAUDE.md 2>&1
        $r5b = Invoke-GateJson $dUnborn -Only 'SZA-LAY07'
        Assert ($r5b.code -eq 1) "5b expected exit 1, got $($r5b.code)"
        $claude5b = @($r5b.report.findings | Where-Object { $_.id -eq 'SZA-LAY07' -and $_.path -eq 'CLAUDE.md' }) | Select-Object -First 1
        $plan5b   = @($r5b.report.findings | Where-Object { $_.id -eq 'SZA-LAY07' -and $_.path -eq 'PLAN/' }) | Select-Object -First 1
        Assert ($null -ne $claude5b -and $claude5b.fix -match 'git rm --cached') "5b staged CLAUDE.md should suggest git rm --cached: $($claude5b.fix)"
        Assert ($null -ne $plan5b -and $plan5b.fix -notmatch 'git rm --cached') "5b unstaged PLAN/ should not suggest git rm --cached: $($plan5b.fix)"

        # 5c: committed repo with tracked CLAUDE.md still suggests git rm --cached
        $null = & git -C $dUnborn -c user.email=test@example.invalid -c user.name=Test commit -q -m 'init' 2>&1
        $r5c = Invoke-GateJson $dUnborn -Only 'SZA-LAY07'
        Assert ($r5c.code -eq 1) "5c expected exit 1, got $($r5c.code)"
        $claude5c = @($r5c.report.findings | Where-Object { $_.id -eq 'SZA-LAY07' -and $_.path -eq 'CLAUDE.md' }) | Select-Object -First 1
        Assert ($null -ne $claude5c -and $claude5c.message -match '^tracked ' -and $claude5c.fix -match 'git rm --cached') "5c committed tracked file should suggest git rm --cached: $($claude5c.fix)"

        # 5d: committed repo with -IncludeUntracked and untracked PLAN/ suggests Add to .gitignore (without git rm --cached)
        $r5d = Invoke-GateJson $dUnborn -Only 'SZA-LAY07' -IncludeUntracked
        Assert ($r5d.code -eq 1) "5d expected exit 1, got $($r5d.code)"
        $plan5d = @($r5d.report.findings | Where-Object { $_.id -eq 'SZA-LAY07' -and $_.path -eq 'PLAN/' }) | Select-Object -First 1
        Assert ($null -ne $plan5d -and $plan5d.message -match 'non-ignored' -and $plan5d.fix -match 'Add to \.gitignore' -and $plan5d.fix -notmatch 'git rm --cached') "5d untracked PLAN/ with -IncludeUntracked got wrong hint: $($plan5d.fix)"
    }
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "compliance-cli.tests: $script:passed passed, $script:failed failed"
if ($script:failed -gt 0) { exit 1 }
exit 0
