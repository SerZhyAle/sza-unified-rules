#requires -Version 7.0
<#
.SYNOPSIS
    Static source-level guard enforcing the PQShell.Modern UI-thread command rule (CANONR-1212).
.DESCRIPTION
    Verifies tools/harness/portfolio/gui/modern/ enforces one threading rule for panel commands:
    command handlers (KitCommand / EditorCommand) and async IPageSession / IEditorSession UI
    helpers stay on the window thread (ConfigureAwait(true)), keeping ConfigureAwait(false)
    only inside background data services and data-source loaders.
    Cases:
      1  Source reach proof: scans all modern/**/*.cs files (excluding bin/obj/tmp/packages),
         confirming every audited UI file and >= 100 KitCommand/EditorCommand sites are inspected
      2  Zero KitCommand or EditorCommand lambdas under modern/ contain ConfigureAwait(false)
      3  Zero async methods taking IPageSession or IEditorSession under modern/ contain ConfigureAwait(false)
      4  Dialog save/event and shell status helpers (NewSpecDialog.SaveAsync, RegisterProjectDialog.SaveAsync,
         OperationalDialogCoordinator.OpenNewSpecDialogAsync, ModernShellWindow.RefreshStatusSnapshotAsync)
         keep continuations on the UI thread (zero ConfigureAwait(false))
      5  Provable-failable negative fixtures: every non-thread-safe session method (CloseWindow,
         RefreshAsync, Navigate, OpenWindow, ShowAsync, RunAsync) after ConfigureAwait(false) in a
         KitCommand lambda or IPageSession helper is caught, plus EditorCommand ConfigureAwait(false)
      6  Provable-clean positive fixtures: ConfigureAwait(true) command handlers, comment-only mentions,
         background data-service ConfigureAwait(false), and thread-safe Notify produce zero false positives
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$modernRoot = Join-Path $root 'tools\harness\portfolio\gui\modern'
$script:failed = 0
$script:cases = 0

function Assert-Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    $script:cases++
    if ($Ok) {
        Write-Host "PASS $Name"
    }
    else {
        $suffix = if ($Detail) { " ($Detail)" } else { '' }
        Write-Host "FAIL $Name$suffix"
        $script:failed++
    }
}

# Replaces string/char literals and comments with spaces while preserving newlines and length
# so regex matches and balanced delimiter scans ignore comments and string contents.
$script:CodeMaskRegex = [regex]::new(
    '//[^\r\n]*|/\*[\s\S]*?\*/|@"(?:""|[^"])*"|"(?:\\.|[^"\\\r\n])*"|''(?:\\.|[^''\\\r\n])*''',
    [Text.RegularExpressions.RegexOptions]::Compiled)
$script:NonNewlineRegex = [regex]::new('[^\r\n]', [Text.RegularExpressions.RegexOptions]::Compiled)

function ConvertTo-CodeMask([string]$Text) {
    return $script:CodeMaskRegex.Replace($Text, {
        param($m)
        return $script:NonNewlineRegex.Replace($m.Value, ' ')
    })
}

function Get-LineNumber([string]$Text, [int]$Index) {
    if ($Index -le 0) { return 1 }
    $count = 1
    for ($i = 0; $i -lt $Index -and $i -lt $Text.Length; $i++) {
        if ($Text[$i] -eq "`n") { $count++ }
    }
    return $count
}

function Find-BalancedEnd([string]$Masked, [int]$OpenPos, [char]$OpenChar, [char]$CloseChar) {
    $depth = 0
    for ($i = $OpenPos; $i -lt $Masked.Length; $i++) {
        $c = $Masked[$i]
        if ($c -eq $OpenChar) { $depth++ }
        elseif ($c -eq $CloseChar) {
            $depth--
            if ($depth -eq 0) { return $i }
        }
    }
    return -1
}

$script:ForbiddenSessionCallPattern = '\.(CloseWindow|RefreshAsync|Navigate|OpenWindow|ShowAsync|RunAsync)\s*\('
$script:ConfigureAwaitFalsePattern = 'ConfigureAwait\s*\(\s*false\s*\)'

