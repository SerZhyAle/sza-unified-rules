#requires -Version 7.0
<#
.SYNOPSIS
    Static checks and live pure-.NET tests for the modern PQShell host, module shell, data adapter,
    persistent tables, rich surface hosts, core dashboard panels, operational dialogs parity,
    and F1 context help (CANONR-0958, CANONR-0959, CANONR-0960, CANONR-0961, CANONR-0962, CANONR-0963).
.DESCRIPTION
    Verifies tools/harness/portfolio/gui/modern/ without running dotnet build or modifying
    legacy tools/harness/portfolio/gui/src/*.vb. Uses throwaway scratch state where needed.
    Cases:
      1  PQShell.Modern.csproj contract: net10.0-windows WPF, nullable enabled, pinned Sza.UiKit 26.1227.1748,
         vendored nupkg SHA-256 integrity, zero ProjectReference, zero copied kit source, and untouched
         legacy PQShell.vbproj
      2  additive nuget.config (no <clear/>) and app.manifest (PerMonitorV2, asInvoker, Win10/11 GUID)
      3  PqKitHost implements IKitHost/IKitGlyphProvider/IKitPaletteBridge, KitApp.Ensure bootstrap,
         live Light/Dark/System ThemeChanged, HighContrastBase, WCAG AA >= 4.5:1 contrast, Compact
         default / Ordinary toggle (ScaleChanged), and UserPreferenceChanged unsubscription
      4  ModernUiStateStore side-by-side modern-ui-state.json persistence, SZA_PORTFOLIO_ROOT support,
         atomic write, and read-only one-way seeding from legacy ui-state.json
      5  UI standard static guard (W2-xaml, W2-control, W2-template, W2-kit-style, W2-window-subclass,
         W3-colour, W8-winforms) over modern/Ui/ with provable-failable negative self-checks
      6  modern/build.ps1 -DryRun honours SZA_DELIVERY_ROOT in-process and assert-portable.ps1 passes
         on tools/harness/portfolio/gui/modern
      7  module contract (IPqPanelModule), all 9 Wave 2-3 descriptors with valid glyph ids,
         PqModuleRegistry, ModernShellWindow composition/tear-off/toggles, and Program.cs launch wiring
      8  IPortfolioDataService and FilePortfolioDataService live file reads (registry.json/repos.json,
         PORTFOLIO_QUEUE.md, worker-*.json, runs.jsonl/runs-*.jsonl, providers.json/holds, PAUSE/STOP-*)
         plus CLI steering delegation (pq.ps1/spec-draft.ps1), StripAnsi, and BuildEncodedCommand
      9  PqTableStateController live persistence round-trip (resize clamp, drag-reorder, visibility
         chooser guards, sort persistence, schema evolution, reset) and PqDataTableHost Sza.UiKit wiring
      10 rich surface contracts (IRichSurfaceHost), Sza.UiKit token compliance (zero hex colors against
         uikit-tokens.json light/dark/contrast), metrics scaling, accessibility metadata, and WPF host wiring
      11 MarkdownSurfaceController (headings, GFM table, lists/tasks, code block, links, search/scroll)
         and CodeDiffSurfaceController (unified + side-by-side, non-color +/-/@ markers, syntax tokens)
      12 TelemetryChartSurfaceController (line/bar, non-color markers/dashes, edge cases, navigation),
         ImagePreviewSurfaceController (PNG/BMP metadata, fit/zoom/pan clamping), and TerminalSurfaceController
         (ITerminalSurfaceHost attach/detach, 10k scrollback, ANSI strip, input/signal/resize, search)
      13 FilePortfolioDataService core dashboard extensions: ParseReleasesJson / GetReleasesAsync
         (cached and -Probe, multi-channel cells, severity 0..4, non-color badges, probe summary),
         RunDryRunPreviewAsync, # pin and hold queue parsing, HoldTargetAsync (project release auto-sync),
         ArrangeQueueAsync, RankProjectsAsync, and RunTicketNowAsync
      14 Held WCAG AA >= 4.5:1 contrast in PqThemePalette.cs (light/dark normal and selected), non-color
         word/glyph cues, PqStopGrammar precedence/file naming, DashboardSteeringState target resolution
         and BuildPinRankNotice, and DashboardActionCoordinator live delegation + console logging
      15 CommandLogConsoleController ANSI stripping, tone badges, bounded trimming, search, copy text,
         and ConsoleCollapsed/ConsoleHeight persistence round-trip in modern-ui-state.json
      16 All 5 dashboard tables (projects, queue, releases, workers, recent-passes) live persistence
         round-trip in modern-ui-state.json plus static verification of all 5 IPqPanelModule classes,
         CommandLogConsoleHost, PqModuleRegistry, ModernShellWindow PAUSE/STOP-*/Console controls,
         and dashboard glyph ids
      17 Provider Limits modeless window, local snapshot + pq agents -Json merge, non-color state
         cues, auto-refresh toggle, and persistent splitter/columns in modern-ui-state.json
         (CANONR-0961)
      18 Providers and Provider Routes windows preserving 0-100 grade scale (gradeScale: 100),
         install hints, hold release, rater validation, parallel On/ultracode mapping, Claude
         weekly reserve/noOpus (CANONR-0961), and Providers status summary plus page command
         wiring (CANONR-1399)
      19 New Spec (0-100/Auto complexity mapping, type prefix/pin coupling, blank slug, attachments,
         clipboard paste, exit-code-3 -AllowClosedDuplicate) and Register Project (6 permission
         modes, default-off auto-enable, error guidance) (CANONR-0961)
      20 Doctor (ANSI-clean output, verdict badge, next steps, copyable summary), Reports (Daily,
         Open Problems, Dry-Run severity styling), About (ABOUT-PAGE rules 1-5 reading
         CANON_VERSION), working-area clamping, two-dot copy, and
         OperationalDialogCoordinator/ModernShellWindow wiring (CANONR-0961)
      21 Context help catalog, single resolver, HelpRoute fallthrough guard, item K self-anchor
         stripping, and schemaVersion 1 help map export across all modules and dialogs (CANONR-0963)
      22 Plain-language operator help topics, house text style, Markdown viewer parsing/scrolling,
         and offline zero-network HTML fallback pages with valid local cross-links (CANONR-0963)
      23 PqKitHost.HelpExists/OpenHelp, ContextHelpWindow, shell.help F1 command, HelpSurface/HelpId
         coverage across every WindowSpec/PageNode/ReportDialog/EditorDialog, and Sza.UiKit help API
         contract verification (CANONR-0963)
      24 Terminal Deck shell wiring (CANONR-0987): TerminalDeckModule (IPqPanelModule),
         TerminalSurfaceHostAdapter (ITerminalSurfaceHost), WorkerDeckLaunchPolicy,
         BootstrapShellSpec terminal-settings, PqKitHost setters/events, ModernUiStateStore
         Terminal defaults round-trip, Invariant 11 zero network APIs, and zero raw hex in Terminal/
      25 Side-by-side delivery, opt-in -Modern/-SideBySide shortcut cutover with legacy fallback,
         UI-01..UI-54 CONFORMANCE.md record (zero catalog drive-letter paths), and StageVerifyRunner
         --stage-verify wiring (CANONR-0964)
      26 Worker Observatory shell wiring, tear-off spec, state round-trip defaults, F1 help topic
         anchors, and zero-hex/W2/W3/W8 guard over modern/Observatory/ (CANONR-1017)
      27 Telemetry Observability & Agent-Chat shell wiring, tear-off spec, ModernUiState round-trip
         defaults (7d, trends, canon), updated module.telemetry F1 help anchors, glyph coverage,
         zero-network Invariant 11, and W2/W3/W8 + zero-hex guards over modern/Telemetry/ (CANONR-1058)
      28 Portfolio Health Hub shell wiring, tear-off spec, ModernUiState round-trip defaults
         (hub, all, empty), dashboard badge linking, NewSpec prefill, glyphs, F1 help anchors,
         and W2/W3/W8 + zero-hex/zero-network guards over modern/Health/ (CANONR-1042)
      29 Code Changes & Safety-Net Inspector shell wiring, tear-off spec, ModernUiState round-trip
         defaults (changes, auto, false, false, empty), Observatory/Projects/RecentPasses jump
         wiring, glyphs, updated module.code-changes F1 help anchors, and W2/W3/W8 + zero-hex/
         zero-network guards over modern/CodeChanges/ (CANONR-1051)
      30 Lab Manager shell wiring, tear-off spec, ModernUiState round-trip defaults (all, true,
         420, empty, no AutoPreviewEnabled), RemoteBridge lab hooks, nav/status lease badge,
         glyphs, updated module.lab-manager F1 help anchors, and W2/W3/W8 + zero-hex/zero-network
         guards over modern/Lab/ (CANONR-1053)
      31 Inbox & Quiz Workbench shell wiring, tear-off spec, ModernUiState round-trip defaults
         (Impact, SpecApprovals, workbench, All), AI quiz escalation routing, glyphs, updated
         module.inbox-quiz F1 help anchors, and W2/W3/W8 + zero-hex/zero-network guards over
         modern/InboxQuiz/ (CANONR-1036)
      32 Releases Command Center shell wiring, tear-off spec, ModernUiState round-trip defaults
         (command-center, 10, true, 420, empty, all, zero auto-probe persistence), RemoteBridge
         delivery hook wiring, glyphs, updated module.releases F1 help anchors, and W2/W3/W8 +
         zero-hex/zero-network/zero-timer guards over modern/Releases/ (CANONR-1087)
      33 Sza.FileEngineKit vendoring, SHA-256 verification target, additive nuget.config feed,
         PqFileEngineBridge static/conformance guards (zero Win32 SCM/raw prose/hex), all 26
         migrated modern/ files, and live PQSHELL_FILEDO_DISABLE/FILEDO_CLI_DISABLE fallback
         round-trips (CANONR-1128)
      34 Ticket Flow Board shell wiring, tear-off spec, ModernUiState round-trip defaults
         (flow-canvas, true, false, empty), pq.flow glyph, F1 help topic/anchors, and
         W2/W3/W8/zero-hex/zero-network/house-style guards over modern/FlowBoard/ (CANONR-1150)
      35 Tear-off header submenu wiring across registered modules (CANONR-1398)
      36 Sza.ExchangeKit.Core vendoring, SHA-256 verification target, additive nuget.config mapping,
         zero WinForms/ZXing/worker assets, removed local QrCodeMatrix.cs, and live QrCodeMatrix round-trip (CANONR-1320)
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
$modernRoot = Join-Path $guiRoot 'modern'
$modernUiRoot = Join-Path $modernRoot 'Ui'
$modernHostRoot = Join-Path $modernRoot 'Host'
$modernStateRoot = Join-Path $modernRoot 'State'
$legacyVbproj = Join-Path $guiRoot 'src\PQShell.vbproj'
$assertPortable = Join-Path $harnessRoot 'assert-portable.ps1'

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

function Get-ContrastRatio([int[]]$A, [int[]]$B) {
    $l1 = Get-RelativeLuminance $A[0] $A[1] $A[2]
    $l2 = Get-RelativeLuminance $B[0] $B[1] $B[2]
    if ($l1 -lt $l2) { $tmp = $l1; $l1 = $l2; $l2 = $tmp }
    return (($l1 + 0.05) / ($l2 + 0.05))
}

