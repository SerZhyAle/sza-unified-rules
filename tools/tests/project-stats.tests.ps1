#requires -Version 7.0
<#
.SYNOPSIS
    Regression cases for tools/project-stats.py.
.DESCRIPTION
    Builds a sandbox portfolio (git repository, plain folder, missing folder) in a throwaway folder
    under the system temp directory.
    Cases:
      1  classes, line counts, ignored and binary files, ledger tickets, skipped projects
      2  documentation lines round to the nearest 100
      3  a same-day run replaces that day only and keeps the older day
      4  without a ledger the ticket files are counted; without PLAN tickets are unknown
      5  a known KLOC value with the default rate, and with a configured rate and currency
      6  without a release ledger or a commit the milestone dates are unknown
      7  milestone dates come from the first commit and the earliest and latest live ledger rows
      8  a missing registry, a bad argument and a bad config exit 2; an unreadable history exits 1 and is left as it was
     12  without a release ledger the publication dates come from the version tags only
     10  markup, stylesheet and resource lines do not enter the estimate
      9  a two-day, two-project history renders offline: both projects, totals, method note, escaping, dashes
     11  every project reaches the page script with one value per day
     13  --backfill rebuilds past ticket numbers from the ledger dates and never replaces a collected day
     14  language breakdown, commit metrics, lastCommit, and publicationSource reach snapshot and page data
     15  --backfill rebuilds past file and line numbers from the last commit of each day
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script = Join-Path ([IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))) 'tools\project-stats.py'
$python = (Get-Command python, py -ErrorAction SilentlyContinue | Select-Object -First 1).Source
$failed = 0

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Run-Case([string]$Name, [scriptblock]$Body) {
    try {
        & $Body
        Write-Host "CASE  $Name ... PASS"
    }
    catch {
        $script:failed++
        Write-Host "CASE  $Name ... FAIL: $($_.Exception.Message)"
    }
}

function Set-File([string]$Path, [string]$Content) {
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, $Content)
}

function Invoke-Stats {
    $out = & $python $script --portfolio-root $portfolio --json
    Assert-That ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE"
    $out | ConvertFrom-Json
}

function Get-Snapshot([string]$Key, [string]$Day) {
    (Get-Content -Raw $historyPath | ConvertFrom-Json -AsHashtable -DateKind String).projects[$Key][$Day]
}

