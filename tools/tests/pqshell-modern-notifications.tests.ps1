#requires -Version 7.0
<#
.SYNOPSIS
    Desktop notification rules of PQShell.Modern (CANONR-1583).
.DESCRIPTION
    Compiles the pure-.NET rules with the feed models in memory (no WPF, no window, no timer) and drives them with
    readings and a fake clock. State files go to a scratch folder. Cases:
      1  Keys of the five kinds, with their fallbacks
      2  Worker stall: 15 minutes and a detector flag, one notification until it clears, again when it returns
      3  Provider limit: one notification per hold, a short lapse of a probe hold is not a cleared limit
      4  Red nightly: one per red run, an unreadable row does not clear it
      5  Build delivered: the first readable reading of each project is silent, each new version is told once
      6  Quiet hours, across midnight too
      7  Off, quiet hours and mute each hold back and are named in the log line; held back is not shown later
      8  Click target of every kind; several alerts of one reading share one balloon and the critical one leads
      9  Settings: seed from the classic ui-state.json, kept in the modern file afterwards, defaults without either
     10  Hidden window: pace of the feeds, and the wiring of gate, presenter, tray, settings page and help
     11  Waiting session: one per episode, under the same switches
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$modernRoot = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern'
$run = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-notifications-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)
$utf8 = [Text.UTF8Encoding]::new($false)

