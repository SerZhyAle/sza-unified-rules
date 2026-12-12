#requires -Version 7.0
<#
.SYNOPSIS
    Offline unit and CLI tests for tools/store-watch.ps1, tools/daily-watch.ps1,
    tools/harness/portfolio/install-daily-routine.ps1, and pq brief daily-watch formatting (CANONR-0409).

.DESCRIPTION
    Cases (all offline, scratch directory under temp/daily-store-watch-tests):
      1. Channel discovery and deduplication across Play tracks, MS Store, VS Code, Chrome, Edge
      2. Pure parsers: ConvertFrom-SwPlayReviews, ConvertFrom-SwPlayErrorIssues,
         ConvertFrom-SwMsStoreCatalog, ConvertFrom-SwVsCodeGallery
      3. Alert detection (new review, crash/ANR growth, rating shift) and clean steady-state
      4. CLI store-watch.ps1 -Offline idempotency (changed=true -> changed=false, timestamp preserved)
      5. CLI store-watch.ps1 with Chrome snapshot merge (Partner Center reviews + crashes alert)
      6. CLI daily-watch.ps1 -Offline end-to-end (store + forum + state/report/portfolio summary)
      7. pq brief Format-PqDailyWatchBriefLine (clean vs alerts vs errors)
      8. install-daily-routine.ps1 -DryRun and invalid -At refusal
#>
[CmdletBinding()]
param([switch] $KeepScratch)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$storeWatchScript = Join-Path $repoRoot 'tools/store-watch.ps1'
$dailyWatchScript = Join-Path $repoRoot 'tools/daily-watch.ps1'
$installerScript = Join-Path $repoRoot 'tools/harness/portfolio/install-daily-routine.ps1'
$pqPathsLib = Join-Path $repoRoot 'tools/harness/portfolio/lib/paths.ps1'
$pqRegistryLib = Join-Path $repoRoot 'tools/harness/portfolio/lib/registry.ps1'
$pqBriefLib = Join-Path $repoRoot 'tools/harness/portfolio/lib/brief.ps1'

