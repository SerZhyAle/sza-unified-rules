#requires -Version 7.0
<#
.SYNOPSIS
    Fast structural and parity gate for PQ Control Android Projects directory, live Private Queues,
    adaptive two-pane/stacked layout, and ticket steering (CANONR-1027).
.DESCRIPTION
    Verifies file layout, API 24 NewApi guards, house style, zero hardcoded hex colors in Projects UI,
    Projects directory search/filter/sort badges, Private Queue grouper and CANONR-0943 queue list parity,
    ticket steering command parity against RemoteCommandCatalog.cs with negative fixture, adaptive two-pane
    vs stacked BackHandler navigation and action slots, ViewModel/Shell/MainActivity/strings wiring,
    AndroidManifest normal-only invariance, and JVM unit test suite coverage.
    Runs in-process with zero Gradle execution.
    Cases:
      1  file layout, no *token*/*secret* names, API 24 guard, house style, zero hex colors in ui/projects/
      2  projects directory engine (search, filter, sort, [idle], nightly, unbuilt, release number)
      3  private queue grouper & BridgeDeltaReducer.applyQueueList parity with RemoteCommandDispatcher.cs
      4  ticket steering verb parity with RemoteCommandCatalog.cs, offline read-only guard, negative fixture
      5  adaptive two-pane (EXPANDED) vs stacked nav (COMPACT/MEDIUM + BackHandler) and action bar slots
      6  ViewModel, Shell, MainActivity, strings.xml wiring, and AndroidManifest normal-only invariance
      7  JVM unit test suites cover 20 projects, adaptive panes, grouping, steering, and error/offline paths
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

function Test-SteeringSafetySource([string]$SteeringText, [string]$ScreenText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $SteeringText.Contains('if (!isOnline)')) {
        $problems.Add('controller must block dispatch when offline')
    }
    if (-not $SteeringText.Contains('BridgeCommandOutcome.MissingGrant')) {
        $problems.Add('controller must surface MissingGrant explicitly')
    }
    if (-not $ScreenText.Contains('enableDismissFromStartToEnd = actionsEnabled')) {
        $problems.Add('swipe pin action must be gated on actionsEnabled (online & not busy)')
    }
    if (-not $ScreenText.Contains('enableDismissFromEndToStart = actionsEnabled')) {
        $problems.Add('swipe hold/release action must be gated on actionsEnabled (online & not busy)')
    }
    if ($ScreenText -match 'Color\(0x[0-9A-Fa-f]{6,8}\)') {
        $problems.Add('ui/projects screen must not hardcode Color(0x...) values')
    }
    return @($problems)
}

Run-Case '1. file layout, no *token*/*secret* names, API 24 guard, house style, zero hex UI colors' {
    $required = @(
        'domain\projects\ProjectsDirectoryEngine.kt',
        'domain\projects\PrivateQueueGrouper.kt',
        'domain\projects\TicketSteeringModels.kt',
        'domain\projects\AdaptiveProjectsPaneResolver.kt',
        'ui\projects\ProjectsAndQueueScreen.kt'
    )
    foreach ($rel in $required) {
        Assert-That (Test-Path -LiteralPath (Join-Path $srcRoot $rel) -PathType Leaf) "missing source file: $rel"
    }

    $badFiles = @(Get-ChildItem -LiteralPath $androidRoot -Recurse -File | Where-Object { $_.Name -match 'token|secret' })
    Assert-That ($badFiles.Count -eq 0) ("filename matches *token*/*secret*: " + (($badFiles | ForEach-Object { $_.Name }) -join ', '))

    $allKt = @(Get-ChildItem -LiteralPath $appRoot -Recurse -Filter '*.kt')
    foreach ($f in $allKt) {
        $txt = Get-Content -LiteralPath $f.FullName -Raw
        Assert-That (-not $txt.Contains('java.util.Base64')) "$($f.Name) uses java.util.Base64 (API 26+, violates minSdk 24)"
        Assert-That (-not $txt.Contains('TODO(')) "$($f.Name) contains TODO()"
        Assert-That (-not $txt.Contains('GlobalScope')) "$($f.Name) uses GlobalScope"
        Assert-That (-not $txt.Contains('...')) "$($f.Name) contains ... ellipsis"
        Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) "$($f.Name) contains em/en-dash"
    }

    $screenText = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\projects\ProjectsAndQueueScreen.kt') -Raw
    Assert-That ($screenText -notmatch 'Color\(0x[0-9A-Fa-f]{6,8}\)') 'ProjectsAndQueueScreen.kt must use LocalPqPalette, not hardcoded hex colors'

    $stringsXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    Assert-That (-not $stringsXml.Contains('...')) 'strings.xml contains ... ellipsis'
    Assert-That (-not [regex]::IsMatch($stringsXml, '[\u2013\u2014]')) 'strings.xml contains em/en-dash'
}

