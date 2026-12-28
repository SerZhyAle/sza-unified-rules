#requires -Version 7.0
<#
.SYNOPSIS
    Fast structural and safety gate for PQ Control Android Interactive Session screen:
    Chat Stream default, Raw Terminal toggle, special-key bar, reply bar with inline voice seam,
    Interrupt/Stop confirmation, and lifecycle reconnect/catch-up (CANONR-1068).
.DESCRIPTION
    Verifies file layout, zero *token*/*secret* filenames, API 24 NewApi guards, house style,
    zero hardcoded Color(0x...) in session files, exact special-key wire parity with
    RemoteSessionLabHooks.cs, non-blocking reconnect & Stop-confirmation & inline-voice-hiding
    invariants (with provable-failable negative fixtures), Shell/ViewModel/Activity/strings wiring,
    AndroidManifest invariance, and JVM unit test coverage. Runs in-process with zero Gradle execution.
    Cases:
      1  file layout, no *token*/*secret* names, API 24 guard, house style, zero hex colors
      2  InteractiveSessionModels & Controller cover toggles, pills, auto-scroll, reply bar, lifecycle
      3  8 special keys wire parity against CANONR-1065 RemoteSessionLabHooks.cs
      4  Stop confirmation, non-self-widening, inline voice hiding, non-blocking reconnect (+ negative fixture)
      5  InteractiveSessionScreen, LiveDesktopSessionsScreen, Shell, ViewModel, Activity, strings wiring
      6  AndroidManifest.xml invariance (zero dangerous permissions, TLS-only, allowBackup=false)
      7  InteractiveSessionStreamAndReplyTest.kt covers all 5 required JVM unit tests
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$androidRoot = Join-Path $repoRoot 'tools\harness\portfolio\android'
$appRoot = Join-Path $androidRoot 'app'
$mainRoot = Join-Path $appRoot 'src\main'
$srcRoot = Join-Path $mainRoot 'java\com\sza\pqcontrol'
$domainDir = Join-Path $srcRoot 'domain\sessions'
$uiDir = Join-Path $srcRoot 'ui\sessions'
$testRoot = Join-Path $appRoot 'src\test\java\com\sza\pqcontrol'
$csBridgeDir = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern\RemoteBridge'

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

function Test-InteractiveSafety([string]$ModelsText, [string]$ControllerText, [string]$ScreenText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $ModelsText.Contains('val isBlocking: Boolean = false') -or $ModelsText.Contains('isBlocking = true')) {
        $problems.Add('Reconnect banners must remain non-blocking (isBlocking = false)')
    }
    if (-not $ControllerText.Contains('SessionStopConfirmState.AwaitingConfirm')) {
        $problems.Add('Graceful stop must require SessionStopConfirmState.AwaitingConfirm')
    }
    $bgMatch = [regex]::Match($ControllerText, '(?s)fun onAppBackgrounded\(\)\s*\{.*?\n    \}')
    if (-not $bgMatch.Success) {
        $problems.Add('onAppBackgrounded missing')
    }
    elseif ($bgMatch.Value -match 'stopSession|detachLocalView|VERB_SESSION_STOP') {
        $problems.Add('onAppBackgrounded must never stop or detach PC-hosted sessions')
    }
    if (-not $ScreenText.Contains('if (isInlineVoiceAvailable)')) {
        $problems.Add('Inline voice dictation button must be hidden when unavailable')
    }
    if ($ScreenText.Contains('canSelfWiden = true') -or $ControllerText.Contains('canSelfWiden = true')) {
        $problems.Add('Interactive session screen/controller must never self-widen High-Risk grants')
    }
    if ($ScreenText -match 'Color\(0x[0-9A-Fa-f]{6,8}\)') {
        $problems.Add('InteractiveSessionScreen.kt must use LocalPqPalette, not hardcoded Color(0x...)')
    }
    if (-not $ScreenText.Contains('SessionStopConfirmState.AwaitingConfirm') -or -not $ScreenText.Contains('AlertDialog(')) {
        $problems.Add('InteractiveSessionScreen.kt must show AlertDialog confirmation before graceful Stop')
    }
    return @($problems)
}

