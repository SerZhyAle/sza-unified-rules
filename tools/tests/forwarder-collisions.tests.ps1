#requires -Version 7.0
<#
.SYNOPSIS
    Fast fixture tests for SZA-PROF02 and tools/lib/forwarder-collisions.ps1 (CANONR-0802).

.DESCRIPTION
    Exercises AST-based detection of function-name collisions between dot-sourced harness forwarder targets
    (including transitive dot-sourced harness libraries) and adopting repository PowerShell scripts using
    throwaway Git repositories and a fake canon root under the system temp directory. Covers:
      1. Clean repository with a dot-sourced library forwarder and no colliding project function (0 findings).
      2. Direct collision with a dot-sourced forwarder target (1 SZA-PROF02 finding naming function, forwarder,
         target path, and project path:line).
      3. Transitive collision via a library dot-sourced by the forwarder target (1 SZA-PROF02 finding naming
         the library and forwarder).
      4. Non-dot-sourced CLI-only forwarder ignored even when the target defines a matching function (0 findings).
      5. Dual-mode S2402-shaped forwarder: CLI target ignored (0 findings) while library target detected
         (1 finding), and function names inside test fixture strings/comments ignored (0 findings).
      6. Missing tools/harness directory under CanonRoot skips silently (0 findings), and repo with no
         dot-sourced forwarders skips silently (0 findings).
      7. check-compliance.ps1 -Only SZA-PROF02 and -ListChecks expose SZA-PROF02 under group PROF.

    Exit codes: 0 all cases passed; 1 at least one case failed.
