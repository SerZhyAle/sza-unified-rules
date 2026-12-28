#requires -Version 7.0
<#
.SYNOPSIS
    Fast structural gate for PQ Control Android Selective Remote Session Launcher
    and Live Desktop Sessions UI (CANONR-1067).
.DESCRIPTION
    Verifies file layout, zero *token*/*secret* filenames, API 24 NewApi guards, house style,
    zero hardcoded Color(0x...) in domain/sessions and ui/sessions, launcher validation and
    payload coverage for all 5 runtimes and workflow presets, inline voice dictation seam
    hiding when unavailable, Live Desktop Sessions amber Waiting-for-input badge sorting,
    accessibility and adaptive two-pane/stacked layout, Offline/High-Risk Grant inline guidance
    with negative fixtures, RemoteSessionsSeam wiring across Projects/ViewModel/Shell/Activity/
    strings, AndroidManifest invariance, and JVM unit test coverage. Runs in-process with zero
    Gradle execution.
    Cases:
      1  file layout, no *token*/*secret* names, API 24 guard, house style, zero hex UI colors
      2  selective session launcher models, controller, 5 runtimes, presets, inline voice hiding
      3  live desktop sessions projector, amber Waiting badge, accessibility, adaptive layout
      4  offline and Missing High-Risk Grant inline guidance with negative fixture
      5  RemoteSessionsSeam and VoiceCaptureSeam wiring across Shell, Projects, ViewModel, Activity
      6  AndroidManifest.xml invariance (zero dangerous permissions, TLS-only, allowBackup=false)
      7  SessionLauncherAndDeckUiTest.kt covers all required JVM unit tests
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_pqshell-android-text.ps1')

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$androidRoot = Join-Path $repoRoot 'tools\harness\portfolio\android'
$appRoot = Join-Path $androidRoot 'app'
$mainRoot = Join-Path $appRoot 'src\main'
$srcRoot = Join-Path $mainRoot 'java\com\sza\pqcontrol'
$domainDir = Join-Path $srcRoot 'domain\sessions'
$uiDir = Join-Path $srcRoot 'ui\sessions'
$testRoot = Join-Path $appRoot 'src\test\java\com\sza\pqcontrol'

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

function Test-LauncherAndGrantSafety([string]$ModelsText, [string]$LauncherUiText, [string]$LiveUiText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $ModelsText.Contains('canSelfWiden = false')) {
        $problems.Add('SessionAccessGateResolver must force canSelfWiden = false')
    }
    if ($ModelsText.Contains('canSelfWiden = true') -or $LauncherUiText.Contains('canSelfWiden = true')) {
        $problems.Add('UI/domain must never self-widen High-Risk grants')
    }
    if (-not $LauncherUiText.Contains('if (isInlineVoiceAvailable)')) {
        $problems.Add('Inline voice dictation button must be hidden when unavailable')
    }
    if ($LauncherUiText -match 'Color\(0x[0-9A-Fa-f]{6,8}\)' -or $LiveUiText -match 'Color\(0x[0-9A-Fa-f]{6,8}\)') {
        $problems.Add('ui/sessions files must use LocalPqPalette, not hardcoded Color(0x...)')
    }
    if (-not $LiveUiText.Contains('palette.warningInk') -or -not $LiveUiText.Contains('contentDescription = contentDesc')) {
        $problems.Add('WaitingAmberBadge must keep high-contrast warningInk and accessible contentDescription')
    }
    return @($problems)
}