Run-Case '2. projects directory engine (search, filter, sort, badges)' {
    $eng = Expand-PqKotlinText (Get-Content -LiteralPath (Join-Path $srcRoot 'domain\projects\ProjectsDirectoryEngine.kt') -Raw)
    foreach ($tok in @(
        'ProjectListFilter', 'RUNNABLE', 'STALLED', 'UNBUILT', 'NIGHTLY_RED',
        'ProjectListSort', 'NAME', 'RUNNABLE_DESC', 'UNBUILT_DESC', 'STALLED_DESC',
        '[простой]', 'Не собрано:', 'Ночные ОК', 'Ночные ОШИБКА', 'Ночные УСТАР.',
        'effectiveNightlyStatus', 'filterAndSort', 'buildBadges', 'filterCounts'
    )) {
        Assert-That ($eng.Contains($tok)) "ProjectsDirectoryEngine missing: $tok"
    }
}

Run-Case '3. private queue grouper & BridgeDeltaReducer.applyQueueList parity' {
    $models = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\model\PortfolioModels.kt') -Raw
    foreach ($tok in @(
        'val totalCount: Int? = null', 'val filteredCount: Int? = null', 'val loadedRowCount: Int = 0',
        'val truncated: Boolean = false', 'val hasMore: Boolean = false', 'val nextOffset: Int? = null',
        'val pagingSupported: Boolean = false', 'val serverPackageCount: Int? = null',
        'val serverReleaseReadyCount: Int? = null', 'val serverWaitingCount: Int? = null',
        'val serverRunnableCount: Int? = null', 'val activeSectionFilter: String = "all"',
        'val activeQuery: String = ""'
    )) {
        Assert-That ($models.Contains($tok)) "ProjectPrivateQueue missing field: $tok"
    }

    $grouper = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\projects\PrivateQueueGrouper.kt') -Raw
    foreach ($tok in @(
        'UNSCHEDULED_PACKAGE_NUMBER', 'classifySection', 'parsePackageNumber',
        'groupTickets', 'fromRawRows', 'normalizeQueue', 'applyLocalSteeringMutation',
        'TicketQueueSection.WAITING', 'TicketQueueSection.RELEASE_READY', 'TicketQueueSection.PACKAGE',
        'pagingSupported = queue.pagingSupported', 'serverRunnableCount = queue.serverRunnableCount',
        'activeSectionFilter = queue.activeSectionFilter'
    )) {
        Assert-That ($grouper.Contains($tok)) "PrivateQueueGrouper missing: $tok"
    }

    $reducer = Get-Content -LiteralPath (Join-Path $srcRoot 'data\bridge\BridgeDeltaReducer.kt') -Raw
    $csDispatch = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemoteCommandDispatcher.cs') -Raw
    Assert-That ($reducer.Contains('fun applyQueueList(')) 'BridgeDeltaReducer missing applyQueueList'
    foreach ($param in @('append: Boolean = false', 'sectionFilter: String = "all"', 'query: String = ""')) {
        Assert-That ($reducer.Contains($param)) "BridgeDeltaReducer.applyQueueList missing parameter: $param"
    }
    foreach ($field in @(
        'repo', 'id', 'target', 'status', 'package', 'isHeld', 'isPinned', 'isRunnable',
        'totalCount', 'filteredCount', 'runnableCount', 'waitingCount', 'blockedCount',
        'releaseReadyCount', 'packageCount', 'truncated', 'hasMore', 'nextOffset', 'pagingSupported'
    )) {
        Assert-That ($csDispatch.Contains($field) -and $reducer.Contains("`"$field`"")) "queue list field parity mismatch: $field"
    }
}

Run-Case '4. ticket steering verb parity, offline guard, and negative fixture' {
    $catalog = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemoteCommandCatalog.cs') -Raw
    $steering = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\projects\TicketSteeringModels.kt') -Raw
    $screen = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\projects\ProjectsAndQueueScreen.kt') -Raw

    foreach ($verb in @('ticket pin', 'ticket hold', 'ticket release', 'session launch')) {
        Assert-That ($catalog.Contains("`"$verb`"") -and $steering.Contains("`"$verb`"")) "steering verb mismatch against RemoteCommandCatalog.cs: $verb"
    }
    Assert-That ($steering.Contains('fun interface BridgeCommandDispatcher')) 'TicketSteeringModels must expose BridgeCommandDispatcher seam'
    Assert-That ($steering.Contains('queue list')) 'TicketSteeringController must sync queue list back after steering'

    $issues = @(Test-SteeringSafetySource $steering $screen)
    Assert-That ($issues.Count -eq 0) ("steering safety violations: " + ($issues -join '; '))

    $badSteering = $steering.Replace('if (!isOnline)', 'if (false)')
    $badScreen = $screen.Replace('enableDismissFromStartToEnd = actionsEnabled', 'enableDismissFromStartToEnd = true') + "`nval c = Color(0xFFFF0000)"
    $badIssues = @(Test-SteeringSafetySource $badSteering $badScreen)
    Assert-That ($badIssues.Count -ge 3) "negative steering fixture must catch injected flaws, got: $($badIssues -join '; ')"
}