#>
param(
    [switch]$KeepScratch
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$gate = Join-Path $repoRoot 'tools/check-compliance.ps1'
$utf8 = [System.Text.UTF8Encoding]::new($false)

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-fwd-collisions-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $scratch -Force
$script:passed = 0
$script:failed = 0

function Write-Utf8([string]$Path, [string]$Text) {
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}

function Init-GitRepo([string]$Dir, [hashtable]$Files) {
    $null = New-Item -ItemType Directory -Path $Dir -Force
    $null = & git -C $Dir init -q 2>&1
    $stamp = '{"schemaVersion":"1.0","role":"product","canon":{"version":"2026.12.23.1","coreDigest":"sha256:0","model":"reference"},"overlay":"C","ledgerShape":1}'
    Write-Utf8 (Join-Path $Dir '.sza-canon.json') $stamp
    foreach ($k in $Files.Keys) {
        Write-Utf8 (Join-Path $Dir $k) $Files[$k]
    }
    $null = & git -C $Dir add -A 2>&1
    $null = & git -C $Dir -c user.email=test@example.invalid -c user.name=Test commit -q -m 'fixture' 2>&1
}

function Invoke-Prof02([string]$RepoDir, [string]$CanonDir) {
    $raw = (& $gate -RepoRoot $RepoDir -CanonRoot $CanonDir -Only SZA-PROF02 -Json 2>&1 | Out-String)
    $code = $LASTEXITCODE
    if ($raw -notmatch '^\s*\{') { throw "gate returned non-JSON (exit $code): $raw" }
    return [pscustomobject]@{
        Code   = $code
        Report = ($raw | ConvertFrom-Json)
    }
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
    # Shared fake canon root with direct library, transitive library, and CLI script.
    $canon = Join-Path $scratch 'fake-canon'
    Write-Utf8 (Join-Path $canon 'CANON_VERSION') "2026.12.23.1`n"
    Write-Utf8 (Join-Path $canon 'rules/INVARIANTS.md') "# Invariants`n"
    Write-Utf8 (Join-Path $canon 'rules/PLATFORM_OVERLAYS.md') "## Overlay C - CLI`n"
    Write-Utf8 (Join-Path $canon 'tools/harness/lib/shared-helper.ps1') @'
function Get-TransitiveHelper {
    param([string]$Name)
    return "hi $Name"
}
'@
    Write-Utf8 (Join-Path $canon 'tools/harness/sample/_lib.ps1') @'
. (Join-Path $PSScriptRoot '..\lib\shared-helper.ps1')

function Get-DirectExport {
    return (Get-TransitiveHelper -Name 'direct')
}

function Invoke-SampleOuter {
    function Get-InnerPrivateOnly {
        return 1
    }
    return (Get-InnerPrivateOnly)
}
'@
    Write-Utf8 (Join-Path $canon 'tools/harness/sample/cli-tool.ps1') @'
param([string]$Mode = 'show')
function Fail { param([string]$Msg) Write-Host $Msg; exit 1 }
if ($Mode -eq 'bad') { Fail 'boom' }
exit 0
'@

    $directFwd = @'
$szaFwdCandidates = @()
if ($env:SZA_HARNESS_ROOT) { $szaFwdCandidates += $env:SZA_HARNESS_ROOT }
$szaFwdTarget = $null
foreach ($szaFwdDir in $szaFwdCandidates) {
    $szaFwdProbe = Join-Path $szaFwdDir 'sample/_lib.ps1'
    if (Test-Path -LiteralPath $szaFwdProbe) { $szaFwdTarget = $szaFwdProbe; break }
}
if ($MyInvocation.InvocationName -eq '.') {
    . $szaFwdTarget
} else {
    & $szaFwdTarget @args
}
'@

    $cliOnlyFwd = @'
$szaFwdDir = $env:SZA_HARNESS_ROOT
$szaFwdTarget = Join-Path $szaFwdDir 'sample/cli-tool.ps1'
& pwsh -NoProfile -File $szaFwdTarget @args
exit $LASTEXITCODE
'@

    $dualCliFwd = @'
$szaFwdCandidates = @()
if ($env:SZA_HARNESS_ROOT) { $szaFwdCandidates += $env:SZA_HARNESS_ROOT }
$szaFwdTarget = $null
foreach ($szaFwdDir in $szaFwdCandidates) {
    $szaFwdProbe = Join-Path $szaFwdDir 'sample/cli-tool.ps1'
    if (Test-Path -LiteralPath $szaFwdProbe) { $szaFwdTarget = $szaFwdProbe; break }
}
if ($MyInvocation.InvocationName -eq '.') {
    . $szaFwdTarget
} else {
    & $szaFwdTarget @args
}
'@

    Test-Case '1. clean repo with dot-sourced forwarder reports 0 findings' {
        $d = Join-Path $scratch 'c1-clean'
        Init-GitRepo $d @{
            'scripts/sample-lib.ps1' = $directFwd
            'scripts/project.ps1'    = @'
function Get-ProjectOwnHelper { return 42 }
function Test-NestedInner {
    function Get-DirectExport { return 0 }
    return (Get-DirectExport)
}
'@
        }
        $res = Invoke-Prof02 $d $canon
        Assert ($res.Code -eq 0) "expected exit 0, got $($res.Code)"
        Assert (@($res.Report.findings).Count -eq 0) "expected 0 findings, got $(@($res.Report.findings).Count): $($res.Report.findings | ConvertTo-Json -Compress)"
    }

    Test-Case '2. direct collision with forwarder target emits 1 SZA-PROF02 finding' {
        $d = Join-Path $scratch 'c2-direct'
        Init-GitRepo $d @{
            'scripts/sample-lib.ps1' = $directFwd
            'scripts/project.ps1'    = @'
# header comment
function Get-DirectExport {
    return 'project'
}
'@
        }
        $res = Invoke-Prof02 $d $canon
        Assert ($res.Code -eq 0) "expected advisory exit 0, got $($res.Code)"
        $hits = @($res.Report.findings | Where-Object { $_.id -eq 'SZA-PROF02' })
        Assert ($hits.Count -eq 1) "expected 1 finding, got $($hits.Count): $($hits | ConvertTo-Json -Compress)"
        $h = $hits[0]
        Assert ($h.severity -eq 'warn') "expected warn severity, got $($h.severity)"
        Assert ($h.path -eq 'scripts/project.ps1' -and $h.line -eq 2) "expected scripts/project.ps1:2, got $($h.path):$($h.line)"
        Assert ($h.message -match 'Get-DirectExport' -and $h.message -match 'sample/_lib\.ps1' -and $h.message -match 'scripts/sample-lib\.ps1') "unexpected message: $($h.message)"
    }

    Test-Case '3. transitive collision via dot-sourced harness library emits 1 finding' {
        $d = Join-Path $scratch 'c3-transitive'
        Init-GitRepo $d @{
            'scripts/sample-lib.ps1' = $directFwd
            'scripts/project.ps1'    = @'
function Get-TransitiveHelper {
    return 'local'
}
'@
        }
        $res = Invoke-Prof02 $d $canon
        Assert ($res.Code -eq 0) "expected advisory exit 0, got $($res.Code)"
        $hits = @($res.Report.findings | Where-Object { $_.id -eq 'SZA-PROF02' })
        Assert ($hits.Count -eq 1) "expected 1 finding, got $($hits.Count): $($hits | ConvertTo-Json -Compress)"
        $h = $hits[0]
        Assert ($h.path -eq 'scripts/project.ps1' -and $h.line -eq 1) "expected scripts/project.ps1:1, got $($h.path):$($h.line)"
        Assert ($h.message -match 'Get-TransitiveHelper' -and $h.message -match 'lib/shared-helper\.ps1' -and $h.message -match 'sample/_lib\.ps1' -and $h.message -match 'scripts/sample-lib\.ps1') "unexpected message: $($h.message)"
    }

    Test-Case '4. non-dot-sourced CLI-only forwarder is ignored (0 findings)' {
        $d = Join-Path $scratch 'c4-cli-only'
        Init-GitRepo $d @{
            'scripts/cli-tool.ps1' = $cliOnlyFwd
            'scripts/project.ps1'  = "function Fail { Write-Host 'local' }`n"
        }
        $res = Invoke-Prof02 $d $canon
        Assert ($res.Code -eq 0) "expected exit 0, got $($res.Code)"
        Assert (@($res.Report.findings).Count -eq 0) "expected 0 findings, got $(@($res.Report.findings).Count): $($res.Report.findings | ConvertTo-Json -Compress)"
    }

    Test-Case '5. dual-mode CLI forwarder and fixture strings ignored; direct dot-source caller of CLI detected' {
        $d = Join-Path $scratch 'c5-dual-cli-and-strings'
        Init-GitRepo $d @{
            'scripts/cli-tool.ps1'   = $dualCliFwd
            'scripts/sample-lib.ps1' = $directFwd
            'scripts/project.ps1'    = "function Fail { Write-Host 'local' }`n`$fixture = @'`nfunction Get-DirectExport { return 'inside string' }`nfunction Get-TransitiveHelper { return 'inside string' }`n'@`n"
        }
        $res = Invoke-Prof02 $d $canon
        Assert ($res.Code -eq 0) "expected exit 0, got $($res.Code)"
        Assert (@($res.Report.findings).Count -eq 0) "expected 0 findings for unused dual-mode CLI + string fixtures, got: $($res.Report.findings | ConvertTo-Json -Compress)"

        # Now add a real caller that dot-sources the dual-mode CLI forwarder: collision must be reported.
        Write-Utf8 (Join-Path $d 'scripts/consumer.ps1') ". (Join-Path `$PSScriptRoot 'cli-tool.ps1')`n"
        $null = & git -C $d add scripts/consumer.ps1 2>&1
        $null = & git -C $d -c user.email=test@example.invalid -c user.name=Test commit -q -m 'dot-source cli' 2>&1
        $res2 = Invoke-Prof02 $d $canon
        $hits2 = @($res2.Report.findings | Where-Object { $_.id -eq 'SZA-PROF02' })
        Assert ($hits2.Count -eq 1 -and $hits2[0].message -match "'Fail'") "expected 1 Fail collision once dot-sourced by consumer.ps1, got: $($hits2 | ConvertTo-Json -Compress)"
    }

    Test-Case '6. missing tools/harness and repo without forwarders skip silently' {
        $canonNoHarness = Join-Path $scratch 'canon-no-harness'
        Write-Utf8 (Join-Path $canonNoHarness 'CANON_VERSION') "2026.12.23.1`n"
        Write-Utf8 (Join-Path $canonNoHarness 'rules/INVARIANTS.md') "# Invariants`n"
        Write-Utf8 (Join-Path $canonNoHarness 'rules/PLATFORM_OVERLAYS.md') "## Overlay C - CLI`n"
        $dWithFwd = Join-Path $scratch 'c6-no-harness'
        Init-GitRepo $dWithFwd @{
            'scripts/sample-lib.ps1' = $directFwd
            'scripts/project.ps1'    = "function Get-DirectExport { return 1 }`n"
        }
        $r1 = Invoke-Prof02 $dWithFwd $canonNoHarness
        Assert ($r1.Code -eq 0 -and @($r1.Report.findings).Count -eq 0) "missing tools/harness should skip silently"

        $dNoFwd = Join-Path $scratch 'c6-no-fwd'
        Init-GitRepo $dNoFwd @{ 'scripts/project.ps1' = "function Get-DirectExport { return 1 }`n" }
        $r2 = Invoke-Prof02 $dNoFwd $canon
        Assert ($r2.Code -eq 0 -and @($r2.Report.findings).Count -eq 0) "repo without forwarders should skip silently"
    }

    Test-Case '7. -ListChecks lists SZA-PROF02 under group PROF' {
        $txt = (& $gate -ListChecks 6>&1 | Out-String)
        Assert ($LASTEXITCODE -eq 0) "expected exit 0 for -ListChecks, got $LASTEXITCODE"
        Assert ($txt -match '(?m)^PROF\s+.*SZA-PROF02') "missing SZA-PROF02 under PROF group: $txt"

        $jRaw = (& $gate -ListChecks -Json 2>&1 | Out-String)
        Assert ($LASTEXITCODE -eq 0) "expected exit 0 for -ListChecks -Json, got $LASTEXITCODE"
        $jObj = $jRaw | ConvertFrom-Json
        Assert ($jObj.checks -contains 'SZA-PROF02') 'missing SZA-PROF02 in -ListChecks -Json'
    }
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "forwarder-collisions.tests: $script:passed passed, $script:failed failed"
if ($script:failed -gt 0) { exit 1 }
exit 0
