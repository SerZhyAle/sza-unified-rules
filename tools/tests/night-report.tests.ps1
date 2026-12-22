#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests of the night reporter and the night lines of pq brief (CANONR-0678), over throwaway folders.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$portfolio = Join-Path $root 'tools/harness/portfolio'
$reporter = Join-Path $portfolio 'night-report.ps1'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('night-report-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$project = Join-Path $scratch 'project'
New-Item -ItemType Directory -Path (Join-Path $project 'PLAN'), (Join-Path $scratch 'portfolio') -Force | Out-Null
$savedRoot = $env:SZA_PORTFOLIO_ROOT
$env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'portfolio'
. (Join-Path $portfolio 'lib/paths.ps1')
. (Join-Path $portfolio 'lib/night.ps1')

$run = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Reason) { if (-not $Condition) { throw $Reason } }
function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    try { & $Body; "PASS $Name" } catch { $script:failed++; "FAIL $Name - $($_.Exception.Message)" }
}

$ledger = Join-Path $project 'PLAN/spec-catalog.jsonl'
$draft = Join-Path $scratch 'draft.ps1'
Set-Content -LiteralPath $draft -Value @'
param($Project, $Slug, $TextFile, $Priority, $Complexity)
$ledger = Join-Path $Project 'PLAN/spec-catalog.jsonl'
$id = 'T-{0}' -f (@([IO.File]::ReadAllLines($ledger)).Count + 1)
Copy-Item -LiteralPath $TextFile -Destination (Join-Path $Project "PLAN/$id.md")
Add-Content -LiteralPath $ledger -Value (@{ id = $id; name = $Slug; status = 'Draft'; file = "PLAN/$id.md" } | ConvertTo-Json -Compress)
"drafted demo:$id file=PLAN/$id.md"
'@
function Send-Night([string[]]$Failing) {
    $file = Join-Path $scratch 'failing.txt'
    Set-Content -LiteralPath $file -Value $Failing
    $out = & $reporter -Action Report -Project demo -Verdict red -Check bugfix-night -FailureFile $file -ProjectRoot $project -DraftScript $draft
    Assert-That ($LASTEXITCODE -eq 0) "exit ${LASTEXITCODE}: $out"
}
function Get-Rows { @([IO.File]::ReadAllLines($ledger) | ForEach-Object { ConvertFrom-Json $_ }) }
function Read-Spec([string]$Id) { Get-Content -Raw -LiteralPath (Join-Path $project "PLAN/$Id.md") }

try {
    Test-Case 'a closed ticket gets no line: one new ticket, then updates' {
        Set-Content -LiteralPath $ledger -Value '{"id":"T-1","name":"bugfix-night","status":"Implemented","file":"PLAN/T-1.md"}'
        Set-Content -LiteralPath (Join-Path $project 'PLAN/T-1.md') -Value 'closed'
        Send-Night 'a', 'b'; Send-Night 'a', 'b', 'c'; Send-Night 'c', 'd'
        $rows = Get-Rows
        Assert-That ($rows.Count -eq 2) "rows: $($rows.Count)"
        Assert-That ($rows[1].name -ceq 'bugfix-night-2') $rows[1].name
        $text = Read-Spec 'T-2'
        Assert-That ($text -match 'Regression of T-1') 'the old ticket is not named'
        Assert-That ([regex]::Matches($text, '### Night run').Count -eq 2) 'two updates expected'
        Assert-That ((Read-Spec 'T-1').Trim() -ceq 'closed') 'the closed ticket changed'
    }
    Test-Case 'the same failing list adds nothing' {
        $before = Read-Spec 'T-2'
        Send-Night 'd', 'c'
        Assert-That ((Read-Spec 'T-2') -ceq $before) 'the ticket changed'
        Assert-That ((Get-Rows).Count -eq 2) 'a ticket was filed'
    }
    Test-Case 'a build log keeps only the real errors' {
        $log = Join-Path $scratch 'build.log'
        Set-Content -LiteralPath $log -Value '> Task :a:merge FAILED', 'ERROR: [color/x] duplicate', 'e: file:///A.kt:3:1 Unresolved reference ''y''.', 'e: file:///A.kt:3:1 Unresolved reference ''y''.', '* What went wrong:', 'Execution failed for task '':a:merge''.', '> [color/x] duplicate resources', '* Try:'
        Set-Content -LiteralPath $ledger -Value $null
        & $reporter -Action Report -Project demo -Verdict red -Check bugfix-build -LogFile $log -ProjectRoot $project -DraftScript $draft | Out-Null
        $text = Read-Spec ((Get-Rows)[-1].id)
        Assert-That ($text -match 'Failing \(2\)' -and $text -match 'Unresolved reference' -and $text -match 'duplicate resources' -and $text -notmatch '> Task') $text
    }
    Test-Case 'the brief names every watched project' {
        Remove-Item -LiteralPath (Get-PqPath -Kind nightly)
        & $reporter -Action Watch -Project never -ResultFile 'temp/none.json' | Out-Null
        & $reporter -Action Start -Project killed | Out-Null
        & $reporter -Action Report -Project fine | Out-Null
        $registry = [pscustomobject]@{ repos = @([pscustomobject]@{ key = 'never'; path = $project }) }
        $now = @(Get-PqNightLines $registry) -join "`n"
        $later = @(Get-PqNightLines $registry ([DateTimeOffset]::Now.AddHours(40))) -join "`n"
        Assert-That ($now -match '3 watched, 2 not green \(green: fine\)' -and $now -match 'never: never ran' -and $now -match 'killed: running since') $now
        Assert-That ($later -match 'killed: did not finish' -and $later -match 'fine: did not run since') $later
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $savedRoot
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}
"night-report.tests: $($run - $failed)/$run passed"
exit ([int]($failed -ne 0))
