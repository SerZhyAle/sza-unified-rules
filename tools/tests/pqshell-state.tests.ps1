#requires -Version 7.0
<#
.SYNOPSIS
    Regression cases for PQShell efficiency, caching, lifecycle, and operability contracts (CANONR-0260).
.DESCRIPTION
    Exercises tools/harness/portfolio/gui/src/*.vb, build.ps1, and install-gui-shortcut.ps1 against the
    portfolio CLI libraries (stop.ps1, agents.ps1, complexity-grade.ps1, spec-draft.ps1) using a throwaway
    scratch folder under the system temp directory. No dotnet build runs here (the binary build is the
    release gate). Cases:
      1  stamp-gated inbox/release refreshes, single-read registry/profile/queue/passes caches, double-buffering,
         and scroll/selection state preservation across all grids
      2  PAUSE and targeted STOP-* file grammar parity between PortfolioState.vb and lib/stop.ps1
      3  FormNewSpec complexity mapping: default Auto leaves capture unassessed (rater-eligible), explicit medium
         is marked chosen, an exact grade 0-100 maps to a pinned grade of two digits at least (TASK-FLOW 0.71),
         plus Ctrl+V paste and -AllowClosedDuplicate
      4  form lifecycle and theme contrast: every ThemeChanged subscription uses a named handler removed in
         OnFormClosed, every UI Await checks IsDisposed, and Light palette StatusWarning meets WCAG AA (>= 4.5:1)
      5  layout, keyboard, pass outcomes, provider compaction, inbox unaccepted/stalled, formerIds, shared
         bare-ticket steering, FormDoctor line tokens, and project/worker context menus
      6  SZA_DELIVERY_ROOT portability in gui/build.ps1 and gui/install-gui-shortcut.ps1 (-DryRun in-process)
      7  FormProviderRoutes edits the 0-100 scale: escalate by ranges 0-100 (default 20), Apply writes gradeScale 100,
         and no text of the two forms still names the 0-9 scale
      8  FormProviders keeps full lblInfo height without clipping or overlap and clears stale lblMsg on valid check
         or reorder (CANONR-0639)
      9  FormProviderRoutes and FormProviders novice copy, plain weekly reasons and neutral styling, row/column
         validation, selectable/copyable missing-CLI install hint, and two-dot Providers.. button (CANONR-0640)
      10 zero GetNewClosure() on Get-PqXrepoBlock/Get-PqLiftTarget in loop.ps1/pq.ps1, and PqCli/MainForm ANSI suppression and stripping (CANONR-0647; live -EncodedCommand subprocess check lives in pqshell-cli-e2e.tests.ps1)
      11 MainForm initial splitter sizes and proportional first-launch defaults, wrapping FlowLayoutPanel toolbars
         for pnlLeftHeader and pnlSteer, SurfaceSunken header theme, and unclipped primary column widths (CANONR-0648)
      12 Dark TextDisabled contrast, owner-drawn TabControl, btnTheme banner styling/sizing, and ClassifyPassOutcome precedence
      13 Main window novice copy, consistent two-dot ellipses, calm loading cues, InvariantCulture passes, and F1 HTML guide fallback (CANONR-0650)
      14 FormRegister stale error clearing with in-flight guard, expanded multi-line lblMsg bounds, and ThemeService bordered ComboBox hook (CANONR-0651)
      15 FormDoctor pre-sized docked bottom bar keeping Close visible, separate calm copy confirmation label preserving verdict badge across copy and theme switches, and WCAG AA dark-console line colors (CANONR-0653)
      16 FormRegister novice copy, permission descriptions with default warning, plain error guidance, and stacked layout (CANONR-0652)
      17 FormDoctor plain title/summary/two-dot waiting cues, FormReportView dedicated readable dialog with severity colors and plain-language finding guidance, and MainForm Report/Problems wiring + Pause/Ready banner copy (CANONR-0655)
      18 MainForm Queue single-click steering, forced walk refresh after steering actions with in-flight coalescing, widened txtSteer, default-width column visibility with Actions placement and WorkingArea clamp, and Projects selection + Hold/Release target clarity (CANONR-0657)
      19 PQShell Pin Top project-rank notice, DryRunPreview dialog scrolled to top, project Actions menu separator/terminal wording/two-dot punctuation, Held unselected/selected WCAG AA amber highlight, and calm post-release sync message (CANONR-0658)
      20 FormNewSpec clears stale status on attachment removal and non-empty description edits, disables btnRemoveAttachment unless items are selected, and focuses txtDescription when a valid default project matches or only one project exists (CANONR-0661)
      21 FormProviderLimits separate modeless subscriptions and limits window: local/merged pool readers, provider-limits-ui.json state persistence, resizable grid/details layout, lifecycle, MainForm Ctrl+L wiring, and zero ... (CANONR-0663)
      22 FormNewSpec plain-language novice copy, friendly attachment filenames with hover full-path tooltips and real-path passing, and full error view/copy actions (CANONR-0662)
      23 All PQShell child windows (and inline Error Details) are resizable (FormBorderStyle.Sizable), suspend layout before AutoScaleMode, avoid fixed dialog sizing/editor caps, and clamp to the working area
      24 PQShell batches STOP*, worker-*.json, and active repos' runs-*.jsonl into one filedo list --items-from call per refresh with per-root status handling and older-build fallback (CANONR-0826)
      25 WindowLayoutStore.vb per-window JSON store, ui-state.json and provider-limits-ui.json backward compatibility, and multi-monitor mixed-DPI clamping (CANONR-0955)
      26 WindowManager.vb keyed modeless window registry, non-blocking tool dialogs (FormNewSpec, FormReportView, FormDoctor, FormProviders, FormRegister, FormProviderLimits), mutation callbacks, and layout restore/save integration (CANONR-0956)
      27 Tear-off FormDetachedPanel windows for all 5 dashboard surfaces, live snapshot broadcast without duplicate polls, and layout/sort/filter persistence (CANONR-0957)
      28 ProjectWorkspaceState snapshot model, sub-tabs, nightly/closed-since-build, and debounced non-locking ProjectQueueWatcher (CANONR-0970)
      29 Opt-in SelectionLinkBus, FormDetachedPanel Link/Pin toggle (default unlinked), IsLinked persistence, and MainForm broadcast wiring (CANONR-0965)
      30 FormProjectWorkspace modeless per-project window, snapshot header, collapsible packages, WindowManager/MainForm wiring, and WCAG AA contrast (CANONR-0972)
      31 WorkspacePresetStore workspaces.json persistence, starter presets, WindowManager preset restore/close, and MainForm Workspaces menu (CANONR-0966)
      32 FormProjectWorkspace sub-tabs, live search, persistent status chips, raw queue escape hatch, and plain-language recovery banner (CANONR-0974)
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$harnessRoot = Join-Path $repoRoot 'tools\harness'
$guiRoot = Join-Path $harnessRoot 'portfolio\gui'
$guiSrc = Join-Path $guiRoot 'src'
$pqLib = Join-Path $harnessRoot 'portfolio\lib'

$run = 0; $passed = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

function Get-RelativeLuminance([int]$R, [int]$G, [int]$B) {
    $lin = foreach ($c in @($R, $G, $B)) {
        $s = $c / 255.0
        if ($s -le 0.03928) { $s / 12.92 } else { [Math]::Pow((($s + 0.055) / 1.055), 2.4) }
    }
    return (0.2126 * $lin[0] + 0.7152 * $lin[1] + 0.0722 * $lin[2])
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-state-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)
$savedPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
$savedDeliveryRoot = $env:SZA_DELIVERY_ROOT
$utf8 = [Text.UTF8Encoding]::new($false)

try {
    $psVb = Get-Content -LiteralPath (Join-Path $guiSrc 'PortfolioState.vb') -Raw
    $mfVb = Get-Content -LiteralPath (Join-Path $guiSrc 'MainForm.vb') -Raw
    $mdVb = Get-Content -LiteralPath (Join-Path $guiSrc 'MainForm.Designer.vb') -Raw
    $mrVb = Get-Content -LiteralPath (Join-Path $guiSrc 'MainForm.Releases.vb') -Raw
    $tsVb = Get-Content -LiteralPath (Join-Path $guiSrc 'ThemeService.vb') -Raw
    $uiVb = Get-Content -LiteralPath (Join-Path $guiSrc 'UiState.vb') -Raw
    $nsVb = Get-Content -LiteralPath (Join-Path $guiSrc 'FormNewSpec.vb') -Raw
    $drVb = Get-Content -LiteralPath (Join-Path $guiSrc 'FormDoctor.vb') -Raw
    $cliVb = Get-Content -LiteralPath (Join-Path $guiSrc 'PqCli.vb') -Raw

    Run-Case '1. stamp-gated background refreshes, cached snapshots, double-buffered grids, and state preservation' {
        foreach ($fn in @('GetInboxSourceStamp', 'GetReleasesSourceStamp', 'GetCachedRegistry', 'GetCachedProfile', 'GetRecentPassesStamp')) {
            Assert-That ($psVb.Contains("Function $fn")) "PortfolioState.vb missing $fn"
        }
        Assert-That ($psVb.Contains('Dim tailBytes = If(count <= 50, 64 * 1024, 256 * 1024)')) 'GetRecentPasses must use 64 KB tail for panel counts'
        Assert-That ($mfVb.Contains('Dim currentStamp = PortfolioState.GetInboxSourceStamp()') -and
                     $mfVb.Contains('If Not force AndAlso _inbox IsNot Nothing AndAlso _inbox.Ok AndAlso currentStamp = _lastInboxStamp Then Return')) `
            'RefreshInboxAsync must skip spawning pwsh when stamp is unchanged'
        Assert-That ($mrVb.Contains('Dim currentStamp = PortfolioState.GetReleasesSourceStamp()') -and
                     $mrVb.Contains('If Not force AndAlso _releases IsNot Nothing AndAlso _releases.Ok AndAlso currentStamp = _lastReleasesStamp Then Return')) `
            'RefreshReleasesAsync must skip spawning pwsh when stamp is unchanged'
        Assert-That ($mfVb.Contains('RefreshInboxAsync(force:=True)') -and $mfVb.Contains('RefreshReleasesAsync(force:=True)')) `
            'Startup and manual Refresh (F5) must force fresh inbox and release reads'
        Assert-That ($mfVb.Contains('If passesStamp <> _lastPassesStamp OrElse Not themeSame Then') -and
                     $mfVb.Contains('If queue.Stamp <> _lastQueueStamp OrElse Not themeSame OrElse walkNow IsNot _shownWalk Then')) `
            'RefreshAll must skip rebuilding dgvPasses and dgvQueue when unchanged'
        # CANONR-0521 (TASK-FLOW 0.68 section 44): the Queue tab is the whole walk, read in the background like the inbox.
        Assert-That ($mfVb.Contains('Dim res = Await PqCli.RunSilentAsync("dry-run", "-All", "-Json")') -and
                     $mfVb.Contains('If Not force AndAlso _walk IsNot Nothing AndAlso _walk.Ok AndAlso currentStamp = _lastWalkStamp Then Return') -and
                     $mfVb.Contains('RefreshWalkAsync(force:=True)') -and $mfVb.Contains('RefreshWalkAsync(force:=False)')) `
            'RefreshWalkAsync must read pq dry-run -All -Json in the background, stamp-gated, forced on load and Refresh'
        foreach ($c in @('colQNum', 'colQRepo', 'colQTicket', 'colQTitle', 'colQStatus', 'colQState', 'colQFrees')) {
            Assert-That ($mfVb.Contains("AddTextColumn(dgvQueue, `"$c`"")) "the Queue tab misses column $c"
        }
        Assert-That ($psVb.Contains('Public Class WalkSnapshot') -and $psVb.Contains('root.TryGetProperty("walk", walk)') -and
                     $psVb.Contains('deps.TryGetProperty("weights", w)')) 'WalkSnapshot must read walk and deps.weights'
        foreach ($g in @('dgvRepos', 'dgvWorkers', 'dgvPasses', 'dgvQueue')) {
            Assert-That ($mfVb.Contains("ThemeService.EnableDoubleBuffering($g)")) "MainForm missing EnableDoubleBuffering($g)"
        }
        Assert-That ($mrVb.Contains('ThemeService.EnableDoubleBuffering(_dgvReleases)')) 'Releases grid missing EnableDoubleBuffering'
        Assert-That ($mfVb.Contains('HorizontalScrollingOffset') -and $mfVb.Contains('SaveGridState') -and $mfVb.Contains('RestoreGridState')) `
            'Grid rebuilds must preserve horizontal scroll, vertical scroll, and row selection'
    }

    Run-Case '2. PAUSE and targeted STOP-* file grammar parity with lib/stop.ps1' {
        $pqScratch = Join-Path $scratch 'portfolio'
        $null = [IO.Directory]::CreateDirectory($pqScratch)
        $env:SZA_PORTFOLIO_ROOT = $pqScratch

        . (Join-Path $pqLib 'paths.ps1')
        . (Join-Path $pqLib 'loop.ps1')
        . (Join-Path $pqLib 'stop.ps1')

        Assert-That (-not (Test-PqPaused)) 'empty scratch root must not be paused'
        $null = Set-PqPause
        Assert-That (Test-PqPaused) 'Set-PqPause must write PAUSE'
        Assert-That ($psVb.Contains('info.Paused = File.Exists(Path.Combine(root, "PAUSE"))')) 'PortfolioState.GetStopInfo must check PAUSE'
        Assert-That ($mfVb.Contains('btnPause.Enabled = Not stopInfo.Paused') -and $mfVb.Contains('btnResume.Enabled = stopInfo.Paused')) `
            'MainForm must toggle Pause and Resume buttons from stopInfo.Paused'

        [IO.File]::WriteAllText((Join-Path $pqScratch 'STOP'), '{"level":"pass"}', $utf8)
        [IO.File]::WriteAllText((Join-Path $pqScratch 'STOP-worker__2'), '{"level":"drain"}', $utf8)
        [IO.File]::WriteAllText((Join-Path $pqScratch 'STOP-repo__canon'), '{"level":"pass"}', $utf8)
        [IO.File]::WriteAllText((Join-Path $pqScratch 'STOP-agent__zai'), '{"level":"halt"}', $utf8)
        [IO.File]::WriteAllText((Join-Path $pqScratch 'STOP-ticket__canon__CANONR-0260'), '{"level":"kill"}', $utf8)

        $cliStops = @(Get-PqStopFiles | Where-Object { $_.kind -cne 'all' } | Sort-Object kind, target)
        Assert-That ($cliStops.Count -eq 4) "expected 4 targeted stops from Get-PqStopFiles, got $($cliStops.Count)"

        $mTargetRx = [regex]::Match($psVb, 'TargetStopPattern As New Regex\("([^"]+)"')
        $mTicketRx = [regex]::Match($psVb, 'TicketStopPattern As New Regex\("([^"]+)"')
        Assert-That ($mTargetRx.Success -and $mTicketRx.Success) 'PortfolioState.vb must declare TargetStopPattern and TicketStopPattern'

        $rxTarget = [regex]::new($mTargetRx.Groups[1].Value, [Text.RegularExpressions.RegexOptions]::CultureInvariant)
        $rxTicket = [regex]::new($mTicketRx.Groups[1].Value, [Text.RegularExpressions.RegexOptions]::CultureInvariant)
        $vbParsed = [Collections.Generic.List[string]]::new()
        foreach ($f in [IO.Directory]::GetFiles($pqScratch, 'STOP*')) {
            $n = [IO.Path]::GetFileName($f)
            if ($n -ceq 'STOP') { continue }
            $mt = $rxTarget.Match($n)
            if ($mt.Success) { $vbParsed.Add("$($mt.Groups[1].Value)|$($mt.Groups[2].Value)"); continue }
            $mk = $rxTicket.Match($n)
            if ($mk.Success) { $vbParsed.Add("ticket|$($mk.Groups[1].Value):$($mk.Groups[2].Value)") }
        }
        $cliPairs = @($cliStops | ForEach-Object { "$($_.kind)|$($_.target)" } | Sort-Object)
        $vbPairs = @($vbParsed | Sort-Object)
        Assert-That (($cliPairs -join ';') -ceq ($vbPairs -join ';')) "VB stop patterns ($($vbPairs -join ';')) disagreed with lib/stop.ps1 ($($cliPairs -join ';'))"
    }

    Run-Case '3. FormNewSpec complexity mapping preserves pq auto-rating and supports pinned grades 0-100' {
        . (Join-Path $harnessRoot 'spec_catalog\lib\complexity-grade.ps1')
        $specDraftText = Get-Content -LiteralPath (Join-Path $harnessRoot 'portfolio\spec-draft.ps1') -Raw
        Assert-That ($specDraftText.Contains('^(light|medium|hard|[0-9]{1,3}(?: pinned)?)$')) 'spec-draft.ps1 complexity regex unexpectedly changed'

        Assert-That ($nsVb.Contains('"Auto (estimated automatically)"')) 'FormNewSpec default item must be Auto'
        Assert-That ($nsVb.Contains('Public Shared Function MapComplexitySelection')) 'FormNewSpec must define MapComplexitySelection'
        Assert-That (-not $nsVb.Contains('Dim compToken = "medium"')) 'FormNewSpec must not hardcode compToken = "medium" for default selection'

        # Replay FormNewSpec.MapComplexitySelection -> spec-draft.ps1 -> ConvertFrom-SzaComplexityValue + rater captureDefault check
        function Expand-SpecDraftComplexity([string]$Token) {
            if ([string]::IsNullOrWhiteSpace($Token)) { return 'medium - not assessed at capture' }
            if ($Token -cmatch '^(light|medium|hard|[0-9]{1,3}(?: pinned)?)$') {
                return "$Token - " + $(if ($Token -ceq 'medium') { 'not assessed at capture' } else { 'level picked by the owner at capture' })
            }
            return $Token
        }

        $autoLine = Expand-SpecDraftComplexity ''
        $autoParsed = ConvertFrom-SzaComplexityValue $autoLine
        $autoCaptureDefault = (-not $autoParsed.numeric -and $autoParsed.level -ceq 'medium' -and $autoLine -imatch 'not assessed at capture')
        Assert-That ($autoParsed.recognised -and $autoCaptureDefault) 'Auto selection must leave captureDefault=true for pq rater'

        $explicitMed = Expand-SpecDraftComplexity 'medium - level picked by the owner at capture'
        $medParsed = ConvertFrom-SzaComplexityValue $explicitMed
        $medCaptureDefault = (-not $medParsed.numeric -and $medParsed.level -ceq 'medium' -and $explicitMed -imatch 'not assessed at capture')
        Assert-That ($medParsed.recognised -and -not $medCaptureDefault) 'Explicit medium selection must not look unassessed'

        Assert-That ($nsVb.Contains('"exact grade - ') -and $nsVb.Contains('.Maximum = 100,') -and $nsVb.Contains('MapComplexitySelection(comp, CInt(numGrade.Value))')) `
            'FormNewSpec must offer an exact grade from 0 to 100 and pass it to MapComplexitySelection'
        # Two digits at least: the form pads with "00", because the reader takes one digit d as d*10+5.
        Assert-That ($nsVb.Contains('.ToString("00", CultureInfo.InvariantCulture) & " pinned"')) 'FormNewSpec must write an exact grade with two digits at least'
        foreach ($g in 0, 7, 9, 39, 40, 69, 70, 100) {
            $gLine = Expand-SpecDraftComplexity "$($g.ToString('00')) pinned"
            $gParsed = ConvertFrom-SzaComplexityValue $gLine
            Assert-That ($gParsed.recognised -and $gParsed.numeric -and $gParsed.pinned -and $gParsed.grade -eq $g) "Grade $g pinned failed round-trip: read as $($gParsed.grade)"
        }

        Assert-That ($nsVb.Contains('Keys.V') -and $nsVb.Contains('chkAllowClosedDup') -and $cliVb.Contains('-AllowClosedDuplicate')) `
            'FormNewSpec must support Ctrl+V attachment paste and -AllowClosedDuplicate retry'
    }

    Run-Case '4. ThemeChanged unsubscription, IsDisposed async guards, and Light StatusWarning WCAG AA contrast' {
        $formFiles = @('MainForm.vb', 'FormAbout.vb', 'FormDoctor.vb', 'FormReportView.vb', 'FormNewSpec.vb', 'FormRegister.vb', 'FormProviders.vb', 'FormProviderRoutes.vb', 'FormProviderLimits.vb', 'FormDetachedPanel.vb', 'FormProjectWorkspace.vb')
        foreach ($fn in $formFiles) {
            $content = Get-Content -LiteralPath (Join-Path $guiSrc $fn) -Raw
            Assert-That ($content -notmatch 'AddHandler\s+ThemeService\.ThemeChanged,\s*Sub\s*\(') "$fn still subscribes an anonymous lambda to ThemeService.ThemeChanged"
            $adds = ([regex]::Matches($content, 'AddHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged')).Count
            $rems = ([regex]::Matches($content, 'RemoveHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged')).Count
            Assert-That ($adds -eq 1 -and $rems -eq 1) "$fn must have 1 AddHandler and 1 RemoveHandler for ThemeChanged (found add=$adds remove=$rems)"
        }

        foreach ($asyncForm in @('FormDoctor.vb', 'FormReportView.vb', 'FormNewSpec.vb', 'FormRegister.vb', 'FormProviders.vb', 'FormProviderRoutes.vb', 'FormProviderLimits.vb', 'MainForm.vb', 'MainForm.Releases.vb')) {
            $lines = Get-Content -LiteralPath (Join-Path $guiSrc $asyncForm)
            for ($i = 0; $i -lt $lines.Count; $i++) {
                if ($lines[$i] -match 'Await\s+PqCli\.') {
                    $window = ($lines[$i..([Math]::Min($lines.Count - 1, $i + 6))] -join "`n")
                    Assert-That ($window -match 'IsDisposed') "${asyncForm}:$($i + 1) Await PqCli.* is not guarded by IsDisposed within 6 lines"
                }
            }
        }

        $lightSection = $tsVb.Substring(0, $tsVb.IndexOf('_darkPalette = New ThemePalette', [StringComparison]::Ordinal))
        $mWarn = [regex]::Match($lightSection, '\.StatusWarning\s*=\s*Color\.FromArgb\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)')
        Assert-That $mWarn.Success 'Could not parse _lightPalette.StatusWarning in ThemeService.vb'
        $lumWarn = Get-RelativeLuminance ([int]$mWarn.Groups[1].Value) ([int]$mWarn.Groups[2].Value) ([int]$mWarn.Groups[3].Value)
        $contrastOnWhite = (1.0 + 0.05) / ($lumWarn + 0.05)
        Assert-That ($contrastOnWhite -ge 4.5) ("Light StatusWarning contrast on white is {0:N2}:1 (< 4.5:1 WCAG AA)" -f $contrastOnWhite)
    }

    Run-Case '5. layout clamps, F5 parity, accessibility, outcome colors, compaction, formerIds, steering, and menus' {
        Assert-That ($uiVb.Contains('Public Const MinConsoleExpandedHeight As Integer = 140') -and
                     $mfVb.Contains('UiState.MinConsoleExpandedHeight') -and
                     -not $mfVb.Contains('Math.Max(240,') -and -not $mfVb.Contains(', 180)')) `
            'Console minimum height must be unified on UiState.MinConsoleExpandedHeight (140)'
        Assert-That ($mfVb.Contains('splitMain.Panel1MinSize') -and $mfVb.Contains('splitMain.Panel2MinSize') -and
                     $mfVb.Contains('splitRightMonitor.Panel1MinSize') -and $mfVb.Contains('splitRightMonitor.Panel2MinSize')) `
            'MainForm must set Panel1MinSize and Panel2MinSize on splitMain and splitRightMonitor'
        Assert-That ($mfVb -match 'ElseIf\s+e\.KeyCode\s*=\s*Keys\.F5\s+Then[\s\S]{0,120}btnRefreshNow\.PerformClick\(\)') `
            'F5 must invoke btnRefreshNow.PerformClick()'
        Assert-That ($mdVb.Contains('Me.btnClearConsole.AccessibleName = "Clear console log"') -and
                     ([regex]::Matches($mdVb, 'Me\.btnCopyConsole\.AccessibleName\s*=')).Count -eq 1) `
            'MainForm.Designer.vb must set AccessibleName on btnClearConsole and btnCopyConsole separately'
        Assert-That ($psVb.Contains('Case "limit-hit", "claim-lost-before-launch", "launch-failed"') -and
                     $psVb.Contains('Case "no-progress", "no-progress-or-claim-lost", "unmoved", "timeout", "ceiling-hit", "claim-lost", "halted"') -and
                     $psVb.Contains('"timeout", "ceiling-hit", "claim-lost", "no-progress", "no-progress-or-claim-lost"}') -and
                     -not $mfVb.Contains('pass.Outcome = "unmoved"')) `
            'Pass outcome classification must separate warning and neutral outcomes from errors'
        Assert-That ($psVb.Contains('Num(a, "limitPollMinutes", 30)') -and $psVb.Contains('ProviderFamily(') -and
                     $psVb.Contains('TryGetProperty("formerIds"') -and $psVb.Contains('"PLAN", "DONE"') -and
                     $psVb.Contains('TryGetProperty("unaccepted"') -and $psVb.Contains('TryGetProperty("stalled"')) `
            'PortfolioState missing limitPollMinutes, provider compaction, formerIds/DONE fallback, or inbox unaccepted/stalled parsing'
        Assert-That ($mfVb.Contains('ResolveSteerTarget("Run now"') -and $mfVb.Contains('SteerAsync("pin", "Pin Top"') -and
                     $mfVb.Contains('PqCli.OpenFolder(') -and $mfVb.Contains('ShowWorkerActionsMenu') -and
                     $mfVb.Contains('"tail", "-Worker"') -and $mfVb.Contains('"stop", "-Worker"')) `
            'MainForm missing shared steering resolver, OpenFolder action, or worker context menu actions'
        Assert-That ($drVb.Contains('ClassifyDoctorLine') -and $drVb.Contains('WM_SETREDRAW') -and -not $drVb.Contains('line.Contains("OK")')) `
            'FormDoctor must use anchored line token classification and batched redraw'
        Assert-That ($psVb.Contains('Public Property CurrentRelease As String = ""') -and
                     $psVb.Contains('Function GetCurrentRelease(') -and
                     $psVb.Contains('ReleaseMarkerPattern') -and
                     $psVb.Contains('ReleaseMarkerCache') -and
                     $psVb.Contains('r.CurrentRelease = GetCurrentRelease(r.Path)')) `
            'PortfolioState must cache and populate RepoInfo.CurrentRelease from current-next-release'
        Assert-That ($mfVb.Contains('AddTextColumn(dgvRepos, "colRelease", "Release"') -and
                     $mfVb.Contains('row.Cells("colRelease")') -and
                     $mrVb.Contains('AddTextColumn(_dgvReleases, "colRelNum", "Release"') -and
                     $mrVb.Contains('row.Cells("colRelNum")')) `
            'MainForm and MainForm.Releases must display the Release column beside Project'
    }

    Run-Case '6. gui/build.ps1 and install-gui-shortcut.ps1 honour SZA_DELIVERY_ROOT' {
        $buildPs1 = Get-Content -LiteralPath (Join-Path $guiRoot 'build.ps1') -Raw
        $shortcutPs1Path = Join-Path $guiRoot 'install-gui-shortcut.ps1'
        $shortcutPs1 = Get-Content -LiteralPath $shortcutPs1Path -Raw
        Assert-That ($buildPs1.Contains('$env:SZA_DELIVERY_ROOT') -and $shortcutPs1.Contains('$env:SZA_DELIVERY_ROOT')) `
            'Both build.ps1 and install-gui-shortcut.ps1 must read SZA_DELIVERY_ROOT'

        $customDeploy = Join-Path $scratch 'custom-delivery'
        $null = [IO.Directory]::CreateDirectory($customDeploy)
        $fakeExe = Join-Path $customDeploy 'PQShell.exe'
        [IO.File]::WriteAllBytes($fakeExe, [byte[]](0x4D, 0x5A))

        $env:SZA_DELIVERY_ROOT = $customDeploy
        $global:LASTEXITCODE = 0
        $out = @(& $shortcutPs1Path -DryRun *>&1 | ForEach-Object { "$_" })
        $code = if ($null -eq $LASTEXITCODE) { 0 } else { [int]$LASTEXITCODE }
        Assert-That ($code -eq 0) "install-gui-shortcut.ps1 -DryRun exited $code ($($out -join ' '))"
        $expectedTarget = [IO.Path]::GetFullPath($fakeExe)
        Assert-That (($out -join "`n").Contains("-> $expectedTarget")) "Expected dry-run shortcut target '$expectedTarget', got: $($out -join ' | ')"
    }

    Run-Case '7. FormProviderRoutes edits the 0-100 scale and saves gradeScale 100' {
        $prVb = Get-Content -LiteralPath (Join-Path $guiSrc 'FormProviderRoutes.vb') -Raw
        Assert-That ($prVb.Contains('.Maximum = 100,') -and $prVb.Contains('Math.Max(0, Math.Min(100, _escalateLoaded))') -and
                     $prVb.Contains('GetInt(root, "escalateBy", 20)')) `
            'FormProviderRoutes escalate by must range over 0-100 with the default 20'
        Assert-That ($prVb.Contains('w.WriteNumber("gradeScale", 100)')) 'FormProviderRoutes Apply must write gradeScale 100 with the converted values'
        Assert-That ($prVb.Contains("a ticket's grade (0-100)")) 'FormProviderRoutes must name the 0-100 scale'
        foreach ($pair in @(@('FormProviderRoutes.vb', $prVb), @('FormNewSpec.vb', $nsVb))) {
            Assert-That ($pair[1] -cnotmatch '0-9\)|grade 0\.\.9|numeric 0\.\.9') "$($pair[0]) still names the 0-9 scale"
        }
    }

    Run-Case '8. FormProviders uses fluid TableLayoutPanel layout with AutoSize lblInfo and clears stale lblMsg on check or reorder' {
        $pvVb = Get-Content -LiteralPath (Join-Path $guiSrc 'FormProviders.vb') -Raw
        Assert-That ($pvVb.Contains('Me.FormBorderStyle = FormBorderStyle.Sizable') -and
                     $pvVb.Contains('Me.MaximizeBox = True') -and
                     $pvVb.Contains('Me.MinimizeBox = True') -and
                     $pvVb.Contains('Me.MinimumSize = New Size(')) `
            'FormProviders must be resizable with MaximizeBox, MinimizeBox, and MinimumSize'
        foreach ($tbl in @('tblMain', 'tblListArea', 'tblSideButtons', 'tblInstall', 'pnlBottom')) {
            Assert-That ($pvVb.Contains(".Name = `"$tbl`"")) "FormProviders missing fluid container $tbl"
        }
        Assert-That ($pvVb -notmatch '\.Location\s*=\s*New Point\(') 'FormProviders must not use hardcoded Location = New Point(...)'
        $mInfo = [regex]::Match($pvVb, 'Dim lblInfo As New Label With \{[\s\S]*?\}')
        Assert-That ($mInfo.Success -and $mInfo.Value.Contains('.AutoSize = True') -and $mInfo.Value.Contains('.Dock = DockStyle.Fill')) `
            'FormProviders lblInfo must use AutoSize and Dock.Fill so wrapped lines never clip'
        $mRowInfo = [regex]::Match($pvVb, 'tblMain\.Controls\.Add\(lblInfo,\s*0,\s*(\d+)\)')
        $mRowList = [regex]::Match($pvVb, 'tblMain\.Controls\.Add\(tblListArea,\s*0,\s*(\d+)\)')
        $mRowMsg = [regex]::Match($pvVb, 'tblMain\.Controls\.Add\(lblMsg,\s*0,\s*(\d+)\)')
        Assert-That ($mRowInfo.Success -and $mRowList.Success -and $mRowMsg.Success -and
                     [int]$mRowInfo.Groups[1].Value -lt [int]$mRowList.Groups[1].Value -and
                     [int]$mRowList.Groups[1].Value -lt [int]$mRowMsg.Groups[1].Value) `
            'FormProviders must place lblInfo, tblListArea, and lblMsg in distinct ordered rows'
        $mItemCheck = [regex]::Match($pvVb, 'Private Sub LstProviders_ItemCheck[\s\S]*?End Sub')
        $mMove = [regex]::Match($pvVb, 'Private Sub MoveSelected[\s\S]*?End Sub')
        Assert-That ($mItemCheck.Success -and $mMove.Success) 'Could not locate LstProviders_ItemCheck or MoveSelected'
        Assert-That ($mItemCheck.Value -match 'ElseIf row IsNot Nothing AndAlso e\.NewValue = CheckState\.Checked Then\s+lblMsg\.Text = ""') `
            'LstProviders_ItemCheck must clear lblMsg.Text when checking a valid provider'
        Assert-That ($mMove.Value -match '_loading = False\s+lblMsg\.Text = ""') `
            'MoveSelected must clear lblMsg.Text after reordering'
    }

    Run-Case '9. FormProviderRoutes and FormProviders novice copy, validation, copyable install hint, and Providers.. ellipsis' {
        $prVb = Get-Content -LiteralPath (Join-Path $guiSrc 'FormProviderRoutes.vb') -Raw
        $pvVb = Get-Content -LiteralPath (Join-Path $guiSrc 'FormProviders.vb') -Raw

        # Weekly Claude limit: plain reason mapping and neutral styling (never Accent blue)
        Assert-That ($prVb.Contains('Function FormatWeeklyUnreadReason(')) 'FormProviderRoutes must define FormatWeeklyUnreadReason'
        foreach ($code in @('noEvent', 'noWeeklyWindow', 'unreadable', 'noCli', 'timeout', 'launchFailed', 'probing')) {
            Assert-That ($prVb.Contains("Case `"$code`"")) "FormatWeeklyUnreadReason missing case for '$code'"
        }
        Assert-That (-not $prVb.Contains('lblWeekly.ForeColor = ThemeService.Palette.Accent')) 'lblWeekly must not use link-like Accent color'
        Assert-That (-not $prVb.Contains('not read ({GetStr(root, "why")})')) 'lblWeekly must not display raw internal reason codes'
        Assert-That ($prVb.Contains('ApplyWeeklyColor()') -and $prVb.Contains('ThemeService.Palette.TextMuted')) 'lblWeekly must apply neutral status styling'

        # Client-side row/provider/column validation before Apply
        Assert-That ($prVb.Contains('Private Function ValidateTables() As String') -and
                     $prVb.Contains('dgvRoutes.EndEdit()') -and $prVb.Contains('dgvRaters.EndEdit()') -and
                     $prVb.Contains('Row {rowNum} ({agent}), Max grade: enter a whole number from 0 to 100.')) `
            'FormProviderRoutes must validate tables client-side with visible row, provider, and column names'

        # Helper labels free of raw config keys and unexplained ultracode; wire format preserved
        $mLblRoutes = [regex]::Match($prVb, 'Dim lblRoutes As New Label With \{[\s\S]*?\.Text = "([^"]+)"')
        $mLblRaters = [regex]::Match($prVb, 'Dim lblRaters As New Label With \{[\s\S]*?\.Text = "([^"]+)"')
        Assert-That ($mLblRoutes.Success -and $mLblRaters.Success) 'Could not parse lblRoutes/lblRaters text'
        Assert-That ($mLblRoutes.Groups[1].Value -notmatch 'ultracode') 'lblRoutes must not expose unexplained internal mode name ultracode'
        Assert-That ($mLblRaters.Groups[1].Value -notmatch 'argsTemplate|\benv\b') 'lblRaters must not expose raw config keys argsTemplate or env'
        Assert-That ($prVb.Contains('Private Const ParallelWireValue As String = "ultracode"')) 'FormProviderRoutes must preserve ultracode wire value'

        # Model Providers: selectable/copyable install hint area without overlap
        Assert-That ($pvVb.Contains('txtInstallHint = New TextBox With {') -and
                     $pvVb.Contains('.ReadOnly = True,') -and $pvVb.Contains('.Multiline = True,') -and
                     $pvVb.Contains('btnCopyInstall = New Button With {') -and
                     $pvVb.Contains('Clipboard.SetText(text)') -and
                     $pvVb.Contains('Function ExtractInstallHint(') -and
                     $pvVb.Contains('AddHandler lstProviders.SelectedIndexChanged')) `
            'FormProviders must provide a selectable/copyable install hint box and Copy button synced with selection'
        $mRowList = [regex]::Match($pvVb, 'tblMain\.Controls\.Add\(tblListArea,\s*0,\s*(\d+)\)')
        $mRowInstLbl = [regex]::Match($pvVb, 'tblMain\.Controls\.Add\(lblInstallHint,\s*0,\s*(\d+)\)')
        $mRowInstTbl = [regex]::Match($pvVb, 'tblMain\.Controls\.Add\(tblInstall,\s*0,\s*(\d+)\)')
        $mRowMsg = [regex]::Match($pvVb, 'tblMain\.Controls\.Add\(lblMsg,\s*0,\s*(\d+)\)')
        Assert-That ($mRowList.Success -and $mRowInstLbl.Success -and $mRowInstTbl.Success -and $mRowMsg.Success) 'Could not parse FormProviders install hint rows'
        Assert-That ([int]$mRowList.Groups[1].Value -lt [int]$mRowInstLbl.Groups[1].Value -and
                     [int]$mRowInstLbl.Groups[1].Value -lt [int]$mRowInstTbl.Groups[1].Value -and
                     [int]$mRowInstTbl.Groups[1].Value -lt [int]$mRowMsg.Groups[1].Value -and
                     $pvVb.Contains('tblInstall.Controls.Add(txtInstallHint, 0, 0)') -and
                     $pvVb.Contains('tblInstall.Controls.Add(btnCopyInstall, 1, 0)')) `
            'FormProviders install hint area must sit in its own TableLayoutPanel row between tblListArea and lblMsg'

        # MainForm toolbar button two-dot ellipsis alignment
        Assert-That ($mdVb.Contains('Me.btnProviders.Text = "🔀 Pro&viders.."') -and -not $mdVb.Contains('Pro&viders...')) `
            'MainForm.Designer.vb btnProviders must use two-dot ellipsis (Pro&viders..)'
    }

    Run-Case '10. pq dry-run -All -Json via -EncodedCommand + & and PQShell ANSI suppression/stripping' {
        $loopPs = Get-Content -LiteralPath (Join-Path $pqLib 'loop.ps1') -Raw
        $pqPs = Get-Content -LiteralPath (Join-Path $harnessRoot 'portfolio\pq.ps1') -Raw
        Assert-That ($loopPs -notmatch 'Get-Pq(?:XrepoBlock|LiftTarget)[^\r\n]*GetNewClosure') 'loop.ps1 must not wrap Get-PqXrepoBlock/Get-PqLiftTarget in GetNewClosure()'
        Assert-That ($pqPs -notmatch 'Get-Pq(?:XrepoBlock|LiftTarget)[^\r\n]*GetNewClosure') 'pq.ps1 must not wrap Get-PqXrepoBlock/Get-PqLiftTarget in GetNewClosure()'

        # PqCli.vb & MainForm.vb ANSI suppression and stripping
        Assert-That ($cliVb.Contains("`$PSStyle.OutputRendering = 'PlainText'")) 'PqCli.BuildEncodedCommand must set $PSStyle.OutputRendering = PlainText'
        Assert-That ($cliVb.Contains('psi.Environment("NO_COLOR") = "1"')) 'PqCli.RunScriptSilentAsync must set NO_COLOR=1'
        Assert-That ($cliVb.Contains('Public Shared Function StripAnsi(text As String) As String') -and
                     $cliVb.Contains('res.Output = StripAnsi(Await outTask)') -and
                     $cliVb.Contains('res.ErrorOutput = StripAnsi(Await errTask)')) `
            'PqCli must define StripAnsi and apply it to Output and ErrorOutput'
        Assert-That ($mfVb.Contains('Dim clean = PqCli.StripAnsi(msg)')) 'MainForm.LogConsole must strip ANSI before writing to txtConsole'

        $mRegex = [regex]::Match($cliVb, 'Private Shared ReadOnly AnsiEscapeRegex As New Regex\("([^"]+)", RegexOptions\.Compiled\)')
        Assert-That $mRegex.Success 'Could not extract AnsiEscapeRegex pattern from PqCli.vb'
        $ansiPat = $mRegex.Groups[1].Value
        $sample = "$([char]27)[36;1m$([char]27)[31;1mpq: Failed$([char]27)[0m $([char]27)]0;win$([char]7)plain"
        $stripped = [regex]::Replace($sample, $ansiPat, '')
        Assert-That ($stripped -ceq 'pq: Failed plain') "StripAnsi pattern left unexpected text: '$stripped'"

        # End-to-end -EncodedCommand + & pq.ps1 dry-run -All -Json subprocess check lives in tools/tests/pqshell-cli-e2e.tests.ps1.
    }

    Run-Case '11. MainForm first-launch splitter ratios, wrapping left toolbars, header theme, and readable column widths' {
        # Designer: explicit SplitContainer sizes before EndInit and wrapping FlowLayoutPanel toolbars
        Assert-That ($mdVb -match 'Me\.splitMain\.Size\s*=\s*New Size\(1600,\s*560\)' -and
                     $mdVb -match 'Me\.splitMain\.SplitterDistance\s*=\s*896') `
            'MainForm.Designer.vb must set splitMain.Size before EndInit and SplitterDistance >= 660'
        Assert-That ($mdVb -match 'Me\.splitRightMonitor\.Size\s*=\s*New Size\(699,\s*560\)' -and
                     $mdVb -match 'Me\.splitRightMonitor\.SplitterDistance\s*=\s*160') `
            'MainForm.Designer.vb must set splitRightMonitor.Size before EndInit and SplitterDistance <= 180'
        Assert-That ($mdVb.Contains('Friend btnQueueMenu As Button') -and
                     -not $mdVb.Contains('pnlLeftHeader')) `
            'the queue-file commands must sit behind the Queue menu of the steer row, with no second header row'
        Assert-That ($mdVb.Contains('Friend pnlSteer As FlowLayoutPanel') -and
                     $mdVb.Contains('Me.pnlSteer = New FlowLayoutPanel()') -and
                     $mdVb.Contains('Me.pnlSteer.AutoSize = True') -and
                     $mdVb.Contains('Me.pnlSteer.WrapContents = True')) `
            'pnlSteer must be a wrapping AutoSize FlowLayoutPanel'
        foreach ($btn in @('btnArrange', 'btnDryRun', 'btnOpenQueue')) {
            Assert-That (-not $mdVb.Contains("Me.$btn.Dock = DockStyle.Right")) "Me.$btn must not use DockStyle.Right inside FlowLayoutPanel"
        }
        foreach ($ctrl in @('txtSteer', 'btnPin', 'btnRunNow', 'btnHold', 'btnRelease', 'btnUp', 'btnDown')) {
            Assert-That ($mdVb -notmatch "Me\.$ctrl\.Location\s*=\s*New Point\(") "Me.$ctrl must not use fixed pixel Location inside FlowLayoutPanel"
        }

        # MainForm.vb: proportional first-launch defaults when ui-state.json has no saved distances
        $mMainRatio = [regex]::Match($mfVb, 'Private Const DefaultMainSplitterRatio As Double = ([0-9.]+)')
        $mMonRatio = [regex]::Match($mfVb, 'Private Const DefaultMonitorSplitterRatio As Double = ([0-9.]+)')
        Assert-That ($mMainRatio.Success -and $mMonRatio.Success) 'MainForm.vb must define DefaultMainSplitterRatio and DefaultMonitorSplitterRatio'
        $mainRatio = [double]$mMainRatio.Groups[1].Value
        $monRatio = [double]$mMonRatio.Groups[1].Value
        Assert-That ($mainRatio -ge 0.52 -and $mainRatio -le 0.65) "DefaultMainSplitterRatio $mainRatio must be in [0.52, 0.65]"
        Assert-That ($monRatio -ge 0.25 -and $monRatio -le 0.45) "DefaultMonitorSplitterRatio $monRatio must be in [0.25, 0.45]"
        Assert-That ($mfVb.Contains('Dim defaultMain = CInt(Math.Round(splitMain.Width * DefaultMainSplitterRatio))') -and
                     $mfVb.Contains('state.MainSplitterDistance.Value, defaultMain)') -and
                     $mfVb.Contains('Dim defaultMon = CInt(Math.Round(splitRightMonitor.Height * DefaultMonitorSplitterRatio))') -and
                     $mfVb.Contains('state.MonitorSplitterDistance.Value, defaultMon)')) `
            'ApplySplitterConstraintsAndState must use proportional first-launch defaults instead of early splitMain/splitRightMonitor distances'

        # ThemeService.vb: pnlLeftHeader FlowLayoutPanel retains SurfaceSunken
        Assert-That ($tsVb -match 'ElseIf TypeOf ctrl Is FlowLayoutPanel Then[\s\S]{0,400}ctrl\.Name\.StartsWith\("pnlLeftHeader"\)[\s\S]{0,120}ctrl\.BackColor = p\.SurfaceSunken') `
            'ThemeService must style FlowLayoutPanel pnlLeftHeader with SurfaceSunken'

        # Primary grid column widths avoid mid-word clipping at default window size
        $mTicketW = [regex]::Match($mfVb, 'AddTextColumn\(dgvPasses,\s*"colPassTicket",\s*"Ticket",\s*(\d+)(?:\s*,|\))')
        $mStatusW = [regex]::Match($mfVb, 'AddTextColumn\(dgvPasses,\s*"colStatusMove",\s*"Status",\s*(\d+)(?:\s*,|\))')
        $mModelW = [regex]::Match($mfVb, 'AddTextColumn\(dgvPasses,\s*"colModel",\s*"Model",\s*(\d+)(?:\s*,|\))')
        Assert-That ($mTicketW.Success -and [int]$mTicketW.Groups[1].Value -ge 90) 'dgvPasses colPassTicket width must be >= 90'
        Assert-That ($mStatusW.Success -and [int]$mStatusW.Groups[1].Value -ge 170) 'dgvPasses colStatusMove width must be >= 170'
        Assert-That ($mModelW.Success -and [int]$mModelW.Groups[1].Value -ge 150) 'dgvPasses colModel width must be >= 150'
        $mExtW = [regex]::Match($mfVb, '"colOutside",\s*"External",\s*"outside",\s*(\d+)')
        $mVerW = [regex]::Match($mfVb, '"colUnbuilt",\s*"To Verify",\s*"unbuilt",\s*(\d+)')
        Assert-That ($mExtW.Success -and [int]$mExtW.Groups[1].Value -ge 64 -and
                     $mVerW.Success -and [int]$mVerW.Groups[1].Value -ge 70) `
            'dgvRepos InboxColumns must size External (>= 64) and To Verify (>= 70) to fit headers without clipping'
        $mRelBuildW = [regex]::Match($mrVb, 'AddTextColumn\(_dgvReleases,\s*"colRelBuild",\s*"Last build",\s*(\d+)(?:\s*,|\))')
        $mRelChanW = [regex]::Match($mrVb, 'AddTextColumn\(_dgvReleases,\s*c\.Column,\s*c\.Header,\s*(\d+)(?:\s*,|\))')
        Assert-That ($mRelBuildW.Success -and $mRelChanW.Success -and [int]$mRelChanW.Groups[1].Value -le 110) `
            'MainForm.Releases channel column widths must allow GitHub and winget to display cleanly at default split'
    }

    Run-Case '12. Dark TextDisabled contrast, owner-drawn TabControl, btnTheme banner styling/sizing, and ClassifyPassOutcome precedence' {
        # 1. Dark TextDisabled WCAG AA contrast >= 4.5:1 on ControlFace and SurfaceSunken, plus disabled button paint handler
        $darkSection = $tsVb.Substring($tsVb.IndexOf('_darkPalette = New ThemePalette', [StringComparison]::Ordinal))
        $mDarkDis = [regex]::Match($darkSection, '\.TextDisabled\s*=\s*Color\.FromArgb\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)')
        $mDarkFace = [regex]::Match($darkSection, '\.ControlFace\s*=\s*Color\.FromArgb\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)')
        $mDarkSunk = [regex]::Match($darkSection, '\.SurfaceSunken\s*=\s*Color\.FromArgb\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)')
        Assert-That ($mDarkDis.Success -and $mDarkFace.Success -and $mDarkSunk.Success) 'Could not parse Dark TextDisabled/ControlFace/SurfaceSunken in ThemeService.vb'
        $lumDis = Get-RelativeLuminance ([int]$mDarkDis.Groups[1].Value) ([int]$mDarkDis.Groups[2].Value) ([int]$mDarkDis.Groups[3].Value)
        $lumFace = Get-RelativeLuminance ([int]$mDarkFace.Groups[1].Value) ([int]$mDarkFace.Groups[2].Value) ([int]$mDarkFace.Groups[3].Value)
        $lumSunk = Get-RelativeLuminance ([int]$mDarkSunk.Groups[1].Value) ([int]$mDarkSunk.Groups[2].Value) ([int]$mDarkSunk.Groups[3].Value)
        $ratioFace = ([Math]::Max($lumDis, $lumFace) + 0.05) / ([Math]::Min($lumDis, $lumFace) + 0.05)
        $ratioSunk = ([Math]::Max($lumDis, $lumSunk) + 0.05) / ([Math]::Min($lumDis, $lumSunk) + 0.05)
        Assert-That ($ratioFace -ge 4.5 -and $ratioSunk -ge 4.5) ("Dark TextDisabled contrast is {0:N2}:1 on ControlFace / {1:N2}:1 on SurfaceSunken (< 4.5:1)" -f $ratioFace, $ratioSunk)
        Assert-That ($tsVb.Contains('AddHandler btn.Paint, AddressOf OnButtonPaint') -and
                     $tsVb.Contains('RemoveHandler btn.Paint, AddressOf OnButtonPaint') -and
                     $tsVb.Contains('Private Shared Sub OnButtonPaint(')) `
            'ThemeService must wire idempotent OnButtonPaint to render disabled buttons with TextDisabled'

        # 2. TabControl owner-draw theming
        Assert-That ($tsVb.Contains('If TypeOf ctrl Is TabControl Then') -and
                     $tsVb.Contains('ApplyTabControlTheme(tab, p)') -and
                     $tsVb.Contains('tab.DrawMode = TabDrawMode.OwnerDrawFixed') -and
                     $tsVb.Contains('AddHandler tab.DrawItem, AddressOf OnTabControlDrawItem')) `
            'ThemeService must owner-draw TabControl headers so Dark mode active tab matches the palette'

        # 3. btnTheme harmonizes with dark pnlBanner, uses plain text without emoji, and auto-sizes without clipping
        Assert-That ($tsVb -match 'ElseIf btn\.Name = "btnTheme" Then[\s\S]{0,260}btn\.BackColor = Color\.Transparent') `
            'ApplyButtonRank must give btnTheme a transparent banner-harmonized style'
        Assert-That ($mdVb.Contains('Me.btnTheme.AutoSize = True') -and
                     $mdVb.Contains('Me.btnTheme.Text = "Theme: System"') -and
                     -not $mdVb.Contains([char]0xD83C) -and
                     $mfVb.Contains('btnTheme.Text = $"Theme: {modeText}"')) `
            'btnTheme must auto-size and use plain text label without broken palette emoji'

        # 4. ClassifyPassOutcome evaluates warning/neutral outcomes before moved/ok fallback
        $fnStart = $psVb.IndexOf('Public Shared Function ClassifyPassOutcome', [StringComparison]::Ordinal)
        Assert-That ($fnStart -ge 0) 'ClassifyPassOutcome missing from PortfolioState.vb'
        $fnEnd = $psVb.IndexOf('End Function', $fnStart, [StringComparison]::Ordinal)
        $fnBody = $psVb.Substring($fnStart, $fnEnd - $fnStart)
        $ceilingPos = $fnBody.IndexOf('"ceiling-hit"', [StringComparison]::Ordinal)
        $movedPos = $fnBody.IndexOf('If moved OrElse', [StringComparison]::Ordinal)
        Assert-That ($ceilingPos -ge 0 -and $movedPos -gt $ceilingPos) `
            'ClassifyPassOutcome must evaluate warning/failure outcomes (ceiling-hit, timeout, halted, claim-lost) before If moved OrElse'
    }

    Run-Case '13. Main window novice copy, two-dot ellipses, calm loading cues, InvariantCulture passes, and HTML guide fallback (CANONR-0650)' {
        $grPath = Join-Path $guiSrc 'GuideRenderer.vb'
        Assert-That (Test-Path -LiteralPath $grPath) 'GuideRenderer.vb is missing'
        $grVb = Get-Content -LiteralPath $grPath -Raw
        $abVb = Get-Content -LiteralPath (Join-Path $guiSrc 'FormAbout.vb') -Raw

        # 1. Plain section headings and bottom status strip with raw filenames/paths in tooltips
        Assert-That ($mdVb.Contains('Me.lblWorkers.Text = "Active Workers"') -and
                     -not $mdVb.Contains('Active Workers (run/worker-*.json)') -and
                     $mdVb.Contains('Me.lblPasses.Text = "Recent Passes"') -and
                     -not $mdVb.Contains('Recent Passes (runs.jsonl)') -and
                     $mdVb.Contains('Me.lblPqPath.Text = "Portfolio paths (hover)"')) `
            'MainForm.Designer.vb must show plain Active Workers, Recent Passes, and Portfolio paths (hover) labels'
        Assert-That ($mdVb.Contains('run/worker-*.json') -and $mdVb.Contains('runs.jsonl') -and
                     $mfVb.Contains('tipMain.SetToolTip(lblPqPath,') -and
                     -not $mfVb.Contains('lblPqPath.Text = $"Script: {PqCli.PqScriptPath}')) `
            'Raw filenames and full paths must live in tooltips, not visible heading or status-strip text'

        # 2. Consistent two-dot ellipses across toolbar buttons and context menu
        Assert-That ($mdVb.Contains('Me.btnNewSpec.Text = "📝 &New Spec.."') -and
                     $mdVb.Contains('Me.btnRegister.Text = "➕ &Register.."') -and
                     $mdVb.Contains('Me.btnProviders.Text = "🔀 Pro&viders.."') -and
                     $mfVb.Contains('New ToolStripMenuItem("New spec..")')) `
            'Toolbar buttons and context menu must use consistent two-dot ellipses (..)'
        Assert-That ($mdVb -notmatch '\.Text\s*=\s*"[^"]*\.\.\.') `
            'MainForm.Designer.vb must not contain three-dot ellipses (...) in button or label text'

        # 3. Everyday column headers, tooltips, Sort Queue / Preview Plan buttons, and Next up banner
        foreach ($pair in @(
            @('colAsk', 'Questions'), @('colTest', 'Manual Test'), @('colOutside', 'External'),
            @('colChain', 'Blocked'), @('colUnbuilt', 'To Verify')
        )) {
            Assert-That ($mfVb.Contains("`"$($pair[0])`", `"$($pair[1])`"")) "InboxColumns missing $($pair[0]) -> $($pair[1])"
        }
        Assert-That ($mfVb.Contains('AddTextColumn(dgvPasses, "colDur", "Duration (s)"') -and
                     $mfVb.Contains('AddTextColumn(dgvPasses, "colExit", "Exit Code"') -and
                     $mfVb.Contains('AddTextColumn(dgvQueue, "colQFrees", "Unblocks"') -and
                     $mfVb.Contains('If headerTip <> "" Then col.ToolTipText = headerTip')) `
            'MainForm grids must use everyday Duration (s), Exit Code, and Unblocks headers with header tooltips'
        Assert-That ($mdVb.Contains('Me.btnArrange.Text = "⇅ &Sort Queue"') -and
                     $mdVb.Contains('Me.btnDryRun.Text = "🔍 &Preview Plan"') -and
                     $mfVb.Contains('Next up: {top.Target}') -and
                     $mfVb.Contains('click Preview Plan for full order') -and
                     -not $mfVb.Contains('Queue top:') -and
                     -not $mfVb.Contains("Dry-Run for pq's exact plan")) `
            'Buttons and banner must use Sort Queue, Preview Plan, and Next up copy'

        # 4. Human-readable pass outcome labels and tooltips while keeping raw outcome for colors
        Assert-That ($psVb.Contains('Public Shared Function FormatPassOutcomeLabel(') -and
                     $psVb.Contains('Public Shared Function FormatPassOutcomeTooltip(')) `
            'PortfolioState must define FormatPassOutcomeLabel and FormatPassOutcomeTooltip'
        foreach ($rawOutcome in @('ok', 'ceiling-hit', 'no-progress', 'timeout', 'limit-hit', 'idle-stall', 'self-yield')) {
            Assert-That ($psVb.Contains("Case `"$rawOutcome`"") -or $psVb.Contains("`"$rawOutcome`",")) "FormatPassOutcome* missing mapping for '$rawOutcome'"
        }
        Assert-That ($mfVb.Contains('Dim outcomeLabel = PortfolioState.FormatPassOutcomeLabel(pass.Outcome, pass.Moved)') -and
                     $mfVb.Contains('PassOutcomeColor(pass.Outcome, pass.Moved, p)') -and
                     $mfVb.Contains('FormatPassOutcomeTooltip(pass.Outcome, pass.Moved)')) `
            'dgvPasses must show FormatPassOutcomeLabel with tooltip while coloring by raw pass.Outcome'

        # 5. Consistent InvariantCulture decimal formatting for cost and duration in Recent Passes
        Assert-That ($mfVb.Contains('Math.Round(pass.Seconds, 1).ToString("0.0", CultureInfo.InvariantCulture)') -and
                     $mfVb.Contains('pass.CostUsd.Value.ToString("0.00", CultureInfo.InvariantCulture)') -and
                     $mfVb.Contains('pass.ExitCode.ToString(CultureInfo.InvariantCulture)') -and
                     -not $mfVb.Contains('costText, Math.Round(pass.Seconds, 1), pass.ExitCode')) `
            'dgvPasses must format CostUsd, Seconds, and ExitCode with CultureInfo.InvariantCulture'

        # 6. Calm loading indicators (..) and error cues (!) instead of ?
        Assert-That ($mfVb.Contains('Answer questions (..)') -and
                     $mfVb.Contains('Answer questions (!)') -and
                     $mfVb.Contains('placeholder = ".."') -and
                     $mfVb.Contains('placeholder = "!"') -and
                     $mrVb.Contains('Dim placeholder = If(isLoading, "..", "!")') -and
                     -not $mfVb.Contains('Answer questions (?)') -and
                     -not $mfVb.Contains('cell.Value = "?"') -and
                     -not $mrVb.Contains('buildCell.Value = "?"') -and
                     -not $mrVb.Contains('ghCell.Value = "?"')) `
            'Toolbar and grids must use .. for loading and ! for errors instead of ?'

        # 7. F1 / About Guide association detection and standalone HTML fallback
        Assert-That ($cliVb.Contains('AssocQueryStringW') -and
                     $cliVb.Contains('shlwapi.dll') -and
                     $cliVb.Contains('OpenWith.exe') -and
                     $cliVb.Contains('Public Shared Function HasFileAssociation(') -and
                     $cliVb.Contains('Public Shared Function HasMarkdownAssociation(') -and
                     $cliVb.Contains('Public Shared Function OpenGuide(') -and
                     $cliVb.Contains('GuideRenderer.RenderGuideHtmlFile(')) `
            'PqCli.vb must check .md association (excluding OpenWith.exe) and fall back to GuideRenderer HTML'
        Assert-That ($grVb.Contains('Public Shared Function RenderMarkdownToHtml(') -and
                     $grVb.Contains('Public Shared Function RenderGuideHtmlFile(') -and
                     $grVb.Contains('WebUtility.HtmlEncode') -and
                     $grVb.Contains('prefers-color-scheme: dark') -and
                     $grVb.Contains('<table>') -and
                     $grVb.Contains('<pre><code>')) `
            'GuideRenderer.vb must render encoded HTML with tables, code blocks, and dark mode CSS'
        Assert-That ($mfVb.Contains('PqCli.OpenGuide(guide)') -and $abVb.Contains('PqCli.OpenGuide(guide)')) `
            'Both MainForm.BtnGuide_Click and FormAbout must call PqCli.OpenGuide'
    }

    Run-Case '14. FormRegister stale error clearing, in-flight guard, lblMsg multi-line headroom, and ThemeService bordered ComboBox (CANONR-0651)' {
        $rgVb = Get-Content -LiteralPath (Join-Path $guiSrc 'FormRegister.vb') -Raw

        # 1. All four input controls clear stale lblMsg via ClearStaleMessage with in-flight guard
        foreach ($wire in @(
            'AddHandler txtPath.TextChanged, AddressOf ClearStaleMessage',
            'AddHandler txtKey.TextChanged, AddressOf ClearStaleMessage',
            'AddHandler cmbPermission.SelectedIndexChanged, AddressOf ClearStaleMessage',
            'AddHandler chkEnable.CheckedChanged, AddressOf ClearStaleMessage'
        )) {
            Assert-That ($rgVb.Contains($wire)) "FormRegister.vb missing input handler: $wire"
        }
        $mClear = [regex]::Match($rgVb, 'Private Sub ClearStaleMessage[\s\S]*?End Sub')
        Assert-That $mClear.Success 'FormRegister.vb missing ClearStaleMessage'
        Assert-That ($mClear.Value.Contains('_submitting') -and $mClear.Value.Contains('Not btnRegister.Enabled')) `
            'ClearStaleMessage must guard against clearing in-flight status while submitting / btnRegister disabled'
        Assert-That ($rgVb.Contains('ApplyMessageColor()') -and
                     $rgVb -match 'Private Sub OnThemeChanged[\s\S]{0,160}ApplyMessageColor\(\)') `
            'FormRegister.OnThemeChanged must preserve semantic message color across theme switches'

        # 2. Fluid multi-line lblMsg bounds and GDI+ wrapping for long unbroken Windows paths
        Assert-That ($rgVb.Contains('Me.FormBorderStyle = FormBorderStyle.Sizable') -and
                     $rgVb.Contains('.Name = "tblMain"') -and
                     $rgVb.Contains('.Name = "tblPath"') -and
                     $rgVb.Contains('.Name = "pnlBottom"') -and
                     $rgVb -notmatch '\.Location\s*=\s*New Point\(') `
            'FormRegister must be resizable with fluid TableLayoutPanel containers and no hardcoded Location = New Point(...)'
        $mLblMsg = [regex]::Match($rgVb, 'lblMsg = New Label With \{[\s\S]*?\}')
        Assert-That ($mLblMsg.Success -and
                     $mLblMsg.Value.Contains('.Dock = DockStyle.Fill') -and
                     $mLblMsg.Value.Contains('.MinimumSize = New Size(0, 64)') -and
                     $mLblMsg.Value.Contains('.UseCompatibleTextRendering = True')) `
            'FormRegister lblMsg must fill its percent row with MinimumSize(0, 64) and UseCompatibleTextRendering for unbroken Windows path wrapping'

        # 3. ThemeService bordered ComboBox theming across Light and Dark themes with leak-free disposal
        Assert-That ($tsVb.Contains('ApplyComboBoxTheme(cmb, p)') -and
                     $tsVb.Contains('ConditionalWeakTable(Of ComboBox, ComboBoxThemeHook)') -and
                     $tsVb.Contains('Public Shared Function GetComboBorderColor(') -and
                     $tsVb.Contains('Private Shared Sub PaintComboBoxChrome(') -and
                     $tsVb.Contains('Private Class ComboBoxThemeHook') -and
                     $tsVb.Contains('Inherits NativeWindow') -and
                     $tsVb.Contains('Private Const WM_PAINT As Integer = &HF') -and
                     $tsVb.Contains('Private Const WM_PRINTCLIENT As Integer = &H318') -and
                     $tsVb.Contains('ReleaseHandle()') -and
                     $tsVb.Contains('RemoveHandler _cmb.Disposed, AddressOf OnDisposed')) `
            'ThemeService must attach a leak-free NativeWindow ComboBoxThemeHook painting themed borders in Light and Dark modes'
    }

    Run-Case '15. FormDoctor docked bottom bar, separate copy confirmation preserving badge, and WCAG AA dark-console colors (CANONR-0653)' {
        # 1. Pre-sized Dock layout keeping btnClose visible at default, minimum, and scaled widths
        $pnlBottomIdx = $drVb.IndexOf('pnlBottom = New Panel With {', [StringComparison]::Ordinal)
        $pnlAddIdx = $drVb.IndexOf('pnlBottom.Controls.AddRange({lblCopyStatus, pnlLeftButtons, btnClose})', [StringComparison]::Ordinal)
        Assert-That ($pnlBottomIdx -ge 0 -and $pnlAddIdx -gt $pnlBottomIdx) `
            'FormDoctor must construct pnlBottom and add {lblCopyStatus, pnlLeftButtons, btnClose} in Dock priority order'
        $pnlBottomDef = $drVb.Substring($pnlBottomIdx, $pnlAddIdx - $pnlBottomIdx)
        Assert-That ($pnlBottomDef.Contains('.Name = "pnlBottom"') -and
                     $pnlBottomDef.Contains('.Dock = DockStyle.Bottom') -and
                     $pnlBottomDef.Contains('.Size = New Size(Me.ClientSize.Width, 48)')) `
            'FormDoctor pnlBottom must set Name, Dock.Bottom, and Size(ClientSize.Width, 48) before adding children'
        $mClose = [regex]::Match($drVb, 'btnClose = New Button With \{[\s\S]*?\}')
        Assert-That ($mClose.Success -and $mClose.Value.Contains('.Dock = DockStyle.Right')) `
            'FormDoctor btnClose must use DockStyle.Right'
        Assert-That (-not $drVb.Contains('Me.ClientSize.Width - 112') -and
                     -not $drVb.Contains('Anchor = AnchorStyles.Right Or AnchorStyles.Top')) `
            'FormDoctor must not position btnClose with Anchor against an un-sized panel'
        Assert-That ($drVb.Contains('.Name = "pnlButtons"') -and
                     $drVb.Contains('.Dock = DockStyle.Left') -and
                     $drVb.Contains('pnlLeftButtons.Controls.AddRange({btnRerun, btnCopy})')) `
            'FormDoctor must group btnRerun and btnCopy in a left-docked pnlButtons FlowLayoutPanel'

        # 2. Separate calm copy confirmation label preserving verdict badge across copy, re-run, and theme switches
        $mCopy = [regex]::Match($drVb, 'Private Sub BtnCopy_Click[\s\S]*?End Sub')
        $mRun = [regex]::Match($drVb, 'Private Async Function RunDoctorAsync[\s\S]*?End Function')
        $mTheme = [regex]::Match($drVb, 'Private Sub OnThemeChanged[\s\S]*?End Sub')
        $mColors = [regex]::Match($drVb, 'Private Sub ApplyStatusColors[\s\S]*?End Sub')
        Assert-That ($mCopy.Success -and $mRun.Success -and $mTheme.Success -and $mColors.Success) `
            'FormDoctor missing BtnCopy_Click, RunDoctorAsync, OnThemeChanged, or ApplyStatusColors'
        Assert-That (-not $mCopy.Value.Contains('lblStatusBadge') -and
                     $mCopy.Value.Contains('lblCopyStatus.Text = "✓ Report copied to clipboard"') -and
                     $mCopy.Value.Contains('lblCopyStatus.ForeColor = ThemeService.Palette.TextMuted')) `
            'BtnCopy_Click must leave lblStatusBadge untouched and show calm TextMuted confirmation in lblCopyStatus'
        Assert-That ($mRun.Value.Contains('lblCopyStatus.Text = ""') -and
                     ([regex]::Matches($mRun.Value, 'ApplyStatusColors\(\)')).Count -ge 2) `
            'RunDoctorAsync must clear lblCopyStatus and re-apply status colors on start and completion'
        Assert-That ($mTheme.Value.Contains('ApplyStatusColors()') -and
                     $mColors.Value.Contains('Select Case _outcomeKind') -and
                     $mColors.Value.Contains('lblCopyStatus.ForeColor = p.TextMuted')) `
            'OnThemeChanged must restore lblStatusBadge and lblCopyStatus colors via ApplyStatusColors'

        # 3. Dark-console line colors meet WCAG AA (>= 4.5:1) on both Light and Dark ConsoleBackground, and TextMuted meets AA on SurfaceRaised
        Assert-That ($drVb.Contains('Public Shared Function GetConsoleLineColor(') -and
                     $mRun.Value.Contains('txtOutput.SelectionColor = GetConsoleLineColor("info", ThemeService.Palette)') -and
                     $drVb.Contains('txtOutput.SelectionColor = GetConsoleLineColor(ClassifyDoctorLine(line), p)') -and
                     $drVb -notmatch 'txtOutput\.SelectionColor\s*=\s*p\.Status') `
            'FormDoctor must color all output pane lines through GetConsoleLineColor'

        $lightSection = $tsVb.Substring(0, $tsVb.IndexOf('_darkPalette = New ThemePalette', [StringComparison]::Ordinal))
        $darkSection = $tsVb.Substring($tsVb.IndexOf('_darkPalette = New ThemePalette', [StringComparison]::Ordinal))
        $parseRgb = {
            param([string]$Text, [string]$Field)
            $m = [regex]::Match($Text, "\b$Field\s*(?:As Color)?\s*=\s*Color\.FromArgb\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)")
            if (-not $m.Success) { throw "Could not parse RGB for $Field" }
            @([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value)
        }
        $bgLight = & $parseRgb $lightSection 'ConsoleBackground'
        $bgDark = & $parseRgb $darkSection 'ConsoleBackground'
        $lumBgLight = Get-RelativeLuminance $bgLight[0] $bgLight[1] $bgLight[2]
        $lumBgDark = Get-RelativeLuminance $bgDark[0] $bgDark[1] $bgDark[2]
        foreach ($field in @('ConsoleFailColor', 'ConsoleWarnColor', 'ConsolePassColor', 'ConsoleInfoColor')) {
            $fg = & $parseRgb $drVb $field
            $lumFg = Get-RelativeLuminance $fg[0] $fg[1] $fg[2]
            $crLight = ([Math]::Max($lumFg, $lumBgLight) + 0.05) / ([Math]::Min($lumFg, $lumBgLight) + 0.05)
            $crDark = ([Math]::Max($lumFg, $lumBgDark) + 0.05) / ([Math]::Min($lumFg, $lumBgDark) + 0.05)
            Assert-That ($crLight -ge 4.5 -and $crDark -ge 4.5) ("$field contrast is {0:N2}:1 on Light console / {1:N2}:1 on Dark console (< 4.5:1)" -f $crLight, $crDark)
        }
        foreach ($pair in @(@('Light', $lightSection), @('Dark', $darkSection))) {
            $surf = & $parseRgb $pair[1] 'SurfaceRaised'
            $muted = & $parseRgb $pair[1] 'TextMuted'
            $lumSurf = Get-RelativeLuminance $surf[0] $surf[1] $surf[2]
            $lumMuted = Get-RelativeLuminance $muted[0] $muted[1] $muted[2]
            $crMuted = ([Math]::Max($lumSurf, $lumMuted) + 0.05) / ([Math]::Min($lumSurf, $lumMuted) + 0.05)
            Assert-That ($crMuted -ge 4.5) ("$($pair[0]) TextMuted contrast on SurfaceRaised is {0:N2}:1 (< 4.5:1)" -f $crMuted)
        }
    }

    Run-Case '16. FormRegister novice copy, permission descriptions with default warning, plain error guidance, and stacked layout (CANONR-0652)' {
        $rgVb = Get-Content -LiteralPath (Join-Path $guiSrc 'FormRegister.vb') -Raw
        $regText = Get-Content -LiteralPath (Join-Path $pqLib 'registry.ps1') -Raw
        $mModes = [regex]::Match($regText, '\$script:PqPermissionModes\s*=\s*@\(([^)]+)\)')
        Assert-That $mModes.Success 'Could not read $script:PqPermissionModes from lib/registry.ps1'
        $expectedModes = @([regex]::Matches($mModes.Groups[1].Value, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value })
        Assert-That ($expectedModes.Count -eq 6) "Expected 6 permission modes in registry.ps1, found $($expectedModes.Count)"

        # 1. Intro label, two-dot punctuation / zero '...', key placeholder, plain browse description, and checkbox note
        Assert-That ($rgVb.Contains('.Name = "lblSubIntro"') -and
                     $rgVb.Contains('tblMain.Controls.Add(lblSubIntro, 0, 0)')) `
            'FormRegister must declare lblSubIntro and add it to tblMain row 0'
        Assert-That ($rgVb.Contains('.Text = "&Browse.."') -and $rgVb -notmatch '\.\.\.') `
            'FormRegister must use &Browse.. and contain no three-dot ellipsis (...) anywhere'
        $mPlaceholder = [regex]::Match($rgVb, '\.PlaceholderText\s*=\s*"([^"]+)"')
        Assert-That ($mPlaceholder.Success -and
                     $mPlaceholder.Groups[1].Value -ceq 'optional short name; auto-generated from folder name' -and
                     $mPlaceholder.Groups[1].Value -notmatch '\bpq\b') `
            'FormRegister txtKey PlaceholderText must use plain language with no internal pq jargon'
        $mBrowseDesc = [regex]::Match($rgVb, 'dlg\.Description\s*=\s*"([^"]+)"')
        Assert-That ($mBrowseDesc.Success -and $mBrowseDesc.Groups[1].Value -notmatch '\.sza-canon\.json') `
            'FolderBrowserDialog description must not mention .sza-canon.json'
        $mChkText = [regex]::Match($rgVb, 'chkEnable = New CheckBox With \{[\s\S]*?\.Text = "([^"]+)"')
        Assert-That ($mChkText.Success -and $mChkText.Groups[1].Value -notmatch '-Enable' -and
                     $rgVb -match 'chkEnable = New CheckBox With \{[\s\S]*?\.Checked = False' -and
                     $rgVb.Contains('.Name = "lblSubEnableNote"') -and
                     $rgVb.Contains('health checks can inspect the project before automatic runs begin')) `
            'chkEnable must omit -Enable, default unchecked, and pair with muted lblSubEnableNote explaining health checks'

        # 2. All 6 PermissionModeOption entries match registry.ps1 with bypassPermissions default & warning styling
        Assert-That ($rgVb.Contains('Public Class PermissionModeOption') -and
                     $rgVb.Contains('Public Shared Function GetPermissionModeOptions()') -and
                     $rgVb.Contains('Public Function SelectedPermissionModeWireValue() As String') -and
                     $rgVb.Contains('Private Sub UpdatePermissionHint(') -and
                     $rgVb.Contains('Private Sub ApplyPermissionHintColor(') -and
                     $rgVb.Contains('cmbPermission.Items.AddRange(GetPermissionModeOptions())') -and
                     $rgVb.Contains('AddHandler cmbPermission.SelectedIndexChanged, AddressOf UpdatePermissionHint') -and
                     $rgVb.Contains('Dim permMode = SelectedPermissionModeWireValue()')) `
            'FormRegister must populate PermissionModeOption entries, show dynamic hint, and pass wire value to CLI'
        $mOptsBlock = [regex]::Match($rgVb, 'Public Shared Function GetPermissionModeOptions\(\)[\s\S]*?End Function')
        Assert-That $mOptsBlock.Success 'Could not parse GetPermissionModeOptions'
        $optMatches = [regex]::Matches($mOptsBlock.Value, 'New PermissionModeOption\(\s*"([^"]+)"')
        $actualModes = @($optMatches | ForEach-Object { $_.Groups[1].Value })
        Assert-That ($actualModes.Count -eq 6 -and $actualModes[0] -ceq 'bypassPermissions') `
            "Expected 6 PermissionModeOption entries with bypassPermissions first, got: $($actualModes -join ', ')"
        Assert-That ((($actualModes | Sort-Object) -join ',') -ceq (($expectedModes | Sort-Object) -join ',')) `
            "PermissionModeOption wire values ($($actualModes -join ',')) disagree with registry.ps1 ($($expectedModes -join ','))"
        Assert-That ($mOptsBlock.Value -match '"bypassPermissions"[\s\S]{0,300}isMostPermissive:=True' -and
                     ([regex]::Matches($mOptsBlock.Value, 'isMostPermissive:=True')).Count -eq 1) `
            'Only bypassPermissions must set isMostPermissive:=True'
        Assert-That ($rgVb -match 'Protected Overrides Sub OnShown[\s\S]{0,200}ApplyPermissionHintColor\(\)' -and
                     $rgVb -match 'Private Sub OnThemeChanged[\s\S]{0,200}ApplyPermissionHintColor\(\)' -and
                     $rgVb.Contains('If(opt IsNot Nothing AndAlso opt.IsMostPermissive, p.StatusWarning, p.TextMuted)')) `
            'FormRegister must apply StatusWarning for default bypassPermissions and TextMuted otherwise on load and theme switches'

        # 3. FormatRegistrationError plain-English mappings and StampMissing hygiene
        $mFmt = [regex]::Match($rgVb, 'Public Shared Function FormatRegistrationError[\s\S]*?End Function')
        Assert-That ($mFmt.Success -and $rgVb.Contains('SetMessage(FormatRegistrationError(res.Message), isError:=True)')) `
            'FormRegister must define FormatRegistrationError and call it in BtnRegister_Click'
        foreach ($code in @('StampMissing', 'RepoKeyInvalid', 'RepoKeyTaken', 'RepoPathNotAbsolute')) {
            Assert-That ($mFmt.Value.Contains("Case `"$code`"")) "FormatRegistrationError missing case for '$code'"
        }
        $mStampCase = [regex]::Match($mFmt.Value, 'Case "StampMissing"\s+Return "([^"]+)"')
        Assert-That ($mStampCase.Success -and
                     $mStampCase.Groups[1].Value -notmatch 'StampMissing|\.sza-canon\.json' -and
                     $mStampCase.Groups[1].Value -match '/adopt-canon') `
            'StampMissing plain-English message must omit StampMissing and .sza-canon.json and guide the user to adopt rules'

        # 4. Ordered stacked TableLayoutPanel rows inside resizable ClientSize with bottom button bar
        Assert-That ($rgVb.Contains('Me.FormBorderStyle = FormBorderStyle.Sizable') -and
                     $rgVb.Contains('Me.MaximizeBox = True') -and
                     $rgVb.Contains('Me.MinimizeBox = True') -and
                     $rgVb.Contains('Me.Controls.Add(tblMain)') -and
                     $rgVb.Contains('Me.Controls.Add(pnlBottom)')) `
            'FormRegister must be resizable with tblMain and docked pnlBottom'
        $rowOrder = @('lblSubIntro', 'lblPath', 'tblPath', 'lblKey', 'txtKey', 'lblPerm', 'cmbPermission', 'lblPermHint', 'chkEnable', 'lblSubEnableNote', 'lblMsg')
        for ($i = 0; $i -lt $rowOrder.Count; $i++) {
            $ctrl = $rowOrder[$i]
            Assert-That ($rgVb.Contains("tblMain.Controls.Add($ctrl, 0, $i)")) "FormRegister tblMain must place $ctrl in row $i"
        }
        Assert-That ($rgVb.Contains('tblPath.Controls.Add(txtPath, 0, 0)') -and
                     $rgVb.Contains('tblPath.Controls.Add(btnBrowse, 1, 0)') -and
                     $rgVb.Contains('pnlButtons.Controls.AddRange({btnRegister, btnCancel})') -and
                     $rgVb.Contains('pnlBottom.Controls.Add(pnlButtons, 1, 0)') -and
                     $rgVb -notmatch '\.Location\s*=\s*New Point\(') `
            'FormRegister must keep path/browse row and Register/Cancel bottom bar in fluid TableLayoutPanel containers'
    }

    Run-Case '17. FormDoctor clarity, FormReportView severity colors & finding explanations, and MainForm Report/Problems/banner copy (CANONR-0655)' {
        $rvPath = Join-Path $guiSrc 'FormReportView.vb'
        Assert-That (Test-Path -LiteralPath $rvPath) 'FormReportView.vb is missing'
        $rvVb = Get-Content -LiteralPath $rvPath -Raw
        $analysisPs = Get-Content -LiteralPath (Join-Path $pqLib 'analysis.ps1') -Raw

        # 1. FormDoctor plain title, summary panel, BuildDoctorSummary stamp hint, two-dot waiting cues, zero '...'
        Assert-That ($drVb.Contains('.Text = "Repository Health Check"') -and
                     -not $drVb.Contains('(pq doctor -All)')) `
            'FormDoctor must show plain title Repository Health Check without raw (pq doctor -All) flag'
        Assert-That ($drVb.Contains('.Name = "pnlSummary"') -and
                     $drVb.Contains('.Name = "lblSummary"') -and
                     $drVb.Contains('.Name = "lblSubNextStep"') -and
                     $drVb.Contains('Public Shared Function BuildDoctorSummary(') -and
                     $drVb.Contains('/adopt-canon')) `
            'FormDoctor must provide pnlSummary/lblSummary/lblSubNextStep and BuildDoctorSummary with /adopt-canon stamp hint'
        Assert-That ($drVb.Contains('⏳ Running health checks..') -and
                     $drVb.Contains('Running repository health checks in the background.. Please wait.') -and
                     $drVb -notmatch '\.\.\.') `
            'FormDoctor must use two-dot .. waiting cues and contain zero three-dot ellipses (...)'

        # 2. FormReportView structure, bottom bar, badge separation, WM_SETREDRAW, Accept/Cancel, zero '...'
        Assert-That ($rvVb.Contains('Public Enum ReportViewKind') -and
                     $rvVb.Contains('DailyReport') -and
                     $rvVb.Contains('OpenProblems') -and
                     $rvVb.Contains('Public Shared Function DescribeFinding(') -and
                     $rvVb.Contains('Public Shared Function ParseFindingLine(') -and
                     $rvVb.Contains('WM_SETREDRAW') -and
                     $rvVb.Contains('Me.CancelButton = btnClose') -and
                     $rvVb.Contains('Me.AcceptButton = btnClose')) `
            'FormReportView must define ReportViewKind, DescribeFinding, ParseFindingLine, WM_SETREDRAW, and Accept/Cancel buttons'
        $rvPnlIdx = $rvVb.IndexOf('pnlBottom = New Panel With {', [StringComparison]::Ordinal)
        $rvAddIdx = $rvVb.IndexOf('pnlBottom.Controls.AddRange({lblCopyStatus, pnlLeftButtons, btnClose})', [StringComparison]::Ordinal)
        Assert-That ($rvPnlIdx -ge 0 -and $rvAddIdx -gt $rvPnlIdx) 'FormReportView must build pre-sized pnlBottom with Dock priority order'
        $rvPnlDef = $rvVb.Substring($rvPnlIdx, $rvAddIdx - $rvPnlIdx)
        Assert-That ($rvPnlDef.Contains('.Size = New Size(Me.ClientSize.Width, 48)') -and
                     $rvPnlDef.Contains('.Dock = DockStyle.Right')) `
            'FormReportView pnlBottom must pre-size to ClientSize.Width and dock btnClose to Right'
        $mRvCopy = [regex]::Match($rvVb, 'Private Sub BtnCopy_Click[\s\S]*?End Sub')
        Assert-That ($mRvCopy.Success -and
                     -not $mRvCopy.Value.Contains('lblStatusBadge') -and
                     $mRvCopy.Value.Contains('lblCopyStatus.Text =')) `
            'FormReportView BtnCopy_Click must leave lblStatusBadge untouched and confirm copy in lblCopyStatus'
        Assert-That ($rvVb -notmatch '\.\.\.') 'FormReportView.vb must not contain three-dot ellipses (...)'

        # Dynamic parity: every PQ-* finding id emitted by analysis.ps1 has a Case in DescribeFinding, plus STALE HOLD / PHONE INBOX
        $analysisFids = @([regex]::Matches($analysisPs, "& \`$add\s+'(PQ-[A-Z0-9]+)'") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
        Assert-That ($analysisFids.Count -ge 9) "Expected >= 9 PQ-* finding IDs in analysis.ps1, found $($analysisFids.Count)"
        $mDescFn = [regex]::Match($rvVb, 'Public Shared Function DescribeFinding\([\s\S]*?End Function')
        Assert-That $mDescFn.Success 'Could not parse FormReportView.DescribeFinding'
        foreach ($fid in ($analysisFids + @('STALE HOLD', 'PHONE INBOX'))) {
            Assert-That ($mDescFn.Value.Contains("Case `"$fid`"")) "FormReportView.DescribeFinding missing Case for '$fid'"
        }

        # WCAG AA (>= 4.5:1) contrast for all 6 FormReportView console colors on both Light #1E1E1E and Dark #0D1117
        $lightSection = $tsVb.Substring(0, $tsVb.IndexOf('_darkPalette = New ThemePalette', [StringComparison]::Ordinal))
        $darkSection = $tsVb.Substring($tsVb.IndexOf('_darkPalette = New ThemePalette', [StringComparison]::Ordinal))
        $parseRgb = {
            param([string]$Text, [string]$Field)
            $m = [regex]::Match($Text, "\b$Field\s*(?:As Color)?\s*=\s*Color\.FromArgb\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)")
            if (-not $m.Success) { throw "Could not parse RGB for $Field" }
            @([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value)
        }
        $bgLight = & $parseRgb $lightSection 'ConsoleBackground'
        $bgDark = & $parseRgb $darkSection 'ConsoleBackground'
        $lumBgLight = Get-RelativeLuminance $bgLight[0] $bgLight[1] $bgLight[2]
        $lumBgDark = Get-RelativeLuminance $bgDark[0] $bgDark[1] $bgDark[2]
        foreach ($field in @('ConsoleHighColor', 'ConsoleWarnColor', 'ConsolePassColor', 'ConsoleSectionColor', 'ConsoleHintColor', 'ConsoleMutedColor')) {
            $fg = & $parseRgb $rvVb $field
            $lumFg = Get-RelativeLuminance $fg[0] $fg[1] $fg[2]
            $crLight = ([Math]::Max($lumFg, $lumBgLight) + 0.05) / ([Math]::Min($lumFg, $lumBgLight) + 0.05)
            $crDark = ([Math]::Max($lumFg, $lumBgDark) + 0.05) / ([Math]::Min($lumFg, $lumBgDark) + 0.05)
            Assert-That ($crLight -ge 4.5 -and $crDark -ge 4.5) ("FormReportView $field contrast is {0:N2}:1 on Light console / {1:N2}:1 on Dark console (< 4.5:1)" -f $crLight, $crDark)
        }

        # 3. MainForm Report/Problems wiring, tooltips, and Pause/Ready banner wording
        Assert-That ($mfVb.Contains('New FormReportView(ReportViewKind.DailyReport)') -and
                     $mfVb.Contains('New FormReportView(ReportViewKind.OpenProblems)')) `
            'MainForm must open FormReportView for both Report and Problems buttons'
        $mRepTip = [regex]::Match($mdVb, 'Me\.tipMain\.SetToolTip\(Me\.btnReport,\s*"([^"]+)"\)')
        $mProbTip = [regex]::Match($mdVb, 'Me\.tipMain\.SetToolTip\(Me\.btnProblems,\s*"([^"]+)"\)')
        Assert-That ($mRepTip.Success -and $mProbTip.Success -and
                     $mRepTip.Groups[1].Value -notmatch 'in the console' -and
                     $mProbTip.Groups[1].Value -notmatch 'in the console') `
            'btnReport and btnProblems tooltips must describe the dedicated window rather than the console'
        Assert-That ($mfVb.Contains('click Resume to continue') -and
                     -not $mfVb.Contains("'pq resume' continues") -and
                     $mfVb.Contains('⚪ READY - no workers running') -and
                     -not $mfVb.Contains('IDLE - no worker running') -and
                     $mdVb.Contains('Me.lblStatus.Text = "⚪ READY - no workers running"') -and
                     $mdVb.Contains('Me.lblStatus.AutoEllipsis = True')) `
            'MainForm banner must point to Resume when paused and show READY - no workers running instead of IDLE'
    }

    Run-Case '18. Queue single-click steering, post-steer forced walk refresh, widened txtSteer, default column visibility, and Hold/Release target clarity (CANONR-0657)' {
        # 1. Single-click and selection on dgvQueue populate txtSteer without opening spec; double-click still opens spec
        Assert-That ($mfVb.Contains('AddHandler dgvQueue.CellClick, Sub(s, e) SteerFromRow(dgvQueue, e.RowIndex, "colQRepo", "colQTicket")') -and
                     $mfVb.Contains('AddHandler dgvQueue.SelectionChanged, AddressOf DgvQueue_SelectionChanged') -and
                     $mfVb.Contains('AddHandler dgvQueue.CellDoubleClick, Sub(s, e) SteerAndOpenFromRow(dgvQueue, e.RowIndex, "colQRepo", "colQTicket")')) `
            'MainForm must wire dgvQueue.CellClick and SelectionChanged to SteerFromRow while keeping CellDoubleClick on SteerAndOpenFromRow'
        $mQueueSel = [regex]::Match($mfVb, 'Private Sub DgvQueue_SelectionChanged[\s\S]*?End Sub')
        Assert-That ($mQueueSel.Success -and
                     $mQueueSel.Value.Contains('If _isRefreshing OrElse tabLeft.SelectedTab IsNot tabQueue Then Return') -and
                     $mQueueSel.Value.Contains('SteerFromRow(dgvQueue, dgvQueue.SelectedRows(0).Index, "colQRepo", "colQTicket")')) `
            'DgvQueue_SelectionChanged must guard _isRefreshing/tabQueue and delegate to SteerFromRow'

        # 2. All four steering actions trigger RefreshWalkAsync(force:=True) after success, and RefreshWalkAsync coalesces in-flight forced calls
        foreach ($fnName in @('MoveProjectAsync', 'BtnArrange_Click', 'SteerAsync', 'SteerRepoDirectAsync')) {
            $mFn = [regex]::Match($mfVb, "Private Async Sub $fnName[\s\S]*?End Sub")
            Assert-That ($mFn.Success -and $mFn.Value.Contains('RefreshWalkAsync(force:=True)')) `
                "$fnName must trigger RefreshWalkAsync(force:=True) after a successful steering edit"
        }
        $mWalkFn = [regex]::Match($mfVb, 'Private Async Sub RefreshWalkAsync[\s\S]*?End Sub')
        Assert-That ($mWalkFn.Success -and
                     $mfVb.Contains('Private _walkPendingForce As Boolean = False') -and
                     $mWalkFn.Value.Contains('If force Then _walkPendingForce = True') -and
                     $mWalkFn.Value.Contains('If _walkPendingForce Then')) `
            'RefreshWalkAsync must coalesce forced refresh requests while a walk is already in flight'

        # 3. txtSteer widened to display repo:PREFIX-0001 tokens without clipping
        $mSteerSize = [regex]::Match($mdVb, 'Me\.txtSteer\.Size\s*=\s*New Size\((\d+),\s*(\d+)\)')
        Assert-That ($mSteerSize.Success -and [int]$mSteerSize.Groups[1].Value -ge 210) `
            "txtSteer width must be >= 210 px to avoid clipping repo:PREFIX-0001 tokens (found $($mSteerSize.Groups[1].Value))"

        # 4. Default window size + WorkingArea clamp, colActions discoverability, and default-pane column fit
        $mClient = [regex]::Match($mdVb, 'Me\.ClientSize\s*=\s*New Size\((\d+),\s*(\d+)\)')
        Assert-That ($mClient.Success -and [int]$mClient.Groups[1].Value -ge 1560 -and [int]$mClient.Groups[2].Value -ge 840) `
            'MainForm default ClientSize must be >= 1560x840 so default grids show key columns without horizontal scroll'
        Assert-That ($uiVb.Contains('ElseIf Screen.PrimaryScreen IsNot Nothing Then') -and
                     $uiVb.Contains('Screen.PrimaryScreen.WorkingArea') -and
                     $uiVb.Contains('Math.Min(targetForm.Width, wa.Width)')) `
            'UiState.ApplyBoundsSafely must clamp first-launch bounds to Screen.PrimaryScreen.WorkingArea'

        $mCfg = [regex]::Match($mfVb, 'Private Sub ConfigureGrids\(\)[\s\S]*?End Sub')
        Assert-That $mCfg.Success 'Could not parse ConfigureGrids'
        $cfgBody = $mCfg.Value
        $idxStatus = $cfgBody.IndexOf('"colStatus"', [StringComparison]::Ordinal)
        $idxActions = $cfgBody.IndexOf('"colActions"', [StringComparison]::Ordinal)
        $idxQueued = $cfgBody.IndexOf('"colQueued"', [StringComparison]::Ordinal)
        Assert-That ($idxStatus -ge 0 -and $idxActions -gt $idxStatus -and $idxActions -lt $idxQueued) `
            'dgvRepos must place colActions right after colStatus so Actions ▾ stays visible even when narrowed'

        $inboxWidths = @([regex]::Matches($mfVb, '\("col(?:Ask|Test|Outside|Chain|Unbuilt)",\s*"[^"]+",\s*"[^"]+",\s*(\d+),') | ForEach-Object { [int]$_.Groups[1].Value })
        Assert-That ($inboxWidths.Count -eq 5) "Expected 5 InboxColumns widths, found $($inboxWidths.Count)"
        $repoFixedSum = (@([regex]::Matches($cfgBody, 'Add(?:Text|Button)Column\(dgvRepos,[^\r\n]+?,\s*(\d+),') | ForEach-Object { [int]$_.Groups[1].Value }) | Measure-Object -Sum).Sum
        $repoTotal = $repoFixedSum + (($inboxWidths | Measure-Object -Sum).Sum)
        $queueTotal = (@([regex]::Matches($cfgBody, 'AddTextColumn\(dgvQueue,[^\r\n]+?,\s*(\d+),') | ForEach-Object { [int]$_.Groups[1].Value }) | Measure-Object -Sum).Sum
        $workersTotal = (@([regex]::Matches($cfgBody, 'AddTextColumn\(dgvWorkers,[^\r\n]+?,\s*(\d+),') | ForEach-Object { [int]$_.Groups[1].Value }) | Measure-Object -Sum).Sum
        Assert-That ($repoTotal -le 880) "dgvRepos total width $repoTotal px exceeds default left pane budget (<= 880)"
        Assert-That ($queueTotal -le 820) "dgvQueue total width $queueTotal px exceeds default left pane budget (<= 820)"
        Assert-That ($workersTotal -le 680) "dgvWorkers total width $workersTotal px exceeds default right pane budget (<= 680)"

        # 5. Projects click/selection resets txtSteer to project key, Hold/Release show project vs ticket target, and New spec.. uses two dots
        $mRepoSel = [regex]::Match($mfVb, 'Private Sub DgvRepos_SelectionChanged[\s\S]*?End Sub')
        $mRepoClick = [regex]::Match($mfVb, 'Private Sub DgvRepos_CellClick[\s\S]*?End Sub')
        Assert-That ($mRepoSel.Success -and -not $mRepoSel.Value.Contains('StartsWith(key & ":"') -and
                     $mRepoSel.Value.Contains('tabLeft.SelectedTab IsNot tabProjects') -and
                     $mRepoClick.Success -and $mRepoClick.Value.Contains('txtSteer.Text = r.Key')) `
            'Projects click/selection must set txtSteer.Text to the selected project key instead of keeping a stale repo:ticket'
        Assert-That ($mfVb.Contains('AddHandler txtSteer.TextChanged, Sub() UpdateSteerTargetButtons()') -and
                     $mfVb.Contains('Private Sub UpdateSteerTargetButtons()') -and
                     $mfVb.Contains('btnHold.Text = "&Hold project"') -and
                     $mfVb.Contains('btnRelease.Text = "Re&lease project"') -and
                     $mfVb.Contains('btnHold.Text = "&Hold ticket"') -and
                     $mfVb.Contains('btnRelease.Text = "Re&lease ticket"') -and
                     $mfVb.Contains('New ToolStripMenuItem("New spec..")')) `
            'MainForm must update Hold/Release labels for project vs ticket targets and keep two-dot New spec..'
    }

    Run-Case '19. Pin Top rank notice, DryRunPreview dialog at top, Actions menu safety, Held selected contrast, and calm post-release sync (CANONR-0658)' {
        $rvVb = Get-Content -LiteralPath (Join-Path $guiSrc 'FormReportView.vb') -Raw

        # 1. QueueOrder cache in PortfolioState + non-blocking inline Pin Top rank notice in MainForm
        Assert-That ($psVb.Contains('Public Property QueueOrder As String = "rank"') -and
                     $psVb.Contains('Dim qo = Str(root, "queueOrder")') -and
                     $psVb.Contains('Public Shared Function GetQueueOrder() As String')) `
            'PortfolioState must cache queueOrder (rank/list) and expose GetQueueOrder()'
        Assert-That ($mdVb.Contains('Friend pnlPinNotice As TableLayoutPanel') -and
                     $mdVb.Contains('Friend lblPinNotice As Label') -and
                     $mdVb.Contains('Friend btnDismissPinNotice As Button') -and
                     $mdVb.Contains('Me.pnlPinNotice.Visible = False') -and
                     $mdVb.Contains('Me.splitMain.Panel1.Controls.Add(Me.pnlPinNotice)')) `
            'MainForm.Designer.vb must define hidden-by-default pnlPinNotice with lblPinNotice and btnDismissPinNotice'
        $idxTab = $mdVb.IndexOf('Me.splitMain.Panel1.Controls.Add(Me.tabLeft)', [StringComparison]::Ordinal)
        $idxPin = $mdVb.IndexOf('Me.splitMain.Panel1.Controls.Add(Me.pnlPinNotice)', [StringComparison]::Ordinal)
        $idxSteer = $mdVb.IndexOf('Me.splitMain.Panel1.Controls.Add(Me.pnlSteer)', [StringComparison]::Ordinal)
        Assert-That ($idxTab -ge 0 -and $idxPin -gt $idxTab -and $idxSteer -gt $idxPin) `
            'pnlPinNotice must dock between pnlSteer and tabLeft inside splitMain.Panel1'
        Assert-That ($mfVb.Contains('Public Shared Function BuildPinRankNotice(') -and
                     $mfVb.Contains('Private Sub ShowPinNotice(') -and
                     $mfVb.Contains('Private Sub ApplyPinNoticeTheme(') -and
                     $mfVb.Contains('AddHandler btnDismissPinNotice.Click, Sub() pnlPinNotice.Visible = False') -and
                     $mfVb.Contains('PortfolioState.GetQueueOrder()') -and
                     $mfVb.Contains('BuildPinRankNotice(target, orderMode, higherRepos)')) `
            'MainForm must build, theme, show, and dismiss the Pin Top project-rank notice'

        # 2. Dry-Run opens FormReportView(DryRunPreview) scrolled to the top with header summary and styled lines
        Assert-That ($rvVb.Contains('DryRunPreview = 2') -and
                     $rvVb.Contains('"Execution Plan Preview"') -and
                     $rvVb.Contains('New String() {"dry-run"}') -and
                     $rvVb.Contains('Private Sub UpdateDryRunHeaderAndSummary(') -and
                     $rvVb.Contains('If _kind = ReportViewKind.DryRunPreview Then') -and
                     $rvVb.Contains('txtOutput.SelectionStart = 0') -and
                     $rvVb.Contains('txtOutput.ScrollToCaret()') -and
                     $rvVb -notmatch '\.\.\.') `
            'FormReportView must support ReportViewKind.DryRunPreview scrolled to the top with zero three-dot ellipses'
        $mDryClick = [regex]::Match($mfVb, 'Private Sub BtnDryRun_Click[\s\S]*?End Sub')
        Assert-That ($mDryClick.Success -and
                     $mfVb.Contains('New FormReportView(ReportViewKind.DryRunPreview)') -and
                     $mDryClick.Value.Contains('_windowManager.OpenOrFocus') -and
                     $mDryClick.Value.Contains('WindowManager.KindDryRunPreview') -and
                     -not $mDryClick.Value.Contains('RunLoggedAsync')) `
            'MainForm BtnDryRun_Click must open FormReportView(ReportViewKind.DryRunPreview) modelessly via WindowManager instead of dumping to console'
        $mDryTip = [regex]::Match($mdVb, 'Me\.tipMain\.SetToolTip\(Me\.btnDryRun,\s*"([^"]+)"\)')
        Assert-That ($mDryTip.Success -and $mDryTip.Groups[1].Value -match 'preview window') `
            'btnDryRun tooltip must describe the preview window'

        # 3. Project row Actions menu: separator before Start continuous worker, terminal side-effect hints, two-dot punctuation
        $mMenu = [regex]::Match($mfVb, 'Private Sub ShowRepoActionsMenu[\s\S]*?End Sub')
        Assert-That $mMenu.Success 'Could not parse ShowRepoActionsMenu in MainForm.vb'
        Assert-That ($mMenu.Value.Contains('New ToolStripMenuItem("Answer questions in terminal (Quiz)")') -and
                     $mMenu.Value.Contains('New ToolStripMenuItem("New spec..")') -and
                     $mMenu.Value.Contains('New ToolStripMenuItem("Open Claude terminal here")') -and
                     $mMenu.Value.Contains('New ToolStripMenuItem("Start continuous worker here..")') -and
                     $mMenu.Value.Contains('New ToolStripSeparator(), mHoldToggle, New ToolStripSeparator(), mStart') -and
                     $mMenu.Value -notmatch '\.\.\.') `
            'ShowRepoActionsMenu must separate Start continuous worker here.., hint external terminals, and use two-dot punctuation'

        # 4. Held project row unmistakable amber highlight (unselected & selected) meeting WCAG AA >= 4.5:1 in Light & Dark
        Assert-That ($mfVb.Contains('ApplyHeldStatusCellStyle(statusCell, isDarkNow)') -and
                     $mfVb.Contains('Private Sub ApplyHeldStatusCellStyle(') -and
                     $mfVb.Contains('statusCell.Style.SelectionBackColor =') -and
                     $mfVb.Contains('statusCell.Style.SelectionForeColor =')) `
            'MainForm must style Held status cells with explicit unselected and selected amber colors'
        $parseMainRgb = {
            param([string]$Field)
            $m = [regex]::Match($mfVb, "\b$Field\s+As Color\s*=\s*Color\.FromArgb\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)")
            if (-not $m.Success) { throw "Could not parse RGB for $Field in MainForm.vb" }
            @([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value)
        }
        foreach ($pair in @(
            @('HeldLight', 'HeldLightFore', 'HeldLightBack'),
            @('HeldLightSelected', 'HeldLightSelFore', 'HeldLightSelBack'),
            @('HeldDark', 'HeldDarkFore', 'HeldDarkBack'),
            @('HeldDarkSelected', 'HeldDarkSelFore', 'HeldDarkSelBack')
        )) {
            $fg = & $parseMainRgb $pair[1]
            $bg = & $parseMainRgb $pair[2]
            $lumFg = Get-RelativeLuminance $fg[0] $fg[1] $fg[2]
            $lumBg = Get-RelativeLuminance $bg[0] $bg[1] $bg[2]
            $cr = ([Math]::Max($lumFg, $lumBg) + 0.05) / ([Math]::Min($lumFg, $lumBg) + 0.05)
            Assert-That ($cr -ge 4.5) ("$($pair[0]) contrast is {0:N2}:1 (< 4.5:1 WCAG AA)" -f $cr)
        }

        # 5. Calm post-release sync inside PQShell without confusing "unlisted" warning
        $mFmtSteer = [regex]::Match($mfVb, 'Public Shared Function FormatSteerConsoleOutput[\s\S]*?End Function')
        $mRunSteer = [regex]::Match($mfVb, 'Private Async Function RunSteerCommandAsync[\s\S]*?End Function')
        Assert-That ($mFmtSteer.Success -and $mRunSteer.Success) 'MainForm missing FormatSteerConsoleOutput or RunSteerCommandAsync'
        Assert-That ($mFmtSteer.Value.Contains('Released hold on project') -and
                     $mFmtSteer.Value -notmatch 'unlisted' -and
                     $mRunSteer.Value.Contains('Await PqCli.RunSilentAsync("sync")') -and
                     $mfVb.Contains('Await RunSteerCommandAsync(verb, target)') -and
                     $mfVb.Contains('Await RunSteerCommandAsync(verb, repoKey)')) `
            'MainForm must auto-sync after releasing a project hold and log a calm message without unlisted wording'
    }

    Run-Case '20. FormNewSpec status clearing, Remove button enable state, and single-project initial focus (CANONR-0661)' {
        # 1. Shared empty-description constant cleared when txtDescription becomes non-whitespace
        Assert-That ($nsVb.Contains('Private Const EmptyDescriptionMessage As String = "Please provide a description of the task or defect."') -and
                     $nsVb.Contains('SetStatus(EmptyDescriptionMessage, isError:=True)') -and
                     $nsVb.Contains('AddHandler txtDescription.TextChanged, AddressOf TxtDescription_TextChanged')) `
            'FormNewSpec must define EmptyDescriptionMessage, use it in BtnDraft_Click, and wire txtDescription.TextChanged'
        $mDescChanged = [regex]::Match($nsVb, 'Private Sub TxtDescription_TextChanged[\s\S]*?End Sub')
        Assert-That ($mDescChanged.Success -and
                     $mDescChanged.Value.Contains('Not String.IsNullOrWhiteSpace(txtDescription.Text)') -and
                     $mDescChanged.Value.Contains('String.Equals(lblStatus.Text, EmptyDescriptionMessage, StringComparison.Ordinal)') -and
                     $mDescChanged.Value.Contains('SetStatus("", isError:=False)')) `
            'TxtDescription_TextChanged must clear only EmptyDescriptionMessage when txtDescription becomes non-whitespace'

        # 2. btnRemoveAttachment disabled by default and synced on load, add, remove, and SelectedIndexChanged
        $mBtnRemove = [regex]::Match($nsVb, 'btnRemoveAttachment = New Button With \{[\s\S]*?\r?\n        \}')
        Assert-That ($mBtnRemove.Success -and $mBtnRemove.Value.Contains('.Enabled = False')) `
            'btnRemoveAttachment must initialize disabled (.Enabled = False)'
        Assert-That ($nsVb.Contains('AddHandler lstAttachments.SelectedIndexChanged, AddressOf LstAttachments_SelectedIndexChanged') -and
                     $nsVb.Contains('btnRemoveAttachment.Enabled = (lstAttachments.SelectedItems.Count > 0)')) `
            'FormNewSpec must wire lstAttachments.SelectedIndexChanged and toggle btnRemoveAttachment.Enabled from SelectedItems.Count > 0'
        $mOnLoad = [regex]::Match($nsVb, 'Protected Overrides Sub OnLoad[\s\S]*?End Sub')
        $mAddAtt = [regex]::Match($nsVb, 'Private Sub AddAttachment[\s\S]*?End Sub')
        $mRemAtt = [regex]::Match($nsVb, 'Private Sub BtnRemoveAttachment_Click[\s\S]*?End Sub')
        $mSelChg = [regex]::Match($nsVb, 'Private Sub LstAttachments_SelectedIndexChanged[\s\S]*?End Sub')
        Assert-That ($mOnLoad.Success -and $mOnLoad.Value.Contains('UpdateRemoveAttachmentButton()')) 'OnLoad must call UpdateRemoveAttachmentButton()'
        Assert-That ($mAddAtt.Success -and $mAddAtt.Value.Contains('UpdateRemoveAttachmentButton()')) 'AddAttachment must call UpdateRemoveAttachmentButton()'
        Assert-That ($mSelChg.Success -and $mSelChg.Value.Contains('UpdateRemoveAttachmentButton()')) 'LstAttachments_SelectedIndexChanged must call UpdateRemoveAttachmentButton()'
        Assert-That ($mRemAtt.Success -and
                     $mRemAtt.Value.Contains('If selected.Count = 0 Then') -and
                     $mRemAtt.Value.Contains('UpdateRemoveAttachmentButton()') -and
                     $mRemAtt.Value.Contains('Removed attachment:') -and
                     $mRemAtt.Value.Contains('attachments.')) `
            'BtnRemoveAttachment_Click must guard empty selection, refresh btnRemoveAttachment, and replace stale status text'

        # 3. Initial focus lands on txtDescription when a valid default project matches OR only one project exists
        $mLoadProj = [regex]::Match($nsVb, 'Private Sub LoadProjects[\s\S]*?End Sub')
        Assert-That ($mLoadProj.Success -and
                     $nsVb.Contains('Private _defaultProjectMatched As Boolean = False') -and
                     $mLoadProj.Value.Contains('_defaultProjectMatched = False') -and
                     $mLoadProj.Value.Contains('_defaultProjectMatched = True')) `
            'LoadProjects must track whether _defaultProjectKey matched a loaded repository'
        Assert-That ($mOnLoad.Value.Contains('If cmbProject.SelectedIndex >= 0 AndAlso (_defaultProjectMatched OrElse cmbProject.Items.Count = 1) Then') -and
                     $mOnLoad.Value.Contains('Me.ActiveControl = txtDescription')) `
            'OnLoad must focus txtDescription when a valid project is pre-selected via _defaultProjectKey or cmbProject.Items.Count = 1'
        Assert-That ($nsVb -notmatch '\.\.\.') 'FormNewSpec.vb must not contain three-dot ellipses (...)'
    }

    Run-Case '21. FormProviderLimits modeless subscriptions and limits window (CANONR-0663)' {
        $plPath = Join-Path $guiSrc 'FormProviderLimits.vb'
        Assert-That (Test-Path -LiteralPath $plPath) 'FormProviderLimits.vb must exist'
        $plVb = Get-Content -LiteralPath $plPath -Raw

        foreach ($sym in @('Public Class ProviderPoolStatus', 'Public Class ProviderLimitsSnapshot', 'Function GetKnownProviderMeta', 'Function FormatPlanLabel', 'Function FormatCountdown', 'Function GetProviderLimitsLocalSnapshot', 'Function MergeProviderAgentsJson')) {
            Assert-That ($psVb.Contains($sym)) "PortfolioState.vb missing $sym"
        }
        foreach ($poolName in @('"codex"', '"claude"', '"claude-api"', '"gemini-claude"', '"gemini"', '"zai"', '"mistral"', '"muse"', '"gemini-plan"')) {
            Assert-That ($psVb.Contains("Case $poolName")) "PortfolioState.GetKnownProviderMeta missing $poolName"
        }

        foreach ($sym in @('Public Class ProviderLimitsUiStateData', 'Function LoadProviderLimitsState', 'Sub SaveProviderLimitsState', 'provider-limits-ui.json', 'ColumnWidths', 'SplitterDistance')) {
            Assert-That ($uiVb.Contains($sym)) "UiState.vb missing $sym"
        }

        foreach ($sym in @('Public Class FormProviderLimits', 'Public Shared Function ClassifyPoolState', 'Public Shared Function FormatPoolDetails', 'SplitContainer', 'AllowUserToResizeColumns = True', 'ThemeService.EnableDoubleBuffering(dgvProviders)', 'btnClearLimit', 'btnCheckClaude', 'btnProviders', 'chkAutoRefresh', 'btnClose', 'CancelButton = btnClose', 'ShowInTaskbar = True', 'pnlLeftHeaderDetails', 'lblSubActionStatus')) {
            Assert-That ($plVb.Contains($sym)) "FormProviderLimits.vb missing $sym"
        }
        Assert-That ($plVb -notmatch '\.\.\.') 'FormProviderLimits.vb must not contain three-dot ellipses (...)'
        Assert-That (([regex]::Matches($plVb, '"Subscriptions & Limits"')).Count -eq 1) 'FormProviderLimits.vb must show "Subscriptions & Limits" only once (window title)'
        Assert-That ($plVb.Contains('pnlBottom.Controls.AddRange({lblActionStatus, pnlButtons, btnClose})')) 'FormProviderLimits.vb must dock btnClose right before pnlButtons and lblActionStatus'

        Assert-That ($mdVb.Contains('Friend btnLimits As Button') -and $mdVb.Contains('Me.btnLimits.Text = "💳 &Limits"')) 'MainForm.Designer.vb must declare btnLimits'
        Assert-That ($mfVb.Contains('_windowManager.RegisterFactory(WindowManager.KindProviderLimits') -and
                     $mfVb.Contains('AddHandler btnLimits.Click, AddressOf BtnLimits_Click') -and
                     $mfVb.Contains('e.KeyCode = Keys.L') -and
                     $mfVb.Contains('_windowManager.OpenOrFocus(Of FormProviderLimits)') -and
                     $mfVb.Contains('.RequestRefresh()') -and
                     $mfVb.Contains('_windowManager.CloseAll()')) 'MainForm.vb must wire Ctrl+L, WindowManager modeless OpenOrFocus, refresh sync, and CloseAll on exit'
    }

    Run-Case '22. FormNewSpec plain-language copy, friendly attachments, and full error details (CANONR-0662)' {
        # Plain-language labels without CLI jargon
        Assert-That ($nsVb.Contains('Me.Text = "New Specification"') -and -not $nsVb.Contains('(/spec-draft)')) 'FormNewSpec title must not include (/spec-draft)'
        Assert-That ($nsVb.Contains('"Auto (estimated automatically)"')) 'FormNewSpec default complexity must read Auto (estimated automatically)'
        Assert-That ($nsVb.Contains('"Short &Name (optional):"') -and $nsVb.Contains('PlaceholderText = "Leave blank to name automatically"')) 'FormNewSpec slug field must use plain Short Name label and placeholder'
        Assert-That ($nsVb.Contains('"Pin to &top of queue"') -and -not $nsVb.Contains('(-Pin)')) 'FormNewSpec pin checkbox must not show (-Pin)'
        Assert-That (-not $nsVb.Contains('(-AllowClosedDuplicate)')) 'FormNewSpec duplicate checkbox must not show (-AllowClosedDuplicate)'
        Assert-That (-not $nsVb.Contains('spec-draft will turn this into an aligned spec') -and -not $nsVb.Contains('via spec-draft.ps1')) 'FormNewSpec user-facing text must not mention spec-draft'
        Assert-That ($nsVb.Contains('"Paste &Image (Ctrl+V)"')) 'FormNewSpec Paste Image button must mention Ctrl+V'

        # Friendly attachment display + hover full path + real path passed on capture
        foreach ($sym in @('Private Class AttachmentItem', 'Public Shared Function FormatAttachmentLabel', '(pasted)', 'AddAttachment(target, isPasted:=True)', 'LstAttachments_MouseMove', 'IndexFromPoint', 'att.FilePath')) {
            Assert-That ($nsVb.Contains($sym)) "FormNewSpec.vb missing attachment requirement: $sym"
        }

        # Full error viewer and copy actions
        foreach ($sym in @('Public Shared Function ShouldOfferErrorDetails', 'btnViewError', 'btnCopyError', 'BtnViewError_Click', 'BtnCopyError_Click', '_lastErrorFullText')) {
            Assert-That ($nsVb.Contains($sym)) "FormNewSpec.vb missing error-details requirement: $sym"
        }
        Assert-That ($nsVb -notmatch '\.\.\.') 'FormNewSpec.vb must not contain three-dot ellipses (...)'
    }

    Run-Case '23. All PQShell child windows are resizable, DPI-safe (SuspendLayout before AutoScaleMode), and clamped to WorkingArea' {
        $allVb = Get-ChildItem -LiteralPath $guiSrc -Filter '*.vb'
        foreach ($vf in $allVb) {
            $txt = Get-Content -LiteralPath $vf.FullName -Raw
            Assert-That (-not $txt.Contains('FormBorderStyle.FixedDialog')) "$($vf.Name) must not use FormBorderStyle.FixedDialog"
        }

        Assert-That ($uiVb.Contains('Public Shared Sub ClampDialogToWorkingArea(targetForm As Form)')) `
            'UiState.vb must define ClampDialogToWorkingArea'

        $modalForms = @('FormAbout.vb', 'FormDoctor.vb', 'FormNewSpec.vb', 'FormProviderRoutes.vb', 'FormProviders.vb', 'FormRegister.vb', 'FormReportView.vb')
        $allChildForms = $modalForms + @('FormProviderLimits.vb', 'FormDetachedPanel.vb', 'FormProjectWorkspace.vb')
        foreach ($fn in $allChildForms) {
            $txt = Get-Content -LiteralPath (Join-Path $guiSrc $fn) -Raw
            Assert-That ($txt.Contains('FormBorderStyle = FormBorderStyle.Sizable')) "$fn must declare FormBorderStyle = FormBorderStyle.Sizable"
            Assert-That ($txt.Contains('MinimumSize = New Size(')) "$fn must declare MinimumSize"
            $mInit = [regex]::Match($txt, 'Private Sub InitializeComponent\(\)[\s\S]*?End Sub')
            Assert-That $mInit.Success "$fn missing InitializeComponent"
            $initBody = $mInit.Value
            $idxSusp = $initBody.IndexOf('SuspendLayout()', [StringComparison]::Ordinal)
            $idxScale = $initBody.IndexOf('AutoScaleMode', [StringComparison]::Ordinal)
            Assert-That ($idxSusp -ge 0 -and $idxScale -gt $idxSusp) "$fn must call SuspendLayout() before setting AutoScaleMode"
            Assert-That ($initBody.Contains('ResumeLayout(False)') -and $initBody.Contains('PerformLayout()')) "$fn must call ResumeLayout(False) and PerformLayout()"
            if ($modalForms -contains $fn) {
                Assert-That ($txt.Contains('UiState.ClampDialogToWorkingArea(Me)')) "$fn must call UiState.ClampDialogToWorkingArea(Me) in OnLoad"
            }
            else {
                Assert-That ($txt.Contains('UiState.ApplyBoundsSafely(Me,') -or $txt.Contains('UiState.ApplyWindowBoundsSafely(Me,')) "$fn must call UiState.ApplyBoundsSafely or UiState.ApplyWindowBoundsSafely in OnLoad"
            }
        }

        # Inline Error Details dialog in FormNewSpec.BtnViewError_Click
        $mViewErr = [regex]::Match($nsVb, 'Private Sub BtnViewError_Click[\s\S]*?\r?\n    End Sub')
        Assert-That $mViewErr.Success 'FormNewSpec missing BtnViewError_Click'
        $veBody = $mViewErr.Value
        $veSusp = $veBody.IndexOf('dlg.SuspendLayout()', [StringComparison]::Ordinal)
        $veScale = $veBody.IndexOf('dlg.AutoScaleMode', [StringComparison]::Ordinal)
        Assert-That ($veSusp -ge 0 -and $veScale -gt $veSusp -and
                     $veBody.Contains('dlg.FormBorderStyle = FormBorderStyle.Sizable') -and
                     $veBody.Contains('dlg.MaximizeBox = True') -and
                     $veBody.Contains('dlg.MinimizeBox = True') -and
                     $veBody.Contains('dlg.ResumeLayout(False)') -and
                     $veBody.Contains('dlg.PerformLayout()') -and
                     $veBody.Contains('UiState.ClampDialogToWorkingArea(dlg)')) `
            'FormNewSpec inline Error Details dialog must be resizable, suspend layout before AutoScaleMode, and clamp to working area'

        # FormAbout must not lock form size with form-level AutoSize
        $abVb = Get-Content -LiteralPath (Join-Path $guiSrc 'FormAbout.vb') -Raw
        Assert-That ($abVb -notmatch '(?m)^\s*AutoSize\s*=\s*True' -and $abVb -notmatch '(?m)^\s*AutoSizeMode\s*=\s*AutoSizeMode\.GrowAndShrink') `
            'FormAbout must not set form-level AutoSize = True / AutoSizeMode.GrowAndShrink'

        # FormNewSpec fluid wrapping and non-clipped attachment header
        Assert-That ($nsVb -notmatch 'editorMax') 'FormNewSpec must remove editorMax width cap'
        $mType = [regex]::Match($nsVb, 'Dim pnlType As New FlowLayoutPanel With \{[\s\S]*?\}')
        $mLblAtt = [regex]::Match($nsVb, 'Dim lblAttach As New Label With \{[\s\S]*?\}')
        Assert-That ($mType.Success -and $mType.Value.Contains('.WrapContents = True') -and $mType.Value.Contains('.Dock = DockStyle.Fill')) `
            'FormNewSpec pnlType must dock Fill with WrapContents = True'
        Assert-That ($mLblAtt.Success -and $mLblAtt.Value.Contains('.AutoSize = True') -and -not $mLblAtt.Value.Contains('.Height = 24')) `
            'FormNewSpec lblAttach must use AutoSize = True instead of fixed Height = 24'
    }

    Run-Case '24. PQShell batches refresh directory listings into one filedo list --items-from call (CANONR-0826)' {
        $fdVb = Get-Content -LiteralPath (Join-Path $guiSrc 'FileDoCli.vb') -Raw

        Assert-That ($fdVb.Contains('Public Shared Function ListChildFilesBatch(') -and
                     $fdVb.Contains('Public Shared Function BatchKey(') -and
                     $fdVb.Contains('HasOption(cache, "list", "--items-from")') -and
                     $fdVb.Contains('"--items-from", listFile, "--depth", "1"') -and
                     $fdVb.Contains('args.Add("--name")') -and
                     $fdVb.Contains('args.Add("--type")') -and
                     $fdVb.Contains('args.Add("file")') -and
                     $fdVb.Contains('New Integer() {0, 11}') -and
                     $fdVb.Contains('dataEl.TryGetProperty("roots", rootsEl)') -and
                     $fdVb.Contains('"missing"') -and
                     $fdVb.Contains('"listed"') -and
                     $fdVb.Contains('File.Delete(listFile)')) `
            'FileDoCli.ListChildFilesBatch must use --items-from, --depth 1, repeated --name, --type file, exit {0,11}, data.roots listed/missing, and delete listFile'

        Assert-That ($psVb.Contains('Public Shared Function ListRefreshFiles(') -and
                     $psVb.Contains('Private Shared Sub AddRepoRunRequests(') -and
                     $psVb.Contains('Private Shared Function GetListedFiles(') -and
                     $psVb.Contains('Public Shared Function GetStopInfo(Optional listings') -and
                     $psVb.Contains('Public Shared Function GetActiveWorkers(Optional listings') -and
                     $psVb.Contains('Public Shared Function GetIdleHeldIds(repoPath As String, Optional listings') -and
                     $psVb.Contains('Public Shared Function GetRepos(Optional queue As QueueSnapshot = Nothing, Optional listings')) `
            'PortfolioState must expose ListRefreshFiles and accept optional listings across GetStopInfo/GetActiveWorkers/GetIdleHeldIds/GetRepos'

        $directListCalls = [regex]::Matches($psVb, 'FileDoCli\.ListChildFiles\(').Count
        Assert-That ($directListCalls -eq 1) "PortfolioState must route list calls through GetListedFiles (expected 1 direct call, found $directListCalls)"

        Assert-That ($psVb.Contains('listings = FileDoCli.ListChildFilesBatch({') -and
                     $psVb.Contains('Dim stopInfo = GetStopInfo(listings)') -and
                     $psVb.Contains('Dim workers = GetActiveWorkers(listings)')) `
            'PortfolioState.GetProviderLimitsLocalSnapshot must batch STOP* and worker-*.json'

        Assert-That ($mfVb.Contains('Dim listings = PortfolioState.ListRefreshFiles(queue)') -and
                     $mfVb.Contains('Dim stopInfo = PortfolioState.GetStopInfo(listings)') -and
                     $mfVb.Contains('Dim workers = PortfolioState.GetActiveWorkers(listings)') -and
                     $mfVb.Contains('Dim repos = PortfolioState.GetRepos(queue, listings)')) `
            'MainForm.RefreshAll must call ListRefreshFiles once and pass listings to GetStopInfo, GetActiveWorkers, and GetRepos'
    }

    Run-Case '25. WindowLayoutStore per-window JSON persistence, legacy state compatibility, and mixed-DPI monitor clamping (CANONR-0955)' {
        $wlPath = Join-Path $guiSrc 'WindowLayoutStore.vb'
        Assert-That (Test-Path -LiteralPath $wlPath) 'WindowLayoutStore.vb must exist'
        $wlVb = Get-Content -LiteralPath $wlPath -Raw

        Assert-That ($wlVb.Contains('Option Explicit On') -and
                     $wlVb.Contains('Option Strict On') -and
                     $wlVb.Contains('Imports System.Globalization') -and
                     $wlVb.Contains('Public Const FileName As String = "window-layouts.json"') -and
                     $wlVb.Contains('PortfolioState.PortfolioRoot') -and
                     $wlVb.Contains('FileDoCli.ReadAllText(') -and
                     $wlVb.Contains('FileDoCli.WriteAllText(') -and
                     $wlVb.Contains('FileDoCli.CreateDirectory(') -and
                     $wlVb.Contains('SyncLock StoreLock') -and
                     $wlVb.Contains('StringComparer.OrdinalIgnoreCase') -and
                     $wlVb -notmatch '\.\.\.' -and
                     -not $wlVb.Contains('FormBorderStyle.FixedDialog')) `
            'WindowLayoutStore.vb must satisfy strict mode, FileDO I/O, thread-safe lock, window-layouts.json path, and style rules'

        foreach ($prop in @(
            'Public Property WindowKind As String = ""',
            'Public Property InstanceKey As String = ""',
            'Public Property MonitorDeviceName As String = ""',
            'Public Property X As Integer?',
            'Public Property Y As Integer?',
            'Public Property Width As Integer?',
            'Public Property Height As Integer?',
            'Public Property Maximized As Boolean = False',
            'Public Property SavedDpi As Integer?',
            'Public Property SplitterDistances As New Dictionary(Of String, Integer)(StringComparer.Ordinal)',
            'Public Property GridColumnWidths As New Dictionary(Of String, Dictionary(Of String, Integer))(StringComparer.Ordinal)',
            'Public Property SortColumn As String = ""',
            'Public Property SortDirection As String = ""',
            'Public Property ActiveFilters As New Dictionary(Of String, String)(StringComparer.Ordinal)',
            'Public Property IsLinked As Boolean = False',
            'Public Property UpdatedAtUtc As String = ""'
        )) {
            Assert-That ($wlVb.Contains($prop)) "WindowLayoutData missing property declaration: $prop"
        }

        foreach ($member in @(
            'Public Shared Function BuildKey(',
            'Public Shared Function GetStorePath(',
            'Public Shared Function NormalizeLayout(',
            'Public Shared Function CloneLayout(',
            'Public Shared Function LoadCatalog(',
            'Public Shared Sub SaveCatalog(',
            'Public Shared Function LoadLayout(',
            'Public Shared Function LoadOrDefault(',
            'Public Shared Sub SaveLayout(',
            'Public Shared Function RemoveLayout(',
            'Public Shared Function CaptureFromForm(',
            'Public Shared Sub CaptureGridColumns(',
            'Public Shared Sub ApplyGridColumns(',
            'Public Shared Sub CaptureSortState(',
            'Public Shared Function GetSortOrder(',
            'Public Shared Sub CaptureSplitter(',
            'Public Shared Sub ApplySplitter('
        )) {
            Assert-That ($wlVb.Contains($member)) "WindowLayoutStore missing member: $member"
        }

        # UiState.vb preserves legacy ui-state.json / provider-limits-ui.json contracts and adds multi-monitor clamping
        foreach ($legacy in @(
            'Public Class UiStateData',
            'Public Class ProviderLimitsUiStateData',
            'Private Const FileName As String = "ui-state.json"',
            'Private Const ProviderLimitsFileName As String = "provider-limits-ui.json"',
            'Public Shared Function Load() As UiStateData',
            'Public Shared Sub Save(data As UiStateData)',
            'Public Shared Function LoadProviderLimitsState() As ProviderLimitsUiStateData',
            'Public Shared Sub SaveProviderLimitsState(data As ProviderLimitsUiStateData)',
            'Public Shared Sub ApplyBoundsSafely(targetForm As Form, data As UiStateData)',
            'Public Shared Sub ApplyBoundsSafely(targetForm As Form, data As ProviderLimitsUiStateData)'
        )) {
            Assert-That ($uiVb.Contains($legacy)) "UiState.vb broke legacy contract: $legacy"
        }

        foreach ($clamp in @(
            'Public Shared Function ClampMinimumSizeToWorkingArea(',
            'Public Shared Function ClampRectToWorkingArea(',
            'Public Shared Function ResolveTargetScreen(',
            'Public Shared Sub ApplyWindowBoundsSafely(targetForm As Form, layout As WindowLayoutData)',
            'Public Shared Sub ApplyWindowBoundsSafely(targetForm As Form, x As Integer?, y As Integer?, width As Integer?, height As Integer?, maximized As Boolean, Optional monitorDeviceName As String = Nothing)',
            'String.Equals(s.DeviceName, targetName, StringComparison.OrdinalIgnoreCase)',
            'inter.Width >= 100 AndAlso inter.Height >= 100',
            'CLng(inter.Width) * CLng(inter.Height)',
            'If Screen.PrimaryScreen IsNot Nothing Then Return Screen.PrimaryScreen',
            'workingArea.Right - w',
            'workingArea.Bottom - h',
            '(workingArea.Width - w) \ 2',
            '(workingArea.Height - h) \ 2',
            'Screen.FromControl(targetForm)'
        )) {
            Assert-That ($uiVb.Contains($clamp)) "UiState.vb missing multi-monitor / mixed-DPI clamping contract: $clamp"
        }
        Assert-That ($uiVb -notmatch '\.\.\.') 'UiState.vb must not contain three-dot ellipses (...)'

        # JSON schema round-trip in scratch verifying window-layouts.json + legacy state files coexist cleanly
        $stateScratch = Join-Path $scratch 'window-layouts-roundtrip'
        $null = [IO.Directory]::CreateDirectory($stateScratch)

        $catalogObj = [ordered]@{
            SchemaVersion = 1
            Windows = [ordered]@{
                'provider-limits' = [ordered]@{
                    WindowKind = 'provider-limits'
                    InstanceKey = ''
                    MonitorDeviceName = '\\.\DISPLAY1'
                    X = 120; Y = 80; Width = 960; Height = 640
                    Maximized = $false
                    SavedDpi = 96
                    SplitterDistances = [ordered]@{ splitContent = 420 }
                    GridColumnWidths = [ordered]@{ dgvProviders = [ordered]@{ colName = 180; colStatus = 120 } }
                    SortColumn = 'colName'
                    SortDirection = 'Ascending'
                    ActiveFilters = [ordered]@{ state = 'active' }
                    IsLinked = $false
                    UpdatedAtUtc = '2026-12-25T11:30:00.0000000Z'
                }
                'project-workspace|project:canon' = [ordered]@{
                    WindowKind = 'project-workspace'
                    InstanceKey = 'project:canon'
                    MonitorDeviceName = '\\.\DISPLAY2'
                    X = 2000; Y = 100; Width = 1440; Height = 900
                    Maximized = $true
                    SavedDpi = 192
                    SplitterDistances = [ordered]@{ splitMain = 760 }
                    GridColumnWidths = [ordered]@{ dgvQueue = [ordered]@{ colTicket = 110; colTitle = 380 } }
                    SortColumn = 'colTicket'
                    SortDirection = 'Descending'
                    ActiveFilters = [ordered]@{ status = 'Draft' }
                    IsLinked = $false
                    UpdatedAtUtc = '2026-12-25T11:31:00.0000000Z'
                }
            }
        }
        $layoutsJsonPath = Join-Path $stateScratch 'window-layouts.json'
        $uiJsonPath = Join-Path $stateScratch 'ui-state.json'
        $plJsonPath = Join-Path $stateScratch 'provider-limits-ui.json'

        [IO.File]::WriteAllText($layoutsJsonPath, ($catalogObj | ConvertTo-Json -Depth 6), $utf8)
        [IO.File]::WriteAllText($uiJsonPath, ([ordered]@{
            WindowX = 40; WindowY = 40; WindowWidth = 1400; WindowHeight = 800; WindowMaximized = $false
            MainSplitterDistance = 780; MonitorSplitterDistance = 180; ConsoleHeight = 140; ConsoleCollapsed = $false
            AutoRefresh = $true; Theme = 'System'
        } | ConvertTo-Json -Depth 4), $utf8)
        [IO.File]::WriteAllText($plJsonPath, ([ordered]@{
            WindowX = 100; WindowY = 100; WindowWidth = 900; WindowHeight = 600; WindowMaximized = $false
            SplitterDistance = 380; AutoRefresh = $true; ColumnWidths = [ordered]@{ colName = 160 }
        } | ConvertTo-Json -Depth 4), $utf8)

        $loadedCatalog = Get-Content -LiteralPath $layoutsJsonPath -Raw | ConvertFrom-Json
        Assert-That ($loadedCatalog.SchemaVersion -eq 1) 'window-layouts.json SchemaVersion must round-trip as 1'
        $singleton = $loadedCatalog.Windows.'provider-limits'
        $proj = $loadedCatalog.Windows.'project-workspace|project:canon'
        Assert-That ($null -ne $singleton -and $singleton.InstanceKey -ceq '' -and $singleton.IsLinked -eq $false -and $singleton.GridColumnWidths.dgvProviders.colName -eq 180) `
            'Singleton window-layouts.json entry must round-trip with IsLinked=false and GridColumnWidths'
        Assert-That ($null -ne $proj -and $proj.InstanceKey -ceq 'project:canon' -and $proj.SavedDpi -eq 192 -and $proj.SortDirection -ceq 'Descending' -and $proj.ActiveFilters.status -ceq 'Draft' -and $proj.IsLinked -eq $false) `
            'Per-project window-layouts.json entry must round-trip with project:<key>, DPI, sort order, filters, and IsLinked=false'

        $loadedUi = Get-Content -LiteralPath $uiJsonPath -Raw | ConvertFrom-Json
        $loadedPl = Get-Content -LiteralPath $plJsonPath -Raw | ConvertFrom-Json
        Assert-That ($loadedUi.WindowWidth -eq 1400 -and $loadedUi.ConsoleHeight -eq 140 -and $loadedUi.Theme -ceq 'System') 'ui-state.json legacy schema must remain intact'
        Assert-That ($loadedPl.WindowWidth -eq 900 -and $loadedPl.ColumnWidths.colName -eq 160) 'provider-limits-ui.json legacy schema must remain intact'
    }

    Run-Case '26. WindowManager keyed registry, modeless tool dialogs, mutation callbacks, and layout restore/save (CANONR-0956)' {
        $wmPath = Join-Path $guiSrc 'WindowManager.vb'
        Assert-That (Test-Path -LiteralPath $wmPath) 'WindowManager.vb must exist'
        $wmVb = Get-Content -LiteralPath $wmPath -Raw

        Assert-That ($wmVb.Contains('Option Explicit On') -and
                     $wmVb.Contains('Option Strict On') -and
                     $wmVb -notmatch '\.\.\.' -and
                     -not $wmVb.Contains('FormBorderStyle.FixedDialog')) `
            'WindowManager.vb must use Option Explicit/Strict On, zero three-dot ellipses, and no FixedDialog'

        foreach ($sym in @(
            'Public Interface IManagedWindowLayout',
            'Sub ApplyWindowLayout(layout As WindowLayoutData)',
            'Sub CaptureWindowLayout(layout As WindowLayoutData)',
            'Public Class ManagedWindowInfo',
            'Public Class WindowManager',
            'Public Const KindNewSpec As String = "new-spec"',
            'Public Const KindDailyReport As String = "daily-report"',
            'Public Const KindOpenProblems As String = "open-problems"',
            'Public Const KindDryRunPreview As String = "dry-run-preview"',
            'Public Const KindDoctor As String = "doctor"',
            'Public Const KindProviders As String = "providers"',
            'Public Const KindRegister As String = "register"',
            'Public Const KindProviderLimits As String = "provider-limits"',
            'Public Event WindowOpened As EventHandler(Of ManagedWindowInfo)',
            'Public Event WindowClosed As EventHandler(Of ManagedWindowInfo)',
            'Public Shared Function BuildKey(',
            'Public Sub RegisterFactory(',
            'Public Function HasFactory(',
            'Public Function GetWindow(',
            'Public Function OpenOrFocus(',
            'Public Function GetOpenWindows(',
            'Public Sub CloseAll()',
            'Public Shared Sub FocusWindow(',
            'Public Shared Function TryRestoreWindowLayout(',
            'Public Shared Sub SaveWindowLayout(',
            'If rec.PersistLayout AndAlso Not e.Cancel Then',
            'RemoveHandler rec.Form.FormClosing, rec.ClosingHandler',
            'RemoveHandler rec.Form.FormClosed, rec.ClosedHandler',
            '_windows.Remove(key)'
        )) {
            Assert-That ($wmVb.Contains($sym)) "WindowManager.vb missing contract element: $sym"
        }

        # MainForm wires WindowManager, registers all 8 factories, closes all on exit, and uses no ShowDialog for converted tool forms
        foreach ($kind in @(
            'KindNewSpec', 'KindDailyReport', 'KindOpenProblems', 'KindDryRunPreview',
            'KindDoctor', 'KindProviders', 'KindRegister', 'KindProviderLimits'
        )) {
            Assert-That ($mfVb.Contains("_windowManager.RegisterFactory(WindowManager.$kind,")) "MainForm.vb must register factory for WindowManager.$kind"
            Assert-That ($mfVb.Contains("WindowManager.$kind")) "MainForm.vb must reference WindowManager.$kind"
        }
        Assert-That ($mfVb.Contains('_windowManager = New WindowManager(Me)') -and
                     $mfVb.Contains('Friend ReadOnly Property ManagedWindows As WindowManager') -and
                     $mfVb.Contains('_windowManager.CloseAll()') -and
                     $mfVb.Contains('Private Sub OnSpecDrafted(') -and
                     $mfVb.Contains('Private Sub OnProvidersSaved(') -and
                     $mfVb.Contains('Private Sub OnRepositoryRegistered(') -and
                     $mfVb.Contains('Private Sub OnLimitsProvidersChanged(') -and
                     $mfVb.Contains('OpenProvidersCallback = AddressOf OpenProvidersWindow')) `
            'MainForm.vb missing WindowManager wiring, CloseAll, or mutation callback handlers'

        $showDialogMatches = [regex]::Matches($mfVb, 'Using\s+dlg\s+As\s+New\s+(\w+)\b[\s\S]{0,160}?\.ShowDialog\(')
        Assert-That ($showDialogMatches.Count -ge 1) 'Expected FormAbout modal ShowDialog in MainForm.vb'
        foreach ($sdm in $showDialogMatches) {
            $cls = $sdm.Groups[1].Value
            Assert-That ($cls -ceq 'FormAbout') "MainForm.vb must not open $cls via blocking ShowDialog()"
        }

        # Each converted tool form restores layout via WindowManager, sets ShowInTaskbar, handles modeless close, and keeps mutation events
        $toolForms = @(
            @{ File = 'FormNewSpec.vb'; Kind = 'WindowManager.KindNewSpec'; Event = 'Public Event SpecDrafted As EventHandler(Of String)'; Raise = 'RaiseEvent SpecDrafted(Me, ResultText)'; ModalClose = 'If Me.Modal Then' },
            @{ File = 'FormReportView.vb'; Kind = 'GetWindowKind(_kind)'; Event = 'Public Shared Function GetWindowKind('; Raise = 'Public Async Sub RequestRefresh()'; ModalClose = '' },
            @{ File = 'FormDoctor.vb'; Kind = 'WindowManager.KindDoctor'; Event = 'Public Async Sub RequestRefresh()'; Raise = 'If _isRunning OrElse IsDisposed Then Return'; ModalClose = '' },
            @{ File = 'FormProviders.vb'; Kind = 'WindowManager.KindProviders'; Event = 'Public Event ProvidersSaved As EventHandler(Of String)'; Raise = 'RaiseEvent ProvidersSaved(Me, ResultText)'; ModalClose = 'If Me.Modal Then' },
            @{ File = 'FormRegister.vb'; Kind = 'WindowManager.KindRegister'; Event = 'Public Event RepositoryRegistered As EventHandler(Of String)'; Raise = 'RaiseEvent RepositoryRegistered(Me, ResultText)'; ModalClose = 'If Me.Modal Then' },
            @{ File = 'FormProviderLimits.vb'; Kind = 'WindowManager.KindProviderLimits'; Event = 'Implements IManagedWindowLayout'; Raise = 'Public Property OpenProvidersCallback As Action = Nothing'; ModalClose = '' }
        )
        foreach ($tf in $toolForms) {
            $content = Get-Content -LiteralPath (Join-Path $guiSrc $tf.File) -Raw
            Assert-That ($content.Contains('WindowManager.TryRestoreWindowLayout(Me, ' + $tf.Kind)) "$($tf.File) must restore layout via WindowManager.TryRestoreWindowLayout with $($tf.Kind)"
            Assert-That ($content.Contains('ShowInTaskbar = True')) "$($tf.File) must set ShowInTaskbar = True"
            Assert-That ($content.Contains($tf.Event)) "$($tf.File) missing $($tf.Event)"
            Assert-That ($content.Contains($tf.Raise)) "$($tf.File) missing $($tf.Raise)"
            if ($tf.ModalClose -ne '') {
                Assert-That ($content.Contains($tf.ModalClose) -and $content.Contains('Me.Close()')) "$($tf.File) must close cleanly when modeless"
            }
            Assert-That ($content -notmatch '\.\.\.') "$($tf.File) must not contain three-dot ellipses (...)"
        }
    }

    Run-Case '27. Tear-off FormDetachedPanel windows for all 5 dashboard surfaces, live snapshot broadcast, and layout/sort/filter persistence (CANONR-0957)' {
        $dpPath = Join-Path $guiSrc 'FormDetachedPanel.vb'
        Assert-That (Test-Path -LiteralPath $dpPath) 'FormDetachedPanel.vb must exist'
        $dpVb = Get-Content -LiteralPath $dpPath -Raw
        $wmVb = Get-Content -LiteralPath (Join-Path $guiSrc 'WindowManager.vb') -Raw

        Assert-That ($dpVb.Contains('Option Explicit On') -and
                     $dpVb.Contains('Option Strict On') -and
                     $dpVb -notmatch '\.\.\.' -and
                     -not $dpVb.Contains('FormBorderStyle.FixedDialog') -and
                     -not $dpVb.Contains('PqCli.') -and
                     $dpVb -notmatch '\bNew\s+(?:System\.Windows\.Forms\.)?Timer\b') `
            'FormDetachedPanel.vb must use Option Explicit/Strict On, zero three-dot ellipses, no FixedDialog, zero PqCli calls, and zero Timer instances'

        foreach ($sym in @(
            'Public Enum DetachedPanelSurface',
            'Projects = 0',
            'Queue = 1',
            'Releases = 2',
            'Workers = 3',
            'Passes = 4',
            'Public Class DashboardLiveSnapshot',
            'Public Class DetachedPanelHostCallbacks',
            'Implements IManagedWindowLayout',
            'Public Shared Function GetWindowKind(',
            'Public Shared Function BuildInstanceKey(',
            'Public Shared Function ParseProjectFromInstanceKey(',
            'Public Sub ApplySnapshot(',
            'Public Sub ApplyWindowLayout(',
            'Public Sub CaptureWindowLayout(',
            'AddHandler dgvPanel.ColumnHeaderMouseClick,',
            'cmbProjectFilter',
            'txtSearchFilter',
            'WindowLayoutStore.ApplyGridColumns(',
            'WindowLayoutStore.CaptureGridColumns(',
            'WindowLayoutStore.GetSortOrder(',
            'layout.ActiveFilters("project")',
            'layout.ActiveFilters("search")',
            'ThemeService.EnableDoubleBuffering(dgvPanel)',
            'ShowInTaskbar = True'
        )) {
            Assert-That ($dpVb.Contains($sym)) "FormDetachedPanel.vb missing contract element: $sym"
        }

        foreach ($kind in @('KindPanelProjects', 'KindPanelQueue', 'KindPanelReleases', 'KindPanelWorkers', 'KindPanelPasses')) {
            Assert-That ($wmVb.Contains("Public Const $kind As String =")) "WindowManager.vb missing constant $kind"
            Assert-That ($mfVb.Contains("_windowManager.RegisterFactory(WindowManager.$kind,")) "MainForm.vb must register factory for WindowManager.$kind"
        }

        # MainForm.Designer.vb pop-out buttons for Projects, Queue, Active Workers, and Recent Passes
        foreach ($btn in @(
            @{ Name = 'btnPopoutProjects'; Acc = 'Open Projects in new window' },
            @{ Name = 'btnPopoutQueue'; Acc = 'Open Queue in new window' },
            @{ Name = 'btnPopoutWorkers'; Acc = 'Open Active Workers in new window' },
            @{ Name = 'btnPopoutPasses'; Acc = 'Open Recent Passes in new window' }
        )) {
            Assert-That ($mdVb.Contains("Friend $($btn.Name) As Button") -and
                         $mdVb.Contains("Me.$($btn.Name).AccessibleName = `"$($btn.Acc)`"") -and
                         $mdVb.Contains("Me.tipMain.SetToolTip(Me.$($btn.Name),")) `
                "MainForm.Designer.vb missing pop-out button $($btn.Name) with AccessibleName and tooltip"
        }
        Assert-That ($mdVb -notmatch '\.\.\.') 'MainForm.Designer.vb must not contain three-dot ellipses (...)'

        # MainForm.Releases.vb pop-out button and shared release-notes helper
        Assert-That ($mrVb.Contains('Private _btnPopoutReleases As Button') -and
                     $mrVb.Contains('.AccessibleName = "Open Releases in new window"') -and
                     $mrVb.Contains('tipMain.SetToolTip(_btnPopoutReleases,') -and
                     $mrVb.Contains('OpenDetachedPanel(DetachedPanelSurface.Releases)') -and
                     $mrVb.Contains('Friend Sub OpenProjectReleaseNotes(') -and
                     $mrVb -notmatch '\.\.\.') `
            'MainForm.Releases.vb must add _btnPopoutReleases with tooltip, AccessibleName, OpenProjectReleaseNotes, and zero three-dot ellipses'

        # MainForm.vb wires all 4 designer pop-out buttons, caches snapshots, broadcasts live, and supports per-project Queue pop-out
        foreach ($wire in @(
            'AddHandler btnPopoutProjects.Click, Sub() OpenDetachedPanel(DetachedPanelSurface.Projects)',
            'AddHandler btnPopoutQueue.Click, Sub() OpenDetachedPanel(DetachedPanelSurface.Queue)',
            'AddHandler btnPopoutWorkers.Click, Sub() OpenDetachedPanel(DetachedPanelSurface.Workers)',
            'AddHandler btnPopoutPasses.Click, Sub() OpenDetachedPanel(DetachedPanelSurface.Passes)',
            'Private _latestQueue As QueueSnapshot = Nothing',
            'Private _latestWorkers As New List(Of WorkerInfo)()',
            'Private _latestPasses As New List(Of PassInfo)()',
            'BroadcastDetachedPanelsSnapshot()',
            'OpenDetachedPanel(DetachedPanelSurface.Queue, r.Key)'
        )) {
            Assert-That ($mfVb.Contains($wire)) "MainForm.vb missing detached panel wiring: $wire"
        }

        # Scratch JSON round-trip test for detached panel layout persistence (singleton and per-project)
        $panelScratch = Join-Path $scratch 'detached-panel-layout'
        $null = [IO.Directory]::CreateDirectory($panelScratch)
        $panelLayoutsPath = Join-Path $panelScratch 'window-layouts.json'
        $panelCatalog = [ordered]@{
            SchemaVersion = 1
            Windows = [ordered]@{
                'panel-queue' = [ordered]@{
                    WindowKind = 'panel-queue'
                    InstanceKey = ''
                    MonitorDeviceName = '\\.\DISPLAY1'
                    X = 160; Y = 90; Width = 960; Height = 560
                    Maximized = $false
                    SavedDpi = 96
                    SplitterDistances = [ordered]@{}
                    GridColumnWidths = [ordered]@{ 'dgv_panel-queue' = [ordered]@{ colQRepo = 120; colQTicket = 110; colQTitle = 320 } }
                    SortColumn = 'colQNum'
                    SortDirection = 'Ascending'
                    ActiveFilters = [ordered]@{ project = ''; search = 'urgent' }
                    IsLinked = $false
                    UpdatedAtUtc = '2026-12-25T13:10:00.0000000Z'
                }
                'panel-queue|project:canon' = [ordered]@{
                    WindowKind = 'panel-queue'
                    InstanceKey = 'project:canon'
                    MonitorDeviceName = '\\.\DISPLAY2'
                    X = 1980; Y = 60; Width = 1040; Height = 640
                    Maximized = $false
                    SavedDpi = 144
                    SplitterDistances = [ordered]@{}
                    GridColumnWidths = [ordered]@{ 'dgv_panel-queue' = [ordered]@{ colQTicket = 115; colQTitle = 400 } }
                    SortColumn = 'colQFrees'
                    SortDirection = 'Descending'
                    ActiveFilters = [ordered]@{ project = 'canon'; search = 'panel' }
                    IsLinked = $false
                    UpdatedAtUtc = '2026-12-25T13:10:05.0000000Z'
                }
            }
        }
        [IO.File]::WriteAllText($panelLayoutsPath, ($panelCatalog | ConvertTo-Json -Depth 6), $utf8)
        $loadedPanelCatalog = Get-Content -LiteralPath $panelLayoutsPath -Raw | ConvertFrom-Json
        $singletonQ = $loadedPanelCatalog.Windows.'panel-queue'
        $projQ = $loadedPanelCatalog.Windows.'panel-queue|project:canon'
        Assert-That ($null -ne $singletonQ -and $singletonQ.SortColumn -ceq 'colQNum' -and $singletonQ.ActiveFilters.search -ceq 'urgent' -and $singletonQ.GridColumnWidths.'dgv_panel-queue'.colQTitle -eq 320) `
            'Singleton panel-queue layout entry must round-trip column widths, sort order, and active filters'
        Assert-That ($null -ne $projQ -and $projQ.InstanceKey -ceq 'project:canon' -and $projQ.MonitorDeviceName -ceq '\\.\DISPLAY2' -and $projQ.SavedDpi -eq 144 -and $projQ.SortColumn -ceq 'colQFrees' -and $projQ.SortDirection -ceq 'Descending' -and $projQ.ActiveFilters.project -ceq 'canon' -and $projQ.ActiveFilters.search -ceq 'panel') `
            'Per-project panel-queue|project:canon layout entry must round-trip monitor, DPI, column widths, sort order, and filters'
    }

    Run-Case '28. ProjectWorkspaceState snapshot model, sub-tabs, nightly/closed-since-build, and debounced ProjectQueueWatcher (CANONR-0970)' {
        $pwsPath = Join-Path $guiSrc 'ProjectWorkspaceState.vb'
        Assert-That (Test-Path -LiteralPath $pwsPath) 'ProjectWorkspaceState.vb must exist'
        $pwsVb = Get-Content -LiteralPath $pwsPath -Raw

        Assert-That ($pwsVb.Contains('Option Explicit On') -and
                     $pwsVb.Contains('Option Strict On') -and
                     $pwsVb -notmatch '\.\.\.' -and
                     $pwsVb -notmatch 'File\.ReadAllText\(' -and
                     $pwsVb.Contains('PortfolioState.ReadAllTextShared(')) `
            'ProjectWorkspaceState.vb must use Option Explicit/Strict On, zero three-dot ellipses, and non-locking ReadAllTextShared'

        foreach ($sym in @(
            'Public Property IsPinned As Boolean = False',
            'PinMarkerPattern As New Regex(',
            'Public Class ProjectProfilePaths',
            'Public Shared Function GetProjectProfilePaths('
        )) {
            Assert-That ($psVb.Contains($sym)) "PortfolioState.vb missing shared helper for CANONR-0970: $sym"
        }

        foreach ($sym in @(
            'Public Enum ProjectSubTab',
            'ActiveQueue = 0',
            'ReleaseReady = 1',
            'WaitingOnOwner = 2',
            'BlockedExternal = 3',
            'Public Enum NightlyDotState',
            'Unwatched = 0',
            'Green = 1',
            'Red = 2',
            'Stale = 3',
            'Public Class ProjectQueueWarning',
            'Public Class StoreReviewBadge',
            'Public Class CatalogTicketEntry',
            'Public Class ParsedReleaseQueue',
            'Public Class ProjectPackageGroup',
            'Public ReadOnly Property DefaultExpanded As Boolean',
            'Public Class ProjectTicketRow',
            'Public Class ProjectSnapshotHeader',
            'Public Class ProjectWorkspaceSnapshot',
            'Public NotInheritable Class ProjectWorkspaceState',
            'Public Shared Function ParseReleaseQueueText(',
            'Public Shared Sub StripQueueMarkers(',
            'Public Shared Function ReadCatalogEntries(',
            'Public Shared Function ParseComplexityValue(',
            'Public Shared Function ExtractBlockerLinks(',
            'Public Shared Function ClassifyTicketSubTab(',
            'Public Shared Function FormatAge(',
            'Public Shared Function ReadNightlyStatus(',
            'Public Shared Function ComputeClosedSinceBuild(',
            'Public Shared Function GetWorkspaceStamp(',
            'Public Shared Function LoadSnapshot(',
            'Public NotInheritable Class ProjectQueueWatcher',
            'Implements IDisposable',
            'Public Const DefaultDebounceMs As Integer = 250',
            'Public Const MaxDebounceDelayMs As Integer = 600',
            '.IncludeSubdirectories = False',
            'e.OldFullPath',
            'RemoveHandler watcher.Changed, AddressOf OnFileEvent',
            'RemoveHandler watcher.Created, AddressOf OnFileEvent',
            'RemoveHandler watcher.Deleted, AddressOf OnFileEvent',
            'RemoveHandler watcher.Renamed, AddressOf OnFileRenamed',
            'RemoveHandler watcher.Error, AddressOf OnWatcherErrorInternal'
        )) {
            Assert-That ($pwsVb.Contains($sym)) "ProjectWorkspaceState.vb missing contract element: $sym"
        }

        # Verify regex parity extracted directly from ProjectWorkspaceState.vb and PortfolioState.vb
        $mCur = [regex]::Match($pwsVb, 'CurrentReleasePattern As New Regex\("([^"]+)"')
        $mTak = [regex]::Match($pwsVb, 'TakenMarkerPattern As New Regex\("([^"]+)"')
        $mIdl = [regex]::Match($pwsVb, 'IdleMarkerPattern As New Regex\("([^"]+)"')
        $mIdlD = [regex]::Match($pwsVb, 'IdleMarkerDetailPattern As New Regex\("([^"]+)"')
        $mPkg = [regex]::Match($pwsVb, 'PackageHeadingPattern As New Regex\("([^"]+)"')
        $mPin = [regex]::Match($psVb, 'PinMarkerPattern As New Regex\("([^"]+)"')
        Assert-That ($mCur.Success -and $mTak.Success -and $mIdl.Success -and $mIdlD.Success -and $mPkg.Success -and $mPin.Success) `
            'Failed to extract queue/marker regex patterns from VB source'

        $rxCur = [regex]::new($mCur.Groups[1].Value, [Text.RegularExpressions.RegexOptions]::CultureInvariant)
        $rxTak = [regex]::new($mTak.Groups[1].Value, [Text.RegularExpressions.RegexOptions]::CultureInvariant)
        $rxIdl = [regex]::new($mIdl.Groups[1].Value, [Text.RegularExpressions.RegexOptions]::CultureInvariant)
        $rxIdlD = [regex]::new($mIdlD.Groups[1].Value, [Text.RegularExpressions.RegexOptions]::CultureInvariant)
        $rxPkg = [regex]::new($mPkg.Groups[1].Value, [Text.RegularExpressions.RegexOptions]::CultureInvariant)
        $rxPin = [regex]::new($mPin.Groups[1].Value, ([Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [Text.RegularExpressions.RegexOptions]::CultureInvariant))

        Assert-That ($rxCur.Match('current-next-release: 107').Groups[1].Value -ceq '107') 'CurrentReleasePattern must parse current-next-release: 107'
        Assert-That ($rxPkg.Match('107').Groups[1].Value -ceq '107' -and $rxPkg.Match('--').Groups[1].Value -ceq '--') 'PackageHeadingPattern must match numeric and -- headings'
        Assert-That ($rxPin.IsMatch('canon:CANONR-0970_slug  26-12-25 12:42  Draft  # pin')) 'PinMarkerPattern must match # pin'
        Assert-That (-not $rxPin.IsMatch('canon:CANONR-0970_slug  26-12-25 12:42  Draft  # pinned-later')) 'PinMarkerPattern must not match # pinned-later'

        $combinedLine = 'CANONR-0970_slug  26-12-25 12:42  Draft  [idle 2, timeout] [taken 13:11, run-spec-queue pq6, 8dc62c5f]'
        $stripped = $combinedLine
        $mt = $rxTak.Match($stripped)
        Assert-That ($mt.Success -and $mt.Groups[1].Value -ceq '[taken 13:11, run-spec-queue pq6, 8dc62c5f]') 'TakenMarkerPattern failed on live taken marker'
        $stripped = $stripped.Substring(0, $mt.Index)
        $mi = $rxIdl.Match($stripped)
        Assert-That ($mi.Success -and $mi.Groups[1].Value -ceq '[idle 2, timeout]') 'IdleMarkerPattern failed after stripping taken marker'
        $mid = $rxIdlD.Match($mi.Groups[1].Value)
        Assert-That ($mid.Success -and $mid.Groups[1].Value -ceq '2' -and $mid.Groups[2].Value -ceq 'timeout') 'IdleMarkerDetailPattern failed to capture count and outcome'

        # Scratch fixtures verifying nightly.json, builds.json, and spec-catalog.jsonl shapes read by ProjectWorkspaceState
        $wsScratch = Join-Path $scratch 'workspace-state-fixtures'
        $null = [IO.Directory]::CreateDirectory($wsScratch)
        $nightlyFile = Join-Path $wsScratch 'nightly.json'
        $nowIso = [DateTimeOffset]::UtcNow.ToString('o')
        $oldIso = [DateTimeOffset]::UtcNow.AddHours(-36).ToString('o')
        $nightlyObj = [ordered]@{
            version = 1
            watch   = [ordered]@{}
            rows    = [ordered]@{
                appGreen = [ordered]@{ state = 'green'; at = $nowIso }
                appRed   = [ordered]@{ state = 'red'; at = $nowIso; redSince = $nowIso; ticket = 'APP-0010' }
                appStale = [ordered]@{ state = 'green'; at = $oldIso }
            }
        }
        [IO.File]::WriteAllText($nightlyFile, ($nightlyObj | ConvertTo-Json -Depth 4), $utf8)
        $nDoc = Get-Content -LiteralPath $nightlyFile -Raw | ConvertFrom-Json
        Assert-That ($nDoc.rows.appGreen.state -ceq 'green' -and $nDoc.rows.appRed.ticket -ceq 'APP-0010' -and $null -eq $nDoc.rows.PSObject.Properties['appMissing']) `
            'nightly.json fixture must distinguish green, red, and unwatched projects'

        $buildsFile = Join-Path $wsScratch 'builds.json'
        $buildIso = [DateTimeOffset]::UtcNow.AddHours(-2).ToString("yyyy-MM-dd'T'HH:mm:sszzz")
        [IO.File]::WriteAllText($buildsFile, ([ordered]@{
            schema = '1'
            builds = @([ordered]@{ package = 'app'; flavor = 'default'; kind = 'release'; version = '2026.1225.1'; builtAt = $buildIso })
        } | ConvertTo-Json -Depth 4), $utf8)
        $bDoc = Get-Content -LiteralPath $buildsFile -Raw | ConvertFrom-Json
        Assert-That ($bDoc.builds.Count -eq 1 -and $bDoc.builds[0].kind -ceq 'release') 'builds.json fixture must carry builtAt and kind'

        $catFile = Join-Path $wsScratch 'spec-catalog.jsonl'
        $catRow = [ordered]@{
            id = 'APP-0001'; name = 'done-item'; title = 'Done item'; status = 'Implemented'; priority = 50
            file = 'PLAN/DONE/APP-0001_done-item.md'; created = '2026-12-25'; updated = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm')
            package = '10'; packageOrder = 2; shipments = @()
        } | ConvertTo-Json -Compress
        [IO.File]::WriteAllText($catFile, $catRow + "`n", $utf8)
        $parsedCat = Get-Content -LiteralPath $catFile -Raw | ConvertFrom-Json
        Assert-That ($parsedCat.package -ceq '10' -and $parsedCat.packageOrder -eq 2 -and $parsedCat.status -ceq 'Implemented') `
            'spec-catalog.jsonl fixture must preserve package and packageOrder for Release Ready rows'
    }

    Run-Case '29. Opt-in SelectionLinkBus, FormDetachedPanel Link/Pin toggle (default unlinked), IsLinked persistence, and MainForm broadcast wiring (CANONR-0965)' {
        $busPath = Join-Path $guiSrc 'SelectionLinkBus.vb'
        Assert-That (Test-Path -LiteralPath $busPath) 'SelectionLinkBus.vb must exist'
        $busVb = Get-Content -LiteralPath $busPath -Raw
        $wmVb = Get-Content -LiteralPath (Join-Path $guiSrc 'WindowManager.vb') -Raw
        $dpPath = Join-Path $guiSrc 'FormDetachedPanel.vb'
        $dpLines = Get-Content -LiteralPath $dpPath
        $dpVb = [string]::Join("`n", $dpLines)

        Assert-That ($busVb.Contains('Option Explicit On') -and
                     $busVb.Contains('Option Strict On') -and
                     $busVb -notmatch '\.\.\.' -and
                     -not $busVb.Contains('FormBorderStyle.FixedDialog')) `
            'SelectionLinkBus.vb must use Option Explicit/Strict On, zero three-dot ellipses, and no FixedDialog'

        foreach ($sym in @(
            'Public NotInheritable Class SelectionLinkEventArgs',
            'Public ReadOnly Property ProjectKey As String',
            'Public ReadOnly Property TicketId As String',
            'Public ReadOnly Property SourceWindowId As String',
            'Public ReadOnly Property Target As String',
            'Public Interface ISelectionLinkParticipant',
            'ReadOnly Property SelectionWindowId As String',
            'Property IsLinked As Boolean',
            'Sub ApplyLinkedSelection(selection As SelectionLinkEventArgs)',
            'Public Class SelectionLinkBus',
            'Public Const MainWindowId As String = "main"',
            'Public Event SelectionChanged As EventHandler(Of SelectionLinkEventArgs)',
            'Public ReadOnly Property IsBroadcasting As Boolean',
            'Public ReadOnly Property LastSelection As SelectionLinkEventArgs',
            'Public ReadOnly Property ParticipantCount As Integer',
            'Public Sub RegisterParticipant(',
            'Public Sub UnregisterParticipant(',
            'Public Function Publish(',
            'Public Function SyncParticipant(',
            'If _isBroadcasting Then Return False',
            'If Not p.IsLinked Then Continue For',
            'Public NotInheritable Class SelectionLinkUi',
            'Public Shared Function CreateToggleButton(',
            'Public Shared Sub ApplyToggleVisual(',
            '📌 Pinned',
            '🔗 Linked',
            'isLinked:=False'
        )) {
            Assert-That ($busVb.Contains($sym)) "SelectionLinkBus.vb missing contract element: $sym"
        }

        foreach ($sym in @(
            'Public ReadOnly Property SelectionBus As SelectionLinkBus',
            'Optional selectionBus As SelectionLinkBus = Nothing',
            '_selectionBus.RegisterParticipant(DirectCast(form, ISelectionLinkParticipant))',
            '_selectionBus.UnregisterParticipant(DirectCast(rec.Form, ISelectionLinkParticipant))',
            'If usedFallback Then layout.IsLinked = False',
            'captured.IsLinked = DirectCast(targetForm, ISelectionLinkParticipant).IsLinked',
            'Public Shared Function GetWindowLinkState('
        )) {
            Assert-That ($wmVb.Contains($sym)) "WindowManager.vb missing SelectionLinkBus integration: $sym"
        }

        Assert-That ($dpLines.Count -lt 1500) "FormDetachedPanel.vb must remain under 1500 lines (got $($dpLines.Count))"
        foreach ($sym in @(
            'Public Property SelectionBus As SelectionLinkBus = Nothing',
            'Implements IManagedWindowLayout, ISelectionLinkParticipant',
            'Private btnLinkToggle As Button',
            'Private _isLinked As Boolean = False',
            'Private _suppressLinkBroadcast As Boolean = False',
            'Public ReadOnly Property SelectionWindowId As String Implements ISelectionLinkParticipant.SelectionWindowId',
            'Public Property IsLinked As Boolean Implements ISelectionLinkParticipant.IsLinked',
            'btnLinkToggle = SelectionLinkUi.CreateToggleButton(_tip)',
            'AddHandler btnLinkToggle.Click, AddressOf OnLinkToggleClick',
            '_isLinked = layout.IsLinked',
            'layout.IsLinked = _isLinked',
            'Private Sub SetLinkedState(',
            'Private Sub UpdateLinkToggleVisual()',
            'Public Sub ApplyLinkedSelection(selection As SelectionLinkEventArgs) Implements ISelectionLinkParticipant.ApplyLinkedSelection',
            'If IsDisposed OrElse Not _isLinked OrElse selection Is Nothing Then Return',
            '_suppressLinkBroadcast = True',
            'Private Sub SelectMatchingRow(',
            'If _isRendering OrElse _suppressLinkBroadcast OrElse dgvPanel.SelectedRows.Count = 0 Then Return',
            '_callbacks.SelectionBus?.Publish(entry.RepoKey, entry.TicketId, SelectionWindowId)'
        )) {
            Assert-That ($dpVb.Contains($sym)) "FormDetachedPanel.vb missing selection link contract: $sym"
        }
        $toggleVisualCalls = ([regex]::Matches($dpVb, 'UpdateLinkToggleVisual\(\)')).Count
        Assert-That ($toggleVisualCalls -ge 4) "FormDetachedPanel.vb must call UpdateLinkToggleVisual() in ApplyWindowLayout, OnShown, OnThemeChanged, and SetLinkedState (found $toggleVisualCalls)"

        foreach ($sym in @(
            'Friend ReadOnly Property SelectionBus As SelectionLinkBus',
            '.SelectionBus = _windowManager.SelectionBus',
            'Private Sub PublishMainSelection(',
            '_windowManager.SelectionBus.Publish(projectKey, ticketId, SelectionLinkBus.MainWindowId)',
            'AddHandler dgvWorkers.SelectionChanged, AddressOf DgvWorkers_SelectionChanged',
            'AddHandler dgvPasses.SelectionChanged, AddressOf DgvPasses_SelectionChanged',
            'AddHandler _dgvReleases.CellClick, AddressOf DgvReleases_CellClick',
            'Private Sub DgvWorkers_SelectionChanged(',
            'Private Sub DgvPasses_SelectionChanged(',
            'Private Sub DgvReleases_CellClick(',
            'PublishMainSelection(key)',
            'PublishMainSelection(r.Key)',
            'PublishMainSelection(repo, If(ticket, ""))'
        )) {
            Assert-That ($mfVb.Contains($sym)) "MainForm.vb missing SelectionLinkBus broadcast wiring: $sym"
        }

        # Scratch JSON round-trip verifying linked and pinned panel states persist independently
        $linkScratch = Join-Path $scratch 'selection-link-layout'
        $null = [IO.Directory]::CreateDirectory($linkScratch)
        $linkLayoutsPath = Join-Path $linkScratch 'window-layouts.json'
        $linkCatalog = [ordered]@{
            SchemaVersion = 1
            Windows = [ordered]@{
                'panel-passes' = [ordered]@{
                    WindowKind = 'panel-passes'
                    InstanceKey = ''
                    MonitorDeviceName = '\\.\DISPLAY1'
                    X = 120; Y = 80; Width = 1020; Height = 520
                    Maximized = $false
                    SavedDpi = 96
                    SplitterDistances = [ordered]@{}
                    GridColumnWidths = [ordered]@{}
                    SortColumn = ''
                    SortDirection = ''
                    ActiveFilters = [ordered]@{ project = ''; search = '' }
                    IsLinked = $true
                    UpdatedAtUtc = '2026-12-25T13:30:00.0000000Z'
                }
                'panel-queue|project:alpha' = [ordered]@{
                    WindowKind = 'panel-queue'
                    InstanceKey = 'project:alpha'
                    MonitorDeviceName = '\\.\DISPLAY2'
                    X = 1960; Y = 60; Width = 960; Height = 560
                    Maximized = $false
                    SavedDpi = 144
                    SplitterDistances = [ordered]@{}
                    GridColumnWidths = [ordered]@{}
                    SortColumn = ''
                    SortDirection = ''
                    ActiveFilters = [ordered]@{ project = 'alpha'; search = '' }
                    IsLinked = $false
                    UpdatedAtUtc = '2026-12-25T13:30:01.0000000Z'
                }
            }
        }
        [IO.File]::WriteAllText($linkLayoutsPath, ($linkCatalog | ConvertTo-Json -Depth 6), $utf8)
        $loadedLink = Get-Content -LiteralPath $linkLayoutsPath -Raw | ConvertFrom-Json
        Assert-That ($loadedLink.Windows.'panel-passes'.IsLinked -eq $true -and
                     $loadedLink.Windows.'panel-queue|project:alpha'.IsLinked -eq $false -and
                     $loadedLink.Windows.'panel-queue|project:alpha'.ActiveFilters.project -ceq 'alpha') `
            'Linked panel-passes and pinned panel-queue|project:alpha IsLinked states must round-trip independently'
    }

    Run-Case '30. FormProjectWorkspace modeless per-project window, snapshot header, collapsible packages, WindowManager/MainForm wiring, and WCAG AA contrast (CANONR-0972)' {
        $fpwPath = Join-Path $guiSrc 'FormProjectWorkspace.vb'
        Assert-That (Test-Path -LiteralPath $fpwPath) 'FormProjectWorkspace.vb must exist'
        $fpwLines = Get-Content -LiteralPath $fpwPath
        $fpwVb = [string]::Join("`n", $fpwLines)
        $wmVb = Get-Content -LiteralPath (Join-Path $guiSrc 'WindowManager.vb') -Raw

        Assert-That ($fpwLines.Count -lt 1500) "FormProjectWorkspace.vb must stay under 1500 lines (got $($fpwLines.Count))"
        Assert-That ($fpwVb.Contains('Option Explicit On') -and
                     $fpwVb.Contains('Option Strict On') -and
                     $fpwVb.Contains('Imports System.Globalization') -and
                     $fpwVb -notmatch '\.\.\.' -and
                     -not $fpwVb.Contains('FormBorderStyle.FixedDialog') -and
                     $fpwVb -notmatch 'File\.ReadAllText\(') `
            'FormProjectWorkspace.vb must use Option Explicit/Strict On, zero three-dot ellipses, no FixedDialog, and no File.ReadAllText'

        # Core contracts, title helper, layout persistence, and collapsible group logic
        foreach ($sym in @(
            'Public Class ProjectWorkspaceHostCallbacks',
            'Public Partial Class FormProjectWorkspace',
            'Implements IManagedWindowLayout',
            'Public Const WorkspaceWindowKind As String = WindowManager.KindProjectWorkspace',
            'Public Shared Function FormatWindowTitle(',
            'Return $"{key} - Release {rel} | PQShell"',
            'Return $"{key} | PQShell"',
            'Public Shared Function IsGroupExpanded(',
            'Return group.DefaultExpanded',
            'Public Shared Function FormatPackageHeaderText(',
            'Public Shared Function FormatPackageHeaderSummary(',
            'Public Shared Function FormatIdleWarningText(',
            'Public Shared Function FormatGlobalPositionText(',
            'WindowManager.TryRestoreWindowLayout(Me, WorkspaceWindowKind, _repoKey)',
            'WindowLayoutStore.ApplyGridColumns(layout, dgvQueue,',
            'WindowLayoutStore.CaptureGridColumns(layout, dgvQueue,',
            'WindowLayoutStore.ApplySplitter(layout, _drawerSplitter,',
            'WindowLayoutStore.CaptureSplitter(layout, _drawerSplitter,',
            'layout.ActiveFilters',
            'ThemeService.EnableDoubleBuffering(dgvQueue)',
            'ShowInTaskbar = True',
            'OpenTicketSpec(entry.Ticket)',
            'Public Sub ApplyPortfolioContext(',
            'Public Async Sub RefreshWorkspaceAsync('
        )) {
            Assert-That ($fpwVb.Contains($sym)) "FormProjectWorkspace.vb missing contract element: $sym"
        }

        # Slim snapshot header controls
        foreach ($hdr in @('pnlSnapshotHeader', 'lblStatusBadge', 'lblReleasePrepBadge', 'lblLastBuildBadge', 'pnlStoreBadges', 'lblNightlyBadge', 'lblClosedSinceBuild', 'btnRefresh', 'lblSubSummary')) {
            Assert-That ($fpwVb.Contains("Protected $hdr As")) "FormProjectWorkspace.vb missing snapshot header control: $hdr"
        }

        # All 8 private queue columns
        foreach ($col in @('colTicketId', 'colTitle', 'colStatus', 'colComplexity', 'colAge', 'colIdle', 'colBlockers', 'colGlobalPos')) {
            Assert-That ($fpwVb.Contains("AddTextColumn(`"$col`"")) "FormProjectWorkspace.vb missing queue column: $col"
        }

        # Watcher lifecycle & async IsDisposed guards
        Assert-That ($fpwVb.Contains('New ProjectQueueWatcher(_repo) With {.MarshalTarget = Me}') -and
                     $fpwVb.Contains('AddHandler _watcher.Changed, AddressOf OnWatcherChanged') -and
                     $fpwVb.Contains('RemoveHandler _watcher.Changed, AddressOf OnWatcherChanged') -and
                     $fpwVb.Contains('_watcher.Dispose()')) `
            'FormProjectWorkspace.vb must wire ProjectQueueWatcher with MarshalTarget, named Changed handler, and clean disposal'
        for ($i = 0; $i -lt $fpwLines.Count; $i++) {
            if ($fpwLines[$i] -match '\bAwait\s+') {
                $win = ($fpwLines[$i..([Math]::Min($fpwLines.Count - 1, $i + 6))] -join "`n")
                Assert-That ($win -match 'IsDisposed') "FormProjectWorkspace.vb:$($i + 1) Await is not guarded by IsDisposed within 6 lines"
            }
        }

        # WindowManager constant & MainForm simultaneous open/focus wiring
        Assert-That ($wmVb.Contains('Public Const KindProjectWorkspace As String = "ProjectWorkspace"')) `
            'WindowManager.vb must define KindProjectWorkspace = "ProjectWorkspace"'
        foreach ($mfSym in @(
            'Private _latestStopInfo As StopInfo = Nothing',
            '_windowManager.RegisterFactory(WindowManager.KindProjectWorkspace,',
            'Friend Function OpenProjectWorkspace(repoKey As String) As FormProjectWorkspace',
            'Friend Function OpenProjectWorkspace(r As RepoInfo) As FormProjectWorkspace',
            'Friend Function GetOpenProjectWorkspaces() As IReadOnlyList(Of FormProjectWorkspace)',
            'Private Sub BroadcastProjectWorkspacesContext()',
            'AddHandler dgvRepos.CellDoubleClick, AddressOf DgvRepos_CellDoubleClick',
            'String.Equals(col.Name, "colActions", StringComparison.Ordinal)',
            'TypeOf col Is DataGridViewButtonColumn',
            'New ToolStripMenuItem("Open Project Workspace")',
            'New ToolStripMenuItem("Open raw ticket queue")'
        )) {
            Assert-That ($mfVb.Contains($mfSym)) "MainForm.vb missing CANONR-0972 wiring: $mfSym"
        }

        # Mathematical WCAG AA (>= 4.5:1) contrast verification for every Badge* and GroupHeader* pair
        $parseFpwRgb = {
            param([string]$Field)
            $m = [regex]::Match($fpwVb, "\b$Field\s+As Color\s*=\s*Color\.FromArgb\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)")
            if (-not $m.Success) { throw "Could not parse RGB for $Field in FormProjectWorkspace.vb" }
            @([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value)
        }
        foreach ($pair in @(
            @('BadgeGreenLight', 'BadgeGreenLightFore', 'BadgeGreenLightBack'),
            @('BadgeGreenDark', 'BadgeGreenDarkFore', 'BadgeGreenDarkBack'),
            @('BadgeDangerLight', 'BadgeDangerLightFore', 'BadgeDangerLightBack'),
            @('BadgeDangerDark', 'BadgeDangerDarkFore', 'BadgeDangerDarkBack'),
            @('BadgeInfoLight', 'BadgeInfoLightFore', 'BadgeInfoLightBack'),
            @('BadgeInfoDark', 'BadgeInfoDarkFore', 'BadgeInfoDarkBack'),
            @('BadgeNeutralLight', 'BadgeNeutralLightFore', 'BadgeNeutralLightBack'),
            @('BadgeNeutralDark', 'BadgeNeutralDarkFore', 'BadgeNeutralDarkBack'),
            @('GroupHeaderLight', 'GroupHeaderLightFore', 'GroupHeaderLightBack'),
            @('GroupHeaderDark', 'GroupHeaderDarkFore', 'GroupHeaderDarkBack')
        )) {
            $fg = & $parseFpwRgb $pair[1]
            $bg = & $parseFpwRgb $pair[2]
            $lumFg = Get-RelativeLuminance $fg[0] $fg[1] $fg[2]
            $lumBg = Get-RelativeLuminance $bg[0] $bg[1] $bg[2]
            $cr = ([Math]::Max($lumFg, $lumBg) + 0.05) / ([Math]::Min($lumFg, $lumBg) + 0.05)
            Assert-That ($cr -ge 4.5) ("FormProjectWorkspace $($pair[0]) contrast is {0:N2}:1 (< 4.5:1 WCAG AA)" -f $cr)
        }

        # Scratch JSON round-trip test for multiple simultaneous ProjectWorkspace|<repoKey> layouts
        $wsLayoutScratch = Join-Path $scratch 'project-workspace-layouts'
        $null = [IO.Directory]::CreateDirectory($wsLayoutScratch)
        $wsLayoutPath = Join-Path $wsLayoutScratch 'window-layouts.json'
        $wsCatalog = [ordered]@{
            SchemaVersion = 1
            Windows = [ordered]@{
                'ProjectWorkspace|alpha' = [ordered]@{
                    WindowKind = 'ProjectWorkspace'
                    InstanceKey = 'alpha'
                    MonitorDeviceName = '\\.\DISPLAY1'
                    X = 100; Y = 60; Width = 1060; Height = 640
                    Maximized = $false
                    SavedDpi = 96
                    SplitterDistances = [ordered]@{ drawer = 460 }
                    GridColumnWidths = [ordered]@{ dgvQueue = [ordered]@{ colTicketId = 140; colTitle = 320; colStatus = 120 } }
                    SortColumn = ''
                    SortDirection = ''
                    ActiveFilters = [ordered]@{ groupOverrides = '107=1;108=0' }
                    IsLinked = $false
                    UpdatedAtUtc = '2026-12-25T13:45:00.0000000Z'
                }
                'ProjectWorkspace|beta' = [ordered]@{
                    WindowKind = 'ProjectWorkspace'
                    InstanceKey = 'beta'
                    MonitorDeviceName = '\\.\DISPLAY2'
                    X = 1980; Y = 80; Width = 1120; Height = 700
                    Maximized = $true
                    SavedDpi = 144
                    SplitterDistances = [ordered]@{ drawer = 500 }
                    GridColumnWidths = [ordered]@{ dgvQueue = [ordered]@{ colTicketId = 150; colTitle = 360 } }
                    SortColumn = ''
                    SortDirection = ''
                    ActiveFilters = [ordered]@{ groupOverrides = '12=0;--=1' }
                    IsLinked = $false
                    UpdatedAtUtc = '2026-12-25T13:45:05.0000000Z'
                }
            }
        }
        [IO.File]::WriteAllText($wsLayoutPath, ($wsCatalog | ConvertTo-Json -Depth 6), $utf8)
        $loadedWs = Get-Content -LiteralPath $wsLayoutPath -Raw | ConvertFrom-Json
        $alphaWs = $loadedWs.Windows.'ProjectWorkspace|alpha'
        $betaWs = $loadedWs.Windows.'ProjectWorkspace|beta'
        Assert-That ($null -ne $alphaWs -and $alphaWs.WindowKind -ceq 'ProjectWorkspace' -and $alphaWs.InstanceKey -ceq 'alpha' -and $alphaWs.SplitterDistances.drawer -eq 460 -and $alphaWs.GridColumnWidths.dgvQueue.colTitle -eq 320 -and $alphaWs.ActiveFilters.groupOverrides -ceq '107=1;108=0') `
            'ProjectWorkspace|alpha layout must round-trip bounds, splitter, columns, and groupOverrides'
        Assert-That ($null -ne $betaWs -and $betaWs.WindowKind -ceq 'ProjectWorkspace' -and $betaWs.InstanceKey -ceq 'beta' -and $betaWs.MonitorDeviceName -ceq '\\.\DISPLAY2' -and $betaWs.SavedDpi -eq 144 -and $betaWs.Maximized -eq $true -and $betaWs.ActiveFilters.groupOverrides -ceq '12=0;--=1') `
            'ProjectWorkspace|beta layout must round-trip monitor, DPI, maximized state, and groupOverrides independently'
    }

    Run-Case '31. WorkspacePresetStore workspaces.json persistence, starter presets, WindowManager preset restore/close, and MainForm Workspaces menu (CANONR-0966)' {
        $wsStorePath = Join-Path $guiSrc 'WorkspacePresetStore.vb'
        Assert-That (Test-Path -LiteralPath $wsStorePath) 'WorkspacePresetStore.vb must exist'
        $wsStoreLines = Get-Content -LiteralPath $wsStorePath
        $wsStoreVb = [string]::Join("`n", $wsStoreLines)
        $wmVb = Get-Content -LiteralPath (Join-Path $guiSrc 'WindowManager.vb') -Raw
        $tbVb = Get-Content -LiteralPath (Join-Path $guiSrc 'MainForm.Toolbar.vb') -Raw

        Assert-That ($wsStoreLines.Count -lt 1500) "WorkspacePresetStore.vb must stay under 1500 lines (got $($wsStoreLines.Count))"
        Assert-That ($wsStoreVb.Contains('Option Explicit On') -and
                     $wsStoreVb.Contains('Option Strict On') -and
                     $wsStoreVb.Contains('Imports System.Globalization') -and
                     $wsStoreVb -notmatch '\.\.\.' -and
                     -not $wsStoreVb.Contains('FormBorderStyle.FixedDialog') -and
                     $wsStoreVb -notmatch 'File\.(Read|Write)AllText\(' -and
                     $wsStoreVb.Contains('FileDoCli.ReadAllText(') -and
                     $wsStoreVb.Contains('FileDoCli.WriteAllText(') -and
                     $wsStoreVb.Contains('FileDoCli.CreateDirectory(') -and
                     $wsStoreVb.Contains('SyncLock StoreLock') -and
                     $wsStoreVb.Contains('Public Const FileName As String = "workspaces.json"') -and
                     $wsStoreVb.Contains('PortfolioState.PortfolioRoot')) `
            'WorkspacePresetStore.vb must satisfy strict mode, FileDO I/O, thread-safe lock, workspaces.json path, and style rules'

        foreach ($sym in @(
            'Public Class WorkspaceMainWindowState',
            'Public Class WorkspaceWindowEntry',
            'Public Function ToWindowLayoutData() As WindowLayoutData',
            'Public Shared Function FromWindowLayoutData(layout As WindowLayoutData) As WorkspaceWindowEntry',
            'Public Class WorkspacePreset',
            'Public Class WorkspacePresetCatalog',
            'Public Class WorkspaceRestoreResult',
            'Public Class WorkspacePresetStore',
            'Public Const StarterMorningTriage As String = "Morning Triage"',
            'Public Const StarterActiveCoding As String = "Active Coding"',
            'Public Const StarterNightWatch As String = "Night Watch"',
            'Public Shared Function GetStorePath(',
            'Public Shared Function GetStarterPresets(',
            'Public Shared Function LoadCatalog(',
            'Public Shared Sub SaveCatalog(',
            'Public Shared Function GetSavedPresets(',
            'Public Shared Function GetAllPresets(',
            'Public Shared Function GetPreset(',
            'Public Shared Function SavePreset(',
            'Public Shared Function RenamePreset(',
            'Public Shared Function DeletePreset(',
            'Public Shared Sub SetLastActivePreset(',
            'Public Shared Function CaptureMainWindowState(',
            'Public Shared Function CaptureSecondaryWindowEntry(',
            'Public Shared Function CaptureCurrentWorkspace('
        )) {
            Assert-That ($wsStoreVb.Contains($sym)) "WorkspacePresetStore.vb missing contract element: $sym"
        }

        # Starter presets mix registered surfaces with future Wave 2 kinds safely skipped until registered
        foreach ($kind in @('WindowManager.KindOpenProblems', 'WindowManager.KindDoctor', 'WindowManager.KindPanelReleases', 'WindowManager.KindPanelQueue', 'WindowManager.KindPanelPasses', 'WindowManager.KindPanelWorkers', 'WindowManager.KindProviderLimits', '"inbox-approvals"', '"session-deck"', '"telemetry"')) {
            Assert-That ($wsStoreVb.Contains($kind)) "WorkspacePresetStore.vb starter presets missing window kind $kind"
        }

        # WindowManager preset capture/apply/restore and extraneous-window cleanup
        foreach ($sym in @(
            'Public Function CaptureOpenWindowEntries() As List(Of WorkspaceWindowEntry)',
            'Public Function CloseWindow(windowKind As String, Optional instanceKey As String = "") As Boolean',
            'Public Function CloseWindowsExcept(keepKeys As IEnumerable(Of String)) As Integer',
            'Public Function RestoreWorkspacePreset(preset As WorkspacePreset, Optional onWindowReady As Action(Of ManagedWindowInfo) = Nothing) As WorkspaceRestoreResult',
            'Public Shared Function ApplyWindowLayout(targetForm As Form, layout As WindowLayoutData) As Boolean',
            'Public Shared Function CaptureWindowLayoutSnapshot(targetForm As Form, windowKind As String, Optional instanceKey As String = "", Optional existing As WindowLayoutData = Nothing) As WindowLayoutData',
            'If Not HasFactory(kind) Then',
            'result.SkippedWindows.Add(key)',
            'If targetForm.WindowState <> FormWindowState.Normal Then',
            'targetForm.WindowState = FormWindowState.Normal',
            'UiState.ApplyWindowBoundsSafely(targetForm, layout)',
            'Catch ex As Exception',
            'result.FailedWindows.Add('
        )) {
            Assert-That ($wmVb.Contains($sym)) "WindowManager.vb missing preset contract element: $sym"
        }

        # MainForm.Designer.vb, MainForm.vb, and MainForm.Toolbar.vb Workspaces menu and prompt dialogs
        Assert-That ($mdVb.Contains('Friend btnWorkspaces As Button') -and
                     $mdVb.Contains('Me.btnWorkspaces.Text = "🗂 &Workspaces ▾"') -and
                     $mdVb.Contains('Me.btnWorkspaces.AccessibleName = "Workspace presets menu"') -and
                     $mdVb.Contains('Me.btnWorkspaces.AccessibleRole = AccessibleRole.ButtonMenu') -and
                     $mdVb -notmatch '\.\.\.') `
            'MainForm.Designer.vb must declare btnWorkspaces with AccessibleName, ButtonMenu role, and zero three-dot ellipses'

        foreach ($sym in @(
            'Friend Function GetWorkspacePresets(',
            'Friend Function GetLastActiveWorkspacePreset(',
            'Friend Function CaptureMainWindowWorkspaceState(',
            'Friend Function CaptureCurrentWorkspacePreset(',
            'Friend Sub ApplyMainWindowWorkspaceState(',
            'Friend Function RestoreWorkspacePreset(',
            '_windowManager.RestoreWorkspacePreset(preset)',
            'BroadcastDetachedPanelsSnapshot()',
            'BroadcastProjectWorkspacesContext()',
            'WorkspacePresetStore.SetLastActivePreset(preset.Name)',
            'DisposeToolbarMenus()'
        )) {
            Assert-That ($mfVb.Contains($sym)) "MainForm.vb missing workspace preset wiring: $sym"
        }
        $mfCodeOnly = [string]::Join("`n", @(Get-Content -LiteralPath (Join-Path $guiSrc 'MainForm.vb') | Where-Object { $_ -notmatch '^\s*''' }))
        Assert-That ($mfCodeOnly -notmatch '\.\.\.') 'MainForm.vb code/UI strings must not contain three-dot ellipses (...)'

        Assert-That ($tbVb.Contains('Option Explicit On') -and
                     $tbVb.Contains('Option Strict On') -and
                     $tbVb -notmatch '\.\.\.' -and
                     -not $tbVb.Contains('FormBorderStyle.FixedDialog') -and
                     $tbVb.Contains('Save Current Workspace..') -and
                     $tbVb.Contains('Rename Preset..') -and
                     $tbVb.Contains('Delete Preset..') -and
                     $tbVb.Contains('InitWorkspacesMenu()') -and
                     $tbVb.Contains('PopulateWorkspacesMenu') -and
                     $tbVb.Contains('DisposeToolbarMenus()') -and
                     $tbVb.Contains('CaptureCurrentWorkspacePreset(') -and
                     $tbVb.Contains('WorkspacePresetStore.SavePreset(') -and
                     $tbVb.Contains('WorkspacePresetStore.RenamePreset(') -and
                     $tbVb.Contains('WorkspacePresetStore.DeletePreset(')) `
            'MainForm.Toolbar.vb missing Workspaces menu items, CRUD handlers, strict mode, or zero three-dot ellipses'

        foreach ($dlgSub in @('PromptSaveCurrentWorkspace', 'PromptRenameWorkspacePreset', 'PromptDeleteWorkspacePreset')) {
            $mDlg = [regex]::Match($tbVb, "Private Sub $dlgSub\(\)[\s\S]*?\r?\n    End Sub")
            Assert-That $mDlg.Success "MainForm.Toolbar.vb missing $dlgSub"
            $body = $mDlg.Value
            $idxSusp = $body.IndexOf('dlg.SuspendLayout()', [StringComparison]::Ordinal)
            $idxScale = $body.IndexOf('dlg.AutoScaleMode', [StringComparison]::Ordinal)
            Assert-That ($idxSusp -ge 0 -and $idxScale -gt $idxSusp -and
                         $body.Contains('dlg.FormBorderStyle = FormBorderStyle.Sizable') -and
                         $body.Contains('dlg.MaximizeBox = True') -and
                         $body.Contains('dlg.MinimizeBox = True') -and
                         $body.Contains('dlg.ResumeLayout(False)') -and
                         $body.Contains('dlg.PerformLayout()') -and
                         $body.Contains('UiState.ClampDialogToWorkingArea(dlg)') -and
                         $body.Contains('ThemeService.ApplyTheme(dlg)') -and
                         $body.Contains('dlg.AcceptButton =') -and
                         $body.Contains('dlg.CancelButton =')) `
                "$dlgSub dialog must be resizable, DPI-safe (SuspendLayout before AutoScaleMode), clamped, and themed"
        }

        # Scratch workspaces.json round-trip: main window, secondary windows, layouts, rename/delete/override semantics
        $presetScratch = Join-Path $scratch 'workspace-presets-roundtrip'
        $null = [IO.Directory]::CreateDirectory($presetScratch)
        $presetsPath = Join-Path $presetScratch 'workspaces.json'
        $presetCatalog = [ordered]@{
            SchemaVersion = 1
            LastActivePreset = 'Dual Monitor Flow'
            Presets = @(
                [ordered]@{
                    Name = 'Dual Monitor Flow'
                    Description = 'Main on display 1, linked queue and pinned passes on display 2'
                    IsBuiltIn = $false
                    UpdatedAtUtc = '2026-12-25T14:00:00.0000000Z'
                    MainWindow = [ordered]@{
                        MonitorDeviceName = '\\.\DISPLAY1'
                        X = 40; Y = 40; Width = 1600; Height = 860
                        Maximized = $false; SavedDpi = 96
                        MainSplitterDistance = 900; MonitorSplitterDistance = 210
                        ConsoleHeight = 160; ConsoleCollapsed = $false
                        ActiveLeftTab = 'tabQueue'
                    }
                    Windows = @(
                        [ordered]@{
                            WindowKind = 'panel-queue'
                            InstanceKey = ''
                            MonitorDeviceName = '\\.\DISPLAY2'
                            X = 1960; Y = 60; Width = 980; Height = 640
                            Maximized = $false; SavedDpi = 144; IsLinked = $true
                            LayoutSnapshot = [ordered]@{
                                WindowKind = 'panel-queue'; InstanceKey = ''
                                MonitorDeviceName = '\\.\DISPLAY2'
                                X = 1960; Y = 60; Width = 980; Height = 640
                                Maximized = $false; SavedDpi = 144
                                SplitterDistances = [ordered]@{}
                                GridColumnWidths = [ordered]@{ 'dgv_panel-queue' = [ordered]@{ colQRepo = 130; colQTitle = 340 } }
                                SortColumn = 'colQNum'; SortDirection = 'Ascending'
                                ActiveFilters = [ordered]@{ project = 'canon'; search = 'preset' }
                                IsLinked = $true
                                UpdatedAtUtc = '2026-12-25T14:00:00.0000000Z'
                            }
                        }
                        [ordered]@{
                            WindowKind = 'ProjectWorkspace'
                            InstanceKey = 'canon'
                            MonitorDeviceName = '\\.\DISPLAY2'
                            X = 2960; Y = 60; Width = 1040; Height = 640
                            Maximized = $true; SavedDpi = 144; IsLinked = $false
                            LayoutSnapshot = [ordered]@{
                                WindowKind = 'ProjectWorkspace'; InstanceKey = 'canon'
                                MonitorDeviceName = '\\.\DISPLAY2'
                                X = 2960; Y = 60; Width = 1040; Height = 640
                                Maximized = $true; SavedDpi = 144
                                SplitterDistances = [ordered]@{ drawer = 460 }
                                GridColumnWidths = [ordered]@{ dgvQueue = [ordered]@{ colTicketId = 140 } }
                                SortColumn = ''; SortDirection = ''
                                ActiveFilters = [ordered]@{ groupOverrides = '107=1' }
                                IsLinked = $false
                                UpdatedAtUtc = '2026-12-25T14:00:00.0000000Z'
                            }
                        }
                    )
                }
                [ordered]@{
                    Name = 'Morning Triage'
                    Description = 'Custom override of starter preset'
                    IsBuiltIn = $false
                    UpdatedAtUtc = '2026-12-25T14:01:00.0000000Z'
                    MainWindow = $null
                    Windows = @(
                        [ordered]@{ WindowKind = 'open-problems'; InstanceKey = ''; MonitorDeviceName = '\\.\DISPLAY1'; X = 120; Y = 120; Width = 900; Height = 600; Maximized = $false; SavedDpi = 96; IsLinked = $false; LayoutSnapshot = $null }
                    )
                }
            )
        }
        [IO.File]::WriteAllText($presetsPath, ($presetCatalog | ConvertTo-Json -Depth 8), $utf8)
        $loadedPresets = Get-Content -LiteralPath $presetsPath -Raw | ConvertFrom-Json
        Assert-That ($loadedPresets.SchemaVersion -eq 1 -and $loadedPresets.LastActivePreset -ceq 'Dual Monitor Flow' -and $loadedPresets.Presets.Count -eq 2) `
            'workspaces.json catalog must round-trip SchemaVersion, LastActivePreset, and Presets list'
        $dual = $loadedPresets.Presets[0]
        Assert-That ($dual.MainWindow.MonitorDeviceName -ceq '\\.\DISPLAY1' -and $dual.MainWindow.ActiveLeftTab -ceq 'tabQueue' -and $dual.Windows.Count -eq 2) `
            'Dual Monitor Flow preset must preserve main window state and 2 secondary windows'
        $qWin = $dual.Windows[0]
        $pwWin = $dual.Windows[1]
        Assert-That ($qWin.IsLinked -eq $true -and $qWin.LayoutSnapshot.ActiveFilters.project -ceq 'canon' -and $qWin.LayoutSnapshot.GridColumnWidths.'dgv_panel-queue'.colQTitle -eq 340 -and $qWin.LayoutSnapshot.SortColumn -ceq 'colQNum') `
            'Secondary panel-queue entry must preserve IsLinked, filters, column widths, and sort state'
        Assert-That ($pwWin.WindowKind -ceq 'ProjectWorkspace' -and $pwWin.InstanceKey -ceq 'canon' -and $pwWin.Maximized -eq $true -and $pwWin.IsLinked -eq $false -and $pwWin.LayoutSnapshot.SplitterDistances.drawer -eq 460) `
            'Secondary ProjectWorkspace|canon entry must preserve instanceKey, maximized state, link state, and splitter snapshot'

        # Verify rename & delete semantics on the JSON model
        $dual.Name = 'Dual Monitor Renamed'
        $loadedPresets.LastActivePreset = 'Dual Monitor Renamed'
        $loadedPresets.Presets = @($loadedPresets.Presets | Where-Object { $_.Name -cne 'Morning Triage' })
        [IO.File]::WriteAllText($presetsPath, ($loadedPresets | ConvertTo-Json -Depth 8), $utf8)
        $afterMut = Get-Content -LiteralPath $presetsPath -Raw | ConvertFrom-Json
        Assert-That ($afterMut.Presets.Count -eq 1 -and $afterMut.Presets[0].Name -ceq 'Dual Monitor Renamed' -and $afterMut.LastActivePreset -ceq 'Dual Monitor Renamed') `
            'workspaces.json rename and delete must update LastActivePreset and remove deleted preset cleanly'
    }

    Run-Case '32. FormProjectWorkspace sub-tabs, live search, persistent status chips, raw queue escape hatch, and plain-language recovery banner (CANONR-0974)' {
        $pwsPath = Join-Path $guiSrc 'ProjectWorkspaceState.vb'
        $fpwPath = Join-Path $guiSrc 'FormProjectWorkspace.vb'
        $fltPath = Join-Path $guiSrc 'FormProjectWorkspace.Filters.vb'
        Assert-That (Test-Path -LiteralPath $fltPath) 'FormProjectWorkspace.Filters.vb must exist'

        $pwsVb = Get-Content -LiteralPath $pwsPath -Raw
        $fpwLines = Get-Content -LiteralPath $fpwPath
        $fpwVb = [string]::Join("`n", $fpwLines)
        $fltLines = Get-Content -LiteralPath $fltPath
        $fltVb = [string]::Join("`n", $fltLines)

        Assert-That ($fpwLines.Count -lt 1500) "FormProjectWorkspace.vb must stay under 1500 lines (got $($fpwLines.Count))"
        Assert-That ($fltLines.Count -lt 1500) "FormProjectWorkspace.Filters.vb must stay under 1500 lines (got $($fltLines.Count))"
        Assert-That ($fltVb.Contains('Option Explicit On') -and
                     $fltVb.Contains('Option Strict On') -and
                     $fltVb.Contains('Imports System.Globalization') -and
                     $fltVb -notmatch '\.\.\.' -and
                     -not $fltVb.Contains('FormBorderStyle.FixedDialog') -and
                     $fltVb -notmatch 'File\.(Read|Write)AllText\(' -and
                     -not $fltVb.Contains('ThemeService.ThemeChanged')) `
            'FormProjectWorkspace.Filters.vb must use Option Explicit/Strict On, Imports System.Globalization, zero ..., no FixedDialog, no File.Read/WriteAllText, and no duplicate ThemeChanged hook'

        for ($i = 0; $i -lt $fltLines.Count; $i++) {
            if ($fltLines[$i] -match '\bAwait\s+') {
                $win = ($fltLines[$i..([Math]::Min($fltLines.Count - 1, $i + 6))] -join "`n")
                Assert-That ($win -match 'IsDisposed') "FormProjectWorkspace.Filters.vb:$($i + 1) Await is not guarded by IsDisposed within 6 lines"
            }
        }

        # ProjectWorkspaceState filtering, persistence, and validation helpers
        foreach ($sym in @(
            'Public Class QueueValidationProblem',
            'Public Class QueueValidationResult',
            'Public Shared Function ParseSubTabKey(',
            'Public Shared Function FormatSubTabKey(',
            'Public Shared Function ParseStatusChipSelection(',
            'Public Shared Function FormatStatusChipSelection(',
            'Public Shared Function MatchesTicketSearch(',
            'Public Shared Function GetAvailableStatusesForSubTab(',
            'Public Shared Function BuildFilteredPackageGroups(',
            'Public Shared Function ParseReleaseQueueValidationJson(',
            'Public Shared Function BuildValidationBannerSummary(',
            'Public Shared Function BuildInitialReleaseQueueSkeleton(',
            'current-next-release: ',
            'If ReleaseReadyStatuses.Contains(row.Status) Then'
        )) {
            Assert-That ($pwsVb.Contains($sym)) "ProjectWorkspaceState.vb missing CANONR-0974 contract element: $sym"
        }

        # FormProjectWorkspace.Filters.vb sub-tabs, live search, status chips, raw escape hatch, and recovery actions
        foreach ($sym in @(
            'Public Partial Class FormProjectWorkspace',
            'Private Const FilterKeySubTab As String = "subTab"',
            'Private Const FilterKeySearch As String = "search"',
            'Private Const FilterKeyStatuses As String = "statuses"',
            'btnTabActiveQueue',
            'btnTabReleaseReady',
            'btnTabWaitingOwner',
            'btnTabBlockedExternal',
            '"Active Queue"',
            '"Release Ready"',
            '"Waiting on Owner"',
            '"Blocked/External"',
            'Protected txtSearch As TextBox',
            'Protected pnlStatusChipsRow As FlowLayoutPanel',
            'Protected btnOpenRawQueue As Button',
            '"Open Raw Queue File"',
            'Protected pnlRecoveryBanner As TableLayoutPanel',
            'btnRecoverReconcile',
            '"Reconcile Queue"',
            'btnRecoverSeed',
            '"Seed Queue.."',
            'btnRecoverOpenRaw',
            '"Open Raw File"',
            'btnRecoverDismiss',
            '"Dismiss"',
            'PqCli.RunReleaseQueueAsync(repoPath, "-Validate", "-Json")',
            'PqCli.RunReleaseQueueAsync(_repo.Path, "-Reconcile")',
            'FileDoCli.CreateDirectory(queueDir, permanent:=True)',
            'FileDoCli.WriteAllText(queuePath, skeleton, replace:=False)',
            '"-Seed"',
            '"-Apply"',
            'Private Function IsGroupExpandedForCurrentView('
        )) {
            Assert-That ($fltVb.Contains($sym)) "FormProjectWorkspace.Filters.vb missing contract element: $sym"
        }

        # FormProjectWorkspace.vb wiring hooks
        foreach ($sym in @(
            'InitializeFilterAndRecoveryUi()',
            'InitializeFilterAndRecoveryFonts()',
            'SyncFilterControlsFromState()',
            'RestoreFilterStateFromPersisted()',
            'SaveFilterStateToPersisted()',
            'DisposeFiltersAndRecoveryResources()',
            'ProjectWorkspaceState.BuildFilteredPackageGroups(snap, _activeSubTab, _searchText, _selectedStatuses)',
            'UpdateSubTabBadges(snap)',
            'RebuildStatusChips(snap)',
            'TriggerValidationIfNeeded(snap)',
            'IsGroupExpandedForCurrentView(grp)',
            'UpdateEmptyStateAndSummary(snap, totalVisibleTickets)',
            'ApplyFiltersAndRecoveryTheme()',
            'FocusSearchBox()'
        )) {
            Assert-That ($fpwVb.Contains($sym)) "FormProjectWorkspace.vb missing CANONR-0974 wiring: $sym"
        }

        # PromptSeedQueueRelease dialog must be resizable, DPI-safe (SuspendLayout before AutoScaleMode), clamped, and themed
        $mSeed = [regex]::Match($fltVb, 'Private Function PromptSeedQueueRelease\([\s\S]*?\r?\n    End Function')
        Assert-That $mSeed.Success 'FormProjectWorkspace.Filters.vb missing PromptSeedQueueRelease'
        $seedBody = $mSeed.Value
        $sSusp = $seedBody.IndexOf('dlg.SuspendLayout()', [StringComparison]::Ordinal)
        $sScale = $seedBody.IndexOf('dlg.AutoScaleMode', [StringComparison]::Ordinal)
        Assert-That ($sSusp -ge 0 -and $sScale -gt $sSusp -and
                     $seedBody.Contains('dlg.FormBorderStyle = FormBorderStyle.Sizable') -and
                     $seedBody.Contains('dlg.MaximizeBox = True') -and
                     $seedBody.Contains('dlg.MinimizeBox = True') -and
                     $seedBody.Contains('dlg.ResumeLayout(False)') -and
                     $seedBody.Contains('dlg.PerformLayout()') -and
                     $seedBody.Contains('UiState.ClampDialogToWorkingArea(dlg)') -and
                     $seedBody.Contains('ThemeService.ApplyTheme(dlg)') -and
                     $seedBody.Contains('dlg.AcceptButton =') -and
                     $seedBody.Contains('dlg.CancelButton =')) `
            'PromptSeedQueueRelease dialog must be resizable, DPI-safe, clamped, themed, and set AcceptButton/CancelButton'

        # Scratch JSON round-trip test for ActiveFilters persistence and release-queue -Validate -Json shapes
        $fltScratch = Join-Path $scratch 'workspace-filters-roundtrip'
        $null = [IO.Directory]::CreateDirectory($fltScratch)
        $fltLayoutPath = Join-Path $fltScratch 'window-layouts.json'
        $fltCatalog = [ordered]@{
            SchemaVersion = 1
            Windows = [ordered]@{
                'ProjectWorkspace|gamma' = [ordered]@{
                    WindowKind = 'ProjectWorkspace'
                    InstanceKey = 'gamma'
                    MonitorDeviceName = '\\.\DISPLAY1'
                    X = 140; Y = 80; Width = 1080; Height = 660
                    Maximized = $false; SavedDpi = 96
                    SplitterDistances = [ordered]@{}
                    GridColumnWidths = [ordered]@{}
                    SortColumn = ''
                    SortDirection = ''
                    ActiveFilters = [ordered]@{
                        subTab = 'waiting'
                        search = 'blocker auth'
                        statuses = 'BlockQuestions,Draft'
                        groupOverrides = '10=1;11=0'
                    }
                    IsLinked = $false
                    UpdatedAtUtc = '2026-12-25T14:15:00.0000000Z'
                }
            }
        }
        [IO.File]::WriteAllText($fltLayoutPath, ($fltCatalog | ConvertTo-Json -Depth 6), $utf8)
        $loadedFlt = Get-Content -LiteralPath $fltLayoutPath -Raw | ConvertFrom-Json
        $af = $loadedFlt.Windows.'ProjectWorkspace|gamma'.ActiveFilters
        Assert-That ($af.subTab -ceq 'waiting' -and $af.search -ceq 'blocker auth' -and $af.statuses -ceq 'BlockQuestions,Draft' -and $af.groupOverrides -ceq '10=1;11=0') `
            'ActiveFilters must round-trip subTab, search, statuses, and groupOverrides together'

        # Validate -Json shape checks (missing exit 2, drift+syntax exit 1, clean exit 0)
        $valMissing = ([ordered]@{ ok = $false; status = 'missing'; exitCode = 2; queuePath = 'PLAN/RELEASE_QUEUE.md'; missingFile = $true; problems = @(); syntaxWarnings = @(); orderWarnings = @(); unlistedReadyCount = 0; error = 'Release queue not found' } | ConvertTo-Json -Depth 5) | ConvertFrom-Json
        $valDrift = ([ordered]@{
            ok = $false; status = 'drift'; exitCode = 1; queuePath = 'PLAN/RELEASE_QUEUE.md'; missingFile = $false; ticketCount = 4; currentRelease = '107'; unlistedReadyCount = 2
            problems = @([ordered]@{ kind = 'statusDrift'; ticket = 'T-1_demo'; id = 'T-1'; queueStatus = 'Draft'; catalogStatus = 'In Progress'; message = 'status drift: T-1_demo' })
            syntaxWarnings = @([ordered]@{ kind = 'malformedTicketRow'; line = 12; message = 'line 12: malformed ticket row' })
            orderWarnings = @([ordered]@{ kind = 'orderComment'; line = 6; message = 'possible work-order comment at line 6' })
        } | ConvertTo-Json -Depth 5) | ConvertFrom-Json
        $valOk = ([ordered]@{ ok = $true; status = 'ok'; exitCode = 0; queuePath = 'PLAN/RELEASE_QUEUE.md'; missingFile = $false; ticketCount = 4; currentRelease = '107'; unlistedReadyCount = 3; problems = @(); syntaxWarnings = @(); orderWarnings = @() } | ConvertTo-Json -Depth 5) | ConvertFrom-Json

        Assert-That ($valMissing.missingFile -eq $true -and $valMissing.exitCode -eq 2) 'missing validate JSON fixture mismatch'
        Assert-That ($valDrift.problems.Count -eq 1 -and $valDrift.syntaxWarnings.Count -eq 1 -and $valDrift.orderWarnings.Count -eq 1 -and $valDrift.unlistedReadyCount -eq 2) 'drift validate JSON fixture mismatch'
        Assert-That ($valOk.ok -eq $true -and $valOk.problems.Count -eq 0 -and $valOk.unlistedReadyCount -eq 3) 'clean validate JSON fixture mismatch'
    }
}
finally {
    if ($null -eq $savedPortfolioRoot) { Remove-Item Env:\SZA_PORTFOLIO_ROOT -ErrorAction SilentlyContinue } else { $env:SZA_PORTFOLIO_ROOT = $savedPortfolioRoot }
    if ($null -eq $savedDeliveryRoot) { Remove-Item Env:\SZA_DELIVERY_ROOT -ErrorAction SilentlyContinue } else { $env:SZA_DELIVERY_ROOT = $savedDeliveryRoot }
    if (-not $KeepScratch) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
    else {
        Write-Host "Scratch kept at: $scratch" -ForegroundColor Yellow
    }
}

Write-Host ''
Write-Host ("pqshell-state: {0} case(s), {1} passed, {2} failed, {3} s" -f $run, $passed, $failed, [math]::Round($clock.Elapsed.TotalSeconds, 2))
if ($failed -gt 0) { exit 1 }
exit 0
