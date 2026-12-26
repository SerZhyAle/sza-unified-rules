#requires -Version 7.0
<#
.SYNOPSIS
    Fast standalone checks for PQShell.Modern Release Center DTOs, readers, services, Go gate, hooks, coordinator, interface controllers, shell badge formatter, and state mapper (CANONR-1083, CANONR-1084, CANONR-1085, CANONR-1086, CANONR-1087).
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
      7  static guards across modern/Releases/*.cs (zero WPF outside the interface halves, zero sockets/network, zero file writes,
         zero auto-probe timers, zero upload/tag/push commands, zero Process.Start outside IReleaseCommandCenterFeed,
         zero product literals, zero ellipsis) plus negative self-check catching every forbidden class
      8  ProcessReleaseCliRunner allowlist (4 canonical commands accepted, publish/confirm/commit/tag/push/upload/SetStatus refused)
      9  live channel probe (single-project & all-channel): changed/unchanged/unverified/offline/partial-failure,
         plain-text fallback, and RELEASE-LEDGER rule 12 Play manual-confirm enforcement
     10  Build & Deliver JSON parsing, disk delivery summary refresh, Android notification callback firing,
         throwing-notifier isolation, and exit 2/3/4/corrupt-JSON/traversal failure diagnostics
     11  Safe Store Staging PASS/FAIL/MANUAL checklist parsing (STORE_PUBLISHING.md anchors, WACK-COMMAND.txt,
         listing merge next step, missing preflight never fabricated PASS, uploaded=true fail-closed)
     12  Audited Owner Go Gate (strict refusals on project/version/preflight/mode mismatches, atomic append-only
         JSONL audit persistence and newest-first read-back, corrupt line isolation, guided session hook launch)
     13  ReleaseCenterNavigationHooks (Empty capability flags, defense-in-depth guided session approval checks,
         OpenTicketWorkbench & OpenReleaseNotes primary/fallback, NotifyAndroidDelivery guards & exception isolation)
     14  ReleaseCommandCenterCoordinator (stamp-gated passive refresh with zero auto-probes across ledger/prep/
         LATEST/daily-watch/approvals, OverdueThreshold clamping/re-eval & overdue-first sorting, single-flight
         concurrency guards, Go Gate + Android notify wiring, idempotent Dispose)
     15  ReleaseCenterThemeAdapter roles in light/dark/contrast, 4.5:1 ink on fill, non-color badges
     16  ReleaseMatrixController 8-column cells, no-ledger/unreadable honesty, backlog highlight, five
         filter chips, overdue threshold, selection
     17  ProjectReleasePrepController pane lines, blocker and Play-command actions, probe, delivery and
         staging readouts
     18  Go confirmation: preflight missing/FAIL/unversioned/other-version/invalid stays disabled, exact
         project and version, verdict reread at submit, guided session without a launcher
     19  ReleaseCommandCenterViewController banner, selection sync, pane toggle, disposal
     20  W2/W3/W8, zero-hex, and house-style guards over all modern/Releases/*.cs
     21  ReleaseShellBadgeFormatter and ReleaseCenterStateMapper pure-.NET unit checks (CANONR-1087)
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
    $expected = 'BuildDeliveryService.cs,IReleaseCommandCenterFeed.cs,ProjectReleasePrepPane.cs,ReleaseCenterModels.cs,ReleaseCenterNavigationHooks.cs,ReleaseCenterThemeAdapter.cs,ReleaseCommandCenterCoordinator.cs,ReleaseCommandCenterPanelModule.cs,ReleaseCommandCenterView.cs,ReleaseGoConfirmationDialog.cs,ReleaseGoGateService.cs,ReleaseLedgerAndPrepReader.cs,ReleaseMatrixControl.cs,ReleaseProbeAndStagingService.cs'
    $actual = ($sources | ForEach-Object { [IO.Path]::GetFileName($_) } | Sort-Object) -join ','
    Assert-Check '1.1 sources inventory' ($actual -ceq $expected) "expected=$expected actual=$actual"

    $savedFileDoDisable = $env:PQSHELL_FILEDO_DISABLE
    $env:PQSHELL_FILEDO_DISABLE = '1'
    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $root -ScratchDir $scratch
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
    ) + $feSupport.ExtraRefs
    Add-Type -Path ($sources + @($feSupport.BridgeSourcePath)) -ReferencedAssemblies $refs -CompilerOptions @('/define:PQSHELL_RELEASES_CORE_ONLY', '/nullable:enable', '/warnaserror') -ErrorAction Stop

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
    function Test-ReleaseSourceForbidden([string]$Text, [bool]$AllowProcessRunner = $false, [bool]$AllowAuditAppend = $false) {
        $rules = [ordered]@{
            'wpf'      = '\bSystem\.Windows\b|\bPresentationFramework\b'
            'network'  = '\b(HttpClient|WebClient|WebRequest|TcpListener|TcpClient|UdpClient|Socket|HttpListener|NetworkStream|SslStream)\b'
            'timer'    = '\b(DispatcherTimer|PeriodicTimer|System\.Timers|System\.Threading\.Timer|new\s+Timer\s*\()\b'
            'release'  = '(?i)\b(git\s+tag|git\s+push|gh\s+release\s+create|msstore\s+(submit|publish)|Store-Submission\.ps1|release\.ps1)\b'
            'product'  = '(?i)\b(FastMediaSorter|CyrFlip|serzhyale|FMS_)\b'
            'ellipsis' = '\.\.\.'
        }
        if (-not $AllowAuditAppend) {
            $rules['writes'] = '\bFile\.(Write|Append|Delete|Move|Copy)\w*|\bFileAccess\.(Write|ReadWrite)\b|\bDirectory\.(CreateDirectory|Delete|Move)\w*'
        }
        else {
            $rules['audit-write-only'] = '\bFile\.(Write|Delete|Move|Copy)\w*|\bFileMode\.(Create|CreateNew|Truncate|OpenOrCreate)\b|\bDirectory\.(Delete|Move)\w*'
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
        $allowAudit = ($name -ceq 'ReleaseGoGateService.cs')
        $text = [IO.File]::ReadAllText($file)
        $bad = @(Test-ReleaseSourceForbidden $text -AllowProcessRunner:$allowProc -AllowAuditAppend:$allowAudit)
        # The interface halves live behind the core-only switch; only the pure part must be free of WPF.
        $pure = [regex]::Replace($text, '(?ms)^#if !PQSHELL_RELEASES_CORE_ONLY\r?$.*?^#endif\r?$', '')
        if ($pure -notmatch '\bSystem\.Windows\b|\bPresentationFramework\b') { $bad = @($bad | Where-Object { $_ -cne 'wpf' }) }
        if ($bad.Count -gt 0) {
            $violations.Add("${name}: $($bad -join ',')")
        }
    }
    $negHits = @(Test-ReleaseSourceForbidden 'System.Windows.Window; new HttpClient(); File.WriteAllText("a","b"); new PeriodicTimer(); git push; Process.Start("x"); // FastMediaSorter ...')
    $negAuditHits = @(Test-ReleaseSourceForbidden 'File.Delete("a"); FileMode.Truncate; Directory.Move("a","b");' -AllowAuditAppend:$true)
    Assert-Check '7.1 static guard clean on Releases/*.cs' ($violations.Count -eq 0) ($violations -join '; ')
    Assert-Check '7.2 static guard negative self-check catches all 8 classes + non-append audit writes' ($negHits.Count -eq 8 -and $negAuditHits.Count -eq 1) "neg=$($negHits -join ',') audit=$($negAuditHits -join ',')"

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

    Write-Utf8 (Join-Path $c11Repo 'docs\releases\preflight.json') '{"schema":"1","verdict":"PASS","version":"26.1225.2200.0","at":"2026-12-25T22:00:00Z"}'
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

    $sPfSvc = $ProbeStageSvc::new('C:\harness', $c9Port, $stagePassRunner, $reader, $null)
    Write-Utf8 (Join-Path $c11Repo 'docs\releases\preflight.json') '{"schema":"1","verdict":"PASS","at":"2026-12-25T22:00:00Z"}'
    $sUnver = $sPfSvc.StageStoreAsync('sample', '26.1225.2200.0', $c11Out, $c11Repo, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    Write-Utf8 (Join-Path $c11Repo 'docs\releases\preflight.json') '{"schema":"1","verdict":"PASS","version":"26.1225.2100.0","at":"2026-12-25T22:00:00Z"}'
    $sOther = $sPfSvc.StageStoreAsync('sample', '26.1225.2200.0', $c11Out, $c11Repo, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    Write-Utf8 (Join-Path $c11Repo 'docs\releases\preflight.json') '{"schema":"1","verdict":"FAIL","version":"26.1225.2200.0","at":"2026-12-25T22:00:00Z"}'
    $sFailPf = $sPfSvc.StageStoreAsync('sample', '26.1225.2200.0', $c11Out, $c11Repo, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    Write-Utf8 (Join-Path $c11Repo 'docs\releases\preflight.json') '{not-json'
    $sInvalidPf = $sPfSvc.StageStoreAsync('sample', '26.1225.2200.0', $c11Out, $c11Repo, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    Write-Utf8 (Join-Path $c11Repo 'docs\releases\preflight.json') '{"schema":"2","verdict":"PASS","version":"26.1225.2200.0","at":"2026-12-25T22:00:00Z"}'
    $sMajorPf = $sPfSvc.StageStoreAsync('sample', '26.1225.2200.0', $c11Out, $c11Repo, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    # Version core match (26.1225.2200 vs 26.1225.2200.0) and omitted version re-evaluated against parsedVersion.
    Write-Utf8 (Join-Path $c11Repo 'docs\releases\preflight.json') '{"schema":"1","verdict":"PASS","version":"26.1225.2200","at":"2026-12-25T22:00:00Z"}'
    $sCorePass = $sPfSvc.StageStoreAsync('sample', '26.1225.2200.0', $c11Out, $c11Repo, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    $sParsedPass = $sPfSvc.StageStoreAsync('sample', $null, $c11Out, $c11Repo, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    # Profile paths.releasesDir takes precedence over legacy docs/releases/preflight.json.
    $c11ProfRepo = New-ScratchDir 'case11-profile-repo'
    Write-Utf8 (Join-Path $c11ProfRepo 'STORE_PUBLISHING.md') @"
# Store Publishing
| Field | Value |
| --- | --- |
| ``Package/Identity/Name`` | ``SZA.SampleApp`` |
| ``Package/Identity/Publisher`` | ``$frozenPub`` |
| ``Package/Properties/PublisherDisplayName`` | ``SZA`` |
"@
    Write-Utf8 (Join-Path $c11ProfRepo '.sza-profile.json') '{"paths":{"releasesDir":"dev/releases"}}'
    Write-Utf8 (Join-Path $c11ProfRepo 'docs\releases\preflight.json') '{"schema":"1","verdict":"FAIL","version":"26.1225.2200.0","at":"2026-12-25T22:00:00Z"}'
    Write-Utf8 (Join-Path $c11ProfRepo 'dev\releases\preflight.json') '{"schema":"1","verdict":"PASS","version":"26.1225.2200.0","at":"2026-12-25T22:00:00Z"}'
    $sProfPass = $sPfSvc.StageStoreAsync('sample', '26.1225.2200.0', $c11Out, $c11ProfRepo, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    Assert-Check '11.4 staging enforces invariant 5 preflight version/schema checks & honours paths.releasesDir' (
        $sUnver.OverallVerdict -ceq 'MANUAL' -and $sUnver.PreflightVerdict -ceq 'UNVERSIONED' -and
        $sOther.OverallVerdict -ceq 'MANUAL' -and $sOther.PreflightVerdict -ceq 'OTHER-VERSION' -and
        $sFailPf.OverallVerdict -ceq 'FAIL' -and $sFailPf.PreflightVerdict -ceq 'FAIL' -and
        $sInvalidPf.OverallVerdict -ceq 'FAIL' -and $sInvalidPf.PreflightVerdict -ceq 'INVALID' -and
        $sMajorPf.OverallVerdict -ceq 'FAIL' -and $sMajorPf.PreflightVerdict -ceq 'INVALID' -and
        $sCorePass.OverallVerdict -ceq 'PASS' -and $sCorePass.PreflightVerdict -ceq 'PASS' -and
        $sParsedPass.OverallVerdict -ceq 'PASS' -and $sParsedPass.PreflightVerdict -ceq 'PASS' -and
        $sProfPass.OverallVerdict -ceq 'PASS' -and $sProfPass.PreflightVerdict -ceq 'PASS'
    ) "unver=$($sUnver.PreflightVerdict) other=$($sOther.PreflightVerdict) fail=$($sFailPf.PreflightVerdict) inv=$($sInvalidPf.PreflightVerdict) maj=$($sMajorPf.PreflightVerdict) core=$($sCorePass.PreflightVerdict) parsed=$($sParsedPass.PreflightVerdict) prof=$($sProfPass.PreflightVerdict)"

    # ---- 12: Audited Owner Go Gate ----
    $GoGateType = [PQShell.Modern.Releases.ReleaseGoGateService]
    $GoReqType = [PQShell.Modern.Releases.ReleaseGoRequest]
    $GoRecType = [PQShell.Modern.Releases.ReleaseGoApprovalRecord]
    $HooksType = [PQShell.Modern.Releases.ReleaseCenterNavigationHooks]
    $HookResType = [PQShell.Modern.Releases.ReleaseHookResult]
    $CoordType = [PQShell.Modern.Releases.ReleaseCommandCenterCoordinator]
    $NavKindEnum = [PQShell.Modern.Releases.ReleaseNavigationActionKind]

    $c12Port = New-ScratchDir 'case12-portfolio'
    $c12ClockNow = [DateTimeOffset]::Parse('2026-12-25T20:00:00Z')
    $c12Gate = $GoGateType::new($c12Port, $null, [Func[DateTimeOffset]]{ return $script:c12ClockNow })

    function New-GoReq([hashtable]$Overrides = @{}) {
        $props = @{
            ProjectKey              = 'AlphaApp'
            Version                 = '26.1225.2000'
            ConfirmedProjectKey     = 'AlphaApp'
            ConfirmedVersion        = '26.1225.2000'
            OwnerConfirmationPhrase = 'GO AlphaApp 26.1225.2000'
            ExplicitConfirmed       = $true
            PreflightVerdict        = 'PASS'
            Channels                = [string[]]@('github', 'winget')
            OwnerNote               = 'Verified locally'
            Mode                    = 'record-go'
        }
        foreach ($k in $Overrides.Keys) { $props[$k] = $Overrides[$k] }
        return [PQShell.Modern.Releases.ReleaseGoRequest]$props
    }

    $badReqs = @(
        (New-GoReq @{ ConfirmedProjectKey = 'alphaapp' }), # case mismatch
        (New-GoReq @{ ConfirmedVersion = '26.1225.2001' }),
        (New-GoReq @{ OwnerConfirmationPhrase = '   ' }),
        (New-GoReq @{ ExplicitConfirmed = $false }),
        (New-GoReq @{ PreflightVerdict = '' }),
        (New-GoReq @{ PreflightVerdict = 'FAIL' }),
        (New-GoReq @{ PreflightVerdict = 'MANUAL' }),
        (New-GoReq @{ PreflightVerdict = 'pass' }),
        (New-GoReq @{ Mode = 'auto-upload' }),
        (New-GoReq @{ ProjectKey = '../escape'; ConfirmedProjectKey = '../escape' })
    )
    $allRefused = $true
    foreach ($br in $badReqs) {
        $res = $c12Gate.RecordOwnerGoApproval($br)
        if ($res.Ok -or $res.Outcome -ne $OutcomeEnum::Refused) { $allRefused = $false }
    }
    Assert-Check '12.1 Go Gate refuses mismatched project/version/phrase/flag/preflight/mode/traversal without creating audit file' (
        $allRefused -and -not [IO.File]::Exists($c12Gate.AuditFilePath)
    ) "refused=$allRefused exists=$([IO.File]::Exists($c12Gate.AuditFilePath))"

    $g1 = $c12Gate.RecordOwnerGoApproval((New-GoReq @{ Channels = [string[]]@('github', 'winget', 'GitHub') }))
    $script:c12ClockNow = [DateTimeOffset]::Parse('2026-12-25T20:05:00Z')
    $g2 = $c12Gate.RecordOwnerGoApproval((New-GoReq @{ ProjectKey = 'BetaTool'; ConfirmedProjectKey = 'BetaTool'; Version = '1.2.3'; ConfirmedVersion = '1.2.3'; Channels = [string[]]@('play'); OwnerNote = 'Second' }))
    $script:c12ClockNow = [DateTimeOffset]::Parse('2026-12-25T20:10:00Z')
    $g3 = $c12Gate.RecordOwnerGoApproval((New-GoReq @{ Version = '26.1225.2010'; ConfirmedVersion = '26.1225.2010'; OwnerNote = 'Newest Alpha' }))

    $rawAuditLines = @([IO.File]::ReadAllLines($c12Gate.AuditFilePath) | Where-Object { $_.Trim().Length -gt 0 })
    $firstJson = $rawAuditLines[0] | ConvertFrom-Json
    $expectedKeys = 'approvedAtUtc,channels,mode,ownerNote,preflightVerdict,project,version'
    $actualKeys = (($firstJson.PSObject.Properties | ForEach-Object { $_.Name }) | Sort-Object) -join ','
    # Append a corrupt line to prove read-back warning isolation.
    [IO.File]::AppendAllText($c12Gate.AuditFilePath, "{corrupt-audit-line`n", [Text.UTF8Encoding]::new($false))
    $auditWarnings = [Collections.Generic.List[string]]::new()
    $allRecent = $c12Gate.ReadRecentApprovals($null, 10, $auditWarnings)
    $alphaRecent = $c12Gate.ReadRecentApprovals('alphaapp', 10)
    $latestAlpha = $c12Gate.GetLatestApproval('AlphaApp')
    Assert-Check '12.2 Go Gate atomic append-only JSONL exact schema, newest-first read-back & corrupt line warning isolation' (
        $g1.Ok -and $g2.Ok -and $g3.Ok -and
        $rawAuditLines.Count -eq 3 -and
        $actualKeys -ceq $expectedKeys -and
        $firstJson.project -ceq 'AlphaApp' -and $firstJson.preflightVerdict -ceq 'PASS' -and
        $firstJson.mode -ceq 'record-go' -and (@($firstJson.channels) -join ',') -ceq 'github,winget' -and
        $allRecent.Count -eq 3 -and $allRecent[0].ProjectKey -ceq 'AlphaApp' -and $allRecent[0].Version -ceq '26.1225.2010' -and
        $allRecent[1].ProjectKey -ceq 'BetaTool' -and
        $alphaRecent.Count -eq 2 -and $null -ne $latestAlpha -and $latestAlpha.Version -ceq '26.1225.2010' -and
        $auditWarnings.Count -eq 1
    ) "keys=$actualKeys count=$($allRecent.Count) warns=$($auditWarnings.Count)"

    $c12GuidPort = New-ScratchDir 'case12-guided'
    $c12GuidGate = $GoGateType::new($c12GuidPort, $null, [Func[DateTimeOffset]]{ return [DateTimeOffset]::Parse('2026-12-25T21:00:00Z') })
    $capturedSessionReq = $null
    $sessionCalls = 0
    $guidedHooks = [PQShell.Modern.Releases.ReleaseCenterNavigationHooks]@{
        OpenGuidedReleaseSessionHandler = [Func[PQShell.Modern.Releases.GuidedReleaseSessionRequest, Threading.CancellationToken, Threading.Tasks.Task[PQShell.Modern.Releases.ReleaseHookResult]]]{
            param($sReq, $ct)
            $script:capturedSessionReq = $sReq
            $script:sessionCalls++
            return [Threading.Tasks.Task]::FromResult($HookResType::Success('deck launched'))
        }
    }
    $guidedBad = $c12GuidGate.LaunchGuidedReleaseSessionAsync((New-GoReq @{ PreflightVerdict = 'FAIL'; Mode = 'guided-session' }), $guidedHooks, 'C:\repo\alpha', [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    $guidedUnwired = $c12GuidGate.LaunchGuidedReleaseSessionAsync((New-GoReq @{ Mode = 'guided-session' }), $HooksType::Empty, 'C:\repo\alpha', [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    $noWritesBeforeOk = -not [IO.File]::Exists($c12GuidGate.AuditFilePath) -and $sessionCalls -eq 0
    $guidedOk = $c12GuidGate.LaunchGuidedReleaseSessionAsync((New-GoReq @{ Mode = 'guided-session' }), $guidedHooks, 'C:\repo\alpha', [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    $guidedRows = $c12GuidGate.ReadRecentApprovals('AlphaApp', 5)
    Assert-Check '12.3 guided session refuses red preflight/unwired hook cleanly, then writes guided-session row & invokes /sza:release prompt' (
        -not $guidedBad.Ok -and $guidedBad.Outcome -eq $OutcomeEnum::Refused -and
        -not $guidedUnwired.Ok -and $guidedUnwired.Outcome -eq $OutcomeEnum::Refused -and
        $noWritesBeforeOk -and
        $guidedOk.Ok -and $guidedOk.SessionLaunched -and $sessionCalls -eq 1 -and
        $guidedRows.Count -eq 1 -and $guidedRows[0].Mode -ceq 'guided-session' -and
        $capturedSessionReq.Prompt.Contains('/sza:release AlphaApp 26.1225.2000') -and
        $capturedSessionReq.Prompt.Contains('Preflight verdict: PASS')
    ) "calls=$($sessionCalls) rows=$($guidedRows.Count) ok=$($guidedOk.Ok)"

    # ---- 13: ReleaseCenterNavigationHooks ----
    $emptyHooks = $HooksType::Empty
    $emptyAllFalse = -not $emptyHooks.CanInvoke($NavKindEnum::OpenGuidedReleaseSession) -and
        -not $emptyHooks.CanInvoke($NavKindEnum::OpenTicketWorkbench) -and
        -not $emptyHooks.CanInvoke($NavKindEnum::OpenReleaseNotes) -and
        -not $emptyHooks.CanInvoke($NavKindEnum::NotifyAndroidDelivery)
    $emptyTicket = $emptyHooks.OpenTicketWorkbench([PQShell.Modern.Releases.ReleaseTicketTarget]@{ RepoKey = 'alpha'; TicketId = 'APP-0001' })
    $emptyNotes = $emptyHooks.OpenReleaseNotes([PQShell.Modern.Releases.ReleaseNotesTarget]@{ RepoKey = 'alpha'; FilePath = 'C:\r\CHANGELOG.md' })
    Assert-Check '13.1 Empty hooks report all capabilities false and return Unavailable' (
        $emptyAllFalse -and -not $emptyTicket.Handled -and -not $emptyTicket.Rejected -and -not $emptyNotes.Handled
    )

    $directCalls = 0
    $guardHooks = [PQShell.Modern.Releases.ReleaseCenterNavigationHooks]@{
        OpenGuidedReleaseSessionHandler = [Func[PQShell.Modern.Releases.GuidedReleaseSessionRequest, Threading.CancellationToken, Threading.Tasks.Task[PQShell.Modern.Releases.ReleaseHookResult]]]{
            param($sReq, $ct)
            $script:directCalls++
            return [Threading.Tasks.Task]::FromResult($HookResType::Success('ok'))
        }
    }
    $rejNoRec = $guardHooks.OpenGuidedReleaseSessionAsync([PQShell.Modern.Releases.GuidedReleaseSessionRequest]@{ ProjectKey = 'A'; Version = '1.0'; Prompt = 'go' }, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    $rejMismatch = $guardHooks.OpenGuidedReleaseSessionAsync([PQShell.Modern.Releases.GuidedReleaseSessionRequest]@{
        ProjectKey = 'A'; Version = '2.0'; Prompt = 'go'
        ApprovalRecord = [PQShell.Modern.Releases.ReleaseGoApprovalRecord]@{ ProjectKey = 'A'; Version = '1.0'; PreflightVerdict = 'PASS' }
    }, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    $rejRed = $guardHooks.OpenGuidedReleaseSessionAsync([PQShell.Modern.Releases.GuidedReleaseSessionRequest]@{
        ProjectKey = 'A'; Version = '1.0'; Prompt = 'go'
        ApprovalRecord = [PQShell.Modern.Releases.ReleaseGoApprovalRecord]@{ ProjectKey = 'A'; Version = '1.0'; PreflightVerdict = 'FAIL' }
    }, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    Assert-Check '13.2 OpenGuidedReleaseSessionAsync enforces defense-in-depth ApprovalRecord match and PASS preflight' (
        $rejNoRec.Rejected -and $rejMismatch.Rejected -and $rejRed.Rejected -and $directCalls -eq 0
    )

    $fbHooks = [PQShell.Modern.Releases.ReleaseCenterNavigationHooks]@{
        OpenTicketWorkbenchHandler = [Func[PQShell.Modern.Releases.ReleaseTicketTarget, PQShell.Modern.Releases.ReleaseHookResult]]{ param($t) return $HookResType::Unavailable('not mounted') }
        FallbackOpenSpecHandler    = [Func[PQShell.Modern.Releases.ReleaseTicketTarget, PQShell.Modern.Releases.ReleaseHookResult]]{ param($t) return $HookResType::Success("opened $($t.TargetKey)") }
        OpenReleaseNotesHandler    = [Func[PQShell.Modern.Releases.ReleaseNotesTarget, PQShell.Modern.Releases.ReleaseHookResult]]{ param($t) throw 'viewer crash' }
        FallbackOpenReleaseNotesHandler = [Func[PQShell.Modern.Releases.ReleaseNotesTarget, PQShell.Modern.Releases.ReleaseHookResult]]{ param($t) return $HookResType::Success("fallback $($t.FilePath)") }
        NotifyAndroidDeliveryHandler = [Func[PQShell.Modern.Releases.ReleaseDeliveryResult, PQShell.Modern.Releases.ReleaseHookResult]]{ param($d) return $HookResType::Success("notified $($d.ProjectKey) $($d.Version)") }
    }
    $tRes = $fbHooks.OpenTicketWorkbench([PQShell.Modern.Releases.ReleaseTicketTarget]@{ RepoKey = 'alpha'; TicketId = 'APP-0007' })
    $nRes = $fbHooks.OpenReleaseNotes([PQShell.Modern.Releases.ReleaseNotesTarget]@{ RepoKey = 'alpha'; FilePath = 'C:\r\NOTES.md' })
    $nBad = $fbHooks.OpenReleaseNotes([PQShell.Modern.Releases.ReleaseNotesTarget]@{ RepoKey = 'alpha'; FilePath = "C:\r\bad`npath" })
    $dRej = $fbHooks.NotifyAndroidDelivery([PQShell.Modern.Releases.ReleaseDeliveryResult]@{ Ok = $false; Delivered = $false; ProjectKey = 'alpha'; Version = '1.0' })
    $dGood = $fbHooks.NotifyAndroidDelivery([PQShell.Modern.Releases.ReleaseDeliveryResult]@{ Ok = $true; Delivered = $true; ProjectKey = 'alpha'; Version = '1.0' })
    $throwBridge = [PQShell.Modern.Releases.ReleaseCenterNavigationHooks]@{
        NotifyAndroidDeliveryHandler = [Func[PQShell.Modern.Releases.ReleaseDeliveryResult, PQShell.Modern.Releases.ReleaseHookResult]]{ param($d) throw 'hub offline' }
    }
    $dThrow = $throwBridge.NotifyAndroidDelivery([PQShell.Modern.Releases.ReleaseDeliveryResult]@{ Ok = $true; Delivered = $true; ProjectKey = 'alpha'; Version = '1.0' })
    Assert-Check '13.3 Ticket/Notes fallback, control-char refusal, Android notify validation & exception isolation' (
        $tRes.Handled -and $tRes.UsedFallback -and $tRes.Message.Contains('alpha:APP-0007') -and
        $nRes.Handled -and $nRes.UsedFallback -and $nBad.Rejected -and
        $dRej.Rejected -and $dGood.Handled -and
        -not $dThrow.Handled -and $dThrow.Message.Contains('hub offline')
    )

    # ---- 14: ReleaseCommandCenterCoordinator ----
    $c14Port = New-ScratchDir 'case14-portfolio'
    $c14Del = New-ScratchDir 'case14-delivery'
    $c14Alpha = New-BacklogRepo 'case14-alpha' 10 0 $false
    $c14Beta = New-BacklogRepo 'case14-beta' 4 0 $false
    Write-Utf8 (Join-Path $c14Port 'repos.json') (@{
        repos = @(
            @{ key = 'beta'; path = $c14Beta; rank = 1 }
            @{ key = 'alpha'; path = $c14Alpha; rank = 2 }
        )
    } | ConvertTo-Json -Depth 6)
    Write-Utf8 (Join-Path $c14Port 'daily-watch-run.json') '{"finishedAt":"2026-12-25T10:00:00Z"}'
    Write-Utf8 (Join-Path $c14Del 'alpha\LATEST') "2026.1225.1000`n"
    Write-Utf8 (Join-Path $c14Del 'alpha\2026.1225.1000\alpha.apk') 'apk-bytes'

    $c14CliCalls = 0
    $c14Notified = [Collections.Generic.List[string]]::new()
    $c14Hooks = [PQShell.Modern.Releases.ReleaseCenterNavigationHooks]@{
        NotifyAndroidDeliveryHandler = [Func[PQShell.Modern.Releases.ReleaseDeliveryResult, PQShell.Modern.Releases.ReleaseHookResult]]{
            param($d)
            $c14Notified.Add("$($d.ProjectKey):$($d.Version)")
            return $HookResType::Success('published')
        }
    }
    $c14CountingRunner = $DelegateRunner::new([Func[PQShell.Modern.Releases.ReleaseCliRequest, PQShell.Modern.Releases.ReleaseCliResponse]]{
        param($req)
        $script:c14CliCalls++
        if ($req.ScriptName -ceq 'build-deliver.ps1') {
            $json = @{
                project = 'alpha'; version = '2026.1225.2100'; delivered = $true
                root = $c14Del; dir = (Join-Path $c14Del 'alpha\2026.1225.2100')
                artifacts = @((Join-Path $c14Del 'alpha\2026.1225.2100\alpha.apk'))
                sha256 = @(('e' * 64)); at = '2026-12-25T21:00:00Z'
            } | ConvertTo-Json -Compress
            return [PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 0; StandardOutput = $json }
        }
        return [PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 0; StandardOutput = 'same gh unchanged' }
    })

    $coord = $CoordType::new('C:\harness', $c14Port, $c14Del, $c14CountingRunner, $reader, $null, $null, $null, $c14Hooks)
    $snapEvents = 0
    $coord.add_SnapshotUpdated([EventHandler[PQShell.Modern.Releases.ReleaseSnapshotUpdatedEventArgs]]{ param($s, $e) $script:snapEvents++ })

    $rInit = $coord.RefreshIfChanged()
    $rNoop = $coord.RefreshIfChanged()
    $reloadsAfterNoop = $coord.ReloadCount
    $orderDefault = ($coord.LatestSnapshot.Repos | ForEach-Object { $_.Key }) -join ','

    # Touch each watched surface and confirm stamp-gated passive reload with zero CLI probes.
    Write-Utf8 (Join-Path $c14Alpha 'docs\releases\channels.json') '{"schema":"1","packages":[{"id":"p"}],"channels":[{"key":"gh","channel":"github","package":"p"},{"key":"wg","channel":"winget","package":"p"}]}'
    $rCh = $coord.RefreshIfChanged()
    Write-Utf8 (Join-Path $c14Alpha 'docs\releases\preflight.json') '{"schema":"1","verdict":"PASS","version":"1.0","at":"2026-12-25T11:00:00Z"}'
    $rPf = $coord.RefreshIfChanged()
    Write-Utf8 (Join-Path $c14Alpha 'PLAN\release-prep.json') '{"schema":1,"open":true,"phase":"docs"}'
    $rPrep = $coord.RefreshIfChanged()
    Write-Utf8 (Join-Path $c14Del 'alpha\LATEST') "2026.1225.1001`n"
    $rLat = $coord.RefreshIfChanged()
    Write-Utf8 (Join-Path $c14Port 'daily-watch-run.json') '{"finishedAt":"2026-12-25T11:30:00Z"}'
    $rDw = $coord.RefreshIfChanged()
    $goViaCoord = $coord.RecordOwnerGoApprovalAsync((New-GoReq @{ ProjectKey = 'alpha'; ConfirmedProjectKey = 'alpha'; Mode = 'record-go' }), [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    $reloadsAfterGo = $coord.ReloadCount
    $rGoNoop = $coord.RefreshIfChanged()

    Assert-Check '14.1 stamp-gated passive refresh watches ledger/preflight/prep/LATEST/daily-watch/approvals with zero auto-probes' (
        $rInit -and -not $rNoop -and $reloadsAfterNoop -eq 1 -and
        $rCh -and $rPf -and $rPrep -and $rLat -and $rDw -and
        $goViaCoord.Ok -and $reloadsAfterGo -eq 7 -and -not $rGoNoop -and
        $c14CliCalls -eq 0 -and $snapEvents -eq 7
    ) "init=$rInit noop=$rNoop ch=$rCh pf=$rPf prep=$rPrep lat=$rLat dw=$rDw reloads=$reloadsAfterGo cli=$c14CliCalls"

    $coord.OverdueThreshold = 0 # clamps to 1
    $clampedLow = $coord.OverdueThreshold
    $coord.OverdueThreshold = 999 # clamps to 500
    $clampedHigh = $coord.OverdueThreshold
    $coord.OverdueThreshold = 4
    $bothOverdue = @($coord.LatestSnapshot.Repos | Where-Object { $_.IsBacklogOverdue }).Count
    $coord.OverdueThreshold = 10
    Assert-Check '14.2 OverdueThreshold defaults to 10, clamps 1..500, sorts overdue-first, and re-evaluates live' (
        $orderDefault -ceq 'alpha,beta' -and $clampedLow -eq 1 -and $clampedHigh -eq 500 -and $bothOverdue -eq 2
    ) "order=$orderDefault low=$clampedLow high=$clampedHigh both=$bothOverdue"

    # Single-flight concurrency guards using TaskCompletionSource gates.
    $probeTcs = [Threading.Tasks.TaskCompletionSource[PQShell.Modern.Releases.ReleaseCliResponse]]::new()
    $buildTcs = [Threading.Tasks.TaskCompletionSource[PQShell.Modern.Releases.ReleaseCliResponse]]::new()
    $stageTcs = [Threading.Tasks.TaskCompletionSource[PQShell.Modern.Releases.ReleaseCliResponse]]::new()
    $sfProbeCalls = 0
    $sfBuildCalls = 0
    $sfStageCalls = 0
    $sfRunner = $DelegateRunner::new([Func[PQShell.Modern.Releases.ReleaseCliRequest, Threading.CancellationToken, Threading.Tasks.Task[PQShell.Modern.Releases.ReleaseCliResponse]]]{
        param($req, $ct)
        if ($req.ScriptName -ceq 'release-ledger.ps1' -or $req.ScriptName -ceq 'pq.ps1') {
            $script:sfProbeCalls++
            return $probeTcs.Task
        }
        if ($req.ScriptName -ceq 'build-deliver.ps1') {
            $script:sfBuildCalls++
            return $buildTcs.Task
        }
        $script:sfStageCalls++
        return $stageTcs.Task
    })
    $sfCoord = $CoordType::new('C:\harness', $c14Port, $c14Del, $sfRunner, $reader, $null, $null, $null, $c14Hooks)
    $null = $sfCoord.RefreshNow()

    $pTask1 = $sfCoord.ProbeProjectAsync('alpha', $true, [Threading.CancellationToken]::None)
    $pTaskDup = $sfCoord.ProbeProjectAsync('alpha', $true, [Threading.CancellationToken]::None)
    $pAllBlocked = $sfCoord.ProbeAllChannelsAsync($null, $true, [Threading.CancellationToken]::None)
    $dupProbeRes = $pTaskDup.GetAwaiter().GetResult()
    $allBlockedRes = $pAllBlocked.GetAwaiter().GetResult()
    $probeTcs.SetResult([PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 0; StandardOutput = 'same gh unchanged' })
    $null = $pTask1.GetAwaiter().GetResult()

    $bTask1 = $sfCoord.BuildAndDeliverAsync('alpha', $null, $c14Del, [Threading.CancellationToken]::None)
    $bTaskDup = $sfCoord.BuildAndDeliverAsync('alpha', $null, $c14Del, [Threading.CancellationToken]::None)
    $dupBuildRes = $bTaskDup.GetAwaiter().GetResult()
    $buildTcs.SetResult([PQShell.Modern.Releases.ReleaseCliResponse]@{
        ExitCode = 0
        StandardOutput = (@{
            project = 'alpha'; version = '2026.1225.2105'; delivered = $true
            root = $c14Del; dir = (Join-Path $c14Del 'alpha\2026.1225.2105')
            artifacts = @((Join-Path $c14Del 'alpha\2026.1225.2105\alpha.apk'))
            sha256 = @(('f' * 64)); at = '2026-12-25T21:05:00Z'
        } | ConvertTo-Json -Compress)
    })
    $bDone1 = $bTask1.GetAwaiter().GetResult()

    $sTask1 = $sfCoord.StageStoreAsync('alpha', '26.1225.2105.0', $c14Del, [Threading.CancellationToken]::None)
    $sTaskDup = $sfCoord.StageStoreAsync('alpha', '26.1225.2105.0', $c14Del, [Threading.CancellationToken]::None)
    $dupStageRes = $sTaskDup.GetAwaiter().GetResult()
    $stageTcs.SetResult([PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 2; StandardError = 'no msix' })
    $null = $sTask1.GetAwaiter().GetResult()

    Assert-Check '14.3 single-flight guards block duplicate probe/all-probe/build/stage and fire Android notify through coordinator' (
        $dupProbeRes.AlreadyInFlight -and $dupProbeRes.Outcome -eq $OutcomeEnum::Skipped -and
        $allBlockedRes.AlreadyInFlight -and $allBlockedRes.Outcome -eq $OutcomeEnum::Skipped -and
        $dupBuildRes.AlreadyInFlight -and $dupBuildRes.Outcome -eq $OutcomeEnum::Skipped -and
        $dupStageRes.AlreadyInFlight -and $dupStageRes.Outcome -eq $OutcomeEnum::Skipped -and -not $dupStageRes.Uploaded -and
        $sfProbeCalls -eq 1 -and $sfBuildCalls -eq 1 -and $sfStageCalls -eq 1 -and
        $bDone1.Ok -and $bDone1.AndroidNotificationSent -and $c14Notified.Contains('alpha:2026.1225.2105')
    ) "p=$sfProbeCalls b=$sfBuildCalls s=$sfStageCalls notified=$($c14Notified -join ',')"

    $sfCoord.Dispose()
    $sfCoord.Dispose() # idempotent
    $disposedThrew = $false
    try { $null = $sfCoord.RefreshNow() } catch [ObjectDisposedException] { $disposedThrew = $true }
    Assert-Check '14.4 coordinator Dispose is idempotent and rejects post-dispose RefreshNow' (
        $sfCoord.IsDisposed -and $disposedThrew
    )

    # ---- 15: ReleaseCenterThemeAdapter (CANONR-1086) ----
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead((Join-Path $root 'tools\harness\portfolio\gui\modern\packages\uikit\Sza.UiKit.0.19.1.nupkg'))
    try {
        $sr = [IO.StreamReader]::new($zip.GetEntry('content/uikit-tokens.json').Open())
        $tokens = $sr.ReadToEnd() | ConvertFrom-Json
        $sr.Dispose()
    }
    finally {
        $zip.Dispose()
    }

    function Get-Luminance([string]$Hex) {
        $h = $Hex.TrimStart('#')
        $h = $h.Substring($h.Length - 6)
        $c = foreach ($i in 0, 2, 4) {
            $v = [Convert]::ToInt32($h.Substring($i, 2), 16) / 255.0
            if ($v -le 0.03928) { $v / 12.92 } else { [Math]::Pow(($v + 0.055) / 1.055, 2.4) }
        }
        return 0.2126 * $c[0] + 0.7152 * $c[1] + 0.0722 * $c[2]
    }

    $Theme = [PQShell.Modern.Releases.ReleaseCenterThemeAdapter]
    $tones = @($Theme::AllTones())
    $toneIssues = [Collections.Generic.List[string]]::new()
    foreach ($themeName in 'light', 'dark', 'contrast') {
        $roles = $tokens.themes.$themeName.roles
        $names = $roles.PSObject.Properties.Name
        foreach ($tone in $tones) {
            $missing = @($tone.FillRole, $tone.InkRole, $tone.BorderRole | Where-Object { $names -cnotcontains $_ })
            if ($missing.Count) { $toneIssues.Add("$themeName missing $($missing -join ',')"); continue }
            $a = Get-Luminance $roles.($tone.InkRole)
            $b = Get-Luminance $roles.($tone.FillRole)
            $ratio = ([Math]::Max($a, $b) + 0.05) / ([Math]::Min($a, $b) + 0.05)
            if ($ratio -lt 4.5) { $toneIssues.Add(('{0} {1} on {2} {3:N2}' -f $themeName, $tone.InkRole, $tone.FillRole, $ratio)) }
        }
    }
    Assert-Check '15.1 theme roles exist in light/dark/contrast with 4.5:1 ink on fill' (
        $tones.Count -gt 10 -and $toneIssues.Count -eq 0
    ) (($toneIssues | Select-Object -Unique) -join '; ')
    $usedBadges = @($tones | ForEach-Object { $_.Badge } | Where-Object { $_ } | Sort-Object -Unique)
    $allBadges = @($Theme::AllBadges | Sort-Object -Unique)
    Assert-Check '15.2 eleven distinct non-color badges, all produced by some tone' (
        $allBadges.Count -eq 11 -and ($usedBadges -join ' ') -ceq ($allBadges -join ' ')
    ) "used=$($usedBadges -join ' ')"

    # ---- 16: ReleaseMatrixController ----
    $c16Port = New-ScratchDir 'case16-portfolio'
    $c16Del = New-ScratchDir 'case16-delivery'
    $c16Alpha = New-BacklogRepo 'case16-alpha' 10 0 $false
    Write-Utf8 (Join-Path $c16Alpha 'docs\releases\channels.json') '{"schema":"1","packages":[{"id":"p"}],"channels":[{"key":"gh","channel":"github","package":"p"},{"key":"pl","channel":"play","package":"p"}]}'
    Write-Utf8 (Join-Path $c16Alpha 'docs\releases\history.jsonl') (@(
        '{"at":"2026-12-10T09:00:00Z","key":"gh","package":"p","version":"1.0","state":"live","source":"release"}'
        '{"at":"2026-12-11T09:00:00Z","key":"pl","package":"p","version":"1.0","state":"submitted","source":"manual"}'
    ) -join "`n")
    Write-Utf8 (Join-Path $c16Alpha 'PLAN\release-prep.json') '{"schema":1,"open":true,"phase":"docs"}'
    Write-Utf8 (Join-Path $c16Alpha 'PLAN\RELEASE_QUEUE.md') "# Release Queue`ncurrent-next-release: 42`n42`nAPP-0006_blk 26-12-20 10:00 BlockExternal`n"
    [IO.File]::AppendAllText((Join-Path $c16Alpha 'PLAN\spec-catalog.jsonl'), "`n" + '{"id":"APP-0006","name":"blk","status":"BlockExternal","file":"PLAN/APP-0006_blk.md"}')
    $c16Beta = New-BacklogRepo 'case16-beta' 4 0 $false
    Write-Utf8 (Join-Path $c16Beta 'docs\releases\history.jsonl') '{"at":"2026-12-10T09:00:00Z","key":"gh","package":"p","version":"1.0","state":"blocked","source":"probe"}'
    $c16NoLed = New-ScratchDir 'case16-noled'
    $c16Broken = New-ScratchDir 'case16-broken'
    Write-Utf8 (Join-Path $c16Broken 'docs\releases\channels.json') '{corrupt'
    Write-Utf8 (Join-Path $c16Port 'repos.json') (@{
        repos = @(
            @{ key = 'alpha'; path = $c16Alpha; rank = 1 }
            @{ key = 'beta'; path = $c16Beta; rank = 2 }
            @{ key = 'noled'; path = $c16NoLed; rank = 3 }
            @{ key = 'broken'; path = $c16Broken; rank = 4 }
        )
    } | ConvertTo-Json -Depth 6)
    $c16Runner = $DelegateRunner::new([Func[PQShell.Modern.Releases.ReleaseCliRequest, PQShell.Modern.Releases.ReleaseCliResponse]]{
        param($req)
        if ($req.ScriptName -ceq 'build-deliver.ps1') {
            $json = @{
                project = 'alpha'; version = '2026.1225.2100'; delivered = $true
                root = $c16Del; dir = (Join-Path $c16Del 'alpha\2026.1225.2100')
                artifacts = @((Join-Path $c16Del 'alpha\2026.1225.2100\alpha.apk'))
                sha256 = @(('a' * 64)); at = '2026-12-25T21:00:00Z'
            } | ConvertTo-Json -Compress
            return [PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 0; StandardOutput = $json }
        }
        if ($req.ScriptName -ceq 'stage-store-publish.ps1') {
            return [PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 2; StandardError = 'no msix' }
        }
        return [PQShell.Modern.Releases.ReleaseCliResponse]@{ ExitCode = 0; StandardOutput = 'recorded    gh       1.1 live' }
    })
    $c16Coord = $CoordType::new('C:\harness', $c16Port, $c16Del, $c16Runner, $reader)
    $null = $c16Coord.RefreshNow()
    $matrix = [PQShell.Modern.Releases.ReleaseMatrixController]::new($c16Coord)
    $rows = @{}
    foreach ($r in $matrix.AllRows) { $rows[$r.Key] = $r }
    $noLedCells = @($rows['noled'].Cells.Values | ForEach-Object { $_.Text } | Sort-Object -Unique) -join '|'
    Assert-Check '16.1 8-column cells with non-color badges and honest no-ledger / unreadable rows' (
        $rows['alpha'].Cells.Count -eq 8 -and
        $rows['alpha'].Cells['github'].Text -ceq '[LIVE] 1.0' -and
        $rows['alpha'].Cells['play'].Text -ceq '[WAIT] 1.0' -and
        $rows['alpha'].Cells['winget'].Text -ceq '-' -and
        $noLedCells -ceq '[NONE] no ledger' -and $rows['noled'].ProjectNote.Contains('records no releases yet') -and
        $rows['broken'].Cells['github'].Text -ceq '[ERR] unreadable' -and $rows['broken'].ProjectNote.StartsWith('[ERR]')
    ) "gh=$($rows['alpha'].Cells['github'].Text) play=$($rows['alpha'].Cells['play'].Text) noled=$noLedCells broken=$($rows['broken'].Cells['github'].Text)"
    Assert-Check '16.2 closed-without-build text, amber highlight and overdue-first sort key' (
        [PQShell.Modern.Releases.ReleaseMatrixController]::BacklogColumnHeader -ceq 'Closed without build' -and
        $rows['alpha'].BacklogText -ceq '[OVERDUE] 10' -and $rows['alpha'].BacklogTone.FillRole -ceq 'WarningTint' -and
        $rows['beta'].BacklogText -ceq '4' -and $rows['noled'].BacklogText -ceq 'unknown' -and
        $rows['alpha'].BacklogSortKey -gt $rows['beta'].BacklogSortKey -and $rows['beta'].BacklogSortKey -gt $rows['noled'].BacklogSortKey
    ) "alpha=$($rows['alpha'].BacklogText) beta=$($rows['beta'].BacklogText)"
    $chips = @($matrix.FilterChips | ForEach-Object { $_.Caption }) -join '; '
    $matrix.Filter = [PQShell.Modern.Releases.ReleaseMatrixFilter]::Overdue
    $filtered = @($matrix.VisibleRows | ForEach-Object { $_.Key }) -join ','
    $activeChip = @($matrix.FilterChips | Where-Object { $_.IsActive })[0].Caption
    $matrix.Filter = [PQShell.Modern.Releases.ReleaseMatrixFilter]::All
    Assert-Check '16.3 All / Overdue / In Flight / Blocked-Error / In Prep filter chips' (
        $chips -ceq '[x] All (4); Overdue (1); In Flight (1); Blocked/Error (2); In Prep (1)' -and
        $filtered -ceq 'alpha' -and $activeChip -ceq '[x] Overdue (1)'
    ) "chips=$chips filtered=$filtered"
    $script:selections = 0
    $matrix.add_SelectionChanged([EventHandler]{ $script:selections++ })
    $matrix.Select('alpha')
    $matrix.Select('alpha')
    $matrix.OverdueThreshold = 4
    $overdueAtFour = @($matrix.AllRows | Where-Object { $_.IsOverdue }).Count
    $matrix.OverdueThreshold = 999
    $clamped = $matrix.OverdueThreshold
    $matrix.OverdueThreshold = 10
    Assert-Check '16.4 threshold control clamps and re-highlights; selection raises once per project' (
        $overdueAtFour -eq 2 -and $clamped -eq 500 -and $script:selections -eq 1 -and $matrix.SelectedRow.Key -ceq 'alpha'
    ) "at4=$overdueAtFour clamped=$clamped selections=$($script:selections)"

    # ---- 17: ProjectReleasePrepController ----
    $c17Opened = [Collections.Generic.List[string]]::new()
    $c17Copied = [Collections.Generic.List[string]]::new()
    $c17Hooks = [PQShell.Modern.Releases.ReleaseCenterNavigationHooks]@{
        OpenTicketWorkbenchHandler = [Func[PQShell.Modern.Releases.ReleaseTicketTarget, PQShell.Modern.Releases.ReleaseHookResult]]{
            param($t)
            $c17Opened.Add($t.TargetKey)
            return $HookResType::Success('opened')
        }
    }
    $pane = [PQShell.Modern.Releases.ProjectReleasePrepController]::new(
        $c16Coord,
        [Func[PQShell.Modern.Releases.ReleaseCenterNavigationHooks]]{ return $c17Hooks },
        [Func[string, int, Collections.Generic.IReadOnlyList[PQShell.Modern.Releases.ReleaseGoApprovalRecord]]]{ param($p, $n) return , $c16Coord.ReadRecentApprovals($p, $n) },
        [Action[string]]{ param($text) $c17Copied.Add($text) })
    $empty = @($pane.Lines)
    $pane.SetProject('alpha')
    function Get-PaneText { @($pane.Lines | ForEach-Object { $_.Tone.Compose($_.Text) }) -join "`n" }
    $before = Get-PaneText
    $actions = @($pane.Lines | Where-Object { $_.IsActionable } | ForEach-Object { $_.ActionId }) -join ','
    Assert-Check '17.1 pane lines: phase, freeze, blockers, delivery, probe and approval placeholders' (
        $empty.Count -eq 1 -and
        $before.Contains('Active release: 42') -and $before.Contains('Prep phase: docs') -and $before.Contains('[FREEZE] Window freeze is active.') -and
        $before.Contains('Blockers before release (1)') -and $before.Contains('no delivery recorded') -and
        $before.Contains('Not probed in this session.') -and $before.Contains('Not staged in this session.') -and
        $before.Contains('None recorded.') -and $before.Contains('[OVERDUE] Closed without build: 10') -and
        $actions -ceq 'blocker:APP-0006,copy-play:pl'
    ) "actions=$actions text=$before"
    $pane.Invoke('blocker:APP-0006')
    $pane.Invoke('copy-play:pl')
    Assert-Check '17.2 blocker opens the workbench and the Play confirm command is copied' (
        ($c17Opened -join ',') -ceq 'alpha:APP-0006' -and $c17Copied.Count -eq 1 -and $c17Copied[0].Contains('confirm -RepoRoot')
    ) "opened=$($c17Opened -join ',') copied=$($c17Copied.Count)"
    $null = $pane.ProbeAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
    $null = $pane.BuildAndDeliverAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
    $null = $pane.StageStoreAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
    $after = Get-PaneText
    Assert-Check '17.3 probe change, delivered version and SHA-256, staging checklist and upload notice' (
        $after.Contains('[LIVE] newly published: gh') -and
        $after.Contains('Version: 2026.1225.2100') -and $after.Contains('SHA-256') -and $after.Contains('a' * 64) -and
        $after.Contains('[MANUAL] preflight') -and $after.Contains('Nothing was uploaded.') -and
        -not $pane.IsBuilding -and -not $pane.IsProbing -and -not $pane.IsStaging
    ) "text=$after"

    # ---- 18: Owner Go confirmation ----
    $c18Port = New-ScratchDir 'case18-portfolio'
    $c18Repo = New-BacklogRepo 'case18-alpha' 1 0 $false
    $c18Builds = Join-Path $c18Repo 'docs\releases\builds.json'
    Write-Utf8 $c18Builds '{"schema":"1","builds":[{"package":"p","flavor":"f","kind":"release","version":"1.0","builtAt":"2026-12-20T10:15:45Z"}]}'
    Write-Utf8 (Join-Path $c18Port 'repos.json') (@{ repos = @(@{ key = 'alpha'; path = $c18Repo; rank = 1 }) } | ConvertTo-Json -Depth 6)
    $c18Coord = $CoordType::new('C:\harness', $c18Port, $c16Del, $c16Runner, $reader)
    $c18Row = @($c18Coord.RefreshNow().Repos)[0]
    $c18Verdict = Join-Path $c18Repo 'docs\releases\preflight.json'
    $c18Audit = Join-Path $c18Port 'release-approvals.jsonl'
    $GoDialog = [PQShell.Modern.Releases.ReleaseGoDialogController]
    function New-Dialog([string]$Mode = 'record-go') { $GoDialog::new($c18Coord, $c18Row, $Mode, $false, $null) }
    function Submit-Dialog($Dialog, [string]$Project, [string]$Version) {
        $Dialog.SubmitAsync($Project, $Version, 'note', [Threading.CancellationToken]::None).GetAwaiter().GetResult()
    }

    $missing = New-Dialog
    $missingResult = Submit-Dialog $missing 'alpha' '1.0'
    $seen = [Collections.Generic.List[string]]::new()
    $seen.Add($missing.Preflight.Verdict)
    $blocked = -not $missing.CanConfirm
    foreach ($content in '{"verdict":"FAIL","version":"1.0"}', '{"verdict":"PASS"}', '{"verdict":"PASS","version":"0.9"}', '{broken') {
        Write-Utf8 $c18Verdict $content
        $d = New-Dialog
        $seen.Add($d.Preflight.Verdict)
        $blocked = $blocked -and -not $d.CanConfirm -and $d.BlockedReason.Length -gt 0
    }
    Assert-Check '18.1 missing, FAIL, unversioned, other-version and invalid preflight keep confirmation disabled' (
        $blocked -and ($seen -join ',') -ceq 'MISSING,FAIL,UNVERSIONED,OTHER-VERSION,INVALID' -and
        -not $missingResult.Ok -and -not [IO.File]::Exists($c18Audit)
    ) "seen=$($seen -join ',')"

    Write-Utf8 $c18Verdict '{"verdict":"PASS","version":"v1.0"}'
    $ready = New-Dialog
    $badCase = $ready.Validate('Alpha', '1.0')
    $badVersion = $ready.Validate('alpha', '1.1')
    Write-Utf8 $c18Verdict '{"verdict":"FAIL","version":"1.0"}'
    $stale = Submit-Dialog $ready 'alpha' '1.0'
    $guided = $GoDialog::new($c18Coord, $c18Row, 'guided-session', $false, $null)
    Write-Utf8 $c18Verdict '{"verdict":"PASS","version":"1.0"}'
    $guidedNoHook = $GoDialog::new($c18Coord, $c18Row, 'guided-session', $false, $null)
    Assert-Check '18.2 exact project and version, verdict reread at submit, guided session needs a launcher' (
        $ready.Version -ceq '1.0' -and $badCase.Contains('project key exactly') -and $badVersion.Contains('version exactly') -and
        -not $stale.Ok -and -not $guided.CanConfirm -and
        -not $guidedNoHook.CanConfirm -and $guidedNoHook.BlockedReason.Contains('launcher') -and
        -not [IO.File]::Exists($c18Audit)
    ) "version=$($ready.Version) stale=$($stale.Message)"

    $good = New-Dialog
    $emptyError = $good.Validate('alpha', '1.0')
    $recorded = Submit-Dialog $good 'alpha' '1.0'
    Assert-Check '18.3 matching confirmation records one audited Go and states that nothing is uploaded' (
        $good.CanConfirm -and $emptyError -ceq '' -and $recorded.Ok -and
        @([IO.File]::ReadAllLines($c18Audit) | Where-Object { $_ }).Count -eq 1 -and
        $recorded.ApprovalRecord.Version -ceq '1.0' -and $recorded.ApprovalRecord.PreflightVerdict -ceq 'PASS' -and
        $good.EffectText.Contains('Nothing is uploaded, tagged or pushed') -and $good.ConfirmCaption -ceq 'Record Go'
    ) "ok=$($recorded.Ok) msg=$($recorded.Message)"

    Write-Utf8 $c18Builds '{"schema":"1","builds":[{"package":"p","flavor":"f","kind":"debug","version":"1.1","builtAt":"2026-12-21T10:00:00Z"}]}'
    $debugRow = @($c18Coord.RefreshNow().Repos)[0]
    $afterDebug = $GoDialog::new($c18Coord, $debugRow, 'record-go', $false, $null)
    Assert-Check '18.4 a newer debug build does not displace the version the preflight judged' (
        $afterDebug.Version -ceq '1.0' -and $afterDebug.CanConfirm
    ) "version=$($afterDebug.Version) reason=$($afterDebug.BlockedReason)"

    $c18ProfRepo = New-ScratchDir 'case18-profile'
    Write-Utf8 (Join-Path $c18ProfRepo '.sza-profile.json') '{"paths":{"releasesDir":"custom/rel"}}'
    Write-Utf8 (Join-Path $c18ProfRepo 'docs\releases\preflight.json') '{"schema":"1","verdict":"FAIL","version":"2.0","at":"2026-12-25T12:00:00Z"}'
    Write-Utf8 (Join-Path $c18ProfRepo 'custom\rel\preflight.json') '{"schema":"1","verdict":"PASS","version":"2.0","at":"2026-12-25T12:00:00Z"}'
    $pfCustom = [PQShell.Modern.Releases.ReleasePreflightReader]::Read($c18ProfRepo, '2.0')
    Write-Utf8 (Join-Path $c18ProfRepo 'custom\rel\preflight.json') '{"schema":"2","verdict":"PASS","version":"2.0","at":"2026-12-25T12:00:00Z"}'
    $pfSchema2 = [PQShell.Modern.Releases.ReleasePreflightReader]::Read($c18ProfRepo, '2.0')
    Assert-Check '18.5 ReleasePreflightReader honours paths.releasesDir and refuses schema 2' (
        $pfCustom.AllowsGo -and $pfCustom.FilePath.EndsWith('custom\rel\preflight.json') -and
        -not $pfSchema2.AllowsGo -and $pfSchema2.Verdict -ceq 'INVALID'
    ) "custom=$($pfCustom.Verdict)/$($pfCustom.FilePath) schema2=$($pfSchema2.Verdict)"

    # ---- 19: ReleaseCommandCenterViewController ----
    $view = [PQShell.Modern.Releases.ReleaseCommandCenterViewController]::new($c16Coord)
    $healthy = [PQShell.Modern.Releases.ReleaseCommandCenterViewController]::new($c18Coord)
    $view.Reload()
    $bannerText = $view.Banner.Text
    $script:viewEvents = 0
    $view.add_StateChanged([EventHandler]{ $script:viewEvents++ })
    $view.Matrix.Select('beta')
    $synced = $view.Prep.ProjectKey
    $view.TogglePane()
    $paneHidden = -not $view.IsPaneVisible
    $eventsBefore = $script:viewEvents
    $view.Dispose()
    $view.Dispose()
    $null = $c16Coord.RefreshNow()
    $view.Matrix.Select('alpha')
    Assert-Check '19.1 unreadable-ledger banner, selection sync, pane toggle and unsubscribe on dispose' (
        $bannerText.StartsWith('[ERR] 1 project(s)') -and -not $healthy.Banner.Visible -and
        $synced -ceq 'beta' -and $paneHidden -and $eventsBefore -ge 1 -and
        $script:viewEvents -eq $eventsBefore -and $view.Prep.ProjectKey -ceq 'beta'
    ) "banner=$bannerText healthy=$($healthy.Banner.Text) synced=$synced events=$eventsBefore/$($script:viewEvents)"
    $healthy.Dispose()
    $matrix.Dispose()
    $pane.Dispose()

    # ---- 20: W2/W3/W8, zero-hex, and house-style guards over every module file ----
    $uiRules = [ordered]@{
        'W2-control'         = '\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b'
        'W2-template'        = '\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b'
        'W2-kit-style'       = '"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"'
        'W2-window-subclass' = ':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b'
        'W3-colour'          = '\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"'
        'W8-winforms'        = '\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b'
        'house-style'        = '\.\.\.|[\u2013\u2014]'
    }
    $uiViolations = [Collections.Generic.List[string]]::new()
    foreach ($file in $sources) {
        $code = [regex]::Replace([IO.File]::ReadAllText($file), '(?m)//[^\r\n]*$', '')
        foreach ($rule in $uiRules.GetEnumerator()) {
            if ([regex]::IsMatch($code, $rule.Value)) { $uiViolations.Add("$([IO.Path]::GetFileName($file)): $($rule.Key)") }
        }
    }
    $samples = 'new Button();', 'new DataTemplate();', '"Kit.Primary"', 'class Bad : KitWindow', '"#AABBCC"', 'MessageBox.Show("x");', 'wait...'
    $caught = @(foreach ($sample in $samples) { if (@($uiRules.Values | Where-Object { $sample -cmatch $_ }).Count) { 1 } }).Count
    Assert-Check '20.1 UI-standard, zero-hex and house-style guards pass on all module files' (
        $caught -eq $samples.Count -and $uiViolations.Count -eq 0
    ) "caught=$caught violations=$($uiViolations -join '; ')"

    # ---- 21: ReleaseShellBadgeFormatter and ReleaseCenterStateMapper (CANONR-1087) ----
    $BadgeFmt = [PQShell.Modern.Releases.ReleaseShellBadgeFormatter]
    $BadgeTone = [PQShell.Modern.Releases.ReleaseBadgeVisualTone]
    $StateMapper = [PQShell.Modern.Releases.ReleaseCenterStateMapper]
    $MatrixFilter = [PQShell.Modern.Releases.ReleaseMatrixFilter]

    $clearBadge = $BadgeFmt::Format($null)
    $emptySnapBadge = $BadgeFmt::Format([PQShell.Modern.Releases.ReleaseCenterSnapshot]@{ Repos = [PQShell.Modern.Releases.ReleaseProjectMatrixRow[]]@() })

    $chReview = [PQShell.Modern.Releases.ReleaseChannelEntry]@{ Key = 'ms'; Kind = 'msstore'; State = $ChState::InReview }
    $chBlocked = [PQShell.Modern.Releases.ReleaseChannelEntry]@{ Key = 'pl'; Kind = 'play'; State = $ChState::Blocked }
    $reviewCols = [Collections.Generic.Dictionary[string, Collections.Generic.IReadOnlyList[PQShell.Modern.Releases.ReleaseChannelEntry]]]::new([StringComparer]::Ordinal)
    $reviewCols['msstore'] = [PQShell.Modern.Releases.ReleaseChannelEntry[]]@($chReview)
    $blockedCols = [Collections.Generic.Dictionary[string, Collections.Generic.IReadOnlyList[PQShell.Modern.Releases.ReleaseChannelEntry]]]::new([StringComparer]::Ordinal)
    $blockedCols['play'] = [PQShell.Modern.Releases.ReleaseChannelEntry[]]@($chBlocked)
    $rowInReview = [PQShell.Modern.Releases.ReleaseProjectMatrixRow]@{
        Key = 'r-review'; HasLedger = $true; IsBacklogOverdue = $false
        ChannelsByColumn = $reviewCols
    }
    $rowOverdue = [PQShell.Modern.Releases.ReleaseProjectMatrixRow]@{
        Key = 'r-overdue'; HasLedger = $true; IsBacklogOverdue = $true; ClosedWithoutBuildCount = 12
    }
    $rowBlocked = [PQShell.Modern.Releases.ReleaseProjectMatrixRow]@{
        Key = 'r-blocked'; HasLedger = $true; IsBacklogOverdue = $false
        ChannelsByColumn = $blockedCols
    }

    $infoBadge = $BadgeFmt::Format([PQShell.Modern.Releases.ReleaseCenterSnapshot]@{ Repos = [PQShell.Modern.Releases.ReleaseProjectMatrixRow[]]@($rowInReview) })
    $warnBadge = $BadgeFmt::Format([PQShell.Modern.Releases.ReleaseCenterSnapshot]@{ Repos = [PQShell.Modern.Releases.ReleaseProjectMatrixRow[]]@($rowOverdue) })
    $dangerBadge = $BadgeFmt::Format([PQShell.Modern.Releases.ReleaseCenterSnapshot]@{ Repos = [PQShell.Modern.Releases.ReleaseProjectMatrixRow[]]@($rowBlocked) })
    $comboBadge = $BadgeFmt::Format([PQShell.Modern.Releases.ReleaseCenterSnapshot]@{ Repos = [PQShell.Modern.Releases.ReleaseProjectMatrixRow[]]@($rowOverdue, $rowBlocked, $rowInReview) })
    Assert-Check '21.1 ReleaseShellBadgeFormatter tones and badge text across clear/info/warn/danger/combined' (
        $clearBadge.VisualTone -eq $BadgeTone::Neutral -and $clearBadge.NavBadgeText -ceq '' -and $clearBadge.StatusSegmentText -ceq 'Releases: Clear' -and
        $emptySnapBadge.VisualTone -eq $BadgeTone::Neutral -and
        $infoBadge.VisualTone -eq $BadgeTone::Info -and $infoBadge.InFlightCount -eq 1 -and $infoBadge.NavBadgeText -ceq '1' -and
        $warnBadge.VisualTone -eq $BadgeTone::Warning -and $warnBadge.OverdueCount -eq 1 -and $warnBadge.NavBadgeText -ceq '1' -and $warnBadge.StatusSegmentText.Contains('1 overdue') -and
        $dangerBadge.VisualTone -eq $BadgeTone::Danger -and $dangerBadge.BlockedOrErrorCount -eq 1 -and $dangerBadge.NavBadgeText -ceq '1!' -and
        $comboBadge.VisualTone -eq $BadgeTone::Danger -and $comboBadge.NavBadgeText -ceq '1+1!' -and $comboBadge.StatusSegmentText.Contains('1 blocked') -and $comboBadge.StatusSegmentText.Contains('1 overdue') -and $comboBadge.StatusSegmentText.Contains('1 in review')
    ) "clear=$($clearBadge.StatusSegmentText) info=$($infoBadge.NavBadgeText) warn=$($warnBadge.StatusSegmentText) danger=$($dangerBadge.NavBadgeText) combo=$($comboBadge.NavBadgeText)/$($comboBadge.StatusSegmentText)"

    $mapperOk =
        ($StateMapper::NormalizeViewMode('invalid') -ceq 'command-center') -and
        ($StateMapper::NormalizeViewMode('CLASSIC') -ceq 'classic-table') -and
        ($StateMapper::NormalizeViewMode('table') -ceq 'classic-table') -and
        ($StateMapper::NormalizeFilterMode('bogus') -ceq 'all') -and
        ($StateMapper::NormalizeFilterMode('OVERDUE') -ceq 'overdue') -and
        ($StateMapper::NormalizeFilterMode('inflight') -ceq 'in-flight') -and
        ($StateMapper::NormalizeFilterMode('blocked/error') -ceq 'blocked') -and
        ($StateMapper::NormalizeFilterMode('prep') -ceq 'in-prep') -and
        ($StateMapper::ParseFilter('in-flight') -eq $MatrixFilter::InFlight) -and
        ($StateMapper::ParseFilter('blocked') -eq $MatrixFilter::BlockedOrError) -and
        ($StateMapper::ToFilterToken($MatrixFilter::BlockedOrError) -ceq 'blocked') -and
        ($StateMapper::ToFilterToken($MatrixFilter::InPrep) -ceq 'in-prep') -and
        ($StateMapper::ToFilterToken($MatrixFilter::All) -ceq 'all')
    Assert-Check '21.2 ReleaseCenterStateMapper normalizes view modes and filter tokens cleanly' $mapperOk
}
finally {
    $env:PQSHELL_FILEDO_DISABLE = $savedFileDoDisable
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        try { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
}

$clock.Stop()
$passed = $script:cases - $script:failed
"pqshell-releases-center: $($script:cases) case(s), $passed passed, $($script:failed) failed, $([Math]::Round($clock.Elapsed.TotalSeconds, 2)) s"
if ($script:failed -gt 0) { exit 1 }
exit 0