function Parse-RgbLiteral([string]$Text, [string]$VarName) {
    $m = [regex]::Match($Text, "(?:Color\s+)?$([regex]::Escape($VarName))\s*=\s*Color\.FromRgb\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)")
    if (-not $m.Success) { throw "Could not parse Color.FromRgb for '$VarName'" }
    return @([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value)
}

function Parse-RoleRgbLiteral([string]$Text, [string]$RoleName) {
    $m = [regex]::Match($Text, "\[`"$([regex]::Escape($RoleName))`"\]\s*=\s*Color\.FromRgb\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)")
    if (-not $m.Success) { throw "Could not parse Color.FromRgb for role '$RoleName'" }
    return @([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value)
}

function Remove-CsCommentsAndStrings([string]$Source) {
    # Replace block/line comments with spaces and string contents with empty quotes so regex guards
    # judge code structure rather than documentation comments or prose literals.
    $noBlock = [regex]::Replace($Source, '(?s)/\*.*?\*/', { param($m) $m.Value -replace '[^\r\n]', ' ' })
    $noLine = [regex]::Replace($noBlock, '(?m)//[^\r\n]*$', '')
    return $noLine
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-modern-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)
$savedDeliveryRoot = $env:SZA_DELIVERY_ROOT
$savedFileDoDisable = $env:PQSHELL_FILEDO_DISABLE
$savedLegacyFileDoDisable = $env:FILEDO_CLI_DISABLE

try {
    $env:PQSHELL_FILEDO_DISABLE = '1'
    $env:FILEDO_CLI_DISABLE = $null
    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $repoRoot -ScratchDir $scratch
    . (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
    $atomicSupport = Get-PqAtomicFileTestSupport -RepoRoot $repoRoot
    . (Join-Path $PSScriptRoot '_pqshell-uikit-ref.ps1')
    $uikitSupport = Get-PqUiKitTestSupport -RepoRoot $repoRoot
    $csprojPath = Join-Path $modernRoot 'PQShell.Modern.csproj'
    $nugetPath = Join-Path $modernRoot 'nuget.config'
    $manifestPath = Join-Path $modernRoot 'app.manifest'
    $programPath = Join-Path $modernRoot 'Program.cs'
    $buildPs1Path = Join-Path $modernRoot 'build.ps1'
    $nupkgPath = $uikitSupport.PackagePath
    $hostPath = Join-Path $modernHostRoot 'PqKitHost.cs'
    $palettePath = Join-Path $modernHostRoot 'PqThemePalette.cs'
    $stringsPath = Join-Path $modernHostRoot 'PqKitStrings.cs'
    $glyphsPath = Join-Path $modernHostRoot 'PqKitGlyphs.cs'
    $statePath = Join-Path $modernStateRoot 'ModernUiState.cs'

    Run-Case '1. PQShell.Modern.csproj contract, pinned Sza.UiKit 26.1227.1748, nupkg SHA-256, and untouched legacy vbproj' {
        Assert-That (Test-Path -LiteralPath $csprojPath -PathType Leaf) 'Missing PQShell.Modern.csproj'
        Assert-That (Test-Path -LiteralPath $nupkgPath -PathType Leaf) 'Missing vendored Sza.UiKit.26.1227.1748.nupkg'
        $uikitDir = Join-Path $modernRoot 'packages\uikit'
        $allUiKitPkgs = @(Get-ChildItem -LiteralPath $uikitDir -Filter 'Sza.UiKit.*.nupkg' -File)
        Assert-That ($allUiKitPkgs.Count -eq 1 -and $allUiKitPkgs[0].Name -ceq 'Sza.UiKit.26.1227.1748.nupkg') "Expected exactly one vendored Sza.UiKit package (26.1227.1748), found: $(($allUiKitPkgs | ForEach-Object Name) -join ', ')"
        $shaSidecar = $nupkgPath + '.sha256'
        Assert-That (Test-Path -LiteralPath $shaSidecar -PathType Leaf) 'Missing Sza.UiKit.26.1227.1748.nupkg.sha256 sidecar'
        $csproj = [IO.File]::ReadAllText($csprojPath)
        [xml]$xml = $csproj

        Assert-That ($csproj -match '<OutputType>WinExe</OutputType>') 'OutputType must be WinExe'
        Assert-That ($csproj -match '<TargetFramework>net10\.0-windows</TargetFramework>') 'TargetFramework must be net10.0-windows'
        Assert-That ($csproj -match '<UseWPF>true</UseWPF>') 'UseWPF must be true'
        Assert-That ($csproj -match '<UseWindowsForms>false</UseWindowsForms>') 'UseWindowsForms must be false'
        Assert-That ($csproj -match '<Nullable>enable</Nullable>') 'Nullable must be enable'
        Assert-That ($csproj -match '<AssemblyName>PQShellModern</AssemblyName>') 'AssemblyName must be PQShellModern'
        Assert-That ($csproj -match '<ApplicationManifest>app\.manifest</ApplicationManifest>') 'ApplicationManifest must reference app.manifest'
        Assert-That ($csproj -match '<PackageReference\s+Include="Sza\.UiKit"\s+Version="26\.1227\.1748"\s*/>') 'Must pin Sza.UiKit Version="26.1227.1748"'
        Assert-That ($csproj -notmatch '<ProjectReference\b') 'Must not contain any ProjectReference (especially to Sza.UiKit source)'
        Assert-That ($csproj -notmatch 'Sza\.UiKit\.vbproj') 'Must not reference Sza.UiKit.vbproj'
        Assert-That ($csproj -match 'VerifyUiKitPackageHash') 'Must verify vendored nupkg SHA-256 before build'
        Assert-That ($null -ne $xml.Project) 'PQShell.Modern.csproj must parse as valid XML'

        $mSha = [regex]::Match($csproj, '<UiKitPackageSha256>([0-9a-fA-F]{64})</UiKitPackageSha256>')
        Assert-That $mSha.Success 'PQShell.Modern.csproj missing UiKitPackageSha256'
        $actualSha = (Get-FileHash -LiteralPath $nupkgPath -Algorithm SHA256).Hash
        Assert-That ($actualSha -ieq $mSha.Groups[1].Value) "Sza.UiKit.26.1227.1748.nupkg SHA-256 mismatch: expected $($mSha.Groups[1].Value), actual $actualSha"
        $sidecarSha = ([IO.File]::ReadAllText($shaSidecar).Trim() -split '\s+')[0]
        Assert-That ($actualSha -ieq $sidecarSha) "Sza.UiKit.26.1227.1748.nupkg.sha256 mismatch: expected $sidecarSha, actual $actualSha"

        $allCs = @(Get-ChildItem -LiteralPath $modernRoot -Filter '*.cs' -Recurse | Where-Object { $_.FullName -notmatch '\\(bin|obj)\\' })
        Assert-That ($allCs.Count -ge 7) "Expected at least 7 C# files under modern/, found $($allCs.Count)"
        $copiedKitFiles = @(Get-ChildItem -LiteralPath $modernRoot -Recurse -File | Where-Object {
            $_.FullName -notmatch '\\(bin|obj|packages)\\' -and ($_.Name -match '^KitApp\.|^KitWindow\.|^KitPalette\.|^KitMetrics\.|^IKitHost\.')
        })
        Assert-That ($copiedKitFiles.Count -eq 0) "Must not copy Sza.UiKit source files into modern/: $(($copiedKitFiles | ForEach-Object { $_.Name }) -join ', ')"

        $legacyText = [IO.File]::ReadAllText($legacyVbproj)
        Assert-That ($legacyText -cnotmatch 'Sza\.UiKit') 'Legacy PQShell.vbproj must remain free of Sza.UiKit'
    }

    Run-Case '2. additive nuget.config (no <clear/>) and PerMonitorV2 app.manifest' {
        Assert-That (Test-Path -LiteralPath $nugetPath -PathType Leaf) 'Missing modern/nuget.config'
        Assert-That (Test-Path -LiteralPath $manifestPath -PathType Leaf) 'Missing modern/app.manifest'

        $nugetText = [IO.File]::ReadAllText($nugetPath)
        [xml]$nugetXml = $nugetText
        $nugetNoComments = [regex]::Replace($nugetText, '(?s)<!--.*?-->', '')
        Assert-That ($nugetNoComments -notmatch '<\s*clear\s*/?\s*>' -and $null -eq $nugetXml.configuration.packageSources.PSObject.Properties['clear']) 'nuget.config must be additive and contain no <clear/>'
        $sources = @($nugetXml.configuration.packageSources.add)
        $localFeed = $sources | Where-Object { $_.value -eq 'packages\uikit' }
        Assert-That ($null -ne $localFeed) 'nuget.config must register local feed value="packages\uikit"'
        $nugetOrg = $sources | Where-Object { $_.value -match 'nuget\.org' }
        Assert-That ($null -ne $nugetOrg) 'nuget.config must keep nuget.org source'

        $manifestText = [IO.File]::ReadAllText($manifestPath)
        [xml]$null = $manifestText
        Assert-That ($manifestText -match 'requestedExecutionLevel\s+level="asInvoker"\s+uiAccess="false"') 'app.manifest must run asInvoker'
        Assert-That ($manifestText -match '8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a') 'app.manifest must declare Windows 10/11 compatibility GUID'
        Assert-That ($manifestText -match '<dpiAwareness[^>]*>PerMonitorV2(?:,PerMonitor)?</dpiAwareness>') 'app.manifest must declare PerMonitorV2 dpiAwareness'
        Assert-That ($manifestText -match '<dpiAware[^>]*>true/pm</dpiAware>') 'app.manifest must declare legacy true/pm dpiAware fallback'
    }

    Run-Case '3. PqKitHost, KitApp.Ensure, live themes/HighContrast, WCAG AA contrast, density toggle, and lifecycle' {
        $hostText = [IO.File]::ReadAllText($hostPath)
        $paletteText = [IO.File]::ReadAllText($palettePath)
        $stringsText = [IO.File]::ReadAllText($stringsPath)
        $glyphsText = [IO.File]::ReadAllText($glyphsPath)
        $programText = [IO.File]::ReadAllText($programPath)
        $shellWindowText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ModernShellWindow.cs'))

        Assert-That ($hostText -match 'class\s+PqKitHost\s*:\s*IKitHost\s*,\s*IKitGlyphProvider\s*,\s*IKitPaletteBridge\s*,\s*IDisposable') `
            'PqKitHost must implement IKitHost, IKitGlyphProvider, IKitPaletteBridge, and IDisposable'
        Assert-That (($programText + "`n" + $shellWindowText) -match 'KitApp\.Ensure\(' -and
                     ($programText + "`n" + $shellWindowText) -match 'KitApp\.OpenWindow\(' -and
                     $programText -match 'KitApp\.CloseAll\(') `
            'Bootstrap must wire KitApp.Ensure, KitApp.OpenWindow, and KitApp.CloseAll'
        Assert-That ($hostText -match 'event\s+EventHandler\?\s+ThemeChanged' -and $hostText -match 'ThemeChanged\?\.Invoke') `
            'PqKitHost must raise ThemeChanged on theme/system/contrast transitions'
        Assert-That ($hostText -match 'event\s+EventHandler\?\s+ScaleChanged' -and $hostText -match 'ScaleChanged\?\.Invoke') `
            'PqKitHost must raise ScaleChanged on density or TextScaleFactor changes'
        Assert-That ($hostText -match 'KitProfile\.Ordinary\s*:\s*KitProfile\.Compact') `
            'PqKitHost.Profile must default to KitProfile.Compact and switch to KitProfile.Ordinary for Comfortable'
        Assert-That ($hostText -match 'KitMetrics\.ForProfile\(Profile') 'PqKitHost.Metrics must delegate to KitMetrics.ForProfile'
        Assert-That ($hostText -match 'SystemEvents\.UserPreferenceChanged\s*\+=\s*OnUserPreferenceChanged' -and
                     $hostText -match 'SystemEvents\.UserPreferenceChanged\s*-=\s*OnUserPreferenceChanged') `
            'PqKitHost must subscribe and unsubscribe UserPreferenceChanged cleanly'
        Assert-That ($hostText -match 'Theme\.BorderDim') 'PqKitHost.PopulateExtraResources must override Theme.BorderDim in High Contrast'
        Assert-That ($hostText -match 'KitPaletteBridge' -and $hostText -match 'KitHelpMap\.Parse\(') 'PqKitHost must delegate palette bridge to KitPaletteBridge and context help to KitHelpMap'

        Assert-That ($paletteText -match 'KitPaletteBridge' -and $paletteText -match 'KitPalette\.HighContrastBase\(') 'PqThemePalette must build palettes through KitPaletteBridge and KitPalette.HighContrastBase'
        Assert-That ($paletteText -match 'KitPalette\.LightSelectedSurface') 'PqThemePalette must reuse KitPalette.LightSelectedSurface'
        Assert-That ($paletteText -match 'AppsUseLightTheme') 'PqThemePalette must read Windows AppsUseLightTheme for System mode'
        Assert-That ($paletteText -match 'DwmSetWindowAttribute') 'PqThemePalette must theme window title bars via DwmSetWindowAttribute'

        # WCAG AA >= 4.5:1 checks on Dark and Light palette literals
        $darkStart = $paletteText.IndexOf('private static IReadOnlyDictionary<string, Color> BuildDarkRoleOverrides()', [StringComparison]::Ordinal)
        $lightStart = $paletteText.IndexOf('private static IReadOnlyDictionary<string, Color> BuildLightRoleOverrides()', [StringComparison]::Ordinal)
        Assert-That ($darkStart -gt 0 -and $lightStart -gt $darkStart) 'Could not locate Dark and Light sections in PqThemePalette.cs'
        $darkSec = $paletteText.Substring($darkStart, $lightStart - $darkStart)
        $lightSec = $paletteText.Substring($lightStart)

        $dSurfaces = @((Parse-RgbLiteral $darkSec 'surfaceWindow'), (Parse-RgbLiteral $darkSec 'surfaceRaised'), (Parse-RgbLiteral $darkSec 'surfaceSunken'))
        foreach ($fgName in @('textPrimary', 'textMuted', 'textDisabled')) {
            $fg = Parse-RgbLiteral $darkSec $fgName
            foreach ($bg in $dSurfaces) {
                $cr = Get-ContrastRatio $fg $bg
                Assert-That ($cr -ge 4.5) ("Dark $fgName contrast is {0:N2}:1 (< 4.5:1)" -f $cr)
            }
        }
        $dAccCr = Get-ContrastRatio (Parse-RgbLiteral $darkSec 'accentInk') (Parse-RgbLiteral $darkSec 'accent')
        Assert-That ($dAccCr -ge 4.5) ("Dark accentInk on accent contrast is {0:N2}:1 (< 4.5:1)" -f $dAccCr)
        foreach ($role in @('Link', 'Info', 'Success', 'Warning', 'Danger')) {
            $cr = Get-ContrastRatio (Parse-RoleRgbLiteral $darkSec $role) $dSurfaces[1]
            Assert-That ($cr -ge 4.5) ("Dark $role on surfaceRaised contrast is {0:N2}:1 (< 4.5:1)" -f $cr)
        }

        $lSurfaces = @((Parse-RgbLiteral $lightSec 'lWindow'), (Parse-RgbLiteral $lightSec 'lRaised'), (Parse-RgbLiteral $lightSec 'lSunken'))
        foreach ($fgName in @('lText', 'lMuted')) {
            $fg = Parse-RgbLiteral $lightSec $fgName
            foreach ($bg in $lSurfaces) {
                $cr = Get-ContrastRatio $fg $bg
                Assert-That ($cr -ge 4.5) ("Light $fgName contrast is {0:N2}:1 (< 4.5:1)" -f $cr)
            }
        }
        $lDisCr = Get-ContrastRatio (Parse-RgbLiteral $lightSec 'lDisabled') $lSurfaces[1]
        Assert-That ($lDisCr -ge 4.5) ("Light lDisabled on lRaised contrast is {0:N2}:1 (< 4.5:1)" -f $lDisCr)
        $lAccCr = Get-ContrastRatio (Parse-RgbLiteral $lightSec 'lAccentInk') (Parse-RgbLiteral $lightSec 'lAccent')
        Assert-That ($lAccCr -ge 4.5) ("Light lAccentInk on lAccent contrast is {0:N2}:1 (< 4.5:1)" -f $lAccCr)
        foreach ($role in @('Success', 'Warning', 'Danger')) {
            $cr = Get-ContrastRatio (Parse-RoleRgbLiteral $lightSec $role) $lSurfaces[1]
            Assert-That ($cr -ge 4.5) ("Light $role on lRaised contrast is {0:N2}:1 (< 4.5:1)" -f $cr)
        }

        # Verify IKitStrings delegation to KitDefaultStrings, product overrides, and two-dot ellipsis style
        Assert-That ($stringsText -match 'class\s+PqKitStrings\s*:\s*IKitStrings\s*,\s*IKitRailStrings\s*,\s*IKitDetailsStrings') `
            'PqKitStrings must implement IKitStrings, IKitRailStrings, and IKitDetailsStrings'
        Assert-That ($stringsText -match 'new\s+KitDefaultStrings\("en",\s*ProductOverrides\)') `
            'PqKitStrings must delegate matching English strings to KitDefaultStrings("en", ProductOverrides)'
        Assert-That ($stringsText -notmatch '\.\.\.') 'PqKitStrings UI prose must use .. instead of ...'
        foreach ($member in @('Search', 'Help', 'More', 'Loading', 'Close', 'Cancel', 'Ok', 'Apply', 'Retry', 'Reset',
            'ExpandAll', 'CollapseAll', 'Browse', 'Copy', 'Columns', 'NothingFound', 'OpensWindow', 'Pending',
            'CommandFailed', 'PageHelpTip', 'SearchPrompt', 'ClearSearch', 'NavigationName', 'OptionalStep',
            'ChangeShortcut', 'PressChord', 'SecretSet', 'Clear', 'OpenInExplorer', 'PathNotFound', 'ValueNotUnderstood',
            'RevertDraft', 'StateOff', 'StateBroken', 'StateRestricted', 'Refresh', 'Filter', 'NothingSelected',
            'LoadFailed', 'DetailsPane', 'ViewDetails', 'ViewCompact', 'ViewTiles', 'Save', 'Back', 'Next',
            'Finish', 'Skip', 'SaveToFile', 'Checking', 'SecretRepeat', 'SecretMismatch', 'Copied',
            'OpensWindowTip', 'SelectedCount', 'SelectedItems', 'StepOf', 'SecretTooShort', 'ExpiresIn',
            'RailResizeName', 'DetailsResizeName')) {
            Assert-That ($stringsText -match "\b$([regex]::Escape($member))\b") "PqKitStrings missing member '$member'"
        }
        Assert-That ($glyphsText -match 'class\s+PqKitGlyphs\s*:\s*IKitGlyphProvider' -and $glyphsText -match 'clone\.Freeze\(\)' -and $glyphsText -match 'KitGlyphPack\.Default\.TryGetGlyphGeometry\(') `
            'PqKitGlyphs must implement IKitGlyphProvider, freeze custom geometries, and delegate standard glyphs to KitGlyphPack.Default'
        $customGlyphMatches = [regex]::Matches($glyphsText, '\["([^"]+)"\]\s*=')
        $dupKitGlyphs = @($customGlyphMatches | ForEach-Object { $_.Groups[1].Value } | Where-Object { $uikitSupport.EmbeddedGlyphIds.Contains($_) })
        Assert-That ($dupKitGlyphs.Count -eq 0) "PqKitGlyphs.cs must retire icons already shipped in KitGlyphPack.Default: $($dupKitGlyphs -join ', ')"
    }

    Run-Case '4. modern-ui-state.json persistence, SZA_PORTFOLIO_ROOT, and read-only one-way seeding from ui-state.json' {
        Assert-That (Test-Path -LiteralPath $statePath -PathType Leaf) 'Missing State/ModernUiState.cs'
        $stateText = [IO.File]::ReadAllText($statePath)
        Assert-That ($stateText -match 'ModernFileName\s*=\s*"modern-ui-state\.json"') 'Must persist to modern-ui-state.json'
        Assert-That ($stateText -match 'LegacyFileName\s*=\s*"ui-state\.json"') 'Must reference legacy ui-state.json'
        Assert-That ($stateText -match 'Environment\.GetEnvironmentVariable\("SZA_PORTFOLIO_ROOT"\)') 'Must honour SZA_PORTFOLIO_ROOT'
        Assert-That ($stateText -match 'DensityCompact\s*=\s*"Compact"' -and $stateText -match 'Density\s*\{\s*get;\s*set;\s*\}\s*=\s*ModernUiStateStore\.DensityCompact') `
            'ModernUiStateData.Density must default to Compact'
        Assert-That ($stateText -match 'using\s+Sza\.AtomicFile;' -and $stateText -match 'AtomicFile\.WriteAllBytes\(\s*modernPath,') 'Must save modern-ui-state.json atomically via Sza.AtomicFile.AtomicFile.WriteAllBytes'
        Assert-That ($stateText -notmatch 'WriteAllText\(\s*legacyPath|File\.Move\([^)]*legacyPath|File\.Delete\([^)]*legacyPath') `
            'Legacy ui-state.json must be strictly read-only'
        foreach ($prop in @('Theme', 'AutoRefresh', 'ConsoleHeight', 'ConsoleCollapsed', 'WindowX', 'WindowY', 'WindowWidth', 'WindowHeight', 'WindowMaximized')) {
            Assert-That ($stateText -match "`"$prop`"") "One-way legacy seeder missing property '$prop'"
        }
        Assert-That ($stateText -match 'SeededFromLegacy\s*=\s*true') 'Seeder must mark SeededFromLegacy = true'
    }

    Run-Case '5. UI standard guard (W2/W3/W8) over modern/Ui/ with negative self-checks' {
        Assert-That (Test-Path -LiteralPath $modernUiRoot -PathType Container) 'Missing modern/Ui folder'
        $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
        $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
        $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
        $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
        $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')

        # Provable-failable negative self-checks
        Assert-That ($rxW2Control.IsMatch('var b = new Button();')) 'Guard self-check failed: W2-control missed new Button()'
        Assert-That ($rxW2Template.IsMatch('var s = new Style();')) 'Guard self-check failed: W2-template missed new Style()'
        Assert-That ($rxW2KitStyle.IsMatch('x = "Kit.PrimaryButton";')) 'Guard self-check failed: W2-kit-style missed Kit.PrimaryButton'
        Assert-That ($rxW2WinSub.IsMatch('public class MyWin : KitWindow')) 'Guard self-check failed: W2-window-subclass missed KitWindow'
        Assert-That ($rxW3Colour.IsMatch('var c = Color.FromRgb(1, 2, 3);')) 'Guard self-check failed: W3-colour missed Color.FromRgb'
        Assert-That ($rxW3Colour.IsMatch('var h = "#AABBCC";')) 'Guard self-check failed: W3-colour missed hex literal'
        Assert-That ($rxW8WinForms.IsMatch('using System.Windows.Forms;')) 'Guard self-check failed: W8-winforms missed System.Windows.Forms'

        $xamlFiles = @(Get-ChildItem -LiteralPath $modernRoot -Filter '*.xaml' -Recurse -File | Where-Object { $_.FullName -notmatch '\\(bin|obj)\\' })
        Assert-That ($xamlFiles.Count -eq 0) "W2-xaml: private XAML files are forbidden under modern/: $(($xamlFiles | ForEach-Object { $_.Name }) -join ', ')"

        $uiFiles = @(Get-ChildItem -LiteralPath $modernUiRoot -Filter '*.cs' -Recurse -File)
        Assert-That ($uiFiles.Count -ge 1) 'No .cs files found under modern/Ui/'
        foreach ($f in $uiFiles) {
            $code = Remove-CsCommentsAndStrings ([IO.File]::ReadAllText($f.FullName))
            Assert-That (-not $rxW2Control.IsMatch($code)) "W2-control violation in $($f.Name)"
            Assert-That (-not $rxW2Template.IsMatch($code)) "W2-template violation in $($f.Name)"
            Assert-That (-not $rxW2KitStyle.IsMatch($code)) "W2-kit-style violation in $($f.Name)"
            Assert-That (-not $rxW2WinSub.IsMatch($code)) "W2-window-subclass violation in $($f.Name)"
            Assert-That (-not $rxW3Colour.IsMatch($code)) "W3-colour violation in $($f.Name)"
            Assert-That (-not $rxW8WinForms.IsMatch($code)) "W8-winforms violation in $($f.Name)"
        }

        # Colour construction outside Host/PqThemePalette.cs is forbidden across modern/
        $nonPaletteCs = @(Get-ChildItem -LiteralPath $modernRoot -Filter '*.cs' -Recurse -File | Where-Object {
            $_.FullName -notmatch '\\(bin|obj)\\' -and $_.Name -cne 'PqThemePalette.cs'
        })
        foreach ($f in $nonPaletteCs) {
            $code = Remove-CsCommentsAndStrings ([IO.File]::ReadAllText($f.FullName))
            Assert-That (-not $rxW3Colour.IsMatch($code)) "W3-colour violation outside PqThemePalette.cs in $($f.Name)"
        }
    }

    Run-Case '6. modern/build.ps1 -DryRun honours SZA_DELIVERY_ROOT and assert-portable.ps1 passes' {
        Assert-That (Test-Path -LiteralPath $buildPs1Path -PathType Leaf) 'Missing modern/build.ps1'
        $buildText = [IO.File]::ReadAllText($buildPs1Path)
        Assert-That ($buildText.Contains('$env:SZA_DELIVERY_ROOT')) 'modern/build.ps1 must read SZA_DELIVERY_ROOT'
        Assert-That ($buildText.Contains('PQShellModern.exe')) 'modern/build.ps1 must deliver PQShellModern.exe'

        $customDeploy = Join-Path $scratch 'modern-delivery'
        $null = [IO.Directory]::CreateDirectory($customDeploy)
        $env:SZA_DELIVERY_ROOT = $customDeploy
        $global:LASTEXITCODE = 0
        $out = @(& $buildPs1Path -Task publish -Configuration Release -DryRun *>&1 | ForEach-Object { "$_" })
        $code = if ($null -eq $LASTEXITCODE) { 0 } else { [int]$LASTEXITCODE }
        Assert-That ($code -eq 0) "modern/build.ps1 -DryRun exited $code ($($out -join ' '))"
        $joined = $out -join "`n"
        $expectedTarget = [IO.Path]::GetFullPath((Join-Path $customDeploy 'PQShellModern.exe'))
        Assert-That ($joined.Contains("-> $expectedTarget")) "Expected DryRun publish target '$expectedTarget', got: $joined"
        Assert-That ($joined.Contains('PQShell.Modern.csproj')) 'DryRun must target PQShell.Modern.csproj'

        $portOut = @(& $assertPortable -Root $modernRoot *>&1 | ForEach-Object { "$_" })
        $portCode = $LASTEXITCODE
        Assert-That ($portCode -eq 0) "assert-portable.ps1 failed on modern/ (exit $portCode): $($portOut -join ' | ')"
    }

    # Compile pure-.NET modern C# layers once for live behavioral checks in Cases 7-12.
    $pureSourceRels = @(
        'State\ModernUiState.cs',
        'Tables\PqTableState.cs',
        'Data\PortfolioModels.cs',
        'Data\PqCheckout.cs',
        'Data\IPortfolioDataService.cs',
        'Data\FilePortfolioDataService.cs',
        'Modules\PqModuleDescriptor.cs',
        'Surfaces\IRichSurfaceHost.cs',
        'Surfaces\MarkdownDocumentModel.cs',
        'Surfaces\CodeDiffModel.cs',
        'Surfaces\TelemetryChartModel.cs',
        'Surfaces\ImagePreviewModel.cs',
        'Surfaces\TerminalSurfaceModel.cs',
        'Dashboard\CommandLogConsoleController.cs',
        'Dashboard\DashboardControllers.cs',
        'Dialogs\OperationalDialogIds.cs',
        'Dialogs\ProviderLimitsModel.cs',
        'Dialogs\ProvidersAndRoutesModel.cs',
        'Dialogs\NewSpecAndRegisterModel.cs',
        'Dialogs\DoctorReportsAboutModel.cs',
        'Help\PqContextHelpCatalog.cs',
        'Help\PqContextHelpTopics.cs',
        'Help\PqContextHelpHtmlRenderer.cs'
    )
    $compileDir = Join-Path $scratch 'pure-cs'
    $null = [IO.Directory]::CreateDirectory($compileDir)
    $tempCsFiles = New-Object 'System.Collections.Generic.List[string]'
    foreach ($rel in $pureSourceRels) {
        $srcPath = Join-Path $modernRoot $rel
        Assert-That (Test-Path -LiteralPath $srcPath -PathType Leaf) "Missing pure C# source: $rel"
        $destPath = Join-Path $compileDir ([IO.Path]::GetFileName($rel))
        [IO.File]::WriteAllText($destPath, "#nullable enable`n" + [IO.File]::ReadAllText($srcPath))
        $tempCsFiles.Add($destPath)
    }
    $stageVerifySrc = [IO.File]::ReadAllText((Join-Path $modernRoot 'Stage\StageVerifyRunner.cs'))
    $overflowMethodMatch = [regex]::Match($stageVerifySrc, '(?s)internal static \(double DesiredContentWidth,.*?\r?\n        \}')
    Assert-That $overflowMethodMatch.Success 'StageVerifyRunner.cs must define internal static ComputeTextBlockContentOverflow'
    $wrapMethodMatch = [regex]::Match($stageVerifySrc, '(?s)internal static \(bool Wrapped,.*?\r?\n        \}')
    Assert-That $wrapMethodMatch.Success 'StageVerifyRunner.cs must define internal static EvaluatePageTitleWrapping'
    $probeMethod = $overflowMethodMatch.Value -replace '^internal static', 'public static'
    $wrapProbeMethod = $wrapMethodMatch.Value -replace '^internal static', 'public static'
    $probeSource = "#nullable enable`nusing System;`nnamespace PQShell.Modern.Stage`n{`n    public static class StageVerifyMathProbe`n    {`n$probeMethod`n`n$wrapProbeMethod`n    }`n}`n"
    $probePath = Join-Path $compileDir 'StageVerifyMathProbe.cs'
    [IO.File]::WriteAllText($probePath, $probeSource)
    $tempCsFiles.Add($probePath)
    $tempCsFiles.Add($feSupport.BridgeSourcePath)
    $refDlls = @([IO.Directory]::GetFiles((Join-Path $PSHOME 'ref'), '*.dll')) + @($feSupport.AssemblyPath, $atomicSupport.AssemblyPath)
    $typeSuffix = [guid]::NewGuid().ToString('N').Substring(0, 6)
    $pureCompiled = $false
    $compileErr = ''
    try {
        if (-not ('PQShell.Modern.Modules.PqModuleDescriptor' -as [type])) {
            Add-Type -Path $tempCsFiles.ToArray() -ReferencedAssemblies $refDlls -IgnoreWarnings -OutputAssembly (Join-Path $compileDir "pqmodern-pure-$typeSuffix.dll") -ErrorAction Stop
            $null = [System.Reflection.Assembly]::LoadFrom((Join-Path $compileDir "pqmodern-pure-$typeSuffix.dll"))
        }
        $pureCompiled = $true
    }
    catch {
        $compileErr = $_.Exception.Message
    }

    Run-Case '7. Module contract (IPqPanelModule), Wave 2-3 registry, ModernShellWindow, and glyph coverage' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $glyphText = [IO.File]::ReadAllText($glyphsPath)
        $expectedSurfaces = @(
            'dashboard', 'project-workspace', 'ticket-flow-board', 'ticket-workbench', 'worker-observatory', 'terminal-deck',
            'inbox-quiz', 'dependency-graph', 'releases', 'health-hub',
            'lab-manager', 'code-changes', 'telemetry'
        )
        $descriptors = [PQShell.Modern.Modules.PqModuleDescriptor]::CreateDefaultWaveDescriptors()
        Assert-That ($descriptors.Count -eq 13) "Expected 13 Wave 2-3 surface descriptors, got $($descriptors.Count)"
        $seenIds = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($d in $descriptors) {
            Assert-That (-not [string]::IsNullOrWhiteSpace($d.Id)) 'Descriptor Id must not be empty'
            Assert-That ($seenIds.Add($d.Id)) "Duplicate descriptor Id: $($d.Id)"
            Assert-That (-not [string]::IsNullOrWhiteSpace($d.Title)) "Descriptor $($d.Id) missing Title"
            Assert-That (-not [string]::IsNullOrWhiteSpace($d.HelpTopicKey)) "Descriptor $($d.Id) missing HelpTopicKey"
            Assert-That (-not [string]::IsNullOrWhiteSpace($d.SectionId)) "Descriptor $($d.Id) missing SectionId"
            Assert-That ($d.SupportsTabHost -and $d.SupportsTearOffWindow) "Descriptor $($d.Id) must support both tab and tear-off window hosts"
            Assert-That ($glyphText -match "\[`"$([regex]::Escape($d.IconId))`"\]") "Glyph id '$($d.IconId)' for module '$($d.Id)' missing from PqKitGlyphs.cs"
        }
        foreach ($sid in $expectedSurfaces) {
            Assert-That ($seenIds.Contains($sid)) "Missing Wave 2-3 surface id '$sid'"
        }
        foreach ($shellGlyph in @('action.tearoff', 'action.theme', 'action.density', 'action.columns', 'pq.workbench', 'pq.graph')) {
            Assert-That ($glyphText -match "\[`"$([regex]::Escape($shellGlyph))`"\]") "Missing shell glyph '$shellGlyph' in PqKitGlyphs.cs"
        }

        $moduleIfacePath = Join-Path $modernRoot 'Modules\IPqPanelModule.cs'
        $registryPath = Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'
        $shellPath = Join-Path $modernUiRoot 'ModernShellWindow.cs'
        Assert-That (Test-Path -LiteralPath $moduleIfacePath -PathType Leaf) 'Missing Modules/IPqPanelModule.cs'
        Assert-That (Test-Path -LiteralPath $registryPath -PathType Leaf) 'Missing Modules/PqModuleRegistry.cs'
        Assert-That (Test-Path -LiteralPath $shellPath -PathType Leaf) 'Missing Ui/ModernShellWindow.cs'

        $ifaceText = [IO.File]::ReadAllText($moduleIfacePath)
        $regText = [IO.File]::ReadAllText($registryPath)
        $shellText = [IO.File]::ReadAllText($shellPath)
        $progText = [IO.File]::ReadAllText($programPath)

        Assert-That ($ifaceText -match 'interface\s+IPqPanelModule') 'Missing IPqPanelModule interface'
        Assert-That ($ifaceText -match 'GetOrCreateContent\(' -and $ifaceText -match 'IsViewCreated') 'IPqPanelModule must support lazy view creation'
        Assert-That ($ifaceText -match 'CreateTearOffWindowSpec\(' -and $ifaceText -match 'Modal\s*=\s*false') 'Tear-off window must be modeless KitWindow WindowSpec'
        Assert-That ($regText -match 'class\s+PqModuleRegistry' -and $regText -match 'CreateDefaultWaveDescriptors\(') 'PqModuleRegistry must register default Wave 2-3 surfaces'
        Assert-That ($regText -match 'BootstrapShellSpec\.BuildAppearancePage') 'PqModuleRegistry must reuse BootstrapShellSpec.BuildAppearancePage'
        Assert-That ($shellText -match 'class\s+ModernShellWindow\b' -and $shellText -notmatch 'class\s+ModernShellWindow\s*:\s*(?:KitWindow|Window)') 'ModernShellWindow must use composition, never subclass KitWindow/Window'
        Assert-That ($shellText -match 'BuildNavTree\(' -and $shellText -match 'CycleTheme\(' -and $shellText -match 'ToggleDensity\(' -and $shellText -match 'BuildStatusLine\(' -and $shellText -match 'OpenTearOffWindow\(') `
            'ModernShellWindow must expose nav rail, theme/density toggles, status strip, and tear-off hosting'
        Assert-That ($shellText -match 'KitApp\.OpenWindow\(') 'ModernShellWindow must open main and tear-off windows via KitApp.OpenWindow'
        Assert-That ($progText -match 'new\s+ModernShellWindow\(' -and $progText -match 'FilePortfolioDataService' -and $progText -match 'PqModuleRegistry\.CreateDefault\(') `
            'Program.cs must wire FilePortfolioDataService, PqModuleRegistry, and ModernShellWindow'
    }

    Run-Case '8. IPortfolioDataService / FilePortfolioDataService live reads and CLI steering delegation' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        # 8a. Live reads using registry.json fallback + queue + worker + runs + providers + PAUSE/STOP-*
        $pfRoot = Join-Path $scratch 'portfolio-reg'
        $null = [IO.Directory]::CreateDirectory((Join-Path $pfRoot 'run'))
        $null = [IO.Directory]::CreateDirectory((Join-Path $pfRoot 'holds'))

        $registryJson = @'
{
  "queueOrder": "list",
  "permissionMode": "acceptEdits",
  "agentOrder": ["codex", "claude"],
  "repos": [
    { "key": "alpha", "path": "P:\\alpha", "enabled": true, "role": "product", "rank": 20 },
    { "key": "beta", "path": "P:\\beta", "enabled": false, "role": "internal", "hold": true, "rank": 10 }
  ],
  "agents": [
    { "name": "codex", "costTier": "subscription", "maxParallel": 2, "routes": [{ "model": "gpt-6-luna", "max": 80 }] }
  ]
}
'@
        [IO.File]::WriteAllText((Join-Path $pfRoot 'registry.json'), $registryJson)

        $queueMd = @'
10
alpha:ALP-0001_first  26-12-25 10:00  Approved
alpha:ALP-0002        26-12-25 10:05  Implemented  # comment
--
beta:BET-0001         26-12-25 10:10  Draft
hold
beta
'@
        [IO.File]::WriteAllText((Join-Path $pfRoot 'PORTFOLIO_QUEUE.md'), $queueMd)

        $selfPid = [System.Diagnostics.Process]::GetCurrentProcess().Id
        $workerJson = "{`"pid`":$selfPid,`"repository`":`"alpha`",`"ticket`":`"ALP-0001`",`"agent`":`"codex`",`"model`":`"gpt-6-luna`",`"since`":`"2026-12-25T10:00:00Z`"}"
        [IO.File]::WriteAllText((Join-Path $pfRoot 'run\worker-1.json'), $workerJson)

        $runsMain = '{"run":"r1","pass":"p1","repo":"alpha","id":"ALP-0001","agent":"codex","outcome":"ok","moved":true,"seconds":12.5,"costUsd":0.15,"finishedAt":"2026-12-25T10:05:00Z"}' + "`n"
        $runsDay = '{"run":"r2","pass":"p2","repo":"alpha","id":"ALP-0002","agent":"claude","outcome":"ceiling-hit","moved":false,"seconds":42.0,"finishedAt":"2026-12-25T11:00:00Z"}' + "`n"
        [IO.File]::WriteAllText((Join-Path $pfRoot 'runs.jsonl'), $runsMain)
        [IO.File]::WriteAllText((Join-Path $pfRoot 'runs-2026-12-25.jsonl'), $runsDay)

        $providersJson = '[{"name":"claude","providerId":"anthropic","label":"Anthropic (Claude)","costTier":"subscription","maxParallel":3}]'
        [IO.File]::WriteAllText((Join-Path $pfRoot 'providers.json'), $providersJson)

        $futureIso = [DateTimeOffset]::UtcNow.AddHours(2).ToString('o')
        [IO.File]::WriteAllText((Join-Path $pfRoot 'holds\codex.json'), "{`"until`":`"$futureIso`",`"resetSource`":`"log`",`"pass`":`"p9`"}")
        [IO.File]::WriteAllText((Join-Path $pfRoot 'PAUSE'), '')
        [IO.File]::WriteAllText((Join-Path $pfRoot 'STOP'), '{"level":"drain","by":"owner","reason":"test"}')
        [IO.File]::WriteAllText((Join-Path $pfRoot 'STOP-repo__alpha'), '{"level":"pass","by":"owner"}')
        [IO.File]::WriteAllText((Join-Path $pfRoot 'STOP-ticket__alpha__ALP-0001'), '{"level":"halt","by":"owner"}')

        $capturedCalls = New-Object 'System.Collections.Generic.List[string]'
        $runner = [System.Func[string, System.Collections.Generic.IReadOnlyList[string], System.Threading.CancellationToken, System.Threading.Tasks.Task[PQShell.Modern.Data.PortfolioCliResult]]]{
            param($scriptPath, $argsList, $ct)
            $capturedCalls.Add(([IO.Path]::GetFileName($scriptPath) + '|' + ($argsList -join ' ')))
            $res = [PQShell.Modern.Data.PortfolioCliResult]::new()
            $res.ExitCode = 0
            $res.Output = 'ok'
            return [System.Threading.Tasks.Task]::FromResult($res)
        }

        $svc = [PQShell.Modern.Data.FilePortfolioDataService]::new($pfRoot, 'X:\fake\pq.ps1', 'X:\fake\spec-draft.ps1', $null, $runner)
        $snap = $svc.GetSnapshotAsync(10).GetAwaiter().GetResult()

        Assert-That ($snap.DataSourceName -eq 'file+cli') "Unexpected DataSourceName: $($snap.DataSourceName)"
        Assert-That ($snap.QueueOrder -eq 'list') "Expected queueOrder=list, got $($snap.QueueOrder)"
        Assert-That ($snap.Repositories.Count -eq 2) "Expected 2 repositories, got $($snap.Repositories.Count)"
        Assert-That ($snap.Repositories[0].Key -eq 'beta' -and $snap.Repositories[0].IsHeld -and $snap.Repositories[0].QueueHold -and $snap.Repositories[0].RegistryHold) 'Expected beta first (rank 10) with both holds'
        Assert-That ($snap.Repositories[1].Key -eq 'alpha' -and $snap.Repositories[1].QueuedRows -eq 2 -and $snap.Repositories[1].RunnableRows -eq 1) "Unexpected alpha counts: queued=$($snap.Repositories[1].QueuedRows), runnable=$($snap.Repositories[1].RunnableRows)"
        Assert-That ($snap.Queue.Present -and $snap.Queue.Rows.Count -eq 3 -and $snap.Queue.Held.Count -eq 1) "Unexpected queue counts: rows=$($snap.Queue.Rows.Count), held=$($snap.Queue.Held.Count)"
        Assert-That ($snap.Workers.Count -eq 1 -and $snap.Workers[0].Slot -eq 1 -and $snap.Workers[0].Target -eq 'alpha:ALP-0001' -and $snap.Workers[0].Alive) 'Expected live worker slot 1 on alpha:ALP-0001'
        Assert-That ($snap.RecentPasses.Count -eq 2 -and $snap.RecentPasses[0].Id -eq 'ALP-0002' -and $snap.RecentPasses[1].Id -eq 'ALP-0001') 'Expected 2 passes across runs-*.jsonl and runs.jsonl'
        Assert-That ($snap.Providers.Count -eq 2 -and $snap.Providers[0].Agent -eq 'codex' -and $snap.Providers[0].Held -and $snap.Providers[0].Ceiling -eq 80) 'Expected held codex provider with ceiling 80'
        Assert-That ($snap.Providers[1].Agent -eq 'claude' -and $snap.Providers[1].MaxParallel -eq 3) 'Expected claude provider overlay maxParallel=3'
        Assert-That ($snap.StopState.Paused -and $snap.StopState.GlobalStopPresent -and $snap.StopState.GlobalStopLevel -eq 'drain' -and $snap.StopState.TargetStops.Count -eq 2) 'Unexpected STOP/PAUSE parsed state'

        # 8b. repos.json takes precedence over registry.json
        $pfRoot2 = Join-Path $scratch 'portfolio-repos-win'
        $null = [IO.Directory]::CreateDirectory($pfRoot2)
        [IO.File]::WriteAllText((Join-Path $pfRoot2 'registry.json'), '{"repos":[{"key":"legacy","path":"P:\\legacy","enabled":true}]}')
        [IO.File]::WriteAllText((Join-Path $pfRoot2 'repos.json'), '{"repos":[{"key":"primary","path":"P:\\primary","enabled":true}]}')
        $svc2 = [PQShell.Modern.Data.FilePortfolioDataService]::new($pfRoot2, 'X:\fake\pq.ps1', 'X:\fake\spec-draft.ps1', $null, $runner)
        $repos2 = $svc2.GetRepositoriesAsync().GetAwaiter().GetResult()
        Assert-That ($repos2.Count -eq 1 -and $repos2[0].Key -eq 'primary') 'repos.json must take precedence over registry.json'

        # 8c. Steering CLI delegation + DraftSpec temp file cleanup + StripAnsi / BuildEncodedCommand
        $null = $svc.PauseAsync().GetAwaiter().GetResult()
        $null = $svc.ResumeAsync().GetAwaiter().GetResult()
        $null = $svc.StopAsync('drain', 'repo', 'alpha').GetAwaiter().GetResult()
        $null = $svc.HoldRepositoryAsync('alpha', $true).GetAwaiter().GetResult()
        $null = $svc.HoldRepositoryAsync('alpha', $false).GetAwaiter().GetResult()
        $null = $svc.PinTicketAsync('alpha', 'ALP-0001', $true).GetAwaiter().GetResult()
        $null = $svc.PinTicketAsync('alpha', 'ALP-0001', $false).GetAwaiter().GetResult()
        $draftReq = [PQShell.Modern.Data.DraftSpecRequest]::new()
        $draftReq.ProjectKey = 'alpha'
        $draftReq.Slug = 'sample-slug'
        $draftReq.TextContent = 'Draft body text'
        $draftReq.Complexity = '30'
        $draftReq.Pin = $true
        $draftReq.AllowClosedDuplicate = $true
        $draftReq.Attachments = [string[]]@('a.txt', 'b.txt')
        $null = $svc.DraftSpecAsync($draftReq).GetAwaiter().GetResult()

        Assert-That ($capturedCalls.Contains('pq.ps1|pause')) 'Missing pq.ps1 pause delegation'
        Assert-That ($capturedCalls.Contains('pq.ps1|resume')) 'Missing pq.ps1 resume delegation'
        Assert-That ($capturedCalls.Contains('pq.ps1|stop -Level drain -Repo alpha')) 'Missing pq.ps1 stop delegation'
        Assert-That ($capturedCalls.Contains('pq.ps1|hold alpha')) 'Missing pq.ps1 hold delegation'
        Assert-That ($capturedCalls.Contains('pq.ps1|release alpha')) 'Missing pq.ps1 release delegation'
        Assert-That ($capturedCalls.Contains('pq.ps1|pin alpha:ALP-0001')) 'Missing pq.ps1 pin delegation'
        Assert-That ($capturedCalls.Contains('pq.ps1|unpin alpha:ALP-0001')) 'Missing pq.ps1 unpin delegation'
        $draftCall = $capturedCalls | Where-Object { $_ -like 'spec-draft.ps1|*' } | Select-Object -First 1
        Assert-That ($null -ne $draftCall -and $draftCall -match '-Project alpha' -and $draftCall -match '-Slug sample-slug' -and $draftCall -match '-Complexity 30' -and $draftCall -match '-Pin' -and $draftCall -match '-AllowClosedDuplicate' -and $draftCall -match '-Attach a\.txt;b\.txt') `
            "Unexpected spec-draft.ps1 call: $draftCall"

        $tmpMatch = [regex]::Match($draftCall, '-TextFile (\S+)')
        Assert-That ($tmpMatch.Success -and -not (Test-Path -LiteralPath $tmpMatch.Groups[1].Value)) 'DraftSpecAsync must clean up its temp payload file'

        $cleaned = [PQShell.Modern.Data.FilePortfolioDataService]::StripAnsi("`e[32mPASS`e[0m ok")
        Assert-That ($cleaned -eq 'PASS ok') "StripAnsi failed: '$cleaned'"
        $encoded = [PQShell.Modern.Data.FilePortfolioDataService]::BuildEncodedCommand('X:\pq.ps1', [string[]]@('stop', '-Level', 'drain'))
        $decoded = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($encoded))
        Assert-That ($decoded -match 'PlainText' -and $decoded -match "'X:\\pq\.ps1' 'stop' -Level 'drain'") "BuildEncodedCommand mismatch: $decoded"
    }

    Run-Case '9. PqTableStateController persistence round-trip and PqDataTableHost Sza.UiKit wiring' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $tblRoot = Join-Path $scratch 'table-state'
        $null = [IO.Directory]::CreateDirectory($tblRoot)

        $makeCols = {
            $c1 = [PQShell.Modern.Tables.PqTableColumnMeta]::new()
            $c1.Id = 'key'; $c1.Header = 'Project'; $c1.Required = $true; $c1.MinWidth = 80; $c1.MaxWidth = 240; $c1.DefaultWidth = 140
            $c2 = [PQShell.Modern.Tables.PqTableColumnMeta]::new()
            $c2.Id = 'state'; $c2.Header = 'State'; $c2.MinWidth = 60; $c2.MaxWidth = 200; $c2.DefaultWidth = 100
            $c3 = [PQShell.Modern.Tables.PqTableColumnMeta]::new()
            $c3.Id = 'notes'; $c3.Header = 'Notes'; $c3.MinWidth = 80; $c3.MaxWidth = 300; $c3.DefaultWidth = 150; $c3.Sortable = $false
            return [PQShell.Modern.Tables.PqTableColumnMeta[]]@($c1, $c2, $c3)
        }

        $ctrl1 = [PQShell.Modern.Tables.PqTableStateController]::CreateForStore('pqshell-main', 'projects', ([PQShell.Modern.Tables.PqTableColumnMeta[]](& $makeCols)), $tblRoot, 'key', $false)
        $ctrl1.SetColumnWidth('key', 999)      # clamps to 240
        $ctrl1.SetColumnWidth('state', 10)     # clamps to 60
        Assert-That ($ctrl1.GetColumnWidth('key') -eq 240) "Expected key clamped to 240, got $($ctrl1.GetColumnWidth('key'))"
        Assert-That ($ctrl1.GetColumnWidth('state') -eq 60) "Expected state clamped to 60, got $($ctrl1.GetColumnWidth('state'))"
        Assert-That ($ctrl1.ReorderColumn('notes', 0)) 'Expected ReorderColumn(notes, 0) to return true'
        Assert-That ($ctrl1.SetColumnVisibility('state', $false)) 'Expected hiding optional column state to succeed'
        Assert-That (-not $ctrl1.SetColumnVisibility('key', $false)) 'Must refuse hiding Required column key'
        Assert-That ($ctrl1.ToggleSort('key')) 'Expected ToggleSort(key) to flip to descending'
        Assert-That (-not $ctrl1.ToggleSort('notes')) 'Must refuse sorting non-sortable column notes'

        # Simulate restart: reload from modern-ui-state.json in a brand-new controller instance
        $stateJsonPath = Join-Path $tblRoot 'modern-ui-state.json'
        Assert-That (Test-Path -LiteralPath $stateJsonPath -PathType Leaf) 'Expected modern-ui-state.json to be written'
        $ctrl2 = [PQShell.Modern.Tables.PqTableStateController]::CreateForStore('pqshell-main', 'projects', ([PQShell.Modern.Tables.PqTableColumnMeta[]](& $makeCols)), $tblRoot, 'key', $false)
        Assert-That (($ctrl2.ColumnOrder -join ',') -eq 'notes,key,state') "Expected reordered notes,key,state after reload, got $($ctrl2.ColumnOrder -join ',')"
        Assert-That ($ctrl2.GetColumnWidth('key') -eq 240 -and $ctrl2.GetColumnWidth('state') -eq 60) 'Expected persisted widths after reload'
        Assert-That (-not $ctrl2.IsColumnVisible('state') -and ($ctrl2.HiddenColumns -contains 'state')) 'Expected state column hidden after reload'
        Assert-That ($ctrl2.SortColumn -eq 'key' -and $ctrl2.SortDescending) 'Expected descending sort on key after reload'

        $chooser = $ctrl2.GetColumnChooserItems()
        Assert-That ($chooser.Count -eq 3 -and $chooser[0].ColumnId -eq 'notes' -and $chooser[1].IsRequired -and -not $chooser[2].IsVisible) 'Unexpected chooser items'

        # Verify last-remaining-visible-column guard when no column is Required
        $opt1 = [PQShell.Modern.Tables.PqTableColumnMeta]::new(); $opt1.Id = 'a'; $opt1.Header = 'A'
        $opt2 = [PQShell.Modern.Tables.PqTableColumnMeta]::new(); $opt2.Id = 'b'; $opt2.Header = 'B'
        $ctrlOpt = [PQShell.Modern.Tables.PqTableStateController]::CreateForStore('pqshell-main', 'opt', [PQShell.Modern.Tables.PqTableColumnMeta[]]@($opt1, $opt2), $tblRoot)
        Assert-That ($ctrlOpt.SetColumnVisibility('a', $false)) 'Should hide first optional column'
        Assert-That (-not $ctrlOpt.SetColumnVisibility('b', $false)) 'Must refuse hiding the last remaining visible column'

        # Schema evolution: add new column 'extra' and drop old column 'notes'
        $c1e = [PQShell.Modern.Tables.PqTableColumnMeta]::new(); $c1e.Id = 'key'; $c1e.Header = 'Project'; $c1e.Required = $true; $c1e.MaxWidth = 240
        $c2e = [PQShell.Modern.Tables.PqTableColumnMeta]::new(); $c2e.Id = 'state'; $c2e.Header = 'State'
        $c4e = [PQShell.Modern.Tables.PqTableColumnMeta]::new(); $c4e.Id = 'extra'; $c4e.Header = 'Extra'; $c4e.DefaultVisible = $true
        $ctrl3 = [PQShell.Modern.Tables.PqTableStateController]::CreateForStore('pqshell-main', 'projects', [PQShell.Modern.Tables.PqTableColumnMeta[]]@($c1e, $c2e, $c4e), $tblRoot, 'key', $false)
        Assert-That (($ctrl3.ColumnOrder -join ',') -eq 'key,state,extra') "Expected stale 'notes' dropped and 'extra' appended, got $($ctrl3.ColumnOrder -join ',')"
        Assert-That ($ctrl3.GetColumnWidth('key') -eq 240 -and -not $ctrl3.IsColumnVisible('state') -and $ctrl3.IsColumnVisible('extra')) 'Schema evolution should preserve saved width/hidden and default-show new column'

        $ctrl3.ResetToDefaults()
        Assert-That ($ctrl3.IsColumnVisible('state') -and $ctrl3.SortColumn -eq 'key' -and -not $ctrl3.SortDescending) 'ResetToDefaults must restore defaults'

        $tableHostPath = Join-Path $modernUiRoot 'PqDataTableHost.cs'
        Assert-That (Test-Path -LiteralPath $tableHostPath -PathType Leaf) 'Missing Ui/PqDataTableHost.cs'
        $thText = [IO.File]::ReadAllText($tableHostPath)
        foreach ($token in @('ColumnSizing.User', 'BuildListSpec(', 'BuildListPage(', 'CreateKitList(', 'BuildColumnChooserCommand(', 'AutomationProperties.SetName(', 'AutomationProperties.SetAutomationId(', 'PreviewKeyDown', 'LoadListState(', 'SaveListState(')) {
            Assert-That ($thText.Contains($token)) "PqDataTableHost.cs missing '$token'"
        }
    }

    Run-Case '10. Rich surface contracts, Sza.UiKit token compliance (zero hex), metrics, and WPF host wiring' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        # Verify every semantic role in RichSurfaceThemeTokenMap exists in Sza.UiKit uikit-tokens.json across all 3 themes
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($nupkgPath)
        try {
            $tokEntry = $zip.GetEntry('content/uikit-tokens.json')
            Assert-That ($null -ne $tokEntry) 'Sza.UiKit nupkg missing content/uikit-tokens.json'
            $sr = [IO.StreamReader]::new($tokEntry.Open())
            $tokensObj = $sr.ReadToEnd() | ConvertFrom-Json
            $sr.Dispose()
        }
        finally {
            $zip.Dispose()
        }

        $tokenMap = [PQShell.Modern.Surfaces.RichSurfaceThemeTokenMap]::CreateDefault($false, $false, 'Compact')
        $roleErrors = $tokenMap.ValidateRoleNames()
        Assert-That ($roleErrors.Count -eq 0) "RichSurfaceThemeTokenMap validation errors: $($roleErrors -join '; ')"

        $allRoles = $tokenMap.AllRoleValues()
        foreach ($themeName in @('light', 'dark', 'contrast')) {
            $themeRoles = $tokensObj.themes.$themeName.roles.PSObject.Properties.Name
            foreach ($kv in $allRoles.GetEnumerator()) {
                Assert-That ($kv.Value -notmatch '#[0-9A-Fa-f]{3,8}') "Token $($kv.Key) contains raw hex literal '$($kv.Value)'"
                Assert-That ($themeRoles -contains $kv.Value) "Role '$($kv.Value)' ($($kv.Key)) missing from uikit-tokens.json theme '$themeName'"
            }
        }

        # Verify Compact vs Comfortable metrics and TextScaleFactor scaling
        $compact = [PQShell.Modern.Surfaces.RichSurfaceMetricsSnapshot]::Compact(1.0)
        $comfy = [PQShell.Modern.Surfaces.RichSurfaceMetricsSnapshot]::Comfortable(1.0)
        $scaled = [PQShell.Modern.Surfaces.RichSurfaceMetricsSnapshot]::Compact(1.5)
        Assert-That ($compact.RowHeight -lt $comfy.RowHeight -and $compact.Gap -lt $comfy.Gap) 'Comfortable metrics must be roomier than Compact'
        Assert-That ($scaled.TextSize -gt $compact.TextSize -and $scaled.LineHeight -gt $compact.LineHeight) 'TextScaleFactor 1.5 must scale typography and line height'

        # Verify pure-.NET surface files stay free of WPF references and raw hex strings
        $surfacesDir = Join-Path $modernRoot 'Surfaces'
        $surfaceCs = @(Get-ChildItem -LiteralPath $surfacesDir -Filter '*.cs' -File)
        Assert-That ($surfaceCs.Count -eq 6) "Expected 6 pure-.NET files under modern/Surfaces/, found $($surfaceCs.Count)"
        foreach ($sf in $surfaceCs) {
            $raw = [IO.File]::ReadAllText($sf.FullName)
            Assert-That ($raw -notmatch 'using\s+(?:System\.Windows|Sza\.UiKit)\b') "Pure-.NET file $($sf.Name) must not import WPF/Sza.UiKit"
            Assert-That ($raw -notmatch '"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"') "Raw hex color string forbidden in $($sf.Name)"
        }

        # Verify all 5 surface controllers implement IRichSurfaceHost with accessible metadata
        $controllers = @(
            [PQShell.Modern.Surfaces.MarkdownSurfaceController]::new(),
            [PQShell.Modern.Surfaces.CodeDiffSurfaceController]::new(),
            [PQShell.Modern.Surfaces.TelemetryChartSurfaceController]::new(),
            [PQShell.Modern.Surfaces.ImagePreviewSurfaceController]::new(),
            [PQShell.Modern.Surfaces.TerminalSurfaceController]::new()
        )
        foreach ($ctrl in $controllers) {
            Assert-That ($ctrl -is [PQShell.Modern.Surfaces.IRichSurfaceHost]) "$($ctrl.GetType().Name) must implement IRichSurfaceHost"
            Assert-That (-not [string]::IsNullOrWhiteSpace($ctrl.Accessibility.AccessibleName)) "$($ctrl.GetType().Name) missing AccessibleName"
            Assert-That (-not [string]::IsNullOrWhiteSpace($ctrl.Accessibility.AutomationId)) "$($ctrl.GetType().Name) missing AutomationId"
            Assert-That (-not [string]::IsNullOrWhiteSpace($ctrl.Accessibility.HelpTopicKey)) "$($ctrl.GetType().Name) missing HelpTopicKey"
            Assert-That (-not [string]::IsNullOrWhiteSpace($ctrl.GetAccessibleSummary())) "$($ctrl.GetType().Name) missing GetAccessibleSummary()"
        }

        # Verify all 6 WPF rich surface host files wire theme/metrics/accessibility/disposal cleanly
        $chromeText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'RichSurfaceChrome.cs'))
        foreach ($tok in @('ThemeResources.Build(', 'ThemeResources.Key(', 'MetricResources.Build(', 'host.ThemeChanged +=', 'host.ScaleChanged +=', 'host.ThemeChanged -=', 'host.ScaleChanged -=', 'AutomationProperties.SetName(', 'AutomationProperties.SetAutomationId(', 'FrameworkElementAutomationPeer')) {
            Assert-That ($chromeText.Contains($tok)) "RichSurfaceChrome.cs missing '$tok'"
        }
        foreach ($hostFile in @('MarkdownViewerHost.cs', 'CodeDiffViewerHost.cs', 'TelemetryChartHost.cs', 'ImagePreviewHost.cs', 'TerminalSurfaceHost.cs')) {
            $ht = [IO.File]::ReadAllText((Join-Path $modernUiRoot $hostFile))
            Assert-That ($ht.Contains('IRichSurfaceHost') -or $ht.Contains('ITerminalSurfaceHost')) "$hostFile must implement IRichSurfaceHost/ITerminalSurfaceHost"
            Assert-That ($ht.Contains('BuildPage()') -and $ht.Contains('Dispose()')) "$hostFile must expose BuildPage() and Dispose()"
            Assert-That ($ht.Contains('RichSurfacePaletteResolver')) "$hostFile must resolve theme/metrics through RichSurfacePaletteResolver"
        }

        # Verify new action glyphs exist and PqModuleRegistry wires CodeChanges & TerminalDeck
        $glyphText = [IO.File]::ReadAllText($glyphsPath)
        foreach ($g in @('action.zoom-in', 'action.zoom-out', 'action.fit', 'action.view-split', 'action.chart', 'action.prev', 'action.next', 'action.stop')) {
            Assert-That ($glyphText -match "\[`"$([regex]::Escape($g))`"\]") "Missing surface glyph '$g' in PqKitGlyphs.cs"
        }
        $regText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'))
        Assert-That ($regText.Contains('new TerminalSurfaceHost(') -and $regText.Contains('new CodeDiffViewerHost(')) 'PqModuleRegistry must wire TerminalSurfaceHost and CodeDiffViewerHost defaults'
    }

    Run-Case '11. MarkdownSurfaceController and CodeDiffSurfaceController live behavior' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        # Markdown viewer: headings, table, lists/tasks, code block, links, scroll, search
        $md = @'
# Spec Title