Run-Case '1. file layout, no *token*/*secret* names, API 24 guard, house style, zero hex colors' {
    $required = @(
        'domain\sessions\InteractiveSessionModels.kt',
        'domain\sessions\InteractiveSessionController.kt',
        'ui\sessions\InteractiveSessionScreen.kt'
    )
    foreach ($rel in $required) {
        Assert-That (Test-Path -LiteralPath (Join-Path $srcRoot $rel) -PathType Leaf) "missing source file: $rel"
    }

    $badFiles = @(Get-ChildItem -LiteralPath $androidRoot -Recurse -File | Where-Object { $_.Name -match 'token|secret' })
    Assert-That ($badFiles.Count -eq 0) ("filename matches *token*/*secret*: " + (($badFiles | ForEach-Object { $_.Name }) -join ', '))

    $checkedFiles = @(
        (Get-Item -LiteralPath (Join-Path $domainDir 'InteractiveSessionModels.kt')),
        (Get-Item -LiteralPath (Join-Path $domainDir 'InteractiveSessionController.kt')),
        (Get-Item -LiteralPath (Join-Path $uiDir 'InteractiveSessionScreen.kt')),
        (Get-Item -LiteralPath (Join-Path $uiDir 'LiveDesktopSessionsScreen.kt')),
        (Get-Item -LiteralPath (Join-Path $srcRoot 'triage\InlineVoiceDictationSeam.kt')),
        (Get-Item -LiteralPath (Join-Path $testRoot 'InteractiveSessionStreamAndReplyTest.kt'))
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

Run-Case '2. InteractiveSessionModels and Controller cover toggles, pills, auto-scroll, reply bar, lifecycle' {
    $models = Get-Content -LiteralPath (Join-Path $domainDir 'InteractiveSessionModels.kt') -Raw
    $controller = Get-Content -LiteralPath (Join-Path $domainDir 'InteractiveSessionController.kt') -Raw
    $seam = Get-Content -LiteralPath (Join-Path $srcRoot 'triage\InlineVoiceDictationSeam.kt') -Raw

    Assert-That ($seam.Contains('SESSION_REPLY')) 'InlineVoiceDictationSeam.kt missing SESSION_REPLY'

    foreach ($tok in @(
        'data class InteractiveAutoScrollState', 'onUserScrolledUp', 'onReachedBottom', 'onNewOutput',
        'sealed interface SessionStopConfirmState', 'AwaitingConfirm',
        'enum class ReconnectBannerKind', 'RECONNECTING_CATCH_UP', 'OFFLINE_DESKTOP_ALIVE',
        'object SessionReconnectBannerResolver', 'object SessionSpecialKeyBarOrder',
        'data class InteractiveSessionPerSessionUi', 'data class InteractiveSessionsUiState'
    )) {
        Assert-That ($models.Contains($tok)) "InteractiveSessionModels.kt missing: $tok"
    }
    foreach ($tok in @(
        'class InteractiveSessionController', 'setViewMode', 'toggleViewMode',
        'toggleToolCallExpanded', 'isToolCallExpanded', 'observeOutputUpdates',
        'updateReplyDraft', 'invokeReplyVoiceDictation', 'InlineDictationTarget.SESSION_REPLY',
        'sendTypedReply', 'sendQuickPromptChip', 'sendSpecialKey',
        'sendInterrupt', 'requestStopSession', 'cancelStopSession', 'confirmStopSession',
        'onAppBackgrounded', 'handleLifecycleResume', 'catchUpAfterResume'
    )) {
        Assert-That ($controller.Contains($tok)) "InteractiveSessionController.kt missing: $tok"
    }
}

Run-Case '3. 8 special keys wire parity against CANONR-1065 RemoteSessionLabHooks.cs' {
    $hooks = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemoteSessionLabHooks.cs') -Raw
    $models = Get-Content -LiteralPath (Join-Path $domainDir 'InteractiveSessionModels.kt') -Raw
    $remoteModels = Get-Content -LiteralPath (Join-Path $domainDir 'RemoteSessionModels.kt') -Raw

    $expectedKeys = @(
        @('TAB', 'tab'),
        @('CTRL_C', 'ctrl-c'),
        @('ESC', 'esc'),
        @('UP', 'up'),
        @('DOWN', 'down'),
        @('LEFT', 'left'),
        @('RIGHT', 'right'),
        @('ENTER', 'enter')
    )
    foreach ($pair in $expectedKeys) {
        $enumName = $pair[0]
        $wireName = $pair[1]
        Assert-That ($hooks.Contains("`"$wireName`"")) "RemoteSessionLabHooks.cs missing key: $wireName"
        Assert-That ($remoteModels.Contains("`"$wireName`"")) "RemoteSessionModels.kt missing key: $wireName"
        Assert-That ($models.Contains("RemoteSessionSpecialKey.$enumName")) "InteractiveSessionModels.kt missing key: $enumName"
    }
}

Run-Case '4. Stop confirmation, non-self-widening, inline voice hiding, non-blocking reconnect (+ negative fixture)' {
    $models = Get-Content -LiteralPath (Join-Path $domainDir 'InteractiveSessionModels.kt') -Raw
    $controller = Get-Content -LiteralPath (Join-Path $domainDir 'InteractiveSessionController.kt') -Raw
    $screen = Get-Content -LiteralPath (Join-Path $uiDir 'InteractiveSessionScreen.kt') -Raw

    $issues = @(Test-InteractiveSafety $models $controller $screen)
    Assert-That ($issues.Count -eq 0) ("interactive safety violations: " + ($issues -join '; '))

    # Provable-failable negative fixture: must catch blocking banner, stop-on-lock, unguarded voice, hex color, and missing AlertDialog.
    $badModels = $models.Replace('isBlocking = false', 'isBlocking = true')
    $badController = $controller.Replace(
        '_state.update { it.copy(wasBackgrounded = true) }',
        "stopSession(id)`n        _state.update { it.copy(wasBackgrounded = true) }"
    )
    $badScreen = $screen.Replace('if (isInlineVoiceAvailable)', 'if (true)').Replace('AlertDialog(', 'Box(') + "`nval c = Color(0xFFFF0000)"
    $badIssues = @(Test-InteractiveSafety $badModels $badController $badScreen)
    Assert-That ($badIssues.Count -ge 5) "negative fixture must flag injected flaws, got: $($badIssues -join '; ')"
}

Run-Case '5. InteractiveSessionScreen, LiveDesktopSessionsScreen, Shell, ViewModel, Activity, strings wiring' {
    $screen = Get-Content -LiteralPath (Join-Path $uiDir 'InteractiveSessionScreen.kt') -Raw
    foreach ($tok in @(
        'fun InteractiveSessionScreen(', 'ChatStreamFeedView(', 'RawTerminalViewport(',
        'SpecialKeyBar(', 'SessionReplyBar(', 'SessionReconnectBannerBar(',
        'ToolCallPillCard(', 'ErrorBlockCard(', 'FontFamily.Monospace',
        'horizontalScroll(', 'SelectionContainer', 'buildTerminalAnnotatedLine',
        'R.string.sessions_view_chat_stream', 'R.string.sessions_view_raw_terminal',
        'R.string.sessions_jump_to_latest', 'R.string.sessions_action_interrupt',
        'R.string.sessions_action_stop', 'R.string.sessions_stop_confirm_title'
    )) {
        Assert-That ($screen.Contains($tok)) "InteractiveSessionScreen.kt missing: $tok"
    }

    $liveUi = Get-Content -LiteralPath (Join-Path $uiDir 'LiveDesktopSessionsScreen.kt') -Raw
    Assert-That ($liveUi.Contains('onBack = onDetachLocalView')) 'LiveDesktopSessionsScreen.kt missing phone BackHandler detach'

    $shell = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\PqControlShell.kt') -Raw
    foreach ($tok in @(
        'interactiveSessionsUi:', 'InteractiveSessionScreen(',
        'attachedSessionContent = { attached ->', 'onSelectSessionViewMode',
        'onToggleSessionToolCall', 'onSendSessionReply', 'onSendSessionSpecialKey',
        'onInterruptSession', 'onRequestStopSession', 'onConfirmStopSession'
    )) {
        Assert-That ($shell.Contains($tok)) "PqControlShell.kt missing: $tok"
    }

    $vm = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\PqControlViewModel.kt') -Raw
    foreach ($tok in @(
        'InteractiveSessionController', 'observeOutputUpdates',
        'setSessionViewMode', 'toggleSessionToolCall', 'sendSessionReply',
        'invokeSessionReplyVoice', 'sendSessionQuickPromptChip', 'sendSessionSpecialKey',
        'interruptSession', 'requestStopSession', 'confirmStopSession', 'cancelStopSession',
        'onAppBackgrounded', 'handleLifecycleResume'
    )) {
        Assert-That ($vm.Contains($tok)) "PqControlViewModel.kt missing: $tok"
    }

    $activity = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    foreach ($tok in @(
        'onSelectSessionViewMode = viewModel::setSessionViewMode',
        'onSendSessionReply = viewModel::sendSessionReply',
        'onSendSessionSpecialKey = viewModel::sendSessionSpecialKey',
        'onConfirmStopSession = viewModel::confirmStopSession',
        'override fun onStop()', 'viewModel.onAppBackgrounded()'
    )) {
        Assert-That ($activity.Contains($tok)) "MainActivity.kt missing: $tok"
    }

    $stringsXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    foreach ($key in @(
        'sessions_view_chat_stream', 'sessions_view_raw_terminal',
        'sessions_jump_to_latest', 'sessions_jump_to_latest_unread',
        'sessions_reply_hint', 'sessions_reply_send', 'sessions_reply_dictate',
        'sessions_action_interrupt', 'sessions_action_stop',
        'sessions_stop_confirm_title', 'sessions_stop_confirm_button'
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

Run-Case '7. InteractiveSessionStreamAndReplyTest.kt covers all 5 required JVM unit tests' {
    $p = Join-Path $testRoot 'InteractiveSessionStreamAndReplyTest.kt'
    Assert-That (Test-Path -LiteralPath $p -PathType Leaf) 'missing InteractiveSessionStreamAndReplyTest.kt'
    $txt = Get-Content -LiteralPath $p -Raw
    foreach ($fn in @(
        'retainsViewModeToggleExpandedToolPillsAutoScrollAndReplyDraft',
        'togglesToolCallPillExpandCollapseAcrossLiveChunks',
        'dispatchesAllEightSpecialKeysAndQuickPromptChipsWithExactWireMapping',
        'enforcesSafeInterruptAndExplicitStopConfirmationFlow',
        'handlesLifecycleLockUnlockAndNetworkDropReconnectCatchUpWithoutStoppingPcSession'
    )) {
        Assert-That ($txt.Contains("fun $fn(")) "InteractiveSessionStreamAndReplyTest.kt missing test method: $fn"
    }
}

Run-Case '8. Sandbox bridge tracks sessions and a phone shows an open session full height (CANONR-1235)' {
    $bridge = Get-Content -LiteralPath (Join-Path $androidRoot 'sandbox-bridge.ps1') -Raw
    Assert-That ($bridge.Contains('$terminalManager.SubscribeAllMirrors($runtime.StreamAdapters.Terminal)')) `
        'sandbox-bridge.ps1 must subscribe the terminal mirror, else list is empty and attach is target-missing'
    $screen = Get-Content -LiteralPath (Join-Path $mainRoot 'java\com\sza\pqcontrol\ui\sessions\LiveDesktopSessionsScreen.kt') -Raw
    Assert-That ([regex]::IsMatch($screen, 'if \(!sessionFocused\) \{\s+Row\(') -and $screen.Contains('if (paneMode == SessionsPaneMode.TWO_PANE)')) `
        'the outer header and list controls must be hidden while a stacked session is open'
}

$clock.Stop()
Write-Host ("pqshell-android-session-stream: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