Run-Case '5. adaptive two-pane vs stacked nav, BackHandler, and action slots' {
    $resolver = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\projects\AdaptiveProjectsPaneResolver.kt') -Raw
    foreach ($tok in @('TWO_PANE', 'STACKED_LIST', 'STACKED_DETAIL', 'AdaptiveShellLayoutResolver.resolve', 'showBackButton')) {
        Assert-That ($resolver.Contains($tok)) "AdaptiveProjectsPaneResolver missing: $tok"
    }

    $screen = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\projects\ProjectsAndQueueScreen.kt') -Raw
    foreach ($tok in @(
        'BackHandler(', 'SwipeToDismissBox(', 'SwipeToDismissBoxValue.StartToEnd', 'SwipeToDismissBoxValue.EndToStart',
        'seams.remoteBuild', 'seams.remoteSessions', 'R.string.action_build_deliver', 'R.string.action_start_session',
        'R.string.queue_offline_readonly_notice',
        'serverPackageCount', 'serverReleaseReadyCount', 'serverWaitingCount',
        'R.string.queue_loaded_summary', 'R.string.queue_filtered_loaded_summary',
        'R.string.queue_search_hint', 'R.string.queue_filter_all', 'R.string.queue_filter_packages',
        'R.string.queue_filter_release_ready', 'R.string.queue_filter_waiting', 'R.string.queue_filter_clear',
        'R.string.queue_empty_filtered', 'R.string.queue_action_load_more', 'R.string.queue_action_load_all',
        'R.string.queue_loading_more', 'R.string.queue_older_panel_truncated_notice',
        'normalizedQueue.pagingSupported && normalizedQueue.hasMore',
        '!normalizedQueue.pagingSupported && normalizedQueue.truncated',
        'enabled = isOnline && !isLoadingMore',
        'onLoadMore', 'onLoadAll', 'onUpdateQueueFilter', 'LocalPqPalette'
    )) {
        Assert-That ($screen.Contains($tok)) "ProjectsAndQueueScreen missing: $tok"
    }
    Assert-That ($screen -notmatch 'Color\(0x[0-9A-Fa-f]{6,8}\)') 'ProjectsAndQueueScreen.kt must not contain hardcoded hex colors'
}