function Get-PageData {
    $page = Get-Content -Raw (Join-Path $portfolio 'reports\project-stats.html')
    [regex]::Match($page, '(?s)id="stats-data">(.*?)</script>').Groups[1].Value | ConvertFrom-Json -AsHashtable -DateKind String
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('project-stats-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolio = Join-Path $scratch 'portfolio'
$repo = Join-Path $scratch 'alpha'
$plain = Join-Path $scratch 'plain'
$historyPath = Join-Path $portfolio 'reports\project-stats-history.json'

try {
    Set-File (Join-Path $repo 'src\app.py') "a`nb`nc`n"
    Set-File (Join-Path $repo 'web\index.html') "<p>`n</p>"
    Set-File (Join-Path $repo 'src\blob.c') "a`0b`n"
    Set-File (Join-Path $repo 'tools\run.py') "x`n"
    Set-File (Join-Path $repo 'package.json') "{}`n"
    Set-File (Join-Path $repo 'README.md') ("line`n" * 149)
    Set-File (Join-Path $repo 'logo.png') 'png'
    Set-File (Join-Path $repo '.gitignore') "out/`nPLAN/`n"
    Set-File (Join-Path $repo 'out\built.js') "ignored`n"
    Set-File (Join-Path $repo 'PLAN\spec-catalog.jsonl') "{`"id`":`"A-1`",`"status`":`"Draft`"}`n{`"id`":`"A-2`",`"status`":`"Implemented`"}`n"
    Set-File (Join-Path $repo 'PLAN\spec-catalog-archive.jsonl') "{`"id`":`"A-3`",`"status`":`"Archived`"}`n"
    & git -C $repo init -q
    $null = [IO.Directory]::CreateDirectory($plain)
    $rows = @{ alpha = $repo; plain = $plain; gone = (Join-Path $scratch 'gone') }.GetEnumerator() |
        ForEach-Object { @{ key = $_.Key; path = $_.Value } }
    Set-File (Join-Path $portfolio 'repos.json') (@{ repos = @($rows) } | ConvertTo-Json -Depth 4)

    $day = $null
    Run-Case '1 classes and skipped projects' {
        $summary = Invoke-Stats
        $script:day = $summary.day
        Assert-That ((@($summary.projects) -join ',') -eq 'alpha') 'projects'
        Assert-That ((@($summary.skipped.key | Sort-Object) -join ',') -eq 'gone,plain') 'skipped'
        Assert-That ($summary.history -eq $historyPath) 'history path'
        $s = Get-Snapshot alpha $day
        $actual = "$($s.codeFiles) $($s.harnessFiles) $($s.codeLines) $($s.docLines) $($s.ticketsTotal) $($s.ticketsClosed) $($s.ticketsArchived)"
        Assert-That ($actual -eq '3 3 5 100 3 2 1') "snapshot $actual"
    }

    Run-Case '2 rounding to 100' {
        Set-File (Join-Path $repo 'README.md') ("line`n" * 150)
        $null = Invoke-Stats
        Assert-That ((Get-Snapshot alpha $day).docLines -eq 200) '150 lines must give 200'
    }

    Run-Case '3 same day replaced, older day kept' {
        $history = Get-Content -Raw $historyPath | ConvertFrom-Json -AsHashtable -DateKind String
        $history.projects.alpha['2000-01-01'] = @{ codeLines = 7 }
        Set-File $historyPath ($history | ConvertTo-Json -Depth 6)
        Set-File (Join-Path $repo 'src\app.py') "a`n"
        $null = Invoke-Stats
        $days = (Get-Content -Raw $historyPath | ConvertFrom-Json -AsHashtable -DateKind String).projects.alpha
        Assert-That ($days.Count -eq 2) "days $($days.Count)"
        Assert-That ($days['2000-01-01'].codeLines -eq 7) 'older day'
        Assert-That ($days[$day].codeLines -eq 3) 'same day'
    }

    Run-Case '13 backfill from the ledger dates' {
        $ledger = Join-Path $repo 'PLAN\spec-catalog.jsonl'
        $before = Get-Content -Raw $ledger
        $today = [datetime]::ParseExact($day, 'yyyy-MM-dd', $null)
        $d = 0..4 | ForEach-Object { $today.AddDays(-$_).ToString('yyyy-MM-dd') }
        # Closed by its last update, by the change before its shipment, by closed_at; A-7 is open.
        Set-File $ledger (@(
                @{ id = 'A-3'; status = 'Implemented'; created = $d[4]; updated = "$($d[2]) 10:00" }
                @{ id = 'A-5'; status = 'Archived'; created = $d[3]; updated = "$($d[0]) 10:00"; shipments = @(@{ changed = "$($d[3].Substring(2)) 09:00" }) }
                @{ id = 'A-6'; status = 'Verified'; created = $d[3]; updated = "$($d[0]) 10:00"; closed_at = $d[1] }
                @{ id = 'A-7'; status = 'Draft'; created = $d[2]; updated = "$($d[2]) 10:00" }
            ) | ForEach-Object { $_ | ConvertTo-Json -Compress -Depth 4 } | Join-String -Separator "`n")
        Remove-Item (Join-Path $repo 'PLAN\spec-catalog-archive.jsonl')
        $history = Get-Content -Raw $historyPath | ConvertFrom-Json -AsHashtable -DateKind String
        $history.projects.alpha[$d[1]] = @{ ticketsTotal = 99; ticketsClosed = 9 }
        Set-File $historyPath ($history | ConvertTo-Json -Depth 6)
        $null = & $python $script --portfolio-root $portfolio --backfill $today.AddDays(-5).ToString('yyyy-MM-dd')
        Assert-That ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE"
        $days = (Get-Content -Raw $historyPath | ConvertFrom-Json -AsHashtable -DateKind String).projects.alpha
        $actual = ($d[4], $d[3], $d[2], $d[1] | ForEach-Object { "$($days[$_].ticketsTotal)/$($days[$_].ticketsClosed)" }) -join ' '
        Assert-That ($actual -eq '1/0 3/1 4/2 99/9') "tickets by day: $actual"
        Assert-That ($days[$d[4]].ticketsArchived -eq 0 -and $days[$d[3]].ticketsArchived -eq 1) "archived backfill: $($days[$d[4]].ticketsArchived)/$($days[$d[3]].ticketsArchived)"
        Assert-That (-not $days.Contains($today.AddDays(-5).ToString('yyyy-MM-dd'))) 'day before the first ticket'
        Assert-That ($days[$d[4]].source -eq 'tickets' -and -not $days[$d[4]].Contains('codeLines')) 'mark of a rebuilt day'
        Assert-That (((Get-PageData).rebuilt -join ' ') -eq "$($d[4]) $($d[2])") 'rebuilt span on the page'
        Set-File $ledger $before
    }

    Run-Case '15 backfill of files and lines from git history' {
        $old = Join-Path $scratch 'past'
        $root = Join-Path $scratch 'past-portfolio'
        Set-File (Join-Path $root 'repos.json') (@{ repos = @(@{ key = 'past'; path = $old }) } | ConvertTo-Json -Depth 4)
        $null = [IO.Directory]::CreateDirectory($old)
        & git -C $old init -q
        $today = [datetime]::ParseExact($day, 'yyyy-MM-dd', $null)
        $d = 0..4 | ForEach-Object { $today.AddDays(-$_).ToString('yyyy-MM-dd') }
        $commit = {
            param([string]$On)
            $env:GIT_COMMITTER_DATE = "${On}T12:00:00+00:00"
            try {
                & git -C $old add -A
                & git -C $old -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=none commit -q -m c
                Assert-That ($LASTEXITCODE -eq 0) 'fixture commit'
            }
            finally { Remove-Item Env:GIT_COMMITTER_DATE }
        }
        Set-File (Join-Path $old 'a.py') "1`n2`n"
        & $commit $d[3]
        Set-File (Join-Path $old 'b.py') "1`n2`n3`n"
        Set-File (Join-Path $old 'notes.md') ("x`n" * 100)
        & $commit $d[1]
        Set-File (Join-Path $old 'uncommitted.py') "1`n"
        $null = & $python $script --portfolio-root $root --backfill $d[4]
        Assert-That ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE"
        $days = (Get-Content -Raw (Join-Path $root 'reports\project-stats-history.json') | ConvertFrom-Json -AsHashtable -DateKind String).projects.past
        Assert-That (-not $days.Contains($d[4])) 'day before the first commit'
        $actual = ($d[3], $d[2], $d[1], $d[0] | ForEach-Object { "$($days[$_].codeFiles)/$($days[$_].codeLines)/$($days[$_].docLines)" }) -join ' '
        Assert-That ($actual -eq '1/2/0 1/2/0 2/5/100 3/6/100') "files by day: $actual"
        Assert-That ($days[$d[2]].source -eq 'tickets' -and $days[$d[2]].estimates.personHours -gt 0) 'rebuilt mark and estimate'
    }

    Run-Case '4 tickets without a ledger' {
        Remove-Item (Join-Path $repo 'PLAN\*.jsonl')
        Set-File (Join-Path $repo 'PLAN\A-0001_one.md') "**Status:** Draft`n"
        Set-File (Join-Path $repo 'PLAN\DONE\A-0002_two.md') "**Status:** Verified`n"
        Set-File (Join-Path $repo 'PLAN\README.md') "no ticket`n"
        $null = Invoke-Stats
        $s = Get-Snapshot alpha $day
        Assert-That ("$($s.ticketsTotal) $($s.ticketsClosed)" -eq '2 1') 'ticket files'
        Remove-Item -Recurse -Force (Join-Path $repo 'PLAN')
        $null = Invoke-Stats
        $s = Get-Snapshot alpha $day
        Assert-That ($null -eq $s.ticketsTotal -and $null -eq $s.ticketsClosed) 'unknown without PLAN'
    }

    Run-Case '5 estimates' {
        Set-File (Join-Path $repo 'src\app.py') ("x`n" * 1000)
        $summary = Invoke-Stats
        $s = Get-Snapshot alpha $day
        Assert-That ($s.sourceLines -eq 1000) "fixture is not 1 KLOC: $($s.sourceLines)"
        $e = $s.estimates
        $actual = "$($e.kind) $($e.personHours) $($e.cost) $($e.hourlyRate) $($e.currency)"
        Assert-That ($actual -eq 'model-estimate 364.8 14592 40 USD') "default rate: $actual"
        Assert-That ($summary.estimates.alpha.kind -eq 'model-estimate') 'label in JSON output'
        Set-File (Join-Path $portfolio 'project-stats.json') '{"hourlyRate": 100, "currency": "EUR"}'
        $summary = Invoke-Stats
        $e = (Get-Snapshot alpha $day).estimates
        $actual = "$($e.personHours) $($e.cost) $($e.currency) $($summary.estimates.alpha.cost)"
        Assert-That ($actual -eq '364.8 36480 EUR 36480') "configured rate: $actual"
    }

    Run-Case '10 markup left out of the estimate' {
        $markup = 'web\big.html', 'res\values\strings.xml', 'web\site.css'
        foreach ($name in $markup) { Set-File (Join-Path $repo $name) ("<x/>`n" * 500) }
        try {
            $null = Invoke-Stats
            $s = Get-Snapshot alpha $day
            $actual = "$($s.codeLines) $($s.sourceLines) $($s.estimates.personHours)"
            Assert-That ($actual -eq '2502 1000 364.8') "markup: $actual"
        }
        finally { foreach ($name in $markup) { Remove-Item (Join-Path $repo $name) } }
    }

    Run-Case '6 no ledger, no commit' {
        $m = (Get-Snapshot alpha $day).milestones
        Assert-That ($null -eq $m.created -and $null -eq $m.firstPublished -and $null -eq $m.lastPublished) 'must be unknown'
    }

    Run-Case '7 milestone dates' {
        $env:GIT_COMMITTER_DATE = '2020-03-04T12:00:00+00:00'
        try {
            & git -C $repo -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=none commit -q --allow-empty -m first
            Assert-That ($LASTEXITCODE -eq 0) 'fixture commit'
        }
        finally { Remove-Item Env:GIT_COMMITTER_DATE }
        $ledger = Join-Path $repo 'docs\releases\history.jsonl'
        Set-File $ledger "{`"at`":`"2022-01-01T10:00:00+00:00`",`"state`":`"submitted`"}`n"
        $null = Invoke-Stats
        $m = (Get-Snapshot alpha $day).milestones
        Assert-That ($m.created -eq '2020-03-04' -and $null -eq $m.firstPublished) 'no live row'
        $rows = '2024-05-06T10:00:00+02:00', '2023-02-03T10:00:00Z', '2025-07-08T10:00:00+01:00' |
            ForEach-Object { "{`"at`":`"$_`",`"state`":`"live`"}" }
        [IO.File]::AppendAllText($ledger, (($rows -join "`n") + "`nnot json`n"))
        $null = Invoke-Stats
        $m = (Get-Snapshot alpha $day).milestones
        $actual = "$($m.created) $($m.firstPublished) $($m.lastPublished)"
        Assert-That ($actual -eq '2020-03-04 2023-02-03 2025-07-08') "dates: $actual"
    }

    Run-Case '12 publication dates from tags' {
        Remove-Item (Join-Path $repo 'docs\releases\history.jsonl')
        $id = '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', '-c', 'tag.gpgsign=false'
        & git -C $repo tag nightly
        & git -C $repo tag v9.9-rc1
        $null = Invoke-Stats
        $m = (Get-Snapshot alpha $day).milestones
        Assert-That ($null -eq $m.firstPublished -and $null -eq $m.publicationSource) 'non-version tags'
        # A lightweight tag carries the commit date, an annotated one the tag date.
        & git -C $repo tag release/v1.0.0
        $env:GIT_COMMITTER_DATE = '2021-06-07T12:00:00+00:00'
        try { & git -C $repo @id tag -a desktop-v2.0 -m two }
        finally { Remove-Item Env:GIT_COMMITTER_DATE }
        $null = Invoke-Stats
        $m = (Get-Snapshot alpha $day).milestones
        $actual = "$($m.firstPublished) $($m.lastPublished) $($m.publicationSource)"
        Assert-That ($actual -eq '2020-03-04 2021-06-07 tags') "tag dates: $actual"
        $page = Get-Content -Raw (Join-Path $portfolio 'reports\project-stats.html')
        Assert-That ($page.Contains('2021-06-07 <span class="tag">(tag)</span>')) 'tag mark on the page'
    }

    Run-Case '14 languages and commit metrics' {
        $s = Get-Snapshot alpha $day
        Assert-That ($s.languages.py -eq 1000 -and $s.languages.html -eq 2) "languages: $($s.languages | ConvertTo-Json -Compress)"
        Assert-That ($s.commitsTotal -eq 1 -and $s.commits30d -eq 0) "commits: $($s.commitsTotal)/$($s.commits30d)"
        Assert-That ($s.milestones.lastCommit -eq '2020-03-04') "lastCommit: $($s.milestones.lastCommit)"
        $pdata = (Get-PageData).projects | Where-Object { $_.key -eq 'alpha' }
        Assert-That ($pdata.publicationSource -eq 'tags') "publicationSource: $($pdata.publicationSource)"
        Assert-That ($pdata.lastCommit -eq '2020-03-04') "page lastCommit: $($pdata.lastCommit)"
        Assert-That ($pdata.languages.py -eq 1000) "page languages.py: $($pdata.languages.py)"
    }

    Run-Case '8 exit codes' {
        Set-File (Join-Path $portfolio 'project-stats.json') '{"hourlyRate": "much"}'
        $null = & $python $script --portfolio-root $portfolio 2>&1
        Assert-That ($LASTEXITCODE -eq 2) "bad config: $LASTEXITCODE"
        Remove-Item (Join-Path $portfolio 'project-stats.json')
        $null = & $python $script --portfolio-root (Join-Path $scratch 'nowhere') 2>&1
        Assert-That ($LASTEXITCODE -eq 2) "missing registry: $LASTEXITCODE"
        $null = & $python $script --bogus 2>&1
        Assert-That ($LASTEXITCODE -eq 2) "bad argument: $LASTEXITCODE"
        Set-File $historyPath 'broken'
        $null = & $python $script --portfolio-root $portfolio 2>&1
        Assert-That ($LASTEXITCODE -eq 1) "unreadable history: $LASTEXITCODE"
        Assert-That ((Get-Content -Raw $historyPath) -eq 'broken') 'history touched'
    }

    Run-Case '9 offline report' {
        $report = Join-Path $portfolio 'reports\project-stats.html'
        $full = @{
            codeFiles = 3; harnessFiles = 2; codeLines = 1000; sourceLines = 800; docLines = 100
            commitsTotal = 5; commits30d = 2; ticketsTotal = 4; ticketsClosed = 1; ticketsArchived = 1
            languages = @{ py = 600; html = 400 }
            milestones = @{ created = '2020-03-04'; firstPublished = $null; lastPublished = $null; lastCommit = '2026-01-02'; publicationSource = 'tags' }
            estimates = @{ personHours = 364.8; cost = 14592; hourlyRate = 40; currency = 'USD' }
        }
        $history = @{ schema = 1; projects = @{
                'al<pha' = @{ '2026-01-01' = $full; '2026-01-02' = $full }
                beta     = @{ '2026-01-01' = @{ codeLines = 500 } }
            }
        }
        Set-File $historyPath ($history | ConvertTo-Json -Depth 6)
        Set-File (Join-Path $portfolio 'repos.json') (@{ repos = @(@{ key = 'beta'; path = 'C:\a&b' }) } | ConvertTo-Json -Depth 4)
        $null = & $python $script --portfolio-root $portfolio --render-only
        Assert-That ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE"
        $page = Get-Content -Raw $report
        foreach ($text in 'al&lt;pha', 'beta', 'C:\a&amp;b', 'id="totals"', 'Basic COCOMO', 'Hourly rate: 40 USD') {
            Assert-That ($page.Contains($text)) "missing: $text"
        }
        Assert-That (-not $page.Contains('al<pha')) 'unescaped name'
        Assert-That ($page -notmatch 'https?://|<script[^>]*\ssrc|<link|@@') 'external reference'
        $totals = [regex]::Match($page, '<tr id="totals">.*?</tr>').Value -replace '<th.*?</th>' -replace '</td>', '|' -replace '<[^>]+>', ''
        Assert-That ($totals -eq '-|-|-|-|3|2|100|1,500|800|5|4|3|25%|365|14,592|') "totals: $totals"
        $data = Get-PageData
        Assert-That (($data.projects[1].series.codeLines -join ' ') -eq '500 500') 'carried-forward value'
        Assert-That ($data.projects[0].key -eq 'al<pha' -and $null -eq $data.rebuilt) 'page data'
        Assert-That ($data.projects[0].publicationSource -eq 'tags' -and $data.projects[0].languages.py -eq 600) 'page languages and source'
        Assert-That (($data.projects[0].series.ticketsArchived -join ' ') -eq '1 1') 'page ticketsArchived series'
        Assert-That ($page.Contains('id="ticketFlow"')) 'missing ticketFlow section'
        Remove-Item $historyPath
        $null = & $python $script --portfolio-root $portfolio --render-only 2>&1
        Assert-That ($LASTEXITCODE -eq 2) "missing history: $LASTEXITCODE"
    }

    Run-Case '11 every project in the page data' {
        $projects = @{}
        foreach ($i in 1..11) { $projects["p$i"] = @{ '2026-01-01' = @{ codeLines = $i }; '2026-01-02' = @{ codeLines = $i * 1000 } } }
        Set-File $historyPath (@{ schema = 1; projects = $projects } | ConvertTo-Json -Depth 6)
        $null = & $python $script --portfolio-root $portfolio --render-only
        Assert-That ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE"
        $rows = (Get-PageData).projects
        Assert-That ($rows.Count -eq 11) "projects $($rows.Count)"
        foreach ($row in $rows) {
            $i = [int]$row.key.Substring(1)
            Assert-That (($row.series.codeLines -join ' ') -eq "$i $($i * 1000)") "series of $($row.key)"
        }
    }
}
finally {
    if ($KeepScratch) { Write-Host "scratch: $scratch" }
    elseif (Test-Path $scratch) { Remove-Item -Recurse -Force $scratch }
}

if ($failed) { exit 1 }
exit 0
