#requires -Version 7.0
<#
.SYNOPSIS
    Unit and offline CLI tests for tools/forum-thread-watcher.ps1 (CANONR-0404):
      1. Inventory merge & deduplication across pq releases JSON, promo-weekly report, and 4PDA ledger.
      2. Per-venue parsers (DEV.to API, Hsoub I/O HTML & pending-mod, Ru-Board browser check & topic,
         4PDA 403 & 404, Reddit JS gate, 429, and shreddit-post comment-count).
      3. Idempotency: first offline CLI run writes state (changed=true); second identical run reports
         changed=false without touching the state file on disk.
      4. Attended Chrome snapshot on Ru-Board detects new user comment and writes a ru triage draft
         routed to auto-reply-attended-chrome.
      5. Moderator comment on 4PDA and ambiguous question on Hsoub I/O both route to escalate-owner (O).
      6. New comment on DEV.to or Reddit routes to draft-for-owner (O).
      7. Moderation state transition (pending-mod -> ok) triggers moderation-change and updates state.
      8. Gmail fallback (stubbed alerts persisted and deduplicated across runs; unauthenticated CLI
         degrades cleanly with exit 0), missing input exits 2, -Help exits 0, HTTP 404 exits 1.

    Takes -KeepScratch to leave the throwaway folder for inspection.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$SourceRoot = (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent)
$WatcherPath = Join-Path $SourceRoot 'tools/forum-thread-watcher.ps1'

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Reason) {
    if (-not $Condition) { throw $Reason }
}
function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    } catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
        Write-Host "      $($_.ScriptStackTrace)" -ForegroundColor DarkGray
    }
}

