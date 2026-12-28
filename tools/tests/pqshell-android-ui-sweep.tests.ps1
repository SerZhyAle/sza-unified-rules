#requires -Version 7.0
<#
.SYNOPSIS
    Static regression guard for the defects of the PQ Control Android emulator UI sweep (CANONR-1245).
.DESCRIPTION
    Runs in-process with zero Gradle execution.
    Cases:
      1  one rememberAppText definition (a second one broke the build)
      2  system Back closes the spec reader, the report reader and the triage deck
      3  the Home banner wraps its Refresh button; navigation labels stay on one line
      4  the Projects directory header scrolls with the list
      5  no empty "-" countdown pill; a pairing error is not printed twice
      6  the PC session panel collapses on a narrow screen (CANONR-1291)
      7  Unpair asks for confirmation (CANONR-1291)
      8  a status word is not shown twice on Limits, Workers and Home (CANONR-1291)
      9  Test Lab scrolls controls on phone and weights header title (CANONR-1244)
     10  Runner title sits on its own full-width line (CANONR-1244)
     11  Sessions hide outer header when focused, scroll list controls, compact reply bar (CANONR-1244)
     12  Build & Deliver dialog body scrolls vertically (CANONR-1244)
     13  Queue paging, filter controls, and older-panel truncation banner scroll inside LazyColumn (CANONR-1352)
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$ui = Join-Path $repoRoot 'tools\harness\portfolio\android\app\src\main\java\com\sza\pqcontrol\ui'
$run = 0; $failed = 0

function Read-Ui([string]$Relative) {
    return ([IO.File]::ReadAllText((Join-Path $ui $Relative))) -replace "`r`n", "`n"
}

function Assert-Case([string]$Name, [bool]$Ok) {
    $script:run++
    if ($Ok) { Write-Output "PASS $Name" } else { $script:failed++; Write-Output "FAIL $Name" }
}

$definitions = @([IO.Directory]::EnumerateFiles($ui, '*.kt', 'AllDirectories') |
    Where-Object { [IO.File]::ReadAllText($_) -match 'fun rememberAppText\(' })
Assert-Case 'single rememberAppText' ($definitions.Count -eq 1)

$shell = Read-Ui 'shell\PqControlShell.kt'
Assert-Case 'back closes overlays' (
    $shell.Contains('BackHandler(onBack = onCloseTriageDeck)') -and
    $shell.Contains('BackHandler(onBack = onCloseReportReader)') -and
    $shell -match 'BackHandler \{[^}]*specReaderState')

$homeScreen = Read-Ui 'home\MissionControlHomeScreen.kt'
Assert-Case 'narrow screen wrapping' (
    $homeScreen -match 'FlowRow\([^{]*SpaceBetween' -and
    $shell -match 'fun PqNavLabel[\s\S]*softWrap = false' -and
    -not $shell.Contains('label = { Text(label) }'))

$projects = Read-Ui 'projects\ProjectsAndQueueScreen.kt'
Assert-Case 'projects header scrolls' ($projects -match 'LazyColumn\([^{]*\{\s*item \{\s*OutlinedTextField\(\s*value = query\.searchText')

$limits = Read-Ui 'limits\ProviderLimitsScreen.kt'
$pairing = Read-Ui 'pairing\PairingFlowDialog.kt'
Assert-Case 'no noise or repeated text' (
    $limits.Contains('card.countdownText != "-"') -and $pairing.Contains('visibleError != previewError'))

Assert-Case 'quick bar collapses on a narrow screen' (
    $shell -match 'collapsible = widthBucket == WindowWidthBucket\.COMPACT' -and
    $shell.Contains('if (showButtons) FlowRow('))

Assert-Case 'unpair asks first' (
    $shell.Contains('onClick = { confirmUnpair = true }') -and
    -not $shell.Contains('onClick = onUnpairBridge') -and
    $shell.Contains('R.string.settings_unpair_confirm_title'))

$workers = Read-Ui 'workers\LiveWorkersScreen.kt'
Assert-Case 'status word shown once' (
    -not $limits.Contains('card.statusCue') -and
    -not $workers.Contains('presentation.badge') -and
    $homeScreen.Contains('banner.title != banner.cueLabel'))

$lab = Read-Ui 'lab\TestLabAndStageViewerScreen.kt'
Assert-Case 'test lab phone layout and weighted header' (
    $lab.Contains('item(key = "controls")') -and
    $lab -match 'FlowRow\([\s\S]*?R\.string\.lab_action_refresh[\s\S]*?\}\s*Text\(\s*text = stringResource\(R\.string\.lab_screen_title\)')

$runner = Read-Ui 'runner\GuidedSkillScriptRunnerScreen.kt'
Assert-Case 'runner title full-width below controls' (
    $runner -match 'FlowRow\([\s\S]*?R\.string\.runner_action_refresh[\s\S]*?\}\s*Text\(\s*text = stringResource\(R\.string\.runner_screen_title\)')

$sessions = Read-Ui 'sessions\LiveDesktopSessionsScreen.kt'
$interactive = Read-Ui 'sessions\InteractiveSessionScreen.kt'
Assert-Case 'sessions phone focus and compact interactive bar' (
    $sessions -match 'if \(!sessionFocused\)\s*\{\s*Row\(' -and
    $sessions.Contains('item(key = "controls")') -and
    $interactive.Contains('!autoScroll.isFollowingBottom && listState.canScrollForward') -and
    $interactive -match 'fun SessionReplyBar[\s\S]*?horizontalScroll\(rememberScrollState\(\)\)' -and
    $interactive -match 'FlowRow\([\s\S]{0,300}R\.string\.sessions_view_chat_stream')

$buildSheet = Read-Ui 'build\RemoteBuildDeliverSheet.kt'
Assert-Case 'build dialog scrolls vertically' (
    $buildSheet.Contains('Modifier.verticalScroll(rememberScrollState())'))

Assert-Case 'queue paging and filter controls scroll inside list with palette colors' (
    $projects.Contains('item(key = "queue-controls")') -and
    $projects.Contains('item(key = "queue-older-panel-truncated")') -and
    $projects.Contains('item(key = "queue-paging-controls")') -and
    $projects.Contains('R.string.queue_filter_all') -and
    $projects.Contains('R.string.queue_filter_packages') -and
    $projects.Contains('R.string.queue_filter_release_ready') -and
    $projects.Contains('R.string.queue_filter_waiting') -and
    $projects.Contains('enabled = isOnline && !isLoadingMore') -and
    ($projects -notmatch 'Color\(0x[0-9A-Fa-f]{6,8}\)'))

Write-Output "pqshell-android-ui-sweep: $($run - $failed)/$run passed"
if ($failed -gt 0) { exit 1 }
exit 0