$scratch = Join-Path $repoRoot ("temp/daily-store-watch-tests-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path $scratch -Force

$passed = 0
$failed = 0

function Assert-Case {
    param([string] $Name, [scriptblock] $Body)
    try {
        & $Body
        Write-Output "PASS: $Name"
        $script:passed++
    } catch {
        Write-Output "FAIL: $Name - $($_.Exception.Message)"
        $script:failed++
    }
}

try {
    # Dot-source store-watch.ps1 for pure parser/helper tests
    . $storeWatchScript

    # Prepare synthetic channels.json fixture
    $ledgerDir = Join-Path $scratch 'sample-app/docs/releases'
    $null = New-Item -ItemType Directory -Path $ledgerDir -Force
    $channelsPath = Join-Path $ledgerDir 'channels.json'
    $channelsJson = @'
{
  "schema": "1",
  "packages": [
    { "id": "phone", "title": "Phone" },
    { "id": "desktop", "title": "Desktop" },
    { "id": "ext", "title": "Extension" }
  ],
  "channels": [
    { "key": "play-phone-internal", "channel": "play", "package": "phone", "id": "com.example.sampleapp", "track": "internal" },
    { "key": "play-phone-production", "channel": "play", "package": "phone", "id": "com.example.sampleapp", "track": "production" },
    { "key": "msstore", "channel": "msstore", "package": "desktop", "storeId": "9AAA1111BBBB" },
    { "key": "vscode", "channel": "vscode", "package": "ext", "id": "ExamplePub.sample-ext" },
    { "key": "chrome", "channel": "chrome", "package": "ext", "id": "abcdefghijklmnop" },
    { "key": "edge", "channel": "edge", "package": "ext", "id": "edge-ext-id" },
    { "key": "github", "channel": "github", "package": "desktop", "repo": "Example/Sample" }
  ]
}
'@
    [IO.File]::WriteAllText($channelsPath, $channelsJson, [Text.UTF8Encoding]::new($false))

    # Case 1: Discovery & deduplication
    Assert-Case '1. Channel discovery deduplicates shared Play applicationId and skips github' {
        $found = @(Get-SwDiscoveredChannels -ExplicitChannelsFiles @($channelsPath))
        if ($found.Count -ne 5) { throw "expected 5 store channels, got $($found.Count)" }
        $play = @($found | Where-Object { $_.kind -eq 'play' })
        if ($play.Count -ne 1) { throw "expected 1 deduplicated play channel, got $($play.Count)" }
        if ($play[0].channelKeys.Count -ne 2) { throw "expected 2 merged track keys, got $($play[0].channelKeys.Count)" }
        if (@($found | Where-Object { $_.kind -eq 'github' }).Count -ne 0) { throw 'github channel should not be in store channels' }
    }

    # Case 2: Pure parsers
    Assert-Case '2. Pure parsers extract Play reviews, Play errorIssues, MS Store catalog, VS Code gallery' {
        $revObj = @{
            reviews = @(
                @{
                    reviewId = 'rev-2'; authorName = 'Alice'
                    comments = @(
                        @{ userComment = @{ starRating = 5; text = "Great app!`nWorks well"; lastModified = @{ seconds = '1765500000' } } }
                    )
                },
                @{
                    reviewId = 'rev-1'; authorName = 'Bob'
                    comments = @(
                        @{ userComment = @{ starRating = 3; text = 'Needs fix'; lastModified = @{ seconds = '1765400000' } } },
                        @{ developerComment = @{ text = 'Fixed in next build' } }
                    )
                }
            )
        }
        $rev = ConvertFrom-SwPlayReviews -Response $revObj
        if ($rev.reviewCount -ne 2 -or $rev.unrepliedCount -ne 1 -or $rev.averageRating -ne 4 -or $rev.latestReviewId -ne 'rev-2') {
            throw "unexpected Play reviews parse: $($rev | ConvertTo-Json -Compress)"
        }

        $issObj = @{
            errorIssues = @(
                @{ name = 'apps/com.example/errorIssues/iss-1'; type = 'CRASH'; cause = 'NullPointerException'; location = 'Main.kt:42'; errorReportCount = 12; distinctUsers = 4; lastAppVersion = @{ versionCode = '105' } },
                @{ name = 'apps/com.example/errorIssues/iss-2'; type = 'ANR'; cause = 'Input dispatching timed out'; location = 'UiThread'; errorReportCount = 3; distinctUsers = 2; lastAppVersion = @{ versionCode = '105' } }
            )
        }
        $iss = ConvertFrom-SwPlayErrorIssues -Response $issObj
        if ($iss.errorIssueCount -ne 2 -or $iss.crashIssueCount -ne 1 -or $iss.anrIssueCount -ne 1 -or $iss.totalErrorEvents -ne 15 -or $iss.affectedUsers -ne 6) {
            throw "unexpected Play errorIssues parse: $($iss | ConvertTo-Json -Compress)"
        }

        $msObj = @{
            Products = @(
                @{ MarketProperties = @( @{ UsageData = @( @{ AggregateTimeSpan = 'AllTime'; AverageRating = 4.6; RatingCount = 14 } ) } ) }
            )
        }
        $ms = ConvertFrom-SwMsStoreCatalog -Response $msObj
        if (-not $ms.ok -or $ms.averageRating -ne 4.6 -or $ms.ratingCount -ne 14) {
            throw "unexpected MS Store parse: $($ms | ConvertTo-Json -Compress)"
        }

        $vsObj = @{
            results = @(
                @{ extensions = @( @{ statistics = @(
                    @{ statisticName = 'weightedRating'; value = 4.444 },
                    @{ statisticName = 'ratingcount'; value = 5 },
                    @{ statisticName = 'install'; value = 42 },
                    @{ statisticName = 'downloadCount'; value = 120 }
                ) } ) }
            )
        }
        $vs = ConvertFrom-SwVsCodeGallery -Response $vsObj
        if (-not $vs.ok -or $vs.averageRating -ne 4.44 -or $vs.ratingCount -ne 5 -or $vs.installs -ne 42) {
            throw "unexpected VS Code parse: $($vs | ConvertTo-Json -Compress)"
        }
    }

    # Case 3: Alert detection
    Assert-Case '3. Alert detection flags new reviews, growing crashes, and rating changes' {
        $prev = @(
            [pscustomobject]@{ id = 'play:com.ex'; repo = 'app'; latestReviewId = 'r1'; unrepliedCount = 0; reviewCount = 1; errorIssueCount = 1; crashIssueCount = 1; anrIssueCount = 0; totalErrorEvents = 5; affectedUsers = 2; averageRating = 4.5; ratingCount = 10 },
            [pscustomobject]@{ id = 'msstore:9AAA'; repo = 'win'; latestReviewId = ''; unrepliedCount = 0; reviewCount = 0; errorIssueCount = 0; crashIssueCount = 0; anrIssueCount = 0; totalErrorEvents = 0; affectedUsers = 0; averageRating = 4.0; ratingCount = 2 }
        )
        $cur = @(
            [pscustomobject]@{ id = 'play:com.ex'; repo = 'app'; latestReviewId = 'r2'; unrepliedCount = 1; reviewCount = 2; errorIssueCount = 1; crashIssueCount = 1; anrIssueCount = 0; totalErrorEvents = 9; affectedUsers = 3; averageRating = 4.5; ratingCount = 10 },
            [pscustomobject]@{ id = 'msstore:9AAA'; repo = 'win'; latestReviewId = ''; unrepliedCount = 0; reviewCount = 0; errorIssueCount = 0; crashIssueCount = 0; anrIssueCount = 0; totalErrorEvents = 0; affectedUsers = 0; averageRating = 4.5; ratingCount = 3 }
        )
        $al = @(Get-SwAlerts -CurrentItems $cur -PreviousItems $prev)
        $kinds = @($al | ForEach-Object kind)
        if ($kinds -notcontains 'new-review' -or $kinds -notcontains 'crash-or-anr' -or $kinds -notcontains 'rating-changed') {
            throw "expected new-review, crash-or-anr, rating-changed; got: $($kinds -join ', ')"
        }
        $steady = @(Get-SwAlerts -CurrentItems $cur -PreviousItems $cur)
        if ($steady.Count -ne 0) { throw "expected 0 alerts on identical snapshot, got $($steady.Count)" }
    }

    # Case 4 & 5: CLI store-watch.ps1 -Offline idempotency + Chrome snapshot merge (in-process via scriptblock)
    $statePath = Join-Path $scratch 'store-state.json'
    $snapPath = Join-Path $scratch 'chrome-snap.json'
    $snapJson = @'
{
  "items": [
    {
      "id": "msstore:9AAA1111BBBB",
      "state": "ok",
      "averageRating": 4.2,
      "ratingCount": 5,
      "reviewCount": 2,
      "unrepliedCount": 1,
      "errorIssueCount": 1,
      "crashIssueCount": 1,
      "detail": "Partner Center Chrome check"
    }
  ]
}
'@
    [IO.File]::WriteAllText($snapPath, $snapJson, [Text.UTF8Encoding]::new($false))

    Assert-Case '4. CLI store-watch.ps1 -Offline writes once and is idempotent on repeat' {
        $out1 = & $storeWatchScript -ChannelsJsonPath $channelsPath -StatePath $statePath -Offline -Json
        $j1 = ($out1 -join "`n") | ConvertFrom-Json
        if (-not $j1.changed -or -not $j1.stateSaved -or $j1.channelCount -ne 5) {
            throw "unexpected first run: changed=$($j1.changed) saved=$($j1.stateSaved) count=$($j1.channelCount)"
        }
        $ts1 = (Get-Item -LiteralPath $statePath).LastWriteTimeUtc
        Start-Sleep -Milliseconds 20
        $out2 = & $storeWatchScript -ChannelsJsonPath $channelsPath -StatePath $statePath -Offline -Json
        $j2 = ($out2 -join "`n") | ConvertFrom-Json
        $ts2 = (Get-Item -LiteralPath $statePath).LastWriteTimeUtc
        if ($j2.changed -or $j2.stateSaved -or $ts1 -ne $ts2) {
            throw "second run was not idempotent: changed=$($j2.changed) saved=$($j2.stateSaved)"
        }
    }

    Assert-Case '5. Chrome snapshot merges Partner Center reviews/crashes and raises alerts' {
        $out3 = & $storeWatchScript -ChannelsJsonPath $channelsPath -StatePath $statePath -ChromeSnapshotPath $snapPath -Offline -Json
        $j3 = ($out3 -join "`n") | ConvertFrom-Json
        if (-not $j3.changed -or $j3.unrepliedTotal -ne 1 -or $j3.errorIssuesTotal -ne 1 -or $j3.alertCount -lt 2) {
            throw "snapshot alerts missing: unreplied=$($j3.unrepliedTotal) issues=$($j3.errorIssuesTotal) alerts=$($j3.alertCount)"
        }
    }

    # Case 6: daily-watch.ps1 -Offline end-to-end
    Assert-Case '6. daily-watch.ps1 -Offline orchestrates store watch and writes summary + digest' {
        $dwStoreState = Join-Path $scratch 'dw-store.json'
        $dwState = Join-Path $scratch 'dw-state.json'
        $dwReport = Join-Path $scratch 'dw-report.md'
        $dwPortfolio = Join-Path $scratch 'dw-portfolio-summary.json'
        $out = & $dailyWatchScript `
            -StoreChannelsJsonPath $channelsPath `
            -StoreStatePath $dwStoreState `
            -StatePath $dwState `
            -ReportPath $dwReport `
            -PortfolioSummaryPath $dwPortfolio `
            -SkipForumWatch -SkipReleaseProbe -SkipExternalBlocks -Offline -Json
        $j = ($out -join "`n") | ConvertFrom-Json
        if (-not $j.stateSaved -or -not $j.reportSaved -or -not (Test-Path -LiteralPath $dwPortfolio)) {
            throw "expected state, report, and portfolio summary files written"
        }
        $outRepeat = & $dailyWatchScript `
            -StoreChannelsJsonPath $channelsPath `
            -StoreStatePath $dwStoreState `
            -StatePath $dwState `
            -ReportPath $dwReport `
            -PortfolioSummaryPath $dwPortfolio `
            -SkipForumWatch -SkipReleaseProbe -SkipExternalBlocks -Offline -Json
        $jr = ($outRepeat -join "`n") | ConvertFrom-Json
        if ($jr.changed -or $jr.stateSaved) {
            throw "expected repeat daily-watch run to be NO_CHANGE"
        }
    }

    # Case 7: pq brief formatting
    Assert-Case '7. Format-PqDailyWatchBriefLine formats clean and alert states accurately' {
        . $pqPathsLib
        . $pqRegistryLib
        . $pqBriefLib
        $cleanLine = Format-PqDailyWatchBriefLine ([pscustomobject]@{
            checkedDate = '2026-12-12'; alertCount = 0; unrepliedReviews = 0; errorIssues = 0; forumAlerts = 0; errorCount = 0
        })
        if ($cleanLine -cne 'Daily watch (2026-12-12): clean') { throw "unexpected clean line: $cleanLine" }

        $alertLine = Format-PqDailyWatchBriefLine ([pscustomobject]@{
            checkedDate = '2026-12-12'; alertCount = 3; unrepliedReviews = 2; errorIssues = 1; forumAlerts = 0; errorCount = 1
        })
        if ($alertLine -notmatch '3 alert\(s\)' -or $alertLine -notmatch '2 unreplied review\(s\)' -or $alertLine -notmatch '1 crash/ANR issue\(s\)' -or $alertLine -notmatch 'errors: 1') {
            throw "unexpected alert line: $alertLine"
        }
    }

    # Case 8: install-daily-routine.ps1 -DryRun and invalid -At refusal
    Assert-Case '8. install-daily-routine.ps1 supports -DryRun and rejects malformed -At' {
        $dry = & $installerScript -DryRun -At '09:30' *>&1
        if ($LASTEXITCODE -ne 0) { throw "DryRun exited $LASTEXITCODE" }
        if (($dry -join ' ') -notmatch '09:30') { throw "DryRun did not print schedule time" }

        $bad = & $installerScript -DryRun -At '25:99' *>&1
        if ($LASTEXITCODE -ne 2) { throw "expected exit 2 for bad -At, got $LASTEXITCODE" }
    }
} finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Output ("daily-store-watch: {0} passed, {1} failed" -f $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