Run-Case '6. ViewModel, Shell, MainActivity, strings.xml wiring, and manifest invariance' {
    $steering = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\projects\TicketSteeringModels.kt') -Raw
    foreach ($tok in @(
        'DEFAULT_PAGE_LIMIT = 200', 'MAX_LOAD_ALL_PAGES', 'loadMoreProjectQueue',
        'loadAllRemainingProjectQueue', 'updateQueueFilter', '"offset"', '"limit"', '"section"', '"query"'
    )) {
        Assert-That ($steering.Contains($tok)) "TicketSteeringController missing paging/filter token: $tok"
    }

    $vm = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\PqControlViewModel.kt') -Raw
    foreach ($tok in @(
        'TicketSteeringController', 'BridgeCommandDispatcher', 'steerTicket',
        'updateProjectSearch', 'selectProjectFilter', 'selectProjectSort', 'clearProjectFilters',
        'closeProjectQueueDetail', 'refreshProjectQueue', 'dismissSteeringFeedback',
        'loadMoreProjectQueue', 'loadAllRemainingProjectQueue', 'updateQueueFilter',
        'queueLoadingMoreProjectKey', 'queueSectionFilter', 'queueSearchQuery'
    )) {
        Assert-That ($vm.Contains($tok)) "PqControlViewModel missing: $tok"
    }

    $shell = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\PqControlShell.kt') -Raw
    foreach ($tok in @(
        'NavigationBar(', 'NavigationRail(', 'ProjectsDirectoryPane(', 'ProjectPrivateQueuePane(',
        'ProjectsPaneMode.TWO_PANE', 'ProjectsPaneMode.STACKED_DETAIL', 'ProjectsPaneMode.STACKED_LIST',
        'val queueLoadingMoreProjectKey: String? = null', 'val queueSectionFilter: String = "all"',
        'val queueSearchQuery: String = ""',
        'onLoadMoreProjectQueue: (String) -> Unit = {}',
        'onLoadAllProjectQueue: (String) -> Unit = {}',
        'onUpdateQueueFilter: (projectKey: String, section: String, query: String) -> Unit = { _, _, _ -> }',
        'queueSectionFilter = queueSectionFilter',
        'queueSearchQuery = queueSearchQuery',
        'isLoadingMore = isQueueLoadingMore'
    )) {
        Assert-That ($shell.Contains($tok)) "PqControlShell missing: $tok"
    }

    $mainAct = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    foreach ($tok in @(
        'onSteerTicket = viewModel::steerTicket',
        'onCloseProjectQueue = viewModel::closeProjectQueueDetail',
        'onRefreshProjectQueue = viewModel::refreshProjectQueue',
        'onLoadMoreProjectQueue = viewModel::loadMoreProjectQueue',
        'onLoadAllProjectQueue = viewModel::loadAllRemainingProjectQueue',
        'onUpdateQueueFilter = viewModel::updateQueueFilter',
        'onLoadMoreProjectQueue = cb.onLoadMoreProjectQueue',
        'onLoadAllProjectQueue = cb.onLoadAllProjectQueue',
        'onUpdateQueueFilter = cb.onUpdateQueueFilter'
    )) {
        Assert-That ($mainAct.Contains($tok)) "MainActivity missing wiring: $tok"
    }

    $enXml = [xml](Get-Content -LiteralPath (Join-Path $mainRoot 'res\values\strings.xml') -Raw -Encoding utf8)
    $ruXml = [xml](Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw -Encoding utf8)
    $enKeys = @($enXml.resources.string | ForEach-Object { [string]$_.name })
    $ruKeys = @($ruXml.resources.string | ForEach-Object { [string]$_.name })
    foreach ($k in @(
        'queue_loaded_summary', 'queue_filtered_loaded_summary', 'queue_search_hint',
        'queue_filter_all', 'queue_filter_packages', 'queue_filter_release_ready',
        'queue_filter_waiting', 'queue_filter_clear', 'queue_empty_filtered',
        'queue_action_load_more', 'queue_action_load_all', 'queue_loading_more',
        'queue_older_panel_truncated_notice'
    )) {
        Assert-That ($k -in $enKeys) "values/strings.xml missing key: $k"
        Assert-That ($k -in $ruKeys) "values-ru/strings.xml missing key: $k"
    }

    $manifest = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw
    $perms = @([regex]::Matches($manifest, 'uses-permission[^>]*android:name="([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
    $allowedPerms = @('android.permission.INTERNET', 'android.permission.ACCESS_NETWORK_STATE', 'android.permission.REQUEST_INSTALL_PACKAGES', 'android.permission.POST_NOTIFICATIONS', 'android.permission.RECORD_AUDIO')
    foreach ($p in $perms) {
        Assert-That ($p -in $allowedPerms) "unexpected permission in AndroidManifest.xml: $p"
    }
    Assert-That ($perms.Count -le 5) "AndroidManifest.xml must keep non-eager <= 5 permissions, got $($perms.Count)"
}

Run-Case '7. JVM unit test suites cover projects, adaptive panes, grouping, steering, and errors' {
    $expectedTests = @{
        'ProjectsDirectoryAndAdaptivePaneTest.kt' = @(
            'listsAll20PortfolioProjectsWithSearchFilterAndSort',
            'resolvesAdaptiveTwoPaneOnExpandedAndStackedNavigationOnPhone'
        )
        'PrivateQueueGroupingAndSteeringTest.kt' = @(
            'groupsPrivateQueueIntoPackagesReleaseReadyAndWaiting',
            'dispatchesPinHoldReleaseAndRunNowAndSyncsBackWithDesktop',
            'surfacesGrantDeniedAuthRejectedBridgeErrorAndOfflineReadOnlyCleanly',
            'applyQueueListPagesAndDeduplicatesByIdWithAuthoritativeCounts',
            'applyQueueListOlderPanelTruncatedFallbackPreservesDashboardCounts',
            'projectPrivateQueueCachedJsonWithoutPagingFieldsUsesDefaults',
            'controllerPagesLoadsAllFiltersAndFallsBackOnOlderPanels'
        )
    }
    foreach ($entry in $expectedTests.GetEnumerator()) {
        $p = Join-Path $testRoot $entry.Key
        Assert-That (Test-Path -LiteralPath $p -PathType Leaf) "missing JVM test file: $($entry.Key)"
        $txt = Get-Content -LiteralPath $p -Raw
        Assert-That ($txt.Contains('@Test')) "$($entry.Key) has no @Test cases"
        foreach ($fn in $entry.Value) {
            Assert-That ($txt.Contains("fun $fn(")) "$($entry.Key) missing test method: $fn"
        }
    }
}

$clock.Stop()
Write-Host ("pqshell-android-projects: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
