#requires -Version 7.0
<#
.SYNOPSIS
    Fast regression suite for CANONR-0243:
      1. Chain-root walk reads the same local blocker channels as the picker (Get-BlockerLinks: **Depends on:**,
         ## 10. and statusNote, ignoring backtick/angle-bracket quoted examples and prose in other sections).
      2. An Implemented blocker with a complete tactical plan holds nothing, local or qualified (TASK-FLOW 0.54): the
         chain walk, pq inbox (text and -Json) and block-links.ps1 (-Sweep and -Check, dry) release the dependent, an
         old accept line or `at:` field being inert; an unfinished plan or another open blocker still holds. pq inbox
         has no `unaccepted` list.
      3. pq brief reads the same blocker data and reports complete owner items, holds, reviews and inbox health.

.DESCRIPTION
    Builds throwaway repositories and a throwaway portfolio root under the system temp directory. Exercises the
    in-process functions (Get-BlockerLinks, Get-PqInboxLocalHold, Get-PqInboxChainRoot, Get-PqInbox) plus direct CLI calls of pq.ps1 inbox (-Json and text) and block-links.ps1 (-Sweep -DryRun and -Check).
    -KeepScratch leaves the scratch directory for inspection.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$Harness = Join-Path $SourceRoot 'tools\harness'
$Lib = Join-Path $Harness 'portfolio\lib'
$pqScript = Join-Path $Harness 'portfolio\pq.ps1'
$blockLinksScript = Join-Path $Harness 'spec_catalog\block-links.ps1'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source

. (Join-Path $Lib 'inbox.ps1')
. (Join-Path $Lib 'xrepo.ps1')
. (Join-Path $Lib 'inbox-spool.ps1')

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Assert-Equal($Actual, $Expected, [string] $What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-c243-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolio = Join-Path $scratch 'portfolio'
New-Item -ItemType Directory -Path $portfolio -Force | Out-Null

function Write-Utf8([string] $Path, [string] $Text) {
    $dir = [IO.Path]::GetDirectoryName($Path)
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}
function New-Row([string] $Id, [string] $Status, [string] $Note = '', [int] $Priority = 50, [string] $Updated = '2026-11-20 10:00') {
    $o = [ordered]@{ id = $Id; name = "t-$Id"; status = $Status; priority = $Priority; file = "PLAN/${Id}_t.md"; created = '2026-11-10'; updated = $Updated }
    if ($Note) { $o.statusNote = $Note }
    return (ConvertTo-Json -InputObject $o -Compress)
}
function New-Repo([string] $Key, [string] $ProfileJson, [string[]] $Rows, [hashtable] $Specs, [hashtable] $ExtraFiles = @{}) {
    $root = Join-Path $scratch $Key
    Write-Utf8 (Join-Path $root '.sza-profile.json') $ProfileJson
    Write-Utf8 (Join-Path $root 'PLAN\spec-catalog.jsonl') (($Rows -join "`n") + "`n")
    foreach ($k in $Specs.Keys) { Write-Utf8 (Join-Path $root ("PLAN\$k")) $Specs[$k] }
    foreach ($k in $ExtraFiles.Keys) { Write-Utf8 (Join-Path $root $k) $ExtraFiles[$k] }
    return [pscustomobject]@{ key = $Key; path = $root; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 10 }
}

try {
    # --- Fixture repositories ---
    # mob: custom prefix MOBS-####. MOBS-0047 is BlockExternal with quoted alternative `Blocker: MOBS-0170`
    #      and angle-bracket <Blocker: MOBS-0170> in prose (item 1 case 1).
    $mob = New-Repo 'mob' '{"grammar":{"ticketIdPattern":"^MOBS-\\d{4}$"}}' @(
        (New-Row 'MOBS-0047' 'BlockExternal' 'Waiting on store review'),
        (New-Row 'MOBS-0170' 'Implemented' 'Done and audited')
    ) @{
        'MOBS-0047_t.md' = "# MOBS-0047`n`n**Status:** BlockExternal`n`n### Assumed`nAlternative: ``Blocker: MOBS-0170`` and ``BlockByOtherTask``; form <Blocker: MOBS-0170>.`n"
        'MOBS-0170_t.md' = "# MOBS-0170`n`n**Status:** Implemented`n"
    }

    # dev: custom prefix DEVI-####. DEVI-0014 has quiz-decision prose mentioning Blocker: DEVI-0029 outside ## 10.
    $dev = New-Repo 'dev' '{"grammar":{"ticketIdPattern":"^DEVI-\\d{4}$"}}' @(
        (New-Row 'DEVI-0014' 'Approved'),
        (New-Row 'DEVI-0029' 'Implemented'),
        (New-Row 'DEVI-0030' 'BlockByOtherTask' 'waits on DEVI-0014')
    ) @{
        'DEVI-0014_t.md' = "# DEVI-0014`n`n**Status:** Approved`n`n### Questions (v1, 2026-11-15) - answered 2026-11-15`n- Decision: old Blocker: DEVI-0029 was released on 2026-11-15.`n"
        'DEVI-0029_t.md' = "# DEVI-0029`n`n**Status:** Implemented`n"
        'DEVI-0030_t.md' = "# DEVI-0030`n`n**Depends on:** DEVI-0014`n"
    }

    # app: default S#### grammar + legacy OLD-####. Exercises real local channels and the Implemented-blocker cases.
    $app = New-Repo 'app' '{"grammar":{"ticketIdPattern":"^S\\d{4}$","legacyTicketIdPatterns":["^OLD-\\d{4}$"]}}' @(
        # Refuses mob:MOBS-0047 and dev:DEVI-0014 to test chain roots
        (New-Row 'S0001' 'BlockByOtherTask' 'Blocker: mob:MOBS-0047'),
        (New-Row 'S0002' 'BlockByOtherTask' 'Blocker: dev:DEVI-0014'),
        # Blockers: S0100 (Implemented, no INDEX), S0101 (Implemented, plan 1/2), S0102 (Implemented, old at: field), S0103 (In Progress), S0104 (Verified)
        (New-Row 'S0100' 'Implemented'),
        (New-Row 'S0101' 'Implemented'),
        (New-Row 'S0102' 'Implemented'),
        (New-Row 'S0103' 'In Progress'),
        (New-Row 'S0104' 'Verified'),
        # S0201: BlockByOtherTask on Implemented S0100 and Verified S0104 -> released
        (New-Row 'S0201' 'BlockByOtherTask' 'Blocker: S0100 Blocker: S0104'),
        # S0202: Draft on two Implemented blockers (local S0100 + qualified mob:MOBS-0170) -> released
        (New-Row 'S0202' 'Draft' 'Blocker: S0100'),
        # S0203: BlockByOtherTask on S0100 (Implemented) and S0103 (In Progress) -> held by S0103
        (New-Row 'S0203' 'BlockByOtherTask' 'Blocker: S0100 Blocker: S0103'),
        # S0204: BlockByOtherTask on S0101 (Implemented, plan 1/2 incomplete) -> held
        (New-Row 'S0204' 'BlockByOtherTask' 'Blocker: S0101'),
        # S0205: BlockByOtherTask on S0102, whose back-link still carries `| at: Implemented` -> released
        (New-Row 'S0205' 'BlockByOtherTask' 'Blocker: S0102'),
        # S0206: BlockByOtherTask held by legacy local token in ## 10. with bold formatting -> real local hold
        (New-Row 'S0206' 'BlockByOtherTask' 'local hold in section 10'),
        (New-Row 'OLD-0007' 'Draft')
    ) @{
        'S0001_t.md'    = "# S0001`n`nBlocker: mob:MOBS-0047`n"
        'S0002_t.md'    = "# S0002`n`nBlocker: dev:DEVI-0014`n"
        'S0100_t.md'    = "# S0100`n`n**Status:** Implemented`n"
        'S0101_t.md'    = "# S0101`n`n**Status:** Implemented`n"
        'S0102_t.md'    = "# S0102`n`n**Status:** Implemented`n`n## Blocked tickets`n`n- Blocks: S0205 | was: Draft | since: 2026-11-26 | at: Implemented`n"
        'S0103_t.md'    = "# S0103`n`n**Status:** In Progress`n"
        'S0104_t.md'    = "# S0104`n`n**Status:** Verified`n"
        'S0201_t.md'    = "# S0201`n`n**Status:** BlockByOtherTask`n"
        'S0202_t.md'    = "# S0202`n`n**Status:** Draft`n`nBlocker: mob:MOBS-0170`n"
        'S0203_t.md'    = "# S0203`n`n**Status:** BlockByOtherTask`n"
        'S0204_t.md'    = "# S0204`n`n**Status:** BlockByOtherTask`n"
        'S0205_t.md'    = "# S0205`n`n**Status:** BlockByOtherTask`n**Accepts Implemented:** S0102`n"
        'S0206_t.md'    = "# S0206`n`n## 10. Links`n`n``Blocker: S0103`` and <Blocker: S0103>`nBlocker: S0103suffix`nБлокер: **OLD-0007**`n"
        'OLD-0007_t.md' = "# OLD-0007`n`n**Status:** Draft`n"
    } @{
        'PLAN\S0101_t\INDEX.md' = "# S0101 Plan`n`n**Phases:** 1 / 2 done`n"
    }

    $registry = [pscustomobject]@{ schemaVersion = '1.0'; repos = @($mob, $dev, $app) }
    $byKey = @{ mob = $mob; dev = $dev; app = $app }
    Write-Utf8 (Join-Path $portfolio 'repos.json') (ConvertTo-Json -InputObject $registry -Depth 6)

    # --- Case 1: Item 1 - quoted examples and non-section-10 prose are never followed ---
    Run-Case '1 item 1: quoted examples and non-section-10 quiz prose do not create false chain roots' {
        Assert-Equal (Get-PqInboxLocalHold $byKey @{} 'mob' 'MOBS-0047') $null 'backtick/angle-bracket examples ignored'
        Assert-Equal (Get-PqInboxChainRoot $registry $byKey @{} 'app' 'S0001').pair 'mob:MOBS-0047' 'root stops at real BlockExternal root'

        Assert-Equal (Get-PqInboxLocalHold $byKey @{} 'dev' 'DEVI-0014') $null 'quiz-decision prose outside ## 10. ignored'
        Assert-Equal (Get-PqInboxChainRoot $registry $byKey @{} 'app' 'S0002').pair 'dev:DEVI-0014' 'root stops at DEVI-0014, not DEVI-0029'
    }

    # --- Case 2: Item 1 - real picker channels still hold, quoted/partial inside ## 10. ignored ---
    Run-Case '2 item 1: Depends on, ## 10. and statusNote tokens hold while quoted and partial ids inside ## 10. do not' {
        Assert-Equal (Get-PqInboxLocalHold $byKey @{} 'dev' 'DEVI-0030') 'dev:DEVI-0014' '**Depends on:** holds'
        Assert-Equal (Get-PqInboxLocalHold $byKey @{} 'app' 'S0206') 'app:OLD-0007' 'legacy bold token in ## 10. holds; quoted/partial skipped'
        # Direct Get-BlockerLinks check on quoted examples inside ## 10. and statusNote
        $ids = @(Get-BlockerLinks -SpecText "## 10. Links`n`n``Blocker: S0001`` <Blocker: S0002> Blocker: S0003suffix`n" -StatusNote '``Blocker: S0004``' -SelfId 'S0099' -TicketIdFragment 'S\d{4}')
        Assert-Equal $ids.Count 0 "expected no matches, got: $($ids -join ',')"
    }

    # --- Case 3: Item 2 - an Implemented blocker with a complete plan holds nothing ---
    Run-Case '3 item 2: Implemented releases local and qualified dependents; an unfinished plan or another blocker holds' {
        foreach ($free in @('S0201', 'S0202', 'S0205')) {
            Assert-Equal (Get-PqInboxLocalHold $byKey @{} 'app' $free) $null "$free local release"
        }
        Assert-Equal (Get-PqXrepoBlock -Registry $registry -RepoKey 'app' -TicketId 'S0202') $null 'S0202 qualified release'
        Assert-Equal (Get-PqInboxLocalHold $byKey @{} 'app' 'S0203') 'app:S0103' 'another open blocker holds'
        Assert-Equal (Get-PqInboxLocalHold $byKey @{} 'app' 'S0204') 'app:S0101' 'unfinished plan holds'
        $inbox = Get-PqInbox -Registry $registry -Held $null
        Assert-That (-not $inbox.Contains('unaccepted')) 'the withdrawn unaccepted list is back'
        Assert-Equal $inbox.counts.outside 1 'outside count'
        Assert-Equal $inbox.counts.chain 8 'chain count'
        Assert-Equal $inbox.counts.unbuilt 5 'unbuilt count'
        Assert-Equal $inbox.total 14 'total equals sum of five status kinds only'
    }
    $appLedger = (Get-PqRepoPaths $app.path).Ledger
    $longQuestion = 'May this ticket keep the complete owner question, including the text after the old truncation point and this final clause?'
    $extraRows = @(
        (New-Row 'S0300' 'BlockQuestions' "Q: $longQuestion"),
        (New-Row 'S0301' 'BlockQuestions' 'DO: Handle the old ticket from the ledger'),
        (New-Row 'S0302' 'BlockNeedUserTest'),
        (New-Row 'S0303' 'BlockByOtherTask' 'Blocker: dev:DEVI-0099')
    )
    [IO.File]::AppendAllText($appLedger, ($extraRows -join "`n") + "`n")
    Write-Utf8 (Join-Path $app.path 'PLAN/S0300_t.md') @"
# S0300
### Owner inputs
- **DO:** Confirm at the desk - done 2026-11-20
- **DO:** Connect the device
### Questions (v1, 2026-11-19)
- Q: Old question?
### Questions (v1, 2026-11-20)
- Q: $longQuestion
- Q: Should the second question be included?
- DO: Confirm at the desk
- DO: Send the report in chat
"@
    Write-Utf8 (Join-Path $app.path 'PLAN/S0301_t.md') "# S0301`n`n### Owner inputs`n- **DO:** Send the old receipt - done 2026-11-20`n"
    Write-Utf8 (Get-PqRepoPaths $dev.path).Archive (New-Row 'DEVI-0099' 'Archived')
    Write-Utf8 (Join-Path $dev.path 'PLAN/DEVI-0099_t.md') "# DEVI-0099`n`n**Status:** Archived`n"
    Write-Utf8 (Join-Path $portfolio 'PORTFOLIO_QUEUE.md') "## 1`napp:S0103_t  26-11-20 10:00  In Progress  [idle 2, ok]`nhold`nmob:MOBS-0047  # waiting`n"
    Write-Utf8 (Join-Path $portfolio 'PAUSE') ''
    Write-Utf8 (Join-Path $portfolio 'run/worker-1.json') "{`"pid`":$PID,`"repository`":`"app`",`"ticket`":`"S0103`",`"agent`":`"codex`"}"
    $reset = [DateTimeOffset]::Now.AddHours(1)
    Write-Utf8 (Join-Path $portfolio 'holds/codex.json') (@{ until = $reset.ToString('o') } | ConvertTo-Json -Compress)
    Write-Utf8 (Join-Path $app.path 'docs/releases/channels.json') '{"schemaVersion":"1.0","packages":[{"id":"app"}],"channels":[{"key":"store","channel":"msstore","package":"app"}]}'
    Write-Utf8 (Join-Path $app.path 'docs/releases/history.jsonl') @'
{"at":"2026-11-10T10:00:00Z","key":"store","package":"app","version":"1.0","state":"live","source":"manual"}
{"at":"2026-11-20T10:00:00Z","key":"store","package":"app","version":"2.0","state":"submitted","source":"manual"}
{"at":"2026-11-20T11:00:00Z","key":"store","package":"app","version":"2.1","state":"pending","source":"manual"}
{"at":"2026-11-20T12:00:00Z","key":"store","package":"app","version":"3.0","state":"rejected","source":"manual"}
'@
    $inboxRoot = Join-Path $scratch 'phone-inbox'
    $packet = [IO.Directory]::CreateDirectory((Join-Path $inboxRoot 'new/packet'))
    $packet.LastWriteTimeUtc = [DateTime]::UtcNow.AddMinutes(-20)
    $watcher = [Threading.Mutex]::new($true, (Get-InboxWatcherLockName -Root $inboxRoot))

    Run-Case '4 direct CLI: pq inbox, pq brief and block-links report without mutating the fixture' {
        $ledgerBefore = (Get-FileHash -LiteralPath $appLedger).Hash
        $runner = Join-Path $scratch 'cli-probe.ps1'
        Write-Utf8 $runner @'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$mode = $args[0]
if ($mode -eq 'pq') {
    $t = (& $env:PQ_SCRIPT inbox *>&1 | Out-String)
    $tc = $LASTEXITCODE
    $j = (& $env:PQ_SCRIPT inbox -Json 2>&1 | Out-String)
    $jc = $LASTEXITCODE
    $before = @(Get-ChildItem -LiteralPath $PSScriptRoot -File -Recurse | Get-FileHash)
    $b = (& $env:PQ_SCRIPT brief *>&1 | Out-String)
    $bc = $LASTEXITCODE
    $after = @(Get-ChildItem -LiteralPath $PSScriptRoot -File -Recurse | Get-FileHash)
    $changes = @(Compare-Object $before $after -Property Path, Hash).Count
    [pscustomobject]@{ textCode = $tc; text = $t; jsonCode = $jc; json = $j; briefCode = $bc; brief = $b; changes = $changes } |
        ConvertTo-Json -Compress -Depth 4
} else {
    $s = (& $env:BL_SCRIPT -Sweep -DryRun *>&1 | Out-String)
    $sc = $LASTEXITCODE
    $c = (& $env:BL_SCRIPT -Check -Id S0201 -DryRun *>&1 | Out-String)
    $cc = $LASTEXITCODE
    [pscustomobject]@{ sweepCode = $sc; sweep = $s; checkCode = $cc; check = $c } | ConvertTo-Json -Compress -Depth 4
}
'@
        $out = @('pq', 'bl') | ForEach-Object -ThrottleLimit 2 -Parallel {
            $psi = [Diagnostics.ProcessStartInfo]::new($using:pwshExe)
            foreach ($a in @('-NoProfile', '-File', $using:runner, $_)) { $psi.ArgumentList.Add($a) }
            $psi.UseShellExecute = $false
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
            $psi.Environment['SZA_PORTFOLIO_ROOT'] = $using:portfolio
            $psi.Environment['FILEDO_CLI_STATS_LOG'] = 'off'
            $psi.Environment['SZA_INBOX_ROOT'] = $using:inboxRoot
            $psi.Environment['SZA_PROJECT_ROOT'] = $using:app.path
            $psi.Environment['PQ_SCRIPT'] = $using:pqScript
            $psi.Environment['BL_SCRIPT'] = $using:blockLinksScript
            $p = [Diagnostics.Process]::Start($psi)
            $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
            if (-not $p.WaitForExit(30000)) { $p.Kill($true); throw "$_ probe timed out" }
            $p.WaitForExit()
            [pscustomobject]@{ mode = $_; code = $p.ExitCode; out = $o.Result; err = $e.Result }
        }
        $byMode = @{}; foreach ($r in $out) { $byMode[$r.mode] = ($r.out | ConvertFrom-Json) }

        $pqRes = $byMode['pq']
        Assert-Equal $pqRes.textCode 0 "pq inbox exit $($pqRes.textCode): $($pqRes.text)"
        Assert-Equal $pqRes.jsonCode 0 "pq inbox -Json exit $($pqRes.jsonCode)"
        Assert-That ($pqRes.text -notmatch '(?m)^unaccepted\b') "pq inbox still prints the unaccepted list: $($pqRes.text)"
        Assert-That ($pqRes.text -match 'mob:MOBS-0047 .* frees 1') "pq inbox did not show real root mob:MOBS-0047: $($pqRes.text)"
        Assert-That ($pqRes.text -notmatch 'mob:MOBS-0170 .* frees') "pq inbox showed false root mob:MOBS-0170: $($pqRes.text)"
        $j = $pqRes.json | ConvertFrom-Json
        Assert-That ($null -eq $j.PSObject.Properties['unaccepted']) 'pq inbox -Json still carries unaccepted'
        Assert-That ($j.kinds.chain.tickets.id -contains 'S0303') 'an archived cross-repo blocker releases its dependent'

        Assert-Equal $pqRes.briefCode 0 "pq brief exit $($pqRes.briefCode): $($pqRes.brief)"
        Assert-Equal $pqRes.changes 0 'pq brief fixture files added, removed or changed'
        $brief = $pqRes.brief
        $expected = @(
            'Workers: 1 active | paused', '1: app:S0103 (codex)', "openai: limit reached (reset $($reset.ToString('yyyy-MM-dd HH:mm zzz')))",
            "app:S0300 | Q: $longQuestion", 'Q: Should the second question be included?', 'DO: Connect the device',
            'DO: Send the report in chat', 'app:S0301 | DO: Handle the old ticket from the ledger',
            'Other inbox: 1 device tests, 1 external, 9 dependencies, 5 implemented', 'dev:DEVI-0014 (Approved) -> 2 ticket(s)',
            'Stalled: 1 ticket(s)', 'app:S0103 (idle 2, ok,', 'Release reviews (recorded): 1',
            'app/store app | 2.1 (pending)', '(+1 superseded, see pq releases)',
            'Phone inbox: watcher running | new 1, processing 0, stale 1',
            'Collected in '
        )
        foreach ($line in $expected) { Assert-That ($brief.Contains($line)) "brief lacks '$line' in:`n$brief" }
        Assert-Equal ([regex]::Matches($brief, [regex]::Escape($longQuestion)).Count) 1 'duplicate question lines'
        Assert-Equal ([regex]::Matches($brief, '(?m)^  \S+ \([^\r\n]+\) -> \d+ ticket\(s\)\r?$').Count) 3 'three largest roots'
        Assert-That ($brief -notmatch 'Old question|Confirm at the desk|2\.0 \(submitted\)|3\.0 \(rejected\)|1\.0 \(live\)') 'closed, stale, superseded or non-review items in briefing'

        $blRes = $byMode['bl']
        Assert-Equal $blRes.sweepCode 0 "block-links -Sweep -DryRun exit $($blRes.sweepCode): $($blRes.sweep)"
        Assert-Equal $blRes.checkCode 0 "block-links -Check -DryRun exit $($blRes.checkCode): $($blRes.check)"
        foreach ($free in @('S0201', 'S0205')) {
            Assert-That ($blRes.sweep -match "$free released: would move $free BlockByOtherTask") "sweep did not release ${free}: $($blRes.sweep)"
        }
        foreach ($held in @('S0203', 'S0204')) {
            Assert-That ($blRes.sweep -match "$held stays blocked") "sweep must keep ${held}: $($blRes.sweep)"
        }
        Assert-That ($blRes.check -match 'released: would move S0201') "check output: $($blRes.check)"

        Assert-Equal (Get-FileHash -LiteralPath $appLedger).Hash $ledgerBefore 'dry-run / inbox must write nothing'
    }
}
finally {
    if (Get-Variable -Name watcher -ErrorAction Ignore) { $watcher.Dispose() }
    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
    else { Write-Host "scratch kept: $scratch" }
}

Write-Host ''
Write-Host ("pq-chain-roots-and-unaccepted: run={0} passed={1} failed={2}" -f $run, $passed, $failed)
exit $(if ($failed -eq 0) { 0 } else { 1 })