Intro with **bold**, *italic*, `code`, and [Docs](https://example.com/docs).

| ColA | ColB |
| :--- | ---: |
| alpha | 10 |
| beta | 20 |

- [x] Done task
- [ ] Open task
1. Ordered item

```powershell
Write-Host "hello"
```
'@
        $mdCtrl = [PQShell.Modern.Surfaces.MarkdownSurfaceController]::new()
        $mdCtrl.LoadMarkdown($md)
        Assert-That ($mdCtrl.Document.HeadingCount -eq 1) "Expected 1 heading, got $($mdCtrl.Document.HeadingCount)"
        Assert-That ($mdCtrl.Document.TableCount -eq 1 -and $mdCtrl.Document.Blocks[$mdCtrl.Document.Blocks.Count - 1].Kind -eq [PQShell.Modern.Surfaces.MarkdownBlockKind]::CodeBlock) 'Expected GFM table and fenced code block'
        Assert-That ($mdCtrl.Document.CodeBlockCount -eq 1) "Expected 1 code block, got $($mdCtrl.Document.CodeBlockCount)"
        Assert-That ($mdCtrl.Links.Count -eq 1 -and $mdCtrl.Links[0].Target -eq 'https://example.com/docs') 'Expected parsed Markdown link'
        Assert-That ($mdCtrl.Search('task') -eq 2) "Expected 2 search hits for 'task', got $($mdCtrl.Search('task'))"
        $m1 = $mdCtrl.ActiveMatchIndex
        $null = $mdCtrl.NextMatch()
        Assert-That ($mdCtrl.ActiveMatchIndex -eq 1 -and $m1 -eq 0) 'NextMatch must advance match index'
        $null = $mdCtrl.PreviousMatch()
        Assert-That ($mdCtrl.ActiveMatchIndex -eq 0) 'PreviousMatch must step back'
        $mdCtrl.SetMaxScrollLines(15)
        $mdCtrl.PageDown(10)
        Assert-That ($mdCtrl.ScrollOffsetLines -eq 10) "Expected scroll offset 10, got $($mdCtrl.ScrollOffsetLines)"
        $mdCtrl.ScrollToTop()
        Assert-That ($mdCtrl.ScrollOffsetLines -eq 0) 'ScrollToTop must reset scroll offset'

        $activated = [ref]$null
        $mdCtrl.add_LinkActivated({ param($s, $e) $activated.Value = $e.Link.Target })
        $null = $mdCtrl.FocusNextLink()
        Assert-That ($mdCtrl.ActivateFocusedLink() -and $activated.Value -eq 'https://example.com/docs') 'Activating focused link must raise LinkActivated'

        # Code diff viewer: unified diff + BuildFromTexts, non-color markers, syntax tokens, navigation
        $diffCtrl = [PQShell.Modern.Surfaces.CodeDiffSurfaceController]::new()
        $diffCtrl.LoadTexts("public class Demo {`n  int x = 1;`n}", "public class Demo {`n  int x = 2;`n  // note`n}", 'a.cs', 'b.cs', 'cs')
        Assert-That ($diffCtrl.AddedCount -eq 2 -and $diffCtrl.RemovedCount -eq 1) "Expected +2/-1 diff counts, got +$($diffCtrl.AddedCount)/-$($diffCtrl.RemovedCount)"
        Assert-That ($diffCtrl.Hunks.Count -eq 1 -and $diffCtrl.SideBySideRows.Count -ge 4) 'Expected 1 hunk and aligned side-by-side rows'
        Assert-That (($diffCtrl.UnifiedLines | Where-Object { $_.Kind -eq [PQShell.Modern.Surfaces.DiffLineKind]::Added } | Select-Object -First 1).Marker -eq '+') 'Added line must carry non-color + marker'
        Assert-That (($diffCtrl.UnifiedLines | Where-Object { $_.Kind -eq [PQShell.Modern.Surfaces.DiffLineKind]::Removed } | Select-Object -First 1).Marker -eq '-') 'Removed line must carry non-color - marker'
        Assert-That (($diffCtrl.UnifiedLines | Where-Object { $_.Kind -eq [PQShell.Modern.Surfaces.DiffLineKind]::HunkHeader } | Select-Object -First 1).Marker -eq '@') 'Hunk header must carry non-color @ marker'

        # Every emitted syntax token ink role must be a valid Sza.UiKit role
        foreach ($dl in $diffCtrl.UnifiedLines) {
            Assert-That ([PQShell.Modern.Surfaces.RichSurfaceThemeTokenMap]::KnownUiKitRoles.Contains($dl.BackgroundRole)) "Invalid diff background role '$($dl.BackgroundRole)'"
            Assert-That ([PQShell.Modern.Surfaces.RichSurfaceThemeTokenMap]::KnownUiKitRoles.Contains($dl.MarkerInkRole)) "Invalid diff marker role '$($dl.MarkerInkRole)'"
            foreach ($tk in $dl.Tokens) {
                Assert-That ([PQShell.Modern.Surfaces.RichSurfaceThemeTokenMap]::KnownUiKitRoles.Contains($tk.InkRole)) "Invalid syntax token role '$($tk.InkRole)'"
            }
        }
        Assert-That ($diffCtrl.ToggleViewMode() -eq [PQShell.Modern.Surfaces.DiffViewMode]::SideBySide) 'ToggleViewMode must switch to SideBySide'
        Assert-That ($diffCtrl.Search('note') -eq 1 -and $null -ne $diffCtrl.NextHunk()) 'Search and hunk navigation must work'
    }

    Run-Case '12. TelemetryChart, ImagePreview, and ITerminalSurfaceHost live behavior' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        # Telemetry chart: Line/Bar layout, non-color markers & dashes, edge cases, keyboard nav
        $chartCtrl = [PQShell.Modern.Surfaces.TelemetryChartSurfaceController]::new()
        $emptyLayout = $chartCtrl.ComputeLayout(400, 200)
        Assert-That ($emptyLayout.Points.Count -eq 0 -and $emptyLayout.Bars.Count -eq 0) 'Empty chart must produce zero points/bars safely'

        $p1 = [PQShell.Modern.Surfaces.TelemetryDataPoint]::new('t1', 10)
        $p2 = [PQShell.Modern.Surfaces.TelemetryDataPoint]::new('t2', 10) # flat range check
        $p3 = [PQShell.Modern.Surfaces.TelemetryDataPoint]::new('t3', -5)
        $s1 = [PQShell.Modern.Surfaces.TelemetrySeries]::new('Pass sec', [PQShell.Modern.Surfaces.TelemetryDataPoint[]]@($p1, $p2), 0)
        $s2 = [PQShell.Modern.Surfaces.TelemetrySeries]::new('Delta', [PQShell.Modern.Surfaces.TelemetryDataPoint[]]@($p1, $p3), 1)
        Assert-That ($s1.Marker -ne $s2.Marker -and $s1.StrokeStyle -ne $s2.StrokeStyle) 'Series must use distinct non-color markers and stroke styles'
        $chartCtrl.SetSeries([PQShell.Modern.Surfaces.TelemetrySeries[]]@($s1, $s2))
        $lineLayout = $chartCtrl.ComputeLayout(500, 240)
        Assert-That ($lineLayout.Points.Count -eq 4 -and $lineLayout.YTicks.Count -eq 5) 'Expected 4 plotted line points and 5 Y ticks'
        $null = $chartCtrl.ToggleChartKind()
        $barLayout = $chartCtrl.ComputeLayout(500, 240)
        Assert-That ($barLayout.Bars.Count -eq 4 -and $barLayout.MinValue -le -5) 'Expected 4 bars including negative value domain'
        $chartCtrl.MoveNextPoint()
        $chartCtrl.MoveNextSeries()
        Assert-That ($chartCtrl.FocusedSeriesIndex -eq 1 -and $chartCtrl.FocusedPointIndex -eq 1) 'Keyboard point/series navigation must update focus indices'
        Assert-That ($chartCtrl.GetFocusedPointAnnouncement() -match 'Delta' -and $chartCtrl.GetFocusedPointAnnouncement() -match '-5') 'Accessible point announcement missing series/value'

        # Image preview: PNG IHDR+pHYs and BMP header metadata + Fit/100%/Zoom/Pan clamping
        $pngBytes = [byte[]]@(
            0x89,0x50,0x4E,0x47,0x0D,0x0A,0x1A,0x0A,
            0x00,0x00,0x00,0x0D, 0x49,0x48,0x44,0x52,
            0x00,0x00,0x03,0x20, 0x00,0x00,0x02,0x58, 0x08,0x06,0x00,0x00,0x00, 0x00,0x00,0x00,0x00,
            0x00,0x00,0x00,0x09, 0x70,0x48,0x59,0x73,
            0x00,0x00,0x0E,0xC3, 0x00,0x00,0x0E,0xC3, 0x01, 0x00,0x00,0x00,0x00
        )
        $pngMeta = [PQShell.Modern.Surfaces.ImageMetadataReader]::ReadFromBytes($pngBytes, 'shot.png')
        Assert-That ($pngMeta.Format -eq 'PNG' -and $pngMeta.PixelWidth -eq 800 -and $pngMeta.PixelHeight -eq 600 -and [Math]::Round($pngMeta.DpiX) -eq 96) "PNG metadata parse failed: $($pngMeta.FormatSummary())"

        $bmpBytes = New-Object byte[] 46
        $bmpBytes[0] = [byte][char]'B'; $bmpBytes[1] = [byte][char]'M'
        [BitConverter]::GetBytes([int]320).CopyTo($bmpBytes, 18)
        [BitConverter]::GetBytes([int]240).CopyTo($bmpBytes, 22)
        $bmpMeta = [PQShell.Modern.Surfaces.ImageMetadataReader]::ReadFromBytes($bmpBytes, 'sample.bmp')
        Assert-That ($bmpMeta.Format -eq 'BMP' -and $bmpMeta.PixelWidth -eq 320 -and $bmpMeta.PixelHeight -eq 240) "BMP metadata parse failed: $($bmpMeta.FormatSummary())"

        $imgCtrl = [PQShell.Modern.Surfaces.ImagePreviewSurfaceController]::new()
        $imgCtrl.SetMetadata($pngMeta)
        $fitRect = $imgCtrl.ComputeViewport(400, 300)
        Assert-That ([Math]::Abs($fitRect.EffectiveZoom - 0.5) -lt 0.001) "Expected fit zoom 0.5, got $($fitRect.EffectiveZoom)"
        $imgCtrl.SetZoom(99.0)
        Assert-That ($imgCtrl.ZoomFactor -eq [PQShell.Modern.Surfaces.ImagePreviewSurfaceController]::MaxZoom) 'Zoom must clamp to MaxZoom'
        $imgCtrl.PanBy(99999, 99999)
        $null = $imgCtrl.ComputeViewport(400, 300)
        Assert-That ($imgCtrl.PanX -lt 99999 -and $imgCtrl.PanY -lt 99999) 'Pan must clamp inside image bounds'
        Assert-That ($imgCtrl.HandleKeyCommand('reset') -and $imgCtrl.ZoomMode -eq [PQShell.Modern.Surfaces.ImageZoomMode]::Fit) 'Reset key command must return to Fit mode'

        # Terminal surface host contract (ITerminalSurfaceHost)
        $termCtrl = [PQShell.Modern.Surfaces.TerminalSurfaceController]::new()
        Assert-That ($termCtrl -is [PQShell.Modern.Surfaces.ITerminalSurfaceHost]) 'TerminalSurfaceController must implement ITerminalSurfaceHost'
        Assert-That ($termCtrl.MaxScrollbackLines -eq 10000) 'Default MaxScrollbackLines must be 10000'
        $attachedId = [ref]''
        $sentInput = [ref]''
        $sentSig = [ref]''
        $resizedTo = [ref]''
        $termCtrl.add_SessionAttached({ param($s, $e) $attachedId.Value = $e.SessionId })
        $termCtrl.add_InputSubmitted({ param($s, $e) $sentInput.Value = $e.Text })
        $termCtrl.add_ControlSignalRequested({ param($s, $e) $sentSig.Value = $e.SignalName })
        $termCtrl.add_ViewportResized({ param($s, $e) $resizedTo.Value = "$($e.Columns)x$($e.Rows)" })
        $termCtrl.AttachSession('sess-1', 'Agent Console')
        $termCtrl.AppendOutput("`e[31merror line`e[0m", [PQShell.Modern.Surfaces.TerminalSurfaceTone]::Danger)
        Assert-That ($attachedId.Value -eq 'sess-1' -and $termCtrl.LineCount -eq 1) 'AttachSession/AppendOutput failed'
        Assert-That ($termCtrl.VisibleLines[0].Text -eq 'error line' -and $termCtrl.VisibleLines[0].ToneBadge -eq '[ERR]' -and $termCtrl.VisibleLines[0].PaletteRole -eq 'DangerInk') 'ANSI strip or non-color tone badge mismatch'
        $termCtrl.MaxScrollbackLines = 100
        $bulk = 1..150 | ForEach-Object { "line $_" }
        $termCtrl.AppendLines([string[]]$bulk, [PQShell.Modern.Surfaces.TerminalSurfaceTone]::Neutral)
        Assert-That ($termCtrl.LineCount -eq 100) "Scrollback must trim to 100 lines, got $($termCtrl.LineCount)"
        Assert-That ($termCtrl.Search('line 12') -ge 1 -and $null -ne $termCtrl.NextSearchMatch() -and $null -ne $termCtrl.PreviousSearchMatch()) 'Terminal search cycling failed'
        $termCtrl.SendInput('dir', $true)
        $termCtrl.SendControlSignal('SIGINT')
        $termCtrl.Resize(140, 40)
        Assert-That ($sentInput.Value -eq 'dir' -and $sentSig.Value -eq 'SIGINT' -and $resizedTo.Value -eq '140x40') 'Terminal input/signal/resize events failed'
        $termCtrl.DetachSession()
        Assert-That ($null -eq $termCtrl.AttachedSessionId) 'DetachSession must clear AttachedSessionId'

        $termHostText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'TerminalSurfaceHost.cs'))
        Assert-That ($termHostText -match 'class\s+TerminalSurfaceHost\s*:\s*ITerminalSurfaceHost') 'Ui/TerminalSurfaceHost.cs must implement ITerminalSurfaceHost'
    }

    Run-Case '13. FilePortfolioDataService releases, dry-run, # pin/hold queue, and steering extensions' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $pfRoot = Join-Path $scratch 'portfolio-dash'
        $null = [IO.Directory]::CreateDirectory($pfRoot)
        [IO.File]::WriteAllText((Join-Path $pfRoot 'registry.json'), '{"queueOrder":"rank","repos":[{"key":"alpha","path":"P:\\alpha","enabled":true,"rank":10},{"key":"beta","path":"P:\\beta","enabled":true,"rank":20}]}')
        $queueText = @'
