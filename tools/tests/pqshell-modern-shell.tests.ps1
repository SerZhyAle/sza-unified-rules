#requires -Version 7.0
<#
.SYNOPSIS
    Static checks and live pure-.NET tests for the modern PQShell host, module shell, data adapter,
    persistent tables, rich surface hosts, core dashboard panels, and operational dialogs parity
    (CANONR-0958, CANONR-0959, CANONR-0960, CANONR-0961, CANONR-0962).
.DESCRIPTION
    Verifies tools/harness/portfolio/gui/modern/ without running dotnet build or modifying
    legacy tools/harness/portfolio/gui/src/*.vb. Uses throwaway scratch state where needed.
    Cases:
      1  PQShell.Modern.csproj contract: net10.0-windows WPF, nullable enabled, pinned Sza.UiKit 0.19.1,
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
         install hints, hold release, rater validation, parallel On/ultracode mapping, and Claude
         weekly reserve/noOpus (CANONR-0961)
      19 New Spec (0-100/Auto complexity mapping, type prefix/pin coupling, blank slug, attachments,
         clipboard paste, exit-code-3 -AllowClosedDuplicate) and Register Project (6 permission
         modes, default-off auto-enable, error guidance) (CANONR-0961)
      20 Doctor (ANSI-clean output, verdict badge, next steps, copyable summary), Reports (Daily,
         Open Problems, Dry-Run severity styling), About (ABOUT-PAGE rules 1-5 reading
         CANON_VERSION), working-area clamping, two-dot copy, and
         OperationalDialogCoordinator/ModernShellWindow wiring (CANONR-0961)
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

try {
    $csprojPath = Join-Path $modernRoot 'PQShell.Modern.csproj'
    $nugetPath = Join-Path $modernRoot 'nuget.config'
    $manifestPath = Join-Path $modernRoot 'app.manifest'
    $programPath = Join-Path $modernRoot 'Program.cs'
    $buildPs1Path = Join-Path $modernRoot 'build.ps1'
    $nupkgPath = Join-Path $modernRoot 'packages\uikit\Sza.UiKit.0.19.1.nupkg'
    $hostPath = Join-Path $modernHostRoot 'PqKitHost.cs'
    $palettePath = Join-Path $modernHostRoot 'PqThemePalette.cs'
    $stringsPath = Join-Path $modernHostRoot 'PqKitStrings.cs'
    $glyphsPath = Join-Path $modernHostRoot 'PqKitGlyphs.cs'
    $statePath = Join-Path $modernStateRoot 'ModernUiState.cs'

    Run-Case '1. PQShell.Modern.csproj contract, pinned Sza.UiKit 0.19.1, nupkg SHA-256, and untouched legacy vbproj' {
        Assert-That (Test-Path -LiteralPath $csprojPath -PathType Leaf) 'Missing PQShell.Modern.csproj'
        Assert-That (Test-Path -LiteralPath $nupkgPath -PathType Leaf) 'Missing vendored Sza.UiKit.0.19.1.nupkg'
        $csproj = [IO.File]::ReadAllText($csprojPath)
        [xml]$xml = $csproj

        Assert-That ($csproj -match '<OutputType>WinExe</OutputType>') 'OutputType must be WinExe'
        Assert-That ($csproj -match '<TargetFramework>net10\.0-windows</TargetFramework>') 'TargetFramework must be net10.0-windows'
        Assert-That ($csproj -match '<UseWPF>true</UseWPF>') 'UseWPF must be true'
        Assert-That ($csproj -match '<UseWindowsForms>false</UseWindowsForms>') 'UseWindowsForms must be false'
        Assert-That ($csproj -match '<Nullable>enable</Nullable>') 'Nullable must be enable'
        Assert-That ($csproj -match '<AssemblyName>PQShellModern</AssemblyName>') 'AssemblyName must be PQShellModern'
        Assert-That ($csproj -match '<ApplicationManifest>app\.manifest</ApplicationManifest>') 'ApplicationManifest must reference app.manifest'
        Assert-That ($csproj -match '<PackageReference\s+Include="Sza\.UiKit"\s+Version="0\.19\.1"\s*/>') 'Must pin Sza.UiKit Version="0.19.1"'
        Assert-That ($csproj -notmatch '<ProjectReference\b') 'Must not contain any ProjectReference (especially to Sza.UiKit source)'
        Assert-That ($csproj -notmatch 'Sza\.UiKit\.vbproj') 'Must not reference Sza.UiKit.vbproj'
        Assert-That ($csproj -match 'VerifyUiKitPackageHash') 'Must verify vendored nupkg SHA-256 before build'
        Assert-That ($null -ne $xml.Project) 'PQShell.Modern.csproj must parse as valid XML'

        $mSha = [regex]::Match($csproj, '<UiKitPackageSha256>([0-9a-fA-F]{64})</UiKitPackageSha256>')
        Assert-That $mSha.Success 'PQShell.Modern.csproj missing UiKitPackageSha256'
        $actualSha = (Get-FileHash -LiteralPath $nupkgPath -Algorithm SHA256).Hash
        Assert-That ($actualSha -ieq $mSha.Groups[1].Value) "Sza.UiKit.0.19.1.nupkg SHA-256 mismatch: expected $($mSha.Groups[1].Value), actual $actualSha"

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

        Assert-That ($paletteText -match 'KitPalette\.HighContrastBase\(') 'PqThemePalette must resolve High Contrast through KitPalette.HighContrastBase'
        Assert-That ($paletteText -match 'KitPalette\.LightSelectedSurface') 'PqThemePalette must reuse KitPalette.LightSelectedSurface'
        Assert-That ($paletteText -match 'AppsUseLightTheme') 'PqThemePalette must read Windows AppsUseLightTheme for System mode'
        Assert-That ($paletteText -match 'DwmSetWindowAttribute') 'PqThemePalette must theme window title bars via DwmSetWindowAttribute'

        # WCAG AA >= 4.5:1 checks on Dark and Light palette literals
        $darkStart = $paletteText.IndexOf('if (isDark)', [StringComparison]::Ordinal)
        $lightStart = $paletteText.IndexOf('Color lWindow', [StringComparison]::Ordinal)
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

        # Verify IKitStrings surface completeness and two-dot ellipsis style
        Assert-That ($stringsText -match 'class\s+PqKitStrings\s*:\s*IKitStrings\s*,\s*IKitRailStrings\s*,\s*IKitDetailsStrings') `
            'PqKitStrings must implement IKitStrings, IKitRailStrings, and IKitDetailsStrings'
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
        Assert-That ($glyphsText -match 'class\s+PqKitGlyphs\s*:\s*IKitGlyphProvider' -and $glyphsText -match 'clone\.Freeze\(\)') `
            'PqKitGlyphs must implement IKitGlyphProvider and freeze geometries'
    }

    Run-Case '4. modern-ui-state.json persistence, SZA_PORTFOLIO_ROOT, and read-only one-way seeding from ui-state.json' {
        Assert-That (Test-Path -LiteralPath $statePath -PathType Leaf) 'Missing State/ModernUiState.cs'
        $stateText = [IO.File]::ReadAllText($statePath)
        Assert-That ($stateText -match 'ModernFileName\s*=\s*"modern-ui-state\.json"') 'Must persist to modern-ui-state.json'
        Assert-That ($stateText -match 'LegacyFileName\s*=\s*"ui-state\.json"') 'Must reference legacy ui-state.json'
        Assert-That ($stateText -match 'Environment\.GetEnvironmentVariable\("SZA_PORTFOLIO_ROOT"\)') 'Must honour SZA_PORTFOLIO_ROOT'
        Assert-That ($stateText -match 'DensityCompact\s*=\s*"Compact"' -and $stateText -match 'Density\s*\{\s*get;\s*set;\s*\}\s*=\s*ModernUiStateStore\.DensityCompact') `
            'ModernUiStateData.Density must default to Compact'
        Assert-That ($stateText -match 'File\.Move\(tempPath,\s*modernPath,\s*overwrite:\s*true\)') 'Must save modern-ui-state.json atomically via temp file + File.Move'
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
        'Dialogs\DoctorReportsAboutModel.cs'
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
    $refDlls = [IO.Directory]::GetFiles((Join-Path $PSHOME 'ref'), '*.dll')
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
            'project-workspace', 'worker-observatory', 'terminal-deck',
            'inbox-quiz', 'releases', 'health-hub',
            'lab-manager', 'code-changes', 'telemetry'
        )
        $descriptors = [PQShell.Modern.Modules.PqModuleDescriptor]::CreateDefaultWaveDescriptors()
        Assert-That ($descriptors.Count -eq 9) "Expected 9 Wave 2-3 surface descriptors, got $($descriptors.Count)"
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
        foreach ($shellGlyph in @('action.tearoff', 'action.theme', 'action.density', 'action.columns')) {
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
        foreach ($token in @('ColumnSizing.User', 'BuildListSpec(', 'BuildListPage(', 'CreateKitList(', 'BuildColumnChooserCommand(', 'AutomationProperties.SetName(', 'AutomationProperties.SetAutomationId(', 'OnKeyDownHook', 'LoadListState(', 'SaveListState(')) {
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
            'ActiveWorkersPanelModule.cs' = @('class ActiveWorkersPanelModule : IPqPanelModule', 'PqDashboardTableIds.Workers', 'PAUSE / STOP', 'Recent Passes', 'RefreshEvery = TimeSpan.FromSeconds(4)')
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
        foreach ($tok in @('new ProjectsPanelModule(', 'new QueuePanelModule(', 'new ReleasesPanelModule(', 'new ActiveWorkersPanelModule(', 'new RecentPassesPanelModule(')) {
            Assert-That ($regText.Contains($tok)) "PqModuleRegistry.cs missing '$tok'"
        }

        $shellText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ModernShellWindow.cs'))
        foreach ($tok in @('shell.pause', 'shell.resume', 'shell.stop', 'shell.console', 'OpenConsoleWindow(', 'BuildStopSubmenuCommands')) {
            Assert-That ($shellText.Contains($tok)) "ModernShellWindow.cs missing '$tok'"
        }

        $glyphText = [IO.File]::ReadAllText($glyphsPath)
        foreach ($g in @('action.pause', 'action.play', 'action.pin', 'action.hold', 'action.release', 'action.preview', 'action.open', 'action.console', 'action.up', 'action.down')) {
            Assert-That ($glyphText -match "\[`"$([regex]::Escape($g))`"\]") "Missing dashboard glyph '$g' in PqKitGlyphs.cs"
        }

        $hostText = [IO.File]::ReadAllText($hostPath)
        foreach ($tok in @('Theme.HeldSurface', 'Theme.HeldInk', 'Theme.HeldSelectedSurface', 'Theme.HeldSelectedInk', 'SetConsoleCollapsed(', 'SetConsoleHeight(')) {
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

    Run-Case '18. Providers and Provider Routes preserving 0-100 grade scale (gradeScale: 100) (CANONR-0961)' {
        Assert-That $pureCompiled "Pure-.NET compilation failed: $compileErr"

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

        $nsWinText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'NewSpecAndRegisterDialogs.cs'))
        foreach ($tok in @('class NewSpecDialog', 'class RegisterProjectDialog', 'EditorDialog', 'PathKind.Folder', 'PngBitmapEncoder', 'OpenFileDialog', 'Resizable = true')) {
            Assert-That ($nsWinText.Contains($tok)) "NewSpecAndRegisterDialogs.cs missing '$tok'"
        }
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
        $shellText = [IO.File]::ReadAllText((Join-Path $modernUiRoot 'ModernShellWindow.cs'))
        foreach ($tok in @('OperationalDialogCoordinator', 'Dialogs.CreateAllWindowSpecs()', 'shell.dialog.new-spec', 'shell.dialog.register', 'shell.dialog.limits', 'shell.dialog.providers', 'shell.dialog.routes', 'shell.dialog.doctor', 'shell.dialog.daily-report', 'shell.dialog.problems', 'shell.dialog.dry-run', 'shell.dialog.about')) {
            Assert-That ($shellText.Contains($tok)) "ModernShellWindow.cs missing '$tok'"
        }
    }
}
finally {
    $env:SZA_DELIVERY_ROOT = $savedDeliveryRoot
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$clock.Stop()
$summary = ('pqshell-modern-shell: {0} case(s), {1} passed, {2} failed, {3:N1} s' -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
Write-Host $summary -ForegroundColor $(if ($failed -eq 0) { 'Green' } else { 'Red' })
exit $(if ($failed -eq 0) { 0 } else { 1 })