function Assert-That([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Assert-Equal($Expected, $Actual, [string]$What) {
    if ("$Expected" -cne "$Actual") { throw "${What}: expected '$Expected', got '$Actual'" }
}
function Invoke-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    try { & $Body; Write-Host "PASS  $Name" -ForegroundColor Green }
    catch { $script:failed++; Write-Host "FAIL  $Name`n      $($_.Exception.Message)" -ForegroundColor Red }
}

try {
    . (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
    $atomic = Get-PqAtomicFileTestSupport -RepoRoot $repoRoot
    $sources = foreach ($rel in @(
            'State\ModernUiState.cs', 'Data\PortfolioModels.cs', 'Observatory\ObservatoryModels.cs',
            'Health\HealthHubModels.cs', 'Releases\ReleaseCenterModels.cs', 'Modules\PqModuleDescriptor.cs',
            'Dialogs\OperationalDialogIds.cs', 'Notifications\PanelNotificationService.cs')) {
        $copy = Join-Path $scratch ([IO.Path]::GetFileName($rel))
        [IO.File]::WriteAllText($copy, "#nullable enable`n" + [IO.File]::ReadAllText((Join-Path $modernRoot $rel)), $utf8)
        $copy
    }
    $refs = @([IO.Directory]::GetFiles((Join-Path $PSHOME 'ref'), '*.dll')) + @($atomic.AssemblyPath)
    Add-Type -Path $sources -ReferencedAssemblies $refs -IgnoreWarnings

    $Svc = [PQShell.Modern.Notifications.PanelNotificationService]
    $Kind = [PQShell.Modern.Notifications.PanelAlertKind]
    $Store = [PQShell.Modern.State.ModernUiStateStore]

    $script:now = [DateTimeOffset]::new(2027, 1, 1, 12, 0, 0, [TimeSpan]::Zero)
    $script:settings = $null
    function New-Settings([hashtable]$Values = @{}) { [PQShell.Modern.State.NotificationPreferencesRecord]$Values }
    function New-Service([hashtable]$Values = @{}) {
        $script:settings = New-Settings $Values
        $Svc::new([Func[PQShell.Modern.State.NotificationPreferencesRecord]] { $script:settings }, [Func[DateTimeOffset]] { $script:now })
    }
    function New-Worker([int]$Slot, [string]$Repo, [string]$Ticket, [double]$Minutes, [string]$Level = 'QuietWarning') {
        [PQShell.Modern.Observatory.WorkerCardSnapshot]@{
            Slot = $Slot; Repo = $Repo; TicketId = $Ticket; AlertLevel = $Level; LastActivityAge = [TimeSpan]::FromMinutes($Minutes)
        }
    }
    function New-Provider([string]$Agent, [bool]$Held, [string]$HoldKind = 'resets') {
        [PQShell.Modern.Data.PortfolioProviderItem]@{ Agent = $Agent; Held = $Held; HoldKind = $HoldKind; HoldUntil = $script:now.AddHours(1) }
    }
    function New-Night([string]$Repo, [string]$State) {
        [PQShell.Modern.Health.NightlyProjectRow]@{ RepoKey = $Repo; State = $State }
    }
    function New-Release([string]$Key, [string]$LastBuild, [string]$ErrorText = '') {
        [PQShell.Modern.Releases.ReleaseProjectMatrixRow]@{ Key = $Key; LastBuild = $LastBuild; ErrorText = $ErrorText }
    }
    function Join-Balloon([object[]]$alerts) { $Svc::Compose([PQShell.Modern.Notifications.PanelAlert[]]$alerts) }
    function Watch-Workers($s, [object[]]$rows) { , @($s.ObserveWorkers([PQShell.Modern.Observatory.WorkerCardSnapshot[]]$rows)) }
    function Watch-Providers($s, [object[]]$rows) { , @($s.ObserveProviders([PQShell.Modern.Data.PortfolioProviderItem[]]$rows)) }
    function Watch-Nightly($s, [object[]]$rows) { , @($s.ObserveNightly([PQShell.Modern.Health.NightlyProjectRow[]]$rows)) }
    function Watch-Releases($s, [object[]]$rows) { , @($s.ObserveReleases([PQShell.Modern.Releases.ReleaseProjectMatrixRow[]]$rows)) }

    Invoke-Case '1. keys and fallbacks' {
        Assert-Equal 'stall:2:S0001' ($Svc::WorkerStallKey(2, ' S0001 ')) 'stall key'
        Assert-Equal 'stall:2:unknown' ($Svc::WorkerStallKey(2, '')) 'stall key without a ticket'
        Assert-Equal 'limit:claude' ($Svc::ProviderLimitKey('claude')) 'limit key'
        Assert-Equal 'nightly:portfolio' ($Svc::NightlyKey($null)) 'nightly key without a project'
        Assert-Equal 'delivery:app:1.2' ($Svc::DeliveryKey('app', '1.2')) 'delivery key'
        Assert-Equal 'waiting:abc' ($Svc::WaitingSessionKey('abc')) 'session key'
        Assert-Equal '26.1.2' ($Svc::ExtractBuildVersion('26.1.2 (2027-01-01)')) 'build version'
        $s = New-Service
        Assert-Equal 'stall:1:idle' (Watch-Workers $s @(New-Worker 1 '' '' 20))[0].Key 'idle worker'
        Assert-Equal 'stall:3:app' (Watch-Workers $s @(New-Worker 3 'app' '' 20))[0].Key 'worker with a project only'
    }

    Invoke-Case '2. worker stall' {
        $s = New-Service
        Assert-Equal 0 (Watch-Workers $s @(New-Worker 1 'app' 'S1' 14.9)).Count 'below 15 minutes'
        Assert-Equal 0 (Watch-Workers $s @(New-Worker 1 'app' 'S1' 20 'Normal')).Count 'not flagged by the detector'
        $a = Watch-Workers $s @(New-Worker 1 'app' 'S1' 16)
        Assert-Equal 1 $a.Count 'stalled'
        Assert-Equal 'Worker 1 stalled' $a[0].Title 'title'
        Assert-Equal 'app:S1 has no activity for 16 min. Click to inspect workers.' $a[0].Message 'text'
        Assert-That $a[0].IsCritical 'a stall is critical'
        Assert-Equal 0 (Watch-Workers $s @(New-Worker 1 'app' 'S1' 17)).Count 'same stall again'
        Assert-Equal 1 (Watch-Workers $s @((New-Worker 1 'app' 'S1' 18), (New-Worker 2 'app' 'S2' 18))).Count 'a second worker'
        Assert-Equal 0 (Watch-Workers $s @(New-Worker 1 'app' 'S1' 0 'Normal')).Count 'cleared'
        Assert-Equal 1 (Watch-Workers $s @(New-Worker 1 'app' 'S1' 16)).Count 'stalled anew'
    }

    Invoke-Case '3. provider limit' {
        $s = New-Service
        $a = Watch-Providers $s @((New-Provider 'claude' $true), (New-Provider 'codex' $false))
        Assert-Equal 1 $a.Count 'one held provider'
        Assert-That (-not $a[0].IsCritical) 'a limit is not critical'
        $until = $script:now.AddHours(1).ToLocalTime().ToString('HH:mm')
        Assert-Equal "claude is held (until $until). Click to open Limits." $a[0].Message 'text'
        Assert-Equal 0 (Watch-Nightly $s @(New-Night 'app' 'Green')).Count 'another feed'
        Assert-Equal 0 (Watch-Providers $s @(New-Provider 'claude' $true)).Count 'still held'
        $script:now = $script:now.AddMinutes(1)
        Assert-Equal 0 (Watch-Providers $s @(New-Provider 'claude' $false)).Count 'lapsed'
        $script:now = $script:now.AddMinutes(1)
        Assert-Equal 0 (Watch-Providers $s @(New-Provider 'claude' $true 'probe')).Count 'renewed after a short lapse'
        $script:now = $script:now.AddMinutes(6)
        Assert-Equal 0 (Watch-Providers $s @(New-Provider 'claude' $false)).Count 'free'
        Assert-Equal 1 (Watch-Providers $s @(New-Provider 'claude' $true)).Count 'held anew'
    }

    Invoke-Case '4. red nightly' {
        $s = New-Service
        $a = Watch-Nightly $s @((New-Night 'app' 'Red'), (New-Night 'web' 'Green'), (New-Night 'old' 'Stale'))
        Assert-Equal 'nightly:app' ($a.Key -join ',') 'only the red one'
        Assert-That $a[0].IsCritical 'a red nightly is critical'
        Assert-Equal 0 (Watch-Nightly $s @(New-Night 'app' 'Red')).Count 'still red'
        Assert-Equal 0 (Watch-Nightly $s @(New-Night 'app' 'Unreadable')).Count 'unreadable'
        Assert-Equal 0 (Watch-Nightly $s @()).Count 'no rows at all'
        Assert-Equal 0 (Watch-Nightly $s @(New-Night 'app' 'Red')).Count 'the same red after a failed read'
        Assert-Equal 0 (Watch-Nightly $s @(New-Night 'app' 'Running')).Count 'the next run'
        Assert-Equal 1 (Watch-Nightly $s @(New-Night 'app' 'Red')).Count 'the next run is red too'
    }

    Invoke-Case '5. build delivered' {
        $s = New-Service
        Assert-Equal 0 (Watch-Releases $s @()).Count 'the empty snapshot before the first reading'
        Assert-Equal 0 (Watch-Releases $s @((New-Release 'app' '1.0 (old)'), (New-Release 'web' '' 'ledger unreadable'), (New-Release 'new' ''))).Count 'baseline'
        Assert-Equal 0 (Watch-Releases $s @((New-Release 'app' '1.0 (old)'), (New-Release 'web' '5.0'), (New-Release 'new' ''))).Count 'late baseline'
        $a = Watch-Releases $s @((New-Release 'app' '1.1 (x)'), (New-Release 'web' '5.0'), (New-Release 'new' '0.1'))
        Assert-Equal 'delivery:app:1.1,delivery:new:0.1' ($a.Key -join ',') 'new versions'
        Assert-Equal "Release build 1.1 is ready for 'app'. Click to open Releases." $a[0].Message 'text'
        Assert-Equal 0 (Watch-Releases $s @(New-Release 'app' '1.1 (x)')).Count 'same version'
        Assert-Equal 0 (Watch-Releases $s @(New-Release 'app' '' 'ledger unreadable')).Count 'unreadable ledger'
        Assert-Equal 0 (Watch-Releases $s @(New-Release 'app' '1.1')).Count 'readable again'
    }

    Invoke-Case '6. quiet hours' {
        foreach ($row in @(
                @(22, 22, 8, $true), @(23, 22, 8, $true), @(0, 22, 8, $true), @(7, 22, 8, $true), @(8, 22, 8, $false), @(21, 22, 8, $false),
                @(9, 9, 17, $true), @(16, 9, 17, $true), @(17, 9, 17, $false), @(3, 9, 17, $false), @(5, 5, 5, $false))) {
            Assert-Equal $row[3] ($Svc::IsInQuietHours($row[0], $row[1], $row[2])) "hour $($row[0]) in $($row[1])-$($row[2])"
        }
    }

    Invoke-Case '7. each switch holds back and is named' {
        $quiet = @{ QuietHoursEnabled = $true; QuietStartHour = 11; QuietEndHour = 13 }
        $script:now = [DateTimeOffset]::new(2027, 1, 1, 12, 0, 0, [TimeSpan]::Zero)
        $s = New-Service @{ Enabled = $false }
        $a = Watch-Workers $s @(New-Worker 1 'app' 'S1' 20)
        Assert-Equal 'Notification held back (notifications are off): Worker 1 stalled.' ($Svc::FormatLogLine($a[0])) 'off'
        Assert-That ($null -eq (Join-Balloon $a)) 'off shows no balloon'
        $script:settings = New-Settings
        Assert-Equal 0 (Watch-Workers $s @(New-Worker 1 'app' 'S1' 21)).Count 'held back is not shown later'

        $a = Watch-Nightly (New-Service $quiet) @(New-Night 'app' 'Red')
        Assert-Equal 'Notification held back (quiet hours 11:00-13:00): Red nightly: app.' ($Svc::FormatLogLine($a[0])) 'quiet hours hold critical too'

        $s = New-Service @{ MuteNonCritical = $true }
        $a = Watch-Providers $s @(New-Provider 'claude' $true)
        Assert-Equal 'Notification held back (non-critical notifications are muted): Provider limit: claude.' ($Svc::FormatLogLine($a[0])) 'mute'
        $a = Watch-Workers $s @(New-Worker 1 'app' 'S1' 20)
        Assert-Equal 'Notification shown: Worker 1 stalled.' ($Svc::FormatLogLine($a[0])) 'the mute lets a critical one through'

        $a = Watch-Providers (New-Service ($quiet + @{ Enabled = $false; MuteNonCritical = $true })) @(New-Provider 'claude' $true)
        Assert-Equal $Svc::HeldBackOff $a[0].HeldBackBy 'off is named before the others'
    }

    Invoke-Case '8. click targets and one balloon per reading' {
        $want = @{ WorkerStall = 'worker-observatory'; ProviderLimit = 'pqshell-dialog-limits'; RedNightly = 'health-hub'; BuildDelivered = 'releases'; SessionWaiting = 'terminal-deck' }
        foreach ($name in [Enum]::GetNames($Kind)) { Assert-Equal $want[$name] ($Svc::TargetSurface($name)) "target of $name" }
        $s = New-Service
        $one = Join-Balloon (Watch-Providers $s @(New-Provider 'claude' $true))
        Assert-Equal 'Provider limit: claude' $one.Title 'single title'
        Assert-That (-not $one.Text.Contains('Also:')) 'a single alert names no others'
        $both = (Watch-Providers $s @((New-Provider 'claude' $true), (New-Provider 'codex' $true))) + (Watch-Nightly $s @(New-Night 'app' 'Red'))
        $balloon = Join-Balloon $both
        Assert-Equal 'RedNightly' $balloon.Target.Kind 'the critical one leads'
        Assert-That ($balloon.Text.EndsWith('Also: Provider limit: codex.')) "the other one is named: $($balloon.Text)"
    }

    Invoke-Case '9. settings seed and storage' {
        $root = Join-Path $scratch 'seed'; $null = [IO.Directory]::CreateDirectory($root)
        $modern = Join-Path $root 'modern-ui-state.json'; $classic = Join-Path $root 'ui-state.json'
        [IO.File]::WriteAllText($modern, '{"SchemaVersion":1,"Theme":"Light"}', $utf8)
        [IO.File]::WriteAllText($classic, '{"Theme":"Dark","NotificationsEnabled":false,"MuteNonCritical":true,"QuietHoursEnabled":true,"QuietStartHour":23,"QuietEndHour":31}', $utf8)
        $state = $Store::Load($root)
        $n = $state.Notifications
        Assert-Equal 'False True True 23 7' "$($n.Enabled) $($n.MuteNonCritical) $($n.QuietHoursEnabled) $($n.QuietStartHour) $($n.QuietEndHour)" 'taken from the classic file'
        Assert-Equal 'Light' $state.Theme 'the rest of the modern file stays'
        [IO.File]::WriteAllText($classic, '{"NotificationsEnabled":true}', $utf8)
        Assert-Equal 'False' $Store::Load($root).Notifications.Enabled 'the modern file holds them from then on'

        $fresh = Join-Path $scratch 'fresh'; $null = [IO.Directory]::CreateDirectory($fresh)
        [IO.File]::WriteAllText((Join-Path $fresh 'ui-state.json'), '{"MuteNonCritical":true}', $utf8)
        Assert-That $Store::Load($fresh).Notifications.MuteNonCritical 'first start without a modern file'

        $bare = Join-Path $scratch 'bare'; $null = [IO.Directory]::CreateDirectory($bare)
        $n = $Store::Load($bare).Notifications
        Assert-Equal 'True False False 22 8' "$($n.Enabled) $($n.MuteNonCritical) $($n.QuietHoursEnabled) $($n.QuietStartHour) $($n.QuietEndHour)" 'defaults'
    }

    Invoke-Case '10. hidden window: pace and wiring' {
        $phone = [TimeSpan]::FromSeconds(10)
        Assert-Equal $phone ($Svc::HiddenFeedPace($true, $true, $phone)) 'the phone keeps its pace'
        Assert-Equal ([TimeSpan]::FromMinutes(1)) ($Svc::HiddenFeedPace($false, $true, $phone)) 'notifications alone'
        Assert-That ($null -eq $Svc::HiddenFeedPace($false, $false, $phone)) 'nobody reads'
        $wiring = [ordered]@{
            'Host\ShellActivity.cs'         = @('HiddenFeedPace(RemoteReader(), AlertReader(), hiddenEvery)')
            'Ui\PqTrayController.cs'        = @('new PqNotificationPresenter(', '_notifications.Dispose();')
            'Ui\ModernShellWindow.cs'       = @('StatusSnapshotRead?.Invoke(this, snapshot);')
            'Ui\PqNotificationPresenter.cs' = @('ShellActivity.AlertReader = () => host.Notifications.Enabled;', '_tray.BalloonClick += OnBalloonClick;', 'AlertRaised += OnSessionWaiting', 'FormatLogLine(alert)')
            'Ui\BootstrapShellSpec.cs'      = @('notifications.enabled', 'notifications.mute-non-critical', 'notifications.quiet-hours', 'notifications.quiet-start', 'notifications.quiet-end', 'appearanceGroup, notificationsGroup')
            'Help\PqContextHelpTopics.cs'   = @('new PqHelpElementEntry("notifications"')
        }
        foreach ($file in $wiring.Keys) {
            $text = [IO.File]::ReadAllText((Join-Path $modernRoot $file))
            foreach ($token in $wiring[$file]) { Assert-That ($text.Contains($token)) "$file misses '$token'" }
        }
        $presenter = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\PqNotificationPresenter.cs'))
        Assert-That ($presenter -notmatch 'DispatcherTimer|new Timer|RefreshIfChanged|PollOnce') 'the presenter must not poll'
    }

    Invoke-Case '11. waiting session' {
        $s = New-Service
        $a = @($s.ObserveWaitingSession('id1', 'app', 'app is waiting for input.'))
        Assert-Equal 'waiting:id1|Session waiting: app|id1' "$($a[0].Key)|$($a[0].Title)|$($a[0].SessionId)" 'alert'
        Assert-Equal 0 @($s.ObserveWaitingSession('id1', 'app', 'again')).Count 'same episode'
        $s.ClearWaitingSession('id1')
        $script:settings = New-Settings @{ MuteNonCritical = $true }
        Assert-Equal $Svc::HeldBackMuted @($s.ObserveWaitingSession('id1', 'app', 'again'))[0].HeldBackBy 'the mute covers it'
    }
}
finally {
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ('SUMMARY: {0}/{1} passed ({2:F2} s)' -f ($run - $failed), $run, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
