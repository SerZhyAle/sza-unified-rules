#requires -Version 7.0
<#
.SYNOPSIS
    Fast standalone checks for PQShell.Modern Release Center DTOs and passive readers (CANONR-1083).
.DESCRIPTION
    Compiles tools/harness/portfolio/gui/modern/Releases/*.cs with Add-Type (pure .NET via
    /define:PQSHELL_RELEASES_CORE_ONLY, /nullable:enable, /warnaserror, zero WPF, zero network calls)
    and exercises throwaway scratch roots.
    Cases:
      1  sources inventory and pure-.NET Add-Type compile with /warnaserror
      2  direct ledger reading (channels.json, builds.json and builds.jsonl fallback, history.jsonl),
         8-column mapping, Live/InReview/Superseded/Blocked/Withdrawn/None states, legacy Play API
         filtering + PlayManualConfirmCommand, unpublished builds, undeclared channel preservation,
         corrupt history warning isolation, and non-locking FileShare.ReadWrite read
      3  ParsePqReleasesJson parsing (live/in-review/superseded/blocked/no-ledger/error, disk enrichment,
         empty and corrupt JSON warning isolation without throw)
      4  ClosedWithoutBuildCount parity (minute-floor cutoff, unparseable updated erring high, null vs 0
         honesty for no ledger / ledger error / missing catalog / no builds), default threshold 10
         (9 vs 10), clamping 1..500, and BacklogOverdueFirst sorting
      5  ReadPrepChecklist & ReadCurrentReleaseNumber across all 5 phases (runs/fixes vs window-freeze/
         docs/gate), docsAllowed, held counts/ids, OpenPreReleaseBlockers, ReleaseReadyTicketCount
         excluding shipped rows, missing release-prep.json, and corrupt/invalid-phase warnings
      6  ReadDeliverySummary (LATEST + *.sha256 sidecars, artifact names, timestamp, missing root/
         LATEST/version dir without creating directories, path traversal refusal) and
         ReadLastDailyWatchAt (finishedAt, startedAt fallback, missing file, corrupt JSON warning)
      7  static guards across modern/Releases/*.cs (zero WPF, zero sockets/network, zero file writes,
         zero auto-probe timers, zero upload/tag/push commands, zero Process.Start outside IReleaseCommandCenterFeed,
         zero product literals, zero ellipsis) plus negative self-check catching every forbidden class
      8  ProcessReleaseCliRunner allowlist (4 canonical commands accepted, publish/confirm/commit/tag/push/upload/SetStatus refused)
      9  live channel probe (single-project & all-channel): changed/unchanged/unverified/offline/partial-failure,
         plain-text fallback, and RELEASE-LEDGER rule 12 Play manual-confirm enforcement
     10  Build & Deliver JSON parsing, disk delivery summary refresh, Android notification callback firing,
         throwing-notifier isolation, and exit 2/3/4/corrupt-JSON/traversal failure diagnostics
     11  Safe Store Staging PASS/FAIL/MANUAL checklist parsing (STORE_PUBLISHING.md anchors, WACK-COMMAND.txt,
         listing merge next step, missing preflight never fabricated PASS, uploaded=true fail-closed)
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$srcDir = Join-Path $root 'tools\harness\portfolio\gui\modern\Releases'
$script:failed = 0
$script:cases = 0
$clock = [Diagnostics.Stopwatch]::StartNew()

function Assert-Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    $script:cases++
    if ($Ok) {
        "PASS $Name"
    }
    else {
        $suffix = if ($Detail) { " ($Detail)" } else { '' }
        "FAIL $Name$suffix"
        $script:failed++
    }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) "pqshell-releases-center-$PID"
$null = New-Item -ItemType Directory -Force $scratch

function New-ScratchDir([string]$Name) {
    $p = Join-Path $scratch $Name
    $null = New-Item -ItemType Directory -Force $p
    return $p
}

function Write-Utf8([string]$Path, [string]$Content) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not [IO.Directory]::Exists($dir)) {
        $null = [IO.Directory]::CreateDirectory($dir)
    }
    [IO.File]::WriteAllText($Path, $Content, [Text.UTF8Encoding]::new($false))
}

try {
    # ---- 1: sources inventory and pure-.NET Add-Type compile ----
    $sources = @([IO.Directory]::GetFiles($srcDir, '*.cs') | Sort-Object)
    $expected = 'BuildDeliveryService.cs,IReleaseCommandCenterFeed.cs,ReleaseCenterModels.cs,ReleaseLedgerAndPrepReader.cs,ReleaseProbeAndStagingService.cs'
    $actual = ($sources | ForEach-Object { [IO.Path]::GetFileName($_) } | Sort-Object) -join ','
    Assert-Check '1.1 sources inventory' ($actual -ceq $expected) "expected=$expected actual=$actual"

    $refs = @(
        'System.Text.Json',
        'System.Text.RegularExpressions',
        'System.Collections',
        'System.Linq',
        'System.Runtime',
        'System.Memory',
        'System.Text.Encoding.Extensions',
        'System.Runtime.Extensions',
        'System.IO.FileSystem',
        'System.ObjectModel',
        'System.Diagnostics.Process',
        'System.ComponentModel.Primitives',
        'Microsoft.Win32.Primitives',
        'System.Threading',
        'System.Threading.Tasks',
        'netstandard'
    )
    Add-Type -Path $sources -ReferencedAssemblies $refs -CompilerOptions @('/define:PQSHELL_RELEASES_CORE_ONLY', '/nullable:enable', '/warnaserror') -ErrorAction Stop

    $ReaderType = [PQShell.Modern.Releases.ReleaseLedgerAndPrepReader]
    $DescType = [PQShell.Modern.Releases.ReleaseRepoDescriptor]
    $SnapshotType = [PQShell.Modern.Releases.ReleaseCenterSnapshot]
    $RowType = [PQShell.Modern.Releases.ReleaseProjectMatrixRow]
    $ChState = [PQShell.Modern.Releases.ReleaseChannelState]
    $SortMode = [PQShell.Modern.Releases.ReleaseMatrixSortMode]
    $FileIoType = [PQShell.Modern.Releases.ReleaseCenterFileIo]
    $reader = $ReaderType::new()
    Assert-Check '1.2 pure-.NET Add-Type compile with /warnaserror' ($null -ne $reader -and $RowType::MatrixColumns.Count -eq 8)

    # ---- 2: direct ledger reading, 8 columns, states, legacy Play filter, builds.jsonl, non-locking ----
    $c2Repo = New-ScratchDir 'case2-repo'
    $c2Ledger = Join-Path $c2Repo 'docs\releases'
    $c2Channels = @{
        schema   = '1'
        packages = @(
            @{ id = 'alpha'; title = 'Alpha App' }
            @{ id = 'beta'; title = 'Beta Tool' }
        )
        channels = @(
            @{ key = 'gh-alpha'; channel = 'github'; package = 'alpha'; title = 'GitHub' }
            @{ key = 'wg-alpha'; channel = 'winget'; package = 'alpha'; title = 'winget' }
            @{ key = 'ms-alpha'; channel = 'msstore'; package = 'alpha'; title = 'MS Store' }
            @{ key = 'pl-alpha'; channel = 'play'; package = 'alpha'; title = 'Google Play' }
            @{ key = 'cr-alpha'; channel = 'chrome'; package = 'alpha'; title = 'Chrome' }
            @{ key = 'ed-alpha'; channel = 'edge'; package = 'alpha'; title = 'Edge' }
            @{ key = 'vs-alpha'; channel = 'vscode'; package = 'alpha'; title = 'VS Code' }
            @{ key = 'web-beta'; channel = 'url'; package = 'beta'; title = 'Web URL' }
        )
    }
    Write-Utf8 (Join-Path $c2Ledger 'channels.json') ($c2Channels | ConvertTo-Json -Depth 10)

    $c2Builds = @{
        schema = '1'
        builds = @(
            @{ package = 'alpha'; flavor = 'prod'; kind = 'release'; version = '26.0723.0959'; builtAt = '2026-12-20T10:00:00Z' }
            @{ package = 'beta'; flavor = 'prod'; kind = 'release'; version = '9.9.9'; builtAt = '2026-12-21T12:00:00Z' }
        )
    }
    Write-Utf8 (Join-Path $c2Ledger 'builds.json') ($c2Builds | ConvertTo-Json -Depth 10)

    $historyLines = @(
        '{"at":"2026-12-10T09:00:00Z","key":"gh-alpha","package":"alpha","version":"26.723.959.0","state":"live","source":"release"}'
        '{"at":"2026-12-11T09:00:00Z","key":"wg-alpha","package":"alpha","version":"1.0.0","state":"submitted","source":"release"}'
        '{"at":"2026-12-15T09:00:00Z","key":"wg-alpha","package":"alpha","version":"1.1.0","state":"submitted","source":"release"}'
        '{"at":"2026-12-12T09:00:00Z","key":"ms-alpha","package":"alpha","version":"2.0.0","state":"blocked","source":"probe"}'
        '{"at":"2026-12-13T09:00:00Z","key":"pl-alpha","package":"alpha","version":"3.0.0","state":"live","source":"manual"}'
        '{"at":"2026-12-14T09:00:00Z","key":"pl-alpha","package":"alpha","version":"3.1.0","state":"submitted","source":"probe","note":"Play status inProgress, versionCodes 31"}'
        '{"at":"2026-12-16T09:00:00Z","key":"pl-alpha","package":"alpha","version":"3.2.0","state":"submitted","source":"manual"}'
        '{"at":"2026-12-10T09:00:00Z","key":"cr-alpha","package":"alpha","version":"4.0.0","state":"withdrawn","source":"manual"}'
        '{"at":"2026-12-10T09:00:00Z","key":"ed-alpha","package":"alpha","version":"5.0.0","state":"pending","source":"release"}'
        '{"at":"2026-12-10T09:00:00Z","key":"vs-alpha","package":"alpha","version":"6.0.0","state":"live","source":"release"}'
        '{"at":"2026-12-10T09:00:00Z","key":"extra-unlisted","package":"alpha","version":"0.1.0","state":"live","source":"manual"}'
        '{not valid json'
        '{"at":"2026-12-10T09:00:00Z","key":"gh-alpha"}'
    )
    Write-Utf8 (Join-Path $c2Ledger 'history.jsonl') ($historyLines -join "`n")

    $c2Desc = $DescType::new()
    $c2Row = $reader.ReadRepoDirect([PQShell.Modern.Releases.ReleaseRepoDescriptor]@{ Key = 'alpha-app'; Path = $c2Repo; Rank = 1 })

    $gh = $c2Row.ChannelsByColumn['github'][0]
    $wg = $c2Row.ChannelsByColumn['winget'][0]
    $ms = $c2Row.ChannelsByColumn['msstore'][0]
    $pl = $c2Row.ChannelsByColumn['play'][0]
    $cr = $c2Row.ChannelsByColumn['chrome'][0]
    $ed = $c2Row.ChannelsByColumn['edge'][0]
    $vs = $c2Row.ChannelsByColumn['vscode'][0]
    $otherCh = @($c2Row.ChannelsByColumn['other'])

    Assert-Check '2.1 8-column matrix keys all present' ($c2Row.ChannelsByColumn.Count -eq 8 -and $c2Row.HasLedger -and $c2Row.StatusLabel -ceq 'ok')
    Assert-Check '2.2 Live, Superseded, Blocked, Withdrawn, InReview states mapped' (
        $gh.State -eq $ChState::Live -and $gh.LiveVersion -ceq '26.723.959.0' -and
        $wg.State -eq $ChState::InReview -and $wg.InFlight.Count -eq 1 -and $wg.InFlight[0].Version -ceq '1.1.0' -and
        $wg.Superseded.Count -eq 1 -and $wg.Superseded[0].Version -ceq '1.0.0' -and
        $ms.State -eq $ChState::Blocked -and
        $cr.State -eq $ChState::Withdrawn -and
        $ed.State -eq $ChState::InReview -and
        $vs.State -eq $ChState::Live
    ) "gh=$($gh.State) wg=$($wg.State)/sup=$($wg.Superseded.Count) ms=$($ms.State) cr=$($cr.State)"
    Assert-Check '2.3 Play legacy API row filtered & manual confirm command emitted' (
        $pl.LegacyApiCount -eq 1 -and $pl.RequiresOwnerConfirm -and
        $pl.InFlight.Count -eq 1 -and $pl.InFlight[0].Version -ceq '3.2.0' -and
        $pl.PlayManualConfirmCommand.Contains('release-ledger.ps1" confirm') -and
        $pl.PlayManualConfirmCommand.Contains('-Key pl-alpha -Version 3.2.0 -State live')
    ) "legacy=$($pl.LegacyApiCount) cmd=$($pl.PlayManualConfirmCommand)"
    Assert-Check '2.4 undeclared history channel preserved in other column & corrupt history warns' (
        $otherCh.Count -eq 2 -and
        @($otherCh | Where-Object { $_.Key -ceq 'web-beta' -and $_.State -eq $ChState::None }).Count -eq 1 -and
        @($otherCh | Where-Object { $_.Key -ceq 'extra-unlisted' -and $_.State -eq $ChState::Live }).Count -eq 1 -and
        @($c2Row.Warnings | Where-Object { $_ -match 'history\.jsonl line 12' }).Count -eq 1 -and
        @($c2Row.Warnings | Where-Object { $_ -match 'history\.jsonl line 13' }).Count -eq 1
    ) "other=$($otherCh.Count) warns=$($c2Row.Warnings -join '; ')"
    Assert-Check '2.5 unpublished builds use version core normalization (alpha matched, beta unpublished)' (
        $c2Row.UnpublishedBuilds.Count -eq 1 -and
        $c2Row.UnpublishedBuilds[0] -like 'beta/prod 9.9.9 built 2026-12-21' -and
        $FileIoType::VersionsMatch('v26.0723.0959', '26.723.959.0') -and
        $c2Row.LastBuild -ceq '9.9.9 release' -and $c2Row.LastBuildKind -ceq 'release'
    ) "unpub=$($c2Row.UnpublishedBuilds -join ', ')"

    # Non-locking shared read while channels.json and history.jsonl are held open for ReadWrite.
    $fsCh = [IO.FileStream]::new((Join-Path $c2Ledger 'channels.json'), [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite)
    $fsHi = [IO.FileStream]::new((Join-Path $c2Ledger 'history.jsonl'), [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite)
    try {
        $c2Shared = $reader.ReadRepoDirect([PQShell.Modern.Releases.ReleaseRepoDescriptor]@{ Key = 'alpha-app'; Path = $c2Repo; Rank = 1 })
    }
    finally {
        $fsHi.Dispose()
        $fsCh.Dispose()
    }
    Assert-Check '2.6 non-locking shared read while files held open' ($c2Shared.HasLedger -and $c2Shared.ChannelsByColumn['github'].Count -eq 1)

    # builds.jsonl fallback when builds.json is absent.
    $c2Fallback = New-ScratchDir 'case2-builds-jsonl'
    $c2FbLedger = Join-Path $c2Fallback 'docs\releases'
    Write-Utf8 (Join-Path $c2FbLedger 'channels.json') '{"schema":"1","packages":[{"id":"app"}],"channels":[{"key":"gh","channel":"github","package":"app"}]}'
    Write-Utf8 (Join-Path $c2FbLedger 'builds.jsonl') (@(
        '{"package":"app","flavor":"default","kind":"release","version":"2.0.0","builtAt":"2026-12-22T08:30:00Z"}'
        '{bad-line'
    ) -join "`n")
    $c2FbRow = $reader.ReadRepoDirect([PQShell.Modern.Releases.ReleaseRepoDescriptor]@{ Key = 'fb-app'; Path = $c2Fallback; Rank = 2 })
    Assert-Check '2.7 builds.jsonl fallback parses valid line and warns on bad line' (
        $c2FbRow.LastBuild -ceq '2.0.0 release' -and $c2FbRow.LastBuildAt -ceq '2026-12-22' -and
        @($c2FbRow.Warnings | Where-Object { $_ -match 'builds\.jsonl line 2' }).Count -eq 1
    ) "last=$($c2FbRow.LastBuild) warns=$($c2FbRow.Warnings -join '; ')"

    # ---- 3: ParsePqReleasesJson parsing & error isolation ----
    $c3Payload = @{
        generatedAt = '2026-12-25T12:00:00Z'
        repos       = @(
            @{
                key         = 'alpha-app'
                rank        = 1
                path        = $c2Repo
                dir         = 'docs/releases'
                hasLedger   = $true
                error       = $null
                builds      = @(@{ package = 'alpha'; flavor = 'prod'; kind = 'release'; version = '1.2.0'; builtAt = '2026-12-24T10:00:00Z' })
                lastBuild   = @{ package = 'alpha'; flavor = 'prod'; kind = 'release'; version = '1.2.0'; builtAt = '2026-12-24T10:00:00Z' }
                channels    = @(
                    @{
                        key        = 'wg-alpha'
                        channel    = 'winget'
                        kind       = 'winget'
                        package    = 'alpha'
                        title      = 'winget'
                        status     = 'submitted'
                        live       = @{ version = '1.0.0'; at = '2026-12-10T00:00:00Z' }
                        inFlight   = @(@{ version = '1.2.0'; state = 'submitted'; at = '2026-12-24T11:00:00Z' })
                        superseded = @(@{ version = '1.1.0'; state = 'pending'; at = '2026-12-20T00:00:00Z' })
                        legacyApi  = 0
                    }
                    @{
                        key        = 'pl-alpha'
                        channel    = 'play'
                        kind       = 'play'
                        package    = 'alpha'
                        title      = 'Play'
                        status     = 'blocked'
                        live       = $null
                        inFlight   = @(@{ version = '1.2.0'; state = 'blocked'; at = '2026-12-24T11:00:00Z' })
                        superseded = @()
                        legacyApi  = 2
                    }
                )
                unpublished = @(@{ package = 'alpha'; flavor = 'dbg'; version = '1.3.0'; builtAt = '2026-12-25T09:00:00Z' })
                warnings    = @('sample warning')
            }
            @{
                key       = 'no-ledger-app'
                rank      = 2
                path      = (New-ScratchDir 'case3-no-ledger')
                dir       = 'docs/releases'
                hasLedger = $false
                error     = $null
                builds    = @()
                channels  = @()
            }
            @{
                key       = 'err-app'
                rank      = 3
                path      = (New-ScratchDir 'case3-err')
                dir       = 'docs/releases'
                hasLedger = $true
                error     = 'bad schema 9'
                builds    = @()
                channels  = @()
            }
        )
    } | ConvertTo-Json -Depth 12

    $c3Snap = $reader.ParsePqReleasesJson($c3Payload, $null, $null, 10, $true)
    $rAlpha = $c3Snap.Repos[0]
    $rNoLed = $c3Snap.Repos[1]
    $rErr = $c3Snap.Repos[2]
    Assert-Check '3.1 ParsePqReleasesJson preserves superseded, blocked, Play confirm, unpublished, warnings' (
        $c3Snap.Probed -and $c3Snap.Repos.Count -eq 3 -and
        $rAlpha.ChannelsByColumn['winget'][0].State -eq $ChState::InReview -and
        $rAlpha.ChannelsByColumn['winget'][0].Superseded.Count -eq 1 -and
        $rAlpha.ChannelsByColumn['play'][0].State -eq $ChState::Blocked -and
        $rAlpha.ChannelsByColumn['play'][0].LegacyApiCount -eq 2 -and
        $rAlpha.ChannelsByColumn['play'][0].RequiresOwnerConfirm -and
        $rAlpha.UnpublishedBuilds.Count -eq 1 -and
        $rAlpha.Warnings.Contains('sample warning') -and
        $rNoLed.StatusLabel -ceq 'no ledger' -and $null -eq $rNoLed.ClosedWithoutBuildCount -and
        $rErr.StatusLabel -ceq 'error' -and $null -eq $rErr.ClosedWithoutBuildCount
    )

    $c3Empty = $reader.ParsePqReleasesJson('')
    $c3Bad = $reader.ParsePqReleasesJson('{not-json')
    Assert-Check '3.2 ParsePqReleasesJson empty and corrupt inputs emit warnings without throwing' (
        $c3Empty.Repos.Count -eq 0 -and $c3Empty.Warnings.Count -gt 0 -and
        $c3Bad.Repos.Count -eq 0 -and $c3Bad.Warnings.Count -gt 0
    )

    # ---- 4: ClosedWithoutBuildCount parity, threshold, clamping, sorting ----
    function New-BacklogRepo([string]$Name, [int]$ImplementedAfter, [int]$ImplementedBefore, [bool]$IncludeBadDate, [string]$BuiltAt = '2026-12-20T10:15:45Z') {
        $dir = New-ScratchDir $Name
        $led = Join-Path $dir 'docs\releases'
        Write-Utf8 (Join-Path $led 'channels.json') '{"schema":"1","packages":[{"id":"p"}],"channels":[{"key":"gh","channel":"github","package":"p"}]}'
        if ($BuiltAt) {
            Write-Utf8 (Join-Path $led 'builds.json') (@{ schema = '1'; builds = @(@{ package = 'p'; flavor = 'f'; kind = 'debug'; version = '1.0'; builtAt = $BuiltAt }) } | ConvertTo-Json -Depth 6)
        }
        $rows = [Collections.Generic.List[string]]::new()
        for ($i = 1; $i -le $ImplementedAfter; $i++) {
            # Same minute as builtAt (10:15 < 10:15:45) must still count due to minute-floor cutoff.
            $rows.Add('{"id":"T-' + ('{0:D4}' -f $i) + '","status":"Implemented","updated":"2026-12-20T10:15:00Z"}')
        }
        for ($j = 1; $j -le $ImplementedBefore; $j++) {
            $rows.Add('{"id":"B-' + ('{0:D4}' -f $j) + '","status":"Implemented","updated":"2026-12-20T10:14:00Z"}')
        }
        if ($IncludeBadDate) {
            $rows.Add('{"id":"U-0001","status":"Implemented","updated":"not-a-date"}')
        }
        $rows.Add('{"id":"D-0001","status":"Draft","updated":"2026-12-25T10:00:00Z"}')
        Write-Utf8 (Join-Path $dir 'PLAN\spec-catalog.jsonl') ($rows -join "`n")
        return $dir
    }

    $r9Path = New-BacklogRepo 'case4-nine' 9 2 $false
    $r10Path = New-BacklogRepo 'case4-ten' 9 1 $true # 9 at minute floor + 1 bad date = 10
    $rNoBuildPath = New-BacklogRepo 'case4-nobuild' 3 0 $false ''
    $rNoCatPath = New-ScratchDir 'case4-nocat'
    Write-Utf8 (Join-Path $rNoCatPath 'docs\releases\channels.json') '{"schema":"1","packages":[{"id":"p"}],"channels":[]}'
    Write-Utf8 (Join-Path $rNoCatPath 'docs\releases\builds.json') '{"schema":"1","builds":[{"package":"p","flavor":"f","kind":"release","version":"1.0","builtAt":"2026-12-20T10:00:00Z"}]}'
    $rNoLedPath = New-ScratchDir 'case4-noled'

    $c4Portfolio = New-ScratchDir 'case4-portfolio'
    Write-Utf8 (Join-Path $c4Portfolio 'repos.json') (@{
        repos = @(
            @{ key = 'nine-app'; path = $r9Path; rank = 1 }
            @{ key = 'ten-app'; path = $r10Path; rank = 5 }
            @{ key = 'nobuild-app'; path = $rNoBuildPath; rank = 2 }
            @{ key = 'nocat-app'; path = $rNoCatPath; rank = 3 }
            @{ key = 'noled-app'; path = $rNoLedPath; rank = 4 }
        )
    } | ConvertTo-Json -Depth 6)

    $c4Snap = $reader.ReadFromPortfolio($c4Portfolio, $null, 10, $SortMode::BacklogOverdueFirst)
    $byKey = @{}
    foreach ($rr in $c4Snap.Repos) { $byKey[$rr.Key] = $rr }
    Assert-Check '4.1 ClosedWithoutBuildCount minute floor & bad-date err-high & threshold 10 (9 vs 10)' (
        $byKey['nine-app'].ClosedWithoutBuildCount -eq 9 -and -not $byKey['nine-app'].IsBacklogOverdue -and
        $byKey['ten-app'].ClosedWithoutBuildCount -eq 10 -and $byKey['ten-app'].IsBacklogOverdue
    ) "nine=$($byKey['nine-app'].ClosedWithoutBuildCount) ten=$($byKey['ten-app'].ClosedWithoutBuildCount)"
    Assert-Check '4.2 missing ledger / missing catalog / no builds return null (never 0)' (
        $null -eq $byKey['noled-app'].ClosedWithoutBuildCount -and $byKey['noled-app'].ClosedWithoutBuildReason -ceq 'no release ledger' -and
        $null -eq $byKey['nocat-app'].ClosedWithoutBuildCount -and $byKey['nocat-app'].ClosedWithoutBuildReason -ceq 'ticket ledger not read' -and
        $null -eq $byKey['nobuild-app'].ClosedWithoutBuildCount -and $byKey['nobuild-app'].ClosedWithoutBuildReason -ceq 'no build recorded'
    )
    Assert-Check '4.3 BacklogOverdueFirst puts overdue build first and clamps threshold 1..500' (
        $c4Snap.Repos[0].Key -ceq 'ten-app' -and $c4Snap.Repos[1].Key -ceq 'nine-app' -and
        $SnapshotType::ClampOverdueThreshold(0) -eq 1 -and
        $SnapshotType::ClampOverdueThreshold(999) -eq 500
    ) "order=$(($c4Snap.Repos | ForEach-Object { $_.Key }) -join ',')"

    # ---- 5: ReadPrepChecklist & ReadCurrentReleaseNumber ----
    $c5Repo = New-ScratchDir 'case5-prep'
    $c5Plan = Join-Path $c5Repo 'PLAN'
    Write-Utf8 (Join-Path $c5Plan 'RELEASE_QUEUE.md') @"
# Release Queue
current-next-release: 42
41
APP-0001_fix-crash 26-12-20 10:00 Draft
42
APP-0002_prep-doc 26-12-20 10:00 Approved
43
APP-0003_later 26-12-20 10:00 Draft
"@
    Write-Utf8 (Join-Path $c5Plan 'APP-0002_prep-doc.md') "# APP-0002`n**Status:** Approved`n**Stage:** release-prep-docs`n`n## 1. Body`n"
    Write-Utf8 (Join-Path $c5Plan 'APP-0004_after.md') "# APP-0004`n**Status:** Draft`n**Stage:** after-release`n`n## 1. Body`n"
    Write-Utf8 (Join-Path $c5Plan 'APP-0005_rp.md') "# APP-0005`n**Status:** Draft`n**Stage:** release-prep`n`n## 1. Body`n"
    Write-Utf8 (Join-Path $c5Plan 'spec-catalog.jsonl') (@(
        '{"id":"APP-0001","name":"fix-crash","status":"Draft","file":"PLAN/APP-0001_fix-crash.md"}'
        '{"id":"APP-0002","name":"prep-doc","status":"Approved","file":"PLAN/APP-0002_prep-doc.md"}'
        '{"id":"APP-0003","name":"later","status":"Draft","file":"PLAN/APP-0003_later.md"}'
        '{"id":"APP-0004","name":"after","status":"Draft","file":"PLAN/APP-0004_after.md"}'
        '{"id":"APP-0005","name":"rp","status":"Draft","file":"PLAN/APP-0005_rp.md"}'
        '{"id":"APP-0006","name":"blk","status":"BlockExternal","file":"PLAN/APP-0006_blk.md"}'
        '{"id":"APP-0007","name":"ready-unshipped","status":"Implemented"}'
        '{"id":"APP-0008","name":"ready-shipped","status":"Verified","shipments":[{"release":"40","version":"1.0"}]}'
        '{"id":"APP-0009","name":"ready-pkg","status":"BlockNeedUserTest","package":"42","shipments":[{"release":"40","version":"1.0"}]}'
    ) -join "`n")

    $relNum = $reader.ReadCurrentReleaseNumber($c5Repo)
    $prepMissing = $reader.ReadPrepChecklist($c5Repo)
    Assert-Check '5.1 missing release-prep.json + RELEASE_QUEUE number + held prep & release-ready counts' (
        $relNum -ceq '42' -and -not $prepMissing.Exists -and $prepMissing.Valid -and -not $prepMissing.Open -and
        -not $prepMissing.FreezeActive -and $prepMissing.HeldReleasePrepCount -eq 2 -and
        $prepMissing.HeldAfterReleaseCount -eq 0 -and $prepMissing.ReleaseReadyTicketCount -eq 2 -and
        @($prepMissing.OpenPreReleaseBlockers | ForEach-Object { $_.Id }) -contains 'APP-0001' -and
        @($prepMissing.OpenPreReleaseBlockers | ForEach-Object { $_.Id }) -contains 'APP-0006'
    ) "held=$($prepMissing.HeldReleasePrepCount) ready=$($prepMissing.ReleaseReadyTicketCount) blk=$(($prepMissing.OpenPreReleaseBlockers | ForEach-Object { $_.Id }) -join ',')"

    $phaseResults = @{}
    foreach ($ph in @('runs', 'fixes', 'window-freeze', 'docs', 'gate')) {
        Write-Utf8 (Join-Path $c5Plan 'release-prep.json') (@{
            schema      = 1
            open        = $true
            phase       = $ph
            note        = "phase $ph"
            openedAt    = '2026-12-25T08:00:00Z'
            updatedAt   = '2026-12-25T09:00:00Z'
            docsAllowed = @(@{ id = 'APP-0002'; words = 'ok'; at = '2026-12-25T08:30:00Z' })
        } | ConvertTo-Json -Depth 6)
        $phaseResults[$ph] = $reader.ReadPrepChecklist($c5Repo)
    }
    Assert-Check '5.2 all 5 phases freeze semantics & docsAllowed respected' (
        -not $phaseResults['runs'].FreezeActive -and $phaseResults['runs'].HeldReleasePrepCount -eq 0 -and
        -not $phaseResults['fixes'].FreezeActive -and $phaseResults['fixes'].HeldAfterReleaseCount -eq 0 -and
        $phaseResults['window-freeze'].FreezeActive -and $phaseResults['window-freeze'].HeldAfterReleaseCount -eq 1 -and
        $phaseResults['docs'].FreezeActive -and $phaseResults['gate'].FreezeActive -and
        $phaseResults['gate'].HeldAfterReleaseIds[0] -ceq 'APP-0004'
    )

    Write-Utf8 (Join-Path $c5Plan 'release-prep.json') '{corrupt'
    $prepCorrupt = $reader.ReadPrepChecklist($c5Repo)
    Write-Utf8 (Join-Path $c5Plan 'release-prep.json') '{"schema":1,"open":true,"phase":"bogus"}'
    $prepBadPhase = $reader.ReadPrepChecklist($c5Repo)
    Assert-Check '5.3 corrupt JSON and invalid phase emit warnings without throwing' (
        $prepCorrupt.Exists -and -not $prepCorrupt.Valid -and -not $prepCorrupt.Open -and $prepCorrupt.Warning.Contains('invalid JSON') -and
        $prepBadPhase.Exists -and -not $prepBadPhase.Valid -and -not $prepBadPhase.Open -and $prepBadPhase.Warning.Contains('bogus')
    )

    # ---- 6: ReadDeliverySummary & ReadLastDailyWatchAt ----
    $c6DeliveryRoot = New-ScratchDir 'case6-delivery'
    $c6KeyDir = Join-Path $c6DeliveryRoot 'alpha-app'
    $c6VerDir = Join-Path $c6KeyDir '2026.1225.1'
    $hashA = 'a' * 64
    $hashB = 'b' * 64
    Write-Utf8 (Join-Path $c6KeyDir 'LATEST') "2026.1225.1`n"
    Write-Utf8 (Join-Path $c6VerDir 'alpha.apk') 'fake-apk'
    Write-Utf8 (Join-Path $c6VerDir 'alpha.apk.sha256') "$hashA  alpha.apk`n"
    Write-Utf8 (Join-Path $c6VerDir 'alpha.exe') 'fake-exe'
    Write-Utf8 (Join-Path $c6VerDir 'alpha.exe.sha256') "$hashB  alpha.exe`n"
    Write-Utf8 (Join-Path $c6VerDir 'partial.tmp') 'ignore'

    $delOk = $reader.ReadDeliverySummary('alpha-app', $c6DeliveryRoot)
    $missingRoot = Join-Path $scratch 'never-create-this-root'
    $delNoRoot = $reader.ReadDeliverySummary('alpha-app', $missingRoot)
    $delNoLatest = $reader.ReadDeliverySummary('missing-app', $c6DeliveryRoot)
    $delTraversal = $reader.ReadDeliverySummary('..\escape', $c6DeliveryRoot)

    Assert-Check '6.1 ReadDeliverySummary reads LATEST, artifact names, .sha256 sidecars, DeliveredAt' (
        $delOk.Available -and $delOk.Version -ceq '2026.1225.1' -and $null -ne $delOk.DeliveredAt -and
        ($delOk.ArtifactNames -join ',') -ceq 'alpha.apk,alpha.exe' -and
        $delOk.Sha256ByArtifact['alpha.apk'] -ceq $hashA -and
        $delOk.Sha256ByArtifact['alpha.exe'] -ceq $hashB
    )
    Assert-Check '6.2 missing root/LATEST/traversal return unavailable without creating dirs' (
        -not $delNoRoot.Available -and -not [IO.Directory]::Exists($missingRoot) -and
        -not $delNoLatest.Available -and -not $delTraversal.Available
    )

    $c6Port = New-ScratchDir 'case6-port'
    $noDw = $reader.ReadLastDailyWatchAt($c6Port)
    Write-Utf8 (Join-Path $c6Port 'daily-watch-run.json') '{"finishedAt":"2026-12-25T09:10:00Z","startedAt":"2026-12-25T09:00:00Z"}'
    $dwFinished = $reader.ReadLastDailyWatchAt($c6Port)
    Write-Utf8 (Join-Path $c6Port 'daily-watch-run.json') '{"startedAt":"2026-12-25T08:05:00Z"}'
    $dwStarted = $reader.ReadLastDailyWatchAt($c6Port)
    Write-Utf8 (Join-Path $c6Port 'daily-watch-run.json') '{bad'
    $dwWarnings = [Collections.Generic.List[string]]::new()
    $dwBad = $reader.ReadLastDailyWatchAt($c6Port, $dwWarnings)
    Assert-Check '6.3 ReadLastDailyWatchAt handles finishedAt, startedAt fallback, missing, and corrupt JSON' (
        $null -eq $noDw -and
        $dwFinished.UtcDateTime.Hour -eq 9 -and $dwFinished.UtcDateTime.Minute -eq 10 -and
        $dwStarted.UtcDateTime.Hour -eq 8 -and $dwStarted.UtcDateTime.Minute -eq 5 -and
        $null -eq $dwBad -and $dwWarnings.Count -eq 1
    )

    # ---- 7: static guards with negative self-check ----
    function Test-ReleaseSourceForbidden([string]$Text, [bool]$AllowProcessRunner = $false) {
        $rules = [ordered]@{
            'wpf'      = '\bSystem\.Windows\b|\bPresentationFramework\b'
            'network'  = '\b(HttpClient|WebClient|WebRequest|TcpListener|TcpClient|UdpClient|Socket|HttpListener|NetworkStream|SslStream)\b'
            'writes'   = '\bFile\.(Write|Append|Delete|Move|Copy)\w*|\bFileAccess\.(Write|ReadWrite)\b|\bDirectory\.(CreateDirectory|Delete|Move)\w*'
            'timer'    = '\b(DispatcherTimer|PeriodicTimer|System\.Timers|System\.Threading\.Timer|new\s+Timer\s*\()\b'
            'release'  = '(?i)\b(git\s+tag|git\s+push|gh\s+release\s+create|msstore\s+(submit|publish)|Store-Submission\.ps1|release\.ps1)\b'
            'product'  = '(?i)\b(FastMediaSorter|CyrFlip|serzhyale|FMS_)\b'
            'ellipsis' = '\.\.\.'
        }
        if (-not $AllowProcessRunner) {
            $rules['process'] = '\bSystem\.Diagnostics\.Process\b|\bProcess\.Start\b|\bProcessStartInfo\b'
        }
        $hits = [Collections.Generic.List[string]]::new()
        foreach ($rule in $rules.GetEnumerator()) {
            if ([regex]::IsMatch($Text, $rule.Value)) { $hits.Add($rule.Key) }
        }
        return @($hits)
    }

    $violations = [Collections.Generic.List[string]]::new()
    foreach ($file in $sources) {
        $name = [IO.Path]::GetFileName($file)
        $allowProc = ($name -ceq 'IReleaseCommandCenterFeed.cs')
        $bad = @(Test-ReleaseSourceForbidden ([IO.File]::ReadAllText($file)) -AllowProcessRunner:$allowProc)
        if ($bad.Count -gt 0) {
            $violations.Add("${name}: $($bad -join ',')")
        }
    }
    $negHits = @(Test-ReleaseSourceForbidden 'System.Windows.Window; new HttpClient(); File.WriteAllText("a","b"); new PeriodicTimer(); git push; Process.Start("x"); // FastMediaSorter ...')
    Assert-Check '7.1 static guard clean on Releases/*.cs' ($violations.Count -eq 0) ($violations -join '; ')
    Assert-Check '7.2 static guard negative self-check catches all 8 classes' ($negHits.Count -eq 8) ($negHits -join ',')

    # ---- 8: ProcessReleaseCliRunner allowlist ----
    $ProcRunner = [PQShell.Modern.Releases.ProcessReleaseCliRunner]
    $ReqType = [PQShell.Modern.Releases.ReleaseCliRequest]
    $RespType = [PQShell.Modern.Releases.ReleaseCliResponse]
    $DelegateRunner = [PQShell.Modern.Releases.DelegateReleaseCliRunner]
    $ProbeStageSvc = [PQShell.Modern.Releases.ReleaseProbeAndStagingService]
    $BuildDelSvc = [PQShell.Modern.Releases.BuildDeliveryService]
    $OutcomeEnum = [PQShell.Modern.Releases.ReleaseActionOutcome]
    $ProbeStatusEnum = [PQShell.Modern.Releases.ReleaseProbeChannelStatus]
    $StageStatusEnum = [PQShell.Modern.Releases.StoreStagingStepStatus]

    function Test-Allow([string]$Script, [string[]]$CliArgs) {
        $why = ''
        $ok = $ProcRunner::IsAllowedRequest([PQShell.Modern.Releases.ReleaseCliRequest]@{ ScriptPath = $Script; Arguments = $CliArgs }, [ref]$why)
        return $ok
    }

    $allowOk = (Test-Allow 'C:\h\releases\release-ledger.ps1' @('probe', '-RepoRoot', 'C:\r')) -and
        (Test-Allow 'C:\h\portfolio\pq.ps1' @('releases', '-Probe', '-Json')) -and
        (Test-Allow 'C:\h\portfolio\build-deliver.ps1' @('-Project', 'alpha', '-Json')) -and
        (Test-Allow 'C:\h\portfolio\stage-store-publish.ps1' @('-Project', 'alpha', '-Json'))
    $refuseOk = -not (Test-Allow 'C:\h\releases\release-ledger.ps1' @('publish', '-Key', 'gh')) -and
        -not (Test-Allow 'C:\h\releases\release-ledger.ps1' @('confirm', '-Key', 'pl')) -and
        -not (Test-Allow 'C:\h\portfolio\pq.ps1' @('releases', '-Json')) -and
        -not (Test-Allow 'C:\h\portfolio\pq.ps1' @('start')) -and
        -not (Test-Allow 'C:\h\portfolio\stage-store-publish.ps1' @('-Project', 'alpha', '-SetStatus')) -and
        -not (Test-Allow 'C:\h\portfolio\stage-store-publish.ps1' @('-Project', 'alpha', '-Commit')) -and
        -not (Test-Allow 'C:\h\portfolio\build-deliver.ps1' @('-Project', 'alpha', '-Upload')) -and
        -not (Test-Allow 'C:\h\portfolio\build-deliver.ps1' @('-Project', 'alpha', '-Tag')) -and
        -not (Test-Allow 'C:\h\portfolio\other-script.ps1' @('-Project', 'alpha'))
    Assert-Check '8.1 ProcessReleaseCliRunner allowlist accepts 4 canonical commands & refuses forbidden verbs/flags' ($allowOk -and $refuseOk) "allow=$allowOk refuse=$refuseOk"

    # ---- 9: Live Channel Probe (single-project & all-channel) ----
    $c9Port = New-ScratchDir 'case9-portfolio'
    $c9Repo = New-ScratchDir 'case9-repo'
    $c9NoLed = New-ScratchDir 'case9-noled'
    $c9Ledger = Join-Path $c9Repo 'docs\releases'
    Write-Utf8 (Join-Path $c9Ledger 'channels.json') (@{
        schema   = '1'
        packages = @(@{ id = 'alpha'; title = 'Alpha' })
        channels = @(
            @{ key = 'gh-alpha'; channel = 'github'; package = 'alpha' }
            @{ key = 'wg-alpha'; channel = 'winget'; package = 'alpha' }
            @{ key = 'ms-alpha'; channel = 'msstore'; package = 'alpha' }
            @{ key = 'pl-alpha'; channel = 'play'; package = 'alpha' }
        )
    } | ConvertTo-Json -Depth 8)
    Write-Utf8 (Join-Path $c9Ledger 'history.jsonl') '{"at":"2026-12-20T09:00:00Z","key":"pl-alpha","package":"alpha","version":"3.2.0","state":"submitted","source":"manual"}'
    Write-Utf8 (Join-Path $c9Port 'repos.json') (@{
        repos = @(
            @{ key = 'alpha'; path = $c9Repo; rank = 1 }
            @{ key = 'noled'; path = $c9NoLed; rank = 2 }
        )
    } | ConvertTo-Json -Depth 6)

    $lastProbeReq = $null
    $probeCallCount = 0
    $stubProbeRunner = $DelegateRunner::new([Func[PQShell.Modern.Releases.ReleaseCliRequest, PQShell.Modern.Releases.ReleaseCliResponse]]{
        param($req)
        $script:lastProbeReq = $req
        $script:probeCallCount++
        $out = @(
            'recorded    gh-alpha       2.0.0 live'
            'same        wg-alpha       1.5.0 submitted'
            'unverified  ms-alpha       msstore is not on PATH'
            'recorded    pl-alpha       3.2.0 live'
            'reading     pl-alpha       track production, lifecycle IN_REVIEW, versionCodes 32; scoped to this track and these version codes'
        ) -join "`n"
        return [PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 0; StandardOutput = $out }
    })
    $probeSvc = $ProbeStageSvc::new('C:\harness', $c9Port, $stubProbeRunner, $reader, $null)
    $pSingle = $probeSvc.ProbeProjectAsync('alpha', $true, $null, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    $pByKey = @{}
    foreach ($o in $pSingle.Outcomes) { $pByKey[$o.ChannelKey] = $o }
    Assert-Check '9.1 single-project probe args, changed/unchanged/unverified, NewlyPublished & Play rule 12' (
        $pSingle.Ok -and $pSingle.DryRun -and
        $lastProbeReq.ScriptName -ceq 'release-ledger.ps1' -and
        ($lastProbeReq.Arguments -join ' ') -ceq "probe -RepoRoot $c9Repo -DryRun" -and
        $pByKey['gh-alpha'].Status -eq $ProbeStatusEnum::Changed -and $pByKey['gh-alpha'].IsNewlyPublished -and
        $pByKey['wg-alpha'].Status -eq $ProbeStatusEnum::Unchanged -and
        $pByKey['ms-alpha'].Status -eq $ProbeStatusEnum::Unverified -and $pByKey['ms-alpha'].Detail.Contains('msstore is not on PATH') -and
        $pByKey['pl-alpha'].Status -eq $ProbeStatusEnum::Unverified -and -not $pByKey['pl-alpha'].IsNewlyPublished -and
        $pByKey['pl-alpha'].RequiresOwnerConfirm -and $pByKey['pl-alpha'].IsStalledReview -and
        $pByKey['pl-alpha'].PlayManualConfirmCommand.Contains('confirm -RepoRoot') -and
        $pSingle.NewlyPublished.Count -eq 1 -and $pSingle.NewlyPublished[0].ChannelKey -ceq 'gh-alpha' -and
        $pSingle.Warnings.Count -ge 1
    ) "ok=$($pSingle.Ok) chg=$($pSingle.ChangedCount) unch=$($pSingle.UnchangedCount) unv=$($pSingle.UnverifiedCount) warns=$($pSingle.Warnings.Count)"

    $callsBefore = $probeCallCount
    $pNoLed = $probeSvc.ProbeProjectAsync('noled', $false, $null, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    Assert-Check '9.2 no-ledger project skipped without CLI call' (
        $pNoLed.Ok -and $pNoLed.Outcome -eq $OutcomeEnum::Skipped -and $probeCallCount -eq $callsBefore
    )

    $offlineRunner = $DelegateRunner::new([Func[PQShell.Modern.Releases.ReleaseCliRequest, PQShell.Modern.Releases.ReleaseCliResponse]]{
        param($req)
        return [PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 1; StandardError = 'network offline' }
    })
    $pOff = $ProbeStageSvc::new('C:\harness', $c9Port, $offlineRunner, $reader, $null).ProbeProjectAsync('alpha', $false, $null, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    Assert-Check '9.3 offline probe failure reports Failed outcome & reason' (
        -not $pOff.Ok -and $pOff.Outcome -eq $OutcomeEnum::Failed -and $pOff.FailedCount -eq 1 -and $pOff.Message.Contains('network offline')
    )

    $allJsonReq = $null
    $allJsonRunner = $DelegateRunner::new([Func[PQShell.Modern.Releases.ReleaseCliRequest, PQShell.Modern.Releases.ReleaseCliResponse]]{
        param($req)
        $script:allJsonReq = $req
        $payload = @{
            dryRun = $true
            probe  = @(
                @{ repo = 'alpha'; key = 'gh-alpha'; kind = 'github'; result = 'changed'; detail = '2.1.0 live'; confirm = '' }
                @{ repo = 'alpha'; key = 'pl-alpha'; kind = 'play'; result = 'changed'; detail = '3.3.0 live'; confirm = 'pwsh -NoProfile -File "x\release-ledger.ps1" confirm -RepoRoot "C:\r" -Key pl-alpha -Version 3.3.0 -State live' }
                @{ repo = 'beta'; key = ''; kind = ''; result = 'failed'; detail = 'repo error'; confirm = '' }
            )
            releases = @{
                generatedAt = '2026-12-25T12:00:00Z'
                repos       = @(@{ key = 'alpha'; rank = 1; path = $c9Repo; dir = 'docs/releases'; hasLedger = $true; builds = @(); channels = @() })
            }
        } | ConvertTo-Json -Depth 10
        return [PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 1; StandardOutput = $payload }
    })
    $pAll = $ProbeStageSvc::new('C:\harness', $c9Port, $allJsonRunner, $reader, $null).ProbeAllChannelsAsync('alpha', $true, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    Assert-Check '9.4 all-channel probe JSON preserves partial outcomes, Play rule 12 & refreshed snapshot' (
        -not $pAll.Ok -and $pAll.ExitCode -eq 1 -and $pAll.FailedCount -eq 1 -and
        $allJsonReq.ScriptName -ceq 'pq.ps1' -and ($allJsonReq.Arguments -join ' ') -ceq 'releases -Probe -Json -Repo alpha -DryRun' -and
        $pAll.Outcomes.Count -eq 3 -and $pAll.NewlyPublished.Count -eq 1 -and
        $pAll.Outcomes[1].RequiresOwnerConfirm -and $pAll.Outcomes[1].Status -eq $ProbeStatusEnum::Unverified -and
        $null -ne $pAll.RefreshedSnapshot -and $pAll.RefreshedSnapshot.Repos.Count -eq 1
    ) "outcomes=$($pAll.Outcomes.Count) fail=$($pAll.FailedCount)"

    $allTextRunner = $DelegateRunner::new([Func[PQShell.Modern.Releases.ReleaseCliRequest, PQShell.Modern.Releases.ReleaseCliResponse]]{
        param($req)
        $text = @(
            'alpha            probe (dry run)'
            '  gh-alpha       changed: 2.2.0 live'
            '  wg-alpha       unchanged'
            '  pl-alpha       unchanged'
            '  pl-alpha       reading: track production, lifecycle APPROVED_NOT_PUBLISHED, versionCodes 33; scoped to this track'
            '                 manual confirm needed (a Play probe writes nothing): pwsh -NoProfile -File "r.ps1" confirm -RepoRoot "C:\r" -Key pl-alpha -Version 3.3.0 -State live'
        ) -join "`n"
        return [PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 0; StandardOutput = $text }
    })
    $pText = $ProbeStageSvc::new('C:\harness', $c9Port, $allTextRunner, $reader, $null).ProbeAllChannelsAsync($null, $true, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    Assert-Check '9.5 all-channel probe plain-text fallback parses reading, stalled review & Play confirm' (
        $pText.Ok -and $pText.Outcomes.Count -eq 3 -and $pText.ChangedCount -eq 1 -and
        $pText.Outcomes[2].RequiresOwnerConfirm -and $pText.Outcomes[2].IsStalledReview -and
        $pText.Outcomes[2].PlayManualConfirmCommand.Contains('confirm -RepoRoot')
    ) "outcomes=$($pText.Outcomes.Count)"

    # ---- 10: Build & Deliver + Android notification callback ----
    $c10DelRoot = New-ScratchDir 'case10-delivery'
    $c10VerDir = Join-Path $c10DelRoot 'alpha\2026.1225.2200'
    $c10Hash = 'c' * 64
    Write-Utf8 (Join-Path $c10DelRoot 'alpha\LATEST') "2026.1225.2200`n"
    Write-Utf8 (Join-Path $c10VerDir 'alpha.apk') 'fake-apk'
    Write-Utf8 (Join-Path $c10VerDir 'alpha.apk.sha256') "$c10Hash  alpha.apk`n"

    $delReq = $null
    $delRunner = $DelegateRunner::new([Func[PQShell.Modern.Releases.ReleaseCliRequest, PQShell.Modern.Releases.ReleaseCliResponse]]{
        param($req)
        $script:delReq = $req
        $json = @{
            project       = 'alpha'
            version       = '2026.1225.2200'
            versionSource = 'artifact'
            artifacts     = @((Join-Path $c10VerDir 'alpha.apk'))
            sha256        = @($c10Hash)
            at            = '2026-12-25T22:00:00Z'
            delivered     = $true
            root          = $c10DelRoot
            dir           = $c10VerDir
            ticket        = 'APP-0042'
            tokenWaited   = 1.5
        } | ConvertTo-Json -Compress
        return [PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 0; StandardOutput = $json }
    })
    $notified = [Collections.Generic.List[object]]::new()
    $notifier = [Action[PQShell.Modern.Releases.ReleaseDeliveryResult]]{ param($r) $notified.Add($r) }
    $bdSvc = $BuildDelSvc::new('C:\harness', $c9Port, $delRunner, $reader, $c10DelRoot, $notifier)
    $dOk = $bdSvc.BuildAndDeliverAsync('alpha', 'APP-0042', $null, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    Assert-Check '10.1 Build & Deliver parses JSON, refreshes disk summary & fires Android notify callback' (
        $dOk.Ok -and $dOk.Delivered -and $dOk.Version -ceq '2026.1225.2200' -and
        $dOk.Sha256ByArtifact['alpha.apk'] -ceq $c10Hash -and $dOk.TokenWaitedSeconds -eq 1.5 -and
        $null -ne $dOk.RefreshedSummary -and $dOk.RefreshedSummary.Available -and
        $dOk.AndroidNotificationSent -and $notified.Count -eq 1 -and
        $delReq.ScriptName -ceq 'build-deliver.ps1' -and
        ($delReq.Arguments -join ' ') -ceq "-Project alpha -Ticket APP-0042 -DeliveryRoot $c10DelRoot -Json"
    ) "ok=$($dOk.Ok) ver=$($dOk.Version) notified=$($notified.Count)"

    $throwNotifier = [Action[PQShell.Modern.Releases.ReleaseDeliveryResult]]{ param($r) throw 'bridge disconnected' }
    $dNotifyErr = $BuildDelSvc::new('C:\harness', $c9Port, $delRunner, $reader, $c10DelRoot, $throwNotifier).BuildAndDeliverAsync('alpha', $null, $null, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    Assert-Check '10.2 throwing Android notifier records error without failing delivery' (
        $dNotifyErr.Ok -and -not $dNotifyErr.AndroidNotificationSent -and $dNotifyErr.AndroidNotificationError.Contains('bridge disconnected')
    )

    $failNotified = 0
    $failNotifier = [Action[PQShell.Modern.Releases.ReleaseDeliveryResult]]{ param($r) $script:failNotified++ }
    $failExit3 = $DelegateRunner::new([Func[PQShell.Modern.Releases.ReleaseCliRequest, PQShell.Modern.Releases.ReleaseCliResponse]]{
        param($req)
        return [PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 3; StandardError = '{"ok":false,"error":"BuildFailed: exit code 1","code":3}' }
    })
    $dFail3 = $BuildDelSvc::new('C:\harness', $c9Port, $failExit3, $reader, $c10DelRoot, $failNotifier).BuildAndDeliverAsync('alpha', $null, $null, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    $dBadKey = $BuildDelSvc::new('C:\harness', $c9Port, $delRunner, $reader, $c10DelRoot, $failNotifier).BuildAndDeliverAsync('..\bad', $null, $null, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    $corruptRunner = $DelegateRunner::new([Func[PQShell.Modern.Releases.ReleaseCliRequest, PQShell.Modern.Releases.ReleaseCliResponse]]{
        param($req)
        return [PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 0; StandardOutput = '{not-json' }
    })
    $dCorrupt = $BuildDelSvc::new('C:\harness', $c9Port, $corruptRunner, $reader, $c10DelRoot, $failNotifier).BuildAndDeliverAsync('alpha', $null, $null, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    Assert-Check '10.3 Build & Deliver failure diagnostics (exit 3, traversal, corrupt JSON) never fire notifier' (
        -not $dFail3.Ok -and $dFail3.ExitCode -eq 3 -and $dFail3.Message.Contains('BuildFailed') -and
        -not $dBadKey.Ok -and $dBadKey.Outcome -eq $OutcomeEnum::Refused -and
        -not $dCorrupt.Ok -and $dCorrupt.Message.Contains('unreadable JSON') -and
        $failNotified -eq 0
    )

    # ---- 11: Safe Store Staging ----
    $c11Repo = New-ScratchDir 'case11-store-repo'
    $c11Out = New-ScratchDir 'case11-store-out'
    $frozenPub = $ProbeStageSvc::FrozenStorePublisher
    $c11Hash = 'd' * 64
    Write-Utf8 (Join-Path $c11Repo 'STORE_PUBLISHING.md') @"
# Store Publishing
| Field | Value |
| --- | --- |
| ``Package/Identity/Name`` | ``SZA.SampleApp`` |
| ``Package/Identity/Publisher`` | ``$frozenPub`` |
| ``Package/Properties/PublisherDisplayName`` | ``SZA`` |
"@
    Write-Utf8 (Join-Path $c11Repo 'msix\merge-listing-export.ps1') '# stub'
    Write-Utf8 (Join-Path $c11Out 'WACK-COMMAND.txt') 'appcert.exe test -app sample.msix'

    $stageReq = $null
    $stageManualRunner = $DelegateRunner::new([Func[PQShell.Modern.Releases.ReleaseCliRequest, PQShell.Modern.Releases.ReleaseCliResponse]]{
        param($req)
        $script:stageReq = $req
        $json = @{
            project      = 'sample'
            version      = '26.1225.2200.0'
            staged       = @((Join-Path $c11Out 'sample.msix'), (Join-Path $c11Out 'sample.msix.sha256'))
            sha256       = $c11Hash
            identityName = 'SZA.SampleApp'
            publisher    = $frozenPub
            wack         = $null
            outDir       = $c11Out
            report       = (Join-Path $c11Out 'STAGE-REPORT.md')
            uploaded     = $false
            steps        = @(
                @{ step = 'msix-build'; outcome = 'ok'; why = $null }
                @{ step = 'identity-readback'; outcome = 'ok'; why = $null }
                @{ step = 'wack'; outcome = 'manual'; why = 'no staged report' }
                @{ step = 'listing'; outcome = 'manual'; why = 'export-then-merge' }
            )
        } | ConvertTo-Json -Depth 8
        return [PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 0; StandardOutput = $json }
    })
    $sManual = $ProbeStageSvc::new('C:\harness', $c9Port, $stageManualRunner, $reader, $null).StageStoreAsync('sample', '26.1225.2200.0', $c11Out, $c11Repo, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    Assert-Check '11.1 safe store staging MANUAL verdict, frozen anchor, WACK command, missing preflight never PASS & uploaded=false' (
        $sManual.Ok -and -not $sManual.Uploaded -and $sManual.FrozenAnchorValid -and
        $sManual.OverallVerdict -ceq 'MANUAL' -and $sManual.PreflightVerdict -ceq 'MISSING' -and
        $sManual.WackCommand.Contains('appcert.exe') -and $sManual.ListingMergeNextStep.Contains('merge-listing-export.ps1') -and
        $stageReq.ScriptName -ceq 'stage-store-publish.ps1' -and
        ($stageReq.Arguments -join ' ') -ceq "-Project sample -Version 26.1225.2200.0 -OutDir $c11Out -Json"
    ) "verdict=$($sManual.OverallVerdict) pf=$($sManual.PreflightVerdict) m=$($sManual.ManualCount)"

    Write-Utf8 (Join-Path $c11Repo 'docs\releases\preflight.json') '{"verdict":"PASS"}'
    $stagePassRunner = $DelegateRunner::new([Func[PQShell.Modern.Releases.ReleaseCliRequest, PQShell.Modern.Releases.ReleaseCliResponse]]{
        param($req)
        $json = @{
            project      = 'sample'
            version      = '26.1225.2200.0'
            staged       = @((Join-Path $c11Out 'sample.msix'))
            sha256       = $c11Hash
            identityName = 'SZA.SampleApp'
            publisher    = $frozenPub
            wack         = 'PASS'
            outDir       = $c11Out
            report       = (Join-Path $c11Out 'STAGE-REPORT.md')
            uploaded     = $false
            steps        = @(
                @{ step = 'msix-build'; outcome = 'ok'; why = $null }
                @{ step = 'identity-readback'; outcome = 'ok'; why = $null }
                @{ step = 'wack'; outcome = 'ok'; why = 'OVERALL_RESULT=PASS' }
            )
        } | ConvertTo-Json -Depth 8
        return [PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 0; StandardOutput = $json }
    })
    $sPass = $ProbeStageSvc::new('C:\harness', $c9Port, $stagePassRunner, $reader, $null).StageStoreAsync('sample', '26.1225.2200.0', $c11Out, $c11Repo, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    Assert-Check '11.2 safe store staging PASS when preflight, anchors, WACK & sha256 all pass' (
        $sPass.Ok -and $sPass.OverallVerdict -ceq 'PASS' -and $sPass.FailCount -eq 0 -and $sPass.ManualCount -eq 0 -and $sPass.PassCount -ge 5
    ) "verdict=$($sPass.OverallVerdict) p=$($sPass.PassCount) m=$($sPass.ManualCount) f=$($sPass.FailCount)"

    $stageBadUploadRunner = $DelegateRunner::new([Func[PQShell.Modern.Releases.ReleaseCliRequest, PQShell.Modern.Releases.ReleaseCliResponse]]{
        param($req)
        $json = @{
            project      = 'sample'
            version      = '26.1225.2200.0'
            staged       = @()
            sha256       = $c11Hash
            identityName = 'SZA.SampleApp'
            publisher    = 'CN=WRONG-PUBLISHER'
            uploaded     = $true
            steps        = @()
        } | ConvertTo-Json -Depth 6
        return [PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 0; StandardOutput = $json }
    })
    $sBadVer = $ProbeStageSvc::new('C:\harness', $c9Port, $stagePassRunner, $reader, $null).StageStoreAsync('sample', '26.1225.2200.1', $c11Out, $c11Repo, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    $sBadResp = $ProbeStageSvc::new('C:\harness', $c9Port, $stageBadUploadRunner, $reader, $null).StageStoreAsync('sample', '26.1225.2200.0', $c11Out, $c11Repo, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    $stageExit2 = $DelegateRunner::new([Func[PQShell.Modern.Releases.ReleaseCliRequest, PQShell.Modern.Releases.ReleaseCliResponse]]{
        param($req)
        return [PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 2; StandardError = '{"ok":false,"error":"MsixBuildMissing: none","code":2}' }
    })
    $sExit2 = $ProbeStageSvc::new('C:\harness', $c9Port, $stageExit2, $reader, $null).StageStoreAsync('sample', '26.1225.2200.0', $c11Out, $c11Repo, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    Assert-Check '11.3 safe store staging refuses bad version, wrong publisher, uploaded=true & exit 2' (
        -not $sBadVer.Ok -and $sBadVer.Outcome -eq $OutcomeEnum::Refused -and
        -not $sBadResp.Ok -and $sBadResp.OverallVerdict -ceq 'FAIL' -and -not $sBadResp.Uploaded -and -not $sBadResp.FrozenAnchorValid -and
        @($sBadResp.Steps | Where-Object { $_.Step -ceq 'upload-forbidden' -and $_.Status -eq $StageStatusEnum::Fail }).Count -eq 1 -and
        @($sBadResp.Steps | Where-Object { $_.Step -ceq 'frozen-anchor-verify' -and $_.Status -eq $StageStatusEnum::Fail }).Count -eq 1 -and
        -not $sExit2.Ok -and $sExit2.OverallVerdict -ceq 'FAIL' -and $sExit2.Message.Contains('MsixBuildMissing')
    )
}
finally {
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        try { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
}

$clock.Stop()
$passed = $script:cases - $script:failed
"pqshell-releases-center: $($script:cases) case(s), $passed passed, $($script:failed) failed, $([Math]::Round($clock.Elapsed.TotalSeconds, 2)) s"
if ($script:failed -gt 0) { exit 1 }
exit 0