$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ('c0404-watcher-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path $scratch

. $WatcherPath

try {
    $sampleReport = Join-Path $scratch 'report.md'
    $sampleLedger = Join-Path $scratch 'ledger.md'
    $sampleReleases = Join-Path $scratch 'releases.json'

    $reportContent = @'
# Weekly Report

## 3. Published Topics and Verifiable Links

| Date | Product | Venue | URL | Verification | Notes |
| --- | --- | --- | --- | --- | --- |
| 2026-12-04 | AlphaTool | Reddit (`r/windowsapps`) | https://www.reddit.com/r/windowsapps/comments/abc123/alphatool/ | ok | - |
| 2026-12-04 | AlphaTool | Ru-Board (`forum=5`) | https://forum.ru-board.com/topic.cgi?forum=5&topic=51870 | ok | - |
| 2026-12-04 | AlphaTool | Hsoub I/O (`ar`) | https://io.hsoub.com/tech/186797-alphatool | ok | - |
| 2026-12-04 | AlphaTool | Reddit (`uk`, `r/ukraine_dev`) | https://www.reddit.com/r/ukraine_dev/comments/def456/alphatool/ | ok | - |
| 2026-12-04 | AlphaTool | DEV.to | https://dev.to/user_a/alphatool-slug | ok | - |
| 2026-12-05 | BetaTool | Ru-Board (`forum=5`) | https://forum.ru-board.com/topic.cgi?forum=5&topic=51871 | ok | - |
| 2026-12-05 | GammaTool | DEV.to | https://dev.to/user_a/gammatool-slug | ok | - |
| 2026-12-09 | GammaTool | Ru-Board (`forum=5`) | https://forum.ru-board.com/topic.cgi?forum=5&topic=51873 | ok | - |
| 2026-12-11 | DeltaTool | Ru-Board (`forum=5`) | https://forum.ru-board.com/topic.cgi?forum=5&topic=51874 | ok | - |
| 2026-12-11 | EpsilonTool | Ru-Board (`forum=5`) | https://forum.ru-board.com/topic.cgi?forum=5&topic=51875 | ok | - |
'@
    [IO.File]::WriteAllText($sampleReport, $reportContent, [Text.UTF8Encoding]::new($false))

    $ledgerContent = @'
# 4PDA Ledger

## Wave 1

| Product | Package ID | Current Release | Target 4PDA Section | Action | Draft | Source | Thread URL | State |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| **ZetaApp** | `org.example.zeta` | `1.0` | `showforum=550` | UPDATE | d.md | - | `https://4pda.to/forum/index.php?showtopic=1120883#entry146356230` | Live |
| **EtaApp** | `org.example.eta` | `1.0` | `showforum=550` | Held | d.md | - | - | Held |

## Wave 2

| Product | Current Release | Target 4PDA Section | Action | Draft | Source | Thread URL | State |
| --- | --- | --- | --- | --- | --- | --- | --- |
| **DeltaTool** | `1.0` | `f=609` | CREATE | d.md | - | `https://4pda.to/forum/index.php?showtopic=1131441` | Live |
| **BetaTool** | `1.0` | `f=609` | Pending | d.md | - | - | Awaiting |
'@
    [IO.File]::WriteAllText($sampleLedger, $ledgerContent, [Text.UTF8Encoding]::new($false))

    $releasesJson = @{
        repos = @(
            @{ key = 'alpha'; threads = @(@{ key = 'forum-ruboard'; url = 'https://forum.ru-board.com/topic.cgi?forum=5&topic=51870'; posted = '1.0'; public = '1.0' }) },
            @{ key = 'delta'; threads = @(
                @{ key = 'forum-ruboard'; url = 'https://forum.ru-board.com/topic.cgi?forum=5&topic=51874'; posted = '1.0'; public = '1.0' },
                @{ key = 'forum-4pda'; url = 'https://4pda.to/forum/index.php?showtopic=1131441'; posted = '1.0'; public = '1.0' }
            ) },
            @{ key = 'zeta'; threads = @(@{ key = 'forum-4pda'; url = 'https://4pda.to/forum/index.php?showtopic=1120883#entry146356230'; posted = '1.0'; public = '2.0' }) }
        )
    } | ConvertTo-Json -Depth 6
    [IO.File]::WriteAllText($sampleReleases, $releasesJson, [Text.UTF8Encoding]::new($false))

    Test-Case '1. Inventory merge & deduplication across 3 sources' {
        $recs = @()
        $recs += @(Read-ForumThreadsFromReleasesJson -JsonText $releasesJson)
        $recs += @(Read-ForumThreadsFromReport -Lines ($reportContent -split '\r?\n'))
        $recs += @(Read-ForumThreadsFromLedger -Lines ($ledgerContent -split '\r?\n'))
        $merged = @(Merge-ForumThreadInventory -Records $recs)
        Assert-That ($merged.Count -eq 12) "expected 12 unique threads, got $($merged.Count)"

        $pda = $merged | Where-Object { $_.id -eq '4pda:1120883' }
        Assert-That ($null -ne $pda) '4pda:1120883 missing'
        Assert-That ($pda.url -eq 'https://4pda.to/forum/index.php?showtopic=1120883') "anchor not stripped: $($pda.url)"
        Assert-That ($pda.replyPolicy -eq 'auto-factual-chrome') "bad replyPolicy: $($pda.replyPolicy)"
        Assert-That ($pda.sources.Count -eq 2) "expected 2 merged sources for 4pda:1120883, got $($pda.sources.Count)"

        $rb = $merged | Where-Object { $_.id -eq 'ruboard:5:51870' }
        Assert-That ($rb.sources.Count -eq 2) "expected deduped ruboard:5:51870 from 2 sources, got $($rb.sources.Count)"
        Assert-That ($rb.repo -eq 'alpha') "expected repo alpha, got $($rb.repo)"

        $ukRed = $merged | Where-Object { $_.id -eq 'reddit:ukraine_dev:def456' }
        Assert-That ($ukRed.language -eq 'uk' -and $ukRed.replyPolicy -eq 'owner-only') "uk reddit identity wrong"
    }

    Test-Case '2. Per-venue parsers (DEV.to, Hsoub, Ru-Board, 4PDA, Reddit)' {
        $dev0 = ConvertFrom-DevToApiResponse -ArticleJson '{"id":10,"comments_count":0}'
        Assert-That ($dev0.state -eq 'ok' -and $dev0.commentCount -eq 0) 'DEV.to 0 failed'

        $dev2 = ConvertFrom-DevToApiResponse -ArticleJson '{"id":10,"comments_count":2}' -CommentsJson '[{"id_code":"c1","created_at":"2026-12-10T10:00:00Z","user":{"username":"u1"},"children":[{"id_code":"c2","created_at":"2026-12-11T12:00:00Z","user":{"username":"u2"},"children":[]}]}]'
        Assert-That ($dev2.commentCount -eq 2 -and $dev2.lastCommentId -eq 'c2' -and $dev2.lastCommentAuthor -eq 'u2') 'DEV.to nested reply failed'

        $hs0 = ConvertFrom-HsoubHtml -StatusCode 200 -Body '{"commentCount":3}'
        Assert-That ($hs0.state -eq 'ok' -and $hs0.commentCount -eq 3) 'Hsoub commentCount failed'

        $pendingWord = ([char]0x0628 + [char]0x0627 + [char]0x0646 + [char]0x062a + [char]0x0638 + [char]0x0627 + [char]0x0631 + ' ' + [char]0x0627 + [char]0x0644 + [char]0x0645 + [char]0x0631 + [char]0x0627 + [char]0x062c + [char]0x0639 + [char]0x0629)
        $hsMod = ConvertFrom-HsoubHtml -StatusCode 200 -Body "<div>$pendingWord</div>"
        Assert-That ($hsMod.state -eq 'pending-mod') 'Hsoub pending-mod failed'

        $rbCheckTitle = (-join ([int[]]@(0x041f,0x0440,0x043e,0x0432,0x0435,0x0440,0x043a,0x0430,0x0020,0x0431,0x0440,0x0430,0x0443,0x0437,0x0435,0x0440,0x0430) | ForEach-Object { [char]$_ }))
        $rbGate = ConvertFrom-RuBoardHtml -StatusCode 200 -Body "<title>$rbCheckTitle</title>"
        Assert-That ($rbGate.state -eq 'needs-chrome') "Ru-Board browser check expected needs-chrome, got $($rbGate.state)"

        $rbLive = ConvertFrom-RuBoardHtml -StatusCode 200 -Body '<a name="p1"></a><a name="p2"></a><a name="p3"></a>'
        Assert-That ($rbLive.state -eq 'ok' -and $rbLive.commentCount -eq 2 -and $rbLive.lastCommentId -eq '3') 'Ru-Board topic parse failed'

        $pda403 = ConvertFrom-FourPdaProbe -StatusCode 403 -Body ''
        $pda404 = ConvertFrom-FourPdaProbe -StatusCode 404 -Body ''
        Assert-That ($pda403.state -eq 'needs-chrome' -and $pda404.state -eq 'error') '4PDA 403/404 failed'

        $redGate = ConvertFrom-RedditHtml -StatusCode 200 -Body '<title>Reddit</title><form></form>'
        $red429 = ConvertFrom-RedditHtml -StatusCode 429 -Body ''
        $redOk = ConvertFrom-RedditHtml -StatusCode 200 -Body '<shreddit-post comment-count="3"></shreddit-post><shreddit-comment thingid="t1_x" author="bob"></shreddit-comment>'
        Assert-That ($redGate.state -eq 'not-checked' -and $red429.state -eq 'not-checked') 'Reddit gate/429 failed'
        Assert-That ($redOk.state -eq 'ok' -and $redOk.commentCount -eq 3 -and $redOk.lastCommentId -eq 't1_x') 'Reddit shreddit parse failed'
    }

    Test-Case '3. Offline CLI first run saves state; second run is NO_CHANGE without rewrite' {
        $stateFile = Join-Path $scratch 'cli-state.json'
        $o1 = & $WatcherPath -ReportPath $sampleReport -LedgerPath $sampleLedger -ReleasesJsonPath $sampleReleases -StatePath $stateFile -Offline -Json
        $e1 = $LASTEXITCODE
        Assert-That ($e1 -eq 0) "first CLI exit=$e1"
        $j1 = (($o1 | Where-Object { $_ -is [string] }) -join "`n") | ConvertFrom-Json
        Assert-That ($j1.changed -eq $true -and $j1.threadCount -eq 12) "unexpected first run changed=$($j1.changed) count=$($j1.threadCount)"
        Assert-That (Test-Path -LiteralPath $stateFile -PathType Leaf) 'state file not created'

        $t1 = (Get-Item -LiteralPath $stateFile).LastWriteTimeUtc.Ticks
        Start-Sleep -Milliseconds 30

        $o2 = & $WatcherPath -ReportPath $sampleReport -LedgerPath $sampleLedger -ReleasesJsonPath $sampleReleases -StatePath $stateFile -Offline -Json
        $e2 = $LASTEXITCODE
        Assert-That ($e2 -eq 0) "second CLI exit=$e2"
        $j2 = (($o2 | Where-Object { $_ -is [string] }) -join "`n") | ConvertFrom-Json
        Assert-That ($j2.changed -eq $false) 'second identical run must report changed=false'
        $t2 = (Get-Item -LiteralPath $stateFile).LastWriteTimeUtc.Ticks
        Assert-That ($t1 -eq $t2) 'state file was rewritten on unchanged run'

        $helpOut = & $WatcherPath -Help
        Assert-That ($LASTEXITCODE -eq 0 -and ($null -ne $helpOut)) "unexpected -Help exit=$LASTEXITCODE"
    }

    Test-Case '4. Chrome snapshot on Ru-Board detects user reply -> auto-reply-attended-chrome + draft' {
        $stateFile = Join-Path $scratch 'c4-state.json'
        $draftDir = Join-Path $scratch 'c4-drafts'
        $snapFile = Join-Path $scratch 'c4-chrome.json'

        $probeZero = { param($th) [pscustomobject]@{ state = 'needs-chrome'; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''; moderationNote = ''; detail = 'stub' } }
        $r0 = Invoke-ForumThreadWatcher -ReportPath $sampleReport -StatePath $stateFile -ProbeRunner $probeZero -Quiet
        Assert-That ($r0.exitCode -eq 0) 'baseline failed'

        $snapPayload = @{
            items = @(
                @{
                    id = 'ruboard:5:51870'
                    state = 'ok'
                    commentCount = 1
                    lastCommentId = '991'
                    lastCommentAuthor = 'user42'
                    lastCommentAt = '2026-12-12T00:10:00+03:00'
                    isModerator = $false
                    ambiguous = $false
                    snippet = 'Does it support portable mode?'
                }
            )
        } | ConvertTo-Json -Depth 5
        [IO.File]::WriteAllText($snapFile, $snapPayload, [Text.UTF8Encoding]::new($false))

        $res = Invoke-ForumThreadWatcher -ReportPath $sampleReport -StatePath $stateFile -ChromeSnapshotPath $snapFile -DraftDir $draftDir -ProbeRunner $probeZero -Json
        Assert-That ($res.changed -eq $true) 'expected changed=true'
        $ch = @($res.changes | Where-Object { $_.id -eq 'ruboard:5:51870' -and $_.type -eq 'new-comments' })
        Assert-That ($ch.Count -eq 1) 'missing new-comments change'
        Assert-That ($ch[0].routing.action -eq 'auto-reply-attended-chrome') "unexpected routing: $($ch[0].routing.action)"
        $draftPath = Join-Path $draftDir 'ruboard_5_51870.md'
        Assert-That (Test-Path -LiteralPath $draftPath -PathType Leaf) 'draft file missing'
        $draftText = [IO.File]::ReadAllText($draftPath)
        Assert-That ($draftText.Contains('auto-reply-attended-chrome') -and $draftText.Contains('released tag')) 'draft missing routing/checklist'
    }

    Test-Case '5. Moderator on 4PDA & ambiguous on Hsoub I/O both route to escalate-owner (O)' {
        $stateFile = Join-Path $scratch 'c5-state.json'
        $snapFile = Join-Path $scratch 'c5-chrome.json'
        $probeBase = { param($th) [pscustomobject]@{ state = 'ok'; commentCount = 0; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''; moderationNote = ''; detail = 'stub' } }
        $null = Invoke-ForumThreadWatcher -ReportPath $sampleReport -LedgerPath $sampleLedger -StatePath $stateFile -ProbeRunner $probeBase -Quiet

        $snapPayload = @{
            items = @(
                @{ id = '4pda:1120883'; state = 'ok'; commentCount = 1; lastCommentId = 'm1'; lastCommentAuthor = 'Moderator'; isModerator = $true; ambiguous = $false; snippet = 'Fix header spoilers' },
                @{ id = 'hsoub:186797'; state = 'ok'; commentCount = 1; lastCommentId = 'h1'; lastCommentAuthor = 'reader'; isModerator = $false; ambiguous = $true; snippet = 'Why does feature X behave strangely?' }
            )
        } | ConvertTo-Json -Depth 5
        [IO.File]::WriteAllText($snapFile, $snapPayload, [Text.UTF8Encoding]::new($false))

        $res = Invoke-ForumThreadWatcher -ReportPath $sampleReport -LedgerPath $sampleLedger -StatePath $stateFile -ChromeSnapshotPath $snapFile -ProbeRunner $probeBase -Json
        $pdaCh = @($res.changes | Where-Object { $_.id -eq '4pda:1120883' -and $_.type -eq 'new-comments' })[0]
        $hsCh = @($res.changes | Where-Object { $_.id -eq 'hsoub:186797' -and $_.type -eq 'new-comments' })[0]
        Assert-That ($pdaCh.routing.action -eq 'escalate-owner' -and $pdaCh.routing.tag -eq 'O') '4PDA moderator not escalated'
        Assert-That ($hsCh.routing.action -eq 'escalate-owner' -and $hsCh.routing.tag -eq 'O') 'Hsoub ambiguous not escalated'
    }

    Test-Case '6. New comment on DEV.to and Reddit routes to draft-for-owner (O)' {
        $stateFile = Join-Path $scratch 'c6-state.json'
        $script:step6 = 0
        $probe6 = {
            param($th)
            if ($script:step6 -eq 1 -and ($th.id -eq 'devto:user_a/alphatool-slug' -or $th.id -eq 'reddit:windowsapps:abc123')) {
                return [pscustomobject]@{ state = 'ok'; commentCount = 1; lastCommentId = 'x1'; lastCommentAuthor = 'reader'; lastCommentAt = '2026-12-12T01:00:00Z'; moderationNote = ''; detail = 'new' }
            }
            return [pscustomobject]@{ state = 'ok'; commentCount = 0; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''; moderationNote = ''; detail = 'zero' }
        }
        $null = Invoke-ForumThreadWatcher -ReportPath $sampleReport -StatePath $stateFile -ProbeRunner $probe6 -Quiet
        $script:step6 = 1
        $res = Invoke-ForumThreadWatcher -ReportPath $sampleReport -StatePath $stateFile -ProbeRunner $probe6 -Json
        $dCh = @($res.changes | Where-Object { $_.id -eq 'devto:user_a/alphatool-slug' })[0]
        $rCh = @($res.changes | Where-Object { $_.id -eq 'reddit:windowsapps:abc123' })[0]
        Assert-That ($dCh.routing.action -eq 'draft-for-owner' -and $dCh.routing.tag -eq 'O') 'DEV.to routing wrong'
        Assert-That ($rCh.routing.action -eq 'draft-for-owner' -and $rCh.routing.tag -eq 'O') 'Reddit routing wrong'
    }

    Test-Case '7. Moderation state transition (pending-mod -> ok) triggers moderation-change' {
        $stateFile = Join-Path $scratch 'c7-state.json'
        $script:step7 = 0
        $probe7 = {
            param($th)
            if ($th.id -eq 'hsoub:186797') {
                if ($script:step7 -eq 0) {
                    return [pscustomobject]@{ state = 'pending-mod'; commentCount = 0; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''; moderationNote = 'awaiting moderator review'; detail = 'mod' }
                }
                return [pscustomobject]@{ state = 'ok'; commentCount = 0; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''; moderationNote = ''; detail = 'approved' }
            }
            return [pscustomobject]@{ state = 'ok'; commentCount = 0; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''; moderationNote = ''; detail = 'ok' }
        }
        $null = Invoke-ForumThreadWatcher -ReportPath $sampleReport -StatePath $stateFile -ProbeRunner $probe7 -Quiet
        $script:step7 = 1
        $res = Invoke-ForumThreadWatcher -ReportPath $sampleReport -StatePath $stateFile -ProbeRunner $probe7 -Json
        $mCh = @($res.changes | Where-Object { $_.id -eq 'hsoub:186797' -and $_.type -eq 'moderation-change' })
        Assert-That ($mCh.Count -eq 1 -and $mCh[0].routing.action -eq 'escalate-owner') 'moderation-change missing or wrong routing'
    }

    Test-Case '8. Gmail fallback (alerts dedup & unavailable), error exit 1, bad arg exit 2, -Help exit 0' {
        $stateFile = Join-Path $scratch 'c8-state.json'
        $probeOk = { param($th) [pscustomobject]@{ state = 'ok'; commentCount = 0; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''; moderationNote = ''; detail = 'ok' } }
        $gmailStub = { param($a) [pscustomobject]@{ code = 0; output = '[{"id":"gm-1","from":"notify@4pda.to","subject":"New reply","date":"2026-12-12","snippet":"hi"}]' } }

        $j1 = Invoke-ForumThreadWatcher -ReportPath $sampleReport -StatePath $stateFile -ProbeRunner $probeOk -CheckGmail -GmailRunner $gmailStub -Json
        Assert-That ($j1.gmail.status -eq 'ok' -and $j1.newGmailAlerts.Count -eq 1 -and $j1.changed -eq $true) 'gmail first alert failed'

        $j2 = Invoke-ForumThreadWatcher -ReportPath $sampleReport -StatePath $stateFile -ProbeRunner $probeOk -CheckGmail -GmailRunner $gmailStub -Json
        Assert-That ($j2.newGmailAlerts.Count -eq 0 -and $j2.changed -eq $false) 'gmail dedup failed'

        $gmailUnavail = { param($a) [pscustomobject]@{ code = 1; output = 'Authentication Status: Not logged in' } }
        $j3 = Invoke-ForumThreadWatcher -ReportPath $sampleReport -StatePath (Join-Path $scratch 'c8b.json') -ProbeRunner $probeOk -CheckGmail -GmailRunner $gmailUnavail -Json
        Assert-That ($j3.gmail.status -eq 'unavailable') "expected unavailable, got $($j3.gmail.status)"

        $probeErr = { param($th) [pscustomobject]@{ state = 'error'; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''; moderationNote = ''; detail = 'HTTP 404' } }
        $errRes = Invoke-ForumThreadWatcher -ReportPath $sampleReport -StatePath (Join-Path $scratch 'c8err.json') -ProbeRunner $probeErr -Quiet
        Assert-That ($errRes.exitCode -eq 1) "expected exit 1 on error thread, got $($errRes.exitCode)"

        $missingRes = Invoke-ForumThreadWatcher -ReportPath (Join-Path $scratch 'missing.md') 2>$null
        Assert-That ($missingRes.exitCode -eq 2) "expected exit 2 on missing report, got $($missingRes.exitCode)"
    }
} finally {
    if (-not $KeepScratch) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    } else {
        Write-Host "Scratch kept: $scratch" -ForegroundColor Yellow
    }
}

Write-Host ("SUMMARY: {0}/{1} passed, {2} failed" -f $passed, $run, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