function Find-CommandBlocks([string]$Masked) {
    $blocks = [System.Collections.Generic.List[object]]::new()
    $rx = [regex]'new\s+(KitCommand|EditorCommand)\s*\('
    foreach ($m in $rx.Matches($Masked)) {
        $openPos = $m.Index + $m.Length - 1
        $endPos = Find-BalancedEnd $Masked $openPos '(' ')'
        if ($endPos -lt 0) { continue }
        $blocks.Add([PSCustomObject]@{
            Kind  = $m.Groups[1].Value
            Start = $m.Index
            End   = $endPos
            Body  = $Masked.Substring($m.Index, $endPos - $m.Index + 1)
        })
    }
    return $blocks
}

function Find-AsyncSessionHelperBlocks([string]$Masked) {
    $blocks = [System.Collections.Generic.List[object]]::new()
    # Matches async Task / async Task<T> methods whose parameter list mentions IPageSession or IEditorSession.
    $rx = [regex]'(?s)\basync\s+Task(?:<[^>]+>)?\s+([A-Za-z_]\w*)\s*\(([^)]*\b(?:IPageSession|IEditorSession)\b[^)]*)\)\s*\{'
    foreach ($m in $rx.Matches($Masked)) {
        $openPos = $m.Index + $m.Length - 1
        $endPos = Find-BalancedEnd $Masked $openPos '{' '}'
        if ($endPos -lt 0) { continue }
        $blocks.Add([PSCustomObject]@{
            Name  = $m.Groups[1].Value
            Start = $m.Index
            End   = $endPos
            Body  = $Masked.Substring($m.Index, $endPos - $m.Index + 1)
        })
    }
    return $blocks
}

function Find-ForbiddenSessionAfterConfigureAwaitFalse([string]$Masked, [string]$RelPath) {
    $hits = [System.Collections.Generic.List[string]]::new()
    foreach ($b in (Find-CommandBlocks $Masked)) {
        $ca = [regex]::Match($b.Body, $script:ConfigureAwaitFalsePattern)
        if (-not $ca.Success) { continue }
        $tail = $b.Body.Substring($ca.Index + $ca.Length)
        $sess = [regex]::Match($tail, $script:ForbiddenSessionCallPattern)
        if ($sess.Success) {
            $line = Get-LineNumber $Masked ($b.Start + $ca.Index)
            $hits.Add("${RelPath}:${line} ($($b.Kind) calls .$($sess.Groups[1].Value) after ConfigureAwait(false))")
        }
    }
    foreach ($h in (Find-AsyncSessionHelperBlocks $Masked)) {
        $ca = [regex]::Match($h.Body, $script:ConfigureAwaitFalsePattern)
        if (-not $ca.Success) { continue }
        $tail = $h.Body.Substring($ca.Index + $ca.Length)
        $sess = [regex]::Match($tail, $script:ForbiddenSessionCallPattern)
        if ($sess.Success) {
            $line = Get-LineNumber $Masked ($h.Start + $ca.Index)
            $hits.Add("${RelPath}:${line} ($($h.Name) calls .$($sess.Groups[1].Value) after ConfigureAwait(false))")
        }
    }
    return $hits
}

function Find-UiCommandConfigureAwaitFalse([string]$Masked, [string]$RelPath) {
    $hits = [System.Collections.Generic.List[string]]::new()
    foreach ($b in (Find-CommandBlocks $Masked)) {
        $ca = [regex]::Match($b.Body, $script:ConfigureAwaitFalsePattern)
        if ($ca.Success) {
            $line = Get-LineNumber $Masked ($b.Start + $ca.Index)
            $hits.Add("${RelPath}:${line} ($($b.Kind) uses ConfigureAwait(false))")
        }
    }
    return $hits
}