Run-Case '1. file layout, no *token*/*secret* names, API 24 guard, house style, zero hex colors' {
    $required = @(
        'domain\sessions\SessionLauncherAndDeckModels.kt',
        'domain\sessions\SessionLauncherController.kt',
        'ui\sessions\SelectiveSessionLauncherSheet.kt',
        'ui\sessions\LiveDesktopSessionsScreen.kt'
    )
    foreach ($rel in $required) {
        Assert-That (Test-Path -LiteralPath (Join-Path $srcRoot $rel) -PathType Leaf) "missing source file: $rel"
    }

    $badFiles = @(Get-ChildItem -LiteralPath $androidRoot -Recurse -File | Where-Object { $_.Name -match 'token|secret' })
    Assert-That ($badFiles.Count -eq 0) ("filename matches *token*/*secret*: " + (($badFiles | ForEach-Object { $_.Name }) -join ', '))

    $checkedFiles = @(
        (Get-ChildItem -LiteralPath $domainDir -Filter '*.kt') +
        (Get-ChildItem -LiteralPath $uiDir -Filter '*.kt') +
        @(
            (Get-Item -LiteralPath (Join-Path $testRoot 'SessionLauncherAndDeckUiTest.kt')),
            (Get-Item -LiteralPath (Join-Path $srcRoot 'triage\InlineVoiceDictationSeam.kt')),
            (Get-Item -LiteralPath (Join-Path $srcRoot 'ui\shell\AdaptiveShellModels.kt'))
        )
    )
    foreach ($f in $checkedFiles) {
        $txt = Get-Content -LiteralPath $f.FullName -Raw
        Assert-That (-not $txt.Contains('java.util.Base64')) "$($f.Name) uses java.util.Base64 (API 26+, violates minSdk 24)"
        Assert-That (-not $txt.Contains('java.nio.file')) "$($f.Name) uses java.nio.file (violates API 24 guard)"
        Assert-That (-not $txt.Contains('TODO(')) "$($f.Name) contains TODO()"
        Assert-That (-not $txt.Contains('GlobalScope')) "$($f.Name) uses GlobalScope"
        Assert-That (-not $txt.Contains('...')) "$($f.Name) contains ... ellipsis"
        Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) "$($f.Name) contains em/en-dash"
        Assert-That (-not [regex]::IsMatch($txt, 'Color\(0x')) "$($f.Name) contains hardcoded Color(0x...) literal"
    }
}

Run-Case '2. selective session launcher models, controller, runtimes, presets, inline voice hiding' {
    $models = Get-Content -LiteralPath (Join-Path $domainDir 'SessionLauncherAndDeckModels.kt') -Raw
    $controller = Get-Content -LiteralPath (Join-Path $domainDir 'SessionLauncherController.kt') -Raw
    $launcherUi = Get-Content -LiteralPath (Join-Path $uiDir 'SelectiveSessionLauncherSheet.kt') -Raw

    foreach ($tok in @(
        'enum class SessionWorkflowPreset', 'SPEC_TO_AUDIT', 'IMPLEMENT', 'FIX_BUG', 'AUDIT', 'PRIVATE_CHAT', 'CUSTOM',
        'data class SessionLauncherDraft', 'toLaunchRequest', 'isInlineVoiceDictationAvailable'
    )) {
        Assert-That ($models.Contains($tok)) "SessionLauncherAndDeckModels.kt missing: $tok"
    }
    foreach ($tok in @(
        'class SessionLauncherController', 'openLauncher', 'submitLaunch', 'attachToSession',
        'detachLocalSessionView', 'invokeInlineVoiceDictation', 'InlineDictationTarget.SESSION_LAUNCH_PROMPT',
        'appendDictatedText'
    )) {
        Assert-That ($controller.Contains($tok)) "SessionLauncherController.kt missing: $tok"
    }
    foreach ($tok in @(
        'RemoteAgentRuntime.entries', 'SessionWorkflowPreset.entries', 'ModalBottomSheet',
        'if (isInlineVoiceAvailable)', 'R.string.sessions_launcher_dictate_prompt',
        'R.string.sessions_launcher_pc_persistence_note'
    )) {
        Assert-That ($launcherUi.Contains($tok)) "SelectiveSessionLauncherSheet.kt missing: $tok"
    }
}

