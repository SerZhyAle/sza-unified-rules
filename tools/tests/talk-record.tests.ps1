#requires -Version 7.0
<#
.SYNOPSIS
    Tests for tools/talk.ps1 (CANONR-1558): talk records in the canon ledger.

.DESCRIPTION
    Runs over a throwaway canon-shaped repository and a throwaway portfolio root in temp; the real registry and
    ledger are never read or written. Starts no agent. Every talk.ps1 call is made from a folder outside that
    repository, with SZA_PROJECT_ROOT pointing elsewhere, as a session of another project has it.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$HarnessRoot = Join-Path $SourceRoot 'tools\harness'
$talk = Join-Path $SourceRoot 'tools\talk.ps1'
$pwshExe = [Environment]::ProcessPath

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Assert-Equal($Actual, $Expected, [string] $Label) {
    if ("$Actual" -cne "$Expected") { throw "$Label`: expected '$Expected', got '$Actual'" }
}
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
function Write-Utf8([string] $Path, [string] $Text) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('talk-record-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$repo = Join-Path $scratch 'canon'
$elsewhere = Join-Path $scratch 'elsewhere'
$saved = @{}
foreach ($n in 'SZA_PROJECT_ROOT', 'SZA_PQ_NO_PROJECTION', 'SZA_PORTFOLIO_ROOT', 'SZA_TICKET_SOURCE') { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }

function Invoke-Talk([string[]] $Arguments, [string] $Root = $repo) {
    $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    $all = @('-NoProfile', '-File', $talk, '-CanonRoot', $Root) + $Arguments
    foreach ($a in $all) { $psi.ArgumentList.Add([string]$a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $psi.WorkingDirectory = $elsewhere
    $psi.Environment['SZA_PROJECT_ROOT'] = $elsewhere
    $proc = [Diagnostics.Process]::Start($psi)
    $o = $proc.StandardOutput.ReadToEndAsync()
    $e = $proc.StandardError.ReadToEndAsync()
    if (-not $proc.WaitForExit(60000)) { $proc.Kill($true); throw 'talk.ps1 timed out' }
    $proc.WaitForExit()
    return [pscustomobject]@{ code = $proc.ExitCode; out = $o.Result + $e.Result }
}
function Get-Rows([string] $Journal) {
    $path = Join-Path $repo "PLAN\$Journal"
    if (-not (Test-Path -LiteralPath $path)) { return }
    Get-Content -LiteralPath $path -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json }
}

try {
    Write-Utf8 (Join-Path $repo '.sza-profile.json') '{}'
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog.jsonl') ''
    [void][IO.Directory]::CreateDirectory($elsewhere)
    $env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'portfolio'
    $env:SZA_PQ_NO_PROJECTION = '1'
    # A pass's own robot source would charge the fixture's filings against the real throttle.
    $env:SZA_TICKET_SOURCE = $null

    $form = [IO.File]::ReadAllText((Join-Path $SourceRoot 'templates\talk-record.md'))
    $owner = 'Literal **Status:** Draft, cost $10, ёлка must stay verbatim.'
    $bodyFile = Join-Path $scratch 'body.md'
    Write-Utf8 $bodyFile ([regex]::new('(?m)^## [^\r\n]+').Replace($form, { param($m) "$($m.Value)`n`n$owner" }, 1))
    $thinFile = Join-Path $scratch 'thin.md'
    Write-Utf8 $thinFile '## Only one heading'

    $done = Invoke-Talk @('-Slug', 'watch-app', '-TextFile', $bodyFile, '-Outcome', 'dropped, nobody wears the watch')
    $open = Invoke-Talk @('-Slug', 'talk-paid-tier', '-TextFile', $bodyFile, '-Waiting', 'Sell it')

    Run-Case '1 a finished talk is archived with its outcome, the words kept' {
        Assert-Equal $done.code 0 "write failed: $($done.out)"
        $row = @(Get-Rows 'spec-catalog-archive.jsonl' | Where-Object name -CEQ 'talk-watch-app')
        Assert-Equal $row.Count 1 'archive row'
        Assert-Equal $row[0].status 'Archived' 'status'
        Assert-Equal $row[0].statusNote 'not needed: talk record - dropped, nobody wears the watch' 'reason'
        $text = [IO.File]::ReadAllText((Join-Path $repo $row[0].file))
        Assert-That $text.Contains('**Status:** Archived') 'mirrored status'
        Assert-That $text.Contains($owner) 'owner words verbatim'
    }

    Run-Case '2 a waiting talk stays in BlockQuestions with its question' {
        Assert-Equal $open.code 0 "write failed: $($open.out)"
        $row = @(Get-Rows 'spec-catalog.jsonl' | Where-Object name -CEQ 'talk-paid-tier')
        Assert-Equal $row.Count 1 'ledger row'
        Assert-Equal $row[0].status 'BlockQuestions' 'status'
        Assert-Equal $row[0].statusNote 'Q: Sell it?' 'note'
        Assert-That ([IO.File]::ReadAllText((Join-Path $repo $row[0].file)).Contains('- Q: Sell it?')) 'question block'
    }

    Run-Case '3 find sees open and archived records by word, yo folded' {
        $hit = Invoke-Talk @('-Find', 'ЕЛКА,nothing-here')
        Assert-Equal $hit.code 0 $hit.out
        Assert-That ($hit.out -match 'Archived\s+\S+\s+talk-watch-app') "archived record missing: $($hit.out)"
        Assert-That ($hit.out -match 'BlockQuestions\s+\S+\s+talk-paid-tier') "open record missing: $($hit.out)"
        $miss = Invoke-Talk @('-Find', 'zeppelin')
        Assert-That ($miss.code -eq 0 -and $miss.out -match 'no record mentions') "miss: $($miss.out)"
    }

    Run-Case '4 one topic is one record; a thin body and a foreign folder are refused' {
        $again = Invoke-Talk @('-Slug', 'watch-app', '-TextFile', $bodyFile, '-Outcome', 'again')
        Assert-Equal $again.code 3 "duplicate: $($again.out)"
        $thin = Invoke-Talk @('-Slug', 'thin', '-TextFile', $thinFile, '-Outcome', 'x')
        Assert-Equal $thin.code 2 "thin body: $($thin.out)"
        $foreign = Invoke-Talk @('-Find', 'x') -Root $elsewhere
        Assert-Equal $foreign.code 2 "foreign root: $($foreign.out)"
    }

    Run-Case '5 no picker offers a talk record, a Draft one included' {
        # The waiting record is moved to Draft by hand, as an answered quiz could; a plain Draft is the control.
        $ledger = Join-Path $repo 'PLAN\spec-catalog.jsonl'
        $today = Get-Date -Format 'yyyy-MM-dd'
        $rows = @(Get-Rows 'spec-catalog.jsonl')
        $rows[0].status = 'Draft'
        $rows[0].priority = 99
        $rows += [pscustomobject]@{ id = 'S0900'; name = 'control'; status = 'Draft'; priority = 0; file = 'PLAN/S0900_control.md'; created = $today; updated = "$today 10:00" }
        Write-Utf8 (Join-Path $repo 'PLAN\S0900_control.md') "# S0900_control`n`n**Status:** Draft`n"
        Write-Utf8 $ledger ((($rows | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join "`n") + "`n")

        $env:SZA_PROJECT_ROOT = $repo
        . (Join-Path $HarnessRoot '_profile.ps1')
        . (Join-Path $HarnessRoot 'spec_catalog\_lib.ps1')
        . (Join-Path $HarnessRoot 'spec_catalog\_auto-skip.ps1')
        . (Join-Path $HarnessRoot 'batch\_idle-runs.ps1')
        . (Join-Path $HarnessRoot 'spec_catalog\_portfolio-order.ps1')
        . (Join-Path $HarnessRoot 'spec_catalog\_rank-projection.ps1')
        $proj = Invoke-SpecNextRankProjection
        Assert-Equal $proj.selected.id 'S0900' 'selected'
        $skip = @($proj.auto_skipped | Where-Object id -CEQ $rows[0].id)
        Assert-Equal $skip.Count 1 'the Draft talk record is ranked first and skipped'
        Assert-Equal $skip[0].reason 'owner-gate' 'skip reason'
    }

    Run-Case '6 a waiting record is closed with its outcome' {
        $id = @(Get-Rows 'spec-catalog.jsonl' | Where-Object name -CEQ 'talk-paid-tier')[0].id
        $close = Invoke-Talk @('-Close', $id, '-Outcome', 'not sold')
        Assert-Equal $close.code 0 "close failed: $($close.out)"
        $row = @(Get-Rows 'spec-catalog-archive.jsonl' | Where-Object id -CEQ $id)
        Assert-Equal $row[0].statusNote 'not needed: talk record - not sold' 'reason'
    }
}
finally {
    foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    if ($KeepScratch) { Write-Host "scratch: $scratch" }
    else { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ("talk-record: {0} cases, {1} passed, {2} failed" -f $run, $passed, $failed)
if ($failed -gt 0 -or $run -eq 0) { exit 1 }
exit 0