10
alpha:ALP-0001  26-12-25 10:00  Approved  # pin
alpha:ALP-0002  26-12-25 10:05  Draft
hold
beta:BET-0001   26-12-25 10:10  Approved
'@
        [IO.File]::WriteAllText((Join-Path $pfRoot 'PORTFOLIO_QUEUE.md'), $queueText)

        $calls = New-Object 'System.Collections.Generic.List[string]'
        $relJson = @'
{
  "repos": [
    {
      "key": "alpha", "path": "P:\\alpha", "dir": "docs/releases", "hasLedger": true,
      "lastBuild": { "version": "26.12.25.1000", "kind": "release", "builtAt": "2026-12-25T10:00:00Z" },
      "builds": [{ "package": "app", "flavor": "prod", "kind": "release", "version": "26.12.25.1000", "builtAt": "2026-12-25T10:00:00Z" }],
      "unpublished": [{ "package": "app", "flavor": "prod", "version": "26.12.25.1100", "builtAt": "2026-12-25T11:00:00Z" }],
      "warnings": ["stale tag"],
      "channels": [
        { "key": "gh", "package": "app", "kind": "github", "status": "live", "live": { "version": "1.2.3", "at": "2026-12-20T00:00:00Z" }, "inFlight": [] },
        { "key": "ms", "package": "app", "kind": "msstore", "status": "submitted", "live": { "version": "1.2.2", "at": "2026-12-10T00:00:00Z" }, "inFlight": [{ "version": "1.2.3", "state": "review" }] },
        { "key": "play-a", "package": "app", "kind": "play", "status": "blocked", "live": null, "inFlight": [] },
        { "key": "forum", "package": "app", "kind": "url", "status": "withdrawn", "live": { "version": "1.0.0", "at": "2026-11-01T00:00:00Z" }, "inFlight": [] }
      ]
    },
    { "key": "beta", "path": "P:\\beta", "dir": "docs/releases", "hasLedger": false, "channels": [] }
  ]
}
'@
        $dryJson = '{"order":"rank","rows":[{"n":1,"repo":"alpha","id":"ALP-0001","title":"First","status":"Approved","kind":"ticket","state":"planned","reason":"pin","frees":2},{"n":2,"repo":"beta","id":"BET-0001","title":"Held","status":"Approved","kind":"ticket","state":"held","reason":"hold","frees":0}]}'

        $runner = [System.Func[string, System.Collections.Generic.IReadOnlyList[string], System.Threading.CancellationToken, System.Threading.Tasks.Task[PQShell.Modern.Data.PortfolioCliResult]]]{
            param($scriptPath, $argsList, $ct)
            $joined = $argsList -join ' '
            $calls.Add($joined)
            $res = [PQShell.Modern.Data.PortfolioCliResult]::new()
            $res.ExitCode = 0
            if ($joined -like 'releases*') { $res.Output = $relJson }
            elseif ($joined -like 'dry-run*') { $res.Output = $dryJson }
            elseif ($joined -eq 'release alpha') { $res.Output = 'Released alpha' }
            elseif ($joined -eq 'release alpha:ALP-0002') { $res.Output = 'Released alpha:ALP-0002' }
            else { $res.Output = 'ok' }
            return [System.Threading.Tasks.Task]::FromResult($res)
        }

        $svc = [PQShell.Modern.Data.FilePortfolioDataService]::new($pfRoot, 'X:\fake\pq.ps1', 'X:\fake\spec-draft.ps1', $null, $runner)

        $q = $svc.GetQueueAsync().GetAwaiter().GetResult()
        Assert-That ($q.Rows.Count -eq 2 -and $q.Rows[0].IsPinned -and -not $q.Rows[0].IsHeld -and -not $q.Rows[1].IsPinned) 'Queue parser must detect # pin markers'
        Assert-That ($q.Held.Count -eq 1 -and $q.Held[0].IsHeld -and $q.Held[0].Target -eq 'beta:BET-0001') 'Queue parser must mark held rows with IsHeld=true'

        $relCached = $svc.GetReleasesAsync($false).GetAwaiter().GetResult()
        $relProbed = $svc.GetReleasesAsync($true).GetAwaiter().GetResult()
        Assert-That ($calls.Contains('releases -Json') -and $calls.Contains('releases -Probe -Json')) 'GetReleasesAsync must invoke cached and -Probe commands'
        Assert-That ($relCached.Ok -and -not $relCached.Probed -and $relProbed.Probed -and $relCached.Repos.Count -eq 2) 'Releases snapshot parse mismatch'
        $alphaRel = $relCached.Repos[0]
        Assert-That ($alphaRel.Channels['github'].Severity -eq 1 -and $alphaRel.Channels['github'].StatusBadge -eq '[LIVE]') 'Expected github [LIVE] severity 1'
        Assert-That ($alphaRel.Channels['msstore'].Severity -eq 2 -and $alphaRel.Channels['msstore'].StatusBadge -eq '[WAIT]') 'Expected msstore [WAIT] severity 2'
        Assert-That ($alphaRel.Channels['play'].Severity -eq 4 -and $alphaRel.Channels['play'].StatusBadge -eq '[ERR]') 'Expected play [ERR] severity 4'
        Assert-That ($alphaRel.Channels['other'].Severity -eq 3 -and $alphaRel.Channels['other'].StatusBadge -eq '[OFF]') 'Unknown channel kind must map to other with [OFF] severity 3'
        $summary = $relProbed.BuildProbeSummary()
        Assert-That ($summary -match 'Probed: 1/2' -and $summary -match '\[LIVE\] 1' -and $summary -match '\[WAIT\] 1' -and $summary -match '\[ERR\] 1 blocked' -and $summary -match '1 unpublished') "Unexpected probe summary: $summary"

        $dry = $svc.RunDryRunPreviewAsync().GetAwaiter().GetResult()
        Assert-That ($dry.Ok -and $dry.Order -eq 'rank' -and $dry.Rows.Count -eq 2 -and $dry.Rows[0].Pinned -and $dry.Rows[0].Frees -eq 2 -and $dry.Rows[1].Held -and $dry.Rows[1].Muted) 'Dry-run parse mismatch'

        $null = $svc.HoldTargetAsync('alpha', $false).GetAwaiter().GetResult()
        $null = $svc.HoldTargetAsync('alpha:ALP-0002', $false).GetAwaiter().GetResult()
        $null = $svc.ArrangeQueueAsync().GetAwaiter().GetResult()
        $null = $svc.RankProjectsAsync([string[]]@('beta', 'alpha')).GetAwaiter().GetResult()
        $null = $svc.RunTicketNowAsync('alpha:ALP-0001').GetAwaiter().GetResult()

        Assert-That ($calls.Contains('release alpha') -and $calls.Contains('sync')) 'Project release must auto-trigger pq sync'
        Assert-That (@($calls | Where-Object { $_ -eq 'sync' }).Count -eq 1) 'Ticket release must not trigger extra pq sync'
        Assert-That ($calls.Contains('arrange')) 'Missing pq arrange call'
        Assert-That ($calls.Contains('rank -Order beta,alpha')) 'Missing pq rank -Order call'
        Assert-That ($calls.Contains('start -Ticket alpha:ALP-0001')) 'Missing pq start -Ticket call'
    }

    Run-Case '14. Held WCAG AA contrast, non-color cues, stop grammar, steering, and coordinator' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        # Held WCAG AA >= 4.5:1 contrast check on PqThemePalette.cs literals
        $palText = [IO.File]::ReadAllText($palettePath)
        foreach ($pair in @(
            @('HeldLightFore', 'HeldLightBack'),
            @('HeldLightSelFore', 'HeldLightSelBack'),
            @('HeldDarkFore', 'HeldDarkBack'),
            @('HeldDarkSelFore', 'HeldDarkSelBack')
        )) {
            $fg = Parse-RgbLiteral $palText $pair[0]
            $bg = Parse-RgbLiteral $palText $pair[1]
            $cr = Get-ContrastRatio $fg $bg
            Assert-That ($cr -ge 4.5) ("Held contrast $($pair[0]) on $($pair[1]) is {0:N2}:1 (< 4.5:1)" -f $cr)
        }

        # Non-color cues for Projects, Queue, Releases, Workers, Passes, and Banner
        $heldRepo = [PQShell.Modern.Data.PortfolioRepoItem]::new(); $heldRepo.Key = 'beta'; $heldRepo.Enabled = $true; $heldRepo.QueueHold = $true; $heldRepo.PermissionMode = 'auto'
        $heldCue = [PQShell.Modern.Dashboard.PqDashboardFormatters]::FormatProjectStatus($heldRepo)
        Assert-That ($heldCue.Badge -eq '[HELD]' -and $heldCue.Text -match '\[HELD\]' -and $heldCue.GlyphId -eq 'status.locked') 'Held project cue missing non-color [HELD]/glyph'

        $pinRow = [PQShell.Modern.Data.PortfolioQueueRow]::new(); $pinRow.Repo = 'alpha'; $pinRow.Id = 'ALP-1'; $pinRow.IsPinned = $true
        $pinCue = [PQShell.Modern.Dashboard.PqDashboardFormatters]::FormatQueueRowState($pinRow, $null, $false)
        Assert-That ($pinCue.Badge -eq '[PIN]' -and $pinCue.GlyphId -eq 'action.pin') 'Pinned queue row cue mismatch'

        $readyRow = [PQShell.Modern.Data.PortfolioQueueRow]::new(); $readyRow.Repo = 'alpha'; $readyRow.Id = 'ALP-2'; $readyRow.Status = 'Approved'
        $readyCue = [PQShell.Modern.Dashboard.PqDashboardFormatters]::FormatQueueRowState($readyRow, $null, $false)
        Assert-That ($readyCue.Badge -eq '[NEXT]') 'Runnable queue row cue mismatch'

        $stopState = [PQShell.Modern.Data.PortfolioStopState]::new()
        $stopState.TargetStops.Add([PQShell.Modern.Data.PortfolioTargetStop]@{ Kind = 'repo'; Target = 'alpha'; Level = 'drain' })
        $stopState.TargetStops.Add([PQShell.Modern.Data.PortfolioTargetStop]@{ Kind = 'worker'; Target = '1'; Level = 'halt' })
        $bestStop = [PQShell.Modern.Data.PqStopGrammar]::GetApplicableStop($stopState, 1, 'alpha', 'codex', 'alpha:ALP-1')
        Assert-That ($null -ne $bestStop -and $bestStop.Level -eq 'halt' -and [PQShell.Modern.Data.PqStopGrammar]::GetStopLevelRank('kill') -eq 4) 'PqStopGrammar precedence mismatch'
        Assert-That ([PQShell.Modern.Data.PqStopGrammar]::FormatStopFileName('ticket', 'alpha:ALP-1') -eq 'STOP-ticket__alpha__ALP-1') 'FormatStopFileName ticket mismatch'
        Assert-That ([PQShell.Modern.Data.PqStopGrammar]::FormatStopFileName('repo', 'alpha') -eq 'STOP-repo__alpha') 'FormatStopFileName repo mismatch'

        $wActive = [PQShell.Modern.Data.PortfolioWorkerItem]::new(); $wActive.Slot = 2; $wActive.Alive = $true; $wActive.Repository = 'alpha'; $wActive.Ticket = 'ALP-2'
        $wIdle = [PQShell.Modern.Data.PortfolioWorkerItem]::new(); $wIdle.Slot = 3; $wIdle.Alive = $true
        $wDead = [PQShell.Modern.Data.PortfolioWorkerItem]::new(); $wDead.Slot = 4; $wDead.Alive = $false
        $wStopped = [PQShell.Modern.Data.PortfolioWorkerItem]::new(); $wStopped.Slot = 1; $wStopped.Alive = $true; $wStopped.Repository = 'alpha'; $wStopped.Ticket = 'ALP-1'
        Assert-That ([PQShell.Modern.Dashboard.PqDashboardFormatters]::FormatWorkerState($wActive, $null).Badge -eq '[RUN]') 'Active worker badge mismatch'
        Assert-That ([PQShell.Modern.Dashboard.PqDashboardFormatters]::FormatWorkerState($wIdle, $null).Badge -eq '[IDLE]') 'Idle worker badge mismatch'
        Assert-That ([PQShell.Modern.Dashboard.PqDashboardFormatters]::FormatWorkerState($wDead, $null).Badge -eq '[DEAD]') 'Dead worker badge mismatch'
        Assert-That ([PQShell.Modern.Dashboard.PqDashboardFormatters]::FormatWorkerState($wStopped, $stopState).Badge -eq '[STOP:halt]') 'Stopping worker badge mismatch'

        $wArrActive = [PQShell.Modern.Data.PortfolioWorkerItem[]]@($wActive)
        $wArrEmpty = [PQShell.Modern.Data.PortfolioWorkerItem[]]@()
        $bannerPaused = [PQShell.Modern.Data.PortfolioStopState]::new(); $bannerPaused.Paused = $true
        Assert-That ([PQShell.Modern.Dashboard.PqDashboardFormatters]::FormatWorkerBanner($bannerPaused, $wArrActive).Badge -eq '[PAUSED]') 'Paused banner mismatch'
        $bannerStop = [PQShell.Modern.Data.PortfolioStopState]::new(); $bannerStop.GlobalStopPresent = $true; $bannerStop.GlobalStopLevel = 'drain'
        Assert-That ([PQShell.Modern.Dashboard.PqDashboardFormatters]::FormatWorkerBanner($bannerStop, $wArrActive).Badge -eq '[STOP]') 'Stop banner mismatch'
        Assert-That ([PQShell.Modern.Dashboard.PqDashboardFormatters]::FormatWorkerBanner($null, $wArrActive).Badge -eq '[ACTIVE]') 'Active banner mismatch'
        Assert-That ([PQShell.Modern.Dashboard.PqDashboardFormatters]::FormatWorkerBanner($null, $wArrEmpty).Badge -eq '[READY]') 'Ready banner mismatch'
        Assert-That ([PQShell.Modern.Dashboard.PqDashboardFormatters]::FormatAgentModel('gemini', 'gemini-4-neon') -eq 'gemini/4-neon') 'Agent/model dedup mismatch'
        Assert-That ([PQShell.Modern.Dashboard.PqDashboardFormatters]::FormatPassOutcome('ok', $true).Badge -eq '[OK]') 'Pass outcome OK badge mismatch'
        Assert-That ([PQShell.Modern.Dashboard.PqDashboardFormatters]::FormatPassOutcome('self-yield', $false).Badge -eq '[WARN]') 'Pass outcome WARN badge mismatch'
        Assert-That ([PQShell.Modern.Dashboard.PqDashboardFormatters]::FormatPassOutcome('failed', $false).Badge -eq '[FAIL]') 'Pass outcome FAIL badge mismatch'

        # Coordinator + Steering target resolution + Pin rank notice
        $repoA = [PQShell.Modern.Data.PortfolioRepoItem]::new(); $repoA.Key = 'alpha'; $repoA.Enabled = $true; $repoA.Rank = 10
        $repoB = [PQShell.Modern.Data.PortfolioRepoItem]::new(); $repoB.Key = 'beta'; $repoB.Enabled = $true; $repoB.Rank = 20
        $reposList = [PQShell.Modern.Data.PortfolioRepoItem[]]@($repoA, $repoB)

        $cmdLog = New-Object 'System.Collections.Generic.List[string]'
        $coordRunner = [System.Func[string, System.Collections.Generic.IReadOnlyList[string], System.Threading.CancellationToken, System.Threading.Tasks.Task[PQShell.Modern.Data.PortfolioCliResult]]]{
            param($scriptPath, $argsList, $ct)
            $cmdLog.Add($argsList -join ' ')
            $res = [PQShell.Modern.Data.PortfolioCliResult]::new()
            $res.ExitCode = 0
            $res.Output = "`e[32mDone`e[0m"
            return [System.Threading.Tasks.Task]::FromResult($res)
        }
        $coordSvc = [PQShell.Modern.Data.FilePortfolioDataService]::new((Join-Path $scratch 'coord-empty'), 'X:\fake\pq.ps1', 'X:\fake\spec-draft.ps1', $null, $coordRunner)
        $coordConsole = [PQShell.Modern.Dashboard.CommandLogConsoleController]::new()
        $coordSteer = [PQShell.Modern.Dashboard.DashboardSteeringState]::new()
        $coord = [PQShell.Modern.Dashboard.DashboardActionCoordinator]::new($coordSvc, $coordConsole, $coordSteer)

        $coordSteer.SelectProject('beta')
        $pinRes = $coord.SteerPinTopAsync('BET-0001', $reposList, 'rank').GetAwaiter().GetResult()
        Assert-That ($pinRes.Success -and $cmdLog.Contains('pin beta:BET-0001')) 'Coordinator must resolve bare ticket against selected project and invoke pin'
        Assert-That ($coordSteer.LastPinRankNotice -match 'alpha' -and $coordSteer.LastPinRankNotice -match 'beta:BET-0001') 'Expected pin-rank notice naming higher-ranked alpha'
        $null = $coord.PauseAsync().GetAwaiter().GetResult()
        $null = $coord.ResumeAsync().GetAwaiter().GetResult()
        $null = $coord.StopPortfolioAsync('drain').GetAwaiter().GetResult()
        $null = $coord.StopTargetAsync('halt', 'worker', '2').GetAwaiter().GetResult()
        Assert-That ($cmdLog.Contains('pause') -and $cmdLog.Contains('resume') -and $cmdLog.Contains('stop -Level drain') -and $cmdLog.Contains('stop -Level halt -Worker 2')) 'Coordinator owner worker controls mismatch'
        Assert-That ($coordConsole.FormatCopyText() -notmatch "`e\[") 'Coordinator console output must be ANSI-stripped'
    }

    Run-Case '15. CommandLogConsoleController ANSI strip, trimming, search, and persistence' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $conRoot = Join-Path $scratch 'console-state'
        $null = [IO.Directory]::CreateDirectory($conRoot)
        $c1 = [PQShell.Modern.Dashboard.CommandLogConsoleController]::CreateForStore($conRoot)
        $c1.Append("`e[31merror detail`e[0m", [PQShell.Modern.Dashboard.CommandLogTone]::Error)
        $c1.Append("`e[32mok line`e[0m", [PQShell.Modern.Dashboard.CommandLogTone]::Success)
        Assert-That ($c1.LineCount -eq 2 -and $c1.Entries[0].Badge -eq '[ERR]' -and $c1.Entries[0].Message -eq 'error detail') 'Console ANSI strip or badge mismatch'
        Assert-That ($c1.Search('ok line') -eq 1 -and $c1.MatchingIndices[0] -eq 1) 'Console search mismatch'
        $c1.SetCollapsed($true)
        $c1.SetExpandedHeight(260)
        Assert-That ($c1.HeaderCaption -match 'collapsed' -and $c1.HeaderCaption -match '2 lines') "Unexpected HeaderCaption: $($c1.HeaderCaption)"

        # Restart round-trip from modern-ui-state.json
        $c2 = [PQShell.Modern.Dashboard.CommandLogConsoleController]::CreateForStore($conRoot)
        Assert-That ($c2.IsCollapsed -and $c2.ExpandedHeight -eq 260) 'ConsoleCollapsed/ConsoleHeight must persist across restarts'
        $c2.SetExpandedHeight(10)
        Assert-That ($c2.ExpandedHeight -eq [PQShell.Modern.State.ModernUiStateStore]::MinConsoleExpandedHeight) 'ExpandedHeight must clamp to MinConsoleExpandedHeight'

        # Verify bounded trimming
        for ($i = 0; $i -lt 2050; $i++) {
            $c2.Append("msg $i", [PQShell.Modern.Dashboard.CommandLogTone]::Info)
        }
        Assert-That ($c2.LineCount -le [PQShell.Modern.Dashboard.CommandLogConsoleController]::MaxEntries) "Console must cap at MaxEntries, got $($c2.LineCount)"
        $c2.Clear()
        Assert-That ($c2.LineCount -eq 0) 'Console Clear must empty entries'
    }

    Run-Case '16. Five dashboard tables persistence round-trip and modern panel/shell wiring' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $tblDashRoot = Join-Path $scratch 'dash-tables'
        $null = [IO.Directory]::CreateDirectory($tblDashRoot)
        $tableIds = [PQShell.Modern.Dashboard.PqDashboardTableIds]::All
        Assert-That ($tableIds.Count -eq 5) "Expected 5 dashboard tables, got $($tableIds.Count)"

        foreach ($tid in $tableIds) {
            $cols = [PQShell.Modern.Dashboard.PqDashboardColumns]::GetColumnsForTable($tid)
            Assert-That ($cols.Count -ge 4) "Table '$tid' should declare at least 4 columns"
            $reqCol = $cols | Where-Object { $_.Required } | Select-Object -First 1
            Assert-That ($null -ne $reqCol) "Table '$tid' must have a Required key column"
            $optCol = $cols | Where-Object { -not $_.Required } | Select-Object -First 1
            Assert-That ($null -ne $optCol) "Table '$tid' must have an optional column"

            $expectedWidth = $reqCol.ClampWidth(200)
            $t1 = [PQShell.Modern.Tables.PqTableStateController]::CreateForStore('pqshell-main', $tid, $cols, $tblDashRoot)
            $t1.SetColumnWidth($reqCol.Id, 200)
            Assert-That ($t1.ReorderColumn($optCol.Id, 0)) "ReorderColumn failed for table '$tid'"
            Assert-That ($t1.SetColumnVisibility($optCol.Id, $false)) "Hide optional column failed for table '$tid'"
            Assert-That (-not $t1.SetColumnVisibility($reqCol.Id, $false)) "Must refuse hiding Required column in table '$tid'"

            # Reload in fresh controller simulating restart
            $t2 = [PQShell.Modern.Tables.PqTableStateController]::CreateForStore('pqshell-main', $tid, $cols, $tblDashRoot)
            Assert-That ($t2.GetColumnWidth($reqCol.Id) -eq $expectedWidth) "Width did not persist (expected $expectedWidth, got $($t2.GetColumnWidth($reqCol.Id))) for table '$tid'"
            Assert-That ($t2.ColumnOrder[0] -eq $optCol.Id) "Column order did not persist for table '$tid'"
            Assert-That (-not $t2.IsColumnVisible($optCol.Id)) "Hidden column did not persist for table '$tid'"
        }

        # Verify all 5 panel modules, console host, registry, shell controls, and glyphs
        $panelExpect = @{
            'ProjectsPanelModule.cs'      = @('class ProjectsPanelModule : IPqPanelModule', 'PqDashboardTableIds.Projects', 'Hold project', 'Release project', 'Open folder', 'STOP-repo__')
            'QueuePanelModule.cs'         = @('class QueuePanelModule : IPqPanelModule', 'PqDashboardTableIds.Queue', 'Pin Top', 'Preview Plan', '[HELD]', 'Single-click steering')
            'ReleasesPanelModule.cs'      = @('class ReleasesPanelModule : IPqPanelModule', 'PqDashboardTableIds.Releases', 'Probe channels', 'Probe summary', 'Open RELEASES.md')
            'ActiveWorkersPanelModule.cs' = @('class ActiveWorkersPanelModule : IPqPanelModule', 'PqDashboardTableIds.Workers', 'PAUSE / STOP', 'Recent Passes', 'RefreshEvery = TimeSpan.FromSeconds(8)')
            'RecentPassesPanelModule.cs'  = @('class RecentPassesPanelModule : IPqPanelModule', 'PqDashboardTableIds.RecentPasses', 'refreshEvery:', 'passes.open-spec')
        }
        foreach ($kv in $panelExpect.GetEnumerator()) {
            $path = Join-Path $modernUiRoot ("Panels\" + $kv.Key)
            Assert-That (Test-Path -LiteralPath $path -PathType Leaf) "Missing panel file Ui/Panels/$($kv.Key)"
            $txt = [IO.File]::ReadAllText($path)
            foreach ($tok in $kv.Value) {
                Assert-That ($txt.Contains($tok)) "$($kv.Key) missing '$tok'"
            }
        }

        $consoleHostText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'CommandLogConsoleHost.cs'))
        foreach ($tok in @('BuildCollapsibleGroup()', 'BuildConsolePage()', 'CreateWindowSpec()', 'console.toggle', 'console.copy', 'console.clear')) {
            Assert-That ($consoleHostText.Contains($tok)) "CommandLogConsoleHost.cs missing '$tok'"
        }

        $regText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'))
        foreach ($tok in @('new ProjectsPanelModule(', 'new QueuePanelModule(', 'new ReleasesPanelModule(', 'new ActiveWorkersPanelModule(', 'new RecentPassesPanelModule(', 'new TicketWorkbenchModule(', 'new DependencyGraphModule(', 'RegisterTicketWorkbenchOpener(')) {
            Assert-That ($regText.Contains($tok)) "PqModuleRegistry.cs missing '$tok'"
        }

        $helpersText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'Panels\DashboardUiHelpers.cs'))
        foreach ($tok in @('"Open ticket"', 'CreateOpenExternalEditorCommand', '"Open in external editor"')) {
            Assert-That ($helpersText.Contains($tok)) "DashboardUiHelpers.cs missing '$tok'"
        }

        $shellText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ModernShellWindow.cs'))
        foreach ($tok in @('shell.pause', 'shell.resume', 'shell.stop', 'shell.console', 'OpenConsoleWindow(', 'BuildStopSubmenuCommands', 'FocusWorkbenchRequested', 'OpenTicketInWorkbench(')) {
            Assert-That ($shellText.Contains($tok)) "ModernShellWindow.cs missing '$tok'"
        }

        $glyphText = [IO.File]::ReadAllText($glyphsPath)
        foreach ($g in @('action.pause', 'action.play', 'action.pin', 'action.hold', 'action.release', 'action.preview', 'action.open', 'action.console', 'action.up', 'action.down')) {
            Assert-That (Test-PqGlyphAvailable -GlyphId $g -PqKitGlyphsText $glyphText -UiKitSupport $uikitSupport) "Missing dashboard glyph '$g' in PqKitGlyphs.cs / KitGlyphPack.Default"
        }

        $hostText = [IO.File]::ReadAllText($hostPath)
        $palText16 = [IO.File]::ReadAllText($palettePath)
        foreach ($tok in @('Theme.HeldSurface', 'Theme.HeldInk', 'Theme.HeldSelectedSurface', 'Theme.HeldSelectedInk')) {
            Assert-That ($palText16.Contains($tok)) "PqThemePalette.cs missing '$tok'"
        }
        foreach ($tok in @('PopulateHeldAndHighContrastResources', 'SetConsoleCollapsed(', 'SetConsoleHeight(')) {
            Assert-That ($hostText.Contains($tok)) "PqKitHost.cs missing '$tok'"
        }
    }

    Run-Case '17. Provider Limits modeless window, local+CLI merge, non-color cues, and persistent splitter/columns (CANONR-0961)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $limRoot = Join-Path $scratch 'pf-limits'
        $null = [IO.Directory]::CreateDirectory((Join-Path $limRoot 'run'))
        $null = [IO.Directory]::CreateDirectory((Join-Path $limRoot 'holds'))
        $futureIso = [DateTimeOffset]::UtcNow.AddHours(3).ToString('o')
        $recentIso = [DateTimeOffset]::UtcNow.AddHours(-1).ToString('o')
        $resetUnix = [DateTimeOffset]::UtcNow.AddDays(2).ToUnixTimeSeconds()
        $readUnix = [DateTimeOffset]::UtcNow.AddMinutes(-5).ToUnixTimeSeconds()

        [IO.File]::WriteAllText((Join-Path $limRoot 'repos.json'), '{"agentOrder":["codex","claude"],"agents":[{"name":"codex","costTier":"subscription","maxParallel":2},{"name":"claude","costTier":"subscription","weeklyReservePercent":20,"noOpus":true,"maxParallel":1}]}')
        [IO.File]::WriteAllText((Join-Path $limRoot 'holds\codex.json'), "{`"until`":`"$futureIso`",`"resetSource`":`"log`",`"pass`":`"p1`"}")
        [IO.File]::WriteAllText((Join-Path $limRoot 'STOP-agent__zai'), '{"level":"drain"}')
        [IO.File]::WriteAllText((Join-Path $limRoot 'run\claude-weekly.json'), "{`"ok`":true,`"used`":85.0,`"resetsAtUnix`":$resetUnix,`"readAtUnix`":$readUnix}")
        $selfPid = [System.Diagnostics.Process]::GetCurrentProcess().Id
        [IO.File]::WriteAllText((Join-Path $limRoot 'run\worker-1.json'), "{`"pid`":$selfPid,`"agent`":`"claude`",`"repository`":`"alpha`",`"ticket`":`"ALP-0001`"}")
        [IO.File]::WriteAllText((Join-Path $limRoot 'runs.jsonl'), "{`"agent`":`"codex`",`"outcome`":`"limit-hit`",`"costUsd`":0.25,`"finishedAt`":`"$recentIso`"}`n")

        $snap = [PQShell.Modern.Dialogs.ProviderLimitsController]::LoadLocalSnapshot($limRoot)
        $codex = $snap.Pools | Where-Object { $_.Agent -eq 'codex' } | Select-Object -First 1
        $claude = $snap.Pools | Where-Object { $_.Agent -eq 'claude' } | Select-Object -First 1
        $zai = $snap.Pools | Where-Object { $_.Agent -eq 'zai' } | Select-Object -First 1
        Assert-That ($null -ne $codex -and $codex.Held -and $codex.LimitHits24h -eq 1 -and $codex.CostUsd24h -eq 0.25) 'Expected held codex with 24h limit hit and cost'
        Assert-That ($null -ne $claude -and $claude.ReserveBlocked -and $claude.LiveWorkers -eq 1) 'Expected claude weekly reserve blocked with 1 live worker'
        Assert-That ($null -ne $zai -and $zai.Stopped -and $zai.StopLevel -eq 'drain') 'Expected zai stopped at drain level'

        $vCodex = [PQShell.Modern.Dialogs.ProviderLimitsController]::ClassifyPoolState($codex)
        $vClaude = [PQShell.Modern.Dialogs.ProviderLimitsController]::ClassifyPoolState($claude)
        $vZai = [PQShell.Modern.Dialogs.ProviderLimitsController]::ClassifyPoolState($zai)
        Assert-That ($vCodex.NonColorCue -eq '[LIMIT]' -and $vClaude.NonColorCue -eq '[RESERVE]' -and $vZai.NonColorCue -eq '[STOP]') 'Non-color pool state cues mismatch'

        $agentsJson = '[{"id":"openai","label":"OpenAI (Codex)","cliFound":true,"pools":[{"agent":"codex","record":true,"orderPosition":1,"held":true,"holdKind":"resets","holdUntil":"' + $futureIso + '","resetSource":"log"}]},{"id":"gemini","label":"Google (Gemini)","cliFound":false,"cliNote":"missing (npm i -g @google/gemini-cli)","pools":[{"agent":"gemini","record":false,"orderPosition":0,"held":false}]}]'
        $merged = [PQShell.Modern.Dialogs.ProviderLimitsController]::MergeAgentsJson($snap, $agentsJson)
        $gem = $merged.Pools | Where-Object { $_.Agent -eq 'gemini' } | Select-Object -First 1
        Assert-That ([PQShell.Modern.Dialogs.ProviderLimitsController]::ClassifyPoolState($gem).NonColorCue -eq '[MISSING]') 'Merged missing CLI cue mismatch'
        $details = [PQShell.Modern.Dialogs.ProviderLimitsController]::FormatPoolDetails($codex, [DateTimeOffset]::UtcNow)
        $summary = [PQShell.Modern.Dialogs.ProviderLimitsController]::BuildSummary($merged)
        Assert-That ($details -match '\[LIMIT\]' -and $summary.HeldCount -ge 2 -and $summary.MissingCount -ge 1) 'Details or summary mismatch'
        Assert-That ([PQShell.Modern.Dialogs.ProviderLimitsController]::FormatPlanLabel('metered', 'x') -eq 'API credits') 'FormatPlanLabel mismatch'
        Assert-That ([PQShell.Modern.Dialogs.ProviderLimitsController]::FormatCountdown([DateTimeOffset]::UtcNow.AddMinutes(90), [DateTimeOffset]::UtcNow) -match '^in 1h ') 'FormatCountdown mismatch'

        # Splitter, auto-refresh, and column persistence round-trip in modern-ui-state.json
        $limStateRoot = Join-Path $scratch 'lim-ui-state'
        $null = [IO.Directory]::CreateDirectory($limStateRoot)
        [PQShell.Modern.Dialogs.ProviderLimitsController]::SaveSplitterAndAutoRefresh(9999.0, $false, $limStateRoot)
        $vs1 = [PQShell.Modern.Dialogs.ProviderLimitsController]::LoadPersistedViewState($limStateRoot)
        Assert-That ($vs1.DetailsHeightUnits -eq [PQShell.Modern.Dialogs.ProviderLimitsController]::MaxDetailsHeightUnits -and -not $vs1.AutoRefresh) 'Splitter clamp or autoRefresh persistence failed'
        $cols = [PQShell.Modern.Dialogs.ProviderLimitsController]::CreateDefaultColumns()
        Assert-That ($cols.Count -eq 9) "Expected 9 Provider Limits columns, got $($cols.Count)"
        $tbl1 = [PQShell.Modern.Tables.PqTableStateController]::CreateForStore([PQShell.Modern.Dialogs.OperationalDialogIds]::ProviderLimits, [PQShell.Modern.Dialogs.ProviderLimitsController]::TableId, $cols, $limStateRoot)
        $tbl1.SetColumnWidth('provider', 240)
        $null = $tbl1.SetColumnVisibility('activity', $false)
        $tbl2 = [PQShell.Modern.Tables.PqTableStateController]::CreateForStore([PQShell.Modern.Dialogs.OperationalDialogIds]::ProviderLimits, [PQShell.Modern.Dialogs.ProviderLimitsController]::TableId, $cols, $limStateRoot)
        Assert-That ($tbl2.GetColumnWidth('provider') -eq 240 -and -not $tbl2.IsColumnVisible('activity')) 'Provider Limits column state did not persist'

        $limWinText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ProviderLimitsWindow.cs'))
        foreach ($tok in @('Modal = false', 'DetailsPlace.Below', 'PqDataTableHost.Create(', 'RefreshEvery')) {
            Assert-That ($limWinText.Contains($tok)) "ProviderLimitsWindow.cs missing '$tok'"
        }
    }

    Run-Case '18. Providers and Provider Routes preserving 0-100 grade scale (gradeScale: 100) (CANONR-0961; CANONR-1399 status summary)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        # CANONR-1399: compact Providers status summary over live PortfolioProviderItem rows
        $sumNow = [DateTimeOffset]::UtcNow
        $mkProv = { param([string]$Agent, [int]$Pos, [bool]$Held = $false, [string]$Kind = '', $Until = $null)
            $p = [PQShell.Modern.Data.PortfolioProviderItem]::new()
            $p.Agent = $Agent; $p.OrderPosition = $Pos; $p.Held = $Held; $p.HoldKind = $Kind
            if ($null -ne $Until) { $p.HoldUntil = $Until }
            return $p
        }
        $sumRows = [System.Collections.Generic.List[PQShell.Modern.Data.PortfolioProviderItem]]::new()
        $null = $sumRows.Add((& $mkProv 'codex' 2))
        $null = $sumRows.Add((& $mkProv 'claude' 1))
        $null = $sumRows.Add((& $mkProv 'gemini' 0))
        Assert-That (([PQShell.Modern.Dialogs.ProvidersController]::FormatStatusSummary($sumRows, $sumNow)) -eq 'Providers: claude > codex') 'Summary must list enabled providers in priority order and omit disabled ones'
        $heldRows = [System.Collections.Generic.List[PQShell.Modern.Data.PortfolioProviderItem]]::new()
        $null = $heldRows.Add((& $mkProv 'claude' 1 $true 'resets' ($sumNow.AddHours(2))))
        $null = $heldRows.Add((& $mkProv 'codex' 2 $true 'probe' ($sumNow.AddMinutes(45))))
        $null = $heldRows.Add((& $mkProv 'gemini' 3 $true 'resets' ($sumNow.AddHours(-1))))
        $heldSum = [PQShell.Modern.Dialogs.ProvidersController]::FormatStatusSummary($heldRows, $sumNow)
        Assert-That ($heldSum -match '^Providers: claude \(until \d{2}:\d{2}\) > codex \(probe \d{2}:\d{2}\) > gemini$') "Limit-held providers must keep position with a compact cue, expired holds stay bare: $heldSum"
        Assert-That (([PQShell.Modern.Dialogs.ProvidersController]::FormatStatusSummary([System.Collections.Generic.List[PQShell.Modern.Data.PortfolioProviderItem]]::new(), $sumNow)) -eq 'Providers: none') 'Empty provider list must render Providers: none'
        Assert-That (([PQShell.Modern.Dialogs.ProvidersController]::FormatStatusSummary($null, $sumNow)) -eq 'Providers: none') 'Null provider list must render Providers: none'

        $pCtrl = [PQShell.Modern.Dialogs.ProvidersController]::new()
        $pJson = '[{"id":"openai","label":"OpenAI (Codex)","cliFound":true,"position":2},{"id":"anthropic","label":"Anthropic (Claude)","cliFound":true,"position":1,"held":false},{"id":"meta","label":"Meta (Muse)","cliFound":false,"cliNote":"not found (winget install meta.muse)","position":0}]'
        $pCtrl.LoadFromAgentsJson($pJson)
        Assert-That ($pCtrl.Items.Count -eq 3 -and $pCtrl.Items[0].Id -eq 'anthropic' -and $pCtrl.Items[1].Id -eq 'openai') 'Providers order must sort enabled positions first'
        $msgRef = [ref]$null
        Assert-That (-not $pCtrl.TryToggleEnabled(2, $true, $msgRef) -and $msgRef.Value -match 'not installed') 'Must refuse enabling missing CLI provider'
        Assert-That ([PQShell.Modern.Dialogs.ProvidersController]::ExtractInstallHint($pCtrl.Items[2].CliNote) -eq 'winget install meta.muse') 'ExtractInstallHint failed'
        Assert-That ($pCtrl.MoveItem(1, -1) -eq 0 -and $pCtrl.Items[0].Id -eq 'openai') 'MoveItem up failed'
        $argsRef = [ref]([string[]]@())
        $errRef = [ref]$null
        Assert-That ($pCtrl.TryBuildApplyOrderArgs($argsRef, $errRef) -and ($argsRef.Value -join ' ') -eq 'agents -Order openai,anthropic') 'TryBuildApplyOrderArgs mismatch'
        Assert-That (([PQShell.Modern.Dialogs.ProvidersController]::BuildReleaseHoldArgs('openai') -join ' ') -eq 'agents -Release openai') 'BuildReleaseHoldArgs mismatch'

        $settingsJson = @'
{
  "escalateBy": 20,
  "escalateBySet": false,
  "agents": [
    { "name": "codex", "position": 2, "routes": [{ "max": 60, "model": "gpt-6-luna" }] },
    { "name": "claude", "position": 1, "reservePercent": 15, "noOpus": false, "routes": [{ "max": 40, "model": "sonnet", "parallel": "ultracode" }] }
  ],
  "raters": [{ "name": "fast-rater", "command": "codex", "model": "luna", "timeoutSeconds": 60 }]
}
'@
        $rDoc = [PQShell.Modern.Dialogs.ProviderRoutesController]::ParseSettingsJson($settingsJson)
        Assert-That ($rDoc.HasClaude -and $rDoc.Routes.Count -eq 2 -and $rDoc.Routes[0].Parallel -eq 'On' -and $rDoc.Raters.Count -eq 1) 'ParseSettingsJson failed'
        Assert-That ([PQShell.Modern.Dialogs.ProviderRoutesController]::Validate($rDoc) -eq '') 'Valid routes document must pass validation'

        # Validation refusals
        $rBad = [PQShell.Modern.Dialogs.ProviderRoutesController]::ParseSettingsJson($settingsJson)
        $rBad.Routes[0].MaxGrade = '120'
        Assert-That ([PQShell.Modern.Dialogs.ProviderRoutesController]::Validate($rBad) -match '0 to 100') 'Must reject max grade > 100'
        $rBad2 = [PQShell.Modern.Dialogs.ProviderRoutesController]::ParseSettingsJson($settingsJson)
        $rBad2.Routes[1].Parallel = 'On'
        Assert-That ([PQShell.Modern.Dialogs.ProviderRoutesController]::Validate($rBad2) -match 'claude only') 'Must reject parallel on non-claude'
        $rBad3 = [PQShell.Modern.Dialogs.ProviderRoutesController]::ParseSettingsJson($settingsJson)
        $rBad3.Raters[0].Name = 'a1bad'
        Assert-That ([PQShell.Modern.Dialogs.ProviderRoutesController]::Validate($rBad3) -match 'second character') 'Must reject rater name with digit 2nd char'
        $rBad4 = [PQShell.Modern.Dialogs.ProviderRoutesController]::ParseSettingsJson($settingsJson)
        $rBad4.Raters[0].TimeoutSeconds = '5'
        Assert-That ([PQShell.Modern.Dialogs.ProviderRoutesController]::Validate($rBad4) -match '10 to 600') 'Must reject timeout < 10'

        # Save JSON emits gradeScale: 100, maps On -> ultracode, omits unchanged reserve & unset escalateBy
        $outJson = [PQShell.Modern.Dialogs.ProviderRoutesController]::BuildSettingsJson($rDoc) | ConvertFrom-Json
        Assert-That ($outJson.gradeScale -eq 100) "Expected gradeScale=100, got $($outJson.gradeScale)"
        Assert-That ($outJson.routes.claude[0].parallel -eq 'ultracode') 'Expected On mapped back to ultracode'
        Assert-That ($null -eq $outJson.PSObject.Properties['escalateBy']) 'Unset escalateBy must remain omitted when unchanged'
        Assert-That ($null -eq $outJson.PSObject.Properties['reserve']) 'Unchanged reserve must remain omitted'

        $rDoc.ClaudeReservePercent = 25
        $outJson2 = [PQShell.Modern.Dialogs.ProviderRoutesController]::BuildSettingsJson($rDoc) | ConvertFrom-Json
        Assert-That ($outJson2.reserve.claude.percent -eq 25) 'Changed Claude reserve must be emitted'

        $unread = [PQShell.Modern.Dialogs.ProviderRoutesController]::ParseWeeklyReserveJson('{"unread":true,"why":"noEvent"}')
        Assert-That ($unread.Unread -and $unread.SummaryText -match 'no recent Claude usage') 'Weekly reserve unread parsing failed'

        $prWinText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ProvidersAndRoutesWindows.cs'))
        foreach ($tok in @('class ProvidersWindow', 'class ProviderRoutesWindow', 'gradeScale: 100', 'EditorDialog', '"-Apply"')) {
            Assert-That ($prWinText.Contains($tok)) "ProvidersAndRoutesWindows.cs missing '$tok'"
        }
        # CANONR-1399: Providers page command wiring (Clear limit, Grade routes, Limits, Move to top)
        foreach ($tok in @('providers.clear-limit', 'providers.routes', 'providers.limits', 'providers.top', 'providers.toggle', 'providers.refresh', 'BuildReleaseHoldArgs', '_openRoutes?.Invoke()', '_openLimits')) {
            Assert-That ($prWinText.Contains($tok)) "ProvidersAndRoutesWindows.cs missing command wiring '$tok'"
        }
        # CANONR-1399: Modern shell status line carries the Providers segment from the snapshot list
        $shellWinText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ModernShellWindow.cs'))
        foreach ($tok in @('_cachedProvidersSegment', 'ProvidersController.FormatStatusSummary(snapshot.Providers', '| {_cachedProvidersSegment} |')) {
            Assert-That ($shellWinText.Contains($tok)) "ModernShellWindow.cs missing providers status wiring '$tok'"
        }
    }

    Run-Case '19. New Spec (0-100/Auto, attachments, paste, -AllowClosedDuplicate) and Register Project (CANONR-0961)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        Assert-That ([PQShell.Modern.Dialogs.NewSpecController]::MapComplexitySelection('auto', 50) -eq '') 'Auto must map to empty string'
        Assert-That ([PQShell.Modern.Dialogs.NewSpecController]::MapComplexitySelection('light', 50) -eq 'light') 'light mapping mismatch'
        Assert-That ([PQShell.Modern.Dialogs.NewSpecController]::MapComplexitySelection('medium', 50) -eq 'medium - level picked by the owner at capture') 'medium mapping mismatch'
        Assert-That ([PQShell.Modern.Dialogs.NewSpecController]::MapComplexitySelection('hard', 50) -eq 'hard') 'hard mapping mismatch'
        Assert-That ([PQShell.Modern.Dialogs.NewSpecController]::MapComplexitySelection('exact', 5) -eq '05 pinned') 'Exact grade 5 must pad to 05 pinned'
        Assert-That ([PQShell.Modern.Dialogs.NewSpecController]::MapComplexitySelection('exact', 100) -eq '100 pinned') 'Exact grade 100 mapping mismatch'

        $pinTicked = [ref]$false
        $hot = [PQShell.Modern.Dialogs.NewSpecController]::ApplyTicketTypeChange([PQShell.Modern.Dialogs.NewSpecTicketType]::Hotfix, 'bugfix-crash', $false, $pinTicked)
        Assert-That ($hot.Item1 -eq 'hotfix-crash' -and $hot.Item2 -and $pinTicked.Value) 'Hotfix must rewrite prefix and auto-pin'
        $feat = [PQShell.Modern.Dialogs.NewSpecController]::ApplyTicketTypeChange([PQShell.Modern.Dialogs.NewSpecTicketType]::Feature, $hot.Item1, $hot.Item2, $pinTicked)
        Assert-That ($feat.Item1 -eq 'crash' -and -not $feat.Item2 -and -not $pinTicked.Value) 'Leaving hotfix must revert type-made pin'

        $pasteDir = Join-Path $scratch 'newspec-paste'
        $nsCtrl = [PQShell.Modern.Dialogs.NewSpecController]::new($pasteDir)
        $badSemi = Join-Path $scratch 'bad;name.txt'
        [IO.File]::WriteAllText($badSemi, 'x')
        $okFile = Join-Path $scratch 'note.txt'
        [IO.File]::WriteAllText($okFile, 'ok')
        $errRef = [ref]$null
        Assert-That (-not $nsCtrl.TryAddAttachment($badSemi, $false, $errRef) -and $errRef.Value -match ';') 'Must reject attachment containing semicolon'
        Assert-That ($nsCtrl.TryAddAttachment($okFile, $false, $errRef) -and $nsCtrl.Attachments.Count -eq 1) 'Valid file attachment failed'
        $null = $nsCtrl.TryAddAttachment($okFile, $false, $errRef)
        Assert-That ($nsCtrl.Attachments.Count -eq 1) 'Duplicate attachment must be ignored'
        $savedPng = $nsCtrl.SavePastedPngBytes([byte[]]@(0x89, 0x50, 0x4E, 0x47))
        Assert-That ((Test-Path -LiteralPath $savedPng -PathType Leaf) -and $nsCtrl.Attachments[1].DisplayName -match '\(pasted\)') 'SavePastedPngBytes failed'

        $reqRef = [ref]$null
        Assert-That ($nsCtrl.TryBuildDraftRequest('alpha', '', 'Fix button', 'exact', 8, $true, $true, $reqRef, $errRef)) 'Blank slug must be allowed'
        Assert-That ($reqRef.Value.Complexity -eq '08 pinned' -and $reqRef.Value.AllowClosedDuplicate -and $reqRef.Value.Attachments.Count -eq 2) 'Draft request fields mismatch'

        foreach ($prefix in @('', 'bugfix-', 'hotfix-')) {
            $named = [ref]$null
            Assert-That ($nsCtrl.TryBuildDraftRequest('beta', ($prefix + 'For  local models'), 'Fix button', 'auto', 50, $false, $false, $named, $errRef)) 'Spaced short name refused'
            Assert-That ($named.Value.Slug -ceq ($prefix + 'for-local-models') -and $named.Value.ProjectKey -eq 'beta' -and $named.Value.Attachments.Count -eq 2) 'Draft name, project or attachments changed'
            Assert-That ($nsCtrl.TryBuildDraftRequest('beta', $prefix, 'Fix button', 'auto', 50, $false, $false, $named, $errRef) -and $named.Value.Slug -ceq $prefix) 'Automatic type name lost'
        }
        foreach ($badName in @('spec_reserved', 'bad/name', 'trailing-')) {
            Assert-That (-not $nsCtrl.TryBuildDraftRequest('beta', $badName, 'Fix button', 'auto', 50, $false, $false, $named, $errRef) -and $errRef.Value -like 'Short name:*') 'Invalid short name needs guidance'
        }

        # Verify FilePortfolioDataService.DraftSpecAsync accepts blank slug and omits -Slug
        $draftCalls = New-Object 'System.Collections.Generic.List[string]'
        $draftRunner = [System.Func[string, System.Collections.Generic.IReadOnlyList[string], System.Threading.CancellationToken, System.Threading.Tasks.Task[PQShell.Modern.Data.PortfolioCliResult]]]{
            param($scriptPath, $argsList, $ct)
            $draftCalls.Add($argsList -join ' ')
            $res = [PQShell.Modern.Data.PortfolioCliResult]::new()
            $res.ExitCode = 3
            $res.ErrorOutput = 'Closed duplicate found'
            return [System.Threading.Tasks.Task]::FromResult($res)
        }
        $draftSvc = [PQShell.Modern.Data.FilePortfolioDataService]::new($scratch, 'X:\fake\pq.ps1', 'X:\fake\spec-draft.ps1', $null, $draftRunner)
        $draftRes = $draftSvc.DraftSpecAsync($reqRef.Value).GetAwaiter().GetResult()
        Assert-That ($draftCalls.Count -eq 1 -and $draftCalls[0] -notmatch '-Slug' -and $draftCalls[0] -match '-AllowClosedDuplicate') "DraftSpecAsync blank-slug call mismatch: $($draftCalls[0])"
        $eval = [PQShell.Modern.Dialogs.NewSpecController]::EvaluateSubmitResult($draftRes)
        Assert-That (-not $eval.Success -and $eval.OfferAllowClosedDuplicate) 'Exit code 3 must trigger AllowClosedDuplicate prompt'
        Assert-That ([PQShell.Modern.Dialogs.NewSpecController]::ShouldOfferErrorDetails(('x' * 120))) 'Long error must offer details'
        $nsCtrl.CleanupPasteDir()
        Assert-That (-not (Test-Path -LiteralPath $pasteDir)) 'CleanupPasteDir must remove temporary paste folder'

        # Register Project controller
        $permOpts = [PQShell.Modern.Dialogs.RegisterProjectController]::GetPermissionModeOptions()
        Assert-That ($permOpts.Count -eq 6 -and $permOpts[0].WireValue -eq 'bypassPermissions' -and $permOpts[0].IsMostPermissive) 'Expected 6 permission mode options with bypassPermissions default'
        Assert-That (-not [PQShell.Modern.Dialogs.RegisterProjectController]::DefaultEnableImmediately) 'Auto-enable must default to false'
        Assert-That ([PQShell.Modern.Dialogs.RegisterProjectController]::FormatRegistrationError('pq: StampMissing - no stamp') -match '/adopt-canon') 'StampMissing copy mismatch'
        Assert-That ([PQShell.Modern.Dialogs.RegisterProjectController]::FormatRegistrationError('RepoPathNotAbsolute - bad') -match 'Browse\.\.') 'RepoPathNotAbsolute must use two-dot Browse..'
        $regArgsRef = [ref]([string[]]@())
        Assert-That ([PQShell.Modern.Dialogs.RegisterProjectController]::TryBuildRegisterArgs($scratch, 'my-app', 'acceptEdits', $false, $regArgsRef, $errRef)) 'TryBuildRegisterArgs failed'
        Assert-That (($regArgsRef.Value -join ' ') -match '^register -Path ' -and ($regArgsRef.Value -contains 'my-app') -and -not ($regArgsRef.Value -contains '-Enable')) 'Register args mismatch'

        Assert-That ([PQShell.Modern.Dialogs.NewSpecController]::CreateSpecificationCaption -eq 'Create specification') 'CreateSpecificationCaption mismatch'
        Assert-That ([PQShell.Modern.Dialogs.NewSpecController]::CreateSpecificationPrimaryCaption -eq 'Create specification (Ctrl+Enter)') 'CreateSpecificationPrimaryCaption mismatch'
        Assert-That ([PQShell.Modern.Dialogs.NewSpecController]::CreatingSpecificationCaption -eq 'Creating..') 'CreatingSpecificationCaption mismatch'
        Assert-That ([PQShell.Modern.Dialogs.NewSpecController]::SubmitShortcutText -eq 'Ctrl+Enter') 'SubmitShortcutText mismatch'
        Assert-That ([PQShell.Modern.Dialogs.NewSpecController]::IsSubmitShortcut($true, $true, $false, $false)) 'Ctrl+Enter must submit'
        Assert-That (-not [PQShell.Modern.Dialogs.NewSpecController]::IsSubmitShortcut($true, $false, $false, $false)) 'Plain Enter must not submit'
        Assert-That (-not [PQShell.Modern.Dialogs.NewSpecController]::IsSubmitShortcut($true, $true, $true, $false)) 'Ctrl+Alt+Enter must not submit'
        Assert-That (-not [PQShell.Modern.Dialogs.NewSpecController]::IsSubmitShortcut($true, $true, $false, $true)) 'Ctrl+Shift+Enter must not submit'
        Assert-That (-not [PQShell.Modern.Dialogs.NewSpecController]::IsSubmitShortcut($false, $true, $false, $false)) 'Ctrl without Enter must not submit'

        $nsWinText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'NewSpecAndRegisterDialogs.cs'))
        foreach ($tok in @('class NewSpecDialog', 'class RegisterProjectDialog', 'EditorDialog', 'PathKind.Folder', 'PngBitmapEncoder', 'OpenFileDialog', 'Resizable = true', 'KitBarSurface', 'KitAnswerRow', 'CustomSetting', 'CustomRowArrangement.Wide', 'newspec.confirm', 'newspec.cancel', 'CommandRank.Primary', 'PreviewKeyDown', 'IsSubmitShortcut', 'FlushActiveTextInput', 'BindingOperations.GetBindingExpression', 'Keyboard.ClearFocus', 'pq.newspec.footer.actions')) {
            Assert-That ($nsWinText.Contains($tok)) "NewSpecAndRegisterDialogs.cs missing '$tok'"
        }
        $helpNewSpecTopic = [PQShell.Modern.Help.PqContextHelpCatalog]::Default.GetTopic('dialog.new-spec')
        Assert-That ($null -ne $helpNewSpecTopic -and $helpNewSpecTopic.RenderMarkdown([PQShell.Modern.Help.PqContextHelpCatalog]::Default).Contains('Ctrl+Enter')) 'dialog.new-spec help topic must mention Ctrl+Enter'
    }

    Run-Case '20. Doctor, Reports, About (CANON_VERSION), working-area clamping, two-dot copy, and coordinator wiring (CANONR-0961)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        # Doctor ANSI stripping, classification, verdict badge, next steps, copyable summary
        $docRaw = "`e[32mPASS alpha stamp`e[0m`nWARN beta trust`nFAIL gamma ledger"
        $docRes = [PQShell.Modern.Dialogs.DoctorController]::BuildSummary($docRaw, 1)
        Assert-That ($docRes.OutcomeKind -eq 'fail' -and $docRes.VerdictBadge -eq '[FAIL] Issues detected') 'Doctor verdict mismatch'
        Assert-That ($docRes.PassCount -eq 1 -and $docRes.WarnCount -eq 1 -and $docRes.FailCount -eq 1) 'Doctor counts mismatch'
        Assert-That ($docRes.CleanReportText -notmatch "`e\[" -and $docRes.NextStep -match 'trust dialog' -and $docRes.CopyableSummary -match '\[FAIL\]') 'Doctor ANSI strip / hints / copyable summary mismatch'

        # Reports: Daily Report, Open Problems, Dry-Run Preview
        $probRaw = 'PQ-LIMIT01 [high] -> codex: hold exceeded  (value 7h, threshold 6h)  evidence: holds/codex.json'
        $probRes = [PQShell.Modern.Dialogs.ReportsController]::BuildReport([PQShell.Modern.Dialogs.ReportViewKind]::OpenProblems, $probRaw, 0)
        Assert-That ($probRes.HighCount -eq 1 -and $probRes.VerdictBadge -match '^\[HIGH\]') 'Open Problems verdict mismatch'
        foreach ($rl in $probRes.Lines) {
            Assert-That ([PQShell.Modern.Surfaces.RichSurfaceThemeTokenMap]::KnownUiKitRoles.Contains($rl.PaletteRole)) "Report line uses invalid Sza.UiKit role '$($rl.PaletteRole)'"
        }
        $dryRes = [PQShell.Modern.Dialogs.ReportsController]::BuildReport([PQShell.Modern.Dialogs.ReportViewKind]::DryRunPreview, "pq dry-run: 1 repo`nslot 1: alpha:ALP-0001`nskip beta: held", 0)
        Assert-That ($dryRes.OutcomeKind -eq 'pass' -and $dryRes.VerdictBadge -match '\[OK\] 1 slot') 'Dry-Run preview verdict mismatch'
        $dailyRes = [PQShell.Modern.Dialogs.ReportsController]::BuildReport([PQShell.Modern.Dialogs.ReportViewKind]::DailyReport, "passes 3 (2 moved)`nfindings: none", 0)
        Assert-That ($dailyRes.OutcomeKind -eq 'pass' -and $dailyRes.VerdictBadge -match '\[OK\] Clean') 'Daily report clean verdict mismatch'

        # About: ABOUT-PAGE rule 2 reading CANON_VERSION directly
        $expectedCanonVer = [IO.File]::ReadAllText((Join-Path $repoRoot 'CANON_VERSION')).Trim()
        $aboutSnap = [PQShell.Modern.Dialogs.AboutDialogModel]::BuildSnapshot('0.0.0+abc', $repoRoot, (Join-Path $scratch 'no-such-guide.md'))
        Assert-That ($aboutSnap.Version -eq $expectedCanonVer) "About version mismatch: expected $expectedCanonVer, got $($aboutSnap.Version)"
        Assert-That ($aboutSnap.AuthorLine -eq 'Author: Serhii Zhyhunenko' -and -not $aboutSnap.ContactsNetworkOnOpen) 'About author or offline contract mismatch'
        Assert-That (-not ($aboutSnap.Links | Where-Object { $_.IsLocalFile })) 'About must omit missing local operator guide'
        $aboutWithGuide = [PQShell.Modern.Dialogs.AboutDialogModel]::BuildSnapshot('0.0.0', $repoRoot, (Join-Path $repoRoot 'tools\harness\portfolio\README.md'))
        Assert-That ($null -ne ($aboutWithGuide.Links | Where-Object { $_.IsLocalFile })) 'About must include existing local operator guide'

        $csprojText = [IO.File]::ReadAllText($csprojPath)
        Assert-That ($csprojText -match 'CANON_VERSION' -and $csprojText -match '<IncludeSourceRevisionInInformationalVersion>false</IncludeSourceRevisionInInformationalVersion>') `
            'PQShell.Modern.csproj must read CANON_VERSION and suppress source revision suffix'

        # Working-area clamp and all 10 descriptors
        $descs = [PQShell.Modern.Dialogs.OperationalDialogIds]::CreateAllDescriptors()
        Assert-That ($descs.Count -eq 10) "Expected 10 operational dialog descriptors, got $($descs.Count)"
        foreach ($d in $descs) {
            Assert-That (-not [string]::IsNullOrWhiteSpace($d.WindowId) -and -not [string]::IsNullOrWhiteSpace($d.PlacementKey) -and -not [string]::IsNullOrWhiteSpace($d.HelpTopicKey)) "Descriptor incomplete: $($d.Title)"
        }
        $clamped = [PQShell.Modern.Dialogs.OperationalDialogIds]::ClampWindowBounds(5000, -300, 2400, 1800, 600, 400, 0, 0, 1280, 720)
        Assert-That ($clamped.Left -eq 0 -and $clamped.Top -eq 0 -and $clamped.Width -eq 1280 -and $clamped.Height -eq 720) 'ClampWindowBounds failed'

        # Zero triple-dot ellipses and zero raw hex literals across Dialogs/*.cs and Ui/*.cs; coordinator wired into shell
        $dlgFiles = @(Get-ChildItem -LiteralPath (Join-Path $modernRoot 'Dialogs') -Filter '*.cs' -File)
        Assert-That ($dlgFiles.Count -eq 5) "Expected 5 pure-.NET files under modern/Dialogs/, found $($dlgFiles.Count)"
        foreach ($df in $dlgFiles) {
            $raw = [IO.File]::ReadAllText($df.FullName)
            Assert-That ($raw -notmatch 'using\s+(?:System\.Windows|Sza\.UiKit)\b') "Pure-.NET file $($df.Name) must not import WPF/Sza.UiKit"
            Assert-That ($raw -notmatch '"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"') "Raw hex color string forbidden in $($df.Name)"
            Assert-That ($raw -notmatch '\.\.\.') "Triple-dot ellipsis forbidden in $($df.Name); use .."
        }
        foreach ($uf in @('ProviderLimitsWindow.cs', 'ProvidersAndRoutesWindows.cs', 'NewSpecAndRegisterDialogs.cs', 'DoctorReportsAboutDialogs.cs', 'OperationalDialogCoordinator.cs')) {
            $uText = [IO.File]::ReadAllText((Join-Path $modernUiRoot $uf))
            Assert-That ($uText -notmatch '\.\.\.') "Triple-dot ellipsis forbidden in $uf; use .."
        }
        $aboutDlgText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'DoctorReportsAboutDialogs.cs'))
        Assert-That ($aboutDlgText.Contains('KitAboutModel') -and $aboutDlgText.Contains('KitAboutView.CreateCustomPage')) 'AboutDialog must render via Sza.UiKit.About.KitAboutView'
        $shellText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ModernShellWindow.cs'))
        foreach ($tok in @('OperationalDialogCoordinator', 'Dialogs.CreateAllWindowSpecs()', 'shell.dialog.new-spec', 'shell.dialog.register', 'shell.dialog.limits', 'shell.dialog.providers', 'shell.dialog.routes', 'shell.dialog.doctor', 'shell.dialog.daily-report', 'shell.dialog.problems', 'shell.dialog.dry-run', 'shell.dialog.about')) {
            Assert-That ($shellText.Contains($tok)) "ModernShellWindow.cs missing '$tok'"
        }
    }

    Run-Case '21. Context help catalog, single resolver, HelpRoute fallthrough, and help map export (CANONR-0963)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $catalog = [PQShell.Modern.Help.PqContextHelpCatalog]::Default
        Assert-That ($catalog.Topics.Count -ge 24) "Expected at least 24 help topics, got $($catalog.Topics.Count)"

        # Every registered IPqPanelModule (Wave 2-3 + appearance) resolves via Id, HelpTopicKey, and tear-off window id
        $waveDescs = [PQShell.Modern.Modules.PqModuleDescriptor]::CreateDefaultWaveDescriptors()
        foreach ($d in $waveDescs) {
            foreach ($key in @($d.Id, $d.HelpTopicKey, ('pqshell-module-' + $d.Id))) {
                Assert-That ($catalog.HelpExists($key, $null)) "HelpExists false for module key '$key'"
                $res = $catalog.Resolve($key, '')
                Assert-That ($res.Found -and $null -ne $res.Topic -and -not [string]::IsNullOrWhiteSpace($res.Topic.WhatItIsFor)) "Resolve failed for module key '$key'"
            }
        }
        foreach ($key in @('appearance', 'module.appearance', 'pqshell-module-appearance', 'ticket-workbench', 'module.ticket-workbench', 'pqshell-module-ticket-workbench', 'dependency-graph', 'module.dependency-graph', 'pqshell-module-dependency-graph', 'pqshell-main', 'pqshell-help', 'pqshell-terminal-deck', 'pqshell-console', 'module.command-log', 'command-log')) {
            Assert-That ($catalog.HelpExists($key, $null)) "HelpExists false for shell/surface key '$key'"
            $res = $catalog.Resolve($key, '')
            Assert-That ($res.Found -and $null -ne $res.Topic) "Resolve failed for shell/surface key '$key'"
        }

        # Every secondary operational dialog descriptor resolves via WindowId and HelpTopicKey
        $dlgDescs = [PQShell.Modern.Dialogs.OperationalDialogIds]::CreateAllDescriptors()
        foreach ($d in $dlgDescs) {
            foreach ($key in @($d.WindowId, $d.HelpTopicKey)) {
                Assert-That ($catalog.HelpExists($key, $null)) "HelpExists false for dialog key '$key'"
                $res = $catalog.Resolve($key, '')
                Assert-That ($res.Found -and $null -ne $res.Topic -and $res.Topic.Elements.Count -ge 3) "Resolve or elements incomplete for dialog key '$key'"
            }
        }

        # Sub-dialogs and all 5 rich surfaces resolve to valid topics
        foreach ($key in @('pq.dialog.route-row', 'pq.dialog.rater-row', 'pq.dialog.newspec-error', 'surface.markdown', 'surface.diff', 'surface.chart', 'surface.image', 'surface.terminal')) {
            Assert-That ($catalog.HelpExists($key, $null)) "HelpExists false for '$key'"
        }

        # Sza.UiKit.Rows.HelpRoute fallthrough guard: synthetic concatenated <window>.<page> probes must return false
        Assert-That (-not $catalog.HelpExists('pqshell-main.module.project-workspace', $null)) 'Synthetic <window>.<page> probe must return false'
        Assert-That (-not $catalog.HelpExists('dialog.provider-limits.dialog.provider-limits', $null)) 'Duplicate concatenated probe must return false'
        Assert-That (-not $catalog.HelpExists('does-not-exist', $null)) 'Unknown surface id must return false'

        # CONTEXT-HELP 0.3 item K: help button self-anchors clear to page top; valid anchors survive
        $selfRes = $catalog.Resolve('module.project-workspace', 'help-button')
        Assert-That ($selfRes.Found -and $selfRes.Anchor -eq '') "Expected self-anchor stripped to '', got '$($selfRes.Anchor)'"
        $selfRes2 = $catalog.Resolve('module.project-workspace', 'help')
        Assert-That ($selfRes2.Found -and $selfRes2.Anchor -eq '') 'Expected anchor "help" stripped to page top'
        $validRes = $catalog.Resolve('module.project-workspace', 'hold-release')
        Assert-That ($validRes.Found -and $validRes.Anchor -eq 'hold-release') "Expected valid anchor 'hold-release', got '$($validRes.Anchor)'"

        # Help map JSON export matches CONTEXT-HELP schemaVersion 1 and reasons every inherit/none row
        $mapObj = $catalog.ExportHelpMapJson() | ConvertFrom-Json
        Assert-That ($mapObj.schemaVersion -eq 1 -and $mapObj.index -eq 'pqshell-main') 'Help map schemaVersion or index mismatch'
        Assert-That (@($mapObj.surfaces).Count -ge 40) "Expected >= 40 help map entries, got $(@($mapObj.surfaces).Count)"
        foreach ($row in $mapObj.surfaces) {
            if ($row.form -in @('inherit', 'none')) {
                Assert-That (-not [string]::IsNullOrWhiteSpace($row.reason)) "Help map row '$($row.id)' ($($row.form)) missing reason"
            }
        }
    }

    Run-Case '22. Operator help topics, house text style, Markdown viewer scroll, and offline HTML fallback (CANONR-0963)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        $catalog = [PQShell.Modern.Help.PqContextHelpCatalog]::Default
        $mdCtrl = [PQShell.Modern.Surfaces.MarkdownSurfaceController]::new('help-test', 'Help Test')

        # Check all Help/*.cs files are pure .NET, zero hex literals, and follow house text style
        $helpFiles = @(Get-ChildItem -LiteralPath (Join-Path $modernRoot 'Help') -Filter '*.cs' -File)
        Assert-That ($helpFiles.Count -eq 3) "Expected 3 pure-.NET files under modern/Help/, found $($helpFiles.Count)"
        foreach ($hf in $helpFiles) {
            $raw = [IO.File]::ReadAllText($hf.FullName)
            Assert-That ($raw -notmatch '(?m)^\s*using\s+(?:System\.Windows|Sza\.UiKit)\b') "Pure-.NET file $($hf.Name) must not import WPF/Sza.UiKit"
            Assert-That ($raw -notmatch '"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"') "Raw hex color string forbidden in $($hf.Name)"
            Assert-That ($raw -notmatch '\.\.\.') "Triple-dot ellipsis forbidden in $($hf.Name); use .."
            Assert-That ($raw -notmatch '[\u2013\u2014]') "Em/en-dash forbidden in $($hf.Name); use plain hyphen -"
        }

        # Every topic renders parseable Markdown with headings, steps, elements, and cross-link to index
        foreach ($topic in $catalog.Topics) {
            $md = $topic.RenderMarkdown($catalog)
            Assert-That ($md -notmatch '\.\.\.' -and $md -notmatch '[\u2013\u2014]') "House style violation in rendered Markdown for '$($topic.TopicId)'"
            $mdCtrl.LoadMarkdown($md)
            Assert-That ($mdCtrl.Document.HeadingCount -ge 3) "Topic '$($topic.TopicId)' Markdown missing expected headings"
            if ($topic.TopicId -ne 'pqshell-main') {
                Assert-That ($md.Contains('(help:pqshell-main)')) "Topic '$($topic.TopicId)' must cross-link back to help index"
            }
            if ($topic.Elements.Count -gt 0) {
                $firstAnchor = $topic.Elements[0].AnchorId
                Assert-That ($mdCtrl.ScrollToText($firstAnchor)) "ScrollToText failed for anchor '$firstAnchor' in '$($topic.TopicId)'"
            }
        }

        # Spot-check required operator guidance coverage across overview and key modules
        $indexMd = $catalog.GetTopic('pqshell-main').RenderMarkdown($catalog)
        foreach ($term in @('Navigation sections', 'status strip', 'column', 'density', 'Theme', 'High Contrast', 'F1', 'Pause')) {
            Assert-That ($indexMd -match [regex]::Escape($term)) "Overview help topic missing '$term'"
        }

        # Offline HTML fallback generates zero-network, no-script, accessible HTML5 pages with valid local links
        $htmlDir = Join-Path $scratch 'offline-help'
        $written = [PQShell.Modern.Help.PqContextHelpHtmlRenderer]::WriteOfflineHtmlSet($catalog, $htmlDir, 'Dark', '2026.12.25')
        Assert-That ($written.Count -eq $catalog.Topics.Count) 'WriteOfflineHtmlSet did not emit every topic'
        foreach ($kv in $written.GetEnumerator()) {
            $html = [IO.File]::ReadAllText($kv.Value)
            Assert-That ($html.Contains('<meta name="referrer" content="no-referrer">')) "Missing no-referrer in $($kv.Key)"
            Assert-That ($html.Contains('<meta name="robots" content="noindex">')) "Missing noindex in $($kv.Key)"
            Assert-That ($html.Contains('data-theme="dark"')) "Missing dark theme attribute in $($kv.Key)"
            Assert-That ($html.Contains('prefers-color-scheme: dark')) "Missing dark media query in $($kv.Key)"
            Assert-That ($html.Contains('forced-colors: active')) "Missing forced-colors query in $($kv.Key)"
            Assert-That ($html.Contains('<details class="el"')) "Missing native <details> entries in $($kv.Key)"
            Assert-That ($html -notmatch '<script\b') "Offline HTML must contain zero <script> tags in $($kv.Key)"
            Assert-That ($html -notmatch 'https?://') "Offline HTML must contain zero remote URLs in $($kv.Key)"
            Assert-That ($html -notmatch '\.\.\.') "Triple-dot ellipsis forbidden in offline HTML for $($kv.Key)"
            foreach ($m in [regex]::Matches($html, 'href="([^"#]+)"')) {
                $href = $m.Groups[1].Value
                Assert-That (Test-Path -LiteralPath (Join-Path $htmlDir $href) -PathType Leaf) "Broken local help link '$href' in $($kv.Key)"
            }
        }
        $fileUri = [PQShell.Modern.Help.PqContextHelpHtmlRenderer]::BuildFileUri($written['module.project-workspace'], 'hold-release')
        Assert-That ($fileUri.StartsWith('file:///') -and $fileUri.EndsWith('#hold-release')) "BuildFileUri mismatch: $fileUri"
    }

    Run-Case '23. PqKitHost, ContextHelpWindow, shell F1 command, and Sza.UiKit HelpSurface/HelpId coverage (CANONR-0963)' {
        $hostText = [IO.File]::ReadAllText($hostPath)
        Assert-That ($hostText.Contains('HelpCatalog.HelpExists(surfaceId, anchor)')) 'PqKitHost.HelpExists must delegate to HelpCatalog'
        Assert-That ($hostText.Contains('HelpOpener') -and $hostText.Contains('OpenOfflineFallback(')) 'PqKitHost.OpenHelp must invoke HelpOpener with offline HTML fallback'
        Assert-That (-not $hostText.Contains('HelpExists(string surfaceId, string anchor) => false')) 'PqKitHost.HelpExists stub must be replaced'

        $helpWinPath = Join-Path $modernUiRoot 'ContextHelpWindow.cs'
        Assert-That (Test-Path -LiteralPath $helpWinPath -PathType Leaf) 'Missing Ui/ContextHelpWindow.cs'
        $helpWinText = [IO.File]::ReadAllText($helpWinPath)
        foreach ($tok in @('class ContextHelpWindow', 'MarkdownViewerHost', 'KitApp.OpenWindow(', 'Modal = false', 'CloseOnEscape = true', 'LinkActivated', 'help.back', 'help.index', 'help.open-html', 'OpenOfflineFallback(')) {
            Assert-That ($helpWinText.Contains($tok)) "ContextHelpWindow.cs missing '$tok'"
        }
        Assert-That ($helpWinText -notmatch '\.\.\.' -and $helpWinText -notmatch '[\u2013\u2014]') 'House style violation in ContextHelpWindow.cs'

        $shellText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ModernShellWindow.cs'))
        foreach ($tok in @('new ContextHelpWindow(Host)', 'Host.HelpOpener =', 'HelpWindow.CreateWindowSpec()', 'shell.help', 'Shortcut = "F1"', 'Glyph = "app.help"')) {
            Assert-That ($shellText.Contains($tok)) "ModernShellWindow.cs missing '$tok'"
        }

        # Every WindowSpec file sets HelpSurface and PageNode.HelpId
        $windowSpecFiles = @(
            'Ui\ModernShellWindow.cs',
            'Modules\IPqPanelModule.cs',
            'Ui\BootstrapShellSpec.cs',
            'Ui\CommandLogConsoleHost.cs',
            'Ui\ProviderLimitsWindow.cs',
            'Ui\ProvidersAndRoutesWindows.cs',
            'Ui\NewSpecAndRegisterDialogs.cs',
            'Ui\DoctorReportsAboutDialogs.cs',
            'Ui\ContextHelpWindow.cs',
            'Terminal\SessionDeckWindow.cs',
            'Terminal\FloatingTabWindow.cs',
            'Ui\TicketWorkbenchModule.cs'
        )
        foreach ($rel in $windowSpecFiles) {
            $txt = [IO.File]::ReadAllText((Join-Path $modernRoot $rel))
            Assert-That ($txt.Contains('HelpSurface =')) "$rel missing HelpSurface assignment"
            Assert-That ($txt.Contains('HelpId =')) "$rel missing PageNode.HelpId assignment"
        }

        # Verify every ReportDialog and EditorDialog across modern/Ui/ assigns HelpSurface
        $dlgSrcs = @(
            (Join-Path $modernUiRoot 'DoctorReportsAboutDialogs.cs'),
            (Join-Path $modernUiRoot 'NewSpecAndRegisterDialogs.cs'),
            (Join-Path $modernUiRoot 'ProvidersAndRoutesWindows.cs')
        )
        $expectedHelpSurfaceCounts = @{
            'DoctorReportsAboutDialogs.cs' = 6
            'NewSpecAndRegisterDialogs.cs' = 5
            'ProvidersAndRoutesWindows.cs' = 4
        }
        foreach ($dp in $dlgSrcs) {
            $name = [IO.Path]::GetFileName($dp)
            $txt = [IO.File]::ReadAllText($dp)
            $hits = @([regex]::Matches($txt, '\bHelpSurface\s*=')).Count
            Assert-That ($hits -ge $expectedHelpSurfaceCounts[$name]) "$name has $hits HelpSurface assignments, expected >= $($expectedHelpSurfaceCounts[$name])"
        }

        # Verify PqKitStrings & PqKitGlyphs expose F1 tip and app.help glyph, and vendored Sza.UiKit exposes HelpRoute/ShellKeys/KitDialog
        $stringsText = [IO.File]::ReadAllText($stringsPath)
        $glyphText = [IO.File]::ReadAllText($glyphsPath)
        Assert-That ($stringsText -match '\["PageHelpTip"\]\s*=\s*"Page help \(F1\)"') 'PqKitStrings.PageHelpTip override must include (F1)'
        Assert-That (Test-PqGlyphAvailable -GlyphId 'app.help' -PqKitGlyphsText $glyphText -UiKitSupport $uikitSupport) 'Missing app.help glyph in PqKitGlyphs.cs / KitGlyphPack.Default'

        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($nupkgPath)
        try {
            $dllEntry = $zip.GetEntry('lib/net10.0-windows7.0/Sza.UiKit.dll')
            Assert-That ($null -ne $dllEntry) 'Missing Sza.UiKit.dll inside vendored nupkg'
            $ms = [IO.MemoryStream]::new()
            $stream = $dllEntry.Open()
            try { $stream.CopyTo($ms) } finally { $stream.Dispose() }
            $dllText = [Text.Encoding]::ASCII.GetString($ms.ToArray())
            foreach ($sym in @('HelpRoute', 'PageHelpId', 'ShellKeys', 'HasHelp', 'OpenDialog', 'OnDialogPreviewKeyDown')) {
                Assert-That ($dllText.Contains($sym)) "Vendored Sza.UiKit.dll missing symbol '$sym'"
            }
        }
        finally {
            $zip.Dispose()
        }
    }

    Run-Case '24. Terminal Deck shell wiring, Terminal settings defaults/round-trip, and zero-port/zero-hex guards (CANONR-0987)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        # Verify ModernUiStateStore Terminal settings defaults, persistence round-trip, and backward compatibility.
        $tsRoot = Join-Path $scratch 'terminal-settings-state'
        $null = [IO.Directory]::CreateDirectory($tsRoot)
        [IO.File]::WriteAllText((Join-Path $tsRoot 'modern-ui-state.json'), '{"SchemaVersion":1,"Theme":"Light"}')
        $loaded = [PQShell.Modern.State.ModernUiStateStore]::Load($tsRoot)
        Assert-That (-not $loaded.HostWorkersInDeck -and $loaded.TerminalScrollbackLines -eq 10000 -and $loaded.TerminalWaitingInputAlerts -and $loaded.TerminalWaitingInputChime) `
            'Older modern-ui-state.json must default HostWorkersInDeck=false, Scrollback=10000, Alerts=true, Chime=true'

        $loaded.HostWorkersInDeck = $false
        $loaded.TerminalScrollbackLines = 25000
        $loaded.TerminalWaitingInputAlerts = $false
        $loaded.TerminalWaitingInputChime = $false
        [PQShell.Modern.State.ModernUiStateStore]::Save($loaded, $tsRoot)
        $reloaded = [PQShell.Modern.State.ModernUiStateStore]::Load($tsRoot)
        Assert-That (-not $reloaded.HostWorkersInDeck -and $reloaded.TerminalScrollbackLines -eq 25000 -and -not $reloaded.TerminalWaitingInputAlerts -and -not $reloaded.TerminalWaitingInputChime) `
            'Terminal settings round-trip mismatch in modern-ui-state.json'

        # Verify registry, shell, host, and appearance settings wiring.
        $regText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'))
        Assert-That ($regText.Contains('PqSurfaceIds.TerminalDeck => CreateTerminalDeckModule') -and $regText.Contains('WorkerLaunchPolicy')) `
            'PqModuleRegistry must mount TerminalDeckModule and expose WorkerLaunchPolicy'

        $shellText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ModernShellWindow.cs'))
        foreach ($tok in @('TerminalDeckModule', 'TerminalSurfaceHost', 'WorkerLaunchPolicy', 'AttachTerminalSessionMirror')) {
            Assert-That ($shellText.Contains($tok)) "ModernShellWindow.cs missing '$tok'"
        }

        $bootText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'BootstrapShellSpec.cs'))
        foreach ($tok in @('terminal-settings', 'terminal.host-workers-in-deck', 'terminal.scrollback-lines', 'terminal.waiting-input-alerts', 'terminal.waiting-input-chime')) {
            Assert-That ($bootText.Contains($tok)) "BootstrapShellSpec.cs missing '$tok'"
        }

        $hostText = [IO.File]::ReadAllText($hostPath)
        foreach ($tok in @('HostWorkersInDeck', 'TerminalScrollbackLines', 'TerminalWaitingInputAlerts', 'TerminalWaitingInputChime', 'TerminalSettingsChanged')) {
            Assert-That ($hostText.Contains($tok)) "PqKitHost.cs missing '$tok'"
        }

        # Verify zero listening network ports (invariant 11) and zero raw hex color strings across modern/Terminal/*.cs.
        $rxNet = [regex]::new('System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bWebListener\b|\bIPEndPoint\b|\bIPAddress\b|\bSocket\b')
        $rxHex = [regex]::new('"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        $termFiles = @(Get-ChildItem -LiteralPath (Join-Path $modernRoot 'Terminal') -Filter '*.cs' -File)
        Assert-That ($termFiles.Count -ge 25) "Expected >=25 files under modern/Terminal/, found $($termFiles.Count)"
        foreach ($tf in $termFiles) {
            $code = Remove-CsCommentsAndStrings ([IO.File]::ReadAllText($tf.FullName))
            Assert-That (-not $rxNet.IsMatch($code)) "Network listener/socket API forbidden in $($tf.Name)"
            Assert-That (-not $rxHex.IsMatch($code)) "Raw hex color string forbidden in $($tf.Name)"
        }
    }

    Run-Case '25. Opt-in -Modern/-SideBySide shortcut cutover, UI-01..UI-54 conformance record, and stage verifier wiring (CANONR-0964)' {
        $shortcutPs1 = Join-Path $guiRoot 'install-gui-shortcut.ps1'
        Assert-That (Test-Path -LiteralPath $shortcutPs1 -PathType Leaf) 'Missing gui/install-gui-shortcut.ps1'

        $scDeploy = Join-Path $scratch 'shortcut-delivery'
        $null = [IO.Directory]::CreateDirectory($scDeploy)
        $fakeLegacy = Join-Path $scDeploy 'PQShell.exe'
        $fakeModern = Join-Path $scDeploy 'PQShellModern.exe'
        [IO.File]::WriteAllBytes($fakeLegacy, [byte[]](0x4D, 0x5A))
        [IO.File]::WriteAllBytes($fakeModern, [byte[]](0x4D, 0x5A))
        $expectedLegacy = [IO.Path]::GetFullPath($fakeLegacy)
        $expectedModern = [IO.Path]::GetFullPath($fakeModern)

        $env:SZA_DELIVERY_ROOT = $scDeploy

        # Default -DryRun -> legacy PQ Control Panel.lnk
        $outDef = (@(& $shortcutPs1 -DryRun *>&1 | ForEach-Object { "$_" }) -join "`n")
        Assert-That ($outDef.Contains('PQ Control Panel.lnk') -and $outDef.Contains("-> $expectedLegacy")) "Default shortcut mismatch: $outDef"

        # -Modern -DryRun -> PQ Control Panel.lnk -> modern + fallback PQ Control Panel (Legacy).lnk -> legacy
        $outMod = (@(& $shortcutPs1 -Modern -DryRun *>&1 | ForEach-Object { "$_" }) -join "`n")
        Assert-That ($outMod.Contains('PQ Control Panel.lnk') -and $outMod.Contains("-> $expectedModern") -and
                     $outMod.Contains('PQ Control Panel (Legacy).lnk') -and $outMod.Contains("-> $expectedLegacy")) "Modern cutover + fallback mismatch: $outMod"

        # -SideBySide -DryRun and -Modern -SideBySide -DryRun -> PQ Control Panel (Modern).lnk only
        $outSxs = (@(& $shortcutPs1 -SideBySide -DryRun *>&1 | ForEach-Object { "$_" }) -join "`n")
        Assert-That ($outSxs.Contains('PQ Control Panel (Modern).lnk') -and $outSxs.Contains("-> $expectedModern") -and
                     -not $outSxs.Contains('PQ Control Panel.lnk ->')) "SideBySide shortcut mismatch: $outSxs"

        $outModSxs = (@(& $shortcutPs1 -Modern -SideBySide -DryRun *>&1 | ForEach-Object { "$_" }) -join "`n")
        Assert-That ($outModSxs.Contains('PQ Control Panel (Modern).lnk') -and $outModSxs.Contains("-> $expectedModern") -and
                     -not $outModSxs.Contains('PQ Control Panel (Legacy).lnk')) "Modern+SideBySide mismatch: $outModSxs"

        # -Modern -SideBySide -Remove -DryRun must succeed without touching legacy shortcut
        $global:LASTEXITCODE = 0
        $null = @(& $shortcutPs1 -Modern -SideBySide -Remove -DryRun *>&1 | ForEach-Object { "$_" })
        Assert-That (($null -eq $LASTEXITCODE) -or ([int]$LASTEXITCODE -eq 0)) "SideBySide -Remove -DryRun exited $LASTEXITCODE"

        # Missing PQShellModern.exe exits 2 (isolated copy in scratch so local tmp\publish is absent and live Desktop is untouched)
        $emptyDeploy = Join-Path $scratch 'shortcut-missing-modern'
        $scIsoDir = Join-Path $scratch 'iso-gui'
        $scIsoLib = Join-Path $scratch 'lib'
        $null = [IO.Directory]::CreateDirectory($emptyDeploy)
        $null = [IO.Directory]::CreateDirectory($scIsoDir)
        $null = [IO.Directory]::CreateDirectory($scIsoLib)
        Copy-Item -LiteralPath $shortcutPs1 -Destination (Join-Path $scIsoDir 'install-gui-shortcut.ps1') -Force
        Copy-Item -LiteralPath (Join-Path $harnessRoot 'lib\filedo-cli.ps1') -Destination (Join-Path $scIsoLib 'filedo-cli.ps1') -Force
        $env:SZA_DELIVERY_ROOT = $emptyDeploy
        $missCode = 0
        try {
            $global:LASTEXITCODE = 0
            $null = @(& (Join-Path $scIsoDir 'install-gui-shortcut.ps1') -SideBySide -DryRun -ErrorAction SilentlyContinue 2>$null)
            $missCode = $LASTEXITCODE
        } catch {
            $missCode = 2
        }
        $env:SZA_DELIVERY_ROOT = $scDeploy
        Assert-That ($missCode -eq 2) "Expected exit 2 when PQShellModern.exe is missing, got $missCode"

        # Verify CONFORMANCE.md covers all 54 rows UI-01..UI-54 and carries zero drive-letter catalog paths
        $confPath = Join-Path $modernRoot 'CONFORMANCE.md'
        Assert-That (Test-Path -LiteralPath $confPath -PathType Leaf) 'Missing modern/CONFORMANCE.md'
        $confText = [IO.File]::ReadAllText($confPath)
        for ($i = 1; $i -le 54; $i++) {
            $id = 'UI-' + $i.ToString('00')
            Assert-That ($confText.Contains("``$id``")) "CONFORMANCE.md missing row $id"
        }
        Assert-That ($confText -notmatch '[A-Za-z]:\\Contracts|[A-Za-z]:/Contracts') 'CONFORMANCE.md must not contain catalog drive-letter paths'

        # Verify Stage verification harness files and Program.cs wiring
        $stageCs = Join-Path $modernRoot 'Stage\StageVerifyRunner.cs'
        $stagePs1 = Join-Path $modernRoot 'Stage\Run-StageVerify.ps1'
        $progText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Program.cs'))
        Assert-That ((Test-Path -LiteralPath $stageCs -PathType Leaf) -and (Test-Path -LiteralPath $stagePs1 -PathType Leaf)) 'Missing StageVerifyRunner.cs or Run-StageVerify.ps1'
        Assert-That ($progText.Contains('StageVerifyRunner.ShouldRun') -and $progText.Contains('StageVerifyRunner.Run')) 'Program.cs must wire StageVerifyRunner'

        # Verify StageVerifyRunner subtracts FrameworkElement.Margin from DesiredSize (CANONR-1464)
        $stageCode = Remove-CsCommentsAndStrings ([IO.File]::ReadAllText($stageCs))
        Assert-That ($stageCode.Contains('ComputeTextBlockContentOverflow(') -and $stageCode.Contains('tb.Margin') -and
                     $stageCode.Contains('margin.Left') -and $stageCode.Contains('margin.Top') -and
                     $stageCode.Contains('margin.Right') -and $stageCode.Contains('margin.Bottom') -and
                     $stageCode.Contains('tb.DesiredSize')) `
            'StageVerifyRunner.cs must call ComputeTextBlockContentOverflow with tb.DesiredSize and tb.Margin'
        Assert-That ((-not $stageCode.Contains('desired.Width - tb.ActualWidth')) -and
                     (-not $stageCode.Contains('desired.Height - tb.ActualHeight'))) `
            'StageVerifyRunner.cs must not subtract tb.ActualWidth/ActualHeight directly from DesiredSize'

        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"
        $probeType = [PQShell.Modern.Stage.StageVerifyMathProbe]
        $rIdle = $probeType::ComputeTextBlockContentOverflow(25, 28, 0, 0, 0, 8, 318, 20)
        Assert-That ($rIdle.Item1 -eq 25 -and $rIdle.Item2 -eq 20 -and $rIdle.Item3 -le 2.5 -and $rIdle.Item4 -eq 0) "Idle row should not clip: $rIdle"
        $rQueue = $probeType::ComputeTextBlockContentOverflow(105, 32, 0, 8, 0, 8, 318, 16)
        Assert-That ($rQueue.Item1 -eq 105 -and $rQueue.Item2 -eq 16 -and $rQueue.Item3 -le 2.5 -and $rQueue.Item4 -eq 0) "Next queued tickets row should not clip: $rQueue"
        $rVClip = $probeType::ComputeTextBlockContentOverflow(25, 28, 0, 0, 0, 8, 318, 14)
        Assert-That ($rVClip.Item2 -eq 20 -and $rVClip.Item4 -eq 6) "Genuine vertical clip with margin must report overflow 6: $rVClip"
        $rHClip = $probeType::ComputeTextBlockContentOverflow(120, 16, 0, 0, 0, 0, 80, 16)
        Assert-That ($rHClip.Item3 -eq 40) "Genuine horizontal clip without margin must report overflow 40: $rHClip"
        $rHChip = $probeType::ComputeTextBlockContentOverflow(58, 16, 0, 0, 8, 0, 50, 16)
        Assert-That ($rHChip.Item1 -eq 50 -and $rHChip.Item3 -eq 0 -and $rHChip.Item4 -eq 0) "Horizontal margin chip label should not clip: $rHChip"
        $rNegTop = $probeType::ComputeTextBlockContentOverflow(100, 19, 0, -1, 0, 0, 100, 20)
        Assert-That ($rNegTop.Item2 -eq 20 -and $rNegTop.Item4 -eq 0) "Negative top margin must expand content height to 20: $rNegTop"
        $rClamp = $probeType::ComputeTextBlockContentOverflow(4, 4, 8, 8, 0, 0, 4, 4)
        Assert-That ($rClamp.Item1 -eq 0 -and $rClamp.Item2 -eq 0) "Content dimensions must clamp at zero: $rClamp"

        # Verify Project Workspace keeps ToolsInHeader = false and StageVerifyRunner catches wrapped page titles (CANONR-1465)
        $projectsCode = Remove-CsCommentsAndStrings ([IO.File]::ReadAllText((Join-Path $modernUiRoot 'Panels\ProjectsPanelModule.cs')))
        $buildPageMatch = [regex]::Match($projectsCode, '(?s)private PageContent BuildPage\(string contextKey\).*?\r?\n        \}')
        Assert-That $buildPageMatch.Success 'ProjectsPanelModule.cs must define BuildPage(string contextKey)'
        Assert-That ($buildPageMatch.Value -match '\bToolsInHeader\s*=\s*false\b' -and $buildPageMatch.Value -notmatch '\bToolsInHeader\s*=\s*true\b') `
            'ProjectsPanelModule.BuildPage must set ToolsInHeader = false so the page title stays on one line at 1200 px'

        $stageRaw = [IO.File]::ReadAllText($stageCs)
        Assert-That ($stageCode.Contains('EvaluatePageTitleWrapping(') -and $stageCode.Contains('AutomationProperties.GetAutomationId(') -and
                     $stageRaw.Contains('"PART_Title"') -and $stageRaw.Contains('"page-title"')) `
            'StageVerifyRunner.cs must check wrapped page titles by PART_Title and page-title using EvaluatePageTitleWrapping'

        $tCompact1 = $probeType::EvaluatePageTitleWrapping(15, 20, 20)
        Assert-That (-not $tCompact1.Item1) "1-line compact title should not flag wrapped: $tCompact1"
        $tSlack1 = $probeType::EvaluatePageTitleWrapping(15, 20, 22)
        Assert-That (-not $tSlack1.Item1) "1-line title with rounding slack should not flag wrapped: $tSlack1"
        $tWrap2 = $probeType::EvaluatePageTitleWrapping(15, 20, 40)
        Assert-That $tWrap2.Item1 "2-line wrapped title must flag wrapped: $tWrap2"
        $tSqueezed = $probeType::EvaluatePageTitleWrapping(15, 20, 180)
        Assert-That $tSqueezed.Item1 "Squeezed vertical title must flag wrapped: $tSqueezed"
        $tScale1 = $probeType::EvaluatePageTitleWrapping(22.5, 30, 30)
        Assert-That (-not $tScale1.Item1) "150% text scale 1-line title should not flag wrapped: $tScale1"
        $tScale2 = $probeType::EvaluatePageTitleWrapping(22.5, 30, 60)
        Assert-That $tScale2.Item1 "150% text scale 2-line title must flag wrapped: $tScale2"
        $tNan1 = $probeType::EvaluatePageTitleWrapping(15, [double]::NaN, 20)
        Assert-That (-not $tNan1.Item1) "NaN LineHeight 1-line title should not flag wrapped: $tNan1"
        $tNan2 = $probeType::EvaluatePageTitleWrapping(15, [double]::NaN, 40)
        Assert-That $tNan2.Item1 "NaN LineHeight 2-line title must flag wrapped: $tNan2"
    }

    Run-Case '26. Worker Observatory shell wiring, tear-off spec, state round-trip defaults, F1 help anchors, and W2/W3/W8 guard (CANONR-1017)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        # State backward-compatible defaults, normalization, and round-trip in modern-ui-state.json
        $obsRoot = Join-Path $scratch 'observatory-settings-state'
        $null = [IO.Directory]::CreateDirectory($obsRoot)
        [IO.File]::WriteAllText((Join-Path $obsRoot 'modern-ui-state.json'), '{"SchemaVersion":1,"Theme":"Light"}')
        $obsLoaded = [PQShell.Modern.State.ModernUiStateStore]::Load($obsRoot)
        Assert-That (-not $obsLoaded.ObservatoryRawDetailsDefault -and
                     -not $obsLoaded.ObservatoryRecentStripCollapsed -and
                     $obsLoaded.ObservatoryQuietWarningSeconds -eq 180 -and
                     $obsLoaded.ObservatoryViewMode -ceq 'tiles') `
            'Older modern-ui-state.json must default ObservatoryRawDetailsDefault=false, ObservatoryRecentStripCollapsed=false, ObservatoryQuietWarningSeconds=180, ObservatoryViewMode=tiles'

        $obsStoreType = [PQShell.Modern.State.ModernUiStateStore]
        Assert-That ($obsStoreType::NormalizeObservatoryQuietWarningSeconds(0) -eq 180 -and
                     $obsStoreType::NormalizeObservatoryQuietWarningSeconds(5) -eq 15 -and
                     $obsStoreType::NormalizeObservatoryQuietWarningSeconds(9999) -eq 3600 -and
                     $obsStoreType::NormalizeObservatoryViewMode('invalid') -ceq 'tiles' -and
                     $obsStoreType::NormalizeObservatoryViewMode('WORKERS') -ceq 'workers' -and
                     $obsStoreType::NormalizeObservatoryViewMode('RECENT-PASSES') -ceq 'recent-passes') `
            'Observatory normalization bounds or view-mode mapping mismatch'

        $obsLoaded.ObservatoryRawDetailsDefault = $true
        $obsLoaded.ObservatoryRecentStripCollapsed = $true
        $obsLoaded.ObservatoryQuietWarningSeconds = 300
        $obsLoaded.ObservatoryViewMode = 'workers'
        [PQShell.Modern.State.ModernUiStateStore]::Save($obsLoaded, $obsRoot)
        $obsReloaded = [PQShell.Modern.State.ModernUiStateStore]::Load($obsRoot)
        Assert-That ($obsReloaded.ObservatoryRawDetailsDefault -and
                     $obsReloaded.ObservatoryRecentStripCollapsed -and
                     $obsReloaded.ObservatoryQuietWarningSeconds -eq 300 -and
                     $obsReloaded.ObservatoryViewMode -ceq 'workers') `
            'Observatory settings round-trip mismatch in modern-ui-state.json'

        # Live F1 help catalog resolution, anchors, and house text style
        $catalog = [PQShell.Modern.Help.PqContextHelpCatalog]::Default
        $res = $catalog.Resolve('module.worker-observatory', '')
        Assert-That ($res.Found -and $null -ne $res.Topic -and $res.Topic.Title -ceq 'Worker Observatory') 'Help topic module.worker-observatory missing or title mismatch'
        foreach ($anchor in @('tile-wall', 'expand-filters', 'stall-warnings', 'recently-finished', 'empty-state', 'table-views')) {
            $aRes = $catalog.Resolve('module.worker-observatory', $anchor)
            Assert-That ($aRes.Found -and $aRes.Anchor -ceq $anchor) "Help anchor '$anchor' did not resolve on module.worker-observatory"
        }
        $obsMd = $res.Topic.RenderMarkdown($catalog)
        Assert-That ($obsMd -notmatch '\.\.\.' -and $obsMd -notmatch '[\u2013\u2014]') 'House text style violation in module.worker-observatory rendered Markdown'

        # Module, registry, shell, host, appearance settings, and glyphs wiring
        $obsDir = Join-Path $modernRoot 'Observatory'
        $panelPath = Join-Path $obsDir 'WorkerObservatoryPanelModule.cs'
        Assert-That (Test-Path -LiteralPath $panelPath -PathType Leaf) 'Missing Observatory/WorkerObservatoryPanelModule.cs'
        $panelText = [IO.File]::ReadAllText($panelPath)
        foreach ($tok in @('class WorkerObservatoryPanelModule : IPqPanelModule', 'PqModuleHostMode.TearOffWindow', 'WindowKind.SinglePage', 'Modal = false', 'HelpSurface = HelpTopicKey', 'HelpId = HelpTopicKey', 'Live Observatory', 'Active Workers', 'Recent Passes', 'public IWorkerObservatoryFeed Feed')) {
            Assert-That ($panelText.Contains($tok)) "WorkerObservatoryPanelModule.cs missing '$tok'"
        }

        $regText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'))
        foreach ($tok in @('PqSurfaceIds.WorkerObservatory => CreateWorkerObservatoryModule', 'WorkerObservatoryModule', 'WorkerObservatoryFeed')) {
            Assert-That ($regText.Contains($tok)) "PqModuleRegistry.cs missing '$tok'"
        }

        $shellText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ModernShellWindow.cs'))
        foreach ($tok in @('BuildObservatoryNavigationHooks()', 'OpenTicketWorkbenchHandler', 'FallbackOpenSpecHandler', 'OpenCodeChangesDiffHandler', 'OpenProjectWorkspaceHandler', 'StartWorkerHandler', 'FallbackStartWorkerHandler', 'IWorkerObservatoryFeed? WorkerObservatoryFeed')) {
            Assert-That ($shellText.Contains($tok)) "ModernShellWindow.cs missing '$tok'"
        }

        $hostText = [IO.File]::ReadAllText($hostPath)
        foreach ($tok in @('ObservatorySettingsChanged', 'SetObservatoryRawDetailsDefault', 'SetObservatoryRecentStripCollapsed', 'SetObservatoryQuietWarningSeconds', 'SetObservatoryViewMode')) {
            Assert-That ($hostText.Contains($tok)) "PqKitHost.cs missing '$tok'"
        }

        $bootText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'BootstrapShellSpec.cs'))
        foreach ($tok in @('observatory-settings', 'observatory.view-mode', 'observatory.raw-details', 'observatory.recent-strip-collapsed', 'observatory.quiet-warning-seconds')) {
            Assert-That ($bootText.Contains($tok)) "BootstrapShellSpec.cs missing '$tok'"
        }

        $glyphText = [IO.File]::ReadAllText($glyphsPath)
        foreach ($g in @('action.observatory-tiles', 'action.observatory-raw', 'action.observatory-strip', 'action.observatory-expand')) {
            Assert-That ($glyphText -match "\[`"$([regex]::Escape($g))`"\]") "Missing observatory glyph '$g' in PqKitGlyphs.cs"
        }

        # Zero-hex / W2 / W3 / W8 / zero-network-port guard over modern/Observatory/ with negative self-checks
        $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
        $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
        $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
        $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
        $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')
        $rxNet = [regex]::new('System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bWebListener\b|\bIPEndPoint\b|\bIPAddress\b|\bSocket\b')

        Assert-That ($rxW2Template.IsMatch('var d = new DataTemplate();')) 'Guard self-check failed: W2-template'
        Assert-That ($rxW3Colour.IsMatch('var h = "#AABBCC";')) 'Guard self-check failed: W3-colour hex'
        Assert-That ($rxW8WinForms.IsMatch('MessageBox.Show("x");')) 'Guard self-check failed: W8-winforms'
        Assert-That ($rxNet.IsMatch('new TcpListener()')) 'Guard self-check failed: network listener'

        $obsCs = @(Get-ChildItem -LiteralPath $obsDir -Filter '*.cs' -File)
        Assert-That ($obsCs.Count -ge 16) "Expected >= 16 C# files under modern/Observatory/, got $($obsCs.Count)"
        foreach ($of in $obsCs) {
            $raw = [IO.File]::ReadAllText($of.FullName)
            $code = Remove-CsCommentsAndStrings $raw
            if ($of.Name -eq 'WorkerObservatoryPanelModule.cs') {
                Assert-That (-not $rxW2Control.IsMatch($code)) "W2-control violation in $($of.Name)"
            }
            Assert-That (-not $rxW2Template.IsMatch($code)) "W2-template violation in $($of.Name)"
            Assert-That (-not $rxW2KitStyle.IsMatch($code)) "W2-kit-style violation in $($of.Name)"
            Assert-That (-not $rxW2WinSub.IsMatch($code)) "W2-window-subclass violation in $($of.Name)"
            Assert-That (-not $rxW3Colour.IsMatch($code)) "W3-colour violation in $($of.Name)"
            Assert-That (-not $rxW8WinForms.IsMatch($code)) "W8-winforms violation in $($of.Name)"
            Assert-That (-not $rxNet.IsMatch($code)) "Network listener API forbidden in $($of.Name)"
            Assert-That (-not $raw.Contains('...')) "Triple-dot ellipsis forbidden in $($of.Name); use .."
        }
    }

    Run-Case '27. Telemetry Observability & Agent-Chat shell wiring, tear-off spec, state round-trip, F1 help anchors, glyphs, and W2/W3/W8 guard (CANONR-1058)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        # State backward-compatible defaults, normalization, and round-trip in modern-ui-state.json
        $telRoot = Join-Path $scratch 'telemetry-settings-state'
        $null = [IO.Directory]::CreateDirectory($telRoot)
        [IO.File]::WriteAllText((Join-Path $telRoot 'modern-ui-state.json'), '{"SchemaVersion":1,"Theme":"Dark"}')
        $telLoaded = [PQShell.Modern.State.ModernUiStateStore]::Load($telRoot)
        Assert-That ($telLoaded.TelemetryDefaultWindow -ceq '7d' -and
                     $telLoaded.TelemetryActiveTab -ceq 'trends' -and
                     $telLoaded.TelemetryCompareBy -ceq 'canon' -and
                     $telLoaded.TelemetryChatRepo -ceq '') `
            'Older modern-ui-state.json must default TelemetryDefaultWindow=7d, TelemetryActiveTab=trends, TelemetryCompareBy=canon, TelemetryChatRepo=empty'

        $telStoreType = [PQShell.Modern.State.ModernUiStateStore]
        Assert-That ($telStoreType::NormalizeTelemetryDefaultWindow('invalid') -ceq '7d' -and
                     $telStoreType::NormalizeTelemetryDefaultWindow(' 24H ') -ceq '24h' -and
                     $telStoreType::NormalizeTelemetryDefaultWindow('last30days') -ceq '30d' -and
                     $telStoreType::NormalizeTelemetryDefaultWindow('ALLTIME') -ceq 'all' -and
                     $telStoreType::NormalizeTelemetryActiveTab('invalid') -ceq 'trends' -and
                     $telStoreType::NormalizeTelemetryActiveTab('circuit-breakers') -ceq 'breakers' -and
                     $telStoreType::NormalizeTelemetryActiveTab('CROSS-AUDIT') -ceq 'audit' -and
                     $telStoreType::NormalizeTelemetryActiveTab('agent-chat') -ceq 'chat' -and
                     $telStoreType::NormalizeTelemetryActiveTab('passes') -ceq 'recent-passes' -and
                     $telStoreType::NormalizeTelemetryCompareBy('invalid') -ceq 'canon' -and
                     $telStoreType::NormalizeTelemetryCompareBy('plugin-version') -ceq 'plugin' -and
                     $telStoreType::NormalizeTelemetryCompareBy('PROVIDER') -ceq 'agent' -and
                     $telStoreType::NormalizeTelemetryCompareBy('complexity-band') -ceq 'complexity' -and
                     $telStoreType::NormalizeTelemetryCompareBy('project') -ceq 'repo' -and
                     $telStoreType::NormalizeTelemetryChatRepo('  alpha  ') -ceq 'alpha' -and
                     $telStoreType::NormalizeTelemetryChatRepo($null) -ceq '') `
            'Telemetry ModernUiStateStore normalization mismatch'

        $telLoaded.TelemetryDefaultWindow = '30d'
        $telLoaded.TelemetryActiveTab = 'breakers'
        $telLoaded.TelemetryCompareBy = 'model'
        $telLoaded.TelemetryChatRepo = 'alpha'
        [PQShell.Modern.State.ModernUiStateStore]::Save($telLoaded, $telRoot)
        $telReloaded = [PQShell.Modern.State.ModernUiStateStore]::Load($telRoot)
        Assert-That ($telReloaded.TelemetryDefaultWindow -ceq '30d' -and
                     $telReloaded.TelemetryActiveTab -ceq 'breakers' -and
                     $telReloaded.TelemetryCompareBy -ceq 'model' -and
                     $telReloaded.TelemetryChatRepo -ceq 'alpha') `
            'Telemetry preferences round-trip mismatch in modern-ui-state.json'

        # Live F1 help catalog resolution, anchors, required guidance terms, and house text style
        $catalog = [PQShell.Modern.Help.PqContextHelpCatalog]::Default
        $tRes = $catalog.Resolve('module.telemetry', '')
        Assert-That ($tRes.Found -and $null -ne $tRes.Topic -and $tRes.Topic.Title -ceq 'Telemetry & Agent-Chat Monitor') 'Help topic module.telemetry missing or title mismatch'
        foreach ($anchor in @('trends-cost', 'compare', 'breakers', 'cross-audit', 'agent-chat', 'web-export', 'recent-passes')) {
            $aRes = $catalog.Resolve('module.telemetry', $anchor)
            Assert-That ($aRes.Found -and $aRes.Anchor -ceq $anchor) "Help anchor '$anchor' did not resolve on module.telemetry"
        }
        $telMd = $tRes.Topic.RenderMarkdown($catalog)
        foreach ($term in @('List-price estimate', 'Unknown', 'no evidence', 'replay', 'descriptive', 'pq charts')) {
            Assert-That ($telMd.Contains($term)) "module.telemetry rendered Markdown missing '$term'"
        }
        Assert-That ($telMd -notmatch '\.\.\.' -and $telMd -notmatch '[\u2013\u2014]') 'House text style violation in module.telemetry rendered Markdown'

        # Module, registry, shell, host, descriptor, and glyphs wiring
        $telDir = Join-Path $modernRoot 'Telemetry'
        $telPanelPath = Join-Path $telDir 'TelemetryObservabilityPanelModule.cs'
        Assert-That (Test-Path -LiteralPath $telPanelPath -PathType Leaf) 'Missing Telemetry/TelemetryObservabilityPanelModule.cs'
        $telPanelText = [IO.File]::ReadAllText($telPanelPath)
        foreach ($tok in @('class TelemetryObservabilityPanelModule : IPqPanelModule, IDisposable', 'PqModuleHostMode.TearOffWindow', 'WindowKind.SinglePage', 'Modal = false', 'HelpSurface = HelpTopicKey', 'HelpId = HelpTopicKey', 'RecentPassesPanelModule', 'TelemetryObservabilityView', 'TelemetryObservabilityCoordinator', 'TelemetrySettingsChanged', 'SetTelemetryDefaultWindow', 'SetTelemetryActiveTab', 'SetTelemetryCompareBy', 'SetTelemetryChatRepo')) {
            Assert-That ($telPanelText.Contains($tok)) "TelemetryObservabilityPanelModule.cs missing '$tok'"
        }

        $regText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'))
        foreach ($tok in @('using PQShell.Modern.Telemetry;', 'PqSurfaceIds.Telemetry => CreateTelemetryObservabilityModule', 'TelemetryObservabilityPanelModule? TelemetryModule', 'new RecentPassesPanelModule(', 'new TelemetryObservabilityPanelModule(')) {
            Assert-That ($regText.Contains($tok)) "PqModuleRegistry.cs missing '$tok'"
        }

        $descText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleDescriptor.cs'))
        Assert-That ($descText.Contains('Id = PqSurfaceIds.Telemetry') -and $descText.Contains('DefaultTearOffWidth = 1180') -and $descText.Contains('agent chat')) `
            'PqModuleDescriptor.cs Telemetry descriptor mismatch'

        $shellText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ModernShellWindow.cs'))
        foreach ($tok in @('using PQShell.Modern.Telemetry;', 'public TelemetryObservabilityPanelModule? TelemetryModule', 'Registry.TelemetryModule?.Dispose();')) {
            Assert-That ($shellText.Contains($tok)) "ModernShellWindow.cs missing '$tok'"
        }

        $hostText = [IO.File]::ReadAllText($hostPath)
        foreach ($tok in @('TelemetryDefaultWindow', 'TelemetryActiveTab', 'TelemetryCompareBy', 'TelemetryChatRepo', 'TelemetrySettingsChanged', 'SetTelemetryDefaultWindow', 'SetTelemetryActiveTab', 'SetTelemetryCompareBy', 'SetTelemetryChatRepo')) {
            Assert-That ($hostText.Contains($tok)) "PqKitHost.cs missing '$tok'"
        }

        $glyphText = [IO.File]::ReadAllText($glyphsPath)
        foreach ($g in @('action.compare', 'action.breaker', 'action.audit', 'action.chat', 'action.export')) {
            Assert-That (Test-PqGlyphAvailable -GlyphId $g -PqKitGlyphsText $glyphText -UiKitSupport $uikitSupport) "Missing telemetry glyph '$g' in PqKitGlyphs.cs / KitGlyphPack.Default"
        }

        # Zero-hex / W2 / W3 / W8 / zero-network-port (Invariant 11) guard over ALL modern/Telemetry/*.cs with negative self-checks
        $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
        $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
        $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
        $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
        $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')
        $rxNet = [regex]::new('System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bWebListener\b|\bIPEndPoint\b|\bIPAddress\b|\bSocket\b|\bWebSocket\b|\bHttpClient\b')

        Assert-That ($rxW2Control.IsMatch('new Button()')) 'Guard self-check failed: W2-control'
        Assert-That ($rxW3Colour.IsMatch('var h = "#AABBCC";')) 'Guard self-check failed: W3-colour hex'
        Assert-That ($rxW8WinForms.IsMatch('MessageBox.Show("x");')) 'Guard self-check failed: W8-winforms'
        Assert-That ($rxNet.IsMatch('new HttpClient()')) 'Guard self-check failed: network API'

        $telXaml = @(Get-ChildItem -LiteralPath $telDir -Filter '*.xaml' -File)
        Assert-That ($telXaml.Count -eq 0) 'W2-xaml violation: private .xaml found under modern/Telemetry/'

        $telCs = @(Get-ChildItem -LiteralPath $telDir -Filter '*.cs' -File)
        Assert-That ($telCs.Count -ge 15) "Expected >= 15 C# files under modern/Telemetry/, got $($telCs.Count)"
        foreach ($tf in $telCs) {
            $raw = [IO.File]::ReadAllText($tf.FullName)
            $code = Remove-CsCommentsAndStrings $raw
            Assert-That (-not $rxW2Control.IsMatch($code)) "W2-control violation in $($tf.Name)"
            Assert-That (-not $rxW2Template.IsMatch($code)) "W2-template violation in $($tf.Name)"
            Assert-That (-not $rxW2KitStyle.IsMatch($code)) "W2-kit-style violation in $($tf.Name)"
            Assert-That (-not $rxW2WinSub.IsMatch($code)) "W2-window-subclass violation in $($tf.Name)"
            Assert-That (-not $rxW3Colour.IsMatch($code)) "W3-colour/hex violation in $($tf.Name)"
            Assert-That (-not $rxW8WinForms.IsMatch($code)) "W8-winforms violation in $($tf.Name)"
            Assert-That (-not $rxNet.IsMatch($code)) "Network listener/client API forbidden in $($tf.Name)"
            Assert-That (-not $raw.Contains('...')) "Triple-dot ellipsis forbidden in $($tf.Name); use .."
        }
    }

    Run-Case '28. Portfolio Health Hub shell wiring, tear-off spec, state round-trip, badge link, NewSpec prefill, glyphs, F1 help, and W2/W3/W8 guard (CANONR-1042)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        # State backward-compatible defaults, normalization, and round-trip in modern-ui-state.json
        $hhRoot = Join-Path $scratch 'health-hub-settings-state'
        $null = [IO.Directory]::CreateDirectory($hhRoot)
        [IO.File]::WriteAllText((Join-Path $hhRoot 'modern-ui-state.json'), '{"SchemaVersion":1,"Theme":"Light"}')
        $hhLoaded = [PQShell.Modern.State.ModernUiStateStore]::Load($hhRoot)
        Assert-That ($hhLoaded.HealthHubViewMode -ceq 'hub' -and
                     $hhLoaded.HealthHubFilterMode -ceq 'all' -and
                     $hhLoaded.HealthHubProjectFilter -ceq '') `
            'Older modern-ui-state.json must default HealthHubViewMode=hub, HealthHubFilterMode=all, HealthHubProjectFilter=empty'

        $hhStoreType = [PQShell.Modern.State.ModernUiStateStore]
        Assert-That ($hhStoreType::NormalizeHealthHubViewMode('invalid') -ceq 'hub' -and
                     $hhStoreType::NormalizeHealthHubViewMode('PROVIDERS') -ceq 'providers' -and
                     $hhStoreType::NormalizeHealthHubViewMode('providers-limits') -ceq 'providers' -and
                     $hhStoreType::NormalizeHealthHubViewMode('table') -ceq 'providers' -and
                     $hhStoreType::NormalizeHealthHubFilterMode('invalid') -ceq 'all' -and
                     $hhStoreType::NormalizeHealthHubFilterMode('CRITICAL-ONLY') -ceq 'critical' -and
                     $hhStoreType::NormalizeHealthHubFilterMode('newtoday') -ceq 'new-today' -and
                     $hhStoreType::NormalizeHealthHubFilterMode('ShowSnoozed') -ceq 'snoozed' -and
                     $hhStoreType::NormalizeHealthHubProjectFilter('  demo  ') -ceq 'demo' -and
                     $hhStoreType::NormalizeHealthHubProjectFilter($null) -ceq '') `
            'Health Hub ModernUiStateStore normalization mismatch'

        $hhLoaded.HealthHubViewMode = 'providers'
        $hhLoaded.HealthHubFilterMode = 'critical'
        $hhLoaded.HealthHubProjectFilter = 'alpha-app'
        [PQShell.Modern.State.ModernUiStateStore]::Save($hhLoaded, $hhRoot)
        $hhReloaded = [PQShell.Modern.State.ModernUiStateStore]::Load($hhRoot)
        Assert-That ($hhReloaded.HealthHubViewMode -ceq 'providers' -and
                     $hhReloaded.HealthHubFilterMode -ceq 'critical' -and
                     $hhReloaded.HealthHubProjectFilter -ceq 'alpha-app') `
            'Health Hub preferences round-trip mismatch in modern-ui-state.json'

        # Live F1 help catalog resolution, all 7 anchors, overview cross-link, and house style
        $catalog = [PQShell.Modern.Help.PqContextHelpCatalog]::Default
        $ovRes = $catalog.Resolve('pqshell-main', '')
        Assert-That ($ovRes.Found -and $ovRes.Topic.RelatedTopicIds -contains 'module.health-hub') 'Overview help topic must link module.health-hub'
        $hRes = $catalog.Resolve('module.health-hub', '')
        Assert-That ($hRes.Found -and $null -ne $hRes.Topic -and $hRes.Topic.Title -ceq 'Health Hub') 'Help topic module.health-hub missing or title mismatch'
        foreach ($anchor in @('nightly-matrix', 'daily-watch-feed', 'unreadable-banner', 'filter-snooze', 'action-bridge', 'health-badge', 'providers-table')) {
            $aRes = $catalog.Resolve('module.health-hub', $anchor)
            Assert-That ($aRes.Found -and $aRes.Anchor -ceq $anchor) "Help anchor '$anchor' did not resolve on module.health-hub"
        }
        $hhMd = $hRes.Topic.RenderMarkdown($catalog)
        Assert-That ($hhMd -notmatch '\.\.\.' -and $hhMd -notmatch '[\u2013\u2014]' -and $hhMd -notmatch 'https?://') `
            'House style or offline-URL violation in module.health-hub rendered Markdown'

        # Host, registry, shell badge, navigation hooks, NewSpec prefill, and glyphs wiring
        $hostText = [IO.File]::ReadAllText($hostPath)
        foreach ($tok in @('HealthHubViewMode', 'HealthHubFilterMode', 'HealthHubProjectFilter', 'HealthHubSettingsChanged', 'SetHealthHubViewMode', 'SetHealthHubFilterMode', 'SetHealthHubProjectFilter', 'SetHealthHubFilter')) {
            Assert-That ($hostText.Contains($tok)) "PqKitHost.cs missing '$tok'"
        }

        $regText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'))
        foreach ($tok in @('using PQShell.Modern.Health;', 'PqSurfaceIds.HealthHub => CreateHealthHubModule', 'HealthHubPanelModule? HealthHubModule', 'IHealthHubFeed? HealthHubFeed')) {
            Assert-That ($regText.Contains($tok)) "PqModuleRegistry.cs missing '$tok'"
        }

        $shellText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ModernShellWindow.cs'))
        foreach ($tok in @('using PQShell.Modern.Health;', 'public HealthHubPanelModule? HealthHubModule', 'public IHealthHubFeed? HealthHubFeed', 'BuildHealthNavigationHooks()', 'OpenDraftSpecDialogHandler', 'OpenTicketHandler', 'FallbackOpenSpecHandler', 'LaunchAiSessionHandler', 'TriggerNightlyCheckHandler', 'shell.health-hub.badge', 'Badge =', 'BadgeTone =', 'shell.health-hub', 'OnHealthHubSnapshotChanged', 'Registry.HealthHubModule?.Dispose();')) {
            Assert-That ($shellText.Contains($tok)) "ModernShellWindow.cs missing '$tok'"
        }

        $newSpecText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'NewSpecAndRegisterDialogs.cs'))
        Assert-That ($newSpecText.Contains('DraftSpecRequest? prefill = null') -and $newSpecText.Contains('ResolveInitialDraftValues()')) `
            'NewSpecDialog missing DraftSpecRequest prefill support'
        $opCoordText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'OperationalDialogCoordinator.cs'))
        Assert-That ($opCoordText.Contains('public KitWindow OpenNewSpec(DraftSpecRequest prefill')) `
            'OperationalDialogCoordinator missing OpenNewSpec(DraftSpecRequest) overload'

        $glyphText = [IO.File]::ReadAllText($glyphsPath)
        foreach ($g in @('action.health-watch', 'action.snooze', 'action.filter', 'action.bug')) {
            Assert-That (Test-PqGlyphAvailable -GlyphId $g -PqKitGlyphsText $glyphText -UiKitSupport $uikitSupport) "Missing Health Hub glyph '$g' in PqKitGlyphs.cs / KitGlyphPack.Default"
        }

        # Zero-hex / W2 / W3 / W8 / zero-network guard across all modern/Health/*.cs
        $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
        $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
        $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
        $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
        $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')
        $rxNet = [regex]::new('System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bWebListener\b|\bIPEndPoint\b|\bIPAddress\b|\bSocket\b|\bWebSocket\b|\bHttpClient\b')

        $hhDir = Join-Path $modernRoot 'Health'
        $hhCs = @(Get-ChildItem -LiteralPath $hhDir -Filter '*.cs' -File)
        Assert-That ($hhCs.Count -ge 14) "Expected >= 14 C# files under modern/Health/, got $($hhCs.Count)"
        foreach ($hf in $hhCs) {
            $raw = [IO.File]::ReadAllText($hf.FullName)
            $code = Remove-CsCommentsAndStrings $raw
            Assert-That (-not $rxW2Control.IsMatch($code)) "W2-control violation in $($hf.Name)"
            Assert-That (-not $rxW2Template.IsMatch($code)) "W2-template violation in $($hf.Name)"
            Assert-That (-not $rxW2KitStyle.IsMatch($code)) "W2-kit-style violation in $($hf.Name)"
            Assert-That (-not $rxW2WinSub.IsMatch($code)) "W2-window-subclass violation in $($hf.Name)"
            Assert-That (-not $rxW3Colour.IsMatch($code)) "W3-colour/hex violation in $($hf.Name)"
            Assert-That (-not $rxW8WinForms.IsMatch($code)) "W8-winforms violation in $($hf.Name)"
            Assert-That (-not $rxNet.IsMatch($code)) "Network listener/client API forbidden in $($hf.Name)"
            Assert-That (-not $raw.Contains('...')) "Triple-dot ellipsis forbidden in $($hf.Name); use .."
        }
    }

    Run-Case '29. Code Changes & Safety-Net Inspector shell wiring, tear-off spec, state round-trip, jumps, glyphs, F1 help, and W2/W3/W8 guard (CANONR-1051)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        # State backward-compatible defaults, normalization, and round-trip in modern-ui-state.json
        $ccRoot = Join-Path $scratch 'code-changes-settings-state'
        $null = [IO.Directory]::CreateDirectory($ccRoot)
        [IO.File]::WriteAllText((Join-Path $ccRoot 'modern-ui-state.json'), '{"SchemaVersion":1,"Theme":"Dark"}')
        $ccLoaded = [PQShell.Modern.State.ModernUiStateStore]::Load($ccRoot)
        Assert-That ($ccLoaded.CodeChangesActiveTab -ceq 'changes' -and
                     $ccLoaded.CodeChangesDiffLayoutMode -ceq 'auto' -and
                     -not $ccLoaded.CodeChangesIgnoreWhitespace -and
                     -not $ccLoaded.CodeChangesWordWrap -and
                     $ccLoaded.CodeChangesSelectedRepo -ceq '') `
            'Older modern-ui-state.json must default CodeChangesActiveTab=changes, CodeChangesDiffLayoutMode=auto, IgnoreWhitespace=false, WordWrap=false, SelectedRepo=empty'

        $ccStoreType = [PQShell.Modern.State.ModernUiStateStore]
        Assert-That ($ccStoreType::NormalizeCodeChangesActiveTab('invalid') -ceq 'changes' -and
                     $ccStoreType::NormalizeCodeChangesActiveTab('SAFETY_NET') -ceq 'safety-net' -and
                     $ccStoreType::NormalizeCodeChangesActiveTab('backups') -ceq 'safety-net' -and
                     $ccStoreType::NormalizeCodeChangesDiffLayoutMode('invalid') -ceq 'auto' -and
                     $ccStoreType::NormalizeCodeChangesDiffLayoutMode('SPLIT') -ceq 'side-by-side' -and
                     $ccStoreType::NormalizeCodeChangesDiffLayoutMode('SideBySide') -ceq 'side-by-side' -and
                     $ccStoreType::NormalizeCodeChangesDiffLayoutMode('inline') -ceq 'unified' -and
                     $ccStoreType::NormalizeCodeChangesSelectedRepo('  repo-a  ') -ceq 'repo-a' -and
                     $ccStoreType::NormalizeCodeChangesSelectedRepo($null) -ceq '') `
            'Code Changes ModernUiStateStore normalization mismatch'

        $ccLoaded.CodeChangesActiveTab = 'safety-net'
        $ccLoaded.CodeChangesDiffLayoutMode = 'side-by-side'
        $ccLoaded.CodeChangesIgnoreWhitespace = $true
        $ccLoaded.CodeChangesWordWrap = $true
        $ccLoaded.CodeChangesSelectedRepo = 'repo-a'
        [PQShell.Modern.State.ModernUiStateStore]::Save($ccLoaded, $ccRoot)
        $ccReloaded = [PQShell.Modern.State.ModernUiStateStore]::Load($ccRoot)
        Assert-That ($ccReloaded.CodeChangesActiveTab -ceq 'safety-net' -and
                     $ccReloaded.CodeChangesDiffLayoutMode -ceq 'side-by-side' -and
                     $ccReloaded.CodeChangesIgnoreWhitespace -and
                     $ccReloaded.CodeChangesWordWrap -and
                     $ccReloaded.CodeChangesSelectedRepo -ceq 'repo-a') `
            'Code Changes preferences round-trip mismatch in modern-ui-state.json'

        # Live F1 help catalog resolution, all 6 anchors, overview cross-link, and house style
        $catalog = [PQShell.Modern.Help.PqContextHelpCatalog]::Default
        $ovRes = $catalog.Resolve('pqshell-main', '')
        Assert-That ($ovRes.Found -and $ovRes.Topic.RelatedTopicIds -contains 'module.code-changes') 'Overview help topic must link module.code-changes'
        $cRes = $catalog.Resolve('module.code-changes', '')
        Assert-That ($cRes.Found -and $null -ne $cRes.Topic -and $cRes.Topic.Title -ceq 'Code Changes & Safety-Net Inspector') 'Help topic module.code-changes missing or title mismatch'
        foreach ($anchor in @('live-changes', 'pass-filtering', 'diff-viewer', 'safety-net-board', 'snapshot-restore', 'guarded-commit')) {
            $aRes = $catalog.Resolve('module.code-changes', $anchor)
            Assert-That ($aRes.Found -and $aRes.Anchor -ceq $anchor) "Help anchor '$anchor' did not resolve on module.code-changes"
        }
        $ccMd = $cRes.Topic.RenderMarkdown($catalog)
        foreach ($term in @('Live Changes', 'Pass-Scoped Filtering', 'Auto Side-by-Side', 'Safety-Net Health Board', 'Restore Copy..', 'Opt-In Guarded Commit')) {
            Assert-That ($ccMd.Contains($term)) "module.code-changes rendered Markdown missing '$term'"
        }
        Assert-That ($ccMd -notmatch '\.\.\.' -and $ccMd -notmatch '[\u2013\u2014]' -and $ccMd -notmatch 'https?://') `
            'House style or offline-URL violation in module.code-changes rendered Markdown'

        # Module, descriptor, registry, shell, panels, host, and glyphs wiring
        $ccDir = Join-Path $modernRoot 'CodeChanges'
        $ccPanelPath = Join-Path $ccDir 'CodeChangesPanelModule.cs'
        Assert-That (Test-Path -LiteralPath $ccPanelPath -PathType Leaf) 'Missing CodeChanges/CodeChangesPanelModule.cs'
        $ccPanelText = [IO.File]::ReadAllText($ccPanelPath)
        foreach ($tok in @('class CodeChangesPanelModule : IPqPanelModule, ICodeChangesNavigator, IDisposable', 'public ICodeChangesFeed Feed => _coordinator;', 'WindowKind.SinglePage', 'Modal = false', 'HelpSurface = HelpTopicKey', 'HelpId = HelpTopicKey', 'FocusProject(', 'FocusPass(', 'FocusSafetyNet(')) {
            Assert-That ($ccPanelText.Contains($tok)) "CodeChangesPanelModule.cs missing '$tok'"
        }

        $descText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleDescriptor.cs'))
        Assert-That ($descText.Contains('Id = PqSurfaceIds.CodeChanges') -and $descText.Contains('Safety-Net backup health')) `
            'PqModuleDescriptor.cs CodeChanges descriptor mismatch'

        $hostText = [IO.File]::ReadAllText($hostPath)
        foreach ($tok in @('CodeChangesActiveTab', 'CodeChangesDiffLayoutMode', 'CodeChangesIgnoreWhitespace', 'CodeChangesWordWrap', 'CodeChangesSelectedRepo', 'CodeChangesSettingsChanged', 'SetCodeChangesActiveTab', 'SetCodeChangesDiffLayoutMode', 'SetCodeChangesIgnoreWhitespace', 'SetCodeChangesWordWrap', 'SetCodeChangesSelectedRepo')) {
            Assert-That ($hostText.Contains($tok)) "PqKitHost.cs missing '$tok'"
        }

        $regText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'))
        foreach ($tok in @('using PQShell.Modern.CodeChanges;', 'PqSurfaceIds.CodeChanges => codeChangesModule ?? CreateCodeChangesModule', 'CodeChangesPanelModule? CodeChangesModule', 'ICodeChangesFeed? CodeChangesFeed')) {
            Assert-That ($regText.Contains($tok)) "PqModuleRegistry.cs missing '$tok'"
        }

        $shellText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ModernShellWindow.cs'))
        foreach ($tok in @('using PQShell.Modern.CodeChanges;', 'public CodeChangesPanelModule? CodeChangesModule', 'public ICodeChangesFeed? CodeChangesFeed', 'Registry.CodeChangesModule.FocusPass(', 'Registry.CodeChangesModule.FocusProject(', 'OnCodeChangesFocusRequested', 'Registry.CodeChangesModule?.Dispose();')) {
            Assert-That ($shellText.Contains($tok)) "ModernShellWindow.cs missing '$tok'"
        }

        $projText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'Panels\ProjectsPanelModule.cs'))
        $passText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'Panels\RecentPassesPanelModule.cs'))
        Assert-That ($projText.Contains('projects.code-changes') -and $projText.Contains('projects.safety-net') -and $projText.Contains('FocusProject(') -and $projText.Contains('FocusSafetyNet(')) `
            'ProjectsPanelModule.cs missing Code Changes / Safety-Net jump wiring'
        Assert-That ($passText.Contains('passes.inspect-code-changes') -and $passText.Contains('Inspect Code Changes') -and $passText.Contains('FocusPass(')) `
            'RecentPassesPanelModule.cs missing Inspect Code Changes jump wiring'

        $glyphText = [IO.File]::ReadAllText($glyphsPath)
        foreach ($g in @('action.snapshot', 'action.restore-copy', 'action.commit', 'action.wrap')) {
            Assert-That ($glyphText -match "\[`"$([regex]::Escape($g))`"\]") "Missing Code Changes glyph '$g' in PqKitGlyphs.cs"
        }

        # Zero-hex / W2 / W3 / W8 / zero-network guard across all modern/CodeChanges/*.cs
        $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
        $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
        $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
        $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
        $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')
        $rxNet = [regex]::new('System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bWebListener\b|\bIPEndPoint\b|\bIPAddress\b|\bSocket\b|\bWebSocket\b|\bHttpClient\b')

        $ccXaml = @(Get-ChildItem -LiteralPath $ccDir -Filter '*.xaml' -File)
        Assert-That ($ccXaml.Count -eq 0) 'W2-xaml violation: private .xaml found under modern/CodeChanges/'

        $ccCs = @(Get-ChildItem -LiteralPath $ccDir -Filter '*.cs' -File)
        Assert-That ($ccCs.Count -ge 15) "Expected >= 15 C# files under modern/CodeChanges/, got $($ccCs.Count)"
        foreach ($cf in $ccCs) {
            $raw = [IO.File]::ReadAllText($cf.FullName)
            $code = Remove-CsCommentsAndStrings $raw
            Assert-That (-not $rxW2Control.IsMatch($code)) "W2-control violation in $($cf.Name)"
            Assert-That (-not $rxW2Template.IsMatch($code)) "W2-template violation in $($cf.Name)"
            Assert-That (-not $rxW2KitStyle.IsMatch($code)) "W2-kit-style violation in $($cf.Name)"
            Assert-That (-not $rxW2WinSub.IsMatch($code)) "W2-window-subclass violation in $($cf.Name)"
            Assert-That (-not $rxW3Colour.IsMatch($code)) "W3-colour/hex violation in $($cf.Name)"
            Assert-That (-not $rxW8WinForms.IsMatch($code)) "W8-winforms violation in $($cf.Name)"
            Assert-That (-not $rxNet.IsMatch($code)) "Network listener/client API forbidden in $($cf.Name)"
            Assert-That (-not $raw.Contains('...')) "Triple-dot ellipsis forbidden in $($cf.Name); use .."
        }
    }

    Run-Case '30. Lab Manager shell wiring, tear-off spec, state round-trip, RemoteBridge hooks, glyphs, F1 help, and W2/W3/W8 guard (CANONR-1053)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        # State backward-compatible defaults, normalization, round-trip, and explicit non-persistence of AutoPreviewEnabled
        $labRoot = Join-Path $scratch 'lab-settings-state'
        $null = [IO.Directory]::CreateDirectory($labRoot)
        [IO.File]::WriteAllText((Join-Path $labRoot 'modern-ui-state.json'), '{"SchemaVersion":1,"Theme":"Dark"}')
        $labLoaded = [PQShell.Modern.State.ModernUiStateStore]::Load($labRoot)
        Assert-That ($labLoaded.LabGroupFilter -ceq 'all' -and
                     $labLoaded.LabPreviewPaneVisible -and
                     $labLoaded.LabPreviewPaneWidth -eq 420 -and
                     $labLoaded.LabSelectedTargetKey -ceq '') `
            'Older modern-ui-state.json must default LabGroupFilter=all, LabPreviewPaneVisible=true, LabPreviewPaneWidth=420, LabSelectedTargetKey=empty'

        $labStoreType = [PQShell.Modern.State.ModernUiStateStore]
        Assert-That ($labStoreType::NormalizeLabGroupFilter('invalid') -ceq 'all' -and
                     $labStoreType::NormalizeLabGroupFilter('PHONES') -ceq 'android' -and
                     $labStoreType::NormalizeLabGroupFilter('avd') -ceq 'emulators' -and
                     $labStoreType::NormalizeLabGroupFilter('WindowsStages') -ceq 'stages' -and
                     $labStoreType::NormalizeLabGroupFilter('BrowserProfiles') -ceq 'browsers' -and
                     $labStoreType::NormalizeLabPreviewPaneWidth(0) -eq 420 -and
                     $labStoreType::NormalizeLabPreviewPaneWidth(100) -eq 260 -and
                     $labStoreType::NormalizeLabPreviewPaneWidth(1400) -eq 900 -and
                     $labStoreType::NormalizeLabSelectedTargetKey('  node:stage1  ') -ceq 'node:stage1' -and
                     $labStoreType::NormalizeLabSelectedTargetKey($null) -ceq '') `
            'Lab ModernUiStateStore normalization mismatch'

        $labStateProps = @([PQShell.Modern.State.ModernUiStateData].GetProperties() | ForEach-Object { $_.Name })
        Assert-That (($labStateProps -notcontains 'AutoPreviewEnabled') -and ($labStateProps -notcontains 'LabAutoPreviewEnabled')) `
            'AutoPreviewEnabled must NOT be persisted on ModernUiStateData (Section 7.1)'

        $labLoaded.LabGroupFilter = 'stages'
        $labLoaded.LabPreviewPaneVisible = $false
        $labLoaded.LabPreviewPaneWidth = 640
        $labLoaded.LabSelectedTargetKey = 'node:stage2'
        [PQShell.Modern.State.ModernUiStateStore]::Save($labLoaded, $labRoot)
        $savedLabJson = [IO.File]::ReadAllText((Join-Path $labRoot 'modern-ui-state.json'))
        Assert-That ($savedLabJson -notmatch 'AutoPreviewEnabled') 'modern-ui-state.json must never persist AutoPreviewEnabled'
        $labReloaded = [PQShell.Modern.State.ModernUiStateStore]::Load($labRoot)
        Assert-That ($labReloaded.LabGroupFilter -ceq 'stages' -and
                     (-not $labReloaded.LabPreviewPaneVisible) -and
                     $labReloaded.LabPreviewPaneWidth -eq 640 -and
                     $labReloaded.LabSelectedTargetKey -ceq 'node:stage2') `
            'Lab preferences round-trip mismatch in modern-ui-state.json'

        # Live F1 help catalog resolution, all 6 anchors, overview cross-link, and house style
        $catalog = [PQShell.Modern.Help.PqContextHelpCatalog]::Default
        $ovRes = $catalog.Resolve('pqshell-main', '')
        Assert-That ($ovRes.Found -and $ovRes.Topic.RelatedTopicIds -contains 'module.lab-manager') 'Overview help topic must link module.lab-manager'
        $lRes = $catalog.Resolve('module.lab-manager', '')
        Assert-That ($lRes.Found -and $null -ne $lRes.Topic -and $lRes.Topic.Title -ceq 'Lab Manager') 'Help topic module.lab-manager missing or title mismatch'
        foreach ($anchor in @('inventory', 'leases-sweep', 'owner-hold', 'lifecycle-rest', 'screenshot-preview', 'apk-install')) {
            $aRes = $catalog.Resolve('module.lab-manager', $anchor)
            Assert-That ($aRes.Found -and $aRes.Anchor -ceq $anchor) "Help anchor '$anchor' did not resolve on module.lab-manager"
        }
        $labMd = $lRes.Topic.RenderMarkdown($catalog)
        foreach ($term in @('Unified Lab Inventory', 'Sweep Stale', 'Owner Hold', 'Rest All Idle Targets', 'Auto-preview (5 s)', 'Install & Launch')) {
            Assert-That ($labMd.Contains($term)) "module.lab-manager rendered Markdown missing '$term'"
        }
        Assert-That ($labMd -notmatch '\.\.\.' -and $labMd -notmatch '[\u2013\u2014]' -and $labMd -notmatch 'https?://') `
            'House style or offline-URL violation in module.lab-manager rendered Markdown'

        # Module, descriptor, registry, shell, RemoteBridge lab hooks, host, and glyphs wiring
        $labDir = Join-Path $modernRoot 'Lab'
        $labPanelPath = Join-Path $labDir 'LabManagerPanelModule.cs'
        Assert-That (Test-Path -LiteralPath $labPanelPath -PathType Leaf) 'Missing Lab/LabManagerPanelModule.cs'
        $labPanelText = [IO.File]::ReadAllText($labPanelPath)
        foreach ($tok in @('class LabManagerPanelModule : IPqPanelModule, IDisposable', 'public ILabManagerFeed Feed => _coordinator;', 'LabRemoteHookAdapter', 'WindowKind.SinglePage', 'Modal = false', 'HelpSurface = HelpTopicKey', 'HelpId = HelpTopicKey', 'NotifyClosed()', '_coordinator.Stop()')) {
            Assert-That ($labPanelText.Contains($tok)) "LabManagerPanelModule.cs missing '$tok'"
        }

        $descText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleDescriptor.cs'))
        Assert-That ($descText.Contains('Id = PqSurfaceIds.LabManager') -and $descText.Contains('Owner Hold') -and $descText.Contains('DefaultTearOffWidth = 1180')) `
            'PqModuleDescriptor.cs LabManager descriptor mismatch'

        $hostText = [IO.File]::ReadAllText($hostPath)
        foreach ($tok in @('LabGroupFilter', 'LabPreviewPaneVisible', 'LabPreviewPaneWidth', 'LabSelectedTargetKey', 'LabSettingsChanged', 'SetLabGroupFilter', 'SetLabPreviewPaneVisible', 'SetLabPreviewPaneWidth', 'SetLabSelectedTargetKey')) {
            Assert-That ($hostText.Contains($tok)) "PqKitHost.cs missing '$tok'"
        }

        $regText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'))
        foreach ($tok in @('using PQShell.Modern.Lab;', 'PqSurfaceIds.LabManager => CreateLabManagerModule', 'LabManagerPanelModule? LabManagerModule', 'ILabManagerFeed? LabManagerFeed')) {
            Assert-That ($regText.Contains($tok)) "PqModuleRegistry.cs missing '$tok'"
        }

        $shellText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ModernShellWindow.cs'))
        foreach ($tok in @('using PQShell.Modern.Lab;', 'public LabManagerPanelModule? LabManagerModule', 'public ILabManagerFeed? LabManagerFeed', 'SetSessionLabHooks(', 'ShellRemoteSessionLabHooks', 'adapter.WakeStageAsync(', 'adapter.SleepStageAsync(', 'adapter.CaptureScreenshotAsync(', 'adapter.ListLabAsync(', 'adapter.SetLabHoldAsync(', 'LabShellBadgeFormatter.Format(', 'OnLabSnapshotUpdated', 'Registry.LabManagerModule?.Dispose();')) {
            Assert-That ($shellText.Contains($tok)) "ModernShellWindow.cs missing '$tok'"
        }

        $glyphText = [IO.File]::ReadAllText($glyphsPath)
        foreach ($g in @('action.lab-sleep', 'action.lab-sweep', 'action.lab-screenshot', 'action.lab-apk')) {
            Assert-That ($glyphText -match "\[`"$([regex]::Escape($g))`"\]") "Missing Lab Manager glyph '$g' in PqKitGlyphs.cs"
        }

        # Zero-hex / W2 / W3 / W8 / zero-network guard (Invariant 11) across all modern/Lab/*.cs
        $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
        $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
        $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
        $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
        $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')
        $rxNet = [regex]::new('System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bWebListener\b|\bIPEndPoint\b|\bIPAddress\b|\bSocket\b|\bWebSocket\b|\bHttpClient\b')

        $labXaml = @(Get-ChildItem -LiteralPath $labDir -Filter '*.xaml' -File)
        Assert-That ($labXaml.Count -eq 0) 'W2-xaml violation: private .xaml found under modern/Lab/'

        $labCs = @(Get-ChildItem -LiteralPath $labDir -Filter '*.cs' -File)
        Assert-That ($labCs.Count -ge 12) "Expected >= 12 C# files under modern/Lab/, got $($labCs.Count)"
        foreach ($lf in $labCs) {
            $raw = [IO.File]::ReadAllText($lf.FullName)
            $code = Remove-CsCommentsAndStrings $raw
            Assert-That (-not $rxW2Control.IsMatch($code)) "W2-control violation in $($lf.Name)"
            Assert-That (-not $rxW2Template.IsMatch($code)) "W2-template violation in $($lf.Name)"
            Assert-That (-not $rxW2KitStyle.IsMatch($code)) "W2-kit-style violation in $($lf.Name)"
            Assert-That (-not $rxW2WinSub.IsMatch($code)) "W2-window-subclass violation in $($lf.Name)"
            Assert-That (-not $rxW3Colour.IsMatch($code)) "W3-colour/hex violation in $($lf.Name)"
            Assert-That (-not $rxW8WinForms.IsMatch($code)) "W8-winforms violation in $($lf.Name)"
            Assert-That (-not $rxNet.IsMatch($code)) "Network listener/client API forbidden in $($lf.Name)"
            Assert-That (-not $raw.Contains('...')) "Triple-dot ellipsis forbidden in $($lf.Name); use .."
        }
    }

    Run-Case '31. Inbox & Quiz Workbench shell wiring, tear-off spec, AI quiz escalation, glyphs, F1 help, and W2/W3/W8 guard (CANONR-1036)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        # State backward-compatible defaults and round-trip in modern-ui-state.json
        $iqRoot = Join-Path $scratch 'inbox-quiz-settings-state'
        $null = [IO.Directory]::CreateDirectory($iqRoot)
        [IO.File]::WriteAllText((Join-Path $iqRoot 'modern-ui-state.json'), '{"SchemaVersion":1,"Theme":"Light"}')
        $iqLoaded = [PQShell.Modern.State.ModernUiStateStore]::Load($iqRoot)
        Assert-That ($null -ne $iqLoaded.InboxQuiz -and
                     $iqLoaded.InboxQuiz.DefaultSort -ceq 'Impact' -and
                     $iqLoaded.InboxQuiz.LastTab -ceq 'SpecApprovals' -and
                     $iqLoaded.InboxQuiz.ViewMode -ceq 'workbench' -and
                     $iqLoaded.InboxQuiz.PlatformFilter -ceq 'All') `
            'Older modern-ui-state.json must default InboxQuiz to Impact, SpecApprovals, workbench, All'

        $iqLoaded.InboxQuiz.DefaultSort = 'Oldest'
        $iqLoaded.InboxQuiz.LastTab = 'Questions'
        $iqLoaded.InboxQuiz.ViewMode = 'queue'
        $iqLoaded.InboxQuiz.PlatformFilter = 'Android'
        [PQShell.Modern.State.ModernUiStateStore]::Save($iqLoaded, $iqRoot)
        $iqReloaded = [PQShell.Modern.State.ModernUiStateStore]::Load($iqRoot)
        Assert-That ($iqReloaded.InboxQuiz.DefaultSort -ceq 'Oldest' -and
                     $iqReloaded.InboxQuiz.LastTab -ceq 'Questions' -and
                     $iqReloaded.InboxQuiz.ViewMode -ceq 'queue' -and
                     $iqReloaded.InboxQuiz.PlatformFilter -ceq 'Android') `
            'InboxQuiz preferences round-trip mismatch in modern-ui-state.json'

        # Live F1 help catalog resolution, all 8 anchors, overview cross-link, and house style
        $catalog = [PQShell.Modern.Help.PqContextHelpCatalog]::Default
        $ovRes = $catalog.Resolve('pqshell-main', '')
        Assert-That ($ovRes.Found -and $ovRes.Topic.RelatedTopicIds -contains 'module.inbox-quiz') 'Overview help topic must link module.inbox-quiz'
        foreach ($key in @('module.inbox-quiz', 'inbox-quiz', 'pqshell-module-inbox-quiz')) {
            $iRes = $catalog.Resolve($key, '')
            Assert-That ($iRes.Found -and $null -ne $iRes.Topic -and $iRes.Topic.Title -ceq 'Inbox & Quiz') "Help key '$key' missing or title mismatch"
        }
        $iqTopic = $catalog.GetTopic('module.inbox-quiz')
        foreach ($anchor in @('tabs-filters', 'spec-approvals', 'shared-questions', 'owner-actions', 'manual-tests', 'external-stalled', 'ai-quiz-escalation', 'portfolio-queue')) {
            $aRes = $catalog.Resolve('module.inbox-quiz', $anchor)
            Assert-That ($aRes.Found -and $aRes.Anchor -ceq $anchor) "Help anchor '$anchor' did not resolve on module.inbox-quiz"
        }
        $iqMd = $iqTopic.RenderMarkdown($catalog)
        foreach ($term in @('Spec Approvals', 'Questions', 'Owner Actions', 'Manual Tests', 'External & Stalled', 'Discuss in AI Quiz session', '/sq <repo>:<id>', 'Portfolio Queue', 'Re-check', 'Approve All')) {
            Assert-That ($iqMd.Contains($term)) "module.inbox-quiz rendered Markdown missing '$term'"
        }
        Assert-That ($iqMd -notmatch '\.\.\.' -and $iqMd -notmatch '[\u2013\u2014]' -and $iqMd -notmatch 'https?://') `
            'House style or offline-URL violation in module.inbox-quiz rendered Markdown'

        # Module, descriptor, registry, shell, and glyphs wiring
        $iqDir = Join-Path $modernRoot 'InboxQuiz'
        $iqPanelPath = Join-Path $iqDir 'InboxQuizPanelModule.cs'
        Assert-That (Test-Path -LiteralPath $iqPanelPath -PathType Leaf) 'Missing InboxQuiz/InboxQuizPanelModule.cs'
        $iqPanelText = [IO.File]::ReadAllText($iqPanelPath)
        foreach ($tok in @('class InboxQuizPanelModule : IPqPanelModule, IDisposable', 'WindowKind.SinglePage', 'Modal = false', 'HelpSurface = HelpTopicKey', 'HelpId = HelpTopicKey', 'GetCurrentSnapshot()', 'Portfolio Queue', 'Inbox & Quiz Workbench')) {
            Assert-That ($iqPanelText.Contains($tok)) "InboxQuizPanelModule.cs missing '$tok'"
        }

        $descText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleDescriptor.cs'))
        Assert-That ($descText.Contains('Id = PqSurfaceIds.InboxQuiz') -and $descText.Contains('DefaultTearOffWidth = 1180') -and $descText.Contains('Portfolio Queue')) `
            'PqModuleDescriptor.cs InboxQuiz descriptor mismatch'

        $regText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'))
        foreach ($tok in @('using PQShell.Modern.InboxQuiz;', 'CreateInboxQuizModule', 'InboxQuizPanelModule? InboxQuizModule', 'new QueuePanelModule(', 'new InboxQuizPanelModule(')) {
            Assert-That ($regText.Contains($tok)) "PqModuleRegistry.cs missing '$tok'"
        }

        $shellText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ModernShellWindow.cs'))
        foreach ($tok in @('using PQShell.Modern.InboxQuiz;', 'public InboxQuizPanelModule? InboxQuizModule', 'GetCurrentInboxSnapshot()', 'GetInboxSummary()', 'BuildInboxQuizHooks()', 'InboxAiQuizEscalator', 'ExternalTerminalLauncher', 'InboxTicketWorkbenchOpenerAdapter', 'SelectiveSessionLauncher', 'InboxBuildLauncher', 'OnInboxQuizSnapshotUpdated', 'Registry.InboxQuizModule?.Dispose();')) {
            Assert-That ($shellText.Contains($tok)) "ModernShellWindow.cs missing '$tok'"
        }

        $glyphText = [IO.File]::ReadAllText($glyphsPath)
        foreach ($g in @('action.approve', 'action.reject', 'action.quiz', 'action.test-pass', 'action.test-fail')) {
            Assert-That ($glyphText -match "\[`"$([regex]::Escape($g))`"\]") "Missing Inbox & Quiz glyph '$g' in PqKitGlyphs.cs"
        }

        # Zero-hex / W2 / W3 / W8 / zero-network guard (Invariant 11) across all modern/InboxQuiz/*.cs with negative self-checks
        $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
        $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
        $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
        $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
        $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')
        $rxNet = [regex]::new('System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bWebListener\b|\bIPEndPoint\b|\bIPAddress\b|\bSocket\b|\bWebSocket\b|\bHttpClient\b')

        Assert-That ($rxW2Control.IsMatch('new Button()')) 'Guard self-check failed: W2-control'
        Assert-That ($rxW3Colour.IsMatch('var h = "#AABBCC";')) 'Guard self-check failed: W3-colour hex'
        Assert-That ($rxW8WinForms.IsMatch('MessageBox.Show("x");')) 'Guard self-check failed: W8-winforms'
        Assert-That ($rxNet.IsMatch('new TcpListener()')) 'Guard self-check failed: network API'

        $iqXaml = @(Get-ChildItem -LiteralPath $iqDir -Filter '*.xaml' -File)
        Assert-That ($iqXaml.Count -eq 0) 'W2-xaml violation: private .xaml found under modern/InboxQuiz/'

        $iqCs = @(Get-ChildItem -LiteralPath $iqDir -Filter '*.cs' -File)
        Assert-That ($iqCs.Count -ge 14) "Expected >= 14 C# files under modern/InboxQuiz/, got $($iqCs.Count)"
        foreach ($if in $iqCs) {
            $raw = [IO.File]::ReadAllText($if.FullName)
            $code = Remove-CsCommentsAndStrings $raw
            Assert-That (-not $rxW2Control.IsMatch($code)) "W2-control violation in $($if.Name)"
            Assert-That (-not $rxW2Template.IsMatch($code)) "W2-template violation in $($if.Name)"
            Assert-That (-not $rxW2KitStyle.IsMatch($code)) "W2-kit-style violation in $($if.Name)"
            Assert-That (-not $rxW2WinSub.IsMatch($code)) "W2-window-subclass violation in $($if.Name)"
            Assert-That (-not $rxW3Colour.IsMatch($code)) "W3-colour/hex violation in $($if.Name)"
            Assert-That (-not $rxW8WinForms.IsMatch($code)) "W8-winforms violation in $($if.Name)"
            Assert-That (-not $rxNet.IsMatch($code)) "Network listener/client API forbidden in $($if.Name)"
            Assert-That (-not $raw.Contains('...')) "Triple-dot ellipsis forbidden in $($if.Name); use .."
        }
    }

    Run-Case '32. Releases Command Center shell wiring, tear-off spec, state round-trip, RemoteBridge hook, glyphs, F1 help, and W2/W3/W8 guard (CANONR-1087)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        # State backward-compatible defaults, normalization clamps, round-trip, and zero auto-probe persistence
        $relRoot = Join-Path $scratch 'releases-settings-state'
        $null = [IO.Directory]::CreateDirectory($relRoot)
        [IO.File]::WriteAllText((Join-Path $relRoot 'modern-ui-state.json'), '{"SchemaVersion":1,"Theme":"Dark"}')
        $relLoaded = [PQShell.Modern.State.ModernUiStateStore]::Load($relRoot)
        Assert-That ($relLoaded.ReleasesViewMode -ceq 'command-center' -and
                     $relLoaded.ReleasesOverdueBacklogThreshold -eq 10 -and
                     $relLoaded.ReleasesPrepPaneVisible -and
                     $relLoaded.ReleasesPrepPaneWidth -eq 420 -and
                     $relLoaded.ReleasesSelectedRepo -ceq '' -and
                     $relLoaded.ReleasesFilterMode -ceq 'all') `
            'Older modern-ui-state.json must default ReleasesViewMode=command-center, OverdueThreshold=10, PrepPaneVisible=true, PrepPaneWidth=420, SelectedRepo=empty, FilterMode=all'

        $relStoreType = [PQShell.Modern.State.ModernUiStateStore]
        Assert-That ($relStoreType::NormalizeReleasesViewMode('invalid') -ceq 'command-center' -and
                     $relStoreType::NormalizeReleasesViewMode('CLASSIC') -ceq 'classic-table' -and
                     $relStoreType::NormalizeReleasesViewMode('legacy') -ceq 'classic-table' -and
                     $relStoreType::NormalizeReleasesOverdueBacklogThreshold(0) -eq 10 -and
                     $relStoreType::NormalizeReleasesOverdueBacklogThreshold(-5) -eq 10 -and
                     $relStoreType::NormalizeReleasesOverdueBacklogThreshold(999) -eq 500 -and
                     $relStoreType::NormalizeReleasesPrepPaneWidth(0) -eq 420 -and
                     $relStoreType::NormalizeReleasesPrepPaneWidth(100) -eq 280 -and
                     $relStoreType::NormalizeReleasesPrepPaneWidth(1200) -eq 900 -and
                     $relStoreType::NormalizeReleasesSelectedRepo('  demo-app  ') -ceq 'demo-app' -and
                     $relStoreType::NormalizeReleasesSelectedRepo($null) -ceq '' -and
                     $relStoreType::NormalizeReleasesFilterMode('invalid') -ceq 'all' -and
                     $relStoreType::NormalizeReleasesFilterMode('inflight') -ceq 'in-flight' -and
                     $relStoreType::NormalizeReleasesFilterMode('blocked/error') -ceq 'blocked' -and
                     $relStoreType::NormalizeReleasesFilterMode('prep') -ceq 'in-prep') `
            'Releases ModernUiStateStore normalization mismatch'

        $relStateProps = @([PQShell.Modern.State.ModernUiStateData].GetProperties() | ForEach-Object { $_.Name })
        $autoProbeProps = @($relStateProps | Where-Object { $_ -match '(?i)AutoProbe|HourlyProbe|ProbeInterval|ProbeTimer' })
        Assert-That ($autoProbeProps.Count -eq 0) "Automatic hourly probe timer must NOT be persisted on ModernUiStateData: $($autoProbeProps -join ', ')"

        $relLoaded.ReleasesViewMode = 'classic-table'
        $relLoaded.ReleasesOverdueBacklogThreshold = 25
        $relLoaded.ReleasesPrepPaneVisible = $false
        $relLoaded.ReleasesPrepPaneWidth = 640
        $relLoaded.ReleasesSelectedRepo = 'demo-app'
        $relLoaded.ReleasesFilterMode = 'overdue'
        [PQShell.Modern.State.ModernUiStateStore]::Save($relLoaded, $relRoot)
        $savedRelJson = [IO.File]::ReadAllText((Join-Path $relRoot 'modern-ui-state.json'))
        Assert-That ($savedRelJson -notmatch '(?i)AutoProbe|HourlyProbe|ProbeInterval|ProbeTimer') 'modern-ui-state.json must never persist any auto-probe timer'
        $relReloaded = [PQShell.Modern.State.ModernUiStateStore]::Load($relRoot)
        Assert-That ($relReloaded.ReleasesViewMode -ceq 'classic-table' -and
                     $relReloaded.ReleasesOverdueBacklogThreshold -eq 25 -and
                     (-not $relReloaded.ReleasesPrepPaneVisible) -and
                     $relReloaded.ReleasesPrepPaneWidth -eq 640 -and
                     $relReloaded.ReleasesSelectedRepo -ceq 'demo-app' -and
                     $relReloaded.ReleasesFilterMode -ceq 'overdue') `
            'Releases preferences round-trip mismatch in modern-ui-state.json'

        # Live F1 help catalog resolution, all 8 anchors, overview cross-link, and house style
        $catalog = [PQShell.Modern.Help.PqContextHelpCatalog]::Default
        $ovRes = $catalog.Resolve('pqshell-main', '')
        Assert-That ($ovRes.Found -and $ovRes.Topic.RelatedTopicIds -contains 'module.releases') 'Overview help topic must link module.releases'
        foreach ($key in @('module.releases', 'releases', 'pqshell-module-releases')) {
            $rRes = $catalog.Resolve($key, '')
            Assert-That ($rRes.Found -and $null -ne $rRes.Topic -and $rRes.Topic.Title -ceq 'Releases') "Help key '$key' missing or title mismatch"
        }
        $relTopic = $catalog.GetTopic('module.releases')
        foreach ($anchor in @('release-matrix', 'overdue-backlog', 'prep-pane', 'build-deliver', 'live-probe', 'safe-staging', 'owner-go-gate', 'classic-table')) {
            $aRes = $catalog.Resolve('module.releases', $anchor)
            Assert-That ($aRes.Found -and $aRes.Anchor -ceq $anchor) "Help anchor '$anchor' did not resolve on module.releases"
        }
        $relMd = $relTopic.RenderMarkdown($catalog)
        foreach ($term in @('Multi-channel Release Matrix', 'Closed without build', 'Project Release Prep', 'Build & Deliver to Phone', 'Live Channel Probe', 'Safe Store Staging', 'Audited Owner Go Gate', 'Classic Table')) {
            Assert-That ($relMd.Contains($term)) "module.releases rendered Markdown missing '$term'"
        }
        Assert-That ($relMd -notmatch '\.\.\.' -and $relMd -notmatch '[\u2013\u2014]' -and $relMd -notmatch 'https?://') `
            'House style or offline-URL violation in module.releases rendered Markdown'

        # Module, descriptor, host, registry, shell, RemoteBridge delivery hook, and glyphs wiring
        $relDir = Join-Path $modernRoot 'Releases'
        $relPanelPath = Join-Path $relDir 'ReleaseCommandCenterPanelModule.cs'
        Assert-That (Test-Path -LiteralPath $relPanelPath -PathType Leaf) 'Missing Releases/ReleaseCommandCenterPanelModule.cs'
        $relPanelText = [IO.File]::ReadAllText($relPanelPath)
        foreach ($tok in @('class ReleaseCommandCenterPanelModule : IPqPanelModule, IDisposable', 'public IReleaseCommandCenterFeed Feed => _coordinator;', 'WindowKind.SinglePage', 'Modal = false', 'HelpSurface = HelpTopicKey', 'HelpId = HelpTopicKey', 'command-center', 'classic-table', 'BuildReleasesTable(', 'ReleaseShellBadgeFormatter', 'ReleaseCenterStateMapper')) {
            Assert-That ($relPanelText.Contains($tok)) "ReleaseCommandCenterPanelModule.cs missing '$tok'"
        }

        $descText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleDescriptor.cs'))
        Assert-That ($descText.Contains('Id = PqSurfaceIds.Releases') -and $descText.Contains('Order = 50') -and $descText.Contains('IconId = "pq.releases"') -and $descText.Contains('DefaultTearOffWidth = 1180')) `
            'PqModuleDescriptor.cs Releases descriptor mismatch'

        $hostText = [IO.File]::ReadAllText($hostPath)
        foreach ($tok in @('ReleasesViewMode', 'ReleasesOverdueBacklogThreshold', 'ReleasesPrepPaneVisible', 'ReleasesPrepPaneWidth', 'ReleasesSelectedRepo', 'ReleasesFilterMode', 'ReleasesSettingsChanged', 'SetReleasesViewMode', 'SetReleasesOverdueBacklogThreshold', 'SetReleasesPrepPaneVisible', 'SetReleasesPrepPaneWidth', 'SetReleasesSelectedRepo', 'SetReleasesFilterMode')) {
            Assert-That ($hostText.Contains($tok)) "PqKitHost.cs missing '$tok'"
        }

        $regText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'))
        foreach ($tok in @('using PQShell.Modern.Releases;', 'CreateReleasesModule', 'ReleaseCommandCenterPanelModule? ReleaseCenterModule', 'IReleaseCommandCenterFeed? ReleaseCenterFeed', 'new ReleasesPanelModule(', 'new ReleaseCommandCenterPanelModule(')) {
            Assert-That ($regText.Contains($tok)) "PqModuleRegistry.cs missing '$tok'"
        }

        $shellText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ModernShellWindow.cs'))
        foreach ($tok in @('using PQShell.Modern.Releases;', 'using System.Text.Json;', 'public ReleaseCommandCenterPanelModule? ReleaseCenterModule', 'public IReleaseCommandCenterFeed? ReleaseCenterFeed', 'BuildReleaseCenterNavigationHooks()', 'OpenGuidedReleaseSessionHandler', 'FallbackOpenGuidedReleaseSessionHandler', '_selectiveSessionLauncher', 'OpenTicketWorkbenchHandler', 'OpenReleaseNotesHandler', 'PqShellLauncher.OpenFile', 'NotifyAndroidDeliveryHandler', '_remoteBridge.StreamAdapters.Builds', '_remoteBridge.StreamHub.Publish(', 'RemoteStreamTopics.Alerts', 'ReleaseShellBadgeFormatter.Format(', 'OnReleaseCenterSnapshotUpdated', 'Registry.ReleaseCenterModule?.Dispose();')) {
            Assert-That ($shellText.Contains($tok)) "ModernShellWindow.cs missing '$tok'"
        }

        $glyphText = [IO.File]::ReadAllText($glyphsPath)
        foreach ($g in @('pq.releases', 'action.deliver', 'action.stage-package', 'action.go-gate', 'action.release-probe')) {
            Assert-That ($glyphText -match "\[`"$([regex]::Escape($g))`"\]") "Missing Release Center glyph '$g' in PqKitGlyphs.cs"
        }

        # Zero-hex / W2 / W3 / W8 / zero-network / zero-timer guard across all modern/Releases/*.cs with negative self-checks
        $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
        $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
        $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
        $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
        $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')
        $rxNet = [regex]::new('System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bWebListener\b|\bIPEndPoint\b|\bIPAddress\b|\bSocket\b|\bWebSocket\b|\bHttpClient\b')
        $rxTimer = [regex]::new('\b(?:DispatcherTimer|PeriodicTimer|System\.Timers|System\.Threading\.Timer|new\s+Timer\s*\()\b')

        Assert-That ($rxW2Control.IsMatch('new Button()')) 'Guard self-check failed: W2-control'
        Assert-That ($rxW3Colour.IsMatch('var h = "#AABBCC";')) 'Guard self-check failed: W3-colour hex'
        Assert-That ($rxW8WinForms.IsMatch('MessageBox.Show("x");')) 'Guard self-check failed: W8-winforms'
        Assert-That ($rxNet.IsMatch('new TcpListener()')) 'Guard self-check failed: network API'
        Assert-That ($rxTimer.IsMatch('new DispatcherTimer()')) 'Guard self-check failed: auto-probe timer'

        $relXaml = @(Get-ChildItem -LiteralPath $relDir -Filter '*.xaml' -File)
        Assert-That ($relXaml.Count -eq 0) 'W2-xaml violation: private .xaml found under modern/Releases/'

        $relCs = @(Get-ChildItem -LiteralPath $relDir -Filter '*.cs' -File)
        Assert-That ($relCs.Count -eq 14) "Expected 14 C# files under modern/Releases/, got $($relCs.Count)"
        foreach ($rf in $relCs) {
            $raw = [IO.File]::ReadAllText($rf.FullName)
            $code = Remove-CsCommentsAndStrings $raw
            Assert-That (-not $rxW2Control.IsMatch($code)) "W2-control violation in $($rf.Name)"
            Assert-That (-not $rxW2Template.IsMatch($code)) "W2-template violation in $($rf.Name)"
            Assert-That (-not $rxW2KitStyle.IsMatch($code)) "W2-kit-style violation in $($rf.Name)"
            Assert-That (-not $rxW2WinSub.IsMatch($code)) "W2-window-subclass violation in $($rf.Name)"
            Assert-That (-not $rxW3Colour.IsMatch($code)) "W3-colour/hex violation in $($rf.Name)"
            Assert-That (-not $rxW8WinForms.IsMatch($code)) "W8-winforms violation in $($rf.Name)"
            Assert-That (-not $rxNet.IsMatch($code)) "Network listener/client API forbidden in $($rf.Name)"
            Assert-That (-not $rxTimer.IsMatch($code)) "Timer API forbidden in $($rf.Name)"
            Assert-That (-not $raw.Contains('...')) "Triple-dot ellipsis forbidden in $($rf.Name); use .."
        }
    }

    Run-Case '33. Sza.FileEngineKit adoption, PqFileEngineBridge guards, 26 migrated files, and disable-switch fallback' {
        $fePkg = Join-Path $guiRoot 'packages\fileenginekit\Sza.FileEngineKit.0.1.1.nupkg'
        $feShaFile = $fePkg + '.sha256'
        Assert-That (Test-Path -LiteralPath $fePkg -PathType Leaf) 'Missing vendored Sza.FileEngineKit.0.1.1.nupkg'
        Assert-That (Test-Path -LiteralPath $feShaFile -PathType Leaf) 'Missing Sza.FileEngineKit.0.1.1.nupkg.sha256 sidecar'

        $csprojText = [IO.File]::ReadAllText($csprojPath)
        Assert-That ($csprojText -match '<PackageReference\s+Include="Sza\.FileEngineKit"\s+Version="0\.1\.1"\s*/>') 'PQShell.Modern.csproj must reference Sza.FileEngineKit 0.1.1'
        Assert-That ($csprojText -match '<FileEngineKitPackageFile>\.\.\\packages\\fileenginekit\\Sza\.FileEngineKit\.0\.1\.1\.nupkg</FileEngineKitPackageFile>') 'PQShell.Modern.csproj missing FileEngineKitPackageFile'
        Assert-That ($csprojText -match 'Target\s+Name="VerifyFileEngineKitPackageHash"\s+BeforeTargets="BeforeBuild"') 'PQShell.Modern.csproj missing VerifyFileEngineKitPackageHash target'
        $mFeSha = [regex]::Match($csprojText, '<FileEngineKitPackageSha256>([0-9a-fA-F]{64})</FileEngineKitPackageSha256>')
        Assert-That $mFeSha.Success 'PQShell.Modern.csproj missing FileEngineKitPackageSha256'
        $actualFeSha = (Get-FileHash -LiteralPath $fePkg -Algorithm SHA256).Hash
        Assert-That ($actualFeSha -ieq $mFeSha.Groups[1].Value) "Sza.FileEngineKit SHA-256 mismatch in csproj: expected $($mFeSha.Groups[1].Value), actual $actualFeSha"
        $sidecarSha = ([IO.File]::ReadAllText($feShaFile).Trim() -split '\s+')[0]
        Assert-That ($actualFeSha -ieq $sidecarSha) "Sza.FileEngineKit SHA-256 mismatch in sidecar: expected $sidecarSha, actual $actualFeSha"

        [xml]$nugetXml = [IO.File]::ReadAllText($nugetPath)
        $nugetNoComments = [regex]::Replace([IO.File]::ReadAllText($nugetPath), '(?s)<!--.*?-->', '')
        Assert-That ($nugetNoComments -notmatch '<\s*clear\s*/?\s*>') 'modern/nuget.config must not contain <clear/>'
        $feFeed = @($nugetXml.configuration.packageSources.add) | Where-Object { $_.key -eq 'sza-fileenginekit-local' -and $_.value -eq '..\packages\fileenginekit' }
        Assert-That ($null -ne $feFeed) 'modern/nuget.config missing additive sza-fileenginekit-local source'

        $bridgePath = Join-Path $modernRoot 'Engine\PqFileEngineBridge.cs'
        Assert-That (Test-Path -LiteralPath $bridgePath -PathType Leaf) 'Missing modern/Engine/PqFileEngineBridge.cs'
        $bridgeRaw = [IO.File]::ReadAllText($bridgePath)
        $bridgeCode = Remove-CsCommentsAndStrings $bridgeRaw
        Assert-That ($bridgeRaw -notmatch '\b(OpenSCManagerW|OpenServiceW|QueryServiceStatus|advapi32\.dll|filedoserv)\b') 'PqFileEngineBridge must carry zero Win32 SCM / filedoserv references'
        Assert-That ($bridgeRaw -notmatch '\b(System\.Windows\.Forms|System\.Windows\.Controls|PresentationFramework|MessageBox\.Show)\b') 'PqFileEngineBridge must carry zero WinForms/WPF references'
        Assert-That ($bridgeRaw -notmatch '\.\.\.') 'PqFileEngineBridge must not contain triple-dot ellipsis'
        $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        Assert-That (-not $rxW3Colour.IsMatch($bridgeCode)) 'PqFileEngineBridge must satisfy W3-colour guard'
        foreach ($tok in @('PQSHELL_FILEDO_DISABLE', 'PQSHELL_FILEDO_EXE', 'FILEDO_CLI_DISABLE', 'FILEDO_CLI_EXE', 'ResolveDefaultStateDirectory', 'PreferTierB = true', 'FormatOutcomeMessage')) {
            Assert-That ($bridgeRaw.Contains($tok)) "PqFileEngineBridge missing '$tok'"
        }

        $migratedFiles = @(
            'Lab\LabScreenshotService.cs',
            'Lab\LabModels.cs',
            'Lab\LabCoordinator.cs',
            'Lab\LabInventoryReader.cs',
            'Telemetry\AgentChatMonitorService.cs',
            'Telemetry\TelemetryRunStore.cs',
            'CodeChanges\SafetyNetHealthService.cs',
            'Data\FilePortfolioDataService.cs',
            'Dialogs\ProviderLimitsModel.cs',
            'Dialogs\NewSpecAndRegisterModel.cs',
            'InboxQuiz\InboxQuizDecisionService.cs',
            'InboxQuiz\InboxQuizScanner.cs',
            'InboxQuiz\InboxQuizSpecWriter.cs',
            'Observatory\TranscriptFileLocator.cs',
            'Observatory\WorkerObservatoryCoordinator.cs',
            'Releases\ReleaseLedgerAndPrepReader.cs',
            'RemoteBridge\RemoteDriveFallbackAdapter.cs',
            'RemoteBridge\SessionSkillRemoteHookAdapter.cs',
            'RemoteBridge\RemoteCommandDispatcher.cs',
            'RemoteBridge\RemoteTriageAndReaderService.cs',
            'Terminal\ITerminalReferenceRouter.cs',
            'Voice\DesktopVoiceInputProvider.cs',
            'Workbench\TicketAttachmentIntakeService.cs',
            'Workbench\TicketAttachmentService.cs',
            'Workbench\TicketTimelineService.cs',
            'Workbench\TicketWorkbenchTabManager.cs'
        )
        Assert-That ($migratedFiles.Count -eq 26) 'Expected exactly 26 migrated modern/ files'
        foreach ($rel in $migratedFiles) {
            $mPath = Join-Path $modernRoot $rel
            Assert-That (Test-Path -LiteralPath $mPath -PathType Leaf) "Missing migrated file: $rel"
            $mText = [IO.File]::ReadAllText($mPath)
            Assert-That ($mText.Contains('PqFileEngineBridge.')) "Migrated file '$rel' does not route through PqFileEngineBridge"
        }

        # Live pure-.NET behavioral verification under PQSHELL_FILEDO_DISABLE and FILEDO_CLI_DISABLE alias
        $feType = [PQShell.Modern.Engine.PqFileEngineBridge]
        Assert-That ($feType::IsDisabled()) 'PqFileEngineBridge.IsDisabled() must be true when PQSHELL_FILEDO_DISABLE=1'
        $stateDir = $feType::ResolveDefaultStateDirectory()
        Assert-That ($stateDir -match 'PQShell\\filedo-state$') "Unexpected default isolated state dir: $stateDir"

        try {
            $env:PQSHELL_FILEDO_DISABLE = '0'
            $env:FILEDO_CLI_DISABLE = '1'
            Assert-That (-not $feType::IsDisabled()) 'Primary PQSHELL_FILEDO_DISABLE=0 must override legacy FILEDO_CLI_DISABLE=1'
            $env:PQSHELL_FILEDO_DISABLE = $null
            Assert-That ($feType::IsDisabled()) 'Legacy FILEDO_CLI_DISABLE=1 alias must apply when primary is unset'
        }
        finally {
            $env:PQSHELL_FILEDO_DISABLE = '1'
            $env:FILEDO_CLI_DISABLE = $null
        }

        $feWork = Join-Path $scratch 'fe-bridge-live'
        $feSub = Join-Path $feWork 'sub'
        $feEmpty = Join-Path $feWork 'empty'
        $null = [IO.Directory]::CreateDirectory($feSub)
        $null = [IO.Directory]::CreateDirectory($feEmpty)
        $srcFile = Join-Path $feWork 'sample.txt'
        $nestedFile = Join-Path $feSub 'nested.txt'
        [IO.File]::WriteAllText($srcFile, 'hello-fe')
        [IO.File]::WriteAllText($nestedFile, 'nested-fe')

        $topFiles = $feType::ListFiles($feWork, '*', [IO.SearchOption]::TopDirectoryOnly)
        Assert-That ($topFiles.Length -eq 1 -and [IO.Path]::GetFileName($topFiles[0]) -eq 'sample.txt') "ListFiles top-only mismatch: $($topFiles -join ',')"
        $allFiles = $feType::ListFiles($feWork, '*.txt', [IO.SearchOption]::AllDirectories, $true)
        Assert-That ($allFiles.Length -eq 2) "ListFiles recursive+ignoreInaccessible expected 2, got $($allFiles.Length)"
        $dirs = $feType::ListDirectories($feWork)
        Assert-That ($dirs.Length -eq 2) "ListDirectories expected 2, got $($dirs.Length)"
        Assert-That ($feType::IsDirectoryEmpty($feEmpty)) 'IsDirectoryEmpty must be true for empty dir'
        Assert-That (-not $feType::IsDirectoryEmpty($feSub)) 'IsDirectoryEmpty must be false for non-empty dir'

        $atomicDst = Join-Path $feWork 'copied-atomic.txt'
        $bytes = $feType::CopyFileAtomic($srcFile, $atomicDst, $true)
        Assert-That ($bytes -eq 8 -and [IO.File]::ReadAllText($atomicDst) -ceq 'hello-fe') "CopyFileAtomic mismatch: bytes=$bytes"
        Assert-That (@([IO.Directory]::GetFiles($feWork, '*.tmp')).Count -eq 0) 'CopyFileAtomic left .tmp files behind'

        $u1 = $feType::CopyFileUnique($srcFile, $feWork, 'note.txt', 10)
        $u2 = $feType::CopyFileUnique($srcFile, $feWork, 'note.txt', 10)
        Assert-That ([IO.Path]::GetFileName($u1) -ceq '01__note.txt' -and [IO.Path]::GetFileName($u2) -ceq '02__note.txt') "CopyFileUnique mismatch: $u1 | $u2"

        Assert-That ($feType::DeleteFile($u2, $true, $true)) 'DeleteFile must return true for existing file'
        Assert-That (-not (Test-Path -LiteralPath $u2)) 'DeleteFile did not delete file'
        $feType::DeleteEmptyDirectory($feEmpty)
        Assert-That (-not (Test-Path -LiteralPath $feEmpty)) 'DeleteEmptyDirectory did not delete empty dir'
        $feType::DeleteDirectoryRecursive($feSub)
        Assert-That (-not (Test-Path -LiteralPath $feSub)) 'DeleteDirectoryRecursive did not delete sub dir'

        foreach ($kind in [Enum]::GetValues([Sza.FileEngineKit.FileEngineOutcomeKind])) {
            $msg = $feType::FormatOutcomeMessage($kind)
            Assert-That (-not [string]::IsNullOrWhiteSpace($msg)) "FormatOutcomeMessage returned empty for $kind"
            Assert-That (-not $msg.Contains('...')) "FormatOutcomeMessage must not contain triple-dot for $kind"
            Assert-That ($msg -notmatch '(?i)filedo') "FormatOutcomeMessage must not leak raw engine name for $kind"
        }

        # E1 (WINDOWS-FILE-ENGINE 0.1): manifest parsing, commands[] separation, option filtering, and cache key
        $synManifestJson = '{"cliVersion":"1.2","commands":[{"name":"window-only"}],"families":[{"name":"target-first","operations":[{"name":"list","options":["--json","--depth","nohist"]},{"name":"copy","options":["--json"]}]}]}'
        $fakeExe = Join-Path $scratch 'fake-filedo.exe'
        $stamp1 = [DateTime]::SpecifyKind([DateTime]::new(2026, 12, 26, 10, 0, 0), [DateTimeKind]::Utc)
        $stamp2 = $stamp1.AddSeconds(5)
        [Sza.FileEngineKit.FileEngineManifest]$parsedManifest = $null
        [string]$parseErr = ''
        Assert-That ([Sza.FileEngineKit.FileEngineManifest]::TryParse($synManifestJson, $fakeExe, $stamp1, [ref]$parsedManifest, [ref]$parseErr)) "E1 TryParse failed: $parseErr"
        Assert-That ($parsedManifest.HasOperation('list')) 'E1 manifest must include families[].operations[] entry list'
        Assert-That (-not $parsedManifest.HasOperation('window-only')) 'E1 manifest must exclude commands[] window-only entry'
        Assert-That ($parsedManifest.SupportsNoHist('list')) 'E1 list must support nohist'
        Assert-That (-not $parsedManifest.SupportsNoHist('copy')) 'E1 copy must not claim nohist when absent'
        $filteredCopyOpts = @($parsedManifest.FilterSupportedOptions('copy', [string[]]@('--json', 'nohist')))
        Assert-That ($filteredCopyOpts.Count -eq 1 -and $filteredCopyOpts[0] -ceq '--json') "E1 FilterSupportedOptions must drop unsupported nohist (got $($filteredCopyOpts -join ','))"

        $e1Cache = [Sza.FileEngineKit.FileEngineManifestCache]::new()
        # Hashing the key is the FMSWIN-1298 regression: 0.1.0 threw System.OverflowException on Put/TryGet and live Resolve.
        $e1Cache.Put($parsedManifest)
        $e1Key = [Sza.FileEngineKit.FileEngineManifestCacheKey]::new($fakeExe, $stamp1, '1.2')
        [Sza.FileEngineKit.FileEngineManifest]$cachedManifest = $null
        Assert-That ($e1Cache.TryGet($e1Key, [ref]$cachedManifest) -and [object]::ReferenceEquals($cachedManifest, $parsedManifest)) 'E1 cache must return the manifest stored under (exe, write time, cliVersion)'
        foreach ($missKey in @(
            [Sza.FileEngineKit.FileEngineManifestCacheKey]::new($fakeExe, $stamp2, '1.2'),
            [Sza.FileEngineKit.FileEngineManifestCacheKey]::new($fakeExe, $stamp1, '1.3')
        )) {
            Assert-That (-not $e1Cache.TryGet($missKey, [ref]$cachedManifest)) 'E1 cache must miss on a changed write time or cliVersion'
        }

        # E2 (WINDOWS-FILE-ENGINE 0.1): resolution priority and version ordering
        $savedExeOverride = $env:PQSHELL_FILEDO_EXE
        try {
            $missingOverride = Join-Path $scratch 'does-not-exist-filedo.exe'
            $disc = [Sza.FileEngineKit.FileEngineDiscovery]::new([Sza.FileEngineKit.DefaultFileEngineDiscoveryEnvironment]::new(), $e1Cache)
            $discOpts = [Sza.FileEngineKit.FileEngineDiscoveryOptions]::new()
            $discOpts.AppEnvPrefix = 'PQSHELL'
            $discOpts.MinCliVersion = '1.0'
            $discOpts.ProbeTimeoutMs = 2000

            $env:PQSHELL_FILEDO_DISABLE = '1'
            $env:PQSHELL_FILEDO_EXE = $missingOverride
            $resDisabled = $disc.Resolve($discOpts)
            Assert-That ((-not $resDisabled.Resolved) -and $resDisabled.Source -eq [Sza.FileEngineKit.FileEngineSourceKind]::Disabled -and $resDisabled.FallbackKind -eq [Sza.FileEngineKit.FileEngineFallbackKind]::Disabled) 'E2 disable switch must beat PQSHELL_FILEDO_EXE override'

            # Switch off: a missing override falls through to an installed copy when this machine has one.
            $env:PQSHELL_FILEDO_DISABLE = '0'
            $resLive = $disc.Resolve($discOpts)
            Assert-That ($resLive.Source -ne [Sza.FileEngineKit.FileEngineSourceKind]::Disabled -and $resLive.Source -ne [Sza.FileEngineKit.FileEngineSourceKind]::EnvironmentOverride) "E2 missing override must not resolve as disabled or override (got $($resLive.Source))"
            if ($resLive.Resolved) {
                Assert-That ($resLive.Manifest.HasOperation('list')) 'E1 live manifest must advertise list'
            }
            else {
                Assert-That ($resLive.FallbackKind -ne [Sza.FileEngineKit.FileEngineFallbackKind]::None) 'E2 unresolved engine must name a fallback kind'
            }
        }
        finally {
            $env:PQSHELL_FILEDO_DISABLE = '1'
            if ($null -eq $savedExeOverride) { Remove-Item Env:\PQSHELL_FILEDO_EXE -ErrorAction SilentlyContinue } else { $env:PQSHELL_FILEDO_EXE = $savedExeOverride }
        }
        [Sza.FileEngineKit.FileEngineVersion]$v12a = $null
        [Sza.FileEngineKit.FileEngineVersion]$v12b = $null
        [Sza.FileEngineKit.FileEngineVersion]$v13 = $null
        Assert-That ([Sza.FileEngineKit.FileEngineVersion]::TryParse('1.2', [ref]$v12a) -and [Sza.FileEngineKit.FileEngineVersion]::TryParse('1.2', [ref]$v12b) -and [Sza.FileEngineKit.FileEngineVersion]::TryParse('1.3', [ref]$v13)) 'E2 FileEngineVersion.TryParse failed'
        Assert-That ($v12a.CompareTo($v12b) -eq 0 -and $v13.CompareTo($v12a) -gt 0) 'E2 FileEngineVersion comparison mismatch (1.2 == 1.2, 1.3 > 1.2)'
        Assert-That ($v12a.GetHashCode() -eq $v12b.GetHashCode()) 'E2 equal FileEngineVersion values must hash equally'

        # E3 (WINDOWS-FILE-ENGINE 0.1): fallback boundary matrix
        foreach ($fk in @(
            [Sza.FileEngineKit.FileEngineFallbackKind]::MissingExecutable,
            [Sza.FileEngineKit.FileEngineFallbackKind]::MissingCarriedMarker,
            [Sza.FileEngineKit.FileEngineFallbackKind]::BlockedOrQuarantined,
            [Sza.FileEngineKit.FileEngineFallbackKind]::StartFailed,
            [Sza.FileEngineKit.FileEngineFallbackKind]::UnsupportedVerbOrOption,
            [Sza.FileEngineKit.FileEngineFallbackKind]::InvalidOutput,
            [Sza.FileEngineKit.FileEngineFallbackKind]::EngineCrashBeforeMutation
        )) {
            Assert-That ([Sza.FileEngineKit.FileEngineFallbackPolicy]::ShouldTriggerFallback($fk)) "E3 $fk must trigger fallback"
        }
        Assert-That (-not [Sza.FileEngineKit.FileEngineFallbackPolicy]::ShouldTriggerFallback([Sza.FileEngineKit.FileEngineFallbackKind]::None)) 'E3 None must not trigger fallback'
        foreach ($opCase in @(
            @(11, 'target-missing', 'failed'),
            @(2, 'file-in-use', 'not-proven'),
            @(13, 'volume-full', 'failed'),
            @(12, 'access-denied', 'failed'),
            @(12, 'protected-target', 'failed'),
            @(10, 'exists', 'failed'),
            @(16, 'cancelled', 'stopped'),
            @(20, 'container-error', 'failed'),
            @(24, 'container-busy', 'not-proven')
        )) {
            Assert-That ([Sza.FileEngineKit.FileEngineFallbackPolicy]::IsNeverFallbackOperationalOutcome([int]$opCase[0], [string]$opCase[1], [string]$opCase[2])) "E3 operational outcome ($($opCase -join ',')) must never trigger fallback"
        }
        $inUseRes = [Sza.FileEngineKit.FileEngineFallbackPolicy]::ClassifyOutcome(2, '{"command":"copy","status":"not-proven","verdict":"Not proven","exitCode":2,"reason":"file-in-use"}', $null, $false, $false, [Sza.FileEngineKit.FileEngineFallbackKind]::None, 'copy')
        Assert-That ((-not $inUseRes.ShouldFallback) -and $inUseRes.OutcomeKind -eq [Sza.FileEngineKit.FileEngineOutcomeKind]::FileInUse) 'E3 ClassifyOutcome file-in-use must return FileInUse without fallback'
        $cancelRes = [Sza.FileEngineKit.FileEngineFallbackPolicy]::ClassifyOutcome(16, '{"command":"copy","status":"stopped","verdict":"Stopped","exitCode":16,"reason":"cancelled"}', $null, $true, $false, [Sza.FileEngineKit.FileEngineFallbackKind]::None, 'copy')
        Assert-That ((-not $cancelRes.ShouldFallback) -and $cancelRes.OutcomeKind -eq [Sza.FileEngineKit.FileEngineOutcomeKind]::Stopped) 'E3 ClassifyOutcome cancelled must return Stopped without fallback'

        # E4 (WINDOWS-FILE-ENGINE 0.1): state isolation and vd redirect omission
        $isoOpts = [Sza.FileEngineKit.FileEngineIsolationOptions]::new()
        $isoOpts.ProductName = 'PQShell'
        $isoOpts.StateDirectory = $stateDir
        $isoOpts.SuppressHistory = $true
        $planList = [Sza.FileEngineKit.FileEngineIsolation]::BuildLaunchPlan('list', [string[]]@('list', 'C:\tmp'), $parsedManifest, $isoOpts, $null, $null, $null, $true)
        Assert-That ($planList.EnvironmentVariables['FILEDO_STATE_DIR'] -ceq $stateDir -and $planList.IncludesNoHist -and ($planList.Arguments -contains 'nohist') -and ($planList.Arguments -contains '--json') -and (-not $planList.OmittedStateRedirectForVd)) 'E4 list plan must isolate FILEDO_STATE_DIR and pass nohist/--json'
        $planCopy = [Sza.FileEngineKit.FileEngineIsolation]::BuildLaunchPlan('copy', [string[]]@('copy', 'a', 'b'), $parsedManifest, $isoOpts, $null, $null, $null, $true)
        Assert-That ($planCopy.EnvironmentVariables['FILEDO_STATE_DIR'] -ceq $stateDir -and (-not $planCopy.IncludesNoHist) -and ($planCopy.Arguments -notcontains 'nohist')) 'E4 copy plan must isolate FILEDO_STATE_DIR and omit unsupported nohist'
        $planVd = [Sza.FileEngineKit.FileEngineIsolation]::BuildLaunchPlan('vd list', [string[]]@('vd', 'list'), $parsedManifest, $isoOpts, $null, $null, $null, $true)
        Assert-That ($planVd.IsVirtualDiskOperation -and $planVd.OmittedStateRedirectForVd -and (-not $planVd.EnvironmentVariables.ContainsKey('FILEDO_STATE_DIR'))) 'E4 vd list plan must omit private FILEDO_STATE_DIR redirect'
    }

    Run-Case '34. Ticket Flow Board shell wiring, tear-off spec, state round-trip, glyphs, F1 help, and W2/W3/W8 guard (CANONR-1150)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

        # Descriptor contract
        $waveDescs = [PQShell.Modern.Modules.PqModuleDescriptor]::CreateDefaultWaveDescriptors()
        $flowDesc = $waveDescs | Where-Object { $_.Id -ceq [PQShell.Modern.Modules.PqSurfaceIds]::TicketFlowBoard } | Select-Object -First 1
        Assert-That ($null -ne $flowDesc) 'Missing PqSurfaceIds.TicketFlowBoard descriptor'
        Assert-That ($flowDesc.Id -ceq 'ticket-flow-board' -and
                     $flowDesc.Title -ceq 'Ticket Flow' -and
                     $flowDesc.Order -eq 12 -and
                     $flowDesc.SectionId -ceq 'workspace' -and
                     $flowDesc.SectionTitle -ceq 'Workspace' -and
                     $flowDesc.IconId -ceq 'pq.flow' -and
                     $flowDesc.IdentityInk -ceq 'pq.workspace' -and
                     $flowDesc.HelpTopicKey -ceq 'module.ticket-flow-board' -and
                     $flowDesc.SupportedHostModes -eq [PQShell.Modern.Modules.PqModuleHostMode]::Both -and
                     $flowDesc.DefaultTearOffWidth -eq 1280 -and
                     $flowDesc.DefaultTearOffHeight -eq 760 -and
                     $flowDesc.MinTearOffWidth -eq 760 -and
                     $flowDesc.MinTearOffHeight -eq 480) `
            'Ticket Flow descriptor metadata or tear-off bounds mismatch'

        # ModernUiState backward-compatible defaults, normalization, and round-trip persistence
        $fbRoot = Join-Path $scratch 'flow-board-settings-state'
        $null = [IO.Directory]::CreateDirectory($fbRoot)
        [IO.File]::WriteAllText((Join-Path $fbRoot 'modern-ui-state.json'), '{"SchemaVersion":1,"Theme":"Dark"}')
        $fbLoaded = [PQShell.Modern.State.ModernUiStateStore]::Load($fbRoot)
        Assert-That ($fbLoaded.FlowBoardViewMode -ceq 'flow-canvas' -and
                     $fbLoaded.FlowBoardShowReady24h -and
                     (-not $fbLoaded.FlowBoardRobotsOnly) -and
                     $fbLoaded.FlowBoardProjectFilter -ceq '') `
            'Older modern-ui-state.json must default FlowBoardViewMode=flow-canvas, ShowReady24h=true, RobotsOnly=false, ProjectFilter=empty'

        $fbStoreType = [PQShell.Modern.State.ModernUiStateStore]
        Assert-That ($fbStoreType::NormalizeFlowBoardViewMode('invalid') -ceq 'flow-canvas' -and
                     $fbStoreType::NormalizeFlowBoardViewMode('STAGE-COLUMNS') -ceq 'stage-columns' -and
                     $fbStoreType::NormalizeFlowBoardViewMode('columns') -ceq 'stage-columns' -and
                     $fbStoreType::NormalizeFlowBoardViewMode('kanban') -ceq 'stage-columns' -and
                     $fbStoreType::NormalizeFlowBoardProjectFilter('  demo-app  ') -ceq 'demo-app' -and
                     $fbStoreType::NormalizeFlowBoardProjectFilter($null) -ceq '') `
            'FlowBoard ModernUiStateStore normalization mismatch'

        $fbLoaded.FlowBoardViewMode = 'stage-columns'
        $fbLoaded.FlowBoardShowReady24h = $false
        $fbLoaded.FlowBoardRobotsOnly = $true
        $fbLoaded.FlowBoardProjectFilter = 'demo-app'
        [PQShell.Modern.State.ModernUiStateStore]::Save($fbLoaded, $fbRoot)
        $fbReloaded = [PQShell.Modern.State.ModernUiStateStore]::Load($fbRoot)
        Assert-That ($fbReloaded.FlowBoardViewMode -ceq 'stage-columns' -and
                     (-not $fbReloaded.FlowBoardShowReady24h) -and
                     $fbReloaded.FlowBoardRobotsOnly -and
                     $fbReloaded.FlowBoardProjectFilter -ceq 'demo-app') `
            'FlowBoard preferences round-trip mismatch in modern-ui-state.json'

        # PqKitHost setters/events and pq.flow glyph coverage
        $hostText = [IO.File]::ReadAllText($hostPath)
        foreach ($tok in @('FlowBoardViewMode', 'FlowBoardShowReady24h', 'FlowBoardRobotsOnly', 'FlowBoardProjectFilter', 'FlowBoardSettingsChanged', 'AutoRefreshChanged', 'SetFlowBoardViewMode', 'SetFlowBoardShowReady24h', 'SetFlowBoardRobotsOnly', 'SetFlowBoardProjectFilter')) {
            Assert-That ($hostText.Contains($tok)) "PqKitHost.cs missing '$tok'"
        }
        $glyphText = [IO.File]::ReadAllText($glyphsPath)
        Assert-That ($glyphText -match '\["pq\.flow"\]') 'Missing pq.flow glyph in PqKitGlyphs.cs'

        # Live F1 help catalog resolution, all 7 anchors, overview cross-link, and house style
        $catalog = [PQShell.Modern.Help.PqContextHelpCatalog]::Default
        $ovRes = $catalog.Resolve('pqshell-main', '')
        Assert-That ($ovRes.Found -and $ovRes.Topic.RelatedTopicIds -contains 'module.ticket-flow-board') 'Overview help topic must link module.ticket-flow-board'
        foreach ($key in @('module.ticket-flow-board', 'ticket-flow-board', 'pqshell-module-ticket-flow-board')) {
            $fRes = $catalog.Resolve($key, '')
            Assert-That ($fRes.Found -and $null -ne $fRes.Topic -and $fRes.Topic.Title -ceq 'Ticket Flow') "Help key '$key' missing or title mismatch"
        }
        $fbTopic = $catalog.GetTopic('module.ticket-flow-board')
        foreach ($anchor in @('view-modes', 'stage-stepper', 'active-robots', 'filters-search', 'reorder-pin', 'steering-cancel', 'tear-off-refresh')) {
            $aRes = $catalog.Resolve('module.ticket-flow-board', $anchor)
            Assert-That ($aRes.Found -and $aRes.Anchor -ceq $anchor) "Help anchor '$anchor' did not resolve on module.ticket-flow-board"
        }
        $fbMd = $fbTopic.RenderMarkdown($catalog)
        foreach ($term in @('Flow Canvas', 'Stage Columns', 'order=rank', 'Show Ready (24h)', 'Worker Observatory', 'pq move', 'update.ps1 -Status Archived')) {
            Assert-That ($fbMd.Contains($term)) "module.ticket-flow-board rendered Markdown missing '$term'"
        }
        Assert-That ($fbMd -notmatch '\.\.\.' -and $fbMd -notmatch '[\u2013\u2014]' -and $fbMd -notmatch 'https?://') `
            'House style or offline-URL violation in module.ticket-flow-board rendered Markdown'

        # Module, registry, and shell wiring
        $fbDir = Join-Path $modernRoot 'FlowBoard'
        $fbPanelPath = Join-Path $fbDir 'TicketFlowBoardPanelModule.cs'
        Assert-That (Test-Path -LiteralPath $fbPanelPath -PathType Leaf) 'Missing FlowBoard/TicketFlowBoardPanelModule.cs'
        $fbPanelText = [IO.File]::ReadAllText($fbPanelPath)
        foreach ($tok in @('class TicketFlowBoardPanelModule : IPqPanelModule, IDisposable', 'WindowKind.SinglePage', 'Modal = false', 'HelpSurface = HelpTopicKey', 'HelpId = HelpTopicKey', 'ITicketWorkbenchOpener', 'ISelectiveSessionLauncher', 'IWorkerObservatoryOpener', 'DispatcherTimer', 'AutoRefreshChanged', '_host.AutoRefresh', 'RichSurfacePaletteResolver', 'SetFlowBoardViewMode', 'SetFlowBoardShowReady24h', 'SetFlowBoardRobotsOnly', 'SetFlowBoardProjectFilter')) {
            Assert-That ($fbPanelText.Contains($tok)) "TicketFlowBoardPanelModule.cs missing '$tok'"
        }

        $regText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'))
        foreach ($tok in @('using PQShell.Modern.FlowBoard;', 'TicketFlowBoardPanelModule? TicketFlowBoardModule', 'PqSurfaceIds.TicketFlowBoard => CreateTicketFlowBoardModule', 'CreateTicketFlowBoardModule(', 'SetSessionLauncher(', 'SetObservatoryOpener(', 'RegistryWorkerObservatoryOpener')) {
            Assert-That ($regText.Contains($tok)) "PqModuleRegistry.cs missing '$tok'"
        }

        $shellText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ModernShellWindow.cs'))
        foreach ($tok in @('using PQShell.Modern.FlowBoard;', 'public TicketFlowBoardPanelModule? TicketFlowBoardModule', 'Registry.TicketFlowBoardModule.SetSessionLauncher(_selectiveSessionLauncher)', 'ShellWorkerObservatoryOpener', 'OnFlowBoardSnapshotUpdated', 'Registry.TicketFlowBoardModule?.IsViewCreated == true', 'Registry.TicketFlowBoardModule?.Dispose();')) {
            Assert-That ($shellText.Contains($tok)) "ModernShellWindow.cs missing '$tok'"
        }

        # W2 / W3 / W8 / zero-hex / zero-network / house-style guard across modern/FlowBoard/*.cs with negative self-checks
        $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
        $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
        $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
        $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
        $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
        $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')
        $rxNet = [regex]::new('System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bWebListener\b|\bIPEndPoint\b|\bIPAddress\b|\bSocket\b|\bWebSocket\b|\bHttpClient\b')

        Assert-That ($rxW2Control.IsMatch('new Button()')) 'Guard self-check failed: W2-control'
        Assert-That ($rxW3Colour.IsMatch('var h = "#AABBCC";')) 'Guard self-check failed: W3-colour hex'
        Assert-That ($rxW8WinForms.IsMatch('MessageBox.Show("x");')) 'Guard self-check failed: W8-winforms'
        Assert-That ($rxNet.IsMatch('new TcpListener()')) 'Guard self-check failed: network API'

        $fbXaml = @(Get-ChildItem -LiteralPath $fbDir -Filter '*.xaml' -File)
        Assert-That ($fbXaml.Count -eq 0) 'W2-xaml violation: private .xaml found under modern/FlowBoard/'

        $fbCs = @(Get-ChildItem -LiteralPath $fbDir -Filter '*.cs' -File)
        Assert-That ($fbCs.Count -ge 10) "Expected >= 10 C# files under modern/FlowBoard/, got $($fbCs.Count)"
        foreach ($ff in $fbCs) {
            $raw = [IO.File]::ReadAllText($ff.FullName)
            $code = Remove-CsCommentsAndStrings $raw
            Assert-That (-not $rxW2Control.IsMatch($code)) "W2-control violation in $($ff.Name)"
            Assert-That (-not $rxW2Template.IsMatch($code)) "W2-template violation in $($ff.Name)"
            Assert-That (-not $rxW2KitStyle.IsMatch($code)) "W2-kit-style violation in $($ff.Name)"
            Assert-That (-not $rxW2WinSub.IsMatch($code)) "W2-window-subclass violation in $($ff.Name)"
            Assert-That (-not $rxW3Colour.IsMatch($raw)) "W3-colour/hex violation in $($ff.Name)"
            Assert-That (-not $rxW8WinForms.IsMatch($code)) "W8-winforms violation in $($ff.Name)"
            Assert-That (-not $rxNet.IsMatch($code)) "Network listener/client API forbidden in $($ff.Name)"
            Assert-That (-not $raw.Contains('...')) "Triple-dot ellipsis forbidden in $($ff.Name); use .."
            Assert-That ($raw -notmatch '[\u2013\u2014]') "En/em-dash forbidden in $($ff.Name); use plain hyphen -"
        }
    }

    Run-Case '35. Tear-off header submenu wiring across registered modules (CANONR-1398)' {
        $shellPath = Join-Path $modernUiRoot 'ModernShellWindow.cs'
        $shellText = [IO.File]::ReadAllText($shellPath)
        $shellCode = Remove-CsCommentsAndStrings $shellText

        Assert-That ('WireTearOffHeaderCommands(module.GetOrCreateContent(PqModuleHostMode.TearOffWindow))' -match 'WireTearOffHeaderCommands\s*\(\s*module\.GetOrCreateContent') 'Guard self-check failed: tear-off wiring pattern'
        Assert-That (-not ('OpenTearOffWindow(string x)' -match 'WireTearOffHeaderCommands\s*\(\s*module\.GetOrCreateContent')) 'Guard self-check failed: negative wiring pattern'

        Assert-That ($shellCode -match 'WireTearOffHeaderCommands\s*\(') 'ModernShellWindow.cs must expose central WireTearOffHeaderCommands'
        Assert-That ($shellCode -match 'content\.Commands\s*=\s*content\.Commands\.Select\s*\(\s*OpenSubmenuOnClick\s*\)') 'WireTearOffHeaderCommands must route header commands through OpenSubmenuOnClick'
        Assert-That ($shellCode -match 'ConditionalWeakTable<PageContent') 'Tear-off wiring must stay idempotent across reopen/resume'
        Assert-That ($shellCode -match 'OpenTearOffWindow[\s\S]*?WireTearOffHeaderCommands\s*\(\s*module\.GetOrCreateContent\s*\(\s*PqModuleHostMode\.TearOffWindow\s*\)[\s\S]*?CreateTearOffWindowSpec') 'OpenTearOffWindow must wire TearOffWindow content before creating the tear-off spec'

        $obsText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Observatory\WorkerObservatoryPanelModule.cs'))
        Assert-That ($obsText -match 'OpenSubmenuOnClick') 'WorkerObservatoryPanelModule.cs must keep its existing submenu wiring'

        $moduleFiles = @(Get-ChildItem -LiteralPath $modernRoot -Filter '*Module.cs' -Recurse | Where-Object {
            $_.FullName -notmatch '\\(bin|obj)\\' -and ([IO.File]::ReadAllText($_.FullName) -match 'CreateTearOffWindowSpec\(')
        })
        Assert-That ($moduleFiles.Count -ge 15) "Expected >= 15 modules with CreateTearOffWindowSpec, found $($moduleFiles.Count)"
        $dupes = @($moduleFiles | Where-Object {
            $_.Name -notlike 'WorkerObservatory*' -and ([IO.File]::ReadAllText($_.FullName) -match 'OpenSubmenuOnClick')
        })
        Assert-That ($dupes.Count -eq 0) "Tear-off submenu wiring must stay central, per-module duplication in: $(($dupes | ForEach-Object { $_.Name }) -join ', ')"
    }

    Run-Case '36. Sza.ExchangeKit.Core vendoring, hash target, nuget mapping, zero WinForms/worker, and QrCodeMatrix (CANONR-1320)' {
        $ekcDir = Join-Path $guiRoot 'packages\exchangekitcore'
        $ekcVersion = '26.1228.1204'
        $ekcPkg = Join-Path $ekcDir "Sza.ExchangeKit.Core.$ekcVersion.nupkg"
        $ekcShaFile = $ekcPkg + '.sha256'
        Assert-That (Test-Path -LiteralPath $ekcPkg -PathType Leaf) "Missing vendored Sza.ExchangeKit.Core.$ekcVersion.nupkg"
        Assert-That (Test-Path -LiteralPath $ekcShaFile -PathType Leaf) "Missing Sza.ExchangeKit.Core.$ekcVersion.nupkg.sha256 sidecar"
        $allEkcPkgs = @(Get-ChildItem -LiteralPath $ekcDir -Filter 'Sza.ExchangeKit.Core.*.nupkg' -File)
        Assert-That ($allEkcPkgs.Count -eq 1 -and $allEkcPkgs[0].Name -ceq "Sza.ExchangeKit.Core.$ekcVersion.nupkg") "Expected exactly one vendored Sza.ExchangeKit.Core package ($ekcVersion), found: $(($allEkcPkgs | ForEach-Object Name) -join ', ')"

        $csprojText = [IO.File]::ReadAllText($csprojPath)
        Assert-That ($csprojText -match '<UseWindowsForms>false</UseWindowsForms>') 'PQShell.Modern.csproj must keep UseWindowsForms=false'
        Assert-That ($csprojText -match "<PackageReference\s+Include=`"Sza\.ExchangeKit\.Core`"\s+Version=`"$([regex]::Escape($ekcVersion))`"\s*/>") "PQShell.Modern.csproj must pin Sza.ExchangeKit.Core $ekcVersion"
        Assert-That ($csprojText -match "<ExchangeKitCorePackageFile>\.\.\\packages\\exchangekitcore\\Sza\.ExchangeKit\.Core\.26\.1228\.1204\.nupkg</ExchangeKitCorePackageFile>") 'PQShell.Modern.csproj missing ExchangeKitCorePackageFile'
        Assert-That ($csprojText -match 'Target\s+Name="VerifyExchangeKitCorePackageHash"\s+BeforeTargets="BeforeBuild"') 'PQShell.Modern.csproj missing VerifyExchangeKitCorePackageHash target'
        $mEkcSha = [regex]::Match($csprojText, '<ExchangeKitCorePackageSha256>([0-9a-fA-F]{64})</ExchangeKitCorePackageSha256>')
        Assert-That $mEkcSha.Success 'PQShell.Modern.csproj missing ExchangeKitCorePackageSha256'
        $actualEkcSha = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($ekcPkg)))
        Assert-That ($actualEkcSha -ieq $mEkcSha.Groups[1].Value) "Sza.ExchangeKit.Core SHA-256 mismatch in csproj: expected $($mEkcSha.Groups[1].Value), actual $actualEkcSha"
        $ekcSidecarSha = ([IO.File]::ReadAllText($ekcShaFile).Trim() -split '\s+')[0]
        Assert-That ($actualEkcSha -ieq $ekcSidecarSha) "Sza.ExchangeKit.Core SHA-256 mismatch in sidecar: expected $ekcSidecarSha, actual $actualEkcSha"

        $nugetText = [IO.File]::ReadAllText($nugetPath)
        [xml]$nugetXml = $nugetText
        $nugetNoComments = [regex]::Replace($nugetText, '(?s)<!--.*?-->', '')
        Assert-That ($nugetNoComments -notmatch '<\s*clear\s*/?\s*>') 'modern/nuget.config must not contain <clear/>'
        $ekcFeed = @($nugetXml.configuration.packageSources.add) | Where-Object { $_.key -eq 'sza-exchangekitcore-local' -and $_.value -eq '..\packages\exchangekitcore' }
        Assert-That ($null -ne $ekcFeed) 'modern/nuget.config missing additive sza-exchangekitcore-local source'
        $ekcMap = @($nugetXml.configuration.packageSourceMapping.packageSource) | Where-Object { $_.key -eq 'sza-exchangekitcore-local' }
        Assert-That ($null -ne $ekcMap -and (@($ekcMap.package) | Where-Object { $_.pattern -eq 'Sza.ExchangeKit.Core' }).Count -ge 1) 'modern/nuget.config missing packageSourceMapping for Sza.ExchangeKit.Core'
        $idxEkc = $nugetText.IndexOf('key="sza-exchangekitcore-local"', $nugetText.IndexOf('<packageSourceMapping>', [StringComparison]::Ordinal), [StringComparison]::Ordinal)
        $idxWild = $nugetText.IndexOf('pattern="Sza.*"', [StringComparison]::Ordinal)
        Assert-That ($idxEkc -gt 0 -and $idxWild -gt $idxEkc) 'Sza.ExchangeKit.Core mapping must appear before Sza.* catch-all'

        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $ekcZip = [IO.Compression.ZipFile]::OpenRead($ekcPkg)
        try {
            $entryNames = @($ekcZip.Entries | ForEach-Object { $_.FullName })
            Assert-That ($entryNames -contains 'lib/net10.0-windows7.0/Sza.ExchangeKit.Core.dll') 'Core nupkg missing net10.0-windows7.0 DLL'
            Assert-That ($entryNames -contains 'sza-library.json') 'Core nupkg missing sza-library.json'
            Assert-That ($entryNames -contains 'LICENSE.txt') 'Core nupkg missing LICENSE.txt'
            $badEntries = @($entryNames | Where-Object { $_ -match '(?i)(winforms|zxing|fms-share-worker|buildTransitive)' })
            Assert-That ($badEntries.Count -eq 0) "Core nupkg contains forbidden assets: $($badEntries -join ', ')"
        }
        finally {
            $ekcZip.Dispose()
        }

        Assert-That (-not (Test-Path -LiteralPath (Join-Path $modernRoot 'RemoteBridge\QrCodeMatrix.cs'))) 'Local RemoteBridge/QrCodeMatrix.cs must be removed after adopting Sza.ExchangeKit.Core'
        $workers = @(Get-ChildItem -LiteralPath $guiRoot -Filter 'fms-share-worker.exe' -Recurse -ErrorAction SilentlyContinue)
        Assert-That ($workers.Count -eq 0) "Unexpected fms-share-worker.exe under gui/: $(($workers | ForEach-Object FullName) -join ', ')"

        . (Join-Path $PSScriptRoot '_pqshell-exchangekitcore-ref.ps1')
        $null = Get-PqExchangeKitCoreTestSupport -RepoRoot $repoRoot
        $qrSample = [QrCodeMatrix]::Encode('pqshell-v1', [QrErrorCorrectionLevel]::Medium)
        Assert-That ($qrSample.Version -eq 1 -and $qrSample.Size -eq 21 -and $qrSample.TotalSize -eq 29) 'Core QrCodeMatrix round-trip mismatch'
    }
}
finally {
    $env:SZA_DELIVERY_ROOT = $savedDeliveryRoot
    $env:PQSHELL_FILEDO_DISABLE = $savedFileDoDisable
    $env:FILEDO_CLI_DISABLE = $savedLegacyFileDoDisable
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$clock.Stop()
$summary = ('pqshell-modern-shell: {0} case(s), {1} passed, {2} failed, {3:N1} s' -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
Write-Host $summary -ForegroundColor $(if ($failed -eq 0) { 'Green' } else { 'Red' })
exit $(if ($failed -eq 0) { 0 } else { 1 })
