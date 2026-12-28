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
$update = Join-Path $scratch 'update.ps1'
Set-Content -LiteralPath $update -Value @'
param($Id, $Status, $StatusNote)
$ErrorActionPreference = 'Stop'
if ($env:SZA_AGENT_ID -or $env:SZA_PASS_LEASE -or $env:CLAUDE_CODE_SESSION_ID) { throw 'session leaked' }
if ($Status -cne 'Broken' -or $StatusNote -notlike "Night check 'bugfix-night' still red (*): 2 failing") { throw $StatusNote }
$ledger = Join-Path $env:SZA_PROJECT_ROOT 'PLAN/spec-catalog.jsonl'
$row = Get-Content -LiteralPath $ledger | ConvertFrom-Json
if ($row.id -cne $Id -or $row.status -cnotin 'Implemented', 'Verified') { throw "unexpected candidate $Id" }
Move-Item -LiteralPath $row.file -Destination "PLAN/$Id.md"
$row.file = "PLAN/$Id.md"
$row.status = $Status
Set-Content -LiteralPath $ledger -Value ($row | ConvertTo-Json -Compress)
'@
function Close-Fix([string]$Status) {
    $rows = @(Get-Rows)
    $row = $rows[-1]
    $row.status = $Status
    $row | Add-Member -NotePropertyName updated -NotePropertyValue '2020-01-01 01:00' -Force
    $row.file = "PLAN/DONE/$($row.id).md"
    Move-Item -LiteralPath (Join-Path $project "PLAN/$($row.id).md") -Destination (Join-Path $project $row.file)
    $rows | ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content -LiteralPath $ledger
}
# Keep scratch state on disk but avoid a FileDO process per read, write and rename in the fast suite.
function Get-SzaFileDoText($Path, [switch]$PreserveEol) { [IO.File]::ReadAllText($Path) }
function Get-SzaFileDoTextLines($Path) { [IO.File]::ReadAllLines($Path) }
function Set-SzaFileDoText($Path, $Content, [switch]$Replace) { [IO.File]::WriteAllText($Path, $Content) }
function Move-SzaFileDoReplace($Source, $Destination) { [IO.File]::Move($Source, $Destination, $true) }
function New-SzaFileDoDirectory($Path, [switch]$Permanent) { [void][IO.Directory]::CreateDirectory($Path) }

function Send-Night([string[]]$Failing) {
    $file = Join-Path $scratch 'failing.txt'
    Set-Content -LiteralPath $file -Value $Failing
    $out = & $reporter -Action Report -Project demo -Verdict red -Check bugfix-night -FailureFile $file -ProjectRoot $project -DraftScript $draft -UpdateScript $update
    Assert-That ($LASTEXITCODE -eq 0) "exit ${LASTEXITCODE}: $out"
}
function Get-Rows { @([IO.File]::ReadAllLines($ledger) | ForEach-Object { ConvertFrom-Json $_ }) }
function Read-Spec([string]$Id) { Get-Content -Raw -LiteralPath (Join-Path $project "PLAN/$Id.md") }