Run-Case '3. live desktop sessions projector, amber Waiting badge, accessibility, adaptive layout' {
    $models = Expand-PqKotlinText (Get-Content -LiteralPath (Join-Path $domainDir 'SessionLauncherAndDeckModels.kt') -Raw)
    $liveUi = Get-Content -LiteralPath (Join-Path $uiDir 'LiveDesktopSessionsScreen.kt') -Raw

    foreach ($tok in @(
        'enum class LiveSessionsFilter', 'WAITING_ONLY', 'CURRENT_PROJECT', 'INCLUDE_FINISHED',
        'object LiveDesktopSessionsProjector', 'LiveDesktopSessionOrder.WAITING_FIRST',
        'formatElapsed', 'Ожидает ввода - нажмите, чтобы подключиться и ответить',
        'enum class SessionsPaneMode', 'TWO_PANE', 'STACKED_LIST', 'AdaptiveSessionsLayoutResolver'
    )) {
        Assert-That ($models.Contains($tok)) "SessionLauncherAndDeckModels.kt missing: $tok"
    }
    foreach ($tok in @(
        'BackHandler(onBack = onClose)', 'AdaptiveSessionsLayoutResolver.resolve',
        'SessionsPaneMode.TWO_PANE', 'SessionsPaneMode.STACKED_LIST',
        'WaitingAmberBadge(', 'palette.warning', 'palette.warningInk',
        'Icons.Outlined.WarningAmber', 'contentDescription = contentDesc',
        'row.projectKey', 'row.ticketId', 'row.runtimeLabel', 'row.presetLabel', 'row.elapsedLabel',
        'R.string.sessions_action_attach', 'AttachedSessionPreviewPane(', 'attachedSessionContent'
    )) {
        Assert-That ($liveUi.Contains($tok)) "LiveDesktopSessionsScreen.kt missing: $tok"
    }
}

Run-Case '4. offline and Missing High-Risk Grant inline guidance with negative fixture' {
    $models = Expand-PqKotlinText (Get-Content -LiteralPath (Join-Path $domainDir 'SessionLauncherAndDeckModels.kt') -Raw)
    $launcherUi = Get-Content -LiteralPath (Join-Path $uiDir 'SelectiveSessionLauncherSheet.kt') -Raw
    $liveUi = Get-Content -LiteralPath (Join-Path $uiDir 'LiveDesktopSessionsScreen.kt') -Raw

    foreach ($tok in @(
        'sealed interface SessionAccessGate', 'SessionAccessGate.Offline',
        'SessionAccessGate.MissingHighRiskGrant', 'SessionAccessGate.AuthRejected',
        'highRiskPcGuidanceSteps', 'desktopSessionsPreserved = true'
    )) {
        Assert-That ($models.Contains($tok)) "SessionLauncherAndDeckModels.kt missing: $tok"
    }
    Assert-That ($launcherUi.Contains('fun SessionAccessGateBanner(')) 'SelectiveSessionLauncherSheet missing SessionAccessGateBanner'

    $issues = @(Test-LauncherAndGrantSafety $models $launcherUi $liveUi)
    Assert-That ($issues.Count -eq 0) ("launcher/grant safety violations: " + ($issues -join '; '))

    # Provable-failable negative fixture: must catch self-widening, unguarded voice button, and hardcoded hex color.
    $badModels = $models.Replace('canSelfWiden = false', 'canSelfWiden = true')
    $badLauncher = $launcherUi.Replace('if (isInlineVoiceAvailable)', 'if (true)') + "`nval c = Color(0xFFFF0000)"
    $badLive = $liveUi.Replace('palette.warningInk', 'palette.textPrimary')
    $badIssues = @(Test-LauncherAndGrantSafety $badModels $badLauncher $badLive)
    Assert-That ($badIssues.Count -ge 4) "negative fixture must flag injected flaws, got: $($badIssues -join '; ')"
}