function Find-SessionHelperConfigureAwaitFalse([string]$Masked, [string]$RelPath) {
    $hits = [System.Collections.Generic.List[string]]::new()
    foreach ($h in (Find-AsyncSessionHelperBlocks $Masked)) {
        $ca = [regex]::Match($h.Body, $script:ConfigureAwaitFalsePattern)
        if ($ca.Success) {
            $line = Get-LineNumber $Masked ($h.Start + $ca.Index)
            $hits.Add("${RelPath}:${line} ($($h.Name) uses ConfigureAwait(false))")
        }
    }
    return $hits
}

function Get-MethodBodyByName([string]$Masked, [string]$MethodPattern) {
    $m = [regex]::Match($Masked, $MethodPattern, [Text.RegularExpressions.RegexOptions]::Singleline)
    if (-not $m.Success) { return '' }
    $openPos = $m.Index + $m.Length - 1
    $endPos = Find-BalancedEnd $Masked $openPos '{' '}'
    if ($endPos -lt 0) { return '' }
    return $Masked.Substring($m.Index, $endPos - $m.Index + 1)
}

# Collect all modern C# sources
$csFiles = @(Get-ChildItem -LiteralPath $modernRoot -Recurse -File -Filter '*.cs' |
    Where-Object { $_.FullName.Substring($modernRoot.Length) -notmatch '^[\\/](bin|obj|tmp|packages)[\\/]' } |
    Sort-Object FullName)

$relPaths = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$totalCommandBlocks = 0
$commandViolations = [System.Collections.Generic.List[string]]::new()
$sessionHelperViolations = [System.Collections.Generic.List[string]]::new()
$sessionAfterCaViolations = [System.Collections.Generic.List[string]]::new()