try {
    New-Item -ItemType Directory -Path (Join-Path $project 'PLAN/DONE') | Out-Null
    Test-Case 'Start and oldTree retain the streak and the same failures reopen the moved ticket' {
        Set-Content -LiteralPath $ledger -Value $null
        & $reporter -Action Report -Project demo | Out-Null
        Send-Night 'a', 'b'
        Close-Fix Implemented
        $red = (Read-PqNight).rows.demo
        & $reporter -Action Start -Project demo | Out-Null
        & $reporter -Action Report -Project demo -Verdict oldTree | Out-Null
        $old = (Read-PqNight).rows.demo
        Assert-That ($old.state -ceq 'oldTree' -and $old.redSince -ceq $red.redSince -and $old.ticket -ceq 'T-1' -and
            $old.lastGreenAt -ceq $red.lastGreenAt -and ($old.failures -join ',') -ceq 'a,b') 'lost streak'
        Send-Night 'a', 'b'
        $rows = @(Get-Rows)
        Assert-That ($rows.Count -eq 1 -and $rows[0].status -ceq 'Broken' -and $rows[0].file -ceq 'PLAN/T-1.md') 'wrong ticket or path'
        $text = Read-Spec 'T-1'
        Assert-That ($text -match 'still red - reopened' -and $text -match 'New: 0, gone: 0. Failing now \(2\):' -and $text -match 'a\r?\nb') $text
    }
    Test-Case 'green ends the streak and the next regression gets one new ticket, then updates' {
        Close-Fix Implemented
        & $reporter -Action Report -Project demo | Out-Null
        $green = (Read-PqNight).rows.demo
        Assert-That ($green.lastGreenAt -and $green.lastGreenAt -ceq $green.at -and !$green.Contains('ticket') -and
            !$green.Contains('failures') -and !$green.Contains('redSince')) 'incorrect green state'
        $closed = Get-Content -Raw -LiteralPath (Join-Path $project 'PLAN/DONE/T-1.md')
        Send-Night 'a', 'b'; Send-Night 'a', 'b', 'c'; Send-Night 'c', 'd'
        $rows = Get-Rows
        Assert-That ($rows.Count -eq 2) "rows: $($rows.Count)"
        Assert-That ($rows[1].name -ceq 'bugfix-night-2') $rows[1].name
        $text = Read-Spec 'T-2'
        Assert-That ($text -match 'Regression of T-1') 'the old ticket is not named'
        Assert-That ([regex]::Matches($text, '### Night run').Count -eq 2) 'two updates expected'
        Assert-That ((Get-Content -Raw -LiteralPath (Join-Path $project 'PLAN/DONE/T-1.md')) -ceq $closed) 'the closed ticket changed'
    }
    Test-Case 'the same failing list adds nothing' {
        $before = Read-Spec 'T-2'
        Send-Night 'd', 'c'
        Assert-That ((Read-Spec 'T-2') -ceq $before) 'the ticket changed'
        Assert-That ((Get-Rows).Count -eq 2) 'a ticket was filed'
    }
    Test-Case 'an archived ticket in the active streak stays archived' {
        Close-Fix Archived
        Send-Night 'd', 'c'
        $rows = @(Get-Rows)
        Assert-That ($rows.Count -eq 3 -and $rows[1].status -ceq 'Archived' -and $rows[2].status -ceq 'Draft' -and $rows[2].name -ceq 'bugfix-night-3') 'archive was reopened'
    }
    Test-Case 'a legacy fix without nightly history reopens with the current failures' {
        Update-PqNight { param($doc) $doc.rows.Remove('demo') }
        Set-Content -LiteralPath $ledger -Value '{"id":"T-1","name":"bugfix-night","status":"Implemented","updated":"2020-01-01 01:00","file":"PLAN/DONE/T-1.md"}'
        Send-Night 'legacy-a', 'legacy-b'
        $rows = @(Get-Rows)
        Assert-That ($rows.Count -eq 1 -and $rows[0].status -ceq 'Broken' -and (Read-Spec 'T-1') -match 'New: 2, gone: 0') 'legacy fix lost'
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
    Test-Case 'red night lines show awaiting next night run when fix is closed and clear after green' {
        $nightlyPath = Get-PqPath -Kind nightly
        $ts = [DateTimeOffset]::Now.ToString('o')
        $registry = [pscustomobject]@{ repos = @([pscustomobject]@{ key = 'demo'; path = $project }) }

        # Open ticket: bare red line, no awaiting marker
        Set-Content -LiteralPath $ledger -Value '{"id":"T-10","name":"bugfix-night","status":"In Progress","file":"PLAN/T-10.md"}'
        $doc = @{ version = 1; watch = @{}; rows = @{ demo = @{ state = 'red'; at = $ts; redSince = $ts; ticket = 'T-10' } } }
        Set-Content -LiteralPath $nightlyPath -Value (ConvertTo-Json -InputObject $doc -Depth 6)
        $openLines = @(Get-PqNightLines $registry) -join "`n"
        Assert-That ($openLines -match 'demo: red since .+?, T-10$' -and $openLines -notmatch 'awaiting next night run') $openLines
        Assert-That (-not (Test-PqNightAwaitingNextRun -Row $doc.rows.demo -RepoPath $project)) 'open ticket must not be awaiting'

        # Implemented ticket: shows awaiting marker
        Set-Content -LiteralPath $ledger -Value '{"id":"T-10","name":"bugfix-night","status":"Implemented","file":"PLAN/T-10.md"}'
        $closedLines = @(Get-PqNightLines $registry) -join "`n"
        Assert-That ($closedLines -match 'demo: red since .+?, T-10 \(fix closed, awaiting next night run\)$') $closedLines
        Assert-That (Test-PqNightAwaitingNextRun -Row $doc.rows.demo -RepoPath $project) 'Implemented ticket must be awaiting'

        # Verified ticket also counts as awaiting; Archived does not
        Set-Content -LiteralPath $ledger -Value '{"id":"T-10","name":"bugfix-night","status":"Verified","file":"PLAN/T-10.md"}'
        Assert-That (Test-PqNightAwaitingNextRun -Row $doc.rows.demo -RepoPath $project) 'Verified ticket must be awaiting'
        Set-Content -LiteralPath $ledger -Value '{"id":"T-10","name":"bugfix-night","status":"Archived","file":"PLAN/T-10.md"}'
        Assert-That (-not (Test-PqNightAwaitingNextRun -Row $doc.rows.demo -RepoPath $project)) 'Archived ticket must not be awaiting'

        # Pure caller without -TicketStatus still prints bare red line
        $pure = Get-PqNightRowState $doc.rows.demo ([DateTimeOffset]::Now)
        Assert-That ($pure -match '^red since .+?, T-10$' -and $pure -notmatch 'awaiting next night run') $pure

        # Green run clears the red/awaiting line
        Set-Content -LiteralPath $ledger -Value '{"id":"T-10","name":"bugfix-night","status":"Implemented","file":"PLAN/T-10.md"}'
        $greenDoc = @{ version = 1; watch = @{}; rows = @{ demo = @{ state = 'green'; at = $ts } } }
        Set-Content -LiteralPath $nightlyPath -Value (ConvertTo-Json -InputObject $greenDoc -Depth 6)
        $greenLines = @(Get-PqNightLines $registry) -join "`n"
        Assert-That ($greenLines -match 'green: demo' -and $greenLines -notmatch 'awaiting next night run') $greenLines
        Assert-That (-not (Test-PqNightAwaitingNextRun -Row $greenDoc.rows.demo -RepoPath $project)) 'green row must not be awaiting'
    }
    Test-Case 'Get-PqNightTicketStatus respects profile paths.specsDir and paths.journal and fails soft' {
        $alt = Join-Path $scratch 'alt-project'
        New-Item -ItemType Directory -Path (Join-Path $alt 'specs') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $alt '.sza-profile.json') -Value '{"paths":{"specsDir":"specs"}}'
        Set-Content -LiteralPath (Join-Path $alt 'specs/spec-catalog.jsonl') -Value '{"id":"A-1","status":"Implemented"}', '{"id":"A-10","status":"Draft"}'
        Assert-That ((Get-PqNightTicketStatus -RepoPath $alt -TicketId 'A-1') -ceq 'Implemented') 'specsDir lookup failed'
        Assert-That ((Get-PqNightTicketStatus -RepoPath $alt -TicketId 'A-10') -ceq 'Draft') 'prefix id lookup failed'
        Set-Content -LiteralPath (Join-Path $alt '.sza-profile.json') -Value '{"paths":{"specsDir":"specs","journal":"specs/custom.jsonl"}}'
        Set-Content -LiteralPath (Join-Path $alt 'specs/custom.jsonl') -Value '{"id":"A-1","status":"Verified"}'
        Assert-That ((Get-PqNightTicketStatus -RepoPath $alt -TicketId 'A-1') -ceq 'Verified') 'journal override lookup failed'
        Assert-That ($null -eq (Get-PqNightTicketStatus -RepoPath (Join-Path $scratch 'missing') -TicketId 'A-1')) 'missing repo must return null'
        Assert-That ($null -eq (Get-PqNightTicketStatus -RepoPath $alt -TicketId 'MISSING')) 'missing ticket must return null'
    }
    Test-Case 'Get-PqInbox marks matching unbuilt ticket with awaitingNightRun' {
        . (Join-Path $portfolio 'lib/inbox.ps1')
        $nightlyPath = Get-PqPath -Kind nightly
        $ts = [DateTimeOffset]::Now.ToString('o')
        Set-Content -LiteralPath $ledger -Value '{"id":"T-10","name":"bugfix-night","status":"Implemented","priority":90,"file":"PLAN/T-10.md"}', '{"id":"T-11","name":"other","status":"Implemented","priority":50,"file":"PLAN/T-11.md"}'
        $doc = @{ version = 1; watch = @{}; rows = @{ demo = @{ state = 'red'; at = $ts; redSince = $ts; ticket = 'T-10' } } }
        Set-Content -LiteralPath $nightlyPath -Value (ConvertTo-Json -InputObject $doc -Depth 6)
        $registry = [pscustomobject]@{ repos = @([pscustomobject]@{ key = 'demo'; path = $project }) }
        $inbox = Get-PqInbox -Registry $registry
        $unbuilt = @($inbox.kinds.unbuilt.tickets)
        $t10 = @($unbuilt | Where-Object { $_.id -ceq 'T-10' })[0]
        $t11 = @($unbuilt | Where-Object { $_.id -ceq 'T-11' })[0]
        Assert-That ($null -ne $t10 -and $null -ne $t10.PSObject.Properties['awaitingNightRun'] -and $t10.awaitingNightRun -eq $true) 'T-10 must have awaitingNightRun = true'
        Assert-That ($null -ne $t11 -and $null -eq $t11.PSObject.Properties['awaitingNightRun']) 'T-11 must not have awaitingNightRun'
        # Fail-soft when nightly.json is malformed
        Set-Content -LiteralPath $nightlyPath -Value '{not valid json'
        $inboxBad = Get-PqInbox -Registry $registry
        $t10Bad = @($inboxBad.kinds.unbuilt.tickets | Where-Object { $_.id -ceq 'T-10' })[0]
        Assert-That ($null -ne $t10Bad -and $null -eq $t10Bad.PSObject.Properties['awaitingNightRun']) 'unreadable nightly.json must fail soft'
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $savedRoot
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}
"night-report.tests: $($run - $failed)/$run passed"
exit ([int]($failed -ne 0))