Run-Case '5. RemoteSessionsSeam and VoiceCaptureSeam wiring across Projects, ViewModel, Shell, Activity, strings' {
    $seamModels = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\AdaptiveShellModels.kt') -Raw
    foreach ($tok in @('supportsInlineDictation', 'dictateInlinePrompt', 'openSessionLauncher', 'openLiveSessions', 'attachToSession', 'inlineVoiceDictation')) {
        Assert-That ($seamModels.Contains($tok)) "AdaptiveShellModels.kt missing: $tok"
    }

    $projectsUi = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\projects\ProjectsAndQueueScreen.kt') -Raw
    foreach ($tok in @('openSessionLauncher(projectKey, null)', 'openSessionLauncher(projectKey, ticket.id)', 'R.string.action_live_sessions', 'onStartSession')) {
        Assert-That ($projectsUi.Contains($tok)) "ProjectsAndQueueScreen.kt missing: $tok"
    }

    $vm = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\PqControlViewModel.kt') -Raw
    foreach ($tok in @(
        'BridgeConnectionSessionsTransport', 'RemoteSessionsRepository', 'SessionLauncherController',
        'openLiveSessions', 'openSessionLauncher', 'submitSessionLaunch',
        'invokeLauncherVoiceDictation', 'attachToDesktopSession', 'detachLocalSessionView',
        'catchUpSessionsOnResume'
    )) {
        Assert-That ($vm.Contains($tok)) "PqControlViewModel.kt missing: $tok"
    }

    $shell = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\PqControlShell.kt') -Raw
    foreach ($tok in @(
        'liveSessionsPanel:', 'LiveDesktopSessionsScreen(', 'SelectiveSessionLauncherSheet(',
        'WaitingAmberBadge(', 'SessionAccessGateResolver.resolve', 'isInlineVoiceDictationAvailable',
        'R.string.sessions_quick_bar_label'
    )) {
        Assert-That ($shell.Contains($tok)) "PqControlShell.kt missing: $tok"
    }

    $activity = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    foreach ($tok in @(
        'RemoteSessionsSeam', 'remoteSessions = remoteSessionsSeam',
        'onOpenLiveSessions = viewModel::openLiveSessions',
        'onOpenSessionLauncher = viewModel::openSessionLauncher',
        'onSubmitSessionLaunch = viewModel::submitSessionLaunch',
        'viewModel.catchUpSessionsOnResume()'
    )) {
        Assert-That ($activity.Contains($tok)) "MainActivity.kt missing: $tok"
    }

    $stringsXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    foreach ($key in @(
        'action_live_sessions', 'sessions_screen_title', 'sessions_waiting_badge',
        'sessions_launcher_title', 'sessions_launcher_dictate_prompt',
        'sessions_grant_missing_title', 'sessions_offline_guidance_title'
    )) {
        Assert-That ($stringsXml.Contains("name=`"$key`"")) "strings.xml missing key: $key"
    }
    Assert-That (-not $stringsXml.Contains('...')) 'strings.xml contains ... ellipsis'
    Assert-That (-not [regex]::IsMatch($stringsXml, '[\u2013\u2014]')) 'strings.xml contains em/en-dash'
}

Run-Case '6. AndroidManifest.xml invariance (zero dangerous permissions, TLS-only, allowBackup=false)' {
    $manifest = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw
    foreach ($forbidden in @('CAMERA', 'READ_EXTERNAL_STORAGE', 'WRITE_EXTERNAL_STORAGE', 'ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION')) {
        Assert-That (-not $manifest.Contains($forbidden)) "AndroidManifest.xml must not request eager dangerous permission: $forbidden"
    }
    Assert-That ($manifest.Contains('usesCleartextTraffic="false"') -and $manifest.Contains('allowBackup="false"')) `
        'AndroidManifest.xml must preserve usesCleartextTraffic=false and allowBackup=false'
}

Run-Case '7. SessionLauncherAndDeckUiTest.kt covers all required JVM unit tests' {
    $p = Join-Path $testRoot 'SessionLauncherAndDeckUiTest.kt'
    Assert-That (Test-Path -LiteralPath $p -PathType Leaf) 'missing SessionLauncherAndDeckUiTest.kt'
    $txt = Get-Content -LiteralPath $p -Raw
    foreach ($fn in @(
        'validatesLauncherDraftAndBuildsPayloadsForAllFiveRuntimesAndPresets',
        'sortsWaitingForInputAmberFirstFiltersAndFormatsElapsedTime',
        'gatesOfflineAndMissingHighRiskGrantWithoutSelfWideningOrRetries',
        'wiresInlineVoiceDictationSeamHidesWhenUnavailableAndResolvesAdaptiveLayout'
    )) {
        Assert-That ($txt.Contains("fun $fn(")) "SessionLauncherAndDeckUiTest.kt missing test method: $fn"
    }
}

$clock.Stop()
Write-Host ("pqshell-android-session-launcher: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