foreach ($f in $csFiles) {
    $rel = $f.FullName.Substring($modernRoot.Length + 1).Replace('\', '/')
    [void]$relPaths.Add($rel)
    $raw = [IO.File]::ReadAllText($f.FullName)
    $masked = ConvertTo-CodeMask $raw
    $totalCommandBlocks += @(Find-CommandBlocks $masked).Count
    foreach ($h in @(Find-UiCommandConfigureAwaitFalse $masked $rel)) { $commandViolations.Add($h) }
    foreach ($h in @(Find-SessionHelperConfigureAwaitFalse $masked $rel)) { $sessionHelperViolations.Add($h) }
    foreach ($h in @(Find-ForbiddenSessionAfterConfigureAwaitFalse $masked $rel)) { $sessionAfterCaViolations.Add($h) }
}

# Case 1: Source reach proof
$expectedFiles = @(
    'Ui/ExternalControlWindow.cs',
    'Ui/ModernShellWindow.cs',
    'Ui/NewSpecAndRegisterDialogs.cs',
    'Ui/ProviderLimitsWindow.cs',
    'Ui/ProvidersAndRoutesWindows.cs',
    'Ui/DoctorReportsAboutDialogs.cs',
    'Ui/OperationalDialogCoordinator.cs',
    'Ui/Panels/ActiveWorkersPanelModule.cs',
    'Ui/Panels/DashboardUiHelpers.cs',
    'Ui/Panels/ProjectsPanelModule.cs',
    'Ui/Panels/QueuePanelModule.cs',
    'Ui/Panels/ReleasesPanelModule.cs',
    'Health/HealthHubPanelModule.cs'
)
$missingFiles = @($expectedFiles | Where-Object { -not $relPaths.Contains($_) })
Assert-Check '1 Source reach proof: all audited files and >=100 commands scanned' `
    ($csFiles.Count -ge 200 -and $totalCommandBlocks -ge 100 -and $missingFiles.Count -eq 0) `
    "files=$($csFiles.Count) commands=$totalCommandBlocks missing=$($missingFiles -join ',')"

# Case 2: Zero KitCommand / EditorCommand lambdas with ConfigureAwait(false)
Assert-Check '2 Zero KitCommand/EditorCommand lambdas use ConfigureAwait(false)' `
    ($commandViolations.Count -eq 0 -and $sessionAfterCaViolations.Count -eq 0) `
    (($commandViolations + $sessionAfterCaViolations) -join '; ')

# Case 3: Zero async IPageSession / IEditorSession helpers with ConfigureAwait(false)
Assert-Check '3 Zero async IPageSession/IEditorSession helpers use ConfigureAwait(false)' `
    ($sessionHelperViolations.Count -eq 0) `
    ($sessionHelperViolations -join '; ')

# Case 4: Event-raising dialog SaveAsync, OpenNewSpecDialogAsync, and RefreshStatusSnapshotAsync stay on UI thread
$newSpecMasked = ConvertTo-CodeMask ([IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\NewSpecAndRegisterDialogs.cs')))
$coordMasked = ConvertTo-CodeMask ([IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\OperationalDialogCoordinator.cs')))
$shellMasked = ConvertTo-CodeMask ([IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\ModernShellWindow.cs')))

$saveMatches = [regex]::Matches($newSpecMasked, 'private\s+async\s+Task<DraftResult>\s+SaveAsync\s*\([^)]*\)\s*\{', [Text.RegularExpressions.RegexOptions]::Singleline)
$saveBad = [System.Collections.Generic.List[string]]::new()
foreach ($sm in $saveMatches) {
    $end = Find-BalancedEnd $newSpecMasked ($sm.Index + $sm.Length - 1) '{' '}'
    $body = $newSpecMasked.Substring($sm.Index, $end - $sm.Index + 1)
    if ($body -match $script:ConfigureAwaitFalsePattern) {
        $saveBad.Add("SaveAsync@$(Get-LineNumber $newSpecMasked $sm.Index)")
    }
}
$openNewSpecBody = Get-MethodBodyByName $coordMasked 'public\s+async\s+Task<DialogOutcome>\s+OpenNewSpecDialogAsync\s*\([^)]*\)\s*\{'
$refreshSnapBody = Get-MethodBodyByName $shellMasked 'public\s+async\s+Task\s+RefreshStatusSnapshotAsync\s*\([^)]*\)\s*\{'

Assert-Check '4a NewSpecDialog.SaveAsync and RegisterProjectDialog.SaveAsync stay on UI thread' `
    ($saveMatches.Count -eq 2 -and $saveBad.Count -eq 0) `
    "found=$($saveMatches.Count) bad=$($saveBad -join ',')"
Assert-Check '4b OperationalDialogCoordinator.OpenNewSpecDialogAsync stays on UI thread' `
    ($openNewSpecBody.Length -gt 0 -and ($openNewSpecBody -notmatch $script:ConfigureAwaitFalsePattern)) `
    'OpenNewSpecDialogAsync missing or uses ConfigureAwait(false)'
Assert-Check '4c ModernShellWindow.RefreshStatusSnapshotAsync stays on UI thread' `
    ($refreshSnapBody.Length -gt 0 -and ($refreshSnapBody -notmatch $script:ConfigureAwaitFalsePattern)) `
    'RefreshStatusSnapshotAsync missing or uses ConfigureAwait(false)'

# Case 5: Provable-failable negative fixtures for all 6 forbidden session methods + EditorCommand + IPageSession helper
$forbiddenMethods = @('CloseWindow(true)', 'RefreshAsync()', 'Navigate("x")', 'OpenWindow(spec)', 'ShowAsync(dlg)', 'RunAsync(op)')
foreach ($call in $forbiddenMethods) {
    $methodName = ($call -split '\(')[0]
    $sample = @"
class Bad {
    void Wire() {
        var c = new KitCommand("bad.$methodName", "Bad", async ctx => {
            await WorkAsync().ConfigureAwait(false);
            ctx.Session.$call;
        });
    }
}
"@
    $maskedSample = ConvertTo-CodeMask $sample
    $sessHits = @(Find-ForbiddenSessionAfterConfigureAwaitFalse $maskedSample 'fixture.cs')
    $cmdHits = @(Find-UiCommandConfigureAwaitFalse $maskedSample 'fixture.cs')
    Assert-Check "5 Neg fixture catches KitCommand .$methodName after ConfigureAwait(false)" `
        ($sessHits.Count -eq 1 -and $cmdHits.Count -eq 1) `
        "sessHits=$($sessHits.Count) cmdHits=$($cmdHits.Count)"
}

$badEditorSample = @'
class BadEditor {
    void Wire() {
        var c = new EditorCommand("bad.ed", "Bad", async session => {
            await WorkAsync().ConfigureAwait(false);
            session.Refresh();
        });
    }
}
'@
$badEditorHits = @(Find-UiCommandConfigureAwaitFalse (ConvertTo-CodeMask $badEditorSample) 'fixture.cs')
Assert-Check '5g Neg fixture catches EditorCommand ConfigureAwait(false)' `
    ($badEditorHits.Count -eq 1) `
    "hits=$($badEditorHits.Count)"

$badHelperSample = @'
class BadHelper {
    private async Task ApplyAsync(IPageSession session) {
        await WorkAsync().ConfigureAwait(false);
        await session.RefreshAsync().ConfigureAwait(true);
    }
}
'@
$badHelperMasked = ConvertTo-CodeMask $badHelperSample
$badHelperHits = @(Find-SessionHelperConfigureAwaitFalse $badHelperMasked 'fixture.cs')
$badHelperSessHits = @(Find-ForbiddenSessionAfterConfigureAwaitFalse $badHelperMasked 'fixture.cs')
Assert-Check '5h Neg fixture catches IPageSession helper RefreshAsync after ConfigureAwait(false)' `
    ($badHelperHits.Count -eq 1 -and $badHelperSessHits.Count -eq 1) `
    "helperHits=$($badHelperHits.Count) sessHits=$($badHelperSessHits.Count)"

# Case 6: Provable-clean positive fixtures (zero false positives)
$goodCommandSample = @'
class Good {
    void Wire() {
        // Note: never use ConfigureAwait(false) before CloseWindow or RefreshAsync.
        var c = new KitCommand("good.ok", "Good (no ConfigureAwait(false))", async ctx => {
            await WorkAsync().ConfigureAwait(true);
            ctx.Session.Notify("Done", Tone.Ok);
            await ctx.Session.RefreshAsync().ConfigureAwait(true);
            ctx.Session.CloseWindow(true);
        });
    }
    private async Task<string> BackgroundDataServiceAsync() {
        return await FetchAsync().ConfigureAwait(false);
    }
}
'@
$goodMasked = ConvertTo-CodeMask $goodCommandSample
$goodCmdHits = @(Find-UiCommandConfigureAwaitFalse $goodMasked 'good.cs')
$goodHelperHits = @(Find-SessionHelperConfigureAwaitFalse $goodMasked 'good.cs')
$goodSessHits = @(Find-ForbiddenSessionAfterConfigureAwaitFalse $goodMasked 'good.cs')
Assert-Check '6a Positive fixture: ConfigureAwait(true) handler + comments + data service = 0 hits' `
    ($goodCmdHits.Count -eq 0 -and $goodHelperHits.Count -eq 0 -and $goodSessHits.Count -eq 0) `
    "cmd=$($goodCmdHits.Count) helper=$($goodHelperHits.Count) sess=$($goodSessHits.Count)"

$notifyOnlySample = @'
class NotifyOnly {
    private async Task BackgroundNotifyAsync(IPageSession session) {
        await WorkAsync().ConfigureAwait(false);
        session.Notify("Marshaled safely", Tone.Info);
    }
}
'@
$notifySessHits = @(Find-ForbiddenSessionAfterConfigureAwaitFalse (ConvertTo-CodeMask $notifyOnlySample) 'notify.cs')
Assert-Check '6b Positive fixture: Notify after ConfigureAwait(false) is not flagged as forbidden session call' `
    ($notifySessHits.Count -eq 0) `
    "sessHits=$($notifySessHits.Count)"

Write-Host "SUMMARY cases=$($script:cases) failed=$($script:failed)"
if ($script:failed -gt 0) { exit 1 }
exit 0
