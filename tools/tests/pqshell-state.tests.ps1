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
      6  SZA_DELIVERY_ROOT portability in gui/build.ps1 and gui/install-gui-shortcut.ps1 (-DryRun)
      7  FormProviderRoutes edits the 0-100 scale: escalate by ranges 0-100 (default 20), Apply writes gradeScale 100,
         and no text of the two forms still names the 0-9 scale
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
        . (Join-Path $pqLib 'registry.ps1')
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

        Assert-That ($nsVb.Contains('"Auto (not assessed at capture - rated by pq)"')) 'FormNewSpec default item must be Auto'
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
        $formFiles = @('MainForm.vb', 'FormAbout.vb', 'FormDoctor.vb', 'FormNewSpec.vb', 'FormRegister.vb', 'FormProviders.vb', 'FormProviderRoutes.vb')
        foreach ($fn in $formFiles) {
            $content = Get-Content -LiteralPath (Join-Path $guiSrc $fn) -Raw
            Assert-That ($content -notmatch 'AddHandler\s+ThemeService\.ThemeChanged,\s*Sub\s*\(') "$fn still subscribes an anonymous lambda to ThemeService.ThemeChanged"
            $adds = ([regex]::Matches($content, 'AddHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged')).Count
            $rems = ([regex]::Matches($content, 'RemoveHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged')).Count
            Assert-That ($adds -eq 1 -and $rems -eq 1) "$fn must have 1 AddHandler and 1 RemoveHandler for ThemeChanged (found add=$adds remove=$rems)"
        }

        foreach ($asyncForm in @('FormDoctor.vb', 'FormNewSpec.vb', 'FormRegister.vb', 'FormProviders.vb', 'FormProviderRoutes.vb', 'MainForm.vb', 'MainForm.Releases.vb')) {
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
        Assert-That ($mfVb.Contains('AddTextColumn(dgvRepos, "colRelease", "Rel"') -and
                     $mfVb.Contains('row.Cells("colRelease")') -and
                     $mrVb.Contains('AddTextColumn(_dgvReleases, "colRelNum", "Rel"') -and
                     $mrVb.Contains('row.Cells("colRelNum")')) `
            'MainForm and MainForm.Releases must display the Rel column beside Project'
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
        $out = @(& pwsh -NoProfile -File $shortcutPs1Path -DryRun 2>&1 | ForEach-Object { "$_" })
        $code = $LASTEXITCODE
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